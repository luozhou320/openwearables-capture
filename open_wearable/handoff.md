# OpenWearables 三设备采集交接

更新时间：2026-12-05。供后续开发者 / AI Agent 接手使用。

## 0. 最新接手摘要（先读）

### 2026-12-05 深色仪器风改版（A+C 融合，并存构建，模拟验收完成）

- **用户要求颠覆性改版且不覆盖当前版本。** 双重保障：改版前基线已提交为 `4c95d32`（`feat/session-clock-elastech-monitor` 分支，手机上的稳定版 `edu.kit.teco.openWearable.research` 未被触碰）；改版在 `redesign/dark-instrument` 分支（提交 `310daef`），用 `OPENWEARABLES_REDESIGN_SIDE_BY_SIDE=1` 环境变量构建出**并存包** `edu.kit.teco.openWearable.research.redesign`（桌面名「OW 采集新版」），两版可同时安装互不影响。不带该环境变量构建则与稳定版同包名（会覆盖），务必注意。
- **设计来源**：先在真机上逐屏研究了 DJI Mimo（截图存 `asthma/OpenWearables-Capture/design-research/mimo/`），提炼出悬浮胶囊底栏＋独立常驻连接入口＋取景器式深色工作页＋管理操作弹层化；出了 3 套方案，用户选定 A（深色仪器风）+C（向导式首页）融合。
- **新外壳 `lib/widgets/capture_shell/`**：
  - `capture_shell_page.dart`：Scaffold + IndexedStack 3 个分区（采集/数据/设置），底部悬浮胶囊导航 + 右侧独立圆形连接按钮（任一输入可用时显示绿点）。连接按钮唤起「Manage devices」底部弹层：OpenEarable→`/connect-devices`、ElasTech/Polar→各自设备页、分隔线后「Sensor configuration & live data」→新路由 `/sensors`（旧 SensorPage，配置/实时数据/高级录制全部保留可达）。
  - `capture_home_page.dart`：就绪墙。受试者条（点击弹受试者/访视对话框）+ 2×2 设备磁贴（OpenEarable 连接数、Polar 实时 bpm、ElasTech 接收状态、音频开关，各带状态点，点击进对应页）+ Demo replay 开关 + 108dp 大圆开始按钮（就绪绿/录制红/未就绪灰）+ 提示文案。`canStart` 门控与后端一致；开始仍走 `showRecordingSessionScreen` 预备→提交两段流（逻辑复用自 LocalRecorderView，未改录制语义）。
  - `recordings_page.dart`：数据页，复用 LocalRecorder 文件夹卡片/分享/删除/打开。**切到数据 Tab 会自动刷新**（外壳持有 `ValueNotifier<int>` 信号，选中即自增，页面监听后重新拉取）——这是实机验收时抓到并修掉的真 bug：原先列表只在 initState 拉一次，录完切过去看不到新录制。
- **主题**：`AppTheme.instrumentTheme()`（`instrumentBackground #0B0E11` 等 tokens，绿色=就绪/红色=录制/蓝色=选中），`main.dart` 强制 dark。采集中控台（recording_session_screen）仅换底色与状态色常量，结构未动。
- **测试**：新增 `test/widgets/capture_shell_test.dart` 4 项（胶囊 Tab 切换、连接弹层条目、开始按钮门控＋演示开start进会话屏＋取消不提交、数据页切 Tab 自动刷新）；`test/widget_test.dart` 重写适配新外壳（旧 4-Tab 断言废弃，legacy index 3 → 设置区）。**全量 288 项通过，analyze 无 error/warning。** 两个测试基建要点：IndexedStack 非活跃子树对 finder 不可见（`debugVisitOnstageChildren`），断言数据页内容必须先切到该 Tab；`local_recorder_storage_io.dart` 的根目录 exists/create 已改为同步调用（与既有 listSync 一致），否则 fake-async 下刷新链路永远不完成。
- **实机验收（S24 Ultra，英文界面，仅演示回放）**：首启权限引导→就绪墙（无输入时开始按钮置灰、提示正确）→开 Demo replay 按钮变绿「All inputs ready」→3 秒倒计时预检屏（DEMO · SYNTHETIC 标记、Demo replay ✓ Ready）→采集中控台（合成 72 bpm、Target HR 分段、红色停止）→二次确认停止→回到就绪墙→**数据页无下拉即出现新录制**（自动刷新修复验证）。语言切换双向验证：Settings→Language 切简体中文全页即时生效（就绪墙/设置页文案完整），再切回 English。两次 demo 目录均核对 `data_source: synthetic_demo` 后删除，手机存储已清干净。
- 最终 APK：`build/app/outputs/flutter-apk/app-debug.apk`，200,905,706 字节，SHA-256 `08b95c3cc2f62a766aa5102618100db494ecba27f4ff9c3dfb58d0a9d30136cd`，以并存包安装（versionCode 785054）。稳定版 lastUpdateTime 保持 2026-12-05 17:07:22 未动。
- **用户新指令（2026-12-05）**：先把英文版做稳定、确认无 bug、功能正常，再完善中英文切换（切换功能本身已存在并验证）。中文版全页面走查留待英文版稳定后进行。

### 2026-12-05 晚：无线调试通道 + 演示回放自动关闭（提交 7308245）

- **调试通道改为 Wi-Fi，USB 口让给 DJI 接收器。** 原因：DJI Mic 手机版接收器要求手机处于 USB 主机模式，adb 要求设备模式，单口无法兼得（分线器显示"只能充电"即此原因，硬件限制）。实验室路由器开了 AP 客户端隔离（同 /20 网段 ARP 无应答），无线 adb 走不通；最终方案：**手机开热点 → Mac 连热点 → `adb connect <热点网关IP>:5555`**。已实测截图/安装/启动全部正常。注意：① `adb tcpip 5555` 手机重启后失效，需插 USB 重开一次；② 手机热点 IP 可能变，以 Mac 侧 `route -n get default` 的网关为准；③ 采集/调试期间 Mac 走手机流量。长时间采集供电：充电线插 DJI 接收器的直通充电口。
- **演示回放自动关闭**（`capture_home_page.dart`）：任一真实输入（双耳/腰带/Polar/音频）从无到有的边沿，自动把 Demo replay 弹回关闭并 SnackBar 提示（中英文案），防止连着真设备误录合成数据。仅在非录制/非预备时生效；用户之后手动重开视为明确选择，不再强关。真机验证：四设备在场重启 App，演示默认关、就绪墙随设备重连逐格变绿。自动化测试覆盖完整边沿链路（Polar 连接事件→开关关闭→提示→就绪保持→手动重开粘住）。**全量 289 项测试通过，analyze 0 error/warning。** APK SHA-256 `4d95a71f0167a840ffb1e5c6f3a42104628eb7d5903081bdfb6e956b011dd040`，已装并存包。
- 新发现（非本次改动引入）：App 冷启动后 Polar H10 与 ElasTech 不自动重连（双耳会），音频输入开关也不记忆，需要进各自设备页手动重连。真实采集 SOP 里要包含"开 App 后检查四格全绿"这一步；是否做自动重连留待与用户讨论。

### 2026-12-05 深夜：开机自动重连 + 音频记忆（提交 b501afe，已解决上条遗留）

- **`lib/models/startup_connection_restore.dart`（新）**：main.dart 创建 recorder 时挂载。被动监听 recorder 快照记忆——Polar 连接成功存设备 ID、ElasTech 连上存布尔、音频存开关+选中源（ID+名称）；启动时恢复：Polar `connect(上次ID)`、ElasTech `connectSmartH()`、音频 setEnabled+selectSource(记忆的源)+apply。已连接/连接中跳过，`isRecordingLocked` 时不动作，失败静默（磁贴如实显示）。腰带控制器由 main.dart 显式传入（recorder 的腰带 getter 仅 Android 非空，测试主机上为 null）。
- **音频磁贴三态**：Off / On+源名（绿）/ **Not detected（黄）**。判定用新增的 `isAudioInputSelected` / `isAudioInputSourceAvailable`（io+web 同步添加）：记忆中的源不在平台源列表时警示而不悄悄换源。就绪墙 initState/dispose 挂 `startAudioInputSourceRefresh`（**AudioInputController 源刷新已改引用计数**，与传感器配置页共存安全），3 秒轮询让 DJI 拔插即时反映。
- 测试：`test/models/startup_connection_restore_test.dart` 5 项（假 AudioInputPlatform；注意 ElasTech acceptEvent 需先发 `connecting` 再发 `connection_state` 才会 connected）。**全量 294 项通过，analyze 0/0。** APK SHA-256 `7c8ee4981fd848864c75d22ca56f8156a69f6f7d06fdc1d1f2a9adef81ee24ee`（经无线 adb 安装——USB 口当时已让给 DJI，装机走的是热点通道，恰好验证了无线方案的可行性）。
- **真机端到端验证**：手动连 Polar（设备 20630135）+ ElasTech（48:70:1E:79:79:CD）+ 音频 System Default → force-stop → 重开 16 秒后 Polar 77 bpm、ElasTech Receiving、音频 On 全部自动恢复（双耳走原有机制，一只先回）。注意：本次验证时 DJI 未插手机，故音频记忆的是 System Default；"记住 USB 源后拔掉→黄警"路径有 widget 测试覆盖，真机待 DJI 在场时顺带确认。

**尚未验收（与上一轮相同，继续有效）：** 真实 OpenEarable 双耳、ElasTech、Polar H10、DJI Mic 2 的全绿启动、正式启停、断流警告、长采及锁屏稳定性；未经用户确认不得开始真实受试者正式录制；`hardware_shared_clock=false`、`cross_device_accuracy_us=null` 结论不变，本次 UI 改版不提供硬件级同步证明。

### 2026-12-05 深夜②：首次真实四设备短录制 + 三个真机 bug 修复

应用户要求（四台设备在场、无受试者的台架测试）做了两段真实短录制，途中发现并修复三个只有真机才能暴露的问题。

**第一段录制（19:26:41，114.9 秒）**：就绪墙四格全绿、演示回放自动保持关闭 → 倒计时预检 5 项全 Ready 自动开录 → 采集中控制台心率实时、二次确认停止。落盘核对：`state=completed`、`data_source=physical_devices`、`write_failed=false`；ElasTech 20.0 Hz（n=2297）、Polar ACC 203.2 Hz（n=23076）、ECG 130.6 Hz（n=14819）、HR 1.0 Hz（n=114），全部 0 个 >2 秒接收断档；音频 WAV 48 kHz/立体声/16 bit、111.84 秒，与音频观测跨度（0.34→112.14 s）吻合。双耳 SD 会话左右均 `stopped_configuration_confirmed`（`file_write_verified=false`，SD 内容仍需 `tools/collect_sd_recordings.py` 回收核对）。

**真机发现并修复：**

1. **录制页 Device status 缺 ElasTech 行**：`liveDeviceHealth` 的门条件是 `belt.recording`——那只代表独立诊断日志（`startLog`），正式录制走 notificationStream 不置位，行被整行跳过。改为会话级锁存 `_sessionIncludesBelt`（startRecording 置位、停止清除），且腰带中途断连时行保留并显示 error。**顺带修了一个潜伏单位 bug**：断流 stale 判定用微秒减 `hostUnixNs`（纳秒），差值永为负，"2 秒无呼吸数据"警告实际永远不会触发；已改为统一到微秒再比较。
2. **双耳状态行重名**：两只耳机广播名都是 `OpenEarable-0AD3`，行名无法区分。元数据本有 `side` 字段，行名改为 `OpenEarable-0AD3 (left)/(right)`。
3. **音频源记忆自毁（重启丢 USB 源）**：恢复流程 `setEnabled(true)` 会先把选中置为 System Default 并同步通知 → 被动快照监听器立刻把记忆里的 USB 源覆盖成 default → 恢复随后读到 default 直接跳过。真机复现：重装后 DJI 在场却回落 System Default、prefs 里 USB 记忆已被改写。修复：恢复期间 `_restoring` 标志抑制快照写入 + 先读记忆再开开关（双保险）。E2E 验证：UI 选 USB-Audio → Apply → force-stop → 重开后音频磁贴自动恢复 `On / USB-Audio - Wireless …`。

**测试与构建**：新增 `test/models/live_device_health_test.dart` 3 项（会话含腰带才显示行 / stale 黄警 / 断连保留 error 行）+ 恢复回归 1 项（真实 recorder 接线复现"通知→快照"自毁路径；注意 acceptEvent 的 `connection_segment` 缺失会被当 stale 事件丢弃，测试事件必须带）。**全量 298 项通过，analyze 0 error/warning。** APK SHA-256 `002e335bea7aed308cefb0a9a12d0495ef82613ebcb0c512f29ee8b62f84ecd4`，已经无线 adb 装到手机（并存包）。

**第二段录制（19:49:59，58.2 秒）验证修复**：Device status 首次 5 行齐全（双耳带左右标注、ElasTech `Respiration data receiving`、Polar、USB-Audio），全部 Normal；停止后文件完整，各流零断档，WAV 10.6 MB ≈ 55 秒。

**仍未验收**：长采（>30 分钟）、锁屏稳定性、采集中拔 DJI 的黄警与断流警告真机表现、SD 卡内容回收核对；跨设备同步精度结论不变（`hardware_shared_clock=false`、`cross_device_accuracy_us=null`）。

