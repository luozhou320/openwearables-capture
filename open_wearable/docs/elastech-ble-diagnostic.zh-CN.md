# ElasTech BLE 采集与诊断说明

更新：2026-11-19。目标手机：三星 S24 Ultra。

## 1. 当前实现

App 的 **Devices → ElasTech** 现在与 OpenEarable、Polar H10 一样使用蓝牙连接入口：

- 点击 **Connect ElasTech** 后自动寻找大小写完全匹配的广播名 `Smart-H`，不再显示 BLE 设备列表，也不要求填写 MAC；
- 连接中显示进度，可取消；失败后可重试；
- 枚举并保存 GATT 服务、特征和描述符；
- 请求 MTU 512，订阅 FFE1 通知；
- 保存每次通知的原始字节、手机接收时间和手机端通知序号；
- 跨通知重组五字节帧，显示 `stretch` 和 `rate`；
- 同一 BLE 输入同时供 Live Data 预览和正式研究会话使用，二者使用独立的 telemetry；
- 正式录制期间锁定连接／断开控件；停止录制只取消本次会话的数据订阅，不主动断开共享 BLE 设备；
- 高级诊断路由仍保留独立 JSONL 原始日志，但也使用固定名称连接，不能在正式录制期间断开共享设备。

**正式研究会话的主入口已由 USB 串口改为 Smart-H BLE。** USB 源码仍保留作对照，但不再是主采集界面或默认会话输入。诊断日志与正式会话 CSV 仍是两套文件。

当前只订阅通知，不写未确认的 ElasTech 控制命令。唯一 GATT 写操作是写标准 CCCD，用于开启通知。

## 2. 已核对的协议

根据用户持有的官方 App `app-rh-1.4.0.apk` 的静态分析：

| 项目 | 值 |
|---|---|
| Service | `0000ffe0-0000-1000-8000-00805f9b34fb` |
| Notify | `0000ffe1-0000-1000-8000-00805f9b34fb` |
| CCCD | `00002902-0000-1000-8000-00805f9b34fb` |
| 普通设备写特征 | FFE1；本诊断功能未使用 |
| REMS-01 写特征 | FFE4；本诊断功能未使用 |

五字节帧：

```text
FA [stretch high] [stretch low] [respiration rate] AA
stretch = high × 256 + low
rate = 第 4 字节
```

官方 App 的保存时间来自手机 `System.currentTimeMillis()`，不是设备源时间。BLE 和 USB 使用同一五字节格式；换成 BLE 不会自动增加设备采样时间戳或硬件序号。

## 3. S24 Ultra 操作步骤

1. 安装本轮 debug APK，打开 App 并允许附近设备／蓝牙权限。
2. 按厂家说明书操作呼吸带：长按电源键 3 秒，绿灯常亮表示开机并开启蓝牙；再单击 M 键，绿灯变蓝灯表示开始传输数据。若官方 App、USB 接收器或其他手机已占用设备，先断开旧连接。
3. 进入 **Devices → ElasTech**，点击 **Connect ElasTech**。不要从 BLE 列表选设备，也不要把 `REMS-01` 当作当前设备名称。
4. 当前呼吸带已通过开关机对照和 GATT／通知实测确认广播名为 `Smart-H`，MAC 为 `F8:2E:0C:EF:40:F2`。App 只把已验证的广播名作为自动识别条件，不把 MAC 写死为通用条件。
5. 页面显示 Connected 且数据就绪后，Live Data 应显示持续更新的拉伸值。若 15 秒内未找到，会显示错误并恢复 **Connect ElasTech**，检查开机状态和占用情况后直接重试。
6. 正式录制要求 GATT 已连接、FFE1 订阅已完成，并继续等待首个有效帧；如果呼吸带没有按 M 发送数据，开始录制会提示没有收到有效数据，不会伪造空白成功会话。
7. 停止正式录制后 BLE 保持连接，可继续预览或直接开始下一会话。录制期间不能从主设备页或高级诊断页断开共享设备。
8. 如需原始诊断日志，在高级诊断页使用 **Start log / Stop log / Share log**。日志独立于正式研究 CSV。
9. 另做断开、重连测试。重连后应出现新的 `connection_segment`，通知序号重新从 1 开始，旧连接的半帧不能拼进新连接。

