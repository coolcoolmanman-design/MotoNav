# MotoNav iOS 0.16.2.207（草稿 · 已剥离 Watch，仅占 1 个 App ID）

## 更新内容
1. **修复腾讯信号灯读秒 `startNav失败` 的核心代码 Bug**：
   - 在 `TencentLightBridge.activate()` 最前面补齐 **`TencentLBSLocationManager.setUserAgreePrivacy(true)`** 及 `QMapServices` 隐私合规/Key 初始化（此前仅设了 `TNKNavServices`，导致 `searchRoutes` 算路通过但 `startNav(with: 0)` 拉起定位组件时直接返回 `false`）；
   - 在 `startNav(with: 0)` 前先调用 `mgr.stopNav()` 防止偏航重算时重复启动失败，并在调试信息中透出实际 `BundleID` 与 `coordRet`。
2. **修复实路 GNSS 降频/失锁与基站漂移虚高车速**：
   - 导航期间持有 iOS 17+ **`CLBackgroundActivitySession()`**，防止灵动岛/锁屏/后台期间系统将 GNSS 降频为基站定位；
   - `LocationService` 冷启动即改为 `kCLLocationAccuracyBest` 预热卫星，导航期间使用 `.otherNavigation` 避免车载 CarPlay 外设 GPS 劫持干扰；
   - 位移推速精度门槛由 `100m` 收紧至 **`35m`** 并增加精度噪声地板，杜绝 `71m/167m` 基站跳点推出虚高车速；
   - 调试信息新增 `档=BestNav`、`源=机内/车载外设`、`crs` 航向透出，方便实路一键验证。
- 圆屏固件无需重刷，继续使用 `musicA.203` 即可。
