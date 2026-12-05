import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart' hide logger;
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/models/auto_connect_preferences.dart';
import 'package:open_wearable/models/permissions_helper.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';
import 'package:open_wearable/models/connect_devices_scan_session.dart';
import 'package:open_wearable/models/device_name_formatter.dart';
import 'package:open_wearable/models/this_device_wearable.dart';
import 'package:open_wearable/models/wearable_display_group.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/app_toast.dart';
import 'package:open_wearable/widgets/devices/device_connection_card.dart';
import 'package:open_wearable/widgets/devices/devices_page.dart';
import 'package:open_wearable/widgets/devices/openearable_sensor_settings_page.dart';
import 'package:open_wearable/widgets/recording_activity_indicator.dart';
import 'package:provider/provider.dart';

import '../../models/logger.dart';
import '../../models/wearable_connector.dart';

/// OpenEarable connection page. The unified connection card on top offers the
/// same one-tap Connect action that ElasTech and Polar H10 have on their own
/// pages (auto scan + connect, Cancel while in flight, Disconnect when
/// connected). The manual scan list below stays as the fallback for picking a
/// specific earbud when several are nearby.
class ConnectDevicesPage extends StatefulWidget {
  const ConnectDevicesPage({super.key});

  @override
  State<ConnectDevicesPage> createState() => _ConnectDevicesPageState();
}

class _ConnectDevicesPageState extends State<ConnectDevicesPage> {
  static const int _targetEarableCount = 2;

  bool _hasBlePermissions = false;
  bool _hasMicPermission = true;
  bool _showOnlyOpenEarableDevices = false;
  String _deviceNameFilterText = 'OpenEarable';
  final Map<String, bool> _connectingDevices = {};
  bool _autoConnecting = false;
  String? _autoConnectError;

  late ConnectDevicesScanSnapshot _scanSnapshot;
  late final VoidCallback _scanSnapshotListener;
  DiscoveredDevice? _thisDeviceEntry;

  @override
  void initState() {
    super.initState();
    _scanSnapshot = ConnectDevicesScanSession.snapshot;
    _scanSnapshotListener = () {
      if (!mounted) {
        return;
      }
      setState(() {
        _scanSnapshot = ConnectDevicesScanSession.snapshot;
      });
      _tryAutoConnect();
    };

    ConnectDevicesScanSession.notifier.addListener(_scanSnapshotListener);
    unawaited(_checkPermissions());
    unawaited(_addThisDeviceToDiscovered());
  }

  Future<bool> _checkPermissions() async {
    try {
      final hasBle = await _hasBlePermissionsGranted();
      final micGranted = defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.windows
          ? await Permission.microphone.isGranted
          : true;
      if (!mounted) return hasBle;
      setState(() {
        _hasBlePermissions = hasBle;
        _hasMicPermission = micGranted;
      });
      return hasBle;
    } catch (_) {
      // conservative default on error
      if (!mounted) return true;
      setState(() {
        _hasBlePermissions = true;
        _hasMicPermission = true;
      });
      return true;
    }
  }

  Future<bool> _hasBlePermissionsGranted() async {
    return await PermissionsHelper.hasBlePermissions();
  }

  Future<void> _requestBlePermissions() async {
    await PermissionsHelper.requestBlePermissions();
    final hasBlePermissions = await _checkPermissions();
    if (hasBlePermissions) {
      await _startScanningIfAllowed(clearPrevious: true);
    }
  }

  Future<void> _requestMicPermission() async {
    try {
      await Permission.microphone.request();
    } catch (_) {}
    await _checkPermissions();
  }

  Future<void> _startScanningIfAllowed({bool clearPrevious = false}) async {
    if (_scanSnapshot.isScanning) {
      return;
    }

    if (defaultTargetPlatform == TargetPlatform.iOS && !_hasBlePermissions) {
      return;
    }

    final hasBlePermissions = await _checkPermissions();
    if (!hasBlePermissions) {
      return;
    }

    await ConnectDevicesScanSession.startScanning(clearPrevious: clearPrevious);
  }

