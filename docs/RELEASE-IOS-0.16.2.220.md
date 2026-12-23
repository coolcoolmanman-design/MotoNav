# MotoNav iOS 0.16.2.220 更新稿（草稿 · 圆屏定位同步与车速稳态修复）

> 本版基于 `0.16.2.219`，彻底解决实测中「手机端高德/腾讯定位正常，但圆屏小地图位置滞后/偏离、车速偏低或归零」的 5 处推流链路问题，并明确标注腾讯红绿灯读秒权限状态；**圆屏固件保持不变，无需重刷**。IPA 未签名，供 TrollStore / AltStore / Xcode 侧载安装。

## 修复内容

### 1. 高德导航：圆屏位置与手机 `AMapNaviDriveView` 1:1 路线吸附同步
- **不再整帧丢弃高德定位**：`0.16.2.219` 中 `isNetworkNavi || acc > 50` 直接 `return`，导致城市高架/弱星（实测 `acc=52~88m`）下长达 26 分钟（`1560s`）无任何高德位置推往圆屏。现改为：强星或已匹配道路（`isMatchNaviPath`）直接采用；弱星/网络点在规划路线 180m 内时，使用高德当前路段 `currentSegmentIndex` 与 `segmentRemainDistance` 在 `routeSegments` 折线上**插值出精确道路坐标与切线航向**推送圆屏。
- **路线进度自动接续**：当 `mnLocation` 断流超过 2.5 秒（如隧道/高架桥下）但 `mnNaviInfo` 仍在正常推进时，直接由 `mnNaviInfo` 按路线插值位姿持续驱动圆屏，圆屏不再冻帧或偏离马路。
- **4 秒沿路线滑窗测速**：车速优先级改为「硬件多普勒 → 同一路线 4 秒滑动进度窗口（换路/偏航自动重置，天然免疫横向 GPS 抖动）→ 高德坐标 4 秒滑窗 → 手机 3~6 秒滑窗」，消除高架/无多普勒环境下车速长期锁死 `0 km/h` 的问题。

### 2. 手机 GPS 位移推速：改用 3~6 秒环形滑窗，消除中低速归零死穴
- 修复 [SearchService.swift](ios/MotoNav/SearchService.swift) `updateDerivedSpeed` 旧单锚点每 1 秒清零导致 `acc=21m` 时 `< 26.5 km/h`（`acc=35m` 时 `< 44 km/h`）数学清零的问题。
- 改为按精度自适应的 `3.0s / 4.5s / 6.0s` 滑动位置缓冲窗口，精度上限放宽至 `65m`，并同步产出稳态位移航向供弱星兜底使用。

### 3. 腾讯电摩：禁止 `currentSpeed = 0` 覆盖速度 + 放行已吸附定位
- 修复 [TencentRideSession.swift](ios/MotoNav/TencentRideSession.swift) 中 `updateNavigationData` 在多普勒无效时每秒下发 `d.currentSpeed = 0`、把刚算出的车速立刻清零覆盖为 `#v,0` 的问题（现仅在 `d.currentSpeed > 0` 时采纳）。
- 只要 `matchedCoordinate` 已吸附到路线上（`已吸附`），不再因原始 `acc > 60m` 丢弃位置帧，与手机 `TNKRideNavView` 保持同步；同时对已吸附点使用 3m 路线噪声地板 + 4 秒沿路线 `remainingDistance` 滑窗测速，修复车速被原始精度门限长期压低至 `8~12 km/h` 的问题。
- 未吸附回退原始坐标时自动校对 GCJ-02，避免坐标系偏差跳点。

### 4. 腾讯红绿灯读秒权限提示
- 实测已验证 `TNKRideNavManager` 回调链路完全生效（`UI✓`、`定位/进度/读秒` 均正常触发），个人免费腾讯 Key 会由服务端直接返回 `TNKNonMotorTrafficLightStateNoPermission (state=4)`，属腾讯商业权限限制。
- 在调试信息与设置页开关说明中明确标注 `state=4`（个人 Key 无权限，需腾讯商务开通），高德模式下「腾讯红绿灯读秒」开关默认保持关闭即可。

## 安装
- 未签名 IPA（单 App ID、已剥离 Watch），支持 Xcode 真机直装或 TrollStore / AltStore 侧载（iOS 15.0+）。
- 圆屏固件无需更新。
