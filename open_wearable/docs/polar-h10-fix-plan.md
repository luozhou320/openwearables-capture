# Polar H10 采集修复执行计划

作者：ClawsGO Science Agent　日期：2026-11-13　适用分支：`feat/session-clock-elastech-monitor`（改动尚未提交）

## 0. 目标与范围

本计划只修改 Polar H10 这条链路，让 H10 数据能与 OpenEarable、ElasTech 在同一时间轴上对齐。完成后应满足：

1. H10 每次连接后都设置一次设备时钟，并把设置结果写入数据。
2. 在 ECG 之外同时采集 ACC，用于跺脚（heel-drop）事件对时。
3. 每批 ECG/ACC 数据都带有手机原生层接收时间；Dart 会话时钟、Android 单调时钟和手机 Unix 时间之间有定期锚点，可以互相换算。
4. 跑步中断线后能自动重连、重设时钟、重新开流，并在数据中标出断线区段。
5. ECG/ACC 逐样本写入独立 CSV，分析时不需要再解析 JSON。

**不在本次范围内（不要改）：**
- OpenEarable 的 `isTimeSynchronized` 占位实现、ElasTech 解码与 USB 逻辑、麦克风相关代码。
- `third_party/` 下的上游包。
- 不执行 `git commit`/`git push`，不删除任何已有文件。

## 1. 已核实的 SDK 事实（polar-ble-sdk 8.3.0 源码）

| 事实 | 出处 |
|---|---|
| `suspend fun setLocalTime(identifier: String, dateAndTime: LocalDateTime)`，需要 `FEATURE_POLAR_DEVICE_TIME_SETUP` | `PolarBleApi.kt:340` |
| **H10 不支持读回时间**，`getLocalTime`/`getLocalTimeWithZone` 不能用于 H10 | `PolarBleApi.kt:344` 注释 |
| `setLocalTime` 精确到毫秒，并用 `ZoneId.systemDefault()` 写入时区偏移；同时尝试设置 UTC 系统时间，失败会被忽略 | `PolarTimeUtils.kt:48-64`，`BDBleApiImpl.kt:513-548` |
| 设备时间戳是 2000-01-01 起的纳秒数；设成本地时间后，时间戳按本地时钟计 | `documentation/TimeSystemExplained.md:8,23-24` |
| H10 关机后时间重置为 2019-01-01，即 `599616000000000000` ns | `TimeSystemExplained.md:16,28` |
| `fun startAccStreaming(identifier, sensorSetting): Flow<PolarAccelerometerData>`；样本字段为 `timeStamp: Long`（ns）、`x/y/z: Int`（mG，含重力） | `PolarOnlineStreamingApi.kt:115`，`model/PolarAccelerometerData.kt` |
| H10 ACC：25/50/100/200 Hz，量程 2/4/8 G；ECG 130 Hz，单位 µV | `documentation/products/PolarH10.md:12-13` |
| 对同一台设备的 SDK 调用必须串行：上一个调用返回后再发下一个 | `documentation/SyncImplementationGuideline.md:63` |
| ECG/ACC 流必须由 App 主动停止，否则 H10 会一直开机耗电，直到电池耗尽 | `documentation/KnownIssues.md:37` |
| 取消 Flow 收集时，SDK 在会话仍打开的情况下发送 `stopMeasurement` | `BDBleApiImpl.kt:2801-2810` |
| `startEcgStreaming`/`requestStreamSettings` 是协程接口（`suspend` / `Flow`），现有代码用法正确 | `PolarOnlineStreamingApi.kt:54,102` |

## 2. 当前代码中的问题（按优先级）

