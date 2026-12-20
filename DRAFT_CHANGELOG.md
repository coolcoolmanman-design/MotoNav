# MotoNav Android v39（完整移植 iOS 221 BLE 地图样式 + 纯 Google 海外 + 阔折叠适配）

> **包名与签名证书（SHA1）与 v36/v37/v38 完全一致，可直接覆盖安装；圆屏固件无需重刷。**

## v39 新增（移植 iOS 221 全部 BLE 地图样式）
- 扩展 `MapStylePolicy.java` 与 `MapFeeder.kt`，新增 5 套 iOS 221 BLE 风格（合计 **9 套**）：
  - **`10` 卫星图**：实景卫星航拍底图（16 色自适应调色板）
  - **`14` GTA6**：霓虹橙粉语义底图 + Tilt3D 透视
  - **`15` 矢量3D鸟瞰**：矢量 3D 鸟瞰透视 + 立体楼块轮廓
  - **`16` 昼夜通透**：昼夜通透玻璃 HUD + 语义 3D 底图
  - **`17` VICE通透**：VICE 霓虹通透玻璃 HUD + 语义 3D 底图
- 同步升级 `showThemePicker()`：
  - 新增风格配色圆环卡片预览；
  - 适配 **三星 Fold 8 阔折叠内屏**（展开自动 3 列并居中限宽 `760dp`，外屏/直板机保持 2 列）。

## 保留 v37 / v38 全部能力
- Wi-Fi 3D 推屏 / BLE 蓝牙导航可选切换；
- 海外导航 100% 纯 Google 全套引擎（原生 `LocationManager` WGS-84 + Routes API v2 + Places + Static Maps，零高德依赖）；
- Fold 8 内屏展开左侧竖向 Navigation Rail + 解除竖屏锁定。
