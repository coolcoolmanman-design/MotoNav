# MotoNav iOS 0.16.2.227

海外建筑第三轮证据化修复（配固件 musicA.216；旧 draft 保留，不正式发布）：

- **Google 回归点定位**：.224 provider 门闸（provider 默认 Apple 时不再走 Google）+ 双拍顺序反转（plain 残留楼影差分归零，离线复现 a>=0.95 归零）+ 零楼 streak 跨源不清零放大锁死。回退双拍到 .223 已实测 plain 先拍顺序，Google 几何回 0.90m/px+前移120m，streak 仅计 Google 且进冷却清零，零楼帧不覆盖已有好帧。
- **Apple 白楼离线量化**：.226 side 42.7% 但 lit 38.8/mid 3.3/dark 0.6 三阶空；改 sideFull 0.045→0.030 + 倒角补墙可升级已有浅墙（240/180），离线变体C roof57.3/lit23.8/mid13.8/dark5.1。固件海外侧墙压深 #14506E，lit 与地面拉开明度。
- **可观测性**：设置页状态行显示源/楼栋数/楼像素/上带像素/原因码（OK/NO_BLD/CLS_KILL/SRC_SWITCH）。
