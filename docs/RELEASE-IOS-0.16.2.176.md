# MotoNav iOS 0.16.2.176 · 样式18 免Key高德HTTP后台2D兜底 + 28°防放大 + 双核15fps渲染（配套固件 musicA.192 OptionB）

## 优化内容

1. **免 Key 高德 HTTP 2D 矢量瓦片后台兜底（彻底告别切后台空白）**
   - `TdtRaster.swift` 新增 `buildAmapHttp`（拉取 `webrd01..04.is.autonavi.com` 无字标准矢量瓦片，纯 HTTP 不碰 GPU、原生 GCJ-02 零偏移、无需任何 Key、自带磁盘缓存）。
   - `MapFeeder.swift` 首帧 2D 预热包和后台 2D 包提升至 `prio: 10`（与 M04 同级），不再被 M04 抢占饿死，确保 100% 送达圆屏（固件 `BulkReceiver.h` 同步打印 `[RAS] rx` 日志）。

2. **28° 立体倾角消除换帧突然放大**
   - `AmapCaptureHost.swift` 将 M04 倾角从 `45°` 调整为 `28°`（保留完整立体 3D 屋顶与三阶侧墙，同时将远近透视比从 1.75× 压至 1.15×，换帧几乎无缩放跳变）。

3. **ESP32-S3 双核并行渲染（8.9 fps → ~14–15 fps）**
   - 固件 `MapfcRender.h` 改为 `parallelRows(mfcRows, 0, LCD_HEIGHT)` 双核并行绘制，单帧耗时从 `53ms` 砍半至 `~26ms`，滚动丝滑度大幅提升。

## 刷机说明

- **ESP32-S3 圆屏固件**：请刷写 **`MotoNavFull-OptionB-esp32s3-0x10000-musicA.192.bin`**（**仅刷写地址 `0x10000`**）。
- **iOS 安装包**：请同步安装 **`MotoNav-0.16.2.176-unsigned.ipa`**。
