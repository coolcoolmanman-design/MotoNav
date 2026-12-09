# MotoNav iOS 0.16.2.173 · 修复样式18 前台高速断帧空白 & 切后台 2D 天地图无缝兜底（配套固件 musicA.189 OptionB）

## 修复内容

1. **彻底根治「前台行驶中偶尔变空白」**
   - 根因：之前 60 km/h 行驶时每 2.1s 就发一帧新的 `type 14`（~45KB），而 `BleLink.sendBulk` 的 `bulkQ.replace` 会把上一帧发到 70% 的在途蓝牙包直接掐断，导致高速期间新帧永远传不完，车开出第 1 帧上沿后变成空白。
   - 修复：`mfcGate` 增加 `BleLink.shared.bulkPending(type: 14, id: mfcId)` 门闸（绝不掐断在途帧），同时 `MapfcEncoder` 抗锯齿量化精简至 4 级（体积减半至 ~20KB，蓝牙传输提速近 2 倍），确保每帧 100% 完整送达圆屏。

2. **彻底修复「切后台不显示 2D 天地图变空白」**
   - iOS 端 `setRenderingAvailable(false)` 切后台瞬间立即主动拉取一帧天地图 HTTP 2D 瓦片（无需等下一次定位）；回前台瞬间立即强制补发一帧 3D M04。
   - 固件端 `RasterRenderer.h` + `MapfcRender.h` 改为**先铺 2D 天地图底图、再把 M04 3D 帧叠在上方且帧外透出 2D 路网不盖灰雾**，退后台超过 15s 自动交回完整 2D 天地图视角，全程零空白。

## 刷机说明

- **ESP32-S3 圆屏固件**：请刷写 **`MotoNavFull-OptionB-esp32s3-0x10000-musicA.189.bin`**（**仅刷写地址 `0x10000`**）。
- **iOS 安装包**：请同步安装 **`MotoNav-0.16.2.173-unsigned.ipa`**。
