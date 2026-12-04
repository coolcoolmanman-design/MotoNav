# MotoNav iOS 0.16.2.162

## 修复：手表 App 首页看不到胎压

### 根因（三个叠加）
1. **手机端胎压轮询从没启动**：`WatchNavBridge.start()` 只在第一次导航帧 `push()` 时懒调用，而胎压轮询 timer 在 `start()` 里启动 → 待机（没导航）时 timer 根本不存在，胎压永远不推给手表。
2. **首页胎压被条件隐藏**：`IdleView` 里胎压用 `if model.tpAnyValid` 包着，没数据时整行不显示，用户以为功能不存在。
3. **表盘 Complication 快照滞后**：手表 App 被系统挂起时 `didReceiveApplicationContext` 不触发，快照停在旧值。ClockKit 在 watchOS 10+ 已废弃（表盘库实际只认 WidgetKit），此项仅作兜底，不作为主路径。

### 改动
- `MotoNavApp.init()`：App 一启动就 `WatchNavBridge.shared.start()`，激活 WCSession 并开 30s 胎压轮询。
- `MotoNavWatchApp.IdleView`：胎压改为**首页常驻**——有数值显示 `2.3 / 2.5 bar`（绿字，低压红字+⚠），无数据也显示 `-- / -- bar`（灰字），打开首页一定能看到。
- `WatchComplication.snap`：渲染时读 `WCSession.receivedApplicationContext` 兜底胎压（App 挂起场景）。
- 版本 0.16.2.162 / build 152。

### 验证
1. 打开 iPhone 上 MotoNav App（保持前台或后台运行），手表打开 MotoNav → 首页应常显「胎压」一行：`-- / -- bar`（手机 TPMS 还没收到气嘴数据）或 `2.3 / 2.5 bar`（已有数据）。
2. 手机 TPMS 卡片有数值后，手表首页应在 30s 内变成实际读数；低压时变红并带 ⚠。
3. 导航中手表主屏底部信息条轮播也含胎压档。
