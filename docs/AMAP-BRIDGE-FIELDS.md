# 高德桥接读秒字段规格（自研桥接开发依据）

> 来源：David 提供的第三方桥接库 `libMotoHorusBridge.dylib`（172KB，arm64 ObjC）的静态字符串分析，
> 2026-12-31 整理。**本规格只记录接口事实（类名/方法名/字段名），不含该库的任何代码；
> 自研桥接（`bridge-ios/`）为干净重写，使用自有明文协议，不复制其代码、不绕过其授权/租约校验。**
>
> 标注：【实锤】= 字符串/符号/反汇编直接证实；【推断】= 由命名与上下文推测，未经运行验证。

## 1. 注入与 Hook 入口【实锤】

桥接库自身只有两个类（`MotoHorusDelegate`、`MotoRawJSONEvent`），其余靠运行时
`objc_getClass` / `method_setImplementation` / `class_addProtocol` 挂到高德内部类上：

| 高德内部类 | 方法/协议 | 用途 |
|---|---|---|
| `HorusNaviManager` | `sharedInstance`、`addEventDelegate:` | 注册导航事件代理（主入口） |
| `HorusNaviEventDelegate`（协议） | `onNaviSerialEvent:`、`onNaviNonSerialEvent:` | 导航事件回调 |
| `WCPCruiseWrapper` | `onNaviEvent:` | 巡航事件 |
| `WCPCruiseBaseModel` | `onNaviEventWithJsonString:`、`setModel:` | 巡航 JSON |
| `WCPCommonUtil` / `WCPMapStateCruise` | `closePhoneCruise` / `exitCruise`、`isPhoneInCruise` | 巡航进出 |
| `HorusRideNaviManager`、`WCPRideNaviWrapper`、`LTMRideNaviManager`、`AMapRideNaviManager`、`AMapElecBikeNaviManager`、`WINRideNaviPredictUtil` | `onRideNaviEvent:`、`updateNaviInfo:` / `onUpdateNaviInfo:` | 骑行/电动车导航 |
| `LTMEyriePathResultDataCenter` | `setCarRouteList:` | 路线结果（`RideRoute`/`ElecRoute`/`BikeRoute`/`MotorRoute`） |
| `WINRoutePredictStrategyUtil` | `onNaviSerialEvent:` | 路线预测 |
| `AMapAdapterNaviOverlay` | `setCarPosition:p20y:p20z:bearing:`、`setCar3DPosition:p20y:cmz:pitch:bearing:` | 车位/朝向 |
| `HorusScene` / `HorusNaviMapView` | `createScene:`、`findSceneWithPageId:vmapPage:`、`findScene:scene:`、`sendGeneralCommand:withParams:`、`sendCommand:withParams:`、`setConfig:withKey:withValue:`、`parseHorusConfig`、`createHorusScene`、`horusSceneCode`、`getSceneCode`、`getActivityId` | 场景与命令通道 |
| `IAJXMemoryStorage` | `setItem:itemKey:itemValue:`、`getItem:itemKey:`、`removeItem:itemKey:`、`clear:` | JS 桥存储（巡航状态轮询疑似经此）【推断】 |

通知【实锤】：`CARPLAY_NOTIFICATION_ENTER_CRUISE`、`CARPLAY_NOTIFICATION_EXIT_CRUISE`、
`UIApplicationDidBecomeActiveNotification`。

## 2. 事件信封【实锤字段名，结构推断】

日志格式 `[%lld] ev et=%ld sc=%ld len=%lu` 表明事件带事件类型与场景码：

- `type` / `eventType`：事件类型；已知值 `cruise_state`、`cruise_navi_event`、
  `cross_image`、`cross_vector`、`simulation_pose`、`keepalive`【实锤】
- `sceneCode` / `scCode` / `sceneId` / `activityID` / `activityId`：场景标识【实锤】
- `schema`：协议版本标记，第三方为 `AMap17-iOS-Horus-Sec-v6`【实锤】（自研用自有标记）
- `source` / `sourceDetail` / `bridgePatch`：来源标记【实锤】
- `wall` / `elapsed`：墙钟与耗时【实锤】
- `data`：事件载荷【实锤】

## 3. cruise_state（巡航状态）【实锤字段名】

`active`（是否巡航中）、`speed`、`naviState`、`isOnline`、`isInCruise`、
`simSent`、`simSpeedKmh`、`naviSimulateSpeed`。
日志 `[%lld] cruise_state active=%d (poll)` 表明另有轮询兜底【实锤】。
模拟速度下发格式【实锤】：`{"key":1,"value":"{\"tbt\":{\"naviSimulateSpeed\":%d}}"}`。

## 4. cruise_navi_event（巡航/导航事件载荷）【实锤字段名】

