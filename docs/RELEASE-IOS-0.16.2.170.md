# MotoNav iOS 0.16.2.170 · 完整移植 S3-Gate M04 3D 地图（替代样式 18，配套固件 musicA.187 OptionB）

## 彻底废弃旧 warpPersp 半吊子实现，1:1 完整移植 `PathGao/S3-Gate` M04 架构

1. **手机端原生 1:1 3D 双截图（`AmapCaptureHost.captureM04`）**
   - 彻底废弃旧版低分辨率 `233×233 / 3.33 m/px` `warpPersp` 糊片方案；
   - 严格对齐 S3-Gate `M04` 参数：**`530×530`（466 + 2×32 边距）原生 `0.42 m/px`（~zoom 17，分辨率提升 8 倍）+ `45°` 倾角**，同一相机位置先关楼截 `plain`、再开楼截 `withBuildings`（S3-Gate A7 双截图）。
2. **手机端 1:1 移植 `FullColor.kt` 编码器（`MapfcEncoder.encodeM04`）**
   - 完整移植 `Buildings.mask`（4 邻接连通块 + 90 百分位楼顶亮度标定 + 软边缘 `alpha`）、`ClassifyMix`、`paintMix`、`mixTable`（≤256 色抗锯齿混色表）与 `FMT_MIX8_DEFLATE (fmt 3)` 16×16 分块压缩；彻底消灭白点与模糊锯齿。
3. **固件端 1:1 移植 S3-Gate M04/M05 配色与 `uk_map.c` 双帧补边（`musicA.187`）**
   - **修复退回无小地图简易导航 Bug**：`MapPrimitives.h` 的 `mapModeActive()` 新增 `if (isMapfcStyle() && posAt != 0) return true;`；
   - **修复地图空白闪断**：`MapfcRender.h` 移植 `mapfc_push(&mfcCur, &mfcOld)` 双帧缓冲（新帧边缘未覆盖区域自动由上一帧无缝补齐），并修复旧版 `fmt 3` 仅 16 色表的越界缺陷，升级为完整 **256 色抗锯齿混色查色表**；
   - **原汁原味 S3-Gate 昼/夜 3D 配色**：夜间严格采用 M04（`moto_darkmap.c`），白天严格采用 M05（`moto_lightmap.c`）；`viewScale` 锁定 `1/0.42 px/m` 与 3D 建筑逐像素对齐。

## 配套固件（必刷 `0x10000`）
- `MotoNavFull-OptionB-esp32s3-0x10000-musicA.187.bin`（只刷 `0x10000` app 分区，勿动分区表与 NVS）
