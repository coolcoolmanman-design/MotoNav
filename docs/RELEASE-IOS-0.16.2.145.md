# MotoNav iOS 0.16.2.145

## 修复：3D 底图取图一直超时，圆屏底图空白

现象：3D 开关已开（`[P3D] enabled=1`），但串口没有任何 `[P3D] rx`，App 设置里显示：

- `上一帧还在抓图`
- `3D 底图：高德 3D 取图超时，保留已有底图`

根因：3D 取图和瓦片取图共用同一张 `MAMapView`，但没有互斥。

- 瓦片截图 `AmapCaptureHost.capture()` 只检查 `pending == nil`，不看 `perspPending`。
- 它一启动就会把视图尺寸从 745.6 改成 720、把 `cameraDegree/rotationDegree` 复位成俯视，并调用 `setVisibleMapRect`。
- 正在进行的透视取图相机被破坏，`shotPersp` 拿到的快照一直是空白/未就绪，反复重试到 22 秒定时器触发。
- 每次失败后 `perspBusy` 又要等下一轮，`perspGate` 就一直显示「上一帧还在抓图」。

修改：

- `capture()`：`perspPending != nil` 时直接返回失败，不动地图视图。
- `capturePersp()`：3D 底图优先，先取消正在跑的瓦片截图，再占用地图视图。
- `shotPersp()`：快照连续 9 秒未就绪就快速失败，不再死等 22 秒。

## 配套固件

- 固件 7.12.10-ui.2-zelda40.9-musicA.171（倒计环扫描优化，帧率 6.9 → 11.5）。
- 本版本不需要重新刷固件。

## 验证

打开 3D 开关、主题 16、高德源，串口应出现：

```
[P3D] enabled=1
[P3D] rx #1 slot=0 sc=0.60 brg=... anchor=...,... ....B
```
