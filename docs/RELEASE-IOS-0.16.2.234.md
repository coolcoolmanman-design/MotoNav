# MotoNav iOS 0.16.2.234

海外/国内 3D 第九轮：.233 实测国内海外串口均无 BULK type14、RAST age
持续增长，建筑帧共用路径全断。诊断：新鲜度检查名义参数下不可能全丢
（covM 225-230 > lead 封顶 210）；真凶为 .233 硬截止太紧（60km/h=6s，
双拍下限 1.65s/最坏重试链 4.3s，瓦片等待即全杀，Google 超时锁 60s
冷却、Apple 双拍 6s 内完不成）+ BLE barrier 批量 4→12 疑冲爆固件
RX 环致 bulk 队列停滞（底图 age 同步增长）。

修复：
- 取图截止 360/kmh 夹[3.5,15] → 600/kmh 夹[8,15]（60km/h=10s），国内
  高德同享；迟到帧靠前瞻+固件 partial-cover 兜底。
- Google 截止/超时失败冷却 60s→15s，NO_BLD 仍 60s。
- BLE barrier 批量回退 4（.232 实测帧流通），闩锁自清零保留。
- type14 在途超 12s 作废解锁看门狗（防 pending 永久锁死三处门闸）。
- 新鲜度 covM 地板 120→260（>lead 封顶，mmX 异常不再过冲全丢）；
  周期样本传输余量 1.5→3s。

- **版本**：0.16.2.234 / build 189，配套 musicA.223（固件无改动，
  不升 .224）· Android v48。
- 待实测：国内海外串口 [BULK] type=14 恢复、[MFC] ok/partial-cover、
  建筑持续显示、RAST age 不再单调增长。