| # | 问题 | 位置 |
|---|---|---|
| P1 | 没有调用 `setLocalTime`，功能集中也没有 `FEATURE_POLAR_DEVICE_TIME_SETUP`；ECG 时间戳从 2019-01-01 开机时刻起算 | `PolarSdkBridge.kt:54-59` |
| P2 | 没有 ACC 流 | `PolarSdkBridge.kt` 全文 |
| P3 | `host_monotonic_ns`（`elapsedRealtimeNanos`，即 CLOCK_BOOTTIME）与 Dart `CaptureSessionClock`（`Stopwatch`）之间没有换算锚点；CSV 中的 `elapsed_us` 是数据经事件通道跳转后在 Dart 侧取的时间 | `PolarSdkBridge.kt:42-46`，`research_capture.dart:383,401` |
| P4 | SDK 调用没有串行化：HR 开流、ECG 设置请求、ECG 开流可能在不同协程里同时发出 | `PolarSdkBridge.kt:89-137` |
| P5 | `setAutomaticReconnection(false)`；断线后 `identifier = null`，即使 SDK 重连，`deviceConnected` 也会被 `identifier != deviceId` 过滤掉 | `PolarSdkBridge.kt:60,67,77` |
| P6 | `disconnect` 方法在真正断开之前就手动发出 `disconnected`，之后 SDK 回调发出的那条被过滤；记录的时间早于实际断开时刻 | `PolarSdkBridge.kt:169-175` |
| P7 | `close()` 在 `scope.cancel()` 后立即 `api.shutDown()`，SDK 的停流任务可能来不及执行，H10 会持续开流耗电 | `PolarSdkBridge.kt:186-189` |
| P8 | ECG 整批写入 `values_json`，`timestamp_ns` 不在独立列中；数据量大时不便分析 | `research_capture.dart:400-408` |

## 3. 执行任务

按 T1 → T9 顺序执行。每个任务结束后运行第 4 节的检查命令，全部通过再进行下一个。

### T1　Kotlin：设备操作串行化与连接后设时钟

文件：`android/app/src/main/kotlin/edu/kit/teco/openwearables/PolarSdkBridge.kt`

1. 在 `client()` 的功能集中加入 `PolarBleApi.PolarBleSdkFeature.FEATURE_POLAR_DEVICE_TIME_SETUP`。
2. 新增 `private val deviceOps = kotlinx.coroutines.sync.Mutex()`。之后所有向 H10 发命令的调用都放在 `deviceOps.withLock { ... }` 内执行，包括 `setLocalTime`、`requestStreamSettings`、开流（见 T2）和 `getAvailableOnlineStreamDataTypes`。HR 走标准心率服务，不需要加锁。
3. 新增状态字段：`timeSetupReady`、`deviceTimeSet: Boolean?`、`connectionSegment: Int`（初始 0，每次 `deviceConnected` 加 1）。
4. 在 `bleSdkFeatureReady` 收到 `FEATURE_POLAR_DEVICE_TIME_SETUP` 时，启动一个协程，在锁内执行：
   ```kotlin
   val zone = java.time.ZoneId.systemDefault()
   val monoBefore = SystemClock.elapsedRealtimeNanos()
   val unixBefore = System.currentTimeMillis()
   val local = java.time.LocalDateTime.now(zone)
   client.setLocalTime(id, local)          // 失败时捕获异常，不要中断连接
   val monoAfter = SystemClock.elapsedRealtimeNanos()
   val unixAfter = System.currentTimeMillis()
   ```
   成功或失败都发出 `time_set` 事件，字段见第 5 节。**不要调用 `getLocalTime`**，H10 不支持读回。
5. 开流（T2）必须等到时钟设置这一步结束（无论成功还是失败）之后才执行。实现方式：`startStreamsIfRequested()` 的条件里加上 `deviceTimeSet != null`。设置失败时照常开流，但 `time_set.ok=false` 会写入数据，供分析时识别。
   兜底：如果 `FEATURE_POLAR_ONLINE_STREAMING` 就绪后 10 秒内 `FEATURE_POLAR_DEVICE_TIME_SETUP` 仍未就绪，置 `deviceTimeSet = false`，发出 `time_set`（`ok: false`，`error: "time_setup_feature_not_ready"`），然后继续开流，避免永远等不到。
