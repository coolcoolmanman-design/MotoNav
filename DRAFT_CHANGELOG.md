# MotoNav Android v42（原生 Google Maps SDK for Android 3D 矢量导航）

> **包名与签名证书（SHA1）与 v36–v41 完全一致，可直接覆盖安装；圆屏固件无需重刷。**

## v42 新增
- **接入官方 `com.google.android.gms:play-services-maps:19.0.0` 原生矢量 3D 地图**（`GoogleOverseasNavActivity.kt`）：
  - 若在 GitHub 仓库 Secrets 添加 `GOOGLE_MAPS_API_KEY` 后构建，自动启用 **真·原生 `MapView`**（60fps OpenGL/Vulkan、真实 3D 建筑挤出、`48°` 俯仰视角、平滑 `animateCamera` 车头朝上跟随、实时路况图层 `TrafficLayer`、夜间深色主题、已走灰线 / 前方 Google 蓝高亮、手势拖拽自动切换自由浏览与一键回跟随）。
  - 若未配置编译期 Secret，自动降级为 v41 的 Google Maps JS API v3（直接使用 App 内运行时填写的 Key）或暗黑瓦片兜底，**绝不闪退、绝不泄露 Key**。
- **保留 v41 全部功能**：海外搜索持久化历史记录（20 条）、5 套实景圆屏样式预览 PNG、BLE `#TL` / `#TLS` 信号灯读秒、Wi-Fi/BLE 切换与 Fold 8 阔折叠适配。
