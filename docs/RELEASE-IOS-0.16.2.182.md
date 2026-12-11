# MotoNav iOS 0.16.2.182 — 国外导航（Apple / Google 双源）

> 配套固件：`musicA.201`（**固件不改动**，国外导航为纯 iOS 新增；请用你已有的 musicA.201 OptionB 双模固件）。
> 本版基于 iOS 0.16.2.181 源码；国内导航链路（高德 SDK + 高德/天地图底图）完全不变。

## 新增：国外导航

在「圆屏设置 → 小地图」顶部新增 **导航区域** 开关：

- **国内**（默认）：与 0.16.2.181 完全一致，高德/天地图两源、路线、底图、建筑轮廓全部照旧，一行未动。
- **国外**：Apple / Google 双源，成对切换（路线 + 底图同源于一家），提供独立的路线规划与底图截图链路。

### 国外双源

| 源 | 路线规划 | 底图 | Key |
|---|---|---|---|
| Apple | `MKDirections`（机动车） | `MKMapSnapshotter` 系统 SDK 截图 | 免 Key |
| Google | Routes API v2（`computeRoutes`） | Static Maps HTTP（可后台预取） | 需填 Google Maps API Key | Places API (New) 搜地点 |

### 搜索与区域自动识别

- 首页/规划页搜地点：国内走高德输入提示（原逻辑不变），国外走 Apple `MKLocalSearch`（免 key）或 Google Places (New) Text Search，均为 WGS-84。
- **按搜到的地址自动切换导航区域**：搜到国内地址自动切国内源、国外地址自动切国外源，并用对应源重搜拿正确坐标系；国内搜不到（境外地址常见）也自动转国外源。切换后顶部提示当前源，规划/底图随之用对源。
- 手动切换区域后搜同一关键词也不会命中旧坐标缓存。

### 自选起点（首页导航）

- 首页搜索框右侧新增「起点」入口：默认用当前定位；点它后搜索框变「搜索起点」，选一个地点即作为算路起点，自动重新规划。
- 规划卡片顶部新增起点行，显示当前起点名称；可「改起点」重新搜索，或「用当前位置」一键恢复默认定位。
- 起点在国内模式下按高德坐标系处理，与高德算路一致；重新规划（如切「不走高速」）会沿用自选起点，不丢失。换目的地/重置时起点回落到当前定位。

### 首页搜海外地址的规划修复

- 首页 `navi.plan()` 走高德 SDK 算路，算不了海外地址（报 `CalculateDriveRouteError:3`）。国外模式下，首页选中目的地后改为**打包起点/目的地自动跳「路线规划」页**，走已验证的国外算路（Apple `MKDirections` / Google Routes API）+ 自绘导航，不再经过高德。
- Apple 搜索原来把 `MKLocalSearch.region` 硬设成当前位置附近约 110km，导致搜不到纽约/东京等海外地址；已去掉该硬偏置，按自然语言全球检索（建议带城市名提高命中）。

- 两源都收敛成现有 `MotorRoute(points/steps/seconds)`，走 `TYPE_ROUTE` 推屏；固件零改动。
- 坐标全程 WGS-84，海外经 `MapGeo.outOfChina()` 直通，不做 GCJ 转换。
- Google Key 在「Key 设置」页填写，只存本机 UserDefaults `key_google`；需在 Google Cloud 启用 **Routes API** + **Static Maps API** + **Places API (New)**（新控制台已无旧 Directions API，改用官方主推的 Routes API，避免 Legacy 下线）。

### 导航图不断（核心）

- 规划路线后，**前台**用所选源的 SDK/HTTP 截图把沿线每个节点底图写进 `RouteMapCache`（复用现有 `RouteOfflineMaps` 预取管线）。
- 导航中（含切后台）从缓存取包推屏；缓存未命中才前台重新截图。切后台只读缓存，不会因无法截图而断图。
- 底图转 16 色 palette `RasterPacket`，固件按 RGB565 调色板查色，真实还原国外地图配色。

### 转向箭头

国外两源的转向文本（Apple 本地化字符串 / Google maneuver 枚举）不与高德中文关键词兼容，改用 `RouteShape.bearing()` 从相邻路线点几何算向（L/R/SL/SR/U/S）生成箭头指令；国内高德的 `MotorStep.dir` 逻辑保持不变。

## 明确的边界

- 国外导航**不使用天地图数据**（底图来自 Apple / Google）。
- 国外两源均为机动车几何，**不针对摩托**（禁摩路段不避开）——按需求国外不考虑摩托。
- 路况分色（`#u`）、车道（`#j`）、电子眼/红绿灯（`#c`）仍来自高德独立通道，国外源不提供，圆屏对应显示会留空。
- Google Routes API + Static Maps + Places (New) 每月各有免费层，超出按量计费；Key 只限这三项 API、应用限制选「无」（App 走纯 HTTP 无 bundle-id 头），并设预算上限。

## 验证要点

1. 国外区域选 Apple，规划一条海外路线：确认能出方案、开始导航后车标沿线走、底图显示真实配色。
2. 导航中切后台 1~2 分钟再回前台：确认圆屏底图一直有显示（缓存供图），无空白/跳回。
3. 换 Google 源并填 Key：确认路线与底图都来自 Google；Key 无效时有明确提示。
4. 切回国内：确认高德/天地图底图、摩托路线、建筑轮廓全部与 0.16.2.181 一致。
