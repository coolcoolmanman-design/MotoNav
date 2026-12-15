# MotoNav iOS 0.16.2.210 (Draft · 剥离 Watch，仅占 1 个 App ID)

## 本版修复
- **海外卫星图（Google / Apple 双源）编码失败**：`OverseasRaster.build` 在 `style == 10` 生成的卫星图与国内 `TdtRaster.buildSat` / `SatelliteRaster.encode` 一致，为 `480×480 @ 3500 mm/px`（16 色自携带调色板）；此前误调用了硬编码校验 `1200×1200 @ 2000/4000 mm/px` 的 `RasterPacket.valid`，导致 Google 与 Apple 卫星图 100% 误判编码失败。现已改为与 `SatelliteRaster.encode` 一致的包体范围校验（`49B ~ 480KB`）。
- 保留 `0.16.2.209` 全部能力（腾讯读秒深度诊断、外部 UDP 19876 / HTTP 读秒接收、调试信息一键复制）。
