# MotoNav iOS 0.16.2.189 — 取消 Google 底图降级 + Apple 搜索零匹配兜底

> 配套固件：`musicA.201`（**固件不改动**）。
> 基于 iOS 0.16.2.188；国内导航一行未动；Apple 源底图行为不变。

## 1. 取消 GMSMapView → MapKit 自动降级（用户拍板）

### 现象与根因

.188 实测：Google 源正常导航一会儿后，手机端底图自动跳成 Apple 图。

根因是 8 秒瓦片 watchdog 的误判：判据是「`mapViewDidFinishTileRendering` 回调超时」，
但该回调**只在发生新的瓦片渲染时才触发**。首次建图瓦片走网络、回调正常；导航开始后
SwiftUI 重建地图组件，新实例瓦片**从缓存直接来、没有新的渲染 pass，回调永不触发**
→ 8 秒后误判「渲染失败」→ 原位拆 Google 换 Apple。

### 处理

- **降级功能整体取消**：Google 源 + 已填 Key = 永远 GMSMapView。
- 删除 `installGoogle` 的 watchdog、`fallbackToApple()`、`mapViewDidFinishTileRendering` 撤销逻辑及 `tileWatchdog`/`fellBack` 状态。
- 代价（用户接受）：Key 失效/断网时 Google 底图为灰白块，路线与车标仍正常绘制。

## 2. Apple 源搜索 MKError 4 兜底（.187 分支遗漏修复）

### 现象与根因

Apple 源搜索报「Apple 搜索失败：未能完成操作。（MKErrorDomain 错误 4）」。
Code 4 = `MKErrorPlacemarkNotFound`「找不到匹配的地标」——是**零匹配**不是故障
（Apple 习惯用报错表示没找到）。.187 只在「搜索成功但结果全是国内点」时才走
CLGeocoder 兜底，报错路径提前 return，兜底没机会跑。

触发场景：①有海外锚点（最近选过的海外起点/地点）→ 搜索被偏置锚点 60km，目标地址在范围外零匹配；②无锚点、人在国内 → 海外具体地址在附近零匹配。

### 处理

`searchApple` 错误分支重新分流：MKLocalSearch 空手而归（含 MKError 4）→ 照常走
CLGeocoder 全球地理编码兜底；兜底仍空才提示「没找到。海外搜索建议带城市名」；
真故障（服务器失败/限流等）在兜底也空时报原错误。

## 验证要点

1. Google 源：开始导航后底图**不再**自动跳 Apple 图（重点复测之前误降级的场景）。
2. Apple 源：搜海外地址不再报 MKErrorDomain 4，改出 CLGeocoder 海外结果或引导文案。
3. Apple 源底图 3D 跟车、国内导航均与 .188 一致。
