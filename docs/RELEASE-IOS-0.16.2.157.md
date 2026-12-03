# MotoNav iOS 0.16.2.157

## 修复：Apple Watch 端震动

第一版实机只显示箭头/距离、没有震动。根因有三处，本次一并修复：

- **去掉 `dir != "S"` 过滤** — 原来直行路段直接跳过震动，而骑行中大多是直行，几乎每次接近路口都不震。现在直行路口同样提醒，与苹果地图一致。
- **三层触感全部增强** — 原 500 米 `.click`、180 米 `.retry` 在骑行中几乎感觉不到；改为 500 米 `.notification`、180 米 `.success`、50 米 `.failure` + 0.45 秒后补一次 `.notification`。
- **改为阈值边沿触发** — 原来用 `stage` 累加，一旦某帧跳过阈值就永久静默；现在每换一个路口（seg 变化）重置三层标记，距离降到 500/180/50 米以下各震一次。
- 待机页新增 **「测试震动」** 按钮，装上后先点它确认硬件正常，再去导航。

## 新增：手表信息条 + 图标

- **底部轮播信息条** — 主屏保持大箭头 + 到路口距离 + 当前路名，底部每 2.5 秒轮播：全程剩余里程 / 预计到达时刻 / 当前车速 / 前方红绿灯数 / 实际转弯角度。抬腕一眼看重点，细节盯一下信息条即可。
- **手表 App 图标（暂缓）** — 已按 iOS 图标做好一版（粉橙环 + 公路 + 青色箭头 + 摩托，放大到满幅适配圆屏），但 CI 的 Xcode 26 在通用 watchOS 构建下无法编译独立工程 AppIcon，本版先不带图标；待用本地 Xcode 配好后单独出包。

## 工程改动

- 手表侧 `WatchNaviModel.swift` 增加 `angle/remainM/eta/speed/lights` 五个字段与阈值边沿触发逻辑；`NaviWatchView.swift` 加信息条；`MotoNavWatchApp.swift` 待机页加测试震动按钮。
- 手机侧 `WatchNavBridge.push` 增加同名字段，`NaviBridge.swift` 在 `pushNav` 传值，均为带默认值参数，不影响既有调用。
- watch 工程新增 `Assets.xcassets/AppIcon.appiconset`，两个构建配置加 `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`。

## 已知限制

- 免费开发者账号 7 天过期，宿主与手表两个 App ID 一起重签；拿不到 HealthKit，后台保活走 `WKExtendedRuntimeSession`，单次约 1 小时自动续。
- 第三层的路口放大图 / 车道级图形未做：需图片推送且受 WCSession 大小限制，苹果地图 Watch 版也不提供。

## 不变

- BLE、地图瓦片、样式 16/17、屏保（表情 / 赛博鱼缸）、车速逻辑全部保持 0.16.2.156 原样。

## 配套固件
musicA.184（划页跟手滑动）。
