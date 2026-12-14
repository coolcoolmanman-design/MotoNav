# MotoNav iOS 0.16.2.204（已剥离 Watch，仅占 1 个 App ID）

## 更新内容
- **修复海外 Google 3D 建筑变成“空心细线轮廓”的问题**：
  - 根因：Google Maps 在 `isBuildingsEnabled = false` 时仍绘制 `landscape.man_made` 2D 建筑投影，且 `.203` 将其刷成了与地面相同的 `#e0e0e0`，导致双图差分时屋顶区域差值为 0、只剩边缘细线；
  - 改为双样式分离：`plain` 阶段将 `landscape.man_made` 设为 `visibility: off`（纯地面 `#d4d8dc`），`withBuildings` 阶段恢复 `landscape.man_made` 为高亮暖象牙白 `#faf6ea` + `isBuildingsEnabled = true`，屋顶与地面色差 > 34 RGB，一次差分 100% 实心抠出完整 3D 屋顶 + 受光墙 + 背光阴影墙；
  - 将海外 `GmsCaptureHost` 倾角提至 `32°`、尺度收紧至 `0.65 m/px`，建筑体量与立体层次更接近效果图。
- 圆屏固件无需重刷，继续使用 `musicA.203` 即可。
