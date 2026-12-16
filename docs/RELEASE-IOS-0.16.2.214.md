# MotoNav iOS 0.16.2.214 (Draft · 剥离 Watch，仅占 1 个 App ID)

## 本版升级（海外导航双源 + OSM 全量数据利用）

1. **Google Routes API v2 全量数据利用**：
   - **实时路况分段彩线**：开启 `routingPreference: "TRAFFIC_AWARE"` 与 `speedReadingIntervals`，将 `NORMAL / SLOW / TRAFFIC_JAM` 自动编码为圆屏 `#u` 协议，海外导航圆屏路线支持绿/黄/红实时拥堵分段；
   - **原生转向与环岛枚举**：利用 `navigationInstruction.maneuver`（左/右/靠左/靠右/匝道/掉头/环岛），替代纯几何猜角；
   - **摩托车模式 + 避开收费路**：新增「不走收费路」与「摩托车模式（`TWO_WHEELER`，不支持国家自动无感回退 `DRIVE`）」开关；
   - **选路卡片信息升级**：展示路线名（`description`）、过路费估算（`tollInfo`）、道路警示（`warnings`）与实时路况/收费徽章。
2. **Apple MapKit 全量数据利用（免费免 Key）**：
   - 补齐 `departureDate = Date()`（按当前实时路况算路与预估 ETA）及 `tollPreference = .avoid`（iOS 16+ 不走收费路）；
   - 选路卡片展示 `route.name`、「含收费」徽章、`advisoryNotices` 及 `step.notice` 官方路况警示；
   - 新增 **目的地实景街景预览（Apple Look Around，iOS 16+）**：选好海外目的地后自动展示实景街景，无覆盖地区自动隐藏；
   - 手机端双源地图开启实时路况图层与 3D 建筑（`GMSMapView.isTrafficEnabled` + `MKMapView` `elevationStyle = .realistic` & `showsTraffic = true`）。
3. **OSM Overpass 免费通道扩展（Apple / Google 双源共享）**：
   - 新增 `way["turn:lanes"]` / `turn:lanes:forward` 映射圆屏 `#j` 车道指引条（按下一转向高亮推荐车道）；
   - 新增沿途加油站（`amenity=fuel`）手机导航 HUD 3km 内距离提示；
   - 新增非铺装路面（`surface=gravel|dirt|unpaved|...`）与学校区（`amenity=school`）圆屏警示图标。
4. 完整保留 `0.16.2.213` 国内腾讯电摩与纯高德原生定位修复。
