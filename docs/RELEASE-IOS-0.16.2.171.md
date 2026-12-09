# MotoNav iOS 0.16.2.171 · 修复样式18 S3-Gate M04 地图不显示（配套固件 musicA.187 OptionB，无需重刷固件）

## 修复内容

1. **修复 iOS Retina 截图尺寸校验恒失败导致 M04 底图完全不发帧（根因）**
   - `AmapCaptureHost.swift` 中 `shotM04` 之前误复用了 `decodePersp`（将 Retina 3× 的 `1590×1590` 缩到 `640×640`），导致 `decoded.width == 530` 永远不成立，14 秒超时失败，一帧 M04 底图都未发出（圆屏只能看到样式 18 的紫色默认底色 `C_BLOCK`）。
   - 新增 `decodeExact(_:width:height:)` 直接输出精确 `530×530`，并补充车周区域不透明像素校验与 0.85s 3D 建筑等待。

2. **适配 iOS 高德标准底图分类 + 保留 S3-Gate A7 双截图 3D 建筑掩膜**
   - `MapfcEncoder.swift` 底图基底层改用 iOS 实测验证的 `MapGeo.classifyAmapBase`（白路、黄橙主干道、灰高架、绿地、水面），叠加 4 邻域抗锯齿软混色；3D 楼体保持 S3-Gate 原版 A7 关楼/开楼双截图差分掩膜 + 屋顶/三阶侧墙/半透明楼边。

3. **放宽样式18 触发门槛**
   - 只要填了高德 Key，即使默认底图源选了天地图也能正常出 M04 3D 底图；切换样式 18 时立即主动推首帧，无需等待车辆移动。

## 配套固件说明

- 固件端 `musicA.187`（OptionB）**无需重刷**，直接安装 `MotoNav-0.16.2.171-unsigned.ipa` 即可与已刷入的 `musicA.187` 配套使用。
- 本 Draft 同时附带 `MotoNavFull-OptionB-esp32s3-0x10000-musicA.187.bin`（如尚未刷 `musicA.187`，仅刷写地址 `0x10000`）。
