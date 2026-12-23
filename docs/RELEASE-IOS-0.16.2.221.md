# MotoNav iOS 0.16.2.221 更新稿（草稿 · 彻底移除腾讯导航）

> 本版基于 `0.16.2.220`。因已实测确认腾讯位置服务个人免费账号无步骑行红绿灯读秒权限（服务端固定返回 `state=4`），且升级 iOS 27.3 后高德单引擎定位已稳定恢复（`acc=8m`、`道路/卫星 sig=1`），本版彻底移除腾讯导航 SDK 与相关界面，国内导航回归 100% 纯高德单引擎；**圆屏固件无需重刷**。

## 改动内容

### 1. 彻底移除腾讯导航与静默读秒
- 删除 `TencentRideSession.swift`、`TencentLightBridge.swift`，并从 Xcode 工程、`Podfile`、`MotoNav-Bridging-Header.h` 中移除 `TencentNavKit` 依赖。
- 移除 `Settings.swift` 中的 `key_tnav`、`tencentLightEnabled`、`domesticNavSource` / `useTencentDomestic`。
- 移除 `KeySetupView.swift` 中的「腾讯 Key」配置卡片。
- 移除 `ContentView.swift` 中的「国内导航引擎（高德驾车 / 腾讯电摩）」选择器、「腾讯红绿灯读秒」开关、腾讯电摩路线/导航页入口及调试页两行腾讯状态。
- 移除 `NaviBridge.swift` 中的腾讯读秒桥接调用。

### 2. 保留外部红绿灯读秒（UDP 19876 / HTTP JSON）
- 在 `ExternalLightReceiver.swift` 内新增零依赖纯 Swift `ExternalLightStore`，保留局域网 UDP 19876 / HTTP 外部读秒接收能力（驱动 iPhone HUD、手表 payload 与圆屏 `#TL`/`#TLS`）。

## 实测反馈（iOS 27.3）
- 升级 iOS 27.3 后，实测日志显示定位精度已稳定恢复至 **`acc=8m`**，高德已正常进入 **`道路/卫星 sig=1`** 且航向与手机多普勒速度均恢复正常。

## 安装
- 未签名 IPA（单 App ID、已剥离 Watch），支持 Xcode 真机直装或 TrollStore / AltStore 侧载（iOS 15.0+）。
- 圆屏固件无需更新。
