# MotoNav iOS 0.16.2.194（海外严格单源不回退 + 方案 A 纯净无字路网 + 手机地图即时切换）Draft

## 本版要点
1. **彻底取消海外导航 8 分钟 Apple↔Google 自动回退**：
   - `OverseasRouteQuery` 算路与 `OverseasRaster` 圆屏底图严格按用户所选数据源执行：选 **Google 源**则规划、手机地图、圆屏底图 100% 走 Google；选 **Apple 源**则 100% 走 Apple，失败时直接暴露真实错误原因，绝不静默跳去另一家。
   - 修复 `OverseasRaster.build()` 读 `overseasRound3DEffective`，保证 Google 源走标准 `2000mm/px`、仅 Apple 3D 走 `4000mm/px`。
2. **海外圆屏底图升级为方案 A（纯净无字路网 + 正立 HUD 路名）**：
   - **Google 源**：Static Maps 直接附带 `style=feature:all|element:labels|visibility:off`，服务端原生输出 100% 纯净无字路网，彻底告别旋转发糊黑点，RLE 包体积直降 40%~55%、BLE 传图明显提速；
   - **Apple 源**：关闭全部 POI 图标（`pointOfInterestFilter = .excludingAll`），并用道路保持型去字修补（`eraseTextInpaint`）替代旧的 `boostText` 黑块膨胀；
   - **正立 HUD 路名**：Google Routes API v2 新增请求 `navigationInstruction`、Apple 同步提取 `MKRoute.Step.instructions` 路名填入 `MotorStep.road`，圆屏正立清晰展示路名。
3. **修复手机端海外地图切换数据源不重建的 Bug**：
   - `OverseasMotorMap.updateUIView` 自动检测 Apple ↔ Google 切换，即时热切换 `GMSMapView` / `MKMapView`，无需重启 App。
4. **完整保留 `0.16.2.193` 全部修复**：
   - iOS 导航定位与车速修复（`mnLocation` 锚点、`hasValidDopplerSpeed` 放宽 + 滚动 `speedAnchor`、`enableExternalLocation` 精准门控）；
   - 腾讯读秒偏航同步、模拟调速/暂停同步及圆屏 `#TL` 推送。
