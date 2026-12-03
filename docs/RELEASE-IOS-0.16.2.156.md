# MotoNav iOS 0.16.2.156

## 新增：Apple Watch 端（第一版）

手机上开始导航后，手表自动接管成一块抬头就看得到的转向牌：

- **大箭头** — 左 / 右 / 左前 / 右前 / 掉头 / 直行 / 到达，走系统符号，表上跟随表盘字号缩放。
- **到路口距离** — 999 米内按 10 米取整，1000 米以上换公里（一位小数），数字不会来回抖。
- **当前路名** — 底部一行，超长自动缩。
- **转向震动** — 同一路口分三层：500 米轻点、180 米三连、50 米强提示；换路口或换方向自动重置，不会连成一片。
- 手机与手表通过 WatchConnectivity 传 `applicationContext`：**每秒一帧，换方向/换路口立即发**，手机锁屏或手表息屏都不会丢最新状态；手 25 秒没收到新帧就回待机。

## 工程改动

- 新增独立 watchOS 工程 `ios/MotoNavWatch.xcodeproj`（单 target，不依赖 Pods），打包脚本把产物嵌到 `Payload/MotoNav.app/Watch/MotoNavWatch.app`。
- 手机侧 `NaviBridge.swift` 追加 `WatchNavBridge`，在 `pushNav` / `finish` 挂一次调用，不碰任何既有导航/BLE 逻辑。
- 手表版本号在打包时自动与宿主对齐，版本只需要改原来那两处。

## 已知限制

- 免费开发者账号拿不到 HealthKit，用不了 `HKWorkoutSession`；后台保活走 `WKExtendedRuntimeSession`，单次约 1 小时，过期自动续一次。
- 免费账号 7 天过期，宿主与手表两个 App ID 一起重签。
- 必须是含 Watch 子包的 IPA + 支持手表安装的侧载工具（Windows 用 WatchBridge，Mac 用 Sideloadly 且关闭 automatic bundle ID）。

## 不变

- BLE、地图瓦片、样式 16/17、屏保（表情 / 赛博鱼缸）全部保持 0.16.2.155 原样。

## 配套固件
musicA.184（划页跟手滑动）。
