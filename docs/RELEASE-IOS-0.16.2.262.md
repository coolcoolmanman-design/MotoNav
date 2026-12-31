## MotoNav iOS v0.16.2.262 (Draft · 自研高德桥接读秒整合，配合固件 musicA.50)

> 本版为 iOS 独立侧载版（已剥离 Watch 目标，仅占 1 个 App ID，免费 Apple ID 可直接侧载安装）。
> 全部为 Draft，待实测，未正式发布。

### 自研高德桥接（bridge-ios/，干净重写）
- 新增 `bridge-ios/` 自研桥接库源码：注入高德进程，注册高德内部
  `HorusNaviManager` 事件代理 + 巡航 JSON Hook + 巡航进出通知，
  以 MotoBridge-1 JSON 经 UDP 127.0.0.1:19876 发给 MotoNav，
  兼容现有 60073 接收格式。字段规格见 `docs/AMAP-BRIDGE-FIELDS.md`。
- 巡航信号灯读秒探针已定位（高德 17.00.2 主程序只读分析：UUID+4 锚点
  指令校验、读取链与 lightStates 结构布局核对一致），自有实现带完整
  边界校验；状态码/方向码映射为推断，待实测校准（statusRaw 透传）。
  高德升级后校验不匹配时探针自动关闭。

### iOS 接收端扩展
- `ExternalLightReceiver` 解析桥接扩展字段：`cruise` 巡航状态、
  `lightNodes` 全路线灯表（只发灯表时取距离最近灯）、`distance` 到灯距离、
  `keepalive` 心跳；退出巡航自动清灯。
- 到灯距离真实写入圆屏：新增追加命令 `#TLD,<方向>,<距离m>`
  （`#TL/#TLS` 第 4 字段是 wait 等待周期数而非距离，本体格式不变，
  旧固件忽略未知命令不回归）。
- 设置页/诊断的外部读秒状态行新增桥接状态（巡航中/待机、灯表数量、到灯距离）。

### 固件 musicA.50（代码版本；draft 序列接 musicA.252）
- `TrafficLightLab` 新增 `#TLD` 距离解析（按方向存储、3 秒过期），
  路口灯行左下显示到灯距离（无距离时仍显示原 W 等待周期）。
- 其余与 musicA.252 基线一致。

### 待实测
- 桥接注入后巡航状态/心跳是否到达 MotoNav 诊断行；
- 探针定位后读秒与灯表、圆屏距离显示；
- 国内导航/海外/氛围无回归。
