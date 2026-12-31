## MotoNav iOS v0.16.2.263 (Draft · 桥接探针诊断透传，配合桥接库 v4 + 固件 musicA.253)

> 本版为 iOS 独立侧载版（已剥离 Watch 目标，仅占 1 个 App ID，免费 Apple ID 可直接侧载安装）。
> 全部为 Draft，待实测，未正式发布。

### 背景
- .262 实测：高德模拟导航 + MotoNav 模拟导航，桥接心跳通（收 486 包、
  巡航中）但无「灯表N」，探针没抓到灯。本版把探针状态透传到诊断行定位。

### 桥接库 v4（bridge-ios/）
- 心跳 payload 新增诊断字段：`probe`（探针校验/读取链每步结果：
  skipped-not-cruise / validate-fail:* / fail-global-obj / fail-sub+0x2c0 /
  fail-arg+0xc0 / fail-flag0 / fail-flag-read / fail-getter-not-exec /
  vec-empty / vec-copy-fail / ok e<元素> i<内层> s<状态> n<节点> f<过滤>
  raw<首状态码> dt<首灯剩余秒> / exception:*）、`cruiseSrc`
  （cruise 置位来源：event-active / navi-event / carplay-enter / none 等）、
  `evt`（Horus 事件数 h / 巡航 Hook 事件数 c / 最近事件类型 last）、`reg`（Horus 代理注册状态）。
- 修启动闪退（v2 .ips 实证：constructor 期过早注册调空函数指针）：注册延迟到
  DidFinishLaunching 后 2/5/10/20/40s 退避重试，sharedInstance 校验 + @try 兜底。
- 探针读取逻辑不变（只在 cruise==YES 时读、全链路安全读）。

### iOS 接收端
- `ExternalLightReceiver` 解析 probe/cruiseSrc/evt，外部读秒诊断行显示
  `probe=... src=... evt=...`。

### 待实测
- 装 .263 + 覆盖侧载桥接高德 v4，高德模拟导航后看诊断行 probe= 什么；
- 探针抓到灯后读秒/灯表/圆屏显示与状态方向映射校准；
- 国内导航/海外/氛围无回归。
