# bridge-ios — 自研高德桥接库

注入高德进程的 ObjC dylib（干净重写），把巡航状态/导航事件/信号灯读秒以
MotoBridge-1 JSON 经 UDP `127.0.0.1:19876` 发给 MotoNav，兼容其现有
60073 接收端。字段规格见 `docs/AMAP-BRIDGE-FIELDS.md`。

## 文件

- `MotoBridge.m` — 主实现：注册 `HorusNaviManager` 事件代理、Hook 巡航 JSON、
  监听巡航进出通知、1Hz 心跳、UDP 组包发送。
- `MotoBridgeProbe.h` — 巡航读秒内存探针框架。**默认关闭**：探针偏移需从对应
  版本高德主可执行文件定位，本仓库暂无该二进制，未编造偏移。定位步骤见头文件。
- `build.sh` — 本机（macOS + Xcode）编译 arm64 dylib。

## 编译

```sh
cd bridge-ios && ./build.sh   # 产出 libMotoBridge.dylib
```

## 注入打包（同证书覆盖安装）

1. 解压高德 IPA，把 `libMotoBridge.dylib` 放进
   `Payload/高德.app/Frameworks/`；
2. 给高德主可执行文件加加载命令（任选其一）：
   - `install_name_tool -add_rpath @executable_path/Frameworks Payload/高德.app/高德`
     并用 optool/insert_dylib 加 `LC_LOAD_DYLIB @rpath/libMotoBridge.dylib`；
   - 或用签名工具（如全能签/爱思）的「注入 dylib」功能；
3. `Payload/高德.app/Info.plist` 的 `UIBackgroundModes` 确保有 `location`
   与 `audio`（巡航切后台时桥接心跳不断；高德原包通常已有）；
4. **用与 MotoNav 相同的证书签名**，Bundle ID 不变，覆盖安装可保留高德
   登录态/收藏/离线地图；
5. MotoNav 设置里打开「接收外部读秒（UDP 19876）」，诊断行应出现
   「桥接:巡航中/待机」字样。

## 现状与待实测

- 巡航状态/速度/心跳：代码就绪，待真机验证事件字段与高德版本匹配。
- 信号灯读秒与全路线灯表：等高德主可执行文件定位探针后启用；
  在此之前桥接不发灯数据，MotoNav 侧其余功能不受影响。
- 高德大版本升级后需复核 Horus 类/方法名与探针 UUID。
