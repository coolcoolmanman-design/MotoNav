# MotoNav Android v40（修复 BLE 信号灯读秒 + 5 套样式预览图 + Google 跟随导航视角）

> **包名与签名证书（SHA1）与 v36–v39 完全一致，可直接覆盖安装；圆屏固件无需重刷。**

## 本轮 3 项实测问题修复
1. **恢复 BLE 导航信号灯读秒（`#TL` / `#TLS`）**
   - 在 `NaviBridge.kt` 新增 `pushBleTrafficLights()`，BLE 导航期间每 1 秒（及灯态变化时）将高德车机版单/多向信号灯读秒同步至圆屏（协议与 iOS 221 `ExternalLightStore` 完全一致：`#TL,1,...` / `#TLS,1,...` / `#TL,0`），手机端 `灯效 实况/多灯/单灯` 预览开关在 BLE 模式下同步生效。
2. **补齐新增 5 套 BLE 地图样式高清矢量预览图**
   - 新增 `res/drawable/theme_{10,14,15,16,17}.xml`（卫星图、GTA6、矢量 3D 鸟瞰、昼夜通透、VICE 通透），在 Fold 8 内屏与手机上均清晰锐利。
3. **海外 Google 导航升级为车头朝上跟随视角**
   - `GoogleOverseasNavActivity.kt` 默认改为 **Google Maps 风格跟随导航视角**（车头朝上平滑旋转 + 自车锁定下方 68% + 街道级放大 + 已走路线灰化/前方路线 Google 蓝带深蓝描边 + 翠绿转向横幅）。
   - 底部栏新增 **「全览 / 跟随」** 一键切换按钮。