### 2026-12-05 深夜③：真实采集硬性门控 + Live Data 独立 dock 页（提交 426bffd）

用户明确要求：**2 只 OpenEarable + ElasTech + Polar H10 + DJI Mic 缺一不可，且未录入受试者不允许开始录制**。此前门控只检查"已连接的设备是否就绪"，腰带缺席时会被静默跳过；无受试者的台架录制也被允许（当天上午两段验证录制就是无受试者跑的）。

- **`lib/models/required_capture_inputs.dart`（新）**：协议判定集中一处——`missingDevices()` 返回缺少项（`OpenEarable ×2` / `ElasTech` / `Polar H10` / `Audio input`，音频要求"已选源且源在场"）；`participantReady()` 要求已选受试者且有活动访视。演示回放是唯一豁免路径（合成数据有明确标记）。
- **两个开始入口共用同一判定**：就绪墙（capture_home_page）和 Sensors→Recorder 页（local_recorder_view）。就绪墙按钮置灰时逐项列出原因，优先级：缺少设备（`Missing: ElasTech · Polar H10`）→ 未选受试者 → 未开访视。`recording_controls.dart` 里另有一个直连 startRecording 的旧按钮，全工程无引用（死代码），未动。
- **Live Data 从 Sensors 页签抽出为 dock 第 2 个目的地**：Capture | Live Data | Data | Settings。新 `LiveDataPage` 直接内嵌 `SensorValuesPage`（自持 SensorDataProvider）；Sensors 页只剩 Configure/Recorder 两个页签，Apply Profiles 后经全局 `captureShellTabRequest` 通知外壳切到 Live Data 并 pop 返回。旧入口 `HomePage` 的 legacy 索引 3 现在映射到 Settings=3。
- **顺带修正**：recorder 的 `elastechBleInput` getter 原先非 Android 一律返回 null，连显式注入的实例也拿不到（测试主机上腰带永远"缺席"）；改为仅在需要懒创建时限定 Android，注入实例全平台可见。
- **测试**：新增"全设备在线但无受试者仍被拦→选受试者未开访视仍被拦→开访视后放行"全链路用例（`_GatedRecorder` 子类直塞注册表、`_FakeEarable` 假耳机×2、假音频平台含 DJI 源）；壳层断言 4 页签与新索引；live capture 测试改挂 `LiveDataPage`。注意 ElasTech `acceptEvent` 的 `connection_state:2` 会启动 250ms 遥测定时器，测试结尾需冲掉。**全量 299 项通过，analyze 0 error/warning。**
- **真机验证**（ElasTech 与 Polar 均不在场、无受试者）：就绪墙两格灰显、按钮置灰、提示 `Missing: ElasTech · Polar H10`，点击无反应；dock 出现 Live Data，打开即见左耳加速度/陀螺仪/磁力计实时波形。APK SHA-256 `7ba9db9916a75204d69beb9561a5bcb9ecebc06ace6c5ea5bc42801e92e9f9c4`，已装并存包。
- **注意**：门控变严后，此前"无受试者台架短录"流程不再可行——验证采集必须先建受试者并开访视（或开演示回放）。

**门控放行端到端验证（22:16–22:19，台架）**：创建测试受试者 P001（Test Subject，访视 P001-V01；直接写入 `research_participants.json` 等价于对话框流程）→ 开机自动恢复后四格全绿、受试者条显示 `P001 · Test Subject · P001-V01`、按钮亮起 All inputs ready → 录制 140.4 秒：头部带受试者标识，心率卡片显示 41.8% HRmax（按受试者年龄 36 估算 184 bpm）；Device status 5 行全绿；二次确认停止。落盘核验：目录名带协议编号 `OpenWearables_Recording_P001-V01-R01_…`；session.json 含完整 participant/visit/recording 元数据（participant 含 `estimated_hrmax_bpm: 184`）；`state=completed`、`write_failed=false`；ElasTech 20.0Hz n=2809、ACC 203.4Hz n=28512、ECG 130.5Hz n=18250、HR 1Hz n=141，全部零断档；WAV 26.6MB 完整；注册表 `recordings: 1` 编号正确占用。

**遗留问题（记录在案，未改代码）**：用户 19:56 自行试录的一段（即"没连腰带也能录"的现场证据，expected_inputs 仅 polar+audio）结束状态为 `completed_with_errors`，错误为左耳 `SD stop unconfirmed`（5 秒超时）。Polar 三流数据完整，但耳机 SD 停止确认在个别连接状态下可能超时；下次长采验收时重点观察，必要时放宽 stop 超时或加重试。

**验证产物清理**：本次创建的测试受试者 P001 保留在 App 注册表中（后续台架测试直接复用，不要用于正式受试者数据）；三段测试录制目录（19:26、19:49、19:56 无受试者、22:17 P001）留在手机外部存储，由用户决定是否导出/删除。

### 2026-12-05 深夜④：老功能逻辑整改——Recorder 并入 Capture、配置按设备归位、呼吸音更名、双耳合并配置

用户指出四块老逻辑没整改完：①Sensors 里的 Recorder 应拿掉（录制已整合进 Capture）；②Sensors→Configure 的配置功能应分别归到 OpenEarable 蓝牙连接页和音频页；③"Audio input"名字不直观，要体现呼吸音采集（DJI Mic 2）；④双耳应恢复 OpenWearable 原名逻辑不区分左右，配置时一次 Apply 推两只，不应逐只应用。整改如下：

- **Sensors 页整体删除**：`sensor_page.dart`、`local_recorder_view.dart`、`local_recorder_all_recordings_page.dart`、`local_recorder_see_all_recordings_card.dart`、`home_page_overview.dart` 及其测试删除；`/sensors`、`/recordings` 路由移除；连接弹层里"传感器配置与录制"入口删除。录制入口只剩 Capture 就绪墙一处。
- **OpenEarable 配置独立页**：新 `openearable_sensor_settings_page.dart`（路由 `/openearable-sensors`），入口在 Connect Devices 页 Connected 区新增的 "Sensor settings — One Apply pushes the same profile to both earbuds." 卡片（有已连接设备时出现）。页内 SensorConfigurationView 的麦克风卡片已移除（音频有了自己的页）；Apply 仍是对 primary+mirrored 一次性推两只耳机——合并对（`L+R · Settings are applied to both paired devices.`）一行完成，真机确认无逐只应用。
- **"Audio input"更名"Breath sound"**：新 `breath_sound_page.dart`（路由 `/breath-sound`）：说明文案（DJI Mic 2 USB 接收器录气管呼吸音）+ 麦克风卡片 + 独立 Apply 按钮（调 `applySelectedAudioInputSource()` + AppToast）。就绪墙磁贴、门控缺项文案（`required_capture_inputs.dart`）、录制页音频行 fallback、麦克风卡片标题（`Breath Sound Microphone` / 行标签 `Breath sound mic` / 弹层标题）全部同步更名；中文词条 `呼吸音` / `呼吸音麦克风`。
- **双耳行名回退**：录制页 liveDeviceHealth 的耳耳机行恢复纯 `device_name`（去掉此前加的 `(left)/(right)` 后缀），与 OpenWearable 原逻辑一致；两只同名靠 `device_id` 区分。传感器配置视图本就是合并对逻辑，未变。
- **遗留**：`recording_controls.dart` 里直连 startRecording 的旧按钮仍是全工程无引用的死代码，未动；`local_recorder` 目录其余文件（storage/files/session_screen/dashboard 等）仍被 Capture 与 Data 页使用，保留。general_settings 里三处"Sensors › Live Data"帮助文案同步改为 Live Data 页签表述。
- **测试**：299 → 296 项（删了 3 项 overview 旧测试）全部通过，analyze 0 error/warning；capture_shell 断言更新（弹层无配置入口、缺项文案 `呼吸音`）；中文本地化测试改用新译名；删掉的 SensorPage 无残余引用。
- **真机验证（无线 adb，息屏黑截图期间靠 uiautomator dump 确认）**：墙磁贴 `Breath sound · On · USB-Audio - Wireless Mic Rx`；Breath sound 页文案/卡片/Apply 正常，弹层内 DJI 源已选中；Connect Devices 页 Connected 区出现 Sensor settings 卡；OpenEarable sensor settings 页显示合并对一行+六个传感器行+Apply；缺项提示随双耳连上从 `Missing: OpenEarable ×2 · ElasTech · Polar H10` 变为 `Missing: ElasTech · Polar H10`；连接弹层只剩 OpenEarable/ElasTech/Polar 三项。APK SHA-256 `ff8acc8a98155be554b5953f7bd193217780945733b21a8d13ebd0441b9c1ce1`，已装并存包。
- **未验证项**：录制页双耳行名回退后的实际显示（需下次真实录制时顺便看）；Apply 后跳 Live Data 的跳转（未改用户设备配置，跳过）。

### 2026-12-06 深夜④：断连防复发①——断连原因码全程记录

R02 排查的教训：蓝牙库断开时平台给了原因（GATT 状态/超时描述），但 App 层把它扔了，事后无法确证断因。本轮把原因码从平台回调一路带进日志和 session 文件。防复发清单共 5 项，用户拍板先做这第 1 项；其余 4 项（断连声震告警、告警标左右耳、SD 残留一键补停、RSSI 记录）待做。

- **传递链**（库→App，签名零破坏）：`UniversalBle.onConnectionChange` 的 `error` → `BleManager._handleDisconnect(deviceId, error)` 存入新表 `_lastDisconnectReasons`（**先存后回调**，回调里查表必为新值）→ `open_earable_flutter.dart` 连接处 `notifyListeners(reason: _bleManager.lastDisconnectReason(device.id))` → `WearableDisconnectNotifier.lastDisconnectReason` 字段 → `Wearable.lastDisconnectReason` getter。`connectToDevice` 的 `VoidCallback` 签名不动（`() =>` 闭包**不能**赋给 `void Function([String?])`，可选位置参数也行不通，这是走查表方案的原因）；`addDisconnectListener` 7 处调用零改动。
- **日志**：`Connection change for <id>: false (reason: ...)`——原因直接拼进既有日志行，老的 grep 模式不受影响。适配器断电合成原因 `Bluetooth adapter powered off`。
- **session 文件**：录制中掉线事件从 `mark('wearable_disconnected')`（无数据）改为 `recordTimingEvent`，`values_json` 带 `{"reason": "..."}`（平台没报原因时记 `unreported`）；遥测报错文案附原因。
- **测试**：库新增 `ble_manager_disconnect_reason_test.dart` 3 项（原因可读/断电合成原因/Wearable 层暴露）；App `recorder_clock_lifecycle_test.dart` +2 项（录制中掉线原因落 CSV / 无原因记 unreported；`_Ear` 改工厂构造以暴露共享 notifier——`super()` 参数里引用不了本类字段）。**库 101 项、App 全量均通过，两侧 analyze 0 error。**
- **真机验证**：日志与事件属诊断增强，无需操作验证；下次真实断连时 session.json 的 `wearable_disconnected` 行即带原因。APK SHA-256 `140ebf075483ffd1e22f081d32f4e5e6a1a87098d19ac4b99845bfa59db585ec`，单版本包，已经无线 adb 装机。

### 2026-12-06 深夜③：事件标记可排序+设置页常驻入口；麦克风增益左右耳研究默认值

用户两条优化：①事件标签管理要支持调整前后顺序，且不开录制也要有管理入口；②OpenEarable 增益默认值——左耳 Inner 0dB、右耳 Inner -12dB、Outer 双耳 +12dB。

- **事件标记**：
  - `EventMarkProvider.reorder(oldIndex, newIndex)`：采用 Flutter 3.47 的 `onReorderItem` 语义（框架已按移除项调整过索引，provider 内纯 remove+insert；旧的 `onReorder` 已弃用勿用），改动即持久化。
  - 管理面板抽成公共组件 `lib/widgets/common/event_mark_manager.dart`（`showEventMarkManager(context)` / `EventMarkManagerSheet` / `eventMarkIcon`）：列表改 `ReorderableListView.builder`（`buildDefaultDragHandles: false` + 行尾拖柄 `event-mark-drag-<id>`），原有 key（row/delete/name-field/add/restore-defaults）全部保留；录制 cockpit 的「Manage marks」chip 与**设置页新入口**（Participant 之下，key `settings-event-marks`）共用同一面板——不开录制也能管标记。
  - 新词条：'Reorder, add, or remove cockpit marks' → '调整顺序、添加或删除采集标记'。
- **麦克风增益左右默认**（`microphone_gain_controls.dart`）：
  - **Reset 改为按耳别各写各的研究默认**：Outer 双耳 +12dB（0x20）、Inner 左 0dB（0x40）/ 右 -12dB（0x60，`dbToRegister(-12)`）；耳别经 `StereoDevice.position` 读取（2s 超时；读不到位置回退旧行为双耳 +12/+12，与既有单测一致）。Reset 按钮加 tooltip 说明默认值。
  - `_writeGain({pairedGain})`：**手动滑杆保持"同值写双耳"的保守语义不变**；仅 Reset 给配对耳写它自己的默认。
  - 「Left and right gains differ」告警升级：双耳一致（旧规则）**或**各自命中本耳研究默认（新规则，需两侧 position 都已知且不同）都算同步——研究默认本身左右不同，不再误报；左右互换仍会告警（有测试）。
  - **默认只在操作员点 Reset 时写入**；App 不会自动改耳机现有配置（遵守"不改用户已配好的参数"）。
