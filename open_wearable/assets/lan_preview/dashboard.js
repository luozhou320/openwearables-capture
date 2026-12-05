(() => {
  'use strict';

  const NS = 'http://www.w3.org/2000/svg';
  const token = new URLSearchParams(window.location.search).get('token') || '';
  const charts = new Map();
  const lastDataAt = { elastech: 0, polar: 0, earable: 0 };
  let socket;
  let reconnectTimer;
  let reconnectDelay = 500;
  let lastMessageAt = 0;
  let paused = false;
  let renderPending = false;
  let lastHeartRateToken = '';
  let lastTableRender = 0;

  const byId = id => document.getElementById(id);
  const finite = value => Number.isFinite(Number(value));
  const formatValue = value => {
    if (!Number.isFinite(value)) return '—';
    const magnitude = Math.abs(value);
    if (magnitude >= 1000) return value.toFixed(0);
    if (magnitude >= 10) return value.toFixed(1);
    return value.toFixed(2);
  };
  const svgElement = (name, attributes = {}, text) => {
    const element = document.createElementNS(NS, name);
    for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value);
    if (text !== undefined) element.textContent = text;
    return element;
  };
  const htmlElement = (name, className, text) => {
    const element = document.createElement(name);
    if (className) element.className = className;
    if (text !== undefined) element.textContent = text;
    return element;
  };
  const color = slot => `var(--series-${slot})`;

  class LiveChart {
    constructor(config) {
      this.config = config;
      this.series = new Map(config.series.map(definition => [definition.key, []]));
      this.node = byId('chart-card-template').content.firstElementChild.cloneNode(true);
      this.node.dataset.chart = config.key;
      this.node.dataset.wide = String(Boolean(config.wide));
      this.node.querySelector('.chart-kicker').textContent = config.kicker;
      this.node.querySelector('.chart-title').textContent = config.title;
      this.node.querySelector('.chart-subtitle').textContent = config.subtitle;
      this.svg = this.node.querySelector('.plot');
      this.svg.querySelector('title').textContent = `${config.title}. ${config.subtitle}`;
      this.tooltip = this.node.querySelector('.tooltip');
      this.crosshair = this.node.querySelector('.crosshair-layer');
      this.current = this.node.querySelector('.chart-current');
      this.empty = this.node.querySelector('.empty-state');
      this.details = this.node.querySelector('details');
      this.geometry = null;
      this.inspectIndex = null;
      this.generation = null;
      this.buildLegend();
      this.bindInspection();
      this.details.addEventListener('toggle', () => this.renderTable());
      byId('chart-grid').appendChild(this.node);
    }

    destroy() {
      this.node.remove();
    }

    buildLegend() {
      const legend = this.node.querySelector('.chart-legend');
      legend.replaceChildren();
      if (this.config.series.length < 2) {
        legend.hidden = true;
        return;
      }
      for (const definition of this.config.series) {
        const item = htmlElement('span', 'legend-item');
        const swatch = htmlElement('span', 'legend-swatch');
        swatch.style.background = color(definition.slot);
        item.append(swatch, htmlElement('span', '', definition.label));
        legend.appendChild(item);
      }
    }

    clear() {
      for (const points of this.series.values()) points.length = 0;
      this.generation = null;
      this.inspectIndex = null;
      this.hideInspection();
    }

    append(samples, timeKey, timeScale, valueFor) {
      if (!samples || samples.length === 0) return;
      for (const sample of samples) {
        const rawTime = sample[timeKey];
        if (rawTime === null || rawTime === undefined || !finite(rawTime)) continue;
        const timestamp = Number(rawTime) * timeScale;
        if (!Number.isFinite(timestamp)) continue;
        const generation = sample.connection_segment === null || sample.connection_segment === undefined
          ? null : `${sample.connection_segment}:${sample.stream_run_id ?? ''}`;
        if (generation !== null && this.generation !== null && generation !== this.generation) this.clear();
        if (generation !== null) this.generation = generation;
        for (const definition of this.config.series) {
          const value = Number(valueFor(sample, definition));
          if (!Number.isFinite(value)) continue;
          const points = this.series.get(definition.key);
          points.push({
            t: timestamp,
            value,
            sourceTime: this.config.hostTimeOnly ? null : String(rawTime),
            hostUnix: sample.host_unix_ns ?? null,
            hostMonotonic: sample.host_monotonic_ns ?? null,
            segment: sample.connection_segment ?? null,
            notification: sample.notification_index ?? null,
            frame: sample.frame_index ?? null,
          });
        }
      }
      const maximum = Math.max(0, ...[...this.series.values()].map(points => points.at(-1)?.t ?? 0));
      const cutoff = maximum - this.config.windowMs;
      for (const points of this.series.values()) {
        while (points.length > 1 && (points[0].t < cutoff || points.length > this.config.maxPoints)) points.shift();
      }
    }

    setCurrent(text) {
      if (text !== undefined) this.current.textContent = text;
    }

    allPoints() {
      return [...this.series.values()].flat();
    }

    render() {
      const points = this.allPoints();
      this.empty.hidden = points.length > 0;
      const rect = this.svg.getBoundingClientRect();
      const width = Math.max(280, rect.width || 600);
      const height = Math.max(180, rect.height || 230);
      const margin = { left: 58, right: this.config.series.length > 1 ? 58 : 22, top: 12, bottom: 30 };
      const plotWidth = width - margin.left - margin.right;
      const plotHeight = height - margin.top - margin.bottom;
      this.svg.setAttribute('viewBox', `0 0 ${width} ${height}`);
      const grid = this.node.querySelector('.grid-layer');
      const axes = this.node.querySelector('.axis-layer');
      const seriesLayer = this.node.querySelector('.series-layer');
      const labels = this.node.querySelector('.label-layer');
      grid.replaceChildren();
      axes.replaceChildren();
      seriesLayer.replaceChildren();
      labels.replaceChildren();
      this.crosshair.replaceChildren();
      this.crosshair.setAttribute('hidden', '');
      if (points.length === 0) {
        this.current.textContent = '—';
        this.geometry = null;
        return;
      }
      let minimumX = Math.min(...points.map(point => point.t));
      let maximumX = Math.max(...points.map(point => point.t));
      if (maximumX === minimumX) maximumX = minimumX + 1000;
      let minimumY = Math.min(...points.map(point => point.value));
      let maximumY = Math.max(...points.map(point => point.value));
      if (maximumY === minimumY) {
        minimumY -= Math.max(1, Math.abs(maximumY) * 0.1);
        maximumY += Math.max(1, Math.abs(maximumY) * 0.1);
      } else {
        const padding = (maximumY - minimumY) * 0.08;
        minimumY -= padding;
        maximumY += padding;
      }
      const x = value => margin.left + (value - minimumX) / (maximumX - minimumX) * plotWidth;
      const y = value => margin.top + (maximumY - value) / (maximumY - minimumY) * plotHeight;
      this.geometry = { width, height, margin, plotWidth, plotHeight, minimumX, maximumX, x, y };

      const xDigits = maximumX - minimumX < 10000
        ? 2
        : maximumX - minimumX < 60000 ? 1 : 0;
      for (let index = 0; index <= 4; index++) {
        const yPosition = margin.top + plotHeight * index / 4;
        const value = maximumY - (maximumY - minimumY) * index / 4;
        grid.appendChild(svgElement('line', { x1: margin.left, x2: width - margin.right, y1: yPosition, y2: yPosition, class: 'grid-line' }));
        axes.appendChild(svgElement('text', { x: margin.left - 8, y: yPosition + 3, 'text-anchor': 'end', class: 'axis-text' }, formatValue(value)));
      }
      const xTickCount = plotWidth < 360 ? 3 : 5;
      for (let index = 0; index < xTickCount; index++) {
        const fraction = index / (xTickCount - 1);
        const xPosition = margin.left + plotWidth * fraction;
        const seconds = (maximumX - minimumX) * fraction / 1000;
        axes.appendChild(svgElement('text', { x: xPosition, y: height - 8, 'text-anchor': index === 0 ? 'start' : index === xTickCount - 1 ? 'end' : 'middle', class: 'axis-text' }, `+${seconds.toFixed(xDigits)}s`));
      }

      for (const definition of this.config.series) {
        const seriesPoints = this.series.get(definition.key);
        if (seriesPoints.length === 0) continue;
        const decimated = this.decimate(seriesPoints, Math.max(20, Math.floor(plotWidth)));
        const path = decimated.map((point, index) => `${index === 0 ? 'M' : 'L'}${x(point.t).toFixed(2)},${y(point.value).toFixed(2)}`).join(' ');
        seriesLayer.appendChild(svgElement('path', { d: path, class: 'series-line', stroke: color(definition.slot) }));
        if (this.config.series.length > 1 && this.config.series.length <= 4) {
          const latest = seriesPoints.at(-1);
          labels.appendChild(svgElement('text', { x: Math.min(width - 5, x(latest.t) + 6), y: y(latest.value) + 3, class: 'direct-label' }, definition.label));
        }
      }
      if (this.inspectIndex !== null) this.showIndex(this.inspectIndex, false);
    }

    decimate(points, buckets) {
      if (points.length <= buckets * 2) return points;
      const selected = [];
      for (let bucket = 0; bucket < buckets; bucket++) {
        const start = Math.floor(bucket * points.length / buckets);
        const end = Math.max(start + 1, Math.floor((bucket + 1) * points.length / buckets));
        let minimum = start;
        let maximum = start;
        for (let index = start + 1; index < end; index++) {
          if (points[index].value < points[minimum].value) minimum = index;
          if (points[index].value > points[maximum].value) maximum = index;
        }
        if (minimum < maximum) selected.push(points[minimum], points[maximum]);
        else selected.push(points[maximum], points[minimum]);
      }
      return selected;
    }

    nearest(points, target) {
      if (points.length === 0) return null;
      let low = 0;
      let high = points.length - 1;
      while (low < high) {
        const middle = Math.floor((low + high) / 2);
        if (points[middle].t < target) low = middle + 1;
        else high = middle;
      }
      if (low > 0 && Math.abs(points[low - 1].t - target) < Math.abs(points[low].t - target)) return points[low - 1];
      return points[low];
    }

    bindInspection() {
      this.svg.addEventListener('pointermove', event => {
        if (!this.geometry) return;
        const rect = this.svg.getBoundingClientRect();
        const svgX = (event.clientX - rect.left) / rect.width * this.geometry.width;
        const target = this.geometry.minimumX + (svgX - this.geometry.margin.left) / this.geometry.plotWidth * (this.geometry.maximumX - this.geometry.minimumX);
        this.showTime(target, event.clientX - rect.left);
      });
      this.svg.addEventListener('pointerleave', () => {
        if (document.activeElement !== this.svg) this.hideInspection();
      });
      this.svg.addEventListener('focus', () => {
        const points = this.series.get(this.config.series[0].key);
        if (points.length) this.showIndex(points.length - 1, true);
      });
      this.svg.addEventListener('blur', () => this.hideInspection());
      this.svg.addEventListener('keydown', event => {
        const points = this.series.get(this.config.series[0].key);
        if (!points.length) return;
        if (event.key === 'Escape') {
          this.inspectIndex = null;
          this.hideInspection();
          return;
        }
        if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return;
        event.preventDefault();
        if (event.key === 'Home') this.inspectIndex = 0;
        else if (event.key === 'End') this.inspectIndex = points.length - 1;
        else {
          const current = this.inspectIndex ?? points.length - 1;
          this.inspectIndex = Math.max(0, Math.min(points.length - 1, current + (event.key === 'ArrowRight' ? 1 : -1)));
        }
        this.showIndex(this.inspectIndex, true);
      });
    }

    showIndex(index, keyboard) {
      const points = this.series.get(this.config.series[0].key);
      if (!points.length) return;
      const bounded = Math.max(0, Math.min(points.length - 1, index));
      this.inspectIndex = bounded;
      this.showTime(points[bounded].t, undefined, keyboard);
    }

    showTime(target, pointerX) {
      if (!this.geometry) return;
      const nearestPoints = this.config.series.map(definition => ({ definition, point: this.nearest(this.series.get(definition.key), target) })).filter(item => item.point);
      if (!nearestPoints.length) return;
      const anchor = nearestPoints[0].point;
      const x = this.geometry.x(anchor.t);
      this.crosshair.replaceChildren();
      this.crosshair.removeAttribute('hidden');
      this.crosshair.appendChild(svgElement('line', { x1: x, x2: x, y1: this.geometry.margin.top, y2: this.geometry.height - this.geometry.margin.bottom, class: 'crosshair-line' }));
      for (const { definition, point } of nearestPoints) {
        this.crosshair.appendChild(svgElement('circle', { cx: this.geometry.x(point.t), cy: this.geometry.y(point.value), r: 4, fill: color(definition.slot), class: 'crosshair-point' }));
      }
      const lines = [`${((anchor.t - this.geometry.minimumX) / 1000).toFixed(3)} s from window start`];
      for (const { definition, point } of nearestPoints) lines.push(`${definition.label}: ${formatValue(point.value)} ${definition.unit || ''}`.trim());
      if (anchor.sourceTime) lines.push(`Source timestamp: ${anchor.sourceTime}`);
      else lines.push('Source timestamp: unavailable');
      if (anchor.hostUnix) lines.push(`Host Unix ns: ${anchor.hostUnix}`);
      if (anchor.hostMonotonic) lines.push(`Host monotonic ns: ${anchor.hostMonotonic}`);
      if (anchor.segment !== null) lines.push(`Connection segment: ${anchor.segment}`);
      if (anchor.notification !== null) lines.push(`Notification / frame: ${anchor.notification} / ${anchor.frame}`);
      this.tooltip.textContent = lines.join('\n');
      this.tooltip.hidden = false;
      const width = this.node.querySelector('.plot-wrap').clientWidth;
      const desired = pointerX ?? x / this.geometry.width * width;
      this.tooltip.style.left = `${Math.max(4, Math.min(width - 230, desired + 12))}px`;
      this.tooltip.style.top = '12px';
    }

    hideInspection() {
      this.tooltip.hidden = true;
      this.crosshair.setAttribute('hidden', '');
    }

    renderTable() {
      if (!this.details.open) return;
      const rows = this.allPoints().sort((a, b) => b.t - a.t).slice(0, 40);
      const definitions = this.config.series;
      const head = this.node.querySelector('thead');
      const body = this.node.querySelector('tbody');
      head.replaceChildren();
      body.replaceChildren();
      const headings = ['Series', 'Value', 'Unit', this.config.sourceLabel, 'Host Unix ns', 'Host monotonic ns', 'Segment'];
      const headerRow = document.createElement('tr');
      for (const heading of headings) headerRow.appendChild(htmlElement('th', '', heading));
      head.appendChild(headerRow);
      const sortedRows = [];
      for (const definition of definitions) {
        for (const point of this.series.get(definition.key).slice(-40)) sortedRows.push({ definition, point });
      }
      sortedRows.sort((a, b) => b.point.t - a.point.t);
      for (const { definition, point } of sortedRows.slice(0, 40)) {
        const row = document.createElement('tr');
        const values = [
          definition.label,
          formatValue(point.value),
          definition.unit || '—',
          point.sourceTime || 'unavailable',
          point.hostUnix || '—',
          point.hostMonotonic || '—',
          point.segment ?? '—',
        ];
        for (const value of values) row.appendChild(htmlElement('td', '', String(value)));
        body.appendChild(row);
      }
      this.node.querySelector('.table-caption').textContent = `${rows.length} latest samples in the visible buffer; exact timestamp strings are not rounded.`;
    }
  }

  function addChart(config) {
    const chart = new LiveChart({
      windowMs: 30000,
      maxPoints: 6000,
      sourceLabel: 'Source timestamp',
      ...config,
    });
    charts.set(config.key, chart);
    return chart;
  }

  addChart({
    key: 'respiration', kicker: 'ElasTech', title: 'Respiration raw strain',
    subtitle: 'Host notification receive time · raw ADC and reported rate', wide: true,
    hostTimeOnly: true,
    series: [{ key: 'raw', label: 'Raw strain', slot: 1, unit: 'ADC' }],
  });
  addChart({
    key: 'hr', kicker: 'Polar H10', title: 'Heart rate',
    subtitle: 'Host notification receive time · 60 second view', windowMs: 60000, maxPoints: 120,
    hostTimeOnly: true,
    series: [{ key: 'bpm', label: 'Heart rate', slot: 1, unit: 'bpm' }],
  });
  addChart({
    key: 'ecg', kicker: 'Polar H10', title: 'ECG',
    subtitle: 'Device sample timestamps · no cross-device realignment', wide: true,
    series: [{ key: 'ecg', label: 'ECG', slot: 1, unit: 'µV' }],
  });
  addChart({
    key: 'acc', kicker: 'Polar H10', title: 'Three-axis acceleration',
    subtitle: 'Device sample timestamps · one shared mG scale',
    series: [
      { key: 'x', label: 'X', slot: 1, unit: 'mG' },
      { key: 'y', label: 'Y', slot: 2, unit: 'mG' },
      { key: 'z', label: 'Z', slot: 3, unit: 'mG' },
    ],
  });

  function syncEarableCharts(devices) {
    const active = new Set();
    for (const device of devices) {
      const sensor = device.sensor || {};
      const axes = sensor.axes || [];
      const units = sensor.units || [];
      const groupsByUnit = new Map();
      axes.forEach((axis, index) => {
        const unit = String(units[index] || '');
        if (!groupsByUnit.has(unit)) groupsByUnit.set(unit, []);
        groupsByUnit.get(unit).push({ axis, index, unit });
      });
      for (const [unit, unitAxes] of groupsByUnit) {
        for (let start = 0; start < unitAxes.length; start += 3) {
          const definitions = unitAxes.slice(start, start + 3).map((definition, localIndex) => ({
            ...definition, slot: localIndex + 1,
          }));
          const groupKey = `${unit}\n${Math.floor(start / 3)}`;
          const key = `earable:${device.preview_key}:${groupKey}`;
          active.add(key);
          if (!charts.has(key)) {
            const side = device.side ? device.side.charAt(0).toUpperCase() + device.side.slice(1) : 'Side unknown';
            addChart({
              key, kicker: `OpenEarable · ${side}`,
              title: `${sensor.title || sensor.name || 'Selected sensor'}${definitions[0].unit ? ` · ${definitions[0].unit}` : ''}`,
              subtitle: `Device timestamps · exponent ${sensor.timestamp_exponent}; no cross-device realignment`,
              sourceLabel: `Raw timestamp (10^${sensor.timestamp_exponent} s)`,
              series: definitions.map(definition => ({
                key: `axis-${definition.index}`, label: definition.axis || `Axis ${definition.index + 1}`,
                slot: definition.slot, unit: definition.unit, valueIndex: definition.index,
              })),
              earableExponent: Number(sensor.timestamp_exponent || 0),
            });
          }
        }
      }
    }
    for (const [key, chart] of charts) {
      if (key.startsWith('earable:') && !active.has(key)) {
        chart.destroy();
        charts.delete(key);
      }
    }
  }

  function setDeviceState(id, text, state) {
    const element = byId(id);
    element.textContent = text;
    element.dataset.state = state;
  }

  function freshness(last, connected) {
    if (!connected) return ['Disconnected', 'error'];
    if (!last) return ['Connected · awaiting samples', 'warning'];
    if (Date.now() - last > 2500) return ['Connected · no recent samples', 'warning'];
    return ['Receiving', 'live'];
  }

  function processSnapshot(snapshot) {
    lastMessageAt = Date.now();
    const elastech = snapshot.elastech || {};
    const polar = snapshot.polar || {};
    const earables = snapshot.openearable || [];
    const respiration = charts.get('respiration');
    respiration.append(elastech.samples, 'host_unix_ns', 1e-6, sample => sample.raw);
    if (elastech.samples?.length) {
      lastDataAt.elastech = Date.now();
      const latest = elastech.samples.at(-1);
      byId('elastech-value').textContent = `${latest.raw} ADC`;
      byId('elastech-detail').textContent = `Reported rate ${latest.rate} · segment ${latest.connection_segment}`;
      respiration.setCurrent(`${formatValue(Number(latest.raw))} ADC`);
    }
    const elastechState = freshness(lastDataAt.elastech, Boolean(elastech.connected));
    setDeviceState('elastech-state', elastech.connecting ? 'Connecting' : elastechState[0], elastech.connecting ? 'warning' : elastechState[1]);

    const heartRate = polar.heart_rate;
    if (heartRate && heartRate.host_unix_ns) {
      const hrToken = `${heartRate.host_unix_ns}:${heartRate.bpm}:${heartRate.rr_ms?.join(',')}`;
      if (hrToken !== lastHeartRateToken) {
        charts.get('hr').append([heartRate], 'host_unix_ns', 1e-6, sample => sample.bpm);
        lastHeartRateToken = hrToken;
      }
      byId('polar-value').textContent = heartRate.bpm ?? '—';
      byId('polar-detail').textContent = `RR ${heartRate.rr_ms?.length ? heartRate.rr_ms.join(' / ') + ' ms' : 'unavailable'} · battery ${polar.battery ?? '—'}%`;
      charts.get('hr').setCurrent(`${heartRate.bpm ?? '—'} bpm`);
    }
    charts.get('ecg').append(polar.ecg, 'device_timestamp_ns', 1e-6, sample => sample.uv);
    charts.get('acc').append(polar.acc, 'device_timestamp_ns', 1e-6, (sample, definition) => sample[`${definition.key}_mg`]);
    if (polar.ecg?.length || polar.acc?.length || heartRate) lastDataAt.polar = Date.now();
    if (polar.ecg?.length) charts.get('ecg').setCurrent(`${formatValue(Number(polar.ecg.at(-1).uv))} µV`);
    if (polar.acc?.length) {
      const latest = polar.acc.at(-1);
      charts.get('acc').setCurrent(`X ${formatValue(Number(latest.x_mg))} · Y ${formatValue(Number(latest.y_mg))} · Z ${formatValue(Number(latest.z_mg))} mG`);
    }
    const polarState = freshness(lastDataAt.polar, Boolean(polar.connected));
    setDeviceState('polar-state', polar.reconnecting ? 'Reconnecting' : polar.connecting ? 'Connecting' : polarState[0], polar.reconnecting || polar.connecting ? 'warning' : polarState[1]);

    syncEarableCharts(earables);
    let earableLatest;
    for (const device of earables) {
      const samples = device.samples || [];
      for (const [key, chart] of charts) {
        if (!key.startsWith(`earable:${device.preview_key}:`)) continue;
        chart.append(samples, 'device_timestamp', 10 ** ((chart.config.earableExponent || 0) + 3), (sample, definition) => sample.values?.[definition.valueIndex]);
      }
      if (samples.length) {
        lastDataAt.earable = Date.now();
        earableLatest = samples.at(-1);
      }
    }
    if (earableLatest) {
      byId('earable-value').textContent = earableLatest.values.map(value => formatValue(Number(value))).join(' · ');
      byId('earable-detail').textContent = `${earables.map(device => device.side || 'side unknown').join(' + ')} · selected BLE sensor`;
    } else if (earables.length) {
      byId('earable-value').textContent = `${earables.length} connected`;
      byId('earable-detail').textContent = 'No selected BLE preview samples; SD recording may still be active.';
    }
    const earableState = freshness(lastDataAt.earable, earables.length > 0);
    setDeviceState('earable-state', earableState[0], earableState[1]);
    byId('recording-status').textContent = snapshot.recording ? 'Formal recording active on phone' : 'Phone is not formally recording';
    byId('recording-status').dataset.active = String(Boolean(snapshot.recording));
    const dropped = Object.values(snapshot.dropped_samples || {}).reduce((sum, value) => sum + Number(value || 0), 0);
    byId('drop-count').textContent = dropped ? `Preview buffer: ${dropped} samples dropped to bound memory. Formal recording is unaffected.` : 'Preview buffer: no dropped samples reported.';
    scheduleRender();
  }

  function scheduleRender() {
    if (renderPending) return;
    renderPending = true;
    requestAnimationFrame(() => {
      renderPending = false;
      if (!paused) {
        for (const chart of charts.values()) chart.render();
        if (Date.now() - lastTableRender > 1000) {
          for (const chart of charts.values()) chart.renderTable();
          lastTableRender = Date.now();
        }
      }
    });
  }

  function setConnection(label, state) {
    byId('connection-label').textContent = label;
    byId('connection-status').dataset.state = state;
  }

  function connect() {
    if (!token) {
      setConnection('Access token missing', 'error');
      byId('notice').hidden = false;
      byId('notice').textContent = 'Open the exact token-protected link shown on the Android phone.';
      return;
    }
    clearTimeout(reconnectTimer);
    setConnection('Connecting', 'warning');
    const protocol = location.protocol === 'https:' ? 'wss:' : 'ws:';
    socket = new WebSocket(`${protocol}//${location.host}/ws?token=${encodeURIComponent(token)}`);
    socket.addEventListener('open', () => {
      reconnectDelay = 500;
      setConnection(paused ? 'Connected · paused' : 'Live preview', paused ? 'warning' : 'live');
    });
    socket.addEventListener('message', event => {
      if (paused || typeof event.data !== 'string') return;
      try {
        const message = JSON.parse(event.data);
        if (message.type === 'preview') processSnapshot(message);
      } catch (_) {
        setConnection('Invalid preview message', 'error');
      }
    });
    socket.addEventListener('close', () => {
      setConnection('Disconnected · retrying', 'error');
      reconnectTimer = setTimeout(connect, reconnectDelay);
      reconnectDelay = Math.min(5000, reconnectDelay * 1.7);
    });
    socket.addEventListener('error', () => setConnection('Connection error', 'error'));
  }

  function togglePause() {
    paused = !paused;
    byId('pause-button').textContent = paused ? 'Resume' : 'Pause';
    byId('pause-button').setAttribute('aria-pressed', String(paused));
    byId('pause-button').title = paused ? 'Resume live updates (Space)' : 'Pause live updates (Space)';
    if (socket?.readyState === WebSocket.OPEN) setConnection(paused ? 'Connected · paused' : 'Live preview', paused ? 'warning' : 'live');
    if (!paused) scheduleRender();
  }

  byId('pause-button').addEventListener('click', togglePause);
  document.addEventListener('keydown', event => {
    if (event.code === 'Space' && !['BUTTON', 'SUMMARY', 'INPUT', 'TEXTAREA', 'SELECT'].includes(event.target.tagName)) {
      event.preventDefault();
      togglePause();
    }
  });

  function preferredTheme() {
    try {
      const saved = localStorage.getItem('openwearables-preview-theme');
      if (saved === 'light' || saved === 'dark') return saved;
    } catch (_) {}
    return window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  }
  function applyTheme(theme) {
    document.documentElement.dataset.theme = theme;
    byId('theme-button').textContent = theme === 'dark' ? 'Light mode' : 'Dark mode';
    scheduleRender();
  }
  applyTheme(preferredTheme());
  byId('theme-button').addEventListener('click', () => {
    const next = document.documentElement.dataset.theme === 'dark' ? 'light' : 'dark';
    applyTheme(next);
    try { localStorage.setItem('openwearables-preview-theme', next); } catch (_) {}
  });

  let resizeTimer;
  window.addEventListener('resize', () => {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(scheduleRender, 80);
  });
  setInterval(() => {
    if (lastMessageAt && !paused && Date.now() - lastMessageAt > 3000 && socket?.readyState === WebSocket.OPEN) setConnection('Connected · stale data', 'warning');
    for (const [device, prefix] of [['elastech', 'elastech'], ['polar', 'polar'], ['earable', 'earable']]) {
      const element = byId(`${prefix}-state`);
      if (element.dataset.state === 'live' && Date.now() - lastDataAt[device] > 2500) setDeviceState(`${prefix}-state`, 'Connected · no recent samples', 'warning');
    }
  }, 1000);

  connect();
})();