- 路线：`routes`、`route`、`routeId` / `routeID` / `pathID` / `pathId`、
  `highlightPathID`、`currentHighlight`、`routeList`、`pathList`、
  `rideRouteList`、`elecRouteList`、`segmentList`、`steps`、`segmentLine`、
  `routePoints`、`pointDatas`、`points`、`commonPoints`、`drawPoints`、
  `coordinates`、`latitude` / `longitude`、`latlng`、`coordType`（值 `gcj02`）、
  `coordinateOrder`；路线下发格式 `{"routes":[%@],"extraDataType":0}`【实锤】
- 距离/时间：`routeRemainDist` / `routeRemainDistance`、`remainDistance`、
  `segmentRemainDist` / `stepRemainDistance` / `segRemainDistance`、
  `routeRemainTime` / `remainTime`、`currentSpeed`【实锤】
- 机动/路名：`curManeuverID` / `maneuverID`、`iconType`、`curRouteName` /
  `currentRoadName` / `curRoadName`、`nextRouteName` / `nextRoadName`、
  `isArrived`【实锤】
- 车道：`laneCount`、`backLane`、`isShow`【实锤】（车道数组内部结构未证实【推断】）
- 位姿：`simulation_pose`、`bearing`【实锤】

## 5. cross_image / cross_vector（路口放大图）【实锤字段名】

`HorusRouteCrossEvent`、`isShowCrossImg` / `isShowCrossImage`、`crossData`、
`crossImage`、`width`、`height`、`imgType`、`show`、`night`、`base64`、
`base64_2`、`srcProps`。图片以 base64 随事件发送【推断】。

## 6. 信号灯读秒（巡航）【实锤机制，结构推断】

- 标记：`AMap17-iOS-CruiseSignalCountdown-v1`【实锤】
- 探针日志：`cruise_sig_probe ready=1 slide=0x%llx` /
  `ready=0 reason=uuid_mismatch` / `ready=0 reason=insn_mismatch`——
  先校验高德主程序 UUID 与某条指令匹配才启用，版本锁定【实锤】
- 数据字段：`lightStates`，元素含 `stime`、`etime`、`linkID`【实锤】；
  `stime/etime` 为灯态起止时刻、据此推算倒计时【推断】
- 发送日志：`cruise_sig_tx pts=%lu` / `pts=0 (cleared)`，pts 为灯点数【实锤】
- **探针已定位**（2026-12-31，David 提供整包提取主程序 AMapiPhone 17.00.2，
  UUID `eacc4237-382f-3f0e-a904-017b4de2055a`）：4 个锚点
  `0x10132e284 / 0x10132f7f8 / 0x100f6f00c / 0x100637aa4` 指令逐一核对一致【实锤】；
  读取链 全局对象 `0x100a249528` → +0x2c0 → +0xc0（+0x58 标志）→
  getter `0x100f6f00c` 返回 80B 元素向量（+0x10 lat、+0x18 lng、+0x28 linkID、
  +0x38 内层 48B 向量：+0 type、+0x18 状态 32B 向量：+0 statusRaw∈{1,11,30}、
  +8 stime、+0x10 etime）→ 析构 `0x100637aa4`【实锤字段访问】。
  状态码 1/11/30→红/绿/黄、方向码映射为【推断】待实测，statusRaw 透传。

## 7. 第三方传输层（仅记录，自研不采用）【实锤】

TCP 服务监听 `127.0.0.1:45233`（反汇编 sockaddr 解出），AES-256 + HMAC +
SHA-256/512，ECDSA P-256 校验租约令牌（`MNLEASE1`/`MNAPP1`/`MNI1`）。
这是其商业授权机制，自研桥接不复制、不绕过。

## 8. 自研协议（MotoBridge-1，本仓库定义）

桥接 dylib → MotoNav：UDP `127.0.0.1:19876`，JSON 明文，兼容现有 60073：

```json
{
  "schema": "MotoBridge-1",
  "source": "motonav-bridge",
  "type": "cruise_navi_event",
  "cruise": true,
  "speedKmh": 42,
  "lightsData": [{"status": 0, "countdown": 23, "dir": 2, "distance": 350}],
  "lightNodes": [{"linkID": 12345, "status": 0, "countdown": 23, "dir": 2,
                  "distance": 350, "stime": 0, "etime": 0}],
  "clearLights": false
}
```

- `status`：0 红 / 1 绿 / 2 黄（与现有接收端一致）；`dir`：1 左 / 2 直 / 3 右 / 0 未知
- `distance`：到该灯沿路线距离（米），未知填 -1 或省略
- `lightNodes`：全路线灯表（探针定位后已启用，含 statusRaw/lat/lng）；`lightsData` 为当前最近灯（60073 兼容）
- `type=cruise_state` + `cruise=false` 表示退出巡航，接收端清灯
- `type=keepalive`：1Hz 心跳，仅更新连接状态诊断

接收端（iOS 0.16.2.262）解析扩展字段，距离经 `#TLD,<fwDir>,<distM>` 追加命令推圆屏
（旧固件忽略未知命令，不回归）；`#TL/#TLS` 本体格式不变（其第 4 字段是 wait 等待
周期数，不是距离，见固件 `TrafficLightLab.h`）。