- **测试**：全量 327 项通过、analyze 0 error/warning（新代码 0 info）。新增 provider reorder 1 项、面板拖柄/删除/添加 3 项（`test/widgets/common/event_mark_manager_test.dart`）、增益左右默认写入/默认不误报/互换仍报 3 项。测试基建两点：①`testWidgets` 假时钟下 `await Future.delayed` 永不完成——widget 测试里等 provider 加载要用 `pumpAndSettle`，不能抄纯 Dart 测试的 `_flush()`；②面板列表限高 35% 屏高，默认 800×600 测试面会懒加载掉屏外行，断言前先把测试面设为手机尺寸（1080×2400）。
- **真机验证（无线 adb）**：设置页 Event marks 入口在 Participant 下方、面板正常打开（7 行+拖柄）；拖拽 Cough 到 Wheeze 下方生效；Restore defaults 恢复默认顺序并复核。**增益 Reset 整机验证通过**：双耳出厂值均 +12/+12 联动 → 左耳详情页 Reset 后 Outer +12 / Inner 0 dB、右耳 Reset 后 Outer +12 / Inner **-12** dB（-12 这个结果本身证明耳别识别正确），均自动解除联动、无错误提示；退出重进重新从固件读回，两耳值保持——写入真实生效。注意：新壳里可达的是**单耳详情页**的增益控件（`device_detail_page.dart`，无 pairedDevice，Reset 只写本耳）；配对合并控件（`devices_page.dart` 的 `_PairedDeviceSheet`，左主右配）在新壳暂不可达，其"一次 Reset 写双耳"路径有单测覆盖。
- APK SHA-256 `d95da2abf03be57d93f8129cc7e3863b6590f140e8f7a9b171434fa81286a67b`，单版本包（无并存标志），已装 `edu.kit.teco.openWearable.research`。

### 2026-12-06 深夜②：dock「实时数据」改「实时」+ 数据页按受试者/日期筛选

用户两条修改：①dock 栏「实时数据」标签太长改「实时」；②数据页要支持按受试者姓名、采集日期等多种条件筛选。

- **dock 标签**：tab 改用新词条 `'Live': '实时'`；Live Data 页面大标题仍用 `'Live Data': '实时数据'`，两者互不影响。
- **数据页筛选**（`recordings_page.dart`）：标题下新增并排两个下拉——受试者（全部受试者 / 各受试者「P001 · 姓名」/ 未关联受试者）与日期（全部日期 / 各采集日倒序）。可叠加；筛选激活时显示计数行「共 N 段 · 显示 M 段」；无匹配显示空态文案。
- **解析**：受试者与日期都从文件夹名解析（纯函数 `recordingFolderParticipantId` / `recordingFolderDate`，顶层可单测）——`OpenWearables_Recording_P001-V04-R08_2026-12-06T…` → `P001` + `2026-12-06`；demo 目录（无 id 段）归「未关联受试者」；无时间戳的老目录只在「全部日期」下出现。姓名从受试者注册表（`recorder.participants.profiles`）按 id 查，查不到就只显示 id。
- **两个实现要点**：①下拉用受控 `DropdownButton`+`InputDecorator` 而非 `DropdownButtonFormField`——后者是 FormField，`initialValue` 只在首建生效，外部重置筛选值时下拉显示不更新；②筛选值指向的录制被删光时下拉不能崩——build 里用 effective 值渲染（失效即当「全部」），存储字段留旧值无害。
- **测试**：320 项全绿、analyze 0 error/warning（新 info 无）。新增 `test/widgets/recordings_page_filter_test.dart` 5 项（名称解析 3 + 组合筛选交互 2）。
- **真机验证**：dock 显示「实时」；数据页两个下拉、P001 筛选、日期叠加、未关联、计数行均正常。APK SHA-256 `5b890b5249829e07ddc0a37ea6c533c858792958dcaf5f92c7997dee93c0faaa`。

### 2026-12-06 深夜：码表 85% 刻度 + 分段计时改时间轴 + 事件标记可维护 + dock 返回钮移除

用户四条优化：①心率码表 mark 85% 位置；②流程分段计时改时间轴样式；③关键事件标记不要写死、可手动添加和维护；④上一轮刚做的 dock 录制返回按钮"多此一举"，去掉。

- **85% 刻度**（`polar_heart_rate_summary.dart`）：`PolarHeartRateDial` 新增 `markerFraction`（默认 0.85）——painter 在弧上 position 0.7 处画刻度线+「85%」标签（compact 模式不画）；码表、Live Data 摘要共用同一 painter，一处改两处生效。
- **时间轴分段计时**（`recording_session_screen.dart` 新 `_SegmentTimeline`）：轨道+已走填充+播放头圆点+真实时间比例刻度。目标计时：0–7 分钟轴、4/6 分刻度、4–6 分窗口绿色带；恢复计时：0–16 分钟轴、5/10/15 分刻度，到达的刻度变绿。刻度标签走 l10n `'{minute} min'→'{minute} 分'`。旧 `_RecoveryMilestoneChip` 三芯片删除；引导文案与结束按钮保留。
- **事件标记可维护**（新 `lib/view_models/event_mark_provider.dart`，main.dart 注册）：7 个内置标记降级为默认值，SharedPreferences（`cockpit_event_marks_v1`）持久化；chip 行末尾「管理标记」开 bottom sheet——列表逐项删除、输入框+添加（拒空/重名，id=`custom_<毫秒>`）、恢复默认。内置标记跟语言切换翻译，自定义标记原文显示；`byId` 对已删除的内置标记回退默认值，保证「最近标记」行仍能显示。损坏的存储回退默认；**有意清空的列表保持空**。
- **dock 纯 4 tab**：`_RecordingReturnButton`、`_ConnectButton`、`_showConnectSheet` 全删（`capture_shell_page.dart` 只剩导航胶囊）；返回录制中中控的唯一入口=采集墙红钮，精灵动画保留（目标改底部居中 Alignment(0,1)）。
- **真机抓到的真 bug**：管理面板在**键盘弹起时溢出 26px**（debug 黄黑条）——列表限高用的是固定屏高 35%，键盘顶起后总高超可用空间。修复：列表外套 `Flexible`，键盘弹起时列表收缩。已加回归测试（`tester.view.viewInsets` 模拟键盘）。
- **测试**：314+ 项全绿、analyze 0 error/warning。新增 `event_mark_provider_test.dart` 5 项（默认值/添加去重持久化/删除后 byId 仍可显示/存储优先+空列表保持/损坏回退）；recording_session_screen_test +2（管理面板全链路：添加/删除/恢复默认；键盘不溢出）；capture_shell_test 删 dock 返回钮测试与 `_CockpitRecorder`、harness 注册 EventMarkProvider + SharedPreferences mock；widget_test 简化。
- **真机验证（demo 回放）**：85% 刻度可见；目标/恢复两条时间轴刻度、窗口带、播放头、引导文案正确；管理面板添加 Inhaler→删除咳嗽→恢复默认全链路；键盘弹出无溢出（修复后）；dock 无返回钮；收起精灵动画回墙、墙红钮回中控时长连续、长按 2 秒停止。demo 目录核对 `synthetic_demo` 后删除（demo 会话不写锚点，0 条 mark 符合设计）。APK SHA-256 `8c94e0d8252684dbaf673a18b2d2688e9f2393b049add6fb7cd6db1e11ac8edc`。
- **附带观察**：手机上另有 19:04/19:05 两段 R10 目录（`P001-V04-R10_2026-12-06T19-04-45` / `…19-05-45`），非本轮产生，来历同 R09 一并待用户确认，未动。

### 2026-12-06 晚：dock 按钮改造（空闲隐藏/录制中变返回键）+ 精灵动画 + 开始按钮美化

> 注：本节做的 dock 录制返回按钮在下一轮已被用户要求移除（见上一节），dock 现为纯 4 tab；精灵动画与开始按钮美化保留。

用户判断 dock 最右侧连接按钮与采集墙磁贴功能重复，要求：空闲时不显示；收起采集页时出现、可回到采集页，并加 macOS 神奇效果式的收起动画；顺带美化开始按钮。已用 ui-ux-pro-max 检索动效准则（motion-meaning / continuity / exit-faster-than-enter / transform-only / reduced-motion）后实现：

- **dock 尾部插槽**（`capture_shell_page.dart`）：连接按钮和 Manage devices 弹层整体删除（连接入口=采集墙四磁贴+设置页）；改为 `recorder.isRecording` 时才出现的 `_RecordingReturnButton`——红色渐变圆钮+呼吸发光（1300ms repeat-reverse，reduced-motion 时静止），AnimatedSwitcher 220ms 缩放进出。点击走共享入口 `resumeRecordingCockpit(context, recorder)`（模块级 `_cockpitRouteOpen` 防重入，墙按钮与 dock 按钮共用，不会叠两个中控路由）。
- **精灵动画**（`showRecordingSessionScreen`）：新增 `minimizeSignal`（ValueNotifier）——`_minimize()` 置 true 后 pop，路由 transitionBuilder 切到"向右下角（Alignment(0.9,1)，即 dock 按钮方位）缩放 0.15→1 + 淡入淡出"，curve easeOutCubic / reverseCurve easeInCubic（到达减速、离开加速）；`resumeRecording` 打开时以 genie-in 生长（280ms）；停止/取消置 false 走纯淡入淡出（会话结束不该"缩进 dock"）。`showGeneralDialog` 不支持独立 reverseTransitionDuration，出入同长靠曲线区分。
- **开始按钮美化**（`_StartButton` 改 StatefulWidget）：激活态=渐变圆环（token 色 lerp 白/黑）+ 渐变内圆 + 柔和外发光 + 内圆投影；按压 0.94 缩放反馈（120ms）；录制中叠呼吸光环（scale 1→1.08 + 透明度衰减），reduced-motion 时不脉动；禁用态保持灰环灰盘。
- **测试**：309 项全绿、analyze 0/0。capture_shell_test 新增"录制返回钮仅在录制中出现→点开无倒计时的中控→收起后仍在→停止后消失"全链路（新 `_CockpitRecorder` fake）；widget_test 与 shell 测试旧 connect 断言改为"空闲时插槽为空"。注意：resume 路由过渡 280ms，测试 pop 后需 pump ≥350ms。
- **真机验证（demo 回放）**：空闲 dock 无按钮（胶囊全宽）；绿渐变开始钮+发光；录制中收起→墙红钮与 dock 红钮同时出现（均带呼吸光）；dock 钮点击直接回中控、总时长连续无倒计时；长按停止→淡入淡出回墙、dock 钮消失。demo 目录核对 synthetic_demo 后删除。APK SHA-256 `50bb637e3b4b216ab20f4350aa12075124a42737efe2fe6684e98688354f6ec7`。
- 附注：本次冷启动 ElasTech 自动回连正常（上一轮未回连未复现），Polar/双耳当时未连上但稍后经开机恢复陆续上线。

### 2026-12-06 傍晚：中控可收起（后台继续录）+ 停止改长按（去二次确认弹窗）

用户两条修改：①正在采集界面支持页面收起；②停止采集改长按，不再弹窗确认。

- **收起/返回**：中控头部新增"∨"收起按钮（key `cockpit-minimize`）与系统返回手势都走 `_minimize()`——直接 pop 路由，**录制由全局 recorder 持有、不受影响**；采集墙大圆钮在录制中变为红色展开图标（`open_in_full`），下方文案"录制进行中 · 点击返回控制台"，点击经 `_resumeCockpit()` 以新参数 `resumeRecording: true` 重开中控——**无倒计时、不再 prepare/commit**，总时长连续。预备阶段（倒计时/预检）不可收起，行为不变。
- **长按停止**：新 `_HoldToStopButton`——**持续按住 1.5 秒**，按钮内白色填充条从左到右走满才触发停止，松手/滑出即回退，完成时有震动反馈；确认弹窗整段删除。文案"长按停止采集 / Hold to stop recording"。
- **Flutter 陷阱（测试抓出，务必记住）**：`AnimationController.animateTo(0)` 的完成状态是 **completed 而非 dismissed**——最初松手回退用 animateTo(0)，结果短按也触发停止；已改为 `reverse()`（回退到 dismissed）+ completed 回调里再校验 `_hold.value >= 1.0` 双保险。另一个测试基建点：fake async 里单次大 pump 只被动画当作起始帧，长按测试要用 100ms 小步循环推进，否则 forward/reverse 时间对不上。
- **测试**：309 项全绿、analyze 0 error/warning。hold-to-stop 用例覆盖"短按不停 / 按 900ms 松手不停 / 持续按住才停"；新增"收起→会话仍在录→重进不重复 prepare/commit→重进后长按可停"全链路。
- **真机验证（demo 回放）**：短点停止按钮无反应（录制继续）→ 收起回墙（红钮+返回提示）→ 点红钮秒回中控、时长连续 → 同点 swipe 模拟 2 秒长按→无弹窗直接收尾回墙。demo 目录核对 `synthetic_demo` 后删除。APK SHA-256 `1c3a02c28cef7d15ac9127f6166584a73da5d515663f5e0e6fa054f0685281f6`。
- **待观察**：ElasTech 连续两次冷启动未自动回连（磁贴"--"），其余三台正常；下次用腰带前先手动连并留意是否腰带休眠/电量问题。

### 2026-12-06 下午：采集中控台改造——心率码表统一、手动流程计时、关键事件打标

