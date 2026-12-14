# MotoNav iOS 0.16.2.203 + 统一双模固件 musicA.203（已剥离 Watch，仅占 1 个 App ID）

## 更新内容
1. **海外 M04 3D 升级为离屏 Google Maps SDK (`GmsCaptureHost`) 实时渲染**：
   - 新增 `GmsCaptureHost.swift`，复用单个离屏 530×530pt `GMSMapView`（仅首次加载计费，移动镜头不重复建图）；
   - 注入纯净语义 `GMSMapStyle`（100% 关闭文字/POI/站牌，锁定灰地/白路/绿地/蓝水），底图零白块误判；
   - 同相机 `isBuildingsEnabled = false / true` 双截图精准提取 Google 原生 3D 屋顶与三阶立体侧墙，并接入沿线 260m 预缓存支持切后台/锁屏继续显示 3D；
   - 按方案 A：海外只要已填写 Google Maps API Key（无论选 Google 源还是 Apple 源），均自动走 `GmsCaptureHost` 出 3D 建筑；未填 Key 时退回清爽 2D 鸟瞰。
2. **海外专属「Google 暖象牙白」3D 建筑配色（搭配 `musicA.203` 固件）**：
   - iOS 端在海外 M04 帧头写入 `tok = 2`（国内保持 `tok = 1`）；
   - `musicA.203` 固件自动对国内保留现行冰蓝楼宇，对海外自动渲染 **暖象牙白屋顶 (`#FAF5E8`) + 暖石浅灰受光墙 (`#DED7C6`) + 暖岩灰背光墙 (`#9E9788`)**（夜间自动切换暖炭灰立体楼宇）。
3. 完整保留腾讯信号灯读秒玻璃胶囊、样式 16 字体特效、Wi-Fi 3D 音乐控及 OSM 交通图标。
