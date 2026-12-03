# MotoNav iOS 0.16.2.159

## 课题：Watch 中成本三项功能合并交付

本版一次交付三项之前预览确认的中成本扩展，全部围绕"抬腕即得、不用掏手机"：

### 1. 箭头平滑旋转（Watch）
- 主屏大箭头从离散方向图标改为按真实转角连续旋转（`angle` 已在手表数据里，之前只用于震动）。
- `angle` 0=直行、正=右转；缺失时按方向码给缺省角（L/R/SL/SR/U）。
- `rotationEffect` + 0.5s easeInOut，1Hz 帧间平滑过渡，缓弯急弯一眼可辨。
- "A"（终点提示）仍显示方格旗。

### 2. 表盘 Complication（Watch）
- SwiftUI 生命周期 app 内实现 `CLKComplicationDataSource`（`MotoNavWatch/WatchComplication.swift`），无需独立 widget target、无需 App Group。
- 四族：Circular（箭头+距离）、RectangularSmall（箭头距离+路名）、Corner（距离+箭头）、Inline（距离）。
- 每帧导航数据写快照（UserDefaults，同进程），时间线刷新限流 5 秒/次。
- Info.plist 增加 `CLKComplicationPrincipalClass` + `CLKComplicationSupportedFamilies`。
- 装好后长按表盘 → 编辑 → 选中" complications "里的 MotoNav 即可。

### 3. iPhone Live Activity（灵动岛 + 锁屏卡片）
- 新增 `MotoNavWidget` 扩展 target（widgetkit-extension，bundle `com.example.motonav.widget`），机制完全复用 MotoNavShare 扩展的工程接线（embed + dependency）。
- 锁屏卡片：橙色箭头 + 大号距离 + 路名 + 底部信息行（全程剩余/到达/车速）；灵动岛紧凑态：左箭头右距离，展开态完整信息。
- 主 app `LiveActivityBridge.swift`：导航开始 request、1Hz 节流 update、结束/到达 immediate end；`NSSupportsLiveActivities` 已开。
- 不需要额外手表端开发——锁屏活动自动出现在手表 Smart Stack。

### 验证步骤
1. 手机开始导航 → 锁屏看灵动岛/锁屏卡；展开看完整信息；导航结束自动收起。
2. 长按表盘 → 选模块化表盘 → 编辑 → 划到 complications → 加 MotoNav → 抬腕看箭头+距离。
3. Watch 导航中观察箭头随实际转角连续转动。

### 改动文件
- Watch：`NaviWatchView.swift`（旋转）、`WatchComplication.swift`（新）、`WatchNaviModel.swift`（快照推送）、`Info.plist`（ClockKit 键）、手表 pbxproj（新源文件）。
- iPhone：`MotoNavWidget/MotoNavWidget.swift` + `Info.plist`（新 target）、`LiveActivityBridge.swift`（新）、`NaviBridge.swift`（两处接线）、`Info.plist`（NSSupportsLiveActivities）、`project.pbxproj`（新 target + 版本 0.16.2.159/149）。
- `scripts/build-ios-ipa.sh`：新增 widget 扩展 strip + 缺失即失败的校验。

### GPS/定位诊断（实机反馈：定位完全不动、车速恒 0）
- 导航页与调试页新增 **GPS 诊断行**（`NaviBridge.gpsDebug`）：每帧去重显示
  `naviSpd / phoneSpd / 坐标 / heading | 手机定位权限·精度·上报年龄·坐标·速度`。
- `mnLocation` 守卫失败（回调链死亡）与 `onTick` 检测到 mnLocation 断流 >5 秒时，
  以 ❌ 前缀记录现场（state/generation/巡航标记/手机定位状态）。
- 有了这行，下一趟骑行即可区分：高德 SDK 没帧、坐标为 nil、手机定位被杀、还是权限变化。
