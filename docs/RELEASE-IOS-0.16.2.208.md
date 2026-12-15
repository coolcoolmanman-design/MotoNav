# MotoNav iOS 0.16.2.208 + 统一双模固件 musicA.208（已剥离 Watch，仅占 1 个 App ID）

## 更新内容
1. **修复海外导航「卫星图」（样式 10）不正常（Google 源 & Apple 源双支持）**：
   - 海外卫星图改用与国内 `TdtRaster.buildSat` 同款的卫星专用编码器（`840m` 半边长 / `3.5 m/px` / `480×480` / 3×3 平滑 + 16 色加权 K-Means），包体约 45–70 KB，清晰不糊且 BLE 秒传；
   - Google 源走 `maptype=satellite`（支持锁屏/后台续拉），Apple 源走系统 `.satellite`（免 Key）；
   - 修复 `MapFeeder` 海外分支漏设 `gotSat = true` 导致卫星图刷新策略不生效的问题。
2. **修复海外「罪恶都市 / GTA6 / 矢量3D鸟瞰 / 原版」等样式显示错位与途中丢失**：
   - 修复 Google Static Maps 按整数 `zoom` 取图未按纬度裁剪导致不同城市底图比例错位的问题，现统一取 `floor(z)` 并精确居中裁出 `2400m×2400m` 窗口；
   - 语义样式（1/5/14/15）改为单次高速 HTTP 取图，不再因额外 4 路 zoom=17 建筑请求耗时被移动取消导致底图空白；
   - 将海外导航纳入 `coverageSource` 主动覆盖检查，驶出图块边缘前自动提前衔接下一块底图。
3. **OSM 各类交通图标全样式生效（搭配 `musicA.208` 固件）**：
   - 解除固件 `MapFrame.h` 对样式 16（昼夜通透）和样式 17（GTA 通透）的 `drawMapCams / drawCamIcons` 屏蔽，海外 OSM 测速/监控/急弯/设施图标（以及国内电子眼图标）在所有地图样式下均正常显示（清爽模式与龙珠雷达除外）。
