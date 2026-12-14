# MotoNav iOS 0.16.2.198 · 修复国内 16/17 前后台 3D 冲突、海外 Apple 搜索/算路、Google 3D 建筑与海外路名显示

## 本版修复（基于 0.16.2.196，跳过 197）
1. **国内导航样式 16 / 17 前后台 3D 地图分离与建筑异常修复**
   - 解决前台实时 M04 3D 与 `RouteOfflineMaps` 沿线 3D 缓存争抢同一个 `AmapCaptureHost` 导致的互相打断问题（前台未收到 M04 确认前暂停后台离线截图），并校准宽幅初始缩放 `m04CachedZoomWide = 17.4`；
   - 切后台时主动发送 `#mfc,0` 瞬切后台缓存 3D 建筑包 / 2D 兜底，前后台状态提示区分明确，不再出现前台 3D 丢失只剩 2D 绿块的问题。
2. **海外导航 Apple 源搜索与算路修复（国内实测可用、免 Key）**
   - 搜索链路升级为三层：`MKLocalSearch` → `CLGeocoder` → **免 Key OpenStreetMap Nominatim 全球检索**，解决国内网络下 Apple MapKit 搜不到海外地址的问题；
   - 算路链路升级：`MKDirections` 失败（如国内 IP 报「路线不可用」）时自动回退至 **免 Key 全球 OSRM 驾车算路**（WGS-84，含完整路名与多路线），身处海外时仍优先原生 Apple。
3. **海外导航 Google 源 3D 建筑提取修复**
   - 根因：Google Static Maps 在 `zoom=15` 不渲染 `landscape.man_made` 建筑轮廓，导致 `bldMarks=0` 持续报「建筑未完成，稍后重试」；
   - 修复：全域 `2400m` 底图保持 `zoom=15` 单次请求，开启 3D 建筑时并发拉取中心 `2×2` 格 **`zoom=17`** 洋红建筑图（覆盖核心 `~1200m×1200m` 全圆屏视野），抗锯齿容差提取后精准融合进 `1200×1200` 建筑栅格包。
4. **海外导航 App 端路名与转向提示修复**
   - 修复 `OverseasRouteQuery` 此前将 `step.instruction` 和 `step.action` 填成英文字母 `R/L/S` 导致路名被忽略、界面与语音只显示字母的问题；现在统一生成「右转进入 XX 路 / 沿 XX 路直行」并正确驱动箭头方向，同时在导航顶部卡片展示当前路名。
