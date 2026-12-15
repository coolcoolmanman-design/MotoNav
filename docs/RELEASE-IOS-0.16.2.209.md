# MotoNav iOS 0.16.2.209 (Draft · 剥离 Watch，仅占 1 个 App ID)

## 本版变更

1. **方向 A — 腾讯红绿灯读秒深度诊断**：
   - 调试信息「腾讯读秒」行新增 `简报条数`、`偏航次数`、`GPS 状态 (gpsStatusDidChange)`、`定位失败原因 (updateLocationFailedWithError)`，便于一眼定位实路步行/骑行时为何停留于 `didStart` 而未触发进度与读秒。
2. **方向 B — 外部信号灯读秒接收（UDP 19876 + 可选 HTTP JSON）**：
   - 新增 `ExternalLightReceiver`，在「设置 → 外部信号灯读秒」开启后自动监听局域网 UDP 端口 `19876`，并支持可选 1Hz HTTP JSON 轮询地址。
   - 完整兼容高德车机版 `KEY_TYPE=60073` JSON（`clearLights` / `lightsData:[{status,countdown,dir}]` / 单灯 JSON），自动优先接管手机 HUD 读秒，并按单灯 `#TL` / 多向 `#TLS` 协议直推圆屏（配套 `musicA.208` 及以上固件，无需重刷固件）。
   - 超过 5 秒未收到新包自动清空，避免过期读秒滞留。
3. **调试信息一键复制**：
   - 展开「调试信息」后新增「复制调试信息」按钮，点击即复制完整诊断文本（含版本号、腾讯读秒、外部读秒状态）到剪贴板并提示「已复制 ✓」。
