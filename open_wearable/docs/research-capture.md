# OpenEarable、ElasTech 与 Polar H10 联合采集

开发基线为 OpenWearables 1.6.0 的上游提交 `38beb402e27c6f9ffff2e0e5a259bc3821e4ddc1`。本地分支实现 Android USB OTG 接收、Polar H10 同会话导出及耳机 BLE 传感器数据的统一观测记录，配套实验固件增加双通道 PCM 传输。ElasTech 已有 S24 Ultra 单设备静坐试采；双耳音频、H10、联合采集和运动场景仍待实测。

## 统一会话时钟与 ElasTech 实时监测（2026-11-09）

S24 Ultra 首轮记录共 2870 帧，首末帧跨度 143.442440 秒，平均接收率 20.001054 Hz。已保存帧全部按 V2.0 手册第 3 页正确解码。旧版 JSON 流末次接收时间比 CSV 晚 1.486815 秒：Dashboard 统计时钟在 USB 打开前启动，而 ResearchCapture 在打开后另启时钟。这是两个起点混用，不是已测得的设备传输延迟。

新版以 `CaptureSessionClock` 统一 CSV 事件、各流统计、图表和录制时长。USB 打开等待包含在会话时长中。统计直接接收 CSV 所用的同一个 `elapsedUs`，不重新读取时钟。`session.json` 升为 `schema_version: 2`，明确 `clock_notes.elapsed_clock_domain: capture_session_monotonic` 和 UTC 起点；每个流新增首帧时间、时钟域、最长接收间隔和超过 2 秒的已完成帧间隔数。设备自身时间戳保持原样，跨设备精度仍未验证。旧版 v1 原始文件保持不变，不能给以后记录套用本次的 1.486815 秒偏移。

在 **Sensors → Recorder** 选择 **ElasTech USB belt** 并开始录制后，Research capture 内显示 **ElasTech respiration**。界面全部英文，沿用原项目 `AppTheme`、Material Card、字体、按钮、间距及深浅色主题：

- **Raw waveform**：10 / 30 / 50 秒窗口，横轴按真实会话接收时间绘制，纵轴为未标定原始值。
- **Respiratory rate**：显示设备第四字节的有效非零估计及最近 3 分钟阶梯趋势。0 显示等待估计，并在曲线上留空；不解释为零呼吸。
- **Mean receive rate**：用收到的帧数和首末帧时间计算，不照搬厂家截图中的 50 Hz，也不将原始值擅自标成 pF。
- **Full screen / Pause charts / Resume charts**：全屏监测及仅暂停曲线显示；后台采集、接收统计和文件保存不受影响。新会话会清空旧图表及暂停状态。
- 显示收到的帧数、最长接收间隔、超过 2 秒的帧间隔和当前断流提示。大于 2 秒的缺口不连线，不将接收间隔计数冒充设备丢包计数。

图表内存最多保留最近 180 秒且不超过 5000 个点，通知最多约 4 次/秒；这只限制界面缓存，不截断原始导出。截图使用首轮 CSV 的本地回放验证，明确标为回放，不是新版 APK 的实机运行证据。

第二轮验收：保持 **Demo replay** 关闭，安装新版后连续采集 5–10 分钟，检查真实波形、约 20 Hz 接收率、有效频率字段和暂停显示时帧计数继续增加。停止后分享单个 ZIP。核对 `schema_version=2`、ElasTech 的 `last_received_elapsed_us` 精确等于 CSV 最后一条 `elastech_frame` 的 `elapsed_us`，且不超过会话总时长。USB 授权、锁屏与持续采集稳定性仍以新一轮 S24 Ultra 实测为准。

本机验证：静态检查无问题，完整 Flutter 测试 167 项通过，回放界面验证 6 项通过（375 px 手机、横屏、平板、2 倍字号、深浅色和减少动画）。USB 回归用例模拟 1.5 秒打开延迟，并检查 CSV、图表缓存和 JSON 的时间戳精确一致；双耳及 Polar HR/ECG 路径也检查相同不变量。暂停显示后仍收到新帧、新会话清空旧状态、全屏返回和原有 ZIP 分享测试均通过。

APK：`build/app/outputs/flutter-apk/openwearables-research-clock-belt.apk`，版本 `1.6.0-research.3`，versionCode `747592`，ARM64，包名 `edu.kit.teco.openWearable.research`。签名验证通过，证书与上一版 research.2 相同，可覆盖安装；不需要卸载旧版。SHA-256：`2ed7f7df0e86bc250da57eb55e51ce044505c6b831403ab49adcfaf2d7ed858f`。这是本地构建和回放验证，尚未在 S24 Ultra 上验收新版。

[Light preview](images/elastech-monitor-light.png) · [Dark preview](images/elastech-monitor-dark.png) · [Tablet preview](images/elastech-monitor-tablet.png)

## Dashboard 与 Polar 官方 SDK（2026-11-08）