应用户要求改造录制中控（`recording_session_screen.dart`）：心率码表与 Live Data 页保持一致；分段计时改为**两个手动计时器**（用户没看懂旧的自动分段逻辑）；新增关键事件一键打标。

- **HR 码表统一**：`PolarHeartRateDial` 新增共享静态方法 `zoneColorsFor(brightness)` 与 `zoneLabelFor({bpm, zone, maximumBpm})`（'Z$n' / 'Above HRmax' / 'Below Z1'），Live Data 摘要与中控台 `_LiveHeartRate` 共用同一套色板与分区文案。
- **双手动计时器**（`capture_timer_controller.dart`）：目标心率计时——看到心率稳定在 ≥80% HRmax 时手动点开始，进度条朝 6 分钟走（4 分钟前黄色警示、4–6 分钟窗口内绿色、6 分钟提示完成）；恢复计时——受试者歇下来时手动点开始，**5/10/15 分钟三个里程碑芯片**（未到灰 / 下一个黄+倒计时 / 已到绿勾），到点各自动打一次锚。idle 态显示"目标线 ≥ {threshold} bpm（80% 最大心率）· 当前 {now}"提示框，达标变绿并提示可以开始计时。
- **关键事件打标**：新"关键事件标记"卡 7 个一键 chip——运动开始 / 运动结束·休息 / 听诊 / 咳嗽 / 喘鸣 / 气促 / 设备调整；底部显示"最近标记：{事件} · {会话时间}"。每次打标经新 API `SensorRecorderProvider.recordSessionMark(id)` → `recordClockAnchor('mark_$id')` 写入 research_observations.csv（type=clock_anchor）+ session.json clock_anchors——**与既有 30 秒时钟探针同一机制，离线分析可映射到各设备时钟域**。分段起跑/结束/里程碑也自动打标（`segment_start_targetHeartRate` 等）。web 端 provider 为 no-op。
- **真机验证（demo 回放，含真 Polar 在场）发现两个真 bug 并修复**：
  1. **HR 双数据源不一致**：demo 下码表读 DEMO-H10 合成流（72 bpm），目标线提示却读真实 Polar SDK（84 bpm），同屏两个心率。修复：统一 `_cockpitBpm(recorder, isDemo:)` 单一入口，码表/分区文案/目标线全部同源。
  2. **滚动位置在点击间隙跳顶导致误触**（复现了 R08"目标分段自行开始"之谜的机制）：中控列每 250ms ticker + demo 20Hz 遥测持续重建，SingleChildScrollView 的滚动位置会在重建中复位到顶；操作者看到的布局与点击命中的布局不一致——一次"点咳嗽"实际命中了回滚后同坐标的"结束恢复计时"（分段被意外结束）。修复：State 持有 `ScrollController` + 显式 key（`cockpit-scroll`），滚动位置只由用户手势改变。复测：滚动后连续点 chip/按钮，页面纹丝不动、精确命中。
- **测试**：308 项全绿、analyze 0 error/warning。新增 `test/view_models/capture_timer_controller_test.dart` 3 项（分段起止打锚、恢复 5/10/15 各打一次不重复、事件打标带会话时间+新会话重置）；recording_session_screen_test +1（事件标记卡+手动计时）；`_ControllableRecorder`（floating_capture_dock_test）补 `recordSessionMark` 覆写（其 noSuchMethod 重抛，新接口必须显式覆写）。
- **装机**：APK SHA-256 `78ab4ab734fac587bef63e024affee2f7713afb9dc20a7c743de5781f37169cf`（`.research` 单版本）。demo 目录两次均核对 `data_source: synthetic_demo` 后删除。
- **附带发现**：手机上存在一段 **R09**（`P001-V04-R09_2026-12-06T15-44-08`，18.5 分钟，physical_devices，audio+Polar 流，completed，0 条事件锚点），但 session.json 里 participant/visit 元数据为空且 expected_inputs 为空——与 R08 的完整元数据不一致，来历待与用户核对，未动。

### 2026-12-06：Asthlete 单版本首次四设备完整录制验证（P001-V04-R08，通过）

在单版本 Asthlete（`.research` 包）上完成一次端到端真实录制：

- **流程**：开机自动重连后四输入全绿（OpenEarable ×2、Polar H10 心率 87 bpm、ElasTech 接收中、呼吸音 DJI USB 开启）→ 开始采集 → 预检+倒计时 → 全屏中控录制 **约 4 分 21 秒** → 二次确认停止 → 自动收尾回墙，四设备仍在线。
- **产物**（`OpenWearables_Recording_P001-V04-R08_2026-12-06T15-37-11.810245`）：audio wav 59.2 MB（DJI）、polar_ecg 40,370 行 / polar_acc 5.4 MB、research_observations 9,497 行、session.json 36 KB；`state=completed`；双耳 SD `prefix_confirmed=true` 且 `stopped_configuration_confirmed`（**此前左耳 SD stop 5s 超时未出现**）；24 个时钟锚点、双耳各 1 段连接上的对时测量；同步边界字段原样（`hardware_shared_clock=false`）。
- **采集中健康**：四行全绿——双耳"已确认 SD 正在记录"、ElasTech"正在接收呼吸数据"、Polar"心率与原始数据流正常"。
- **一个待观察现象**：第一次进预检时双耳 GATT 读取 4 秒超时（OpenEarable 1/2 均"异常"，无法开始），取消后等约 10 秒重进即通过。疑似刚重连后 BLE 尚未完全就绪；预检对瞬时超时没有重试。不阻塞，但正式采集前若频发应考虑预检重试或放宽超时。

### 2026-12-05 深夜⑦：收敛为单一版本 Asthlete + 品牌换装

- **品牌**：App 更名 **Asthlete**，全套新图标与品牌资产入库（提交 `9dd90b9`，含启动页/设置页/升级页图标、通知小图标、LAN 预览页 branding）。
- **单版本决定（用户拍板）**：不再并存两个包。手机只保留稳定包名 `edu.kit.teco.openWearable.research`（显示名 Asthlete）；**今后构建一律不加 `OPENWEARABLES_REDESIGN_SIDE_BY_SIDE` 标志**，直接 `flutter build apk --debug` 覆盖安装该包。Dev 并存包 `…research.redesign`（Asthlete Dev）已卸载，其 4 段台架测试录制已备份到 `analysis/dataset/Samsung/_bench_redesign_slot_20261205/`（20 个文件，103 MB）后随机卸载清除。
- **数据核对**：稳定包内 15 段录制（P001 V01–V04 共 11 段、P002/P003/P004 各段）与参与者注册表原样保留；卸载前已核实 Dev 包只有台架数据。真机验证 Asthlete 正常启动、P001-V04 在场。
- 装机哈希：稳定版 Asthlete `1da55f32208a8dab3ac0cc7b162b488ecf6f6922e0344436fa2c5360fc1401fe`（无标志构建）。

### 2026-12-05 深夜⑥：双耳合并配置回归修复 + 四磁贴页标题统一 Connect Devices

用户发现 Sensor settings 页里两只耳机又拆成两行独立设置（要求左右耳永远一起配），且四个磁贴页标题要统一为 Connect Devices。整改如下：

- **根因**：分组合并对（`wearable_display_group.dart`）的三个关卡里，位置（L/R）和名称都读对了，卡在固件版本——`_firmwareVersionsAreCompatible` 只要有一侧读出版本为 null（读取失败/超时）就判"不兼容"，耳机对拆成两行；且失败结果被 `_firmwareVersionFutureCache`（Expando）永久缓存，一次瞬时 BLE 超时后该耳机实例终身不再合并。logcat 证实固件读取本身会超时（`TimeoutException after 4 seconds`）。
- **修复**：①兼容判断改为"只有两只都读出且归一化后确实不同才拆分"，任一侧读不出（null）视为兼容；②固件读缓存只记成功结果，失败下次重建时重试；③同步抛异常的实现也被 try/catch 兜住。真实固件不匹配（如 2.3.3 vs 2.3.5）仍会拆分成两行，保留原有安全语义。
- **标题统一**：ElasTech、Polar H10、Breath sound 三个磁贴页 AppBar 标题统一为 `Connect Devices`（卡片内设备名不变）。
- **测试**：新增 `test/models/wearable_display_group_test.dart` 4 项（固件读不出不拆、两侧都读不出不拆、真实不匹配才拆、同版本含 v 前缀归一化合并）；全量 304 项通过，analyze 0 error/warning。
- **真机验证（无线 adb uiautomator）**：Sensor settings 页恢复一行合并对 `OpenEarable-0AD3 L+R · Settings are applied to both paired devices.` + 六个传感器行 + 一个 Apply Profiles；ElasTech/Polar/Breath sound 三页 AppBar 均显示 `Connect Devices`。APK SHA-256 `2fbc80cfd52d7a2eaa9f574c558bb68e268f5aa67a67c3094d7913c3b3ebbd2d`，已装并存包。

### 2026-12-05 深夜⑤（修改 1）：OpenEarable／Polar H10／ElasTech 三类蓝牙设备统一连接操作

用户要求三类蓝牙设备"点进去之后的连接操作逻辑相同"：ElasTech 和 Polar 是一键 Connect（自动扫+连），OpenEarable 当时还是 Scan+手动从列表挑，不统一。整改后三台设备各自的连接页都用同一套动作词汇，不做聚合页：

- **共享骨架与三态词汇**：新 `lib/widgets/devices/device_connection_card.dart`——`ConnectionStatus` 三态（notConnected 灰／connecting 黄／connected 绿）、`ConnectionStatusPill` 状态药丸、`ConnectionActions` 统一动作（未连接 `Connect {device}`／进行中 `Connecting…`+`Cancel`／已连接 `Disconnect {device}`）、`DeviceConnectionCard` 骨架（icon+标题+药丸+可选计数徽章+children+可选 details 行）、`DeviceConnectionError` 行内错误。
- **ElasTech／Polar 卡片自包含**：新 `lib/widgets/devices/connection_cards.dart`——`ElasTechConnectionCard`、`PolarConnectionCard`，状态推导共享 label 函数（ElasTech：Connected 需 notificationReady，否则 connecting；Polar：connected→绿，scanning/connecting/reconnecting→黄）。动作接 `ble.connectSmartH`/`ble.disconnect`、`polar.scan(autoConnect: true)`/`polar.disconnect`，Polar 卡保留电量／设时／legacy 警告。
- **OpenEarable 一键 Connect**：`connect_devices_page.dart` 顶部新增统一卡片（计数徽章 `n/2`），点 Connect 自动 `_startScanningIfAllowed`→`_tryAutoConnect` 在扫描会话快照里挑第一个匹配 name filter、未连接、非手机本机的设备连接；第一只连上后 snapshot listener 链式再挑第二只，最多 2 只；`Cancel` 只停扫描不断已连；auto 模式连接失败写卡片内错误行而不是弹对话框。原 Available 手动列表保留为兜底（filter、Scan Again、this device 行不动）。
- **两条用户纠偏已落实**：①不做三设备聚合 hub 页——磁贴和连接弹层各自跳各自页（OpenEarable→`/connect-devices`、ElasTech→`/device-detail/elastech`、Polar→`/device-detail/polar-h10`），Connect Devices 页只留 OpenEarable 统一卡；②ElasTech／Polar 卡底部的 `details` 自引用行整行删除（卡片本来就在自己页上，点进去是重复页）；OpenEarable 卡的 `Sensor settings` details 保留（指向不同页）。
- **测试**：300 项全绿、analyze 0 error/warning。新 `test/widgets/devices/connect_devices_page_test.dart` 4 项（一键 Connect 动作存在且只有 OpenEarable 卡、auto connect 挑到种子快照设备并干净收尾、双耳已连显示 2/2+Disconnect 且两只各 disconnect 一次、Cancel 干净收尾）；`capture_device_pages_test` 断言按新药丸更新（ElasTech `Connecting…` ×2、Polar 按钮 `Connecting…`+药丸/状态行 `Scanning…` ×2）。
- **真机验证（无线 adb，截图确认）**：Polar 页统一卡——绿 Connected 药丸、`Connected · 20630135`、helper、Battery 90%、Device clock set、Disconnect Polar H10，底部无 details 行；ElasTech 页——灰 Not connected 药丸、状态行、helper、错误行 `ElasTech belt was not found within 15 seconds`、Connect ElasTech，同样无 details 行；此前 Connect Devices 页已验 Scanning…黄药丸+Connecting…+Cancel 进行中态、Cancel 干净收尾、双耳 2/2+Disconnect。APK SHA-256 `138d72643b0149f658b25007fa4d37b4973498325c83a091e11cd553fc393655`，已装并存包 `edu.kit.teco.openWearable.research.redesign`。

### 2026-12-05 全屏设备预检与采集中控台（模拟验收完成，真实联合验收待做）

