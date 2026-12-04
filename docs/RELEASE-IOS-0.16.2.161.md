# MotoNav iOS 0.16.2.161

## 修复：iPhone Live Activity（锁屏/灵动岛）不显示

### 根因
- 主 app `LiveActivityBridge.swift` 里 ActivityAttributes 类型名是 `NavAttributes`，
  widget 扩展 `MotoNavWidget.swift` 里是 `NavActivityAttributes`。
- ActivityKit 靠 attributes **类型名精确匹配**对应的 Live Activity widget 渲染。两边名字不一致 →
  系统找不到 widget → `Activity.request` 抛错，而旧代码 `catch { activity = nil }` 把错误吞掉，
  表面就是「导航中锁屏/灵动岛什么都没有」。
- widget 扩展本身已正确嵌入 IPA（`PlugIns/MotoNavWidget.appex` 存在），不是嵌入问题。

### 改动
- 主 app 类型名统一为 `NavActivityAttributes`（4 处引用全部同步），与 widget 扩展一致。
- `LiveActivityBridge.update` 加诊断：`areActivitiesEnabled`（系统授权/低电量模式）、
  `Activity.request` 成功/失败错误文案都写进 `NavLiveActivityBridge.diagText`。
- 调试卡新增一行 `LiveActivity：...`，实时显示：等待导航 / 系统未授权 / 已启动 ✓ / 启动失败 ✗ + 原因 / 运行中 ✓。
- 版本 0.16.2.161 / build 151。

### 验证
1. 开始一段导航（iPhone 锁屏、或灵动岛机型看灵动岛）应出现导航卡片：箭头+距离+路名+全程/到达/车速/胎压。
2. 若仍不显示，打开调试卡看 `LiveActivity：` 行：
   - 「系统未授权/低电量模式」→ 关掉低电量模式，或系统设置→通知里确认 MotoNav 允许 Live Activities。
   - 「启动失败 ✗ ...」→ 把错误文案截图反馈。
   - 「已启动 ✓」但锁屏没有 → 锁屏界面确认 Live Activities 未被隐藏（设置→显示与亮度/锁屏里 MotoNav 开关）。
