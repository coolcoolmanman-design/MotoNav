# MotoNav iOS 0.16.2.231

海外 3D 第六轮：建筑只显示一部分 + 切后台消失。

诊断（已核实）：M04 帧前向覆盖约 386m，圆屏 warp 远景 271–1200m+，帧外只有 2D 道路
（帧内楼均匀，上带 52.7%）；Google 传 targetMpp 0.90 实测 800mm/px，标定容差太宽不纠偏。
后台：warm 预缓存门闸在 60km/h 无窗口，缓存只有车后轨迹约 12s 出覆盖；切后台 force
发送可能 replace 掐断在途帧；回前台不先补发缓存帧；checkResend 不含 mfcBytes。

修复：
1. 几何宽幅：Google targetMpp 0.90→1.10、centerForward 120→150，前向覆盖约 500m+；
   标定容差 ±22%→±6%（重试 2→3 次，zoom 下限 16.4→15.8 防高纬卡标定）。
   Apple 兜底上限 0.70→0.85m/px，camDist 因子 1.40→1.22（519→约 550m 贴 LOD 门限），
   centerForward 上限 90→110m。
2. 预缓存调度：前景帧 ACK 后前方 170–500m 无缓存锚点（或连发 3 帧未 warm）时，
   下一 tick 预缓存优先于前景帧，绕过 ACK/位移/间隔门闸；warm 只取图不发 BLE，
   不掐断在途帧。无路线时沿朝向 300m 预拍。≥40km/h 有窗口。
3. 后台保帧：切后台 force 发送前查 bulkPending，在途保帧、已 ACK 同帧不重发；
   mfcBytes 加入 checkResend 未 ACK 补发（同 id、封顶 3 次）；重连补发 M04 帧；
   回前台先发最新缓存帧再取新帧。
4. 可观测：mfcStatus 常驻缓存帧数/最近锚点距离/后台未命中原因；
   detail 行加 mmY/au/av/帧字节数（前景与预缓存）。

- **版本**：0.16.2.231 / build 186，draft 标题配套 musicA.221 · Android v48。
- 待实测：Google 远景建筑覆盖（mmX 应约 1100）、Apple 0.85m/px 下楼是否仍挤出
  （camDist 约 550m LOD 边界）、60km/h 切后台 3D 持续时长、回前台恢复速度、
  mfcStatus 缓存段与后台原因。
