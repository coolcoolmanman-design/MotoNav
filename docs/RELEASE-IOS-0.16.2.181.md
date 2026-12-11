# MotoNav iOS 0.16.2.181 + musicA.201：定位与车速彻底修复

## 根因

`.180 / musicA.200` 只把 CoreLocation 用于手机侧兜底，没有把手机定位送入高德导航引擎。高德 `mnLocation` / `mnNaviInfo` 停帧时，圆屏仍会看到旧距离、旧车速，`#p` 外推只能用失效速度继续工作。`.200` 固件还在 `#p kmh=0` 时沿用旧 `posKmh`，所以“已经停车”不能可靠地停止地图外推。

## iOS

1. `AMapNaviDriveManager.enableExternalLocation = true`。
2. 每个真实导航 CoreLocation 帧都把 **WGS-84** 坐标、高度、水平/垂直精度、朝向、速度和当前时间通过 `setExternalLocation(..., isAMapCoordinate: false)` 交给高德；不做 GCJ-02 预转换。模拟导航、巡航不注入。
3. `speed < 0`（invalid）不再被转换为真实 `0 km/h`；无硬件车速时使用位移推速，再退回高德/上游车速。
4. 硬件多普勒车速只有在 `speedAccuracy >= 0` 且精度阈值合格时采用；否则保留位移兜底。真实 `speed=0` 和 `speed=-1` 分开。
5. 增加上游 MotoNav 的路段剩余距离差车速：同一 `step`、合法时间差 `0.2...5s`、剩余距离不增加、速度 `0...70m/s`，0.5 平滑；路段变化、越界、超时不产生速度。
6. 速度链：硬件 GPS → 路段距离差 → AMap 位移 → 手机位移 → AMap 有效车速；停车 `0` 不会被 `??` 跳过。
7. `mnLocation` 停帧时用路段距离差车速维持；真实帧和推算帧的路口距离都减 `speed * leadMs/1000`，与上游一致；红绿灯推算也加入同一提前量。`leadMs` 默认 300ms。
8. `mnLocation` 与 `mnNaviInfo` 停帧时不再把 invalid 伪装成有效来源；最终无任何可用车速时仅为协议安全输出 `0`，不是把 `-1` 当作硬件 `0`。
9. 导航页后台定位警告：未获得 `.authorizedAlways` 时提示开启“始终允许”和精确定位，提供“去设置”；请求 WhenInUse → Always 升级，并响应授权变化。
10. 位置仍由 Amap + 天地图链路服务；未新增数据源，未恢复 P3D，未改变已有视觉主题。

## Firmware `musicA.201`（MotoNavFull / OptionB）

- `#v,n` 负数归零；`#v,0` 表示真实停车，不会猜测或沿用旧速度。
- `#p kmh` 每帧直接覆盖 `posKmh`，**`kmh=0` 清零**；负数仅防御性归零。`speedKmh` 与 `#p kmh` 保持一致。
- `predictPose()` 只看到正确 `posKmh`；`kmh=0` 不再被 `#v` 或旧帧复活。`leadMs` 仍为 `0...800ms`，默认 300ms。
- 不改变地图、路线、渲染、TPMS、Style 17 或其他固件板卡。

## 验证

- iOS + firmware 完整分支已送 CI；记录 xcodebuild、MotoNavFull Arduino ESP32-S3 编译和已有测试结果。
- CI 只能证明编译和已有测试；实车仍需检查 `mnLocation ~1Hz`、`mnNaviInfo`、`spdAcc`、`高德↔手机`、停车/低速/加速、锁屏后台、路口提前量。
- **仅为 Draft，不发布正式版。** iOS IPA 未签名，由用户自行侧载。
- 固件 `MotoNavFull-OptionB-esp32s3-0x10000-musicA.201.bin` 写 `0x10000` app，不写 `0x0 full`、不清 NVS、不要求重新配对。
- 用户诊断此前 `mnLocation 50s` 的真实行驶样本仍是最终确认条件；不能仅凭 CI 宣称实车准确。
