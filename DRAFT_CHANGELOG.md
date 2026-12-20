# MotoNav Android v38（100% 纯 Google 海外实路导航 · 零高德依赖）

> **包名与签名证书（SHA1）与 v36/v37 完全一致，可直接覆盖安装；圆屏固件无需重刷。**

## v38 新增（彻底打通海外实路 Google 全套引擎）
1. **新增 `GoogleOverseasGuide.kt`（零高德 SDK）**
   - 实路定位改用 Android 原生 `LocationManager`（GPS + Network 融合，全球通用 **WGS-84**，不依赖高德 `AMapLocationClient` 也不强制 `GCJ-02`）。
   - 偏航重算改用 **Google Routes API v2**（`TWO_WHEELER` / `DRIVE` 自动回退，未填 Key 时自动走 OSRM 兜底）。
   - 完整驱动圆屏 BLE 协议（转向、距离、车速 `#v`、剩余/ETA `#e`、路名/底部文字图、偏航 `#y`、到达 `A,0`）与语音播报。
2. **新增 `GoogleOverseasNavActivity.kt`（零高德 `MapView`）**
   - 使用 **Google Static Maps API** 按车位自动更新底图，Web Mercator 精确叠加路线、自车箭头与终点。
   - 不锁竖屏，适配三星 Fold 8 等阔折叠内屏展开。
3. **`MapFeeder.kt` 海外 BLE 底图完全切换 Google Static Maps**
   - 海外导航激活时，圆屏 BLE 栅格底图直接由 `GoogleOverseas.fetchStaticRasterPacket(...)` 生成标准 1200×1200 @ 2000mm/px 包（支持原版 16 色调色板、极简黑白 2 类语义、罪恶都市 4 类语义），完全绕过高德抓图。
4. **保留 v37 全部功能**
   - Wi-Fi 3D 推屏 / BLE 蓝牙导航可选切换；
   - 三星 Fold 8 等阔折叠内屏自动切换左侧竖向 Navigation Rail + 居中限宽内容区。