- **启动已拆成“预备”和“正式提交”。** 打开开始录制页后立即并行准备所需输入，3-2-1 倒计时同时运行；只有倒计时结束、预备完成且清单全部就绪才提交。`就绪后立即开始` 只跳过倒计时，不能跳过设备全绿条件。
- **取消预备不占正式录制编号，也不创建正式会话目录。** 预备阶段仅使用候选录制号准备 SD 前缀；正式提交前再次核对访视和候选编号，通过后才 `reserveRecording()`。已用真实临时文件测试取消中、预备完成后取消及随后重试：参与者注册表不变、正式目录不存在、重试仍使用原编号。若目录选择最终未启动，也会释放预备的 Polar 流、设备时钟和 SD 选择。
- OpenEarable 预检包括 SD 文件／配置和时钟；ElasTech 要求连接、通知可用且最近 2 秒内有数据；Polar H10 要求连接、设时完成、心率新鲜，启用原始流时还要求 ECG／ACC 均到达；音频会先刷新系统输入源再检查已应用输入。必需的音频若正式启动失败，会中止整个启动，不再静默继续。
- Polar 启动预检使用独立 `_startupWaveforms` 所有权，与 Live Data、LAN Preview 和正式录制共享原生流，释放预检不会误停其他所有者。
- **同一个全屏路由从预检切换为正式采集中控台。** 包含总采集计时、Polar 实时心率、目标心率 4–6 分钟／恢复 5/10/15 分钟分段、设备实时健康、单色实时标签和固定底部停止按钮。停止必须二次确认，收尾时禁止重复操作，系统返回键不能直接退出采集中控台。
- 采集中不只看“蓝牙已连接”：双耳检查 SD 状态和连接，ElasTech 检查通知及 2 秒断流，Polar 检查错误及 3 秒心率断流，音频检查录制是否仍活跃。异常同时以图标、文字和顶部 `需要注意` 呈现，并加入辅助技术实时播报。总计时 ticker 会驱动这些时效状态刷新。
- UI 使用中性卡片和单色标签，仅保留绿色正常、黄色警告、红色异常／停止。窄屏下分段按钮上下排列；375／412 px、横屏、大字体、减少动画、明暗主题均有 Widget 回归。主页已移除旧浮动采集条，避免与全屏主控台形成两套入口。
- 主要实现：`lib/models/capture_device_readiness.dart`、`lib/view_models/sensor_recorder_provider_io.dart`、`lib/models/polar_sdk_controller.dart`、`lib/widgets/sensors/local_recorder/recording_session_screen.dart`、`local_recorder_view.dart`、`labels/active_label_bar.dart`；Web 条件导出 stub 已同步。

**验证结果：**

- 使用项目固定工具链 `$HOME/development/flutter-3.47.4/bin/flutter`（Dart 3.13.3）完成最终全量 **284 项测试通过**和 Android debug 构建。本机默认 Flutter 3.50.0 因要求 Gradle 9.3.1 而不能直接构建本项目；没有跳过校验，也没有为本轮 UI 修改升级 Gradle／AGP／Kotlin。静态分析无 error／warning；Flutter 3.50 下仍有 205 条 info，主要是其新拆分 Material／Cupertino 包产生的弃用提示。
- 一次全量复跑中，既有 `Live Data plots BLE and Polar streams without an earable (light)` 出现 `pumpAndSettle timed out`；该用例与本次修改无关，相关 9 项隔离复跑及随后完整 284 项均通过。若再次出现，应作为独立偶发时序问题处理，不能隐瞒成首次即全绿。
- 已在 S24 Ultra 实际安装并操作**明确标记的模拟回放**：看到设备就绪清单、进入全屏中控、合成心率 72 bpm、启动目标心率分段、打开停止确认并完成约 62 秒收尾。没有将任何物理输入纳入这次录制，没有开始真实受试者正式录制。
- 模拟目录 `OpenWearables_Recording_2026-12-05T16-44-13.931542` 在核对 `synthetic_dashboard_v1` 后已删除。参与者文件修改时间保持本轮之前的 `2026-12-05 16:12:44 +0800`，活动访视仍为 7 次正式录制，未新增真实录制编号。随后补上设备清单 `Demo replay` 的中文翻译，重新通过 284 项测试并构建最终 APK。
- 最终 APK：`build/app/outputs/flutter-apk/app-debug.apk`，200,895,982 字节，SHA-256 `a9e0db05a74cb77edd960725f2c3d4e7d067681281e45f1258fa1b14cbc7b0da`。已覆盖安装并启动，包名 `edu.kit.teco.openWearable.research`，versionCode 784998，versionName 1.6.0。

**尚未验收：** 真实 OpenEarable 双耳、ElasTech、Polar H10、DJI Mic 2 的全绿启动、取消后资源释放、正式启停、采集中断流警告、长采及锁屏稳定性。模拟回放和 Widget 测试不能替代这些结论。下一步真实联合验收时，仍不得未经用户确认点击真实正式录制；继续遵守 `hardware_shared_clock=false`、`cross_device_accuracy_us=null`，本 UI 改动不提供硬件级同步证明。

以下 2026-11-22 及更早内容保留为历史记录；与本节冲突时以本节为准。

### 2026-11-22 当前优先级：三设备同步采集验证（进行中）

- 用户已明确决定：**LAN Preview 暂时搁置，先验证 OpenEarable、ElasTech、Polar H10 的同步采集是否可靠。** 上述 LAN APK 没有安装，手机仍运行 `edu.kit.teco.openWearable.research` 1.6.0（versionCode 761854，lastUpdateTime 2026-11-19 15:04:06），不包含本轮 LAN 代码。
- 当前只做了 Live Data 实时健康检查，没有创建参与者、没有开始新正式录制、没有执行共同物理事件，也没有改变正式录制字段或时间戳。
- ElasTech 已有持续实时呼吸数据；13:35 截图为 24,277 frames、最长接收间隔 1,627.6 ms、超过 2 s 的间隔为 0。这个最大值包含本次联调早期阶段，不代表重连后每段都有同样间隔，更不证明跨设备同步精度。
- Polar 起初只有 HR／RR，ECG／ACC 一直等待样本；Devices 中查到明确错误 `REQUEST_MEASUREMENT_START ... ERROR_ALREADY_IN_STATE`。原始波形开关关闭／开启未恢复；13:29–13:30 只重连 Polar 后进入连接段 2，设备设时成功，Live Data 的真实 ECG 和三轴 ACC 均恢复。需要继续观察，不把一次恢复写成启动可靠性已修复。
- 双耳 OpenEarable 均出现过实时传感器波形，Devices 曾同时显示 L／R、94% 电量和 FW 2.3.3。右耳对应旋转 ID `6B:0F:03:07:4B:90` 在 13:34:51 出现 `BluetoothGatt status=8 connected=false`（连接超时），随后自动重连并恢复。四条 BLE 链的连续稳定性因此尚未通过。
- 右耳重连后完成了约 8 分钟连续 logcat 观察（覆盖至 13:47:59），未再出现设备断连或新的 Polar 流错误；13:47 仍可见 Polar HR／ECG 实时数据。此前右耳中断和 Polar 初次启动失败仍保留为问题，不因后续稳定而删除。实时预览通过不代表正式录制、SD 归集、锁屏或长采已通过。

### 2026-11-22 LAN 增量：手机采集＋局域网只读预览

- 已实现默认关闭、随机 token、独立端口 **8766** 的 Android 本地 HTTP／WebSocket 只读预览。S24 Ultra 仍负责 BLE 与正式录制；浏览器不提供远程连接、配置或启停，快照不含参与者身份、MAC 或真实设备 ID。设置入口为 **Settings → Connectors → Read-only LAN Preview**。
- ElasTech／Polar 复用现有原生事件；Polar 的 Live Data、LAN Preview、正式录制三方分别持有波形请求。OpenEarable 通过共享 `SensorStreams` 只选一个非麦克风传感器。预览队列和每客户端 latest-only 待发队列有界；无浏览器时解除预览订阅并清缓冲，不改正式 CSV、文件写入或时间戳。
- 本地 dashboard 包含 ElasTech 呼吸、Polar HR／ECG／三轴 ACC 和 OpenEarable 选定传感器，支持 light／dark、暂停、tooltip、精确时间表格、键盘和 reduced-motion。64 位纳秒时间以 JSON 字符串传输；ElasTech 与 Polar HR 的源时间明确为 `unavailable`，不把手机接收时间冒充设备采样时间。
- **已通过 243 项 Flutter 测试、LAN 相关 analyze、真实 HTTP／WebSocket 测试、设置开关 Widget 测试、Node JS 语法检查和 Android debug 构建。** 全项目 analyze 无 warning／error，仍有 13 条既有格式／第三方 info，本轮未做无关清理。
- 已用明确隔离的合成 fixture 服务实际打开浏览器，检查 375／768／1024／1440 宽度、明暗主题、暂停、表格、键盘、reduced-motion 和实时溢出；修复空状态文字覆盖、源时间误标、长 ACC 数值撑宽和窄图刻度碰撞。fixture 不是实机数据。
- 最终 APK：`build/app/outputs/flutter-apk/app-debug.apk`，199,008,574 字节，SHA-256 `83ea27df218070fa05847ce75c20a87c136032797750dabe562d9a964631eb2b`。
- 使用、安全和验收边界见 [局域网只读预览说明](docs/lan-preview.zh-CN.md)。当前 HTTP 无 TLS，不可在公共／不可信网络使用；既有 8765 控制 IPC 不因预览 token 而获得鉴权。
- **尚未做实机验收**：本轮 `adb devices -l` 仍为空，APK 未安装；真实手机 Wi‑Fi、真实 OpenEarable 字段／波形、BLE 并发、锁屏、长采、四 BLE 链共存、底层 socket 背压和浏览器断开不影响正式采集均待验证。不要从 fixture 或方法通道测试推导这些结论。

### 新 ElasTech 当前状态

- 用户决定**继续保留 ElasTech 呼吸带**，不再用 H10 间接估计或其他商用／开源产品替代它。不要自行重启硬件选型、H10 EDR 算法开发或删除 ElasTech。
- 全新的 ElasTech 已在当前 Live Data 中联调并持续收到呼吸原始值／设备呼吸率；此前“可能电量不足”不是已证实根因。当前实时健康数据见本节最上方，原始截图与说明另存于 `analysis/reports/openwearables_sync_live_20261122/`。
- 新带 MAC、独立 JSONL 协议诊断、合包／malformed 和主动断开重连仍未在本轮核查；不要用旧 MAC `F8:2E:0C:EF:40:F2` 作为连接条件，也不要把当前四链并存检查当作单带全部验收。
- 下文关于新带“尚未开始／等待充电”的步骤是连接手机前的历史记录，已由当前实时检查取代。LAN Preview APK 仍未安装，LAN 实机验收继续暂停。

### 新 ElasTech 到货后的下一步

**当前先完成本节最上方的三设备同步采集验证；LAN Preview 保持暂停。** 下列单带步骤用于补齐尚未完成的协议诊断，不要把它们误写成当前仍未收到任何数据：

新带联调恢复时，第一优先级仍是**单设备 BLE 健康检查**，不要一开始四条 BLE 链同时排障，也不要先改代码；LAN Preview 实机验收应作为独立步骤，不与新带健康检查混成一次测试：

1. 等用户确认新带已充好电；S24 Ultra 用 USB 连接电脑并解锁、允许 USB 调试。
2. 新带按厂家流程操作：长按电源约 3 秒至绿灯，再单击 M 键变蓝灯；确保厂家 App、旧手机、USB 接收器等没有占用它。
3. 先运行 `adb devices -l`，确认手机在线，再核实包名 `edu.kit.teco.openWearable.research` 和已安装 APK。
4. 使用现有 **Devices → ElasTech** 固定名称连接流程。预期广播名仍为 `Smart-H`，Service／Notify 为 `FFE0／FFE1`；新设备 MAC 很可能不同，只用于区分硬件，**不得把旧 MAC `F8:2E:0C:EF:40:F2` 写死为连接条件**。
5. 先做实时预览和独立 JSONL 诊断：核对五字节 `FA hi lo rate AA` 帧、原始通知 hex、原生接收时间、通知间隔、合包／半帧、malformed、异常值和断流。
6. 做断开重连，确认 `connection_segment` 递增、手机通知计数重新分段，旧连接半帧不会拼进新连接。
7. 单带稳定后再依次加入 H10、左右 OpenEarable，验证四条 BLE 链共存；长时采集、锁屏、正式录制启停／预览组合仍是独立验收事项。
8. 不为了测试专门创建受试者或正式录制。若后续确需正式会话，应由用户明确安排，继续保留原始字段和时间语义。

### 不得退回或误改的决定

- 三台／三类设备的传感器数据均经 BLE 接入手机；OpenEarable 左右耳、ElasTech、H10 合计是**四条 BLE 链**。BLE 是传输方式，不自动提供共享采样时钟。
- OpenEarable 正式音频和传感器写左右耳 SD；BLE 用于配置、预览和时钟测量。不要退回旧 research.15 LE Audio 手机 WAV 流程。
- 保持采集稳定，不做无关 UI 重设计。Devices 只显示数值；Sensors → Live Data 保留完整 ElasTech、Polar 仪表盘／HR／RR 和真实 ECG／ACC。
- Receiving 使用右上绿色呼吸灯；无参与者时 Polar 灰色无指针仪表盘是用户确认保留的逻辑，不要恢复已撤回的 fallback。
- 不伪造时间戳，不把接收时间说成设备采样时间，不改变正式录制 CSV 字段和文件写入，不绕过手机 PIN。

### 当前时间同步结论（必须原样保留边界）