6. 已在开流时不要重设时钟，否则时间戳会在流中间跳变。只在每次（重新）连接后设置一次。

### T2　Kotlin：同时开 ECG 和 ACC

同一文件。

1. 把 `startEcgIfRequested()` 改名为 `startStreamsIfRequested()`，`ecgRequested` 改名为 `streamsRequested`；新增 `private var acc: Job? = null`。
2. 新增一个"开流编排"协程，整个编排过程持有 `deviceOps` 锁，按下列顺序执行。注意：持锁的是编排协程；ECG/ACC 的 `collect` 各自运行在独立的 `Job` 中，**不能**持锁，否则锁永远不会释放。编排协程在第 5 步启动 ACC 任务后立即释放锁。
   1. 读取 `getAvailableOnlineStreamDataTypes(id)`，检查 ECG 和 ACC 都在其中；缺哪个就为哪个发出 `error`（`stream` 字段为 `ECG` 或 `ACC`），另一个照常开。
   2. `requestStreamSettings(id, ECG).maxSettings()` → 发出 `stream_settings`（`stream: "ECG"`）→ 启动 ECG 收集任务 `ecg = scope.launch { ... collect { ... } }`。
   3. 等待 ECG 第一批数据到达，最多等 3 秒（用 `CompletableDeferred<Unit>` 在第一批时 `complete`，`withTimeoutOrNull(3000)` 等待）。这样可以保证 ECG 的开流命令已被设备处理完，再发下一个命令。
   4. `val available = requestStreamSettings(id, ACC)`。对 `available.settings` 中的**每一个**键取值：`SAMPLE_RATE` 取 200，`RANGE` 取 8，其余键（如 `RESOLUTION`、`CHANNELS`）取该键可选值中的最大值；若 200 或 8 不在可选值中，同样取最大值。用 `PolarSensorSetting(Map<PolarSensorSetting.SettingType, Int>)` 构造（`PolarSensorSetting.kt:61`）。发出 `stream_settings`（`stream: "ACC"`），同时写入可选值 `available` 和**实际使用的**设置 `selected`。ECG 的 `stream_settings` 也改成同样的两个字段。
   5. 启动 ACC 收集任务：
      ```kotlin
      client.startAccStreaming(id, accSettings).collect { data ->
        emit("acc", mapOf("connection_segment" to connectionSegment,
          "batch_index" to accBatch++,
          "samples" to data.samples.map { mapOf(
            "timestamp_ns" to it.timeStamp, "x_mg" to it.x, "y_mg" to it.y, "z_mg" to it.z) }))
      }
      ```
3. ECG 事件同样加上 `connection_segment` 和 `batch_index`（每个连接区段从 0 开始计数）。
4. 每个收集任务用 `try/catch` 包住：`CancellationException` 继续抛出；其他异常发出 `error`（带 `stream`），并在 `finally` 中发出 `stream_stopped`（字段：`stream`、`reason` 取值 `cancelled` / `error` / `completed`）。
5. `setRecording(false)` 时取消 `ecg` 和 `acc` 两个任务。
6. 保留 `filterIsInstance<EcgSample>()`。

### T3　Kotlin：原生时间字段与时钟锚点通道

1. `PolarSdkBridge.emit()` 中，每个事件除现有的 `host_monotonic_ns` 外，再加 `host_unix_ns = System.currentTimeMillis() * 1_000_000L`。两个值在 `emit()` 被调用时立即读取，保持在 `scope.launch` 之前（现有写法已经如此，不要挪到 launch 里面）。
2. 在 `MainActivity.kt` 新增一个方法通道 `edu.kit.teco.openWearable/host_clock`，方法名 `anchor`，返回：
   ```kotlin
   val m0 = SystemClock.elapsedRealtimeNanos()
   val unixMs = System.currentTimeMillis()
   val m1 = SystemClock.elapsedRealtimeNanos()
   result.success(mapOf("host_monotonic_ns" to (m0 + (m1 - m0) / 2),
     "host_monotonic_spread_ns" to (m1 - m0), "host_unix_ns" to unixMs * 1_000_000L))
   ```
   该通道与 Polar 无关，H10 未连接时也要能用。

