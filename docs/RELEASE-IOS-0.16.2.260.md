## MotoNav iOS v0.16.2.260 (Draft · 彻底根治国内罪恶都市 & Beeline 路网缺失：直连原生 MVT 矢量路网 + 免 Key 无字高清 wprd 兜底，配合固件 musicA.250)

> 本版为 iOS 独立侧载版（已剥离 Watch 目标，仅占 1 个 App ID，免费 Apple ID 可直接侧载安装）。

### 1. 根因彻底查明：为什么之前国内罪恶都市只剩个别黑线、Beeline 几乎全黑无路？
- 旧版国内罪恶都市 (`#1`) / Beeline (`#20`) / 立体城市 3D (`#19`) 从未走原生 MVT 矢量路网，而是依赖 `AmapCaptureHost` 拍 `720pt` 截图覆盖 `2600m`（实际落到 `z=14.3`，高德 SDK 在该层级直接隐藏了 85% 城区次干道和支路）；
- 残余细白路又被 `whiteRoadLum=254` 与 `cleanRaster` 3×3 多数投票进一步抹除，导致整图只剩极少数黄/橙高架，道路像素不足 `0.5%` 触发 `RoadNetVectorizer` 失败回退空栅格，Beeline 又额外传了 `includeMinorRoads: false` 过滤支路，造成全黑少路。

### 2. 三级无缝全矢量升级（国内外一致笔直清晰、全城路网零缺失）
- **Tier 1 · 国内直连原生 MVT 矢量路网（实测国内无代理 0.7s 直连）**：
  - `OverseasMvtBuildings.fetchVectorGround` 新增 `gcjShift: true`（将 OpenFreeMap / VersaTiles z14 原生矢量路网、公园与水系精准平移至 GCJ-02，误差 `<0.3m`），同时补入 `service` 街巷并对 Beeline 全面开启 `includeMinorRoads: true`；
  - 罪恶都市 (`#1`) 与立体城市 3D (`#19`) 原生路网秒出后，通过新增 `AmapSdkRaster.captureBuildingsOnly` 直接拍 2×2 z17 高德建筑（跳过慢速 1200² 2D 底图），叠加锐利 `B3D1` 2D/3D 建筑轮廓。
- **Tier 2 · 免 Key 高德 `wprd0x` 无字高清瓦片兜底（国内 CDN 0.4s，锁屏可用）**：
  - 若 MVT 离线/受限，自动切换 `wprd0{1..4}.is.autonavi.com`（`style=7&scl=2&ltype=3&z=15`，仅 9 张 512² 纯道路/绿地/水系无字无图标瓦片）+ 矢量化，彻底无字无噪点。
- **Tier 3 · 离线兜底与分类器全面修复**：
  - `AmapCapturePolicy.renderSize(for: 1200)` 提升至 `1024pt`（z14.3→z15.0）；
  - `MapGeo.classifyPixel` 补全红色高架中线（`hue≥340`）与纯白路阈值 `253`；`cleanRaster` 禁止 3×3 多数投票抹除连续细白路；
  - `RoadNetVectorizer` 修复 `edgeKey` 溢位与路口 `minPts=2` 断洞；
  - `RouteMapCache` 升级样式 `1/19/20` 缓存代数，自动清空所有旧版少路历史缓存。
