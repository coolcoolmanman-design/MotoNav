# MotoNav iOS 0.16.2.160

## 修复：真实导航中车速恒 0 / 定位看着不对

### 根因
- 真机导航中 `AMapNaviLocation.speed` 恒为 0；车速唯一来源改成了手机 `CLLocation.speed`。
- `CLLocation.speed` 在部分真机/场景下会返回 `-1`（无效），而 `phoneGpsKmh()` 的 `guard c.speed >= 0` 直接返回 nil，代码又退回高德的 0 → 全程车速 0。
- 调试行的 `max(0, c.speed)` 把 `-1` 显示成 `0.0`，掩盖了无效值，误判成"手机定位速度为 0"。
- 定位本身没问题：手机 WGS-84 坐标经 `wgsToGcj` 转 GCJ-02 后与高德导航坐标只差约 17 米。用户看到"定位不对"主要是圆屏 BLE 显示"正在连接…"（断链），屏幕停在最后一帧。

### 改动
- `LocationService` 新增手机 GPS 位移反推车速（`SearchService.swift`）：0.7~3 秒低频锚点、精度 ≤60m、位移 ≥2m 才计；`CLLocation.speed=-1` 时用它兜底，静止抖动不会变成速度。
- `phoneGpsKmh()`：`c.speed >= 0` 才用原始值，否则用位移推速；两者都无效才退回高德。
- `debugStatus` 输出**原始 speed**（含 -1/无效标记）与位移推速，不再用 max(0,...) 伪装。
- `mnLocation` 诊断行新增 `高德↔手机=XXm`（WGS→GCJ 后偏差），>200m 即定位源分歧，<50m 正常。
- 版本 0.16.2.160 / build 150。

### 验证
1. 骑行中打开调试信息：GPS 诊断行应出现 `原始spd=-1.0 位移推速=NN`（或原始 speed 为正值），且 `高德↔手机` 在几十米内。
2. 圆屏车速应随骑行变化；若状态仍是"正在连接…"，定位/车速是断链前的旧帧，先看蓝牙重连。
