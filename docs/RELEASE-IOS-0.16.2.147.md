# MotoNav iOS 0.16.2.147

## 修复：关掉「小地图」后，「原生 3D 底图」开关消失

`ContentView.displayCard` 里 3D 开关被嵌在 `if settings.mapOn { ... }` 内部：

```
1328 Toggle("小地图", isOn: $settings.mapOn)
1329 if settings.mapOn {
...
1360     if theme == 15 || 16 { Toggle("原生 3D 底图（试验）") ... }
...
1388 }
```

关掉瓦片开关，整段 UI 都隐藏，导致无法只开 3D。已把 3D 开关整段移到 `if settings.mapOn` 外部，两个开关彻底独立显示。

包含 0.16.2.145 / 0.16.2.146 的修复：

- 3D 取图和瓦片取图互斥，P3D 优先。
- 去掉 `shotPersp` 里对整张快照的不透明检查（1.6× 俯视画面上方有透明区，导致一直重试到超时）。
- `sendPersp` 不再依赖瓦片开关。

## 配套固件

- 固件 7.12.10-ui.2-zelda40.9-musicA.171 或 172（172 去掉了桥/高架抬高）。

## 验证

关掉「小地图」，打开「原生 3D 底图（试验）」，App 保持前台并走动/转向。串口应出现：

```
[P3D] enabled=1
[P3D] rx #1 slot=0 sc=0.60 brg=... anchor=...,... ....B
```
