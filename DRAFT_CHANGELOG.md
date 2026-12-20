# MotoNav Android v37（Wi-Fi/BLE 可选 + 海外 Google 导航 + 阔折叠适配）

> **包名与签名证书（SHA1）与 v36 完全一致，可直接覆盖安装。**

## v37 新增与改进

### 1. 恢复 BLE 蓝牙导航（Wi-Fi 3D 推屏 / BLE 可选）
- 在 **「圆屏显示 → 圆屏导航连接方式」** 新增切换：**Wi-Fi 3D 推屏** / **BLE 蓝牙导航**。
- 选 **BLE 蓝牙导航** 后，开始导航不再下发 `#WIFI3D,1`、不启动 Wi-Fi 推流宿主，保持蓝牙直连并完整恢复原有 BLE 导航能力（矢量/栅格小地图、转向、测速、电子眼、路况与红绿灯协议）；退出导航时也不会误断开蓝牙重连。
- 选 **Wi-Fi 3D 推屏** 则保持与 v36 完全一致的高帧率 3D 推流体验。

### 2. 移植 iOS 0.16.2.221 海外导航（仅 Google 引擎）
- 新增 `GoogleOverseas.kt` 与 `GoogleOverseasPlannerActivity.kt`（纯 HTTPS，无需 Google Play 服务依赖）：
  - **算路**：Google Routes API v2（`computeRoutes`，WGS-84，支持 `TWO_WHEELER` / `DRIVE`、多备选路线、原生转向枚举映射）。
  - **搜索**：Google Places API (New) Text Search + Geocoding 兜底。
  - **底图预览**：Google Static Maps API 栅格底图叠加 Mercator 路线预览；未填 Google Key 时自动使用免 Key OSRM 全球路网兜底。
- 在 **「首页搜索」** 与 **「地图 Key → Google 海外导航」** 增加入口与 Key / 地区模式（自动识别 / 国内高德 / 海外 Google）配置。
- 规划结果直接收敛为 `WebMotorRoute`，复用现有 `WebMotorGuide` 与圆屏 BLE 协议，**圆屏固件无需重刷**。

### 3. 三星 Fold 8 等阔折叠内屏适配
- **动态响应式导航壳 (`MainPagesShell.kt`)**：
  - 折叠外屏 / 普通手机（`< 600dp`）：保持底部 5-tab 导航栏。
  - 展开内屏 / 平板（`>= 600dp`）：自动切换为 **左侧竖向 Navigation Rail（88dp）** + **居中限宽内容区（最大 760dp）**，避免菜单与卡片在阔折叠方屏上过度拉伸。
  - 折叠/展开切换时保留当前选中页面与滚动位置，不断开蓝牙或导航状态。
- **`AndroidManifest.xml`**：移除 `RoutePlanActivity`、`NavActivity`、`ProbeActivity` 的硬编码竖屏锁定，开启 `resizeableActivity="true"` 与完整 `configChanges`，避免 One UI 内屏黑边 letterboxing。
