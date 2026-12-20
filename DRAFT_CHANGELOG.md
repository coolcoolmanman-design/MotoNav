# MotoNav Android v43（海外 Google 导航全面对齐国内：3D 建筑轮廓 + 真卫星图 + Wi-Fi 3D 推屏）

> **包名与签名证书（SHA1）与 v36–v42 完全一致，可直接覆盖安装；已注入 `GOOGLE_MAPS_API_KEY`，圆屏固件无需重刷。**

## v43 新增（海外导航能力 100% 对齐国内）
1. **海外 Wi-Fi 3D 推屏（`GoogleWifi3DStreamHost.kt`）**
   - 复用现有 `VirtualDisplay` + `ImageReader` + `RoundHudOverlayView` + `WifiStreamLink` 推流通道，内部挂载 **原生 Google Maps SDK `MapView`**（`isBuildingsEnabled = true`、`isTrafficEnabled = true`、`tilt = 52°`、车头朝上平滑跟随、自动昼夜主题、已走灰线 / 前方 Google 蓝高亮）。
   - `GoogleOverseasGuide.kt` 不再写死 BLE，而是严格跟随「圆屏显示 → 圆屏导航连接方式」切换 **Wi-Fi 3D 推屏 / BLE 蓝牙导航**。
2. **海外 BLE 原生高清底图 + 3D 建筑物轮廓（`GoogleCaptureHost.kt`）**
   - 离屏原生 `MapView` 双快照差分（关闭/开启 `isBuildingsEnabled`），抠出 **Google 原生 3D 建筑轮廓**，编码为标准 `AmapBuildings.FLAG` 栅格包下发圆屏（零固件改动）。
   - 失败或无 Key 时平滑回退 `GoogleOverseas.fetchStaticRasterPacket`。
3. **海外真卫星图（样式 `10`）**
   - `MapFeeder.kt` 与 `GoogleOverseas.kt` 移除 `10 → 0` 回退，接入真正的 **Google 原生 `MAP_TYPE_SATELLITE` / `maptype=satellite`** 16 色 RGB565 调色板底图。