### T4　Kotlin：自动重连、断开事件与关闭流程

1. `setAutomaticReconnection(true)`。
2. 把"用户想连接的设备" `targetId` 与"当前已连接" `connected` 分开：
   - `connect`：设置 `targetId = id`、`userDisconnect = false`，再调用 `connectToDevice`。
   - `deviceConnected`：只要 `deviceId == targetId` 就接受；`connectionSegment++`、`deviceTimeSet = null`、`onlineReady = false`、`timeSetupReady = false`，ECG/ACC 批次计数清零；发出 `connected`（带 `connection_segment`）。随后功能就绪回调会依次触发 T1 设时钟和 T2 开流（`streamsRequested` 仍为 true 时）。
   - `deviceDisconnected`：取消 `hr`/`ecg`/`acc` 任务；若 `userDisconnect` 为 true，发出 `disconnected` 并清空 `targetId`；否则发出 `connection_lost`（带 `connection_segment` 和 `info` 中的断开原因），**保留** `targetId`，等待 SDK 重连。
3. `disconnect` 方法：设置 `userDisconnect = true`、`streamsRequested = false`，取消三个任务，调用 `disconnectFromDevice(targetId)`；**不要**再手动 `emit("disconnected")`，由回调发出。若 2 秒内没有收到回调（设备早已不在），用一个超时协程补发一次 `disconnected`，字段 `inferred: true`。
4. `close()`：先把 `streamsRequested` 设为 false 并取消 `ecg`/`acc`，再对 `targetId` 调用 `disconnectFromDevice`，最后 `scope.cancel()` 和 `api?.shutDown()`。依据：KnownIssues 中"ECG/ACC 流必须由 App 主动停止"。
5. 保留现有的单设备限制：`connect` 时若 `targetId != null` 仍报错 "Disconnect the current Polar device first."
6. 原来的 `identifier` 字段由 `targetId` 取代；`emit()` 中的 `device` 字段改用 `targetId`，`bleSdkFeatureReady` 中的设备过滤也改为与 `targetId` 比较，并要求 `connected == true`。

### T5　Dart：`PolarSdkController`

文件：`lib/models/polar_sdk_controller.dart`、`lib/widgets/sensors/local_recorder/research_dashboard.dart`

1. 把 `recordEcg` 改名为 `recordWaveforms`（默认 true），表示同时录 ECG 和 ACC。`setRecording` 发给原生层的参数改为 `{'streams': active && recordWaveforms}`，Kotlin 端 `setRecording` 读取 `streams` 键（同步修改 T2 中的 `streamsRequested` 赋值）。
2. `research_dashboard.dart:297-304` 的开关：标题改为 `H10 raw ECG + ACC`，副标题改为 `Request ECG (130 Hz) and ACC (200 Hz) during recording; HR and RR remain enabled.`，绑定 `recordWaveforms`。
3. 新增公开字段：`bool reconnecting`、`bool? deviceTimeSet`、`Map<String, dynamic>? lastTimeSet`、`Map<String, Map<String, dynamic>> streamSettings`、`int connectionSegment`。
4. `acceptEvent` 增加分支：
   - `connected`：`reconnecting = false`；读取 `connection_segment`。
   - `connection_lost`：`connected = false`，`reconnecting = true`，**不清空** `deviceId`；`error = 'H10 connection lost; reconnecting…'`。
   - `disconnected`：`reconnecting = false`（其余保持原逻辑）。
   - `time_set`：`deviceTimeSet = event['ok'] == true`，`lastTimeSet = event`。
   - `stream_settings`：`streamSettings[event['stream']] = event`。
   - `acc`：与 `ecg` 一样不触发 `_notify()`（修改 `acceptEvent` 末尾的判断，用集合 `{'ecg', 'acc'}`）。