离开设备页面不会自动断开连接。不再需要时应主动停止诊断日志并断开。

## 4. 正式会话与 JSONL 日志

正式会话继续写通用 `research_observations.csv`：`event=elastech_frame`、`frame_hex`、`stretch_raw`、`rate_field_raw`、`received_sample_index` 和 `connection_segment` 保持可供现有离线工具使用。`values_json` 另存 `ble_notification_index`、原始通知 hex／字节数、通知内帧序号及 Android 原生单调／Unix 接收时间。

同一 BLE 通知包含多帧时，这些帧共享该通知的会话接收时间；`frame_index_in_notification` 只表示通知内位置，不能展开成伪造的独立采样时刻。`received_sample_index` 和 `ble_notification_index` 都是手机端计数，不是硬件序号。会话清单的 `elastech_transport` 为 `ble_smart_h_ffe1`。

高级诊断 JSONL 保存目录：

```text
ApplicationDocumentsDirectory/elastech_ble_diagnostics/
```

文件名：

```text
elastech_ble_<UTC timestamp>.jsonl
```

每行是一条 JSON。首行 `record_type=header` 明确记录：

```json
{
  "transport": "ble",
  "sample_time_known": false,
  "hardware_sequence_present": false,
  "notification_index_is_hardware_sequence": false
}
```

通知事件的关键字段：

| 字段 | 含义 |
|---|---|
| `event` | `notification` |
| `connection_segment` | App 内连接段，用于隔离重连前后的数据 |
| `notification_index` | 手机在本连接段内收到的通知计数，不是硬件序号 |
| `characteristic` | 产生通知的特征 UUID |
| `raw_hex` | 未修改的通知字节 |
| `byte_count` | 原始通知字节数 |
| `host_monotonic_ns` | 原生 Android 回调入口的单调时钟读数 |
| `host_unix_ns` | 原生 Android 回调入口的 Unix 墙钟读数 |

纳秒字段是存储和时钟读数分辨率，不代表跨设备同步精度。Dart 侧帧重组支持半帧、多帧、噪声和错误帧尾恢复。一个通知若补全了上一通知的半帧，解析出的帧会显示在完成该帧的通知中；它仍没有独立的设备采样时刻。离线核查应优先使用逐条原始通知，而不是只保留页面上的解析值。

日志结束行的计数是当前页面状态计数；如果日志开始时已经连接并收到数据，它不一定等于本文件内的通知行数。分析文件内容时应按实际事件行统计，不把 footer 计数当作本文件完整性证明。

## 5. 仍需做的对照与共存验证

USB 源码仅作对照保留，当前主界面不再提供 USB 正式采集入口。后续如安排 USB／BLE 并行实验，应使用明确区分的对照采集方案，保留两份原始文件，不要假设两路始终发出完全相同的数据。

建议验收顺序：

1. 同一佩戴状态下比较帧数、接收间隔、波形形状、异常帧和断连，不能只比较拟合后的波形。
2. 测试左耳、右耳、H10、ElasTech 四条 BLE 链同时存在时的连接和通知连续性。
3. 做长时间采集、断开重连及正式会话开始／停止／导出测试。
4. 若比较波形，只报告实际观测到的对应关系和接收时间差，不能用拟合残差替代真实采样延迟。

上述任何一项通过都不等于已经证明绝对同步。

## 6. 同步能力边界

- 当前仍无设备源采样时间戳：`sample_time_known=false`。
- 当前仍无硬件样本序号：`hardware_sequence_present=false`。
- 手机通知序号连续只能说明 App 观察到的事件计数，不能排除设备端或无线链路的隐性丢样。
- BLE 去掉了 USB 接收器和 OTG 链，但设备内部采样、滤波、打包和 BLE 调度延迟仍未测得。
- `hardware_shared_clock=false`、`cross_device_accuracy_us=null` 保持不变。
- 后续仍需独立物理参考做端到端验证；校准事件和未参与拟合的验证事件必须分开。

