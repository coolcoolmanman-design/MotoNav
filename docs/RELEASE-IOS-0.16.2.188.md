# MotoNav iOS 0.16.2.188 — Google 源全栈（手机端真 Google 底图）

> 配套固件：`musicA.201`（**固件不改动**）。
> 基于 iOS 0.16.2.187（Apple 源海外搜索修复）；**国内导航一行未动**；Apple 源行为与 .186 完全一致。

## 1. 方案（用户拍板）

选择 Google 源时：手机端底图 + 圆屏底图 + 算路 + 搜索**全部走 Google**；网络不通自动降级 Apple。
选择 Apple 源时：全部走 Apple（行为不变）。

- 算路：Routes API v2（.182 起）✔
- 圆屏底图：Static Maps 栅格 + 双源回退（.184/.185 起）✔
- 搜索：Places API (New)（.182 起）✔
- **本版新增：手机端底图** —— `pod 'GoogleMaps'`（GMSMapView）真 SDK 渲染。

## 2. GMSMapView 双后端地图组件

`OverseasMotorMap`（首页预览 + 导航全屏共用）升级为双后端：

- **Google 源 + 已填 Key** → `GMSMapView`：
  - 路线蓝色 GMSPolyline（8px，色值与 .186 Apple 风格一致），起/终/当前位置圆点 marker；
  - 跟车相机：Apple 风格 3D → `zoom 17 / bearing 车头 / viewingAngle 55°`；默认平面跟车 → `zoom 15.5 / angle 0`；
  - 看全程：路线 bounding fit（padding 60）；
  - 用户手势拖动（`willMove gesture:true`）→ 暂停跟随，回调与 MK 分支一致；
  - 夜间模式：GMSMapStyle 深色 JSON（geometry #242f3e）。
- **降级**：瓦片渲染 watchdog 8 秒——无网/Key 失效时 `mapViewDidFinishTileRendering` 永不回调（10.0 已知行为），超时即原位拆掉 GMSMapView、装回 MKMapView 并按当前状态重画路线/相机，用户无感。
- **Apple 源** → MKMapView（.186 Apple Maps 风格逻辑原样保留）。

## 3. 依赖与 CI

- Podfile 新增 `pod 'GoogleMaps', '~> 9.4'`。**锁 9.4 的原因**：GoogleMaps 10.x 起最低 iOS 16、11.x 起最低 iOS 17，工程部署目标 iOS 15；9.4.0 是最后支持 iOS 15 的大版本。
- **Podfile.lock 未随包同步**（Windows 侧无法运行 pod 生成）→ CI `pod install --deployment` 严格模式必然失败，workflow 改为 deployment 失败后自动回退普通 `pod install` 重建 lock。首次构建会在 CI 上生成新 lock（只存在于 runner，不入库）。
- Key 要求：单 Key 不设应用限制（REST 三 API + Maps SDK 共用），用户已在控制台完成去限制 + 启用 Maps SDK for iOS。

## 4. 计费说明

Maps SDK for iOS 地图加载**完全免费、无用量限制、不占 $200 月度额度**（官方文档 2026-12）。消耗额度的是 Routes / Places / Static Maps（各每月 10,000 次免费 Essentials）。

## 验证要点

1. Google 源 + 海外态：首页预览与导航全屏底图应为 Google 样式（美国/日本等地 POI 密度、配色与 Apple 明显不同）。
2. 导航中手机断网 → 8 秒内地图自动切回 Apple 底图（路线/车标不丢）。
3. Apple 源：底图、3D 跟车、蓝路线与 .186 完全一致。
4. 国内导航：高德链路零变化。
5. 3D 跟车视角：Google 源也有 55° 俯仰透视跟车。
