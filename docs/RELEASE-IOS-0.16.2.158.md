# MotoNav iOS 0.16.2.158

## 课题：验证 iOS 高德 SDK 是否透出信号灯倒计时（方案 A 最小验证）

目标：确认 iOS 端能否像 Android 车机广播那样拿到红绿灯倒计时秒数，用于圆屏读秒。本版**只做观测，不改变任何导航/显示逻辑**，不改变圆屏协议。

### 背景结论

- Android 走的是高德车机版的系统广播 `AUTONAVI_STANDARD_BROADCAST_SEND`（KEY_TYPE 60073），iOS 无跨应用广播机制，无法复制。
- 高德 iOS 导航 SDK 公开文档/头文件**没有**灯态或倒计时回调；但从本 App 主二进制里挖到隐藏符号：`AMapNaviSignalLight`、`driveManager:updateSignalLights:`、`CruiseSignalCountdownEvent`、`lightStatus/countDown` 等——说明 SDK 内部算出了倒计时，只是没走公开回调。
- 之前代码里探测用的 selector 是 `driveManager:updateTrafficLights:`（**错误**），SDK 里根本不存在，所以从未触发。本版改为二进制里确认存在的 `driveManager:updateSignalLights:`。

### 本版改动

- `NaviSessionCallbacks` / `NaviBridge`：把回调 selector 从 `updateTrafficLights:` 改为 `updateSignalLights:`。若 SDK 运行时调用它，收到对象后用 KVC + Mirror 反射全部字段（countDown / lightStatus / remainTime / status / distance 等）。
- `probeSignalAPI()`：探测时打印 `AMapNaviDriveDataRepresentable` 协议里所有含 light/signal 的 selector（必选+可选），并列入 `updateSignalLights:` 是否存在。
- 调试卡（路口图那一块）实时显示「灯态 N 条 + 首条字段」；每次回调追加写入 `Caches/signal-probe.txt`（带时间戳），落盘完整字段序列用于分析倒计时变化。

### 真机验证步骤

1. 用 WatchBridge / Sideloadly 正常安装（本版宿主 + 手表 bundle 与 .157 一致）。
2. 打开 App，进调试卡看「灯态API」那一行：会列出协议里真实的灯态 selector。
3. 开始导航，骑/开到**有红绿灯倒计时**的路口（一二线城市主干道；县城乡镇大多没有）。
4. 到路口前后看两处：
   - 调试卡「路口图」那行是否出现「灯态 N 条 …」；
   - 拉出 App 沙盒 `Caches/signal-probe.txt`（用 WatchBridge 的文件管理或 Xcode Devices），看有没有 `[HH:mm:ss] callback count=N` 和每条灯的 `countDown=…/lightStatus=…`。

### 判据

- **有回调 + 有 countDown 字段** → 方案 A 成立，下一步把字段接到 BLE `#` 协议送圆屏读秒。
- **协议里有 selector 但从不回调** → 说明 SDK 只内部使用，转方案 B（OCR）或 C（Android 副机）。
- **协议里根本没有 selector** → 同上，SDK 未开放，别再挖。

## 不变

- 手表端震动修复、信息条、图标（.157 已带上）；BLE、地图瓦片、样式 16/17、屏保、车速逻辑全部保持 0.16.2.157 原样。
