# MotoNav iOS 0.16.2.192（含 Watch App 0.18）Draft

## 本版要点
- **信号灯读秒上地图（高德原版风格）**：腾讯导航 SDK（TencentNavKit 7.11.1 骑行静默会话）回调的灯色 / 剩余秒 / 距离，现在直接钉在地图路口原位——白描边圆标、圆内等宽读秒、下方「前方 N 米」小胶囊；近大远小（≤120m 64pt → ≥400m 44pt），随灯色红/绿/黄切换，出屏自动隐藏。顶部旧读秒胶囊已移除。
- **Watch App 随包嵌入**：独立 watchOS 工程（`ios/MotoNavWatch`，bundle id `com.example.motonav.NWW8R88N2N.watchkitapp`）由 CI 构建 Release 无签名产物并嵌入主 App `Watch/` 目录走正规伴侣安装；手机端更新后手表端同步升级。
- **Watch 端导航读秒**：手表导航页路名下显示灯色圆点 + 剩余秒 + 距离（数据随手机 payload `lc/lcSec/lcDist` 推送）。
- **新上游基线 0.16.2.191**：合并官方新版（Widget、GoogleMaps 9.4 手机底图、LiveActivity、海外图等），本版在其上叠加腾讯读秒定制。
- 顶部「腾讯 Key」卡片（`key_tnav`）保留；读秒依赖腾讯与交管合作数据，城市覆盖不全。

## 已知限制
- 免费个人签名（Xcode GUI ⌘R 安装）；IPA 为无签名产物，签名后安装。
- 点串还原高级算路接口未开放（2999）时自动退回纯起终点算路，读秒仍可用。

## 配套固件
- 通用圆屏 **7.12.10-ui.2-zelda40.9-musicA.49-ui.4**（本版无固件改动，随包重打包）。