  // ---------------------------------------------------------------------------
  // OpenEarable automatic connect: one tap scans and connects up to two
  // earbuds, matching the single Connect action of ElasTech and Polar H10.
  // ---------------------------------------------------------------------------

  Future<void> _connectOpenEarableAutomatically() async {
    if (_autoConnecting || _connectingDevices.values.any((v) => v)) {
      return;
    }
    setState(() {
      _autoConnecting = true;
      _autoConnectError = null;
    });
    await _startScanningIfAllowed(clearPrevious: true);
    if (mounted) {
      _tryAutoConnect();
    }
  }

  void _tryAutoConnect() {
    if (!_autoConnecting || !mounted) {
      return;
    }
    final wearables = context.read<WearablesProvider>().wearables;
    if (wearables.length >= _targetEarableCount) {
      _finishAutoConnect();
      return;
    }
    final connectedIds = wearables.map((wearable) => wearable.deviceId).toSet();
    for (final device in _scanSnapshot.discoveredDevices) {
      if (!device.name.contains(_deviceNameFilterText)) {
        continue;
      }
      if (connectedIds.contains(device.id) ||
          device.id == _thisDeviceEntry?.id ||
          _connectingDevices[device.id] == true) {
        continue;
      }
      unawaited(
        _connectToDevice(device, context).then((_) {
          if (mounted) {
            _tryAutoConnect();
          }
        }),
      );
      return;
    }
    // No candidate available right now: end the run when the scan stopped.
    if (!_scanSnapshot.isScanning) {
      _finishAutoConnect();
    }
  }

  void _finishAutoConnect() {
    if (!_autoConnecting) {
      return;
    }
    setState(() => _autoConnecting = false);
    unawaited(ConnectDevicesScanSession.stopScanning());
  }

  /// Cancels the automatic run without disconnecting already-connected
  /// earbuds (Cancel semantics, unlike Disconnect).
  void _cancelAutoConnect() {
    setState(() => _autoConnecting = false);
    unawaited(ConnectDevicesScanSession.stopScanning());
  }

