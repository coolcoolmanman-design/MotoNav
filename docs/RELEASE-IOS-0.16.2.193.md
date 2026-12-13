# MotoNav iOS 0.16.2.193（GPS 定位与车速修复 + 海外 3D 底图修复 + 腾讯读秒同步升级）Draft

## 一、iOS 导航定位 & 车速显示核心修复
1. **修复高德 `mnLocation` 位移推速死锁（`dt < 0.7s` 无限重置锚点）**：
   - 此前 `dt < 0.7s`（如 2Hz 回调）误入 `else` 分支把 `lastNaviPos` 不断重置成当前时间，导致 `naviDerived` 恒为 `nil`；现仅在 `dt > 12s` 断流时重置，`dt < 0.7s` 保留旧锚点正常累积。
2. **修复手机多普勒测速过严 & `speedAnchor` 陈旧掉 0**：
   - `hasValidDopplerSpeed` 放宽 `speedAccuracy` 至 `<= 6.0`（并允许未知 `-1` 放行），避免城市楼宇/高架下误杀正常车速；
   - 多普勒有效时每 `>= 1.0s` 滚动刷新 `speedAnchor`，杜绝短暂失锁后因 `dt > 12s` 导致车速瞬间掉 0。
3. **修复 `enableExternalLocation` 引起的定位漂移与模拟导航冲突**：
   - 规划阶段与模拟导航默认关闭 `enableExternalLocation`，仅在真实 GPS 导航期间开启；
   - `feedExternalLocation` 过滤 `horizontalAccuracy > 100m` 的基站粗定位帧，并使用 iOS 13.4+ 完整构造器保留 `courseAccuracy`/`speedAccuracy`，不再喂入 `speed = -1`。

## 二、海外导航修复与优化
1. **修复海外圆屏 3D 底图必失败的硬 Bug**：
   - `RasterPacket.valid()` 新增放行 `4000 | 0x8000`（海外 3D 4800m 视野瓦片），解决开启海外 3D 时 100% 报「国外底图编码失败」的问题。
2. **补齐海外「不走高速」偏好**：
   - Apple Maps（iOS 16+ `highwayPreference = .avoid`）与 Google Routes API v2（`routeModifiers.avoidHighways`）均同步读取 `Settings.shared.avoidHighway`。
3. **修复立交/折返路线转向点误匹配**：
   - Apple 与 Google 路线转向点改为单调递增索引前向匹配，避免 8 字形立交或折返路线把转向点配到错误分支。

## 三、腾讯源国内信号灯读秒升级
1. **同步推送到 ESP32-S3 圆屏**：
   - 腾讯读秒回调实时按固件 `#TL,1,<status>,<ms>,<dir>,0,1,3000` 协议推送至圆屏（红/绿/黄灯色 + 读秒 + 方向），过路口或结束导航自动发 `#TL,0` 清除。
2. **偏航重算同步切路线**：
   - 高德偏航重算换路后，自动重新触发 `TencentLightBridge.beginRoute()` 切到新路线，并移除旧 `routeSearching` 竞态拦截。
3. **模拟导航调速/暂停同步**：
   - 联动高德模拟导航暂停/继续与 40/60/100/150 km/h 调速，实测不再脱节。
