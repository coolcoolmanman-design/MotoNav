# MotoNav iOS 0.16.2.216 (Draft · 海外底图双源兜底 + 长途 OSM 走廊)

## 本版修复
1. **修复海外导航偶发整块地图不显示（Apple / Google 单源失败即空白）**：
   - `OverseasRaster.build` 恢复 `.184` 的双源兜底：先按用户所选源出图，失败自动换另一家（Google Static 未启用/被墙、Apple 快照超时都能互相补齐）；
   - 本次运行内记住实际可用的源（`resolvedProvider`），同一条路线不会一半 Google 一半 Apple；
   - 沿线缓存按**实际出图源**写入（`100 + used`），读取时两家源都查一遍，兜底图块不会因为 provider key 不同而反复重建。
2. **修复海外长途路线 15km 之后没有红绿灯 / 限速 / 车道**：
   - Overpass 走廊由 15km 延长到 **30km**，15km 外抽样间距逐级放大到 ≤900m（总点数 ≤190）；
   - 请求超时 15s → **45s**（`timeoutInterval` 与 `[out:json][timeout:45]` 同步），降低大城市超时概率。
3. **国内行为完全保持 0.16.2.181 基线**：高德 / 天地图仍是唯一国内源，样式、上下色与 3D 建筑路径未改动；P3D 仍为关闭（`p3dModeOn()` 恒 false，无 `#P3D`、无 P3D 界面）。
4. **建议配套圆屏固件 `musicA.210`**：
   - M04 3D 帧解码改用开机常驻的共享 tinfl（原来每帧申请 ~11 KB PSRAM，余量不足后 100% `[MFC] store fail`，3D 楼消失）；
   - 非封面流样式只保留当前封面，slot 0/2 的 16 KB 归还 PSRAM（封面流切回样式 7 时手机端自动重发）；
   - 串口诊断修正：`RAST ins` 统计原地解码帧数，`age` 单位改为秒。

## 安装
- 未签名 IPA，自签 / TrollStore / AltStore 侧载安装；iOS 15.0+。
- 首次打开海外导航请保持 App 前台，待底图与沿线缓存准备好后再锁屏。
