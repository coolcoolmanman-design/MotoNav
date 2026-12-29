# MotoNav iOS 0.16.2.254 (Draft · Apple Music 原图封面 100% 一致 + NavKit 全屏沉浸交互 + Beeline 两档线稿 + 实时路网待机)

> 本版为独立 iOS Draft 自测版（已剥离 Watch 扩展，仅占 **1 个 App ID**；配套双模圆屏固件 `fw-dualmode-musicA.244`）。

## 本版重点新增（基于 0.16.2.253）

### 1. Apple Music 封面与手机端 100% 一致（根治同曲不同封面）
- **HID/AMS 模式直读系统 Apple Music 原图**：[MusicBridge.swift](ios/MotoNav/MusicBridge.swift) 在蓝牙媒体按键（HID）模式下同步监听并匹配 `MPMusicPlayerController.systemMusicPlayer.nowPlayingItem`，直接读取手机端 Apple Music 当前播放曲目（含流媒体曲目）的 `artwork` 原图，彻底告别联网反查误差，切歌 0ms 本地取图并与固件 `musicA.244` 封面流无缝衔接；
- **音乐设置新增一键授权入口**：在「圆屏设置 → 音乐控制」的蓝牙媒体按键区新增「授权 Apple Music 原图封面」按钮（已授权时显示绿色就绪提示）；
- **AMS 专辑名精准匹配 + 多区严格打分兜底**（[CoverBridge.swift](ios/MotoNav/CoverBridge.swift)）：未授权或播放第三方音乐 App 时，透传 AMS 已获取的 `metadata.album` 专辑名，优先查本地曲库「歌名+歌手+专辑」三项精确匹配；联网兜底改走 iTunes 国区（CN）优先 + 美区兜底 20 候选严格打分（强制校验歌名、专辑名高权重、降权 Live/伴奏、移除瞎套第 1 条无关结果逻辑）。

### 2. 包含 0.16.2.253 全部升级
- **NavKit 级全屏零 TabBar 地图首页**：满屏可交互高德/Apple 地图直达灵动岛、顶部灵动收缩蓝牙胶囊、右上 `[历史 | 圆屏与设置]` 合并药丸、地图轻点两键选点卡、算路 3 联对比卡与悬浮排量/引擎药丸；
- **导航中极简三列底栏 + 上拉逐段转向抽屉**：默认仅露「到达 / 剩余时间 / 剩余里程」，上拉看全程逐段实时转向与圆屏快捷控制（秒切 Beeline 纯净/增强/3D 城市、调亮度、一键复制调试）；
- **Beeline 极简黑白线稿导航（样式 #20，两档双向同步）** + **第 13 款「实时路网 ROAD WIRE」极简待机表盘（`SWF1` 自动推送）**。
