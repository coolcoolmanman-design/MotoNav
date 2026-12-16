# MotoNav iOS 0.16.2.213 (Draft · 剥离 Watch，仅占 1 个 App ID)

## 本版修复（基于 0.16.2.212）

1. **修复腾讯电摩模式圆屏不显示小地图**：
   - 启动导航瞬间立即下发路线、初始位置与初始引导帧（`S,<dist>` + `#e`），不再干等 `updateNavigationData` 才让圆屏进入导航小地图态；
   - 并在 `didUpdateLocation` 中增加 `rawNavCount == 0` 时的引导保活帧，确保圆屏稳定显示小地图、3D 楼宇与剩余距离/ETA；
   - 补齐动态 `registerUIDelegate:` / `unregisterAllUIDelegates` 注册，并在调试信息 `腾讯电摩` 行显示 `UI✓/UI×`，实测验证腾讯导航进度与红绿灯读秒回调。
2. **修复腾讯电摩 App 主界面车速与跳出查看调试信息**：
   - 增加定位点位移推速兜底（当 `CLLocation.speed == -1` 时按相邻点位移反推车速），并在导航主界面左下角新增醒目实时车速悬浮卡；
   - 在 `TencentRideNaviScreen` 底部栏新增 **「设置」** 按钮，点击直接收起导航页返回首页查看调试信息（不结束导航，首页点「回到腾讯电摩导航」可随时切回）。
3. **高德驾车模式默认关闭腾讯静默并发定位**：
   - 将高德模式下的 `tencentLightEnabled` 默认值改为 `false`（并对旧配置做一次性迁移关闭），彻底避免 `TencentLBSLocationManager` 与 `AMapNaviDriveManager` 同进程争抢 CoreLocation 导致高德掉回 `偏离/网络`、`spd=0`。