5. `connect()` 开始时重置 `reconnecting`、`deviceTimeSet`、`lastTimeSet`、`streamSettings`。
6. `metadata` 增加：`requested_streams`（`['HR','RR','ECG','ACC']` 或 `['HR','RR']`）、`device_time_set`、`time_set`、`stream_settings`、`connection_segment`。`hardware_validated` 保持 `false`，等第 6 节真机验收通过后再由人工改。注意 `metadata` 只是录制开始时的快照；时钟设置和流设置以 CSV 中的事件行为准。
7. 研究面板 H10 状态行（`research_dashboard.dart:223-227`）：
   - `reconnecting` 时显示 `Reconnecting…`。
   - 已连接时在电量后追加 ` · clock set` 或 ` · clock NOT set`（`deviceTimeSet == null` 时不显示）。

### T6　Dart：`ResearchCapture` 写入格式

文件：`lib/models/research_capture.dart`

1. **逐样本波形文件。** 收到 `ecg` / `acc` 事件时，分别写入会话目录下的 `polar_ecg.csv`、`polar_acc.csv`，每个样本一行：
   ```
   polar_ecg.csv: elapsed_us,host_monotonic_ns,host_unix_ns,connection_segment,batch_index,sample_index,device_timestamp_ns,ecg_uv
   polar_acc.csv: elapsed_us,host_monotonic_ns,host_unix_ns,connection_segment,batch_index,sample_index,device_timestamp_ns,x_mg,y_mg,z_mg
   ```
   - `elapsed_us`、`host_monotonic_ns`、`host_unix_ns` 是整批的接收时间，同一批内各样本重复同一个值；`sample_index` 是批内序号，从 0 开始。
   - `device_timestamp_ns` 原样写 SDK 的值，不做任何换算。
   - 文件在第一次收到对应批次时用 `File(...).create(exclusive: true)` 创建并打开 `IOSink`；表头只写一次。
   - 两个 sink 都要像主 CSV 一样挂 `done.catchError`，出错时设置 `_writeFailed = true` 并上报遥测。
   - `_close()` 中在关闭主 sink 之后、写清单之前 `flush()` + `close()` 这两个 sink。清单的 `files` 列表会自动包含它们。
2. **主 CSV 中的批次摘要。** 不再把整批样本写进 `research_observations.csv`。改为每批写一行事件 `polar_sdk_ecg_batch` / `polar_sdk_acc_batch`，`values_json` 只含：`connection_segment`、`batch_index`、`n`、`first_timestamp_ns`、`last_timestamp_ns`、`host_monotonic_ns`、`host_unix_ns`。
3. **其他 Polar 事件**（`time_set`、`stream_settings`、`stream_stopped`、`connection_lost`、`connected`、`disconnected`、`error` 等）沿用现有 `polar_sdk_$type` 写法，整条事件放入 `values_json`。HR 行保持不变。
4. **时钟锚点。** 新增：
   ```dart
   Future<void> recordClockAnchor(
     String label,
     Future<Map<String, dynamic>> Function() readAnchor,
   ) async {
     final before = _clock.elapsedMicroseconds;
     final anchor = await readAnchor();
     final after = _clock.elapsedMicroseconds;
     _write(before, DateTime.now().microsecondsSinceEpoch, 'clock_anchor',
         valuesJson: jsonEncode({'label': label, 'elapsed_us_before': before,
           'elapsed_us_after': after, ...anchor}));
   }
   ```
   `readAnchor` 抛异常时写一行 `clock_anchor_failed`（`values_json` 含 `label` 和错误文本），不要让录制失败。
5. **遥测。**
   - `acc`：`_telemetry?.observe(device, 'ACC', 每个样本的模长 sqrt(x²+y²+z²), samples: n, elapsedUs: ...)`。
   - `time_set` 且 `ok != true`：`reportError('Polar device time was not set')`。
   - `connection_lost`：`reportError('Polar connection lost during recording: $device')`。
