# MotoNav Android v46（BLE M04 3D 建筑 + 国内外道路去锯齿 + 海外 Wi-Fi 3D/App 端丝滑流畅）

> **包名与签名证书（SHA1）与 v36–v45 完全一致，可直接覆盖安装；已注入 `GOOGLE_MAPS_API_KEY`，圆屏固件无需重刷。**

## 本轮 3 项核心修复
1. **国内外 BLE 小地图对齐 iOS：彻底修复道路放大锯齿 + 完整移植 M04 3D 建筑（样式 16/17）**
   - **完整移植 `MapfcEncoder.kt`**（1:1 对齐 iOS `MapfcEncoder.swift` / 固件 `mapfc.h`，`TYPE_MAPFC = 14`、`fmt 3` 4 级混色抗锯齿、530×530 @ 901mm/px + A7 双截图楼块掩膜）。
   - **国内 & 海外样式 16（昼夜通透）/ 17（VICE 通透）**：`AmapCaptureHost.captureM04`（18° 倾角）与 `GoogleCaptureHost.captureM04`（持久复用 530×530 Google MapView、20° 倾角、仅隐藏标签保留 Google 原生 3D 建筑）实时下发 M04 3D 语义帧，并在 `BleLink.sendBulk(..., prio = true)` 队列中优先传输。
   - **根除海外 BLE 2~3 倍放大锯齿**：
     - `GoogleCaptureHost.build()` 改用 `newLatLngBounds + projection.toScreenLocation + AmapSampleGrid.resample` 按精确米坐标重采样，彻底解决手机 DPI（2.5x~3x）与 VirtualDisplay（160dpi）不一致导致底图被放大 2~3 倍的问题。
     - `GoogleOverseas.fetchStaticRasterPacket()` 修复 `totalM` 误乘物理像素 `1200`（应乘逻辑像素 `640`）导致中心 50% 被强行拉伸 2 倍的 Bug。
   - **国内底图同步 iOS 分类策略**：`MapGeo.classifyPixel` 收紧绿地色相（`hue 82°..165°`、`sat > 0.14`），避免浅黄/米灰建筑被误判成绿地；`classifyAmapBase` 保持道路连续清晰。
2. **海外 Wi-Fi 3D 推屏大幅提帧、告别卡顿（`GoogleWifi3DStreamHost.kt`）**
   - 引入与国内 `Wifi3DStreamHost` 同款的 **30Hz 独立相机插值循环**（`33ms` 步进 + 沿路线速度外推 + 二阶临界阻尼航向 + `moveCamera`），替换原先每 180ms 互相打断的 `animateCamera`。
   - 已走/前方折线改为仅在行驶推进 ≥18m 且非急转弯时更新，消除每 180ms 重传整条折线拖垮 GL 线程的问题。
   - 编码端复用 `streamBmp` / `streamCanvas`，避免每帧新建/销毁 Bitmap 引发 GC 掉帧，推流稳定 ~20fps。
3. **App 端海外导航丝滑移动（`GoogleOverseasNavActivity.kt`）**
   - 改用 **Vsync 60fps `Choreographer`** 驱动小箭头与 3D 相机，结合沿路线速度外推 + 临界阻尼航向，彻底消除此前 200ms 模拟/GPS 节拍间的“减速—前冲”阶梯顿挫感。
   - HUD 文字刷新降频至 200ms，折线分割仅在 `nearIdx` 真正推进且 ≥800ms 时更新，释放主线程与 GPU。