## 7. 构建与回归状态

2026-11-19 使用项目原有 Flutter 3.47.4 / Dart 3.13.3 工具链完成 Android arm64 debug 构建，Kotlin 桥编译通过。未升级 Gradle、AGP 或 Kotlin 配置。当前主采集 BLE 版：

```text
APK: build/app/outputs/flutter-apk/openwearables-elastech-ble-session-debug.apk
大小: 125,673,037 bytes
SHA-256: a46a6eb2edc59e4249df07a00376be2aeb573e0d8828fbf2af43edac3d33224e
```

完整 `flutter test --no-pub`：224 项通过；本轮修改文件 `flutter analyze` 无问题。新版已覆盖安装包名 `edu.kit.teco.openWearable.research`，手机端 APK 哈希与本地一致，手机仍只有这一个 OpenWearables 包。

实机 UI 已确认：三类设备平级、ElasTech 只显示 **Connect ElasTech**、无 BLE 列表，连接中有进度和取消，15 秒未找到会提示错误并恢复重试。用户已确认主采集 BLE 版可以正常工作。普通用户可见名称统一为 ElasTech，底层仍按固定广播名自动识别，ElasTech 设备身份图标为气流图标。

最新版本还完成 Overview／Devices 交互审计：Overview 设备计数和可录制状态同时考虑 OpenEarable、ElasTech、H10；ElasTech 只有 GATT 连接但通知尚未就绪时仍显示 Setup，不会提前显示 Ready。Overview 的通用连接入口统一进入 Devices，OpenEarable 配置明确标为可选；Devices 三类入口始终平级，移除只服务 OpenEarable 的顶部扫描和整页下拉刷新。Apps 底部入口暂时隐藏但源码保留，Settings 为第 4 项，旧 `tab=apps` 回到 Overview，旧数字 Settings 索引 4 兼容映射到 3。实机已核查四个底部标签及三类设备页面跳转。

2026-11-19 进一步统一 ElasTech／Polar Devices 二级页：两者均先显示 Bluetooth connection，再按设备能力显示 Recording options 和基础数值。最新调整为**连接页只显示数值，不显示波形**：ElasTech 提供最新原始值、呼吸率和接收状态；Polar 提供当前心率、最新 RR 间期和接收状态。Devices 不再显示 ElasTech 全屏图表入口、Polar 心率趋势或 RR 趋势。Sensors → Live Data 仍保留 ElasTech 原始波形和全屏监控，以及 Polar 完整心率／RR 图表、心率分区、参与者编辑和统计。关闭实时图表设置只影响图表，不会隐藏 Devices 的基础数值。实机已确认两个连接页均无波形内容。

随后两者统一为一键连接：未连接显示 **Connect ElasTech / Connect Polar H10**，搜索和连接中统一显示 **Connecting…** 与 **Cancel**，已连接只显示对应的 **Disconnect**。Polar 点击一次后自动连接首个发现的可连接 H10，不再展示扫描列表或要求第二次点击；不可连接广播会被跳过，12 秒未发现可连接设备时提示佩戴、靠近并重试。Polar 原生 disconnect 也会取消正在进行的扫描。该改动只调整连接编排和按钮状态，不改变正式会话的数据字段、采样、时间戳或文件写入。

实机结果：ElasTech 一键连接成功，连接后仅显示 Disconnect；Polar 的 Connecting、Cancel、取消后恢复 Connect 及无设备超时提示均正常，但测试时 H10 已断连且两次完整扫描均未发现设备，因此自动连接的实机成功仍待设备可被发现后补验，不能记为已通过。

2026-11-19 Live Data 完整监控初版：ElasTech 恢复完整内联指标、窗口选择、暂停控制和呼吸率趋势，移除 Full screen 跳转；ElasTech／Polar 卡片右上增加状态徽章，绿色 Receiving 只表示对应数据正在接收。Polar 保留完整心率仪表盘，并新增 ECG 与 X／Y／Z 加速度波形。原始图使用事件已有的逐样本 `timestamp_ns`，显示相对各流最新样本的 5 秒窗口；缺时间戳的样本不补造时间，断档会断线，UI 缓存和刷新有界且可暂停。Devices 仍保持纯数值，未改 BLE、正式录制、时间戳或文件写入。初版完整测试 227 项通过，但其真实 H10 原始流仍只有正式录制才请求，导致仅打开 Live Data 时没有 ECG／ACC 可渲染。

