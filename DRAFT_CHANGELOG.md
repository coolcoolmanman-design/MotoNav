# MotoNav Android v44（语音修复 + 平滑导航主箭头 + 实时路况分段色 + 途经点 + 1200px BLE 底图）

> **包名与签名证书（SHA1）与 v36–v43 完全一致，可直接覆盖安装；已注入 `GOOGLE_MAPS_API_KEY`，圆屏固件无需重刷。**

## 本轮 5 项实测问题全修复
1. **结束导航后语音仍在播报**：`NaviVoice.stopSpeech()` 立即中断 TTS 并清空待播队列，在 `GoogleOverseasGuide.stop()` 与 `NaviBridge.exitNavi()` 中同步调用。
2. **海外语音播报过于频繁**：改为智能两档提示（仅 **300m / 50m**，跳过普通直行，全局 **8 秒冷却**），模拟导航周期同步从 1s 提升至 **200ms (5Hz)**。
3. **海外 App 导航不平滑 / 无主箭头 / 无路况分段色 / 缺附加信息**（`GoogleOverseasNavActivity.kt` + `GoogleOverseas.kt`）：
   - 改为 **60ms 连续平滑插值滑行**（位置与航向双平滑，告别一段一段跳动）。
   - 新增原生 **`Marker` 导航主箭头**（蓝底白箭头 + 呼吸光环，贴地随航向旋转）。
   - 完整解析 Google Routes API v2 **`speedReadingIntervals` 实时路况分段色**（缓行黄 `#FBBC04` / 拥堵红 `#EA4335` 直接叠加在路线折线上），以及 **`tollInfo` 预估过路费** 与 **`warnings`** 提示。
4. **海外规划页新增途经点**：`GoogleOverseasPlannerActivity.kt` 新增 **「+ 途经点」** 按钮与可移除列表（复用搜索历史），通过 `intermediates` 传递给 Google Routes API v2。
5. **BLE 地图锯齿 / 模糊放大修复**：
   - `GoogleCaptureHost.kt` 离屏截图从 `600px` 提升至原生 **`1200×1200`（1:1 像素，零放大锯齿）**。
   - `GoogleOverseas.kt` Static Maps 请求升级为 **`scale=2`（1280×1280 高清像素）** 并改用双线性缩放，大幅提升海外卫星图（`10`）与兜底底图锐度。
