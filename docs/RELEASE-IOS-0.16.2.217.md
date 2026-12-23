# MotoNav iOS 0.16.2.217（草稿 · 单 App ID）

> 本版基于 `0.16.2.216`，针对今晚实测日志修复腾讯电摩与高德驾车两套引擎的车速、定位隔离及腾讯官方 `TNKRideNavView` 挂载问题；圆屏固件无需重刷。

## 更新内容

### 1. 腾讯电摩：改用腾讯官方 `TNKRideNavView` + 彻底隔离高德定位 + 车速平滑
- **挂载官方 `TNKRideNavView`**（仅切「腾讯电摩」时使用；切回高德驾车时仍 100% 用高德引擎）：在 `startNav` 前同时向 `TNKRideNavManager` 注册 `TNKRideNavView` 与会话代理并开启 `lightCountDownTimerHidden = false`，打通 `updateNavigationData` 与官方路口红绿灯倒计时通道（调试面板 `UI×` 变为 `UI✓`）。
- **彻底隔离高德后台定位**：启动腾讯电摩时释放高德 `AMapNaviDriveManager` 代理与数据代表，消除后台持续报 `✖丢帧 state=planning` 抢占 GNSS 的问题。
- **修复速度乱跳**：位移推速窗口由 `0.6s` 放宽至 `2.0~6.5s` 并加入精度噪声地板与 EMA 平滑滤波，消除弱星抖动导致的速度跳变。

### 2. 高德驾车：修复网络辅助点（高架下）车速恒为 0
- 保持 100% 纯高德单定位引擎（`enableExternalLocation = false`、不启第二个 `CLLocationManager`）；
- 高德原生 `l.speed > 0` 时直接使用原生车速；仅当高德退化为网络辅助点（`isNetworkNavi = true`）导致 `l.speed` 恒返回 `0` 时，自动用高德自身剩余里程差分或高德自身 `2.0~6.5s` 坐标位移平滑兜底，消除中环高架下车速卡 0。