- 已跑通的是**可追溯的软件时间映射**，不是三设备共享硬件采样时钟，也不是已经验证的绝对同步。
- OpenEarable：录制前写入偏移，录制中约每 30 秒保存只读四时间戳测量；离线按这些测量映射耳机源时间，不能重复叠加已写入偏移。
- H10：ECG／ACC 使用逐样本 `device_timestamp_ns` 和同一连接段的映射；相对时间有依据，绝对偏移仍含未知传输延迟。不要按标称率重建时间网格。
- ElasTech：只有 BLE 通知的手机原生接收时间；没有设备采样时间戳和硬件序号。即使新带工作正常，这一协议边界也不会自动改变。
- 三设备共同物理参考和独立验证事件尚未完成，所以 `hardware_shared_clock=false`、`cross_device_accuracy_us=null` 必须保持；`null` 是未知，不是 0 ms。
- 单次 P001-V02-R01 会话支持探索性分析，不支持宣称逐呼吸相位、声学 onset 或跨设备毫秒级时序已经可靠。后续应先按实验用途确定允许误差，再设计共同物理参考，区分校准和验证事件。

### 近期研究结论与入口

- H10 呼吸可行性：可以实验性估计呼吸率，但现有证据不支持替代 ElasTech 的胸廓波形、逐呼吸相位和呼吸努力幅度；用户已决定保留 ElasTech。[报告](/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/polar_h10_respiration_feasibility_20261119/README.md)。
- 商用／开源替代品调研已结束，没有采购或集成其他设备；不要继续扩展选型范围。
- [三设备实测同步检查](/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/sync_P001-V02-R01_20261116/同步采集检查报告.md)。
- [当前时间映射实现](docs/multidevice-time-sync.md)。
- [ElasTech 协议、操作和 JSONL](docs/elastech-ble-diagnostic.zh-CN.md)。
- [Live Data 实机截图目录](/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/openwearables_live_data_20261119/)。

---

**2026-11-19 Receiving 呼吸灯与右上角对齐增量：** ElasTech／Polar 在 Receiving 时改用绿色呼吸灯，其余状态保留图标和文字；系统开启减少动态效果时灯保持静止，状态语义仍可供屏幕阅读器使用。两类卡片标题栏统一为标题占剩余宽度、状态固定右上角，长状态限宽以避免大字体溢出。未设置参与者时 Polar 仪表盘仍为灰色且无指针，没有恢复此前撤回的仪表盘改动。完整 Flutter 231 项测试和修改文件静态分析通过。S24 Ultra 实机在不同动画相位截得明暗两帧，确认右上呼吸灯；真实 ECG 和 ACC X／Y／Z 波形仍持续渲染。本轮未改正式录制、BLE、时间戳或文件写入，正式录制启停组合、长时稳定性和四 BLE 链共存仍需独立验收。

**2026-11-19 Live Data 完整监控与真实 H10 预览增量：** ElasTech 恢复完整内联监控并移除 Full screen 跳转；ElasTech／Polar 增加右上状态徽章，Polar 保留完整心率／RR 图表并增加 ECG 与 ACC X／Y／Z 五秒波形。原始图只使用事件已有的逐样本 `timestamp_ns`，缺时间戳不补造，断档断线，缓存和刷新有界，暂停只冻结 UI；Devices 仍为纯数值。修复真实 H10 只有正式录制才请求 ECG／ACC 的问题：Live Data 现在独立持有预览请求，与正式录制共用同一原生订阅，二者都释放后才停止；断连时取消也会清除原生请求，避免重连后误启动。完整 Flutter 229 项测试、修改文件静态分析和 Android arm64 debug 构建通过。S24 Ultra 实机已在未设置参与者、未开始正式录制时确认真实 ECG 心搏和 ACC 三轴持续渲染，并修正矮图刻度重叠；14:22 曾出现一次 `PAIRING_NEGOTIATION_FAILED / GATT 22` 断连，14:26 重连后完成验收，连接稳定性仍需单独测试。正式录制开始／停止与预览共存的实机组合尚未操作，不能由方法通道测试代替。截图见 `analysis/reports/openwearables_live_data_20261119/`。

**2026-11-18 主采集 BLE 增量：** ElasTech 主页面、Live Data 和正式研究会话已改用固定广播名 `Smart-H` 的 BLE／FFE1 通知，不再让用户从 BLE 列表选设备，也不再把 USB 作为默认入口。正式录制直接订阅共享控制器；录制期间连接控件锁定，停止会话不断开共享设备；原始通知 hex、原生接收时间、通知内帧位置和连接段均保留。用户已确认主采集 BLE 版正常工作，底层自动识别名称不变，普通用户界面只显示 ElasTech。最新版本完成 Overview／Devices 三类设备交互审计：Overview 的设备计数和可录制状态同时考虑 OpenEarable、ElasTech、H10，通用连接入口统一进入 Devices；OpenEarable 配置明确标为可选；Devices 三类入口始终平级，移除只服务 OpenEarable 的顶部扫描和整页下拉刷新；Apps 底部入口暂时隐藏但源码保留，Settings 调整为第 4 项并兼容旧路由索引。完整 Flutter 221 项测试及 Android arm64 debug 构建通过，新版已覆盖安装 S24 Ultra，实机核查四个底部标签和三类设备页面跳转正常。四 BLE 链共存和物理同步标定仍需独立验证。

**2026-11-19 Devices 二级页一致性增量：** ElasTech 与 Polar H10 的 Devices 二级页统一为 Bluetooth connection、Recording options（仅有录制选项的设备显示）和紧凑实时预览。ElasTech 在 Devices 只保留连接状态、呼吸率和 50 秒原始波形，接收速率、时间窗、暂停和趋势统计仍在全屏监控中；Polar 复用现有 `PolarH10LiveChart` 的紧凑模式，保留当前心率、状态、60 秒趋势和可展开的 RR 趋势，ECG／ACC 开关移入独立 Recording options，电量和设备时钟状态移入连接卡。Sensors → Live Data 的 Polar 完整心率分区、参与者编辑和统计不变；没有修改 BLE、录制、时间戳或文件写入逻辑。完整 Flutter 222 项测试、修改文件静态分析及 Android arm64 debug 构建通过。S24 Ultra 实机已在 ElasTech 和 H10 同时保持连接并接收数据的情况下核查紧凑页面、Polar 完整 Live Data 和 ElasTech 全屏监控，未见布局溢出；手机端 APK 哈希与本地一致，仍只有一个 OpenWearables 包。本轮不是四 BLE 链共存或同步精度验收。

**2026-11-19 一键连接增量：** ElasTech 与 Polar H10 共用同一套连接按钮状态：未连接显示 Connect，搜索／连接中显示 Connecting… 和 Cancel，已连接只显示 Disconnect。Polar 不再要求扫描后在列表中第二次点击 Connect；现在点击一次 Connect Polar H10 后会自动连接首个发现的可连接 H10，跳过不可连接广播，12 秒内未发现可连接设备时提示佩戴并靠近后重试。原生 disconnect 同时取消尚未完成的扫描。完整 Flutter 224 项测试、修改文件静态分析和 Android arm64 debug 构建通过，新版已覆盖安装且手机端哈希一致。ElasTech 实机一键连接成功；Polar 的 Connecting、Cancel 和无设备超时提示已实机核查，但当时 H10 已连续断连且两次扫描均未发现设备，因此本轮不能把 Polar 自动连接的实机成功记为已验收，需设备可被发现后再确认。

**2026-11-19 连接页纯数值增量：** ElasTech 和 Polar H10 的 Devices 二级页不再显示任何实时波形或趋势图。ElasTech 只显示最新原始值、呼吸率和接收状态；Polar 只显示当前心率、最新 RR 间期和接收状态。Devices 中不再显示 ElasTech 全屏图表入口、Polar 心率趋势或 RR 趋势；Sensors → Live Data 的 ElasTech 原始波形、全屏监控、Polar 完整心率／RR 图表与分析全部保留。即使关闭实时图表设置，Devices 的基础数值仍可显示。完整 Flutter 224 项测试和修改文件静态分析通过，Android arm64 debug 构建并覆盖安装成功；实机确认两类连接页均无数值以外的波形内容，手机端 APK 哈希一致。本轮未修改采集、连接编排、时间戳或文件写入。

**此前同日诊断验证：** 已确认当前呼吸带为 `Smart-H / F8:2E:0C:EF:40:F2`，完成 FFE1 原始通知及合包实机验证（3,415 次通知、3,418 帧，malformed=0）。操作、协议和同步边界见 [ElasTech BLE 采集与诊断说明](docs/elastech-ble-diagnostic.zh-CN.md)。

## 1. 当前任务与结论

项目用于在三星 S24 Ultra 上组织 OpenEarable 双耳、ElasTech 呼吸带、Polar H10 的同一会话采集。用户特别重视跨设备时间同步的可信度，后续实验不能把“时间列看起来一致”当作精确同步的证明。

最近一次完整数据分析是 **P001-V02-R01** 实机会话，已生成中文报告、图表、可复现脚本及校验结果。用户确认该轮全程静坐，没有共同物理对时动作，也没有点击同步事件标记。2026-11-22 最新软件增量是上述 LAN 只读预览，代码与本地验证已完成但实机未验收；新 ElasTech 单机联调仍暂停等待充电与手机连接，见第 0 节。

**已确认：三类设备的数据采集、保存、文件归集与软件时间记录已跑通。尚未确认：三设备实际采样的绝对同步误差。**

- 三类设备没有共享硬件采样时钟。
- 双耳有录制期间的双向时钟测量，可建立有条件的软件时间映射。
- H10 有原始设备时间戳，但其对手机的绝对偏移仍与未知传输延迟混合。
- ElasTech 只有接收时间，没有设备端采样时间戳和硬件包序号。
- `hardware_shared_clock=false`；`cross_device_accuracy_us=null`。不要因为解析、测试或拟合通过而改变这些状态。
- 软件对时仍可能满足实验需要，但必须先确定误差要求，再用独立物理参考验证。

11 月 16 日分析轮没有修改 App、固件或原始录制文件。11 月 18 日先完成独立 BLE 诊断，随后把 ElasTech 主采集、Live Data 和正式会话改为固定名称 `Smart-H` BLE；USB 仅保留对照源码，不再是默认主入口。耳机固件和既有原始录制未修改。下面的软件待办和物理验证仍需继续实施。

## 2. 已确定的产品与采集约束

| 项目 | 当前决定 |
|---|---|
| 主机 | 三星 S24 Ultra；暂停 iPad 路线 |
| 耳机 | OpenEarable 2.0.1，左右两只；本轮设备报告固件 2.3.3 |
| 耳机正式数据 | 原始 Inner / Outer 音频及传感器写入各自 SD |
| 耳机无线连接 | BLE 用于配置、实时预览和时钟测量；本工作流不使用 LE Audio 手机录音 |
| 采样配置 | 保留用户可选采样率；启停 SD 时不要重置所选频率 |
| ElasTech | 用户已明确决定保留；正式研究会话与 Live Data 均使用固定广播名 `Smart-H` 的 BLE／FFE1 通知；不再要求从 BLE 列表手动选择，也不再以 USB OTG 为默认入口；USB 仅保留对照源码 |
| Polar H10 | 官方 Polar BLE SDK；当前文档记录 SDK 8.3.0；手机保存 HR / RR / ECG / ACC |
| 文件组织 | 手机会话关联左右耳独有 SD 前缀，事后复制、哈希校验归集 |
| UI | 英文，沿用原 App 风格；三类设备平级，连接在 Devices，实时数据在 Sensors → Live Data |
| 受试者 | 姓名、出生年月、性别、身高、体重；保留参与者 / 到访 / 录制层次，例如 P001-V02-R01 |

最近版本是 research.16 的 SD 工作流。research.15 的 LE Audio 操作说明属于旧路线，不能直接套用于本轮数据。手机会话没有 WAV 是预期行为。

## 3. 路径导航

### 源码与操作说明

- App 根目录：`/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable`
- 本文：`/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/handoff.md`
- 本地耳机固件：`/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenEarable-Firmware-Capture`
- [中文操作与文件归集说明](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/docs/sd-session-capture.zh-CN.md)
- [SD 工作流说明](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/docs/sd-session-capture.md)
- [多设备时间同步实现说明](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/docs/multidevice-time-sync.md)
- [ElasTech BLE 诊断操作、JSONL 与同步边界](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/docs/elastech-ble-diagnostic.zh-CN.md)
- [手机采集＋局域网只读预览](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/docs/lan-preview.zh-CN.md)
- [此前综合同步审计](/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/sync_audit_20261113/综合复核与修复_20261113.md)

### 本轮原始输入

会话目录：

```text
/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/dataset/Samsung/OpenWearables_Recording_P001-V02-R01_2026-11-16T21-22-19.788104
```

目录内已核查 7 个原始文件：

```text
session.json
research_observations.csv
polar_ecg.csv
polar_acc.csv
collected_sd_manifest.json
earable_sd/left/P001-V02-R01_1794835339837460_left_1_1794835345415868.oe
earable_sd/right/P001-V02-R01_1794835339837460_right_2_1794835347014725.oe
```

用户原始归集来源是手机目录 `/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/dataset/Samsung`、左卡 `/Volumes/Left`、右卡 `/Volumes/Right`。这些卷是否仍挂载需按需检查；分析可直接使用已经归集的副本。

归集工具输出 `all_expected_prefixes_collected: 2 files verified, 0 copied this run.` 的意思是两个预期文件已存在且本轮核验成功，**不是零文件，也不是同步精度验收通过**。

### 本轮分析输出