6. **清单。** `schema_version` 改为 3。`clock_notes` 增加或修改以下键（英文，与现有风格一致）：
   - `host_monotonic_ns`：`Android SystemClock.elapsedRealtimeNanos (CLOCK_BOOTTIME), read in native code when the Polar SDK delivered the batch`
   - `host_unix_ns`：`Android System.currentTimeMillis at the same moment, millisecond resolution`
   - `clock_anchor`：`Rows pairing elapsed_us with host_monotonic_ns and host_unix_ns; use them to map between clock domains`
   - `polar_device_timestamp_ns`：`Polar SDK timestamp, ns since 2000-01-01 on the sensor clock set by setLocalTime (local wall time per Polar docs, unverified on hardware); see polar_sdk_time_set rows`（替换原 `polar_ecg_timestamp_ns`）
   - `polar_connection_segment`：`Increments on every (re)connection; device timestamps are only continuous within one segment`
7. 保留 `observeExternal` 中"合成数据与真实数据不能混用"的检查。

### T7　Dart：录制流程中写入时钟锚点

文件：`lib/view_models/sensor_recorder_provider_io.dart`

1. 新增 `static const _hostClock = MethodChannel('edu.kit.teco.openWearable/host_clock');` 和 `Timer? _clockAnchorTimer;`。
2. 新增 `Future<void> _anchor(String label)`：仅在 `Platform.isAndroid && !isDemoSession` 时调用 `_researchCapture?.recordClockAnchor(label, () async => Map<String, dynamic>.from(await _hostClock.invokeMethod('anchor') as Map))`。
3. 写入时机：
   - `startRecording` 中，`ResearchCapture.start` 返回后、启动各录制器之前：`await _anchor('session_start')`。
   - 同一位置启动 `Timer.periodic(30 s, (_) => unawaited(_anchor('periodic')))`。
   - `_closeResearchCapture` 中，在 `setRecording(false)` 之前取消计时器并 `await _anchor('session_stop')`。
   - 启动失败的 `catch` 分支和 `dispose` 中也要取消计时器。
4. 不改 OpenEarable 的 `wearable_time_sync_*` 标记逻辑（不在本次范围）。

### T8　测试

文件：`test/models/polar_sdk_capture_test.dart`（修改），可另建 `test/models/polar_clock_anchor_test.dart`。所有测试用假事件，不依赖硬件。

1. 更新现有测试：ECG 样本断言改到 `polar_ecg.csv`（检查表头、`123456789012345678`、`-321`、`sample_index` 0/1）；主 CSV 中应有 `polar_sdk_ecg_batch` 行且**不含**样本数组。第 84-96 行按流名查找事件的逻辑改为 `HR → polar_sdk_hr`、`ECG → polar_sdk_ecg_batch`、`ACC → polar_sdk_acc_batch`。
2. 新增：`acc` 批次写入 `polar_acc.csv`，x/y/z 列正确，遥测中出现 `ACC` 流且样本数正确。
3. 新增：`time_set` 的 `ok:false` 使清单 `state` 为 `completed_with_errors`；`ok:true` 时 CSV 中有 `polar_sdk_time_set` 行且控制器 `deviceTimeSet == true`。
4. 新增：`connection_lost` → 控制器 `connected == false`、`reconnecting == true`、`deviceId` 保留；随后 `connected`（`connection_segment: 2`）→ `reconnecting == false`。
5. 新增：`recordClockAnchor` 用假的 `readAnchor` 写出 `clock_anchor` 行，`elapsed_us_before <= elapsed_us_after`；`readAnchor` 抛异常时写出 `clock_anchor_failed`，录制仍能正常关闭。
6. 新增：清单 `schema_version == 3`，`clock_notes` 含第 T6.6 节列出的键。
7. 现有的演示模式测试（`synthetic and physical event sources cannot be mixed` 等）必须继续通过。

### T9　文档

