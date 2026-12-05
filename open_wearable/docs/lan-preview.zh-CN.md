# 手机采集＋局域网只读预览

更新时间：2026-11-22。

## 用途与边界

三星 S24 Ultra 继续负责 BLE 连接、实时数据和正式录制；电脑或其他大屏只用浏览器查看同一份实时数据。该功能不是 macOS／Web 正式采集，也不会把可控制的 WebSocket IPC 暴露成大屏入口。

第一版支持：

- ElasTech：原始呼吸应变值、设备报告的呼吸率、连接状态和连接段。
- Polar H10：HR／RR、ECG、三轴 ACC、电量、流状态和连接段。
- OpenEarable：左右侧、连接状态和每台设备选定的一个非麦克风传感器；优先 PPG，其次 IMU／ACC。
- 正式录制状态仅以布尔值显示，不提供开始或停止按钮。

明确不提供：远程扫描、连接、断开、修改配置、开始／停止录制、云端转发、参与者姓名或其他身份信息。

## 使用方法

1. 手机和电脑连接到同一个可互相访问的 Wi‑Fi／热点。
2. 在 Android App 打开 **Settings → Connectors → Read-only LAN Preview**。
3. 打开开关。手机保持解锁并停留在可运行 App 的状态。
4. 将卡片中的完整链接复制到电脑浏览器。链接形如：

   ```text
   http://<手机局域网IP>:8766/?token=<随机访问令牌>
   ```

5. 浏览器显示 `Live preview` 和设备状态后即可查看。可暂停画面、切换明暗主题、用指针或键盘查看 tooltip，并展开表格检查精确时间字符串。
6. 不用时关闭手机上的开关。若链接可能泄露，点击 **New access token**，服务会重启，旧链接和旧连接失效。

开关默认关闭；开启状态会保存在手机本机。首个浏览器连接时才挂接预览数据源，最后一个浏览器离开后解除预览订阅并清空预览缓冲。

## 安全说明

- 服务使用独立端口 **8766**。现有可控制 IPC 默认使用 **8765**，两者权限边界不同。
- 每次首次初始化生成 32 字节安全随机 token，以 Base64URL 放在链接中；HTTP 和 WebSocket 都校验 token。
- 页面只允许 GET／HEAD。WebSocket 收到任何客户端数据都会以 1003 关闭，不解析控制命令。
- 最多 4 个浏览器客户端；单个快照上限 512 KiB；HTTP 响应带 `no-store`、`nosniff`、`no-referrer` 和 CSP。
- 快照不发送参与者身份、MAC、真实设备 ID 或 OpenEarable 原始设备标识；耳机只使用临时 `earable_1` 等预览键。
- **当前是局域网 HTTP，不是 HTTPS。** token 和生理数据没有传输加密，不能抵御同一网络上的主动窃听。不要在公共或不可信网络使用，也不要把完整链接发到群聊或公网。
- 开启此功能不会给既有 8765 控制 IPC 增加鉴权；不要在不可信网络开启那个控制接口。

## 时间字段如何解读

- 所有 64 位纳秒字段在 JSON 中都是十进制字符串，避免 JavaScript Number 丢失精度；只有绘图坐标会转为 Number，tooltip 和表格保留原字符串。
- ElasTech 没有逐样本设备时间。同一 BLE 通知中的帧共享手机原生接收时间；浏览器将 `Source timestamp` 显示为 `unavailable`，不会把手机时间冒充设备采样时间。
- Polar HR／RR 同样按手机通知接收时间绘图，源时间显示为 `unavailable`。
- Polar ECG／ACC 使用已有的逐样本 `device_timestamp_ns`，同时保留 `host_monotonic_ns`、`host_unix_ns`、`connection_segment` 和 `stream_run_id`。
- OpenEarable 保留传感器原始时间值及其 `timestamp_exponent`，不改写耳机时钟。
- 浏览器基于本机最近收到消息的时间标记 stale；网络到达延迟不是设备同步精度。图表并排显示也不证明跨设备已经精确同步。
- `hardware_shared_clock=false`、`cross_device_accuracy_us=null` 的正式数据语义不因预览功能改变。

## 采集隔离与有界策略

- ElasTech 和 Polar 复用现有原生事件，不建立第二套 BLE 订阅。
- Polar 的 Live Data、LAN Preview 和正式录制分别持有波形请求；只有三者都释放后才停止共享原生 ECG／ACC 流。
- OpenEarable 通过共享 `SensorStreams` 读取所选传感器，不选择麦克风、不修改录制配置。
- 采集回调只把样本放入有界队列：ElasTech 256、Polar ECG 512、Polar ACC 768、每台 OpenEarable 128；溢出丢最旧预览样本并累计 drop count，不影响正式录制文件。
- 快照每 100 ms 生成一次。每个浏览器只有一条 latest-only 待发消息，新快照覆盖尚未发送的旧快照；测试中的慢 writer 超过 750 ms 会关闭。
- 浏览器断开、暂停或 Wi‑Fi 波动不会向采集链路发送控制命令，也不会改变正式 CSV 字段、文件写入或录制时间戳。

注意：应用层队列和超时已有测试，但生产 socket 的底层操作系统缓冲／背压、长时间慢客户端和手机锁屏行为仍需实机压力验收，不能把上述设计直接写成“已完成所有网络隔离验证”。

## 常见问题

- **卡片显示 Wi‑Fi address unavailable**：确认手机 Wi‑Fi／热点已连接，稍等地址刷新。
- **电脑打不开链接**：核对完整 token；检查是否同一网络、路由器是否启用客户端隔离、手机是否进入休眠，以及 8766 是否被系统或安全软件限制。
- **页面显示 Disconnected · retrying**：检查手机 App 是否仍运行、开关是否仍开启；如果刚生成新 token，必须改用新链接。
- **某设备显示 Waiting／no recent samples**：预览不会改变设备连接或配置；先在手机 Devices／Live Data 检查源设备本身。
- **浏览器暂停**：只冻结浏览器画面，不暂停手机采集或正式录制。

## 本轮验证与未验收项

已完成：243 项 Flutter 测试、LAN 相关静态检查、真实 HTTP／WebSocket 单测、设置开关 Widget 测试、Android debug 构建；使用明确隔离的合成 fixture 服务实际打开浏览器，检查 light／dark、暂停、表格、键盘、reduced-motion 和 375／768／1024／1440 布局。

尚未完成：S24 Ultra 安装与手机 Wi‑Fi 访问、真实 OpenEarable 字段／波形、真实 BLE 与浏览器并发、锁屏、长采、四 BLE 链共存、慢客户端底层背压，以及浏览器断开不影响正式采集的实机验收。fixture 浏览器结果不能替代这些项目。