现在可先实现和使用 Android 采集 Dashboard，H10 尚未到货不阻碍接口开发、界面检查和导出验证。当前实现入口是 **Sensors → Recorder → Research capture**。用户侧仍只有一个 Flutter Android App。

- **设备状态**：显示 OpenEarable 连接及左右侧、ElasTech USB 选用状态、H10 连接／最新心率／RR。录制期间显示每个收到的数据流的计数和接收速率，呼吸带与心率有近期趋势预览；未收到原始麦克风时明确显示缺数据。连接成功不等于必需数据流已齐全。
- **H10 官方 SDK**：Android 原生桥接 `PolarSdkBridge.kt` 固定使用 `com.github.polarofficial:polar-ble-sdk:8.3.0`，由 Dart 的 `PolarSdkController` 管理。可扫描、连接、断开 H10，读取 HR、RR、电池、设备信息，并在录制期间按开关请求原始 ECG。启动 ECG 前查询设备支持和可用设置，记录实际返回的设置；数据中的 ECG 微伏值及 SDK 纳秒时间戳原样保留。HR 同时保存原始 1/1024 秒 RR 数值、整数毫秒值及接触状态。当前没有接入 H10 加速度、离线记录或固件升级。
- **连接方式**：H10 使用 Dashboard 内的 **Find H10**，不要同时在旧 Devices 入口连接同一 Polar。代码会阻止两条接入路径同时开始录制。H10 不在线时，允许先记录现有输入；正式全部设备验收仍需核对每个必需流。
- **会话文件**：统一保存到现有 Recorder 目录。`session.json` 已实现，包含真实／模拟来源、设备 ID／左右耳／可读取的固件信息、时钟含义、接收计数、文件清单和异常状态。不能读取的设备信息保留空值。`research_observations.csv` 保留耳机传感器样本、USB 帧、Polar SDK 批次与事件。Polar ECG 批次位于 `values_json`，不是已经对齐的 UTC 心搏时间。完整采样配置读回、PCM 二进制存储仍待补齐。
- **演示回放**：录制前打开 **Demo replay**，然后使用同一个 Start／Mark／Stop／Share 流程。该模式使用确定性的生成测试信号，不是受试者数据，也不是实际 8 kHz 音频负载测试。界面标记 **DEMO · SYNTHETIC**，会话标记 `synthetic_demo` 和 `not_for_analysis`；代码阻止与真实设备事件混写。录制中不能切换模式。该模式不打开 USB，不订阅真实耳机记录，也不启动 H10 ECG。
- **异常**：SDK 错误、USB 断开、耳机断开和文件错误会被记录／提示。其他输入可以继续，接收停止的流显示 stale；目前不自动重新连接 H10。

