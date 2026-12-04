# MotoNav iOS 0.16.2.159

## 课题：Watch 中成本功能（三项 + 胎压）合并交付

本版一次交付之前预览确认的中成本扩展，全部围绕"抬腕即得、不用掏手机"；并新增**胎压上手表**：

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

### 4. 胎压上手表 / 锁屏（新增）
- 手机 `TpmsManager` 的前/后轮读数经 `WatchNavBridge` 一并推送：`tpF/tpR`(kPa)、`tpTF/tpTR`(°C)、`tpLow`(低压阈值)、`tpAge`(秒)。
- 推送策略：导航中随帧带上；**待机时另起 30s 轮询**，只在读数变化或「新鲜↔过期」翻转时才真发（`updateApplicationContext` 是全量覆盖，故用 `lastPayload` 合并，避免冲掉导航字段）。
- 手表：信息条轮播新增一档「胎压 2.3 / 2.5 bar」；任一轮低于阈值时信息条**钉住红色报警文案并震一次**（恢复后可再次提醒），不再轮播；待机页也常显胎压。
- 表盘 Complication：待机（无导航）时改显示胎压（Circular/Rectangular/Inline），导航中仍优先路口信息。
- Live Activity：锁屏卡底部与灵动岛展开态信息行加「胎压 2.3 / 2.5 bar」；超过 5 分钟无更新显示 `--`。
- 数据陈旧判定 5 分钟（气嘴正常 30s~1min 一帧）。

### 验证步骤
1. 手机开始导航 → 锁屏看灵动岛/锁屏卡；展开看完整信息；导航结束自动收起。
2. 长按表盘 → 选模块化表盘 → 编辑 → 划到 complications → 加 MotoNav → 抬腕看箭头+距离。
3. Watch 导航中观察箭头随实际转角连续转动。
4. 胎压：确保手机 App 已配对气嘴并在收数据 → 手表信息条 2.5s 轮播里应出现「胎压 2.3 / 2.5 bar」；待机页也显示；给前轮放点气（或把阈值调高到当前值以上）验证红色报警 + 一次震动。
5. 表盘待机（不导航）时，Complication 应显示胎压而不是上一次路口。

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