在 `docs/research-capture.md` 末尾新增一节"2026-11-xx Polar H10 时钟与 ACC"，用中文写清：改了什么、新增的两个 CSV 文件和列含义、`clock_anchor` 的用途、`schema_version` 升为 3、哪些内容仍待真机验证（第 6 节）。如重新打包 APK，按现有惯例记录版本号、包名和 SHA-256，版本名用 `1.6.0-research.4`，并沿用打包 research.3 时的方式设置版本名、递增 versionCode（`android/app/build.gradle` 中 `versionCode = customVersionCode`，`versionName = flutter.versionName`），保证能覆盖安装、不需要卸载旧版。

## 4. 每个任务完成后的检查

**环境（2026-11-13 已在本机配好并验证）：**
- Flutter 必须用 **3.47.4**，即项目 `.flutter_version` 固定的版本，位于 `~/development/flutter-3.47.4`。`~/flutter` 里的 3.50.0 **不能用**：它要求 Gradle ≥ 9.3.1 和 AGP 9，项目当前是 Gradle 8.14 / AGP 8.12.1，升级不在本次范围内。
- JDK 21 位于 `~/development/jdk-21.0.13+9`，已通过 `flutter config --jdk-dir` 设好。不能用 JDK 17（`mcumgr_flutter` 插件要求 Java 21），也不能用 Android Studio 自带的 JDK 25（Gradle 8.14 不支持）。
- `flutter pub get` 在 3.47.4 下会改写 `pubspec.lock` 中两处由 SDK 固定的条目（`test_api` 0.7.14→0.7.12，删除 `listen`）。下面的命令都带 `--no-pub`，不会触发；不要为本次任务改依赖。

在 `open_wearable/` 目录下运行：

```bash
export PATH="$HOME/development/flutter-3.47.4/bin:$PATH"
flutter --version                   # 确认 3.47.4
dart format <本次改动或新建的 .dart 文件>   # 只格式化自己改过的文件，不要对整个 lib/ test/ 运行
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub --target-platform android-arm64
```

**改动前基线（2026-11-13，本机实测）：**

| 检查 | 结果 |
|---|---|
| `flutter analyze --no-pub` | 24 条 info，全部在 `third_party/`；`lib/` 和 `test/` 中 0 条。改完后 `lib/`、`test/` 仍须为 0 条 |
| `flutter test --no-pub` | 167 项全部通过 |
| `flutter build apk --debug --no-pub --target-platform android-arm64` | 成功，产物 `build/app/outputs/flutter-apk/app-debug.apk` |

只有 T1–T4 改 Kotlin，Kotlin 没有单元测试，以 APK 编译通过为准。`build/app/outputs/flutter-apk/` 下已有的 `openwearables-research-*.apk` 是之前交付的版本，不要删除或覆盖。

## 5. 原生 → Dart 事件字段（新增或修改的部分）

所有事件都有：`event`、`device`、`source: "polar_sdk_8.3.0"`、`host_monotonic_ns`、`host_unix_ns`。

| `event` | 额外字段 |
|---|---|
| `connected` | `name`、`connection_segment` |
| `time_set` | `ok`（bool）、`requested_local`（ISO-8601 本地时间字符串）、`zone_id`、`utc_offset_minutes`、`host_monotonic_ns_before/after`、`host_unix_ms_before/after`、`connection_segment`、`error`（失败时） |
| `stream_settings` | `stream`（`ECG`/`ACC`）、`available`、`selected`、`connection_segment` |
| `ecg` | `connection_segment`、`batch_index`、`samples: [{timestamp_ns, uv}]` |
| `acc` | `connection_segment`、`batch_index`、`samples: [{timestamp_ns, x_mg, y_mg, z_mg}]` |
| `stream_stopped` | `stream`、`reason`（`cancelled`/`error`/`completed`）、`connection_segment` |
| `connection_lost` | `connection_segment`、`reason`（`PolarBleDisconnectInfo` 的文字描述） |
| `disconnected` | `inferred`（仅超时补发时为 true） |
| `error` | `stream`（可选）、`message` |