Android 研究构建最低版本设为 Android 13（API 33），目标为 S24 Ultra。SDK 原始许可证随 APK 打包并登记到 Flutter licenses。官方依据：[SDK 8.3.0](https://github.com/polarofficial/polar-ble-sdk/tree/8.3.0)、[H10 功能](https://github.com/polarofficial/polar-ble-sdk/blob/8.3.0/documentation/products/PolarH10.md)。H10 官方文档列出的 ECG 采样率为 130 Hz；当前设备尚未到货，真实连接、ECG 开流和与其他设备共存仍待验收。

### 本次软件验证（2026-11-08）

- 完整 `flutter test --no-pub`：**152 项通过**，含官方 SDK 事件转存、RR 原码／ECG 纳秒时间戳、真实与模拟数据隔离、完整演示录制流程。
- `flutter analyze --no-pub`：无问题。
- 界面专项：浅色、深色、320 px 宽度与 200% 文本缩放测试通过；真实 Flutter widget 渲染已人工检查。预览只展示无设备状态，不是手机实拍：[浅色](images/research-dashboard-light.png)、[深色](images/research-dashboard-dark.png)。
- 最终 `flutter build apk --debug --no-pub` 成功；`apksigner verify --verbose` 通过（v2 签名）。安装包为 `build/app/outputs/flutter-apk/app-debug.apk`，包名使用 `.research` 后缀。
- APK SHA-256：`c39d90daa506ad48e71208a01bcd9a1771b09f99e35e482502dd534b0e065164`。
- H10 实机开流、ElasTech 手机 USB 链路、双耳四路原始音频、锁屏续录和跨设备时间对齐均未实测。本次未生成／刷入新的耳机目标固件。

## 录制分享修复（2026-11-09）

用户在 S24 Ultra 上反馈：录制条目内能看到 `research_observations.csv` 和 `session.json`，但通过 LANDrop 分享整条录制时只收到 JSON。原生端原先把所有文件以多个附件交给 Android 分享面板；没有将会话包装成一个文件。两个原文件仍在录制目录，用户反馈指向分享兼容问题，不能据此判定采集数据丢失。Android 对混合类型多附件的接收取决于目标应用，参见[官方分享说明](https://developer.android.com/develop/ui/compose/sharing/send#multiple-content)。

现在原生端的“分享录制文件夹”会重新读取磁盘目录，在后台 isolate 中生成单个 `OpenWearables_Recording_….zip`，以 `application/zip` 发送。ZIP 包含 CSV、会话 JSON 以及其他实际存在的录制文件，保留子目录；不包含尚未写完的 `.tmp` 文件。打包使用文件流，原始文件不移动、不删除。ZIP 放在独立 App 缓存目录，不会混入录制内容，也不会在接收应用读取前立即删除。

若录制目录为空，或研究会话缺少 CSV／清单列出的文件，会显示错误，不会把只含元数据的包当作完整会话分享。原有单文件分享继续保留。停止录制写入完成前暂不开放最新录制条目的分享入口。Web 分享实现未改，本次目标是 S24 Ultra 的原生 APK。

验证：新增 6 项导出回归测试；完整 Flutter 测试 **158 项通过**，静态检查无问题。测试检查实际发往原生分享通道的文件数量和 MIME 类型，并解压 ZIP 逐字节核对 CSV、JSON、二进制文件；覆盖过期 UI 列表、重复导出、缺文件、旧录制和单文件导出。APK 构建及签名验证通过，新旧签名一致，包名均为 `edu.kit.teco.openWearable.research`，新版本为 `1.6.0-research.2`，版本码已增加。当前没有连接的 Android 设备，**尚未在 S24 Ultra → LANDrop 上复测**。

更新方式：覆盖安装 `build/app/outputs/flutter-apk/openwearables-research-share-fix.apk`，不要先卸载研究版，以保留现有录制。打开原来那次录制，点击文件夹右侧分享图标，选择 LANDrop。接收端应收到一个 ZIP；解压后确认至少同时包含 `research_observations.csv` 与 `session.json`。无需重新采集。

安装包 SHA-256：`e170852ed75d44aa53ff517a06ef3091c7f99e98bcb752894074b262fcf0b7d5`。

## ElasTech 接入决定（2026-11-08）

用户已确认手头有 USB OTG，并选择继续利用现有接收器方案。因此本阶段的主路径确定为：**呼吸带 → 无线蓝牙 → 原装 USB 蓝牙接收器 → OTG → S24 Ultra 上同一个 Flutter Android App**。OTG 转接件与原装接收器是两个不同部件；OTG 本身不接收呼吸带无线信号。手机蓝牙直连协议核查不再是当前联调的前置条件。

复用现成硬件和已公开的串口协议可继续验证现有 USB 接入代码。说明书描述的是 PC 接收流程，因此仍需在 S24 Ultra 上实测 USB 授权、CH340 接收、锁屏连续记录、运动时连接稳定性，以及与耳机和 H10 的时间对齐；不能称为已经验证的手机即插即用方案。

**USB OTG 不是呼吸带连接手机的硬件必需条件。** 用户提供的《智能呼吸监测带使用说明书 V2.0-240510》第 2 页明确描述安卓“韧和天下”App 通过手机蓝牙直接连接呼吸带；第 3 页的 CH340 USB 接收器流程针对 PC。[厂家产品页](https://www.elas-tech.com/posts/5549.html) 同样说明可通过蓝牙将数据传至手机 App，并可提供二次开发通讯协议。

当前 USB 实现选择了说明书中已给出帧格式的接收器串口接口，不代表设备不支持蓝牙直连。说明书与所核查网页未明确标注 BLE／经典蓝牙类型，也未提供手机端服务与特征 UUID、订阅／启动命令等接口细节。串口五字节格式不能未经验证就当作蓝牙接口的完整协议。如果以后需要去掉接收器，再核实设备实际蓝牙类型和厂家接口资料。下文 USB 流程即本阶段主方案的原型，尚未实现 ElasTech 蓝牙直连接收。此决定不改变 Flutter Android App 的选型。

## 当前目标与选型（2026-11-07）

目标是三类设备的数据实时汇入同一台主机，由一个程序统一管理会话、记录时间并保存。已确认硬件为 OpenEarable 2.0.1 左右双耳、三星 S24 Ultra、ElasTech USB 接收器及 Polar H10。耳机必须无线。保留左外、左内、右外、右内四路音频及双耳 IMU，采样率取实测能稳定承载的最高档位。用户接受适当降低音频采样率。耳机当前安装的固件版本和手机 Android／One UI 版本尚未读取。

选择官方 [OpenEarable/app](https://github.com/OpenEarable/app) 的 Flutter **Android 原生端**作为唯一采集前端。官方 Dashboard 是该 App 的 Web 部署，官方也推荐 Android App。原生端便于直接使用 USB Host、蓝牙、音频采样时间戳、后台服务及持续文件写入。Web 平台不作为本项目的采集实现目标，原仓库的 Web 文件仍保留。[官方平台说明](https://open-earable.teco.edu/)、[Android USB Host](https://developer.android.com/develop/connectivity/usb/host)。

截至核查日，最新发布的 OpenEarable 2.x 固件是 [v2.3.3](https://github.com/OpenEarable/open-earable-2/releases/tag/v2.3.3)。以下是上游固件限制，实验分支的改动见下一节。

- [DefaultSensors.h](https://github.com/OpenEarable/open-earable-2/blob/v2.3.3/src/ParseInfo/DefaultSensors.h#L139-L153) 中，原始双麦克风传感器只声明存储功能，未声明普通 BLE 传感器流功能。IMU 可经 BLE 传输。
- 官方提供另一条 LE Audio 音频路径，但 [audio_system.c](https://github.com/OpenEarable/open-earable-2/blob/v2.3.3/src/audio/audio_system.c#L120-L133) 使用 LC3 编码并将耳机上行配置为一个通道。[麦克风选择服务](https://github.com/OpenEarable/open-earable-2/blob/v2.3.3/src/bluetooth/gatt_services/audio_config_service.c#L36-L57) 在两路麦克风中选择一路。[App 录音实现](https://github.com/OpenEarable/app/blob/38beb402e27c6f9ffff2e0e5a259bc3821e4ddc1/open_wearable/lib/view_models/sensor_recorder_provider_io.dart) 也将系统音频输入设为单声道。这不能视为已实现两路独立原始音频实时上传。
- 若需保留 ADC 原始样本，必须进一步验证或开发耳机固件的双通道原始数据传输，以及对应 SDK 和 Android 接收端。需要在目标采样率、单双耳及其他 BLE 流并行的条件下实测吞吐、丢帧、时间戳和漂移。尚未证明现有无线链路能满足要求。

统一点击开始不代表各设备在同一物理时刻采样。跨设备偏移、传输抖动和时钟漂移必须量化后才能报告同步精度。

## 双耳无线实验实现

四路 48 kHz、16 bit PCM 的纯音频负载为 `4 × 48000 × 16 = 3.072 Mbit/s`，每小时约 1.3824 GB，尚未计入任何协议开销和其他传感器。nRF5340 的 BLE PHY 标称最高 2 Mbit/s，不能将这个数字当作应用有效吞吐。[Nordic 芯片说明](https://www.nordicsemi.com/products/nrf5340)。LE Audio 编码流与不经 LC3 压缩的 PCM 不能混为一谈。

| 每路音频采样率 | 双耳四路 PCM 净负载 | 本项目状态 |
| --- | --- | --- |
| 8 kHz | 512 kbit/s | 首个联调档位，未经过三星实测 |
| 12 kHz | 768 kbit/s | 后续吞吐测试候选 |
| 16 kHz | 1024 kbit/s | 后续吞吐测试候选，不能保证可稳定运行 |
| 48 kHz | 3072 kbit/s | 不作为当前无线原始四通道方案 |

首轮同时启用双耳 IMU 100 Hz、H10 HR/RR 和 ElasTech。其余耳机传感器按实际需求逐项加入并重新测量吞吐。低采样率 PCM 来自原有低通／降采样链路，未经过 LC3 编码。8 kHz 和 16 kHz 的奈奎斯特频率分别为 4 kHz 和 8 kHz，不能保留 48 kHz 录制的完整频带。

固件源码位于相邻的 `OpenEarable-Firmware-Capture` 仓库，详见[固件实验说明](../../../OpenEarable-Firmware-Capture/RESEARCH_CAPTURE.md)。开发分支为 `feat/wireless-research-capture`，基于上游 `660fbddcdcc5e570602f9199b767678e9e7f0ef1`。实验开关 `CONFIG_RESEARCH_MICROPHONE_BLE` 默认关闭，`research_capture.conf` 显式开启。开启后，麦克风公布传感器 streaming 能力，默认选择 8 kHz，并允许最高 16 kHz 的实验传输。复用既有 GATT 特征、MTU 分包和 Flutter SDK 2.5.0 的通用解析器。**正式固件不会因为只安装 APK 就具备这个能力。**

App 的原生 Recorder 现在始终生成 `research_observations.csv`，即使没有启用 ElasTech USB。新增 `sensor_definition` 和 `sensor_sample` 事件，保留设备标识、传感器名、设备时间戳及单位指数、收到的样本计数、各通道数值，并与 H10 和呼吸带使用同一手机单调时钟。MICROPHONE 在此文件中转换为有符号 PCM16，原有各传感器 CSV 继续保留 SDK 数值。`received_sample_index` 仅为手机收到的样本计数，不是设备包序号，不能据此宣称没有丢包。`elapsed_us` 是 SDK 解包后的回调观测时间，不是无线到达硬件的时间。

Android 增加 `connectedDevice` 前台服务和采集期间的 CPU 唤醒锁，覆盖 BLE 和 USB 采集。仍需在 S24 Ultra 上验证锁屏、省电模式和实际运动时长。首轮试采关闭原有的高频传感器实时曲线；Dashboard 仅低频刷新接收统计、呼吸带和心率趋势，仍需测量其开销。输出暂以 CSV 为主，音频批量二进制保存和高采样率绘图优化仍未实现。

时间限制包括 I2S 回调抖动、降采样滤波延迟、独立耳机时钟漂移及 BLE 缓冲。固件用输入块回调时间减去 500 µs 作为块首时刻估计，未补偿滤波延迟。既有 V2 批量协议使用整数微秒间隔，编码器对相对传入时间的批内误差限制为 32 µs。这个限制只描述打包算法，**不是跨设备同步精度**。ElasTech 和 H10 标准通知本身的时间限制见下文。

已通过本机生产 C 编码器的 ASan／UBSan 测试，以及 C 端生成的固定数据包到官方 Dart 解码器的兼容性测试。完整固件构建和实机验收结果应单独记录，不能用这些测试替代。当前没有连接到可测试的 Android 手机。

2026-11-07 本机验证记录：

- `flutter analyze --no-pub`：无问题。
- `flutter test --no-pub`：146 项通过，包含四通道所需的双轴解码、独立设备计数和时间戳保存测试。
- `flutter build apk --debug --no-pub`：成功；`apksigner verify --verbose`：通过。产物为 `open_wearable/build/app/outputs/flutter-apk/app-debug.apk`（从 App 仓库根目录计算）。
- `python3 -B -m unittest discover -s tools/tests -v`：4 项通过，含伪终端串口测试。
- 固件主机协议测试：ASan／UBSan 通过。完整目标构建未完成：官方 nRF Connect SDK 3.4.1 工具链与源码包下载均发生 I/O 中断，工具链独立续传随后超时并出现 DNS 解析失败。没有生成可供刷写验收的实验固件。
- 实机测试：未执行；没有连接到可测试的 Android 手机／耳机。APK 构建成功不证明四路音频已能实时进入 S24 Ultra。

**当前是实验源码和 App 接入原型，尚未完成三类设备无线联合采集实测。** 两只耳机是两个独立 BLE 外设，加上 H10，共需手机同时维持三个 BLE 外设连接。

## 下一阶段代码修改清单（2026-11-08）

本节是对当前原型的后续实施安排，未完成项不能视为已有功能。用户侧仍只有一个 Android App；手机代码与耳机固件分别维护在两个上游仓库的本地分支中。

| 范围 | 已有代码 | 下一步修改或验证 |
| --- | --- | --- |
| ElasTech USB | `lib/models/research_capture.dart` 已实现 CH340 打开、115200／8N1、五字节帧重组、首帧等待、停传及拔出事件 | 用原装接收器实测 VID/PID、帧内容、接收节奏和锁屏稳定性；实测前不推定呼吸带采样率。当前不实现手机蓝牙直连 |
| Polar H10 | 已增加官方 SDK 原生桥接，接入 HR／RR、可选 ECG 和设备事件；原有标准 HR 接口仍保留 | 待设备到货后实测连接、接触状态、ECG 开流、断连及联合负载 |
| 会话控制 | `lib/view_models/sensor_recorder_provider_io.dart` 统一启停 Recorder 与 ResearchCapture | 为联合采集增加明确的就绪检查和开始／结束／异常状态；两耳、H10、USB 以及各必需流缺失时指出缺项。保留单设备调试路径 |
| 会话信息 | 已实现 `session.json`：数据来源、设备 ID、左右耳、可读取固件、时钟含义、文件清单、计数和异常状态 | 继续补齐耳机采样配置读回和经过实测的时钟映射参数；未知值留空 |
| 原始音频存储 | 当前每个样本写入传感器 CSV 和 research CSV | 增加按耳、按段批量写入的双通道 PCM 文件，并配套记录每段首时间戳、帧数、采样率及缺口。停止逐样本重复写入两份音频 CSV；IMU、呼吸带和 HR/RR 继续保存表格数据。文件格式与元数据写入完成后再改变默认导出 |
| 质量与同步 | 已有手机单调接收时钟、耳机源时间戳、手动事件标记、每流接收计数／速率、USB 停传检测及错误提示 | 补齐时间缺口、连接中断和存储错误的分类统计；结合固件丢样计数及参考事件评估偏移、漂移。软件同会话启停不能作为硬件同步证据 |
| Android 持续采集 | 已增加 connectedDevice 前台服务及 CPU 唤醒锁 | 在 S24 Ultra 上实测锁屏、停止录制、存储失败及实际运动时长，确认文件完整关闭和状态可见 |
| 耳机固件 | 相邻仓库已有实验性 OUTER／INNER PCM 经 GATT V2 传输路径，8 kHz 起步 | 完成标准与实验配置目标编译，加入可导出的采样／丢弃计数，再验证单耳、双耳及联合负载。12／16 kHz 仅在上一档稳定后测试 |

建议推进顺序：先用当前 APK 验证 USB、H10 和双耳 IMU 的现成链路；并行完成耳机固件构建及会话／存储补齐；随后从单耳双麦克风扩展到双耳四麦克风，最后加入全部设备进行持续采集和时间对齐验收。硬件未连接时，可继续完成编译、协议回放和文件一致性验证，但不能代替实测结论。

`session.json` 已实现；批量 PCM 输出仍是计划项。当前实际输出为传感器 CSV、`research_observations.csv` 和会话 JSON，旧 APK 不会自动具备新功能。

## 联调流程

1. 先完成实验固件目标编译与受控安装。在 **Devices** 连接两只 OpenEarable，在 **Sensors → Recorder → Research capture → Find H10** 通过官方 SDK 连接 H10。检查 H10 心率，等两只耳机分别完成时间同步。在 **Sensors → Configure** 中将每只耳机的 MICROPHONE 设置为 **Stream、8 kHz**，IMU 设置为 **Stream、100 Hz**。确认每只耳机均有 OUTER 和 INNER 轴，记录设备 ID 与左右耳对应关系。关闭系统麦克风录音；它不负责这四路原始 PCM。未安装实验固件时，只能先验证原有 BLE 传感器、H10 和 USB 链路。
2. 将 ElasTech 原装接收器经支持 USB 主机模式的 OTG 转接头插入手机。接收器完成配对后，按呼吸带控制盒 M 键开始发送。
3. 在 **Sensors → Recorder** 打开 **ElasTech USB belt**，点击开始并授权 Android USB 访问。当前识别 CH340 `1a86:7523`。收到首个有效帧后开始 Local Recorder 采集。打开 USB 选项也允许先单独试采呼吸带。
4. 在记录可识别物理参考事件时点击 **Mark sync event**，标记只表示操作时间。结束后分享整个录制目录。若另开 SD 备份，记录各耳文件前缀并另行归档 `.oe`；SD 备份不替代无线实时采集。

本次录制目录包含 `research_observations.csv`。其中 `elapsed_us` 是统一会话初始化后启动的手机单调时钟（v2 包含 USB 打开等待），`host_utc_us` 是回调时的手机 UTC 墙钟。启用 USB 时，会先保存呼吸带预检数据，收到首个有效帧后再启动其余 Recorder 订阅，因此开头不一定所有流都有数据。文件包含耳机传感器样本、ElasTech 原始数值／频率字节／帧十六进制、H10 心率和每批 RR 间期，以及手动标记、USB 停传／恢复／拔出和开始时可读取的耳机时钟同步状态。官方 Polar SDK 路径同时保留原始 1/1024 秒 RR 与整数毫秒转换；原有标准 HR 路径只保留其 SDK 返回的整数毫秒。USB 拔出后，其他流可继续写入，重新插入后需开始新会话。Android 调试构建使用 `.research` 包名后缀，可与正式版并存。

## 数据来源和实现入口

| 设备 | 实验分支数据 | 实现入口 |
| --- | --- | --- |
| OpenEarable 2.x | 每耳 OUTER／INNER PCM16，以及 IMU 等 BLE 传感器；原始音频依赖实验固件，尚未实机验收 | 固件复用 I2S 降采样及 GATT V2 编码；App 复用 SDK 解码，`ResearchCapture.observeSensor` 保留设备时间戳与手机观测时间 |
| ElasTech | 胸带拉伸原始值，用于呼吸节律或相位参考 | Android 通过 USB OTG 与附送接收器通信 |
| Polar H10 | 心率、RR 间期及可选原始 ECG | 优先使用 Dashboard 的官方 Polar SDK 桥接；标准 HR 接口作为原有路径保留，禁止同一会话同时使用两种连接 |

原有 OpenEarable SDK 的 H10 标准 HR 路径：心率值使用流建立后的相对毫秒，心率变异性值使用手机墙钟毫秒。虽然后者对象带有 `rrIntervalsMs`，通用 Recorder 输出的是派生指标 RMSSD 和 SDNN。本地附加文件使用统一接收时间记录心率与 RR。参考 [Polar 适配器](https://github.com/OpenEarable/open_earable_flutter/blob/v2.5.0/lib/src/models/devices/polar_factory.dart)、[HRV 值结构](https://github.com/OpenEarable/open_earable_flutter/blob/v2.5.0/lib/src/models/capabilities/sensor_specializations/heart_rate_variability_sensor.dart#L121-L137) 和 [Polar H10 文档](https://github.com/polarofficial/polar-ble-sdk/blob/master/documentation/products/PolarH10.md)。

## 会话和同步

`session.json` 使用 Local Recorder 文件夹名作为会话标识，自动记录可读取的设备 ID／左右侧／固件、各流时钟含义、文件、计数和异常。完整采样设置与时钟映射参数仍需补齐；如启用 SD 备份，另行记录其文件前缀。对带有设备时钟的数据保留原始时间戳和单位，并为每只耳机单独核对时钟映射。

固件的 `micros()` 使用系统启动时间加上上游时间同步服务的偏移量，并非未校正的 ADC 采样计数器。App 原样保存收到的时间戳；不能在后处理中未经核对就再次加同一个同步偏移。同步状态标记也不提供误差界限。

手机收到通知的时间包含传输及缓存延迟。ElasTech 串口帧未定义采样时钟或序号，台架工具以收到完整帧的串口读取时间标记观测。一次读取含多帧时，它们共享接收时间。Polar 的 RR 间期给出间隔，标准心率通知未提供绝对心搏时刻。相位分析前需要量化跨设备偏移、抖动和漂移。

验收分为台架和运动试采。台架先核对 ElasTech 实帧和同型号说明、H10 真实 HR／RR、两只耳机四路 PCM 的通道映射、正负值和有效采样率。对需要对齐的流，在会话前后采集可重复识别的参考事件，估计偏移和漂移。再用实际运动时长、传感器配置和锁屏状态跑完整会话，报告有效采样率、时间缺口、掉线续录、对齐残差和麦克风削顶。对齐精度要求由呼吸节律、呼吸相位或心搏分析的目标决定。

## ElasTech 台架工具

V2.0 手册第 3 页定义 CH340 接收器的串口速率为 115200，帧为 `FA [高字节] [低字节] [频率字段] AA`。工具默认 8N1。原始值为高字节乘 256 加低字节，第四字节按原码保存。手册示例中的 `0A` 是字段值示例，帧格式没有描述校验和、序号或单位缩放。

在 macOS 或 Linux 上插入接收器并找到串口。确认接收器配对，按控制盒 M 键开启发送。从仓库根目录运行以下命令，替换串口路径。

```sh
python3 tools/elastech_capture.py --port /dev/cu.usbserial-XXXX --seconds 20 \
  --output belt.csv --raw-output belt.bin
```

用已保存的字节重新校验解码。回放 CSV 的接收时间列留空。

```sh
python3 tools/elastech_capture.py --input belt.bin --output belt_replay.csv
python3 -B -m unittest discover -s tools/tests -v
```

工具记录原始串口字节、有效帧和被跳过的字节。帧头、帧尾只能校验帧结构，不能证明期间没有丢包。现有历史 TXT 是主机导出记录，可用于观察数值和输出节奏，不能代替串口实帧或手机蓝牙抓包。

## 2026-11-13 Polar H10 时钟与 ACC

H10 每次连接或重连后用 Polar SDK 8.3.0 请求设置本地时钟。记录 `polar_sdk_time_set` 的结果、手机时区和命令前后的时间。若设时失败，仍会启动请求中的波形流，并在会话中标记该错误。开始录制前已完成的设时结果会写入清单快照，同时以 `before_session: true` 写入事件 CSV。Polar H10 不提供时钟读回。是否生效，以及时间戳以 UTC 还是本地时间计，待真机确认。

打开 **H10 raw ECG + ACC** 后，录制期间会请求 ECG 和 ACC。ECG 使用 SDK 提供的最高设置，H10 官方规格为 130 Hz。ACC 优先请求 200 Hz 和 ±8 g，若设备未提供其中某个值，就取对应可选值的最大值。HR 和 RR 持续使用 SDK 的标准心率流。失联时记录 `polar_sdk_connection_lost`。重连时递增 `connection_segment`，再设时并重启波形流。SDK 进入等待重连状态但未回调时，App 通过检查 HR 服务就绪状态标出推断的断线，事件含 `inferred: true`，该时间是发现失联的时刻。参考 [Polar H10 SDK 文档](https://github.com/polarofficial/polar-ble-sdk/blob/8.3.0/documentation/products/PolarH10.md) 和 [Polar 时钟说明](https://github.com/polarofficial/polar-ble-sdk/blob/8.3.0/documentation/TimeSystemExplained.md)。

收到第一批数据后创建对应文件，每个样本一行：

- `polar_ecg.csv` 的末列 `ecg_uv` 是微伏值。
- `polar_acc.csv` 的末三列 `x_mg,y_mg,z_mg` 是三个方向的毫重力加速度值，含重力。
- 两个文件的公共列依次为 `elapsed_us,host_monotonic_ns,host_unix_ns,connection_segment,batch_index,sample_index,device_timestamp_ns`。前三列为整批接收时间，在批内重复。设备时间戳以 SDK 返回的纳秒整数保存。批次序号按连接区段、按流从 0 计数，样本序号在每批内从 0 计数。

`research_observations.csv` 保存 `polar_sdk_ecg_batch` 和 `polar_sdk_acc_batch` 的样本数、首尾设备时间戳、连接区段、批次序号和手机接收时间。设时、流设置、停流和连接事件也写入该文件。Android 的真实采集在开始、每 30 秒和停止时写入 `clock_anchor`，供离线换算 Dart 会话时间、Android 单调时间和手机 Unix 时间。锚点行含方法通道调用前后的 Dart 读数，排序或插值时使用这些时间字段。锚点失败会记录为 `clock_anchor_failed`。清单格式升级为 `schema_version: 3`。

停流时等待正在执行的开流流程，再取消 ECG/ACC 收集。SDK 通过自己的协程异步发送停流命令，App 在断开前留出发送时间。是否实际停流和休眠，以真机测试为准。参考 [Polar SDK 停流实现](https://github.com/polarofficial/polar-ble-sdk/blob/8.3.0/sources/Android/android-communications/library/src/sdk/java/com/polar/sdk/impl/BDBleApiImpl.kt#L2595-L2604)。

待在 S24 Ultra 与 H10 上验证设时、10 分钟 ECG/ACC 同时采集、跺脚对齐、断线续录、停止及划掉 App 后的休眠，以及 55 分钟三设备连续采集。完成上述验收前，`hardware_validated` 为 `false`。真机步骤见 [H10 修复计划第 6 节](polar-h10-fix-plan.md#6-真机验收h10-到货后由研究人员执行)。

本机按 T1 至 T9 逐项验证。Flutter 为 3.47.4，Dart 为 3.13.3，JDK 为 21。最终检查如下：

| 命令 | 结果 |
|---|---|
| `flutter --version` | 3.47.4 |
| `dart format`（本次改动的 6 个 Dart 文件） | 通过，最终复查无变更 |
| `flutter analyze --no-pub` | `lib/` 与 `test/` 零问题，`third_party/` 仍有基线的 24 条 info |
| `flutter test --no-pub` | 170 项全部通过，含波形 CSV、设时失败、重连状态、锚点失败和演示数据隔离 |
| `flutter build apk --debug --no-pub --target-platform android-arm64` | 通过，最终构建附加 `--build-name=1.6.0-research.4` 并启用并存包配置 |

交付文件为 `build/app/outputs/flutter-apk/openwearables-research-h10.apk`。版本 `1.6.0-research.4`，versionCode `753215`，Flutter 运行库为 ARM64，包名为 `edu.kit.teco.openWearable.research.h10`，桌面显示 **OpenWearables H10**。APK v2 签名验证通过。SHA-256 为 `278eacc3983a6076199b858847e16d5ecd856527ea5a78394a376f5443ee3f36`。

旧版 research.3 的签名私钥位于先前的临时 Android 用户目录，该目录已不存在，用户确认没有备份。Android 覆盖安装需要原签名。交付包因此采用独立包名，与旧版并存，旧录制仍在旧版的目录。新增的 Gradle 构建开关和 Manifest 名称占位符用于生成可辨认的并存包。参考 [Android 签名与更新要求](https://developer.android.com/studio/publish/app-signing)。

重建同一并存包时，在项目目录运行：

```sh
OPENWEARABLES_H10_SIDE_BY_SIDE=1 ~/development/flutter-3.47.4/bin/flutter build apk \
  --debug --no-pub --target-platform android-arm64 --build-name=1.6.0-research.4
```

实施调整包括把录制前的设时结果补写为会话事件、在 SDK 等待重连但未回调时探测断线，以及为异步停流留出发送时间。清单升级同时更新了 `test/models/research_capture_test.dart` 中旧的版本断言。研究版 App 和 SDK 保持原有依赖版本。

## 2026-11-13 H10 连接状态修复

S24 Ultra 上复现 research.4 点 **Connect** 后显示 `H10 connection lost; reconnecting…`。Android 日志显示 GATT 已连接，链路加密、服务发现和 MTU 协商均成功。初始化心率通知后，App 关闭了心率通知。当时系统仍保持 GATT 连接。research.4 用 `isFeatureReady(FEATURE_HR)` 的一次否定结果判定掉线并取消心率流。该 API 也检查通知是否启用，无法单独判定蓝牙会话是否断开。

research.5 使用 SDK 的 `waitForConnection` 检查 BLE 会话。SDK 报告真实断开时继续记录断开原因和 GATT 状态。SDK 发起新的连接尝试时记录连接区段的边界，重复连接成功回调不会取消当前心率流。参考 [Polar BLE SDK 8.3.0 的连接状态实现](https://github.com/polarofficial/polar-ble-sdk/blob/8.3.0/sources/Android/android-communications/library/src/sdk/java/com/polar/sdk/impl/BDBleApiImpl.kt#L2321-L2330)。

构建文件为 `build/app/outputs/flutter-apk/openwearables-research-h10-connection-fix.apk`，版本 `1.6.0-research.5`，versionCode `753243`。包名和证书均与 research.4 相同，已在 S24 Ultra 上成功覆盖安装。SHA-256 为 `bc0e284e40c9ae9af7bb47d612cd0f3f9154036db5f6ab72a3d5f74bbd25f2dc`。现有 170 项 Flutter 测试全部通过。

S24 Ultra 复测通过首次连接。Android 日志于 15:40:50 确认 GATT 连接成功，App 于 15:40:52 建立第 1 个连接区段，15:40:55 收到 SDK 设时成功和首批心率通知。用户在面板确认收到实时 bpm 或 RR。本次验证覆盖连接、SDK 设时返回和心率通知。波形采集、设备时间戳换算和运动中重连仍按第 6 节验收。