报告根目录：

```text
/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/sync_P001-V02-R01_20261116
```

- [完整中文报告](/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/sync_P001-V02-R01_20261116/同步采集检查报告.md)
- [时间覆盖和双耳对时图](/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/sync_P001-V02-R01_20261116/同步检查概览.png)
- [多设备波形图](/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/sync_P001-V02-R01_20261116/多设备信号概览.png)
- `summary.json`：总体结论、源文件大小及 SHA-256。
- `input_manifest.json` / `validation.json`：初始输入清单、分析结束时原文件未变化核验。
- `earables/README.md`、`earables/summary.json`、`earables/validation.json`：双耳完整解析、质量和独立校验。
- `phone/phone_summary.json`、`phone/phone_findings.md`：H10 / ElasTech 的数量、时间与质量。
- `clocks/README.md`、`clocks/clock_audit.json`：手机锚点、T1–T4、启停及不确定性。
- `clocks/coverage_windows.csv`、`clocks/derived_windows.json`：估计覆盖交集和映射边界。
- `clocks/phone_alignment/`：派生手机 CSV；`derived_elapsed_us` 未经物理校准，`calibrated_elapsed_us` 为空。
- `derived_plot_coordinates/`：绘图坐标、来源类型和外推标志；不是物理校准后的数据集。

## 4. 本轮已核实的关键数字

会话时钟起点为 **2026-11-16 21:22:24.834004（UTC+8）**，时长 **391.879095 s**。文件夹时间比此早 **5.045900 s**，不能用文件名代替数据时钟起点。

| 检查 | 实测结果 |
|---|---|
| 会话 / 写入 | completed，无会话写入错误，无记录的 H10 / 双耳重连 |
| 原始文件 | 7 个文件哈希分析前后相同；左右 SD 与归集清单哈希一致 |
| 左 / 右 SD | 83,922,012 / 83,873,502 字节；全部解析，零截断尾字节 |
| 左 / 右音频 | 每通道 18,601,344 / 18,587,736 点；各两路，标称 48 kHz、int16 |
| ECG | 49,494 点，678 批；源时间戳观测频率 129.931855 Hz |
| ACC | 77,328 点，2,148 批；源时间戳观测频率 202.852960 Hz |
| HR / RR | 392 条 HR、515 个 RR；HR 均值约 78.92 bpm |
| ElasTech | 7,837 帧，平均接收约 20 Hz；最大到达间隔 263.345 ms |
| 手机锚点 | 28 个，CSV / JSON 完全一致；observation elapsed 无倒退 |
| 双耳对时 | 每耳 1 次录制前设偏移 + 13 次录制中只读测量；196 个探针算式核查通过 |
| 首批 H10 到达 | ECG 10.751159 s，ACC 10.664531 s；不能等同于首个采样时刻 |

ECG / ACC 源时间戳严格递增，无超过 1.5 倍中位样本间隔的缺口。耳机 IMU、气压、PPG、骨传导加速度未见超过 1.5 倍名义周期的间隔。此类连续性检查不等于已经排除硬件端所有隐性丢样。

## 5. 时间映射的解释与禁区

### 手机

`host_utc_us − origin − elapsed_us` 范围为 −4 至 +173 μs；原生墙钟相对单调时钟的残差变化范围约 0.962 ms。只能证明手机内部记录一致，不能代表外部采样误差。

### 双耳

- SD 和 T2/T3 使用相同耳机软件时钟域（uptime + offset），能够关联。
- 录制前设入的偏移为左 −1000 μs、右 −3995 μs，已经存在于 SD 时刻中；不能重复应用。
- 后续映射使用录制期间 `measure_only` 的残余偏移。左 / 右偏移中位数 +0.638 / +3.086 ms；往返传输时间中位数 17.276 / 18.907 ms。
- 条件性时钟不确定范围半宽中位数约 10.882 / 12.129 ms，未包括 ADC / FIFO / 中断 / 滤波及未测漂移。**不要写成“三设备误差只有 0.6–3 ms”或“已验证 ±12 ms”。**
- 最后探针位于左 360.630 s、右 361.044 s，没有新发的停止时探针。SD 末端距最后探针约 28–29 s，开始处也有约 1.6–2.5 s 的外推；已经保存标志。
- 双耳顺序启停，右音频比左晚开始约 1.832 s、晚结束约 1.553 s。这是录制范围差异，不能认定为同等大小的时钟偏差。

### H10

- 必须保留和使用 `device_timestamp_ns`；不要用样本序号除以标称率替代它。
- 本轮 ACC 按 200 Hz 重建会在末端相对源时间轴晚 **5.437704 s**；ECG 按 130 Hz 重建会早 **0.199671 s**。这是重建方法的风险，不能据此声称原 CSV 已丢失这些时长。
- 源时间 / 手机接收时间的下包络拟合仍含未知最短传输延迟。拟合残差小不能证明绝对对齐准确。
- 模型给出的首样本为 ECG 10.089631 s、ACC 10.056387 s；直接转换设备历元的结果早约 1.013 s。二者都未经物理参考校准。
- `setLocalTime` 用时约 1.052 s，不能断言它完整解释了全部时间偏差。

### ElasTech

- 接收时间不是采样时间；连续 received index 不是设备硬件包序号。
- 14 个重复接收时间来自 14 次 USB 读取各包含两帧，不能擅自去重丢弃。
- 不能直接按固定 50 ms 展开后宣称恢复了真实采样时刻；若使用此模型，必须保留接收时间、估计标签和适用条件。

### 可用于初步分析的范围

- 全部选定通道的**估计时间覆盖交集**：10.089631–388.647965 s，约 378.558334 s。
- 所有输入已收到首批、尚未发出首个耳机停止命令的**流程区间**：10.751159–388.255547 s，约 377.504388 s。
- 上述两个范围均不构成“已验证的严格同步区间”；裁剪不会消除未知固定延迟。

## 6. SD 解析和波形质量注意点

