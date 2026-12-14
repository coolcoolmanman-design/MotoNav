# MotoNav iOS 0.16.2.201（已剥离 Watch，仅占 1 个 App ID）

## 更新内容
- **修复海外 M04 3D 建筑未显示的问题**：
  - 将海外 `MKMapSnapshotter` 相机距离从 `~906m`（超过 Apple Maps 3D 建筑 LOD 门限）收紧至 `~525m`（`0.55 m/px`，zoom ~17.5）并提升倾角至 `28°`，确保 Apple Maps 稳定挤出 3D 屋顶与阴影侧墙；
  - iOS 16+ 建筑快照改用 `MKStandardMapConfiguration(elevationStyle: .realistic)`，若遇山地地形偏移导致差分超阈则自动回退 `showsBuildings = true`；
  - 海外 `MapfcEncoder.buildingMask` 差分阈值下调至 `4`（国内高德保持 `6` 不变），适配 Apple 浅色底图柔和建筑对比度；
  - 修复海外切换样式 16/17/18 时未立即触发首帧 M04 的问题，并在首页状态栏直接展示海外实时 3D 状态。
- 搭配统一双模固件 **`MotoNavFull-DualMode-TLGlass-M04-esp32s3-0x10000-musicA.200.bin`** 使用即可（无需重刷固件）。
