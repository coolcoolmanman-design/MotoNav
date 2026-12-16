# MotoNav iOS 0.16.2.215 (Draft · 剥离 Watch，仅占 1 个 App ID)

## 本版修复
1. **修复 Google 海外实时路况分段彩线不生效**：
   - 在 `OverseasRouteQuery` 的 Google Routes API v2 请求体补齐必填的 `"extraComputations": ["TRAFFIC_ON_POLYLINE", "TOLLS"]`，使 Google 真正返回 `speedReadingIntervals`（`SLOW` / `TRAFFIC_JAM`）与 `tollInfo`（过路费估算），圆屏 `#u` 绿/黄/红拥堵分段和选路页「实时路况」徽章随之生效。
2. **目的地实景街景升级为 Apple Look Around + Google Street View 自动兜底**：
   - 优先尝试 Apple Look Around（免费免 Key）；当国内 SIM 卡受限或 Apple 无覆盖且已填写 Google Key 时，自动先调免费的 Google Street View `/metadata` 预检再拉取高清实景街景图（支持点击全屏放大、显示拍摄日期与明确状态提示）。
3. **修复海外（东京/纽约等大城市）OSM 车道指引不显示**：
   - 将 Overpass 查询由超大矩形 `bbox`（东京/纽约市中心易命中数万节点导致 12s 超时全空）改为沿路线 45m 精准走廊 `around:45,<polyline>`，查询速度提升 10 倍；
   - 新增转向车道智能兜底：若某个路口 OSM 缺少 `turn:lanes` 标注，在距转向 ≤350m 时自动按下一转向合成标准 `#j` 车道指引条。
4. 建议配套圆屏固件 **`musicA.209`**（已修复读秒胶囊与右侧电子眼距离图标重叠）。