随后完成真实预览修正版：Live Data 主动持有 ECG／ACC 预览请求，正式录制持有另一项请求，二者共用同一原生订阅；停止其中一项不会误停另一项，二者都释放后才停止。断连状态下释放请求也会清除原生标记，避免重连后意外恢复。完整 Flutter 测试增至 229 项并全部通过，修改文件静态分析和 Android arm64 debug 构建通过。新包为 `build/app/outputs/flutter-apk/openwearables-live-data-preview-debug.apk`，125,696,601 字节，SHA-256 `f79c1facefc83a5892c6e4f57f902b8518ba00c5831805e62cf0cbabc32c5393`，已覆盖安装且手机端哈希一致。

真实 H10 验收结果：14:26 重连后，在未设置参与者、未开始正式录制的情况下，Live Data 持续显示真实 ECG 心搏与 ACC X／Y／Z 波形；最终版较矮 ACC 图的刻度密度已降低，实机未见标签重叠。截图保存在 `analysis/reports/openwearables_live_data_20261119/`。此前 14:22 曾出现一次 `PAIRING_NEGOTIATION_FAILED / GATT 22` 断连，因此不能宣称连接稳定性已通过。底部导航保留 Live Data 页面状态，切换底部标签不算销毁预览；正式录制开始／停止与预览共存的实机组合尚未操作，长时稳定性和四 BLE 链共存也仍需独立验收。

随后完成 Receiving 显示和状态位置调整：ElasTech／Polar 的 Receiving 改为绿色呼吸灯，其他状态仍显示图标和文字；系统开启减少动态效果时灯保持静止，状态语义保留。两类卡片标题栏均把状态固定在右上角，标题使用剩余宽度，长状态限宽，1.3 倍字体及浅色／深色测试通过。未设置参与者时 Polar 仪表盘仍按原逻辑显示灰色、无指针。完整 Flutter 测试 231 项全部通过，修改文件静态分析无问题；全仓 `flutter analyze` 另报告 13 条既有 info，均不在本轮修改文件中。

最新包为 `build/app/outputs/flutter-apk/openwearables-live-status-top-right-debug.apk`，198,958,378 字节，SHA-256 `9121be18e28cfa936fc2a6c1a8a2e8b408bf69afe9c8c4d5ea8b8c45ad097b48`，已覆盖安装且手机端哈希一致。15:05 在真实 H10 上截得相隔约一秒的明暗两帧，确认绿色呼吸灯位于卡片右上角；未设置参与者时灰色仪表盘和无指针状态不变，真实 ECG 与 ACC 三轴继续更新。对应截图及 SHA-256 已加入 `analysis/reports/openwearables_live_data_20261119/`。本轮仍未开始正式录制，也未改正式录制、BLE、时间戳或文件写入。

四 BLE 链同时运行、长时间采集和物理同步标定仍需要独立验收，不能由“单设备工作正常”自动推定。

此前独立诊断版已在 S24 Ultra 和当前呼吸带上完成首次 BLE 数据验证：通过开关机对照确认 `Smart-H / F8:2E:0C:EF:40:F2`，FFE1 订阅成功；共保存 3,415 次通知并解析 3,418 帧，其中 3 次通知各包含两帧，malformed 通知为 0。实际协商 MTU 为 23，五字节帧无需更大 MTU。原始日志和核查见 [首次实机诊断记录](/Users/luozhou/Documents/PostDoc/jobs/asthma/analysis/reports/elastech_ble_diagnostic_20261118/README.md)。这次结果证明协议和原生通知链可行，但不能替代当前主采集版的正式会话验收。

**USB 并行对照、长时间采集、四 BLE 链共存和物理同步标定尚未执行。** 实机接收成功及软件测试通过仍不能替代物理同步精度验证。