  Future<void> _disconnectAllWearables() async {
    final wearablesProvider = context.read<WearablesProvider>();
    final prefs = await SharedPreferences.getInstance();
    for (final wearable in List.of(wearablesProvider.wearables)) {
      try {
        await wearablesProvider.turnOffSensorsForDevice(wearable);
        try {
          await AutoConnectPreferences.forgetDeviceName(prefs, wearable.name);
        } catch (_) {
          // Disconnect continues even if preference cleanup fails.
        }
        await wearable.disconnect();
      } catch (error, stackTrace) {
        logger.w('Failed to disconnect ${wearable.name}: $error\n$stackTrace');
        if (mounted) {
          AppToast.show(
            context,
            message: context.tr('Could not disconnect device.'),
            type: AppToastType.error,
            icon: Icons.link_off_rounded,
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final wearablesProvider = context.watch<WearablesProvider>();
    final connectedWearables = wearablesProvider.wearables;
    final connectedDeviceIds =
        connectedWearables.map((wearable) => wearable.deviceId).toSet();
    final connectedGroups = orderWearableGroupsForOverview(
      connectedWearables
          .map((wearable) => WearableDisplayGroup.single(wearable: wearable))
          .toList(),
    );

    final usePolarSdk =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final scannedDevices = _scanSnapshot.discoveredDevices
        .where((device) => !connectedDeviceIds.contains(device.id))
        .where(
          (device) =>
              !usePolarSdk ||
              !device.name.trim().toLowerCase().startsWith('polar h10'),
        )
        .toList();
    final thisDeviceEntry = _thisDeviceEntry;
    final allAvailableDevices = [
      if (thisDeviceEntry != null &&
          !connectedDeviceIds.contains(thisDeviceEntry.id))
        thisDeviceEntry,
      ...scannedDevices.where((device) => device.id != thisDeviceEntry?.id),
    ];
    final availableDevices = _showOnlyOpenEarableDevices
        ? allAvailableDevices
            .where((device) => device.name.contains(_deviceNameFilterText))
            .toList()
        : allAvailableDevices;

    return PlatformScaffold(
      appBar: PlatformAppBar(
        title: Text(context.tr('Connect Devices')),
        trailingActions: [
          const AppBarRecordingIndicator(),
          PlatformIconButton(
            icon: _scanSnapshot.isScanning
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.bluetooth_searching),
            onPressed: _scanSnapshot.isScanning
                ? null
                : () => _startScanningIfAllowed(clearPrevious: true),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          if (!_scanSnapshot.isScanning) {
            await _startScanningIfAllowed(clearPrevious: true);
          }
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            12,
            10,
            12,
            16 + MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            if (!_hasBlePermissions)
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ListTile(
                  leading: Icon(
                    Icons.bluetooth,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  title: const Text('Enable Bluetooth & Location'),
                  subtitle: const Text(
                    'Allow Bluetooth and Location so the app can find and connect to your wearable.',
                  ),
                  trailing: PlatformElevatedButton(
                    onPressed: _requestBlePermissions,
                    child: const Text('Enable'),
                  ),
                ),
              ),
            if (!_hasMicPermission &&
                (defaultTargetPlatform == TargetPlatform.android ||
                    defaultTargetPlatform == TargetPlatform.windows))
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ListTile(
                  leading: Icon(
                    Icons.mic,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  title: const Text('Enable Microphone'),
                  subtitle: const Text(
                    'OpenWearables can record audio from the device microphone for synchronized audio data. Grant microphone access to enable this.',
                  ),
                  trailing: PlatformElevatedButton(
                    onPressed: _requestMicPermission,
                    child: const Text('Enable'),
                  ),
                ),
              ),
            _buildOpenEarableCard(
              context,
              wearablesProvider: wearablesProvider,
              connectedGroups: connectedGroups,
            ),
            _buildSectionHeader(
              context,
              title: 'Available',
              count: availableDevices.length,
              trailing: _buildOpenEarableFilterToggle(context),
            ),
            if (availableDevices.isEmpty)
              _buildEmptyCard(
                context,
                title: _scanSnapshot.isScanning
                    ? 'Scanning for devices...'
                    : 'No devices found',
                subtitle: _emptyAvailableDevicesMessage(),
              )
            else
              ...availableDevices.map((device) {
                final isThisDevice = device.id == _thisDeviceEntry?.id;
                final connect = isThisDevice
                    ? () => _connectToThisDevice(context)
                    : () => _connectToDevice(device, context);

                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: PlatformListTile(
                    leading: Icon(
                      isThisDevice ? Icons.smartphone : Icons.bluetooth,
                    ),
                    title: PlatformText(
                      _deviceName(device, isThisDevice: isThisDevice),
                    ),
                    subtitle: PlatformText(device.id),
                    trailing: _buildTrailingWidget(device, onConnect: connect),
                    onTap:
                        _connectingDevices[device.id] == true ? null : connect,
                  ),
                );
              }),
            const SizedBox(height: 10),
            PlatformElevatedButton(
              onPressed: _scanSnapshot.isScanning
                  ? null
                  : () => _startScanningIfAllowed(clearPrevious: true),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_scanSnapshot.isScanning)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    const Icon(Icons.bluetooth_searching),
                  const SizedBox(width: 8),
                  Text(
                    context.tr(
                      _scanSnapshot.isScanning ? 'Scanning…' : 'Scan Again',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOpenEarableCard(
    BuildContext context, {
    required WearablesProvider wearablesProvider,
    required List<WearableDisplayGroup> connectedGroups,
  }) {
    final wearables = wearablesProvider.wearables;
    final count = wearables.length;
    final locked = context.select<SensorRecorderProvider, bool>(
      (recorder) => recorder.isRecordingLocked,
    );
    final anyManualConnecting =
        _connectingDevices.values.any((connecting) => connecting);
    final inFlight = _autoConnecting || anyManualConnecting;
    final status = count >= _targetEarableCount
        ? ConnectionStatus.connected
        : (count > 0 || inFlight)
            ? ConnectionStatus.connecting
            : ConnectionStatus.notConnected;
    final statusLabel = switch (status) {
      ConnectionStatus.connected => null,
      ConnectionStatus.connecting => count > 0
          ? '$count/$_targetEarableCount · ${context.tr('Connecting…')}'
          : (_autoConnecting ? context.tr('Scanning…') : null),
      ConnectionStatus.notConnected => null,
    };

    return DeviceConnectionCard(
      icon: Icons.headphones_outlined,
      title: 'OpenEarable',
      status: status,
      statusLabel: statusLabel,
      countBadge: '$count/$_targetEarableCount',
      detailsLabel: count > 0 ? 'Sensor settings' : null,
      onDetailsTap: count > 0
          ? () => context.push(openEarableSensorSettingsPath)
          : null,
      children: [
        Text(
          [
            if (count == 0)
              context.tr('Not connected')
            else if (count < _targetEarableCount)
              context.trFormat(
                'Connected {count}/2',
                {'count': '$count'},
              )
            else
              context.tr('Connected'),
            ...connectedGroups.map((group) => group.displayName),
          ].join(' · '),
        ),
        Text(
          context.tr(
            'Tap Connect to find and connect both earbuds automatically. You can also pick devices manually below.',
          ),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
        if (connectedGroups.isNotEmpty)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < connectedGroups.length; i++) ...[
                DeviceRow(
                  group: connectedGroups[i],
                  cardMargin: EdgeInsets.zero,
                  onPairCombineChanged: (pairKey, combined) =>
                      wearablesProvider.setStereoPairKeyCombined(
                    pairKey: pairKey,
                    combined: combined,
                  ),
                ),
                if (i < connectedGroups.length - 1)
                  const SizedBox(height: 8),
              ],
            ],
          ),
        if (_autoConnectError case final error?)
          DeviceConnectionError(message: error),
        ConnectionActions(
          deviceName: 'OpenEarable',
          connected: count > 0,
          connecting: _autoConnecting,
          disabled: locked,
          onConnect: _connectOpenEarableAutomatically,
          onDisconnect: _disconnectAllWearables,
          onCancel: _cancelAutoConnect,
        ),
        if (inFlight) const LinearProgressIndicator(),
      ],
    );
  }

  Widget _buildSectionHeader(
    BuildContext context, {
    required String title,
    required int count,
    Widget? trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Row(
        children: [
          Text(
            context.tr(title),
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 8),
          _StatusPill(label: '$count'),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: trailing,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyCard(
    BuildContext context, {
    required String title,
    required String subtitle,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: const Icon(Icons.info_outline),
        title: Text(context.tr(title)),
        subtitle: Text(context.tr(subtitle)),
      ),
    );
  }

  Widget _buildOpenEarableFilterToggle(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Device name filter',
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 6),
        InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: _editDeviceNameFilterText,
          child: Container(
            constraints: const BoxConstraints(minWidth: 78, maxWidth: 128),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: colorScheme.outlineVariant.withValues(alpha: 0.9),
              ),
            ),
            child: Text(
              _deviceNameFilterText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        Transform.scale(
          scale: 0.75,
          child: Switch.adaptive(
            value: _showOnlyOpenEarableDevices,
            onChanged: (value) {
              setState(() {
                _showOnlyOpenEarableDevices = value;
              });
            },
          ),
        ),
      ],
    );
  }

  Future<void> _editDeviceNameFilterText() async {
    var editedText = _deviceNameFilterText;
    final nextText = await showPlatformDialog<String>(
      context: context,
      builder: (dialogContext) => PlatformAlertDialog(
        title: const Text('Device name filter'),
        content: TextFormField(
          initialValue: editedText,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name contains'),
          textInputAction: TextInputAction.done,
          onChanged: (value) => editedText = value,
          onFieldSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          PlatformDialogAction(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          PlatformDialogAction(
            onPressed: () => Navigator.of(dialogContext).pop(editedText),
            child: const Text('Apply'),
          ),
        ],
      ),
    );

    final trimmedText = nextText?.trim();
    if (trimmedText == null || trimmedText.isEmpty || !mounted) {
      return;
    }

    setState(() {
      _deviceNameFilterText = trimmedText;
    });
  }

  Widget _buildTrailingWidget(
    DiscoveredDevice device, {
    required VoidCallback onConnect,
  }) {
    return SizedBox(
      width: 90,
      child: Align(
        alignment: Alignment.centerRight,
        child: _connectingDevices[device.id] == true
            ? const Padding(
                padding: EdgeInsets.only(right: 16),
                child: SizedBox(
                  height: 24,
                  width: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : PlatformTextButton(
                onPressed: onConnect,
                child: Text(context.tr('Connect')),
              ),
      ),
    );
  }

  String _deviceName(DiscoveredDevice device, {required bool isThisDevice}) {
    final name = device.name.trim();
    final displayName =
        name.isEmpty ? 'Unnamed device' : formatWearableDisplayName(name);

    if (isThisDevice) {
      return '$displayName (this device)';
    }

    return displayName;
  }

  String _emptyAvailableDevicesMessage() {
    if (_showOnlyOpenEarableDevices) {
      return 'No devices match "$_deviceNameFilterText".';
    }
    return _scanSnapshot.isScanning
        ? 'Make sure your wearable is turned on and nearby.'
        : 'Press scan again or pull to refresh.';
  }

  Future<void> _addThisDeviceToDiscovered() async {
    if (_thisDeviceEntry != null) return;
    DeviceProfile profile;
    try {
      profile = await DeviceProfile.fetch();
    } catch (_) {
      // Platforms without a device-info channel simply skip the entry.
      return;
    }
    if (!mounted) return;

    final thisDevice = DiscoveredDevice(
      id: profile.deviceId,
      name: profile.displayName,
      manufacturerData: Uint8List(0),
      rssi: 0,
      serviceUuids: const [],
    );

    setState(() {
      _thisDeviceEntry = thisDevice;
    });
  }

  Future<void> _connectToThisDevice(BuildContext context) async {
    final device = _thisDeviceEntry;
    if (device == null) return;
    if (_connectingDevices[device.id] == true) return;

    setState(() {
      _connectingDevices[device.id] = true;
    });

    try {
      final wearable = await ThisDeviceWearable.create(
        disconnectNotifier: WearableDisconnectNotifier(),
      );
      if (!context.mounted) return;
      context.read<WearablesProvider>().addWearable(wearable);
      context.read<SensorRecorderProvider>().addWearable(wearable);
    } finally {
      if (context.mounted) {
        setState(() {
          _connectingDevices.remove(device.id);
        });
      }
    }
  }

  Future<void> _connectToDevice(
    DiscoveredDevice device,
    BuildContext context,
  ) async {
    if (_connectingDevices[device.id] == true) return;

    setState(() {
      _connectingDevices[device.id] = true;
    });
    final connector = context.read<WearableConnector>();

    try {
      logger.i('Manual connection requested: ${device.name} (${device.id})');
      if (_scanSnapshot.isScanning && !_autoConnecting) {
        await ConnectDevicesScanSession.stopScanning();
      }
      logger.i('Starting wearable initialization: ${device.id}');
      await connector.connect(device);
      logger.i('Wearable initialization complete: ${device.id}');
      ConnectDevicesScanSession.removeDiscoveredDevice(device.id);
    } catch (e, stackTrace) {
      if (_isAlreadyConnectedError(e, device)) {
        logger.i(
          'Device ${device.id} already connected. Attempting stale-connection recovery.',
        );
        final recovered = await _recoverFromStaleConnectionState(
          device: device,
          connector: connector,
        );
        if (recovered) {
          ConnectDevicesScanSession.removeDiscoveredDevice(device.id);
          return;
        }

        logger.i(
          'Stale-connection recovery failed for ${device.id}. Refreshing connected system devices.',
        );
        await _pullConnectedSystemDevices();
        ConnectDevicesScanSession.removeDiscoveredDevice(device.id);
        return;
      }

      final message = WearableManager().deviceErrorMessage(e, device.name);
      logger.e(
        'Failed to connect to device: ${device.name}, error: $message\n$stackTrace',
      );
      if (context.mounted) {
        if (_autoConnecting) {
          setState(() {
            _autoConnectError = message;
            _autoConnecting = false;
          });
        } else {
          showPlatformDialog(
            context: context,
            builder: (dialogContext) => PlatformAlertDialog(
              title: const Text('Connection Error'),
              content: Text(message),
              actions: [
                PlatformDialogAction(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _connectingDevices.remove(device.id);
        });
      }
    }
  }

  bool _isAlreadyConnectedError(Object error, DiscoveredDevice device) {
    try {
      final message = WearableManager().deviceErrorMessage(error, device.name);
      return message.toLowerCase().contains('already connected');
    } catch (_) {
      return error.toString().toLowerCase().contains('already connected');
    }
  }

  Future<void> _pullConnectedSystemDevices() async {
    if (!mounted) {
      return;
    }
    try {
      await context.read<WearableConnector>().connectToSystemDevices();
    } catch (error, stackTrace) {
      logger.w('Failed to pull connected system devices: $error\n$stackTrace');
    }
  }

  Future<bool> _recoverFromStaleConnectionState({
    required DiscoveredDevice device,
    required WearableConnector connector,
  }) async {
    // Skip stale connection recovery on web platform
    if (kIsWeb) {
      return false;
    }

    try {
      await UniversalBle.disconnect(device.id);
    } catch (error, stackTrace) {
      logger.d(
        'Low-level disconnect attempt for ${device.id} failed during stale recovery: $error\n$stackTrace',
      );
    }

    if (await _retryConnectorConnect(device: device, connector: connector)) {
      return true;
    }

    try {
      await UniversalBle.connect(device.id);
      await UniversalBle.connectionStream(
        device.id,
      ).firstWhere((isConnected) => isConnected).timeout(Duration(seconds: 2));
    } catch (error, stackTrace) {
      logger.d(
        'Low-level connect probe for ${device.id} did not complete during stale recovery: $error\n$stackTrace',
      );
    } finally {
      try {
        await UniversalBle.disconnect(device.id);
      } catch (error, stackTrace) {
        logger.d(
          'Low-level disconnect probe for ${device.id} failed during stale recovery: $error\n$stackTrace',
        );
      }
    }

    await Future<void>.delayed(Duration(milliseconds: 250));
    return _retryConnectorConnect(device: device, connector: connector);
  }

  Future<bool> _retryConnectorConnect({
    required DiscoveredDevice device,
    required WearableConnector connector,
  }) async {
    try {
      await connector.connect(device);
      return true;
    } catch (error, stackTrace) {
      logger.d(
        'Connector retry for ${device.id} failed during stale recovery: $error\n$stackTrace',
      );
      return false;
    }
  }

  @override
  void dispose() {
    ConnectDevicesScanSession.notifier.removeListener(_scanSnapshotListener);
    super.dispose();
  }
}

class _StatusPill extends StatelessWidget {
  final String label;

  const _StatusPill({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Theme.of(
          context,
        ).colorScheme.primaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(
          context,
        ).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }
}
