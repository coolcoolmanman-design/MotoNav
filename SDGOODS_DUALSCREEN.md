# MotoNav Wi-Fi 3D v31 · 双屏兼容补丁（466 / 360）

本源码相对上游 `MotoNav-Wifi3D-v31-source.tar.gz` 的改动，使同一个 Android 推流端同时兼容：

- 原版 466×466 圆屏设备（上游固件）
- 谷仓 SDGOODS 360×360 圆屏（移植固件）

## 协议握手

固件在 TCP 9001 客户端连上后，先发一行：

```
CAP,PANEL=360\n
```

Android 端 `WifiStreamLink` 收到后设置 `panelSide=360` 并回调 `Wifi3DStreamHost`，后者把编码分辨率从默认 466 切到 360。未收到该行的原版 466 固件保持默认 466 推流，完全向后兼容。

## 改动文件

- `android/app/src/main/java/com/example/motonav/WifiStreamLink.kt`
  - 新增 `panelSide` / `onPanelSide`
  - Rx 线程解析 `CAP,PANEL=<n>`（320/360/466 视为合法）
  - `start()` 重置 `panelSide=466`
- `android/app/src/main/java/com/example/motonav/Wifi3DStreamHost.kt`
  - `STREAM_SIDE` 常量改为 `@Volatile streamSide`，默认 466
  - `start()` 注册 `WifiStreamLink.onPanelSide`，主线程更新 `streamSide`
  - `onImageReady()` 按当前 `streamSide` 重建 stream bitmap 与目标 Rect，再编码推流

## 行为

- 连接 SDGOODS 固件：收到 `CAP,PANEL=360` → 推 360×360 JPEG → 解码更快，帧率更高。
- 连接原版 466 固件：无握手 → 推 466×466 JPEG，画质/行为不变。
- 连接旧版 SDGOODS 固件（不发送 CAP）：走 466 兼容路径，仍能出图，只是帧率较低。

需要重新构建 APK 才生效。
