# MotoNav iOS 0.16.2.205（已剥离 Watch，仅占 1 个 App ID）

## 更新内容
- **通过 COM5 串口实测定位并修复 Google 3D 建筑 `ncol=4..9`（0 栋楼）问题**：
  - 根因：Google Maps iOS SDK 9.x 一旦在 `GMSMapStyle` 中对 `landscape.man_made` 设自定义颜色或显隐，会直接压平/禁用 3D 建筑挤出，导致 `plain` 与 `withBuildings` 完全一致；
  - 修复：改为极简样式（仅关闭 `labels` / `poi` / `transit`，完全保留 Google 原生 3D 建筑几何与三面阴影），并在 `isBuildingsEnabled = true` 后增加最多 3 次 0.45s 建筑就绪重试，确保 Metal 3D 楼体完全挤出后再编码下发。
- 圆屏固件无需重刷，继续使用 `musicA.203` 即可。
