# MotoNav Android v45（修复国内外 BLE 道路锯齿 & 海外卫星图 K-Means + Wi-Fi 卫星 + 返回主页）

> **包名与签名证书（SHA1）与 v36–v44 完全一致，可直接覆盖安装；已注入 `GOOGLE_MAPS_API_KEY`，圆屏固件无需重刷。**

## 本轮 4 项实测问题全修复
1. **海外 BLE 卫星图模糊一团 → 切换 K-Means 16 色聚类**
   - `GoogleCaptureHost.kt` 与 `GoogleOverseas.kt` 的海外卫星图（样式 `10`）改为直接走与国内完全相同的 **`SatelliteRaster.encode`（K-Means 16 色聚类，400×400 @ 3.5m/px）**，彻底告别此前“频率直方图取前 16 色导致全屏单色糊成一团”的问题。
2. **国内 & 海外 BLE 非卫星样式道路放大锯齿**
   - 国内 `AmapSdkRaster.kt` 移除粗像素膨胀 `dilateRoads`，保留 `MapGeo.cleanRaster` 3×3 多数投票平滑，消除块状锯齿。
   - 海外 `GoogleCaptureHost.kt` 同步加入 `MapGeo.cleanRaster` 3×3 去噪平滑（1:1 1200px 截图）。
3. **Wi-Fi 推屏下海外导航选卫星图仍显示地图+3D 建筑**
   - `GoogleWifi3DStreamHost.kt` 接入 `Wifi3DPalette.specFor(isNight)` 与 `MapFeeder.theme == 10` 判断：选卫星模式时自动切换 **`GoogleMap.MAP_TYPE_SATELLITE`**、关闭 3D 建筑、倾角 `46°`、移除深色样式，并支持 `Wifi3DPalette` 实时刷新。
4. **海外导航新增「主页」按钮 + 首页返回条**
   - `GoogleOverseasNavActivity.kt` 底部栏新增 **「主页」** 按钮（后台保持导航继续运行，方便回主界面复制调试信息或切设置）。
   - `MainActivity.kt` 首页顶部新增 **「🌍 正在海外 Google 导航中 · 点击返回导航界面」** 快捷条，随时一键切回导航。
