# MotoNav iOS 0.16.2.152 / firmware musicA.179

## 修复：导航车速恒为 0

- 根因：iOS 只信高德 `AMapNaviLocation.speed`（导航）/`CLLocation.speed`（巡航）单个字段；该字段在位置正常移动时会返回 0，导致 iOS 界面和圆屏车速都显示 0。
- 修复：车速为 0 但位置在移动时，用相邻两帧的经纬度位移 / 时间差反推车速（`distM` + 时间戳）；模拟导航再用设定的 `emuSpeed` 二次兜底。
- 导航（mnLocation）与巡航（onCruiseLocation）两条路径都已加兜底；反推值同步给 iOS 界面、`#v` 下发和地图缩放。
- 固件无需改动：`#v` 收到即显示。

## 版本

- iOS 0.16.2.152
- 固件 7.12.10-ui.2-zelda40.9-musicA.179