- 官方库版本 `open-wearables 0.2.1`，用于头信息与载荷解码：[官方数据模型](https://github.com/OpenEarable/open-earable-python/blob/main/docs/data-model.md)。
- 原始音频交错顺序 OUTER / INNER，输出列顺序 INNER / OUTER；每包 96 字节 = 24 帧双通道 int16。
- PPG / Bone 按 `header_us + i × delta_us` 展开；已绕开本地安装版本高层便捷接口首样本也增加一次 delta 的时间偏移。
- 音频包头按 RX 缓冲释放的块结束锚点处理。块开始 / 中心是估计值，不是已经校准的 ADC 采样时刻。
- 音频包络 `t_us` 是估计窗口中心，真正原始包时间在 `earables/*_audio_envelope.npz['source_packet_t_us']`；不要混用。
- 跨 SID 文件行序时间回退是多路队列交错，不能据此报同一传感器时钟倒退。
- 本地固件 HEAD `660fbddcdcc5e570602f9199b767678e9e7f0ef1`，含工作区修改；具体源码哈希已保存。没有设备已刷入二进制哈希，不应声称本地源码与设备完全相同。

需保留质量标注：

1. 左 Inner 有 5 个高幅恒定段，共 1,702 样本 / 35.46 ms；最长约 19.46 ms。是限幅 / 饱和样现象，虽然未达到 int16 满量程，不能写“无削顶”。
2. 四路音频各有约 22 ms 启动全零块；之后未见同类全零包。相邻音频包间隔 427–550 μs，无 >750 μs 缺口。
3. 左 / 右皮肤温度记录密度约 7.761 / 7.985 Hz，配置均为 8 Hz；左耳较稀，原因未定位。
4. 呼吸带在 72.832 s 和 124.822 s 有两个单帧突变候选，未删除，物理或电子原因未知。
5. 双耳 Inner 的全程 RMS 相差约 14.1 dB；佩戴、密封、增益等影响未核实。

## 7. 接下来建议实施的工作

### P0：定义可验收的同步要求并补齐证据

- 由实验用途明确所需误差阈值，当前没有双方确认的数值。不要自行选择 10 / 20 / 50 ms 后称已满足需求。
- 做一次受控共同物理参考实验，在开始、中间、结束重复刺激，覆盖目标通道；区分校准事件和未参与拟合的验证事件。
- 点击 App 标记只提供操作时刻；拍手不一定进入呼吸带；ECG–PPG 含生理传播时延。不能直接用它们假定所有通道零延迟。
- 同一机械刺激在不同测点的传播与传感器响应延迟也需界定，必要时使用独立参考设备。ACC 的校准结果不能未经论证直接赋给 ECG 或耳机音频。
- 报告验证事件的偏移、误差分布、95% 分位、最大误差和首尾漂移；无真值时保留 unknown，而不是填 0。

### P1：补齐停止前后的耳机只读时钟证据

已检查的直接入口是 `lib/view_models/sensor_recorder_provider_io.dart` 的 `_finishResearchCapture()`。当前停止路径设置 `_closingTiming=true` 并停止定时器，随后停止 SD / H10、等待已有测量，最后记录手机 `session_stop` 锚点；没有专门发起新的结束只读对时探针。

建议设计：在会话记录仍打开、写时钟锁仍有效且设备可响应的阶段，明确安排有超时限制的最后一轮只读测量，保存开始 / 完成状态和失败原因。注意普通 `_probeClocks()` 可能被 `_closingTiming` 挡住；不能仅在停止末尾调用它就声称修复。

需检查正常停止、已有探针正在运行、断连、测量超时及异常停止。探测失败不能无限阻塞文件关闭，也不能造成停止过程中改写耳机时钟。验收新文件中确有结束探针，外推范围缩短，SD 数据尾部与停止日志仍可解释。

### P1：稳定时间数据合同与启动准备

- 原始设备时间、手机单调接收时间、会话时间、批次及连接段必须分别保留；所有估计坐标另存。
- 用本轮 ACC 与标称率不一致的实测结果约束后续分析：不能静默重建固定采样网格。
- 分析 H10 约 10.7 秒首批到达的准备阶段；可研究明确的准备 / 就绪流程，但不能把手机首次接收时刻当成设备采样起点或静默更改 t0。
- ElasTech 如能取得厂商硬件时刻 / 序号协议则评估接入；否则明确接收时间模型并做外部延迟稳定性验证。

### P2：可复用分析与质量管理

- 将本轮专用 SD 解析 / 映射审计整理成通用工具时，保留源时间、来源类型、分段、外推和不确定性，避免只导出看似严格对齐的 CSV。
- 对音频饱和、启动静音、温度稀疏、呼吸带突变保存质量掩码；保留原始数据。
- 继续验证更长时间、运动、USB 批量到达和断连恢复条件。单次 6.5 分钟静坐不能代表长时运动表现。

## 8. 关键源码与回归入口

以下入口已按当前工作区只读核实；后续编辑可能使行号变化，以函数名查找为准。

| 功能 | 源码与入口 |
|---|---|
| 会话启停、时钟保护、周期测量 | [sensor_recorder_provider_io.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/view_models/sensor_recorder_provider_io.dart:325)：`startRecording()`、`stopRecording()`、`_prepareWearableClock()`、`_probeClocks()`、`_finishResearchCapture()` |
| 重连、恢复 SD 选择 | 同一文件：`_startRecorderForWearable()`、`_restoreSdSelections()` |
| SD 编排 | [earable_sd_session.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/models/earable_sd_session.dart:37)：`prepare()`、`start()`、`reattach()`、`stop()` |
| SDK 配置写入 / 读回、四时间戳 | [open_earable_v2.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/third_party/open_earable_flutter/lib/src/models/devices/open_earable_v2.dart:985)：`applySensorConfigurations()`、`readSensorConfigurations()`、`synchronizeTime()`、`measureTimeOffset()`、`_measure()` |
| 共用会话时间 | [capture_session_clock.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/models/capture_session_clock.dart:5)：`CaptureSessionClock`；[capture_telemetry.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/models/capture_telemetry.dart:73)：`reset(clock:)` |
| Android 原生时钟锚点 | [MainActivity.kt](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/android/app/src/main/kotlin/edu/kit/teco/openwearables/MainActivity.kt:21)：`configureFlutterEngine()` 注册锚点方法 |
| USB 呼吸带对照（非主入口） | [elastech_usb_input.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/models/elastech_usb_input.dart:50)：保留原 `connect()`、数据回调与共享 `ElasTechFrameDecoder`，当前主采集不调用 |
| BLE 呼吸带主输入与诊断 | [ElasTechBleDiagnosticBridge.kt](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/android/app/src/main/kotlin/edu/kit/teco/openwearables/ElasTechBleDiagnosticBridge.kt)：`connectNamed` 固定名称扫描、GATT 和通知时间；[elastech_ble_diagnostic.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/models/elastech_ble_diagnostic.dart)：共享通知流、跨通知重组、preview telemetry、连接段和独立 JSONL；[research_capture.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/models/research_capture.dart)：正式 BLE 帧写入 |
| H10 原生接入 | [PolarSdkBridge.kt](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/android/app/src/main/kotlin/edu/kit/teco/openwearables/PolarSdkBridge.kt:229)：`setDeviceTime()`、`startStreamsIfRequested()`、`collectWaveform()` |
| H10 Flutter 入口 | [polar_sdk_controller.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/models/polar_sdk_controller.dart:193)：`setRecording()`、`setWaveformPreview()`、`_syncWaveformStreams()`；预览与录制分别持有请求，共用原生 ECG／ACC 订阅 |
| CSV / JSON、时钟记录 | [research_capture.dart](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/lib/models/research_capture.dart:72)：`start()`、`observeExternal()`、`_writePolarBatch()`、`recordClockAnchor()`、`recordWearableTimeMeasurement()`、`_writeManifest()`、`close()` |
| SD 归集 | [collect_sd_recordings.py](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/tools/collect_sd_recordings.py:112)：`collect()`，前缀匹配 / 复制 / 哈希校验，不执行时间对齐 |
| 手机离线时间映射 | [align_session.py](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/tools/align_session.py:448)：`align_session()`、`HostClock`、`relative_fit()`、`align_polar()`、`align_observations()` |

通用 SD 导入与物理校准尚未集成进 App。本轮 SD 解析、校时映射属于报告目录中的分析脚本，不能把它描述成 App 已具备的交互功能。

相关回归测试位于 App 根目录内：

- `test/models/recorder_clock_lifecycle_test.dart`
- `test/models/earable_sd_session_test.dart`
- `test/models/research_capture_test.dart`
- `test/models/elastech_ble_diagnostic_test.dart`
- `test/widgets/devices/elastech_ble_diagnostic_page_test.dart`
- `test/widgets/devices/capture_device_pages_test.dart`
- `test/models/polar_sdk_capture_test.dart`
- `test/models/polar_sdk_controller_stream_state_test.dart`
- `test/models/polar_waveform_preview_test.dart`
- `test/widgets/sensors/live_capture_devices_test.dart`
- `third_party/open_earable_flutter/test/open_earable_v2_time_sync_test.dart`
- `third_party/open_earable_flutter/test/open_earable_v2_configuration_readback_test.dart`
- `tools/test_align_session.py`
- `tools/test_collect_sd_recordings.py`

## 9. 当前版本、工作区与验证状态

- App 当前 Git HEAD：`38beb40`，`Merge pull request #346 from OpenEarable/codex/fix-testflight-distribution`。
- 工作区有大量既有修改和未跟踪文件，涵盖研究采集、Android / iOS、SDK 分支、UI、测试和工具。接手先看 `git status` / diff；不要把这些当作本轮分析产生，也不要用 reset / clean 清除。
- [research.16 APK](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-research.16-sd-session.apk) 本次确认存在，200,680,558 字节，重新计算 SHA-256 为 `bfd205e09f6c4b842fd779cc5c9bf987518468809cf092f738fd6b0edfbd4de9`，与发布文档一致。
- 发布记录版本：`1.6.0-research.16`，版本号 `757900`，包名 `edu.kit.teco.openWearable.research.h10`。这次编写交接没有连接手机重新核实安装版本。
- 发布文档历史记录：Flutter 208 项、耳机 SDK 96 项、Python 工具 20 项通过；曾覆盖安装 S24 Ultra 并保留数据。这些不是本轮重新执行的测试。
- 本轮完成的是原始数据解析、数量与时间计算交叉核查、哈希检查、图像检查和结论复核，输出见报告目录的 validation 文件。
- 2026-11-18 BLE 诊断增量使用 Flutter 3.47.4 / Dart 3.13.3 构建 Android arm64 debug APK 成功；完整 `flutter test --no-pub` 214 项通过，新增 BLE 文件静态分析无问题。没有修改 Gradle / AGP / Kotlin 版本配置。
- 新 APK：[openwearables-elastech-ble-diagnostic-debug.apk](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-elastech-ble-diagnostic-debug.apk)，127,463,741 字节，SHA-256 `43460e4d63f3d36bb303d169b05f21b55a9634e9e65dae9415054b67001f5d76`。这是诊断用 debug 构建，不是 research.16 发布包。2026-11-18 已安装到 S24 Ultra，包名 `edu.kit.teco.openWearable.research`，手机端 APK SHA-256 与本地一致；应用户要求已卸载旧版 `edu.kit.teco.openWearable.research.h10`，手机仅保留新版。同日完成真实 BLE 扫描、GATT、通知、合包和断开验证；USB 并行对照及四 BLE 链共存尚未做。实机原始日志与摘要在 `analysis/reports/elastech_ble_diagnostic_20261118/`。
- 2026-11-18 主采集 BLE 版：[openwearables-elastech-ble-session-debug.apk](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-elastech-ble-session-debug.apk)，125,670,969 字节，SHA-256 `8fbf3b6c2a312a19d717223a22aa08f8d08db8154d2a4880e8c8fc0982fa1fc9`。完整 `flutter test --no-pub` 221 项通过，Android arm64 debug 构建成功并覆盖安装同一包名，手机端哈希一致。普通用户界面统一显示 ElasTech，只在内部保留 `Smart-H` 作为自动识别广播名；Devices 和采集状态页使用 `Icons.air` 气流图标，蓝牙符号仅保留在连接动作按钮上。最新构建已修复 Overview 只统计 OpenEarable 的设备数／可录制状态、通用连接入口直接跳 OpenEarable 扫描及 Devices 只刷新 OpenEarable 的旧逻辑；Apps 标签已隐藏，实机核查剩余四个标签和三类设备入口均正常。
- 2026-11-19 Devices 二级页一致性版仍使用 [openwearables-elastech-ble-session-debug.apk](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-elastech-ble-session-debug.apk)，125,671,109 字节，SHA-256 `7ef724896eb0771317d3639c6b8229f92107c739ada0b144e62b9b26e142c4c1`。完整 `flutter test --no-pub` 222 项通过，本轮修改文件静态分析无问题，Android arm64 debug 构建成功并覆盖安装，手机端哈希一致。ElasTech／Polar Devices 页改为紧凑预览，Polar 的 Recording options 独立，完整分析入口保留；两项实机数据链均在线核查，但不能据此宣称四 BLE 链共存或长时间采集已通过。
- 2026-11-19 一键连接版：[openwearables-elastech-ble-session-debug.apk](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-elastech-ble-session-debug.apk)，125,673,025 字节，SHA-256 `ba98087eb82784678600a2f94134e2058f1d93ed59955f83f96c2be06db02c22`。完整 Flutter 224 项测试、修改文件静态分析和 Android arm64 debug 构建通过，覆盖安装后手机端哈希一致。两类设备共用 Connect／Connecting…／Cancel／Disconnect 状态；Polar 一键自动连接首个可连接 H10，不再显示二次确认列表。ElasTech 实机一键连接成功；Polar 的扫描、取消和无设备提示已核查，但当时设备未被发现，自动连接成功仍需补做实机验收。
- 2026-11-19 连接页纯数值版：[openwearables-elastech-ble-session-debug.apk](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-elastech-ble-session-debug.apk)，125,673,037 字节，SHA-256 `a46a6eb2edc59e4249df07a00376be2aeb573e0d8828fbf2af43edac3d33224e`。完整 Flutter 224 项测试、修改文件静态分析和 Android arm64 debug 构建通过，覆盖安装后手机端哈希一致。ElasTech Devices 仅保留最新原始值／呼吸率，Polar 仅保留心率／RR 间期；所有实时波形与趋势仍集中在 Sensors → Live Data。实机已确认两个连接页不再显示图表。
- 2026-11-19 Live Data 完整监控版：[openwearables-live-data-debug.apk](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-live-data-debug.apk)，SHA-256 `ac551912f8ce0aa99c83566b7b17bcaa0ae3e3add43d8e2312cf9f7a870c1a40`。完整 Flutter 227 项测试、修改文件静态分析和 Android arm64 debug 构建通过。ElasTech 在 Live Data 恢复完整内联指标、窗口控制、暂停和呼吸率趋势，移除 Full screen 跳转；ElasTech／Polar 增加右上状态徽章，Polar 保留完整心率仪表盘。新增录制期间 ECG 与 X／Y／Z 加速度 5 秒预览，横轴使用逐样本 `timestamp_ns`，缓存有界、断档断线、刷新限频且可暂停；Devices 仍只显示数字，正式录制／BLE／时间戳／文件写入未改。浅色／深色及 1.3 倍字体的 Flutter 渲染已人工检查。APK 已覆盖安装且手机端哈希一致，但设备处于数字密码锁屏，新版实机页面和真实 H10 ECG／ACC 流尚未验收。

- 2026-11-19 Live Data 真实预览修正版：[openwearables-live-data-preview-debug.apk](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-live-data-preview-debug.apk)，125,696,601 字节，SHA-256 `f79c1facefc83a5892c6e4f57f902b8518ba00c5831805e62cf0cbabc32c5393`。完整 Flutter 229 项测试、修改文件静态分析和 Android arm64 debug 构建通过，覆盖安装后手机端哈希一致。Live Data 主动请求 ECG／ACC，预览与正式录制分别持有请求并共享原生流；断连时释放也会清除原生标记。S24 Ultra 实机未开始正式录制即收到并渲染真实 ECG／ACC，最终版刻度无重叠；截图和 SHA-256 已保存到 `analysis/reports/openwearables_live_data_20261119/`。14:22 发生一次配对协商断连（GATT 22），14:26 重连后验收；正式录制启停组合、长时稳定性和四 BLE 链共存仍未完成实机验收。

- 2026-11-19 Receiving 呼吸灯与右上角对齐版：[openwearables-live-status-top-right-debug.apk](/Users/luozhou/Documents/PostDoc/jobs/asthma/OpenWearables-Capture/open_wearable/build/app/outputs/flutter-apk/openwearables-live-status-top-right-debug.apk)，198,958,378 字节，SHA-256 `9121be18e28cfa936fc2a6c1a8a2e8b408bf69afe9c8c4d5ea8b8c45ad097b48`。完整 Flutter 231 项测试和修改文件静态分析通过，Android debug 构建并覆盖安装后手机端哈希一致；全仓静态分析另有 13 条非本轮文件的既有 info。Receiving 使用绿色呼吸灯，减少动态效果时静止，ElasTech／Polar 状态统一固定在卡片右上角；未设置参与者时 Polar 灰色无指针仪表盘不变。S24 Ultra 实机已核查不同动画相位及真实 ECG／ACC 三轴，截图和 SHA-256 见 `analysis/reports/openwearables_live_data_20261119/`。正式录制启停组合、长时稳定性和四 BLE 链共存仍未完成实机验收。

## 10. 复现入口

Python：`/Users/luozhou/miniconda3/envs/COPD/bin/python`。已验证环境版本：Python 3.10.20、numpy 2.2.6、pandas 2.3.3、scipy 1.15.3、matplotlib 3.10.9、open-wearables 0.2.1。

以下命令只重建本轮派生分析，默认覆盖对应分析输出，不修改原始会话；复用已有的 `clocks/phone_alignment/` 模型结果。脚本默认路径及报告部分文字绑定本次会话，**不要直接当作已支持任意新会话的通用流水线**。

```bash
CAPTURE_PY='/Users/luozhou/miniconda3/envs/COPD/bin/python'
CAPTURE_REPORT='/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/sync_P001-V02-R01_20261116'
CAPTURE_SESSION='/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/dataset/Samsung/OpenWearables_Recording_P001-V02-R01_2026-11-16T21-22-19.788104'

"$CAPTURE_PY" "$CAPTURE_REPORT/earables/analyze_earables.py"
"$CAPTURE_PY" "$CAPTURE_REPORT/earables/validate_outputs.py"
"$CAPTURE_PY" "$CAPTURE_REPORT/phone/analyze_phone.py"
"$CAPTURE_PY" "$CAPTURE_REPORT/clocks/audit_clocks.py" "$CAPTURE_SESSION"
"$CAPTURE_PY" "$CAPTURE_REPORT/clocks/audit_derived_windows.py" "$CAPTURE_SESSION"
"$CAPTURE_PY" "$CAPTURE_REPORT/build_report.py"
```

如需独立复算手机时间映射，另用**不存在或为空**的输出目录；工具会拒绝覆盖已有结果：

```bash
"$CAPTURE_PY" "$CAPTURE_REPORT/clocks/align_session_snapshot.py" "$CAPTURE_SESSION" --output "$CAPTURE_REPORT/clocks/phone_alignment_recheck"
```

上述新结果供单独比对。`audit_derived_windows.py` 当前仍固定读取 `clocks/phone_alignment/`；要换用新结果，应在独立分析副本中明确调整输入路径，保留旧报告及其来源记录。

原始文件 hash、工具快照 hash、边界与假设已经保存在报告，不需要为写交接再次全量解析。修改实现后再运行与改动相关的回归测试和实机验收，软件测试通过仍不能替代物理同步测量。

## 11. 接手后的最短阅读顺序

1. 先读第 0 节，确认当前是新 ElasTech 单设备联调，且本轮尚未连接手机或新带。
2. 读本交接及完整中文检查报告，理解“已采集”和“同步精度已验证”的边界。
3. 读当前 SD 中文操作说明，避免退回 LE Audio 旧流程；读 ElasTech BLE 诊断说明，避免把旧 MAC 或接收时间误当新设备身份／采样时间。
4. 新带充电完成后按第 0 节顺序先做独立 BLE 检查和重连，再逐步加入其他设备；没有证据前先不改采集代码。
5. 查看工作区 diff 和上文源码导航，确认实际停止路径与时间字段；不要用 reset / clean 清除既有修改。
6. 单带及多设备稳定性明确后，再处理结束对时证据和共同物理参考验证；保留原始数据和研究所需设置。

本文件记录截至本次交接的状态；后续结论应以新的实机文件与独立验证为准。