`hr` 事件保持现有字段不变。

## 6. 真机验收（H10 到货后，由研究人员执行）

App 改完只能证明编译和逻辑正确。以下项目必须在 S24 Ultra + H10 上确认，结果写进 `docs/research-capture.md`：

1. **时钟设置是否生效。** 连接并开始录制后，取 `polar_ecg.csv` 第一批的 `device_timestamp_ns`，换算 `Δ = (device_timestamp_ns + 946684800×10⁹) − host_unix_ns`：
   - |Δ| < 1 s：H10 按 UTC 计时；
   - Δ ≈ +8 h（与 `utc_offset_minutes` 一致）：按本地时间计时，与官方文档一致；
   - 接近 2019-01-01：时钟设置没有生效，检查 `time_set` 行。
2. **ECG 与 ACC 能否同时开。** 录 10 分钟，确认两路都有数据；按 `device_timestamp_ns` 计算的采样率应约为 130 Hz 和 200 Hz，没有长时间中断。
3. **跺脚对时。** 佩戴全部设备，录制中每隔 2 分钟原地跺脚 3 次，同时点 App 的 sync marker。H10 ACC、耳机 IMU 和呼吸带都应能看到对应事件。
4. **断线重连。** 录制中把 H10 从胸带上取下约 10 秒再装回：CSV 中应依次出现 `connection_lost`、`connected`（segment +1）、`time_set`、`stream_settings`，ECG/ACC 继续写入。
5. **停止后 H10 是否关机。** 结束录制并断开后，把 H10 从胸带取下，约 1 分钟后指示灯应熄灭；再测一次"录制中直接从多任务界面划掉 App"。
6. **连续 55 分钟稳定性**：与耳机、呼吸带同时录完整一个会话，检查数据有无缺口、手机电量和发热。

全部通过后，再把 `metadata` 中的 `hardware_validated` 改为 `true`。

## 7. 离线对齐方法（供分析代码参考，不在 App 中实现）

1. **H10 设备时钟 → 手机 Unix 时间。** 对每个 `connection_segment`，取每批的 `(last_timestamp_ns, host_unix_ns)`，拟合 `host = a + b·device`，取所有点的下包络线（蓝牙传输只会让接收时间变晚，不会提前）。`b` 给出时钟漂移，`a` 给出偏移。该方法不依赖 `setLocalTime` 是否生效；`setLocalTime` 让时间戳本身可读，并能发现中途重启。
2. **Dart `elapsed_us` ↔ Android `host_monotonic_ns` ↔ Unix。** 用 `clock_anchor` 行做分段线性插值。`elapsed_us_after − elapsed_us_before` 是单次锚点的不确定度上限。
3. **与耳机对齐。** OpenEarable 的 SD 卡时间戳已是手机 Unix 时间，经第 1 步即可放到同一轴上；再用第 6 节第 3 项的跺脚事件检查残差，并用 H10 ACC 与耳机 IMU 的互相关做细调。
4. **HR/RR 没有设备时间戳**（蓝牙标准心率协议本身如此），只能用 `host_monotonic_ns`。需要逐拍精度时，从 `polar_ecg.csv` 自行检测 R 波。

## 8. 执行约束

- 只改第 3 节列出的文件；如果确实需要改其他文件，先在提交说明中写明理由。
- 不改动 `third_party/`、OpenEarable 时间同步逻辑和 ElasTech 逻辑。
- 不执行 `git commit`、`git push`、`git reset`、`git checkout -- .`；工作区里已有大量未提交的研究改动，不能丢。
- 不新增依赖。`kotlinx.coroutines.sync.Mutex` 已包含在现有的 `kotlinx-coroutines-android:1.10.2` 中，`java.time` 在 minSdk 33 上可直接使用。
- 代码注释和标识符用英文，风格与现有文件一致（简短、只写必要的说明）。
- 完成后汇报：每个任务改了哪些文件、第 4 节四条命令的实际输出摘要、与本计划不一致之处及原因。
