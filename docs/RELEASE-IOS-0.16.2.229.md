# MotoNav iOS 0.16.2.229

海外 Google 无建筑第四轮修复（配固件 musicA.218 / Android v48；旧 draft 保留，不正式发布）。

审核结论：调试信息「地图块#24 Google·昼夜通透 123KB 已确认」是 2D 语义块（样式 16/17/18 建筑只由 M04 type14 帧提供），不证明 M04 帧在场；蓝底白路网是样式 16 2D 块 Tilt3D 渲染，正常。本轮修 M04 链路四个断点：

- **plain 污染自持续（断点 1a）**：`GmsCaptureHost.finish` 取消 keepWarm 保开楼，一律关楼；plain 最早时刻延到关楼后 ≥1.0s；with 差分零楼重试时加一次「关楼→等 ≥1.0s→重拍 plain→开楼重拍 with」自愈。旧版下一帧关楼后约 0.61s 拍 plain，建筑淡出未完 plain 带楼、差分归零，且重试只重拍 with 永不自愈。
- **零楼不算成功（断点 1b）**：Google best 楼像素 <600 返回 failure 触发同帧回退 Apple + 冷却；Apple realistic/legacy 两拍验收不过同样 failure；已有 2D 语义块（或已有 M04 帧）时零楼 M04 一律不下发，圆屏保留 2D 块渲染。
- **provider 门闸（断点 2）**：`resetMapfc()` 清 Google 冷却 / 零楼 streak / 上次好帧时刻，切源/切样式/改 Key 后不再被旧冷却静默切 Apple。
- **状态可观测（断点 3）**：新增独立 `@Published mfcStatus`，写 M04 结果（实际源 / Key 已注册状态 / 楼栋 / 像素 / 上带 / 差分 / 原因码）、门闸拦截原因、Google 冷却剩余秒数；不被 2D 块状态覆盖，纳入 `infoText` 调试信息，设置页新增一行显示。
- **防饿死**：`scheduleCapture` 同 stage 顺延上限 floor+0.5s，snapshotReady 高频回调不再无限推后截图。
- **原因码**：`encodeM04` 回传差分统计，区分 NO_BLD（差分=0）/ MASK_NIL（差分>0 掩膜 nil）/ CLS_KILL（差分>0 楼像素被过滤清零）/ SRC_SWITCH（选 Google 实际走 Apple）。

- **版本**：0.16.2.229 / build 184，draft 标题配套 musicA.218 · Android v48。
- **待实测**：设置页 mfcStatus 行看实际源 / Key 已注册 / 楼数 / 原因码；Google 源样式 16 圆屏应出 3D 建筑，零楼时应看到 NO_BLD 并切 Apple 或保留 2D 块，不再静默无楼。
