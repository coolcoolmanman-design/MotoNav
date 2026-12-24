# MotoNav iOS 0.16.2.228

CI 整晚失败审核修复（配固件 musicA.218 / Android v48；旧 draft 保留，不正式发布）：

- **根因**：.227 改 Google 双拍顺序时 GmsCaptureHost.swift 残缺——performCapture/scheduleCapture 函数头被删，mapViewSnapshotReady 引用未定义变量。拿到 mac runner 的 run 全部在 Build unsigned iPhone IPA 编译失败（GmsCaptureHost.swift:242 起 cannot find 'scheduleCapture' in scope 等）；其余 run 是 macos-15 排队 15 分钟无 runner 取消（0 step）。两者叠加，自动重试无意义。
- **修复**：恢复 scheduleCapture/performCapture 完整结构，plain 先拍（.223 顺序）→开楼等 0.65s 拍 with→覆盖率验收重试只重拍 with 保留 best；snapshotReady 不提前于最小沉降。
- **版本**：0.16.2.228 / build 183，draft 标题配套 musicA.218 · Android v48。
- 含 .227 全部内容：Google 双拍回退、Apple 三阶变体C、原因码。
