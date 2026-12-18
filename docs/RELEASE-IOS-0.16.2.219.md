# MotoNav iOS 0.16.2.219 更新稿（草稿 · 定位/车速/腾讯读秒修复）

> 本版基于 `0.16.2.218`，修复实测中腾讯电摩进度/读秒始终为 0、高德弱定位假速度与手机 GPS 被挂起停更的问题；**圆屏固件保持 `musicA.210` 不变，无需重刷**。IPA 未签名，供 TrollStore / AltStore 侧载。

## 修复内容

### 1. 腾讯电摩导航回调真正生效（定位/进度/简报/读秒不再为 0）
- **修复 `TNKRideNavDelegate` 方法未导出**：`TNKRideNavDelegate.h` 在 `NS_ASSUME_NONNULL` 下声明，协议参数均为非可选；此前 `TencentRideSession.swift` 与 `TencentLightBridge.swift` 把参数写成 IUO（`!`），Swift 视图报 `parameter(s) ... have different optionality than expected by protocol`，这些方法只是近似匹配、不构成协议 witness，也没有隐式 `@objc`；在 `-O -whole-module-optimization` 下被当成未引用代码裁剪，IPA 里缺少 `updateNavigationData:`、`updateBriefInfoData:`、`didUpdateTrafficLightCountdownInfo:` 等方法，导致进度/简报/读秒回调永远不来。
- 两个文件全部 delegate 方法改为非可选参数签名并显式标注 `@objc(rideNavManager:...)`，去掉无意义的 `guard let`，同时修复 `gpsStatusDidChange`/`updateLocationFailedWithError` 的可选性。
- **修复读秒开关丢失**：`TNKRideNavView.lightCountDownTimerHidden` 的 setter 会调用 `[self.navManager setTrafficLightCountdownEnable:!hidden]`，但 `navManager` 要等 `rideNavManagerDidStart` 回调才绑定；在 `start()` 创建 View 时设置会发给 `nil`，`TNKRideNavManager.pendingTrafficLightCountdownEnable` 从未置位，`OnDidStartNavigation` 里的 `consumePendingTrafficLightCountdownEnable` 随即空读返回。
- 新增 `TencentLightBridge.armTrafficLightCountdown(_:)`：用 IMP cast 直接以标量 `BOOL=YES` 调用 `setTrafficLightCountdownEnable:`（避免 `perform` 传对象指针的假值问题），并在腾讯电摩 `startNav` 与高德导航的腾讯读秒桥接 `startNavAndSimulate` 两处 `startNav` 前显式预置开关。

### 2. 高德驾车：丢弃弱/网络定位，不再制造假车速与位置漂移
- `mnLocation` 对 `isNetworkNavi || accuracy <= 0 || accuracy > 50m` 的弱定位帧**直接丢弃**：不更新 `speedKmhNow/speedMps/uiSpeed`、不发 `#v`、不推进位移锚点、不写 `myLat/myLng` 与 `MapFeeder`。实测中 `spd=0→26/30/62km/h(里程差分)` 与 `acc=34~302m 偏离/网络` 的圆屏跳点由此消除。
- 删除 `mnNaviInfo` 中在 `mnLocation` 断流时用剩余里程差分写车速/发 `#v` 的逻辑（该差值在弱定位、换路段、重算时会跳变）。
- 车速只在强卫星定位（或手机 GPS 兜底）下更新：原生速度无效时依次用 3 秒内新鲜手机多普勒速度、2~6.5 秒强定位位移（含精度噪声地板）、3 秒内新鲜手机位移推速、仅在上一强定位 4 秒内才允许的近期里程差分；`lastNaviPos` 与 `lastStrongFixAt` 只由强卫星点推进，并同步更新定位、朝向、MapFeeder、ShareGuide 与行程轨迹。

### 3. 真实导航不再挂起手机 GPS，断流时手机定位接管
- 高德与腾讯真实导航改为调用 `LocationService.shared.setPrecise(true)`，与 SDK 同时以 `BestForNavigation` + 后台定位运行（不再调用原 `suspendForAmapNavi(true)` 停掉 App 的 `CLLocationManager`，解决实测「档=Best、上报 99s 前、位移推速=无」）。高德仍保持 `enableExternalLocation = false`，不向 SDK 灌外部点。
- `LocationService.locationManager(_:didUpdateLocations:)` 在导航中接入 `NaviBridge.onPhoneNavLocation`：仅当高德 `mnLocation` 超过 2.5 秒没有强定位帧时，才用精度 ≤50m、时间戳足够新鲜的手机卫星定位接管 `myLat/myLng`/朝向/`MapFeeder`；车速只在 3 秒内新鲜时更新，不刷新 `lastLocAt`，避免接管一次后失效，也不让旧速度或网络点污染圆屏。
- 退出/失败时恢复 `setPrecise(false)`；腾讯模拟导航不改动真实定位。

## 安装
- 未签名 IPA（不签名 / TrollStore / AltStore 侧载安装，iOS 15.0+）。
- 圆屏固件继续使用 `musicA.210`，本版未改动固件，不需要重新刷机。
