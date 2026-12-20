# MotoNav Android v41（高清 Google Maps 实时矢量导航 + 搜索历史 + 5 套实景样式预览图）

> **包名与签名证书（SHA1）与 v36–v40 完全一致，可直接覆盖安装；圆屏固件无需重刷。**

## 本轮 3 项核心升级（彻底解决 v40 实测反馈）
1. **海外导航彻底告别马赛克与卡顿（`GoogleOverseasNavActivity.kt`）**
   - 弃用低分辨率静态 PNG 拉伸方案，改用 **Google Maps JavaScript API v3（硬件加速 WebView，直接复用你在 App 里填的 Google Key，无需编译期写死 Key）**！
   - 高清 Retina 瓦片 + 完整路名/POI/实时路况图层（`TrafficLayer`）+ 60fps 流畅车头朝上旋转（`transform: rotate(-bearing)`）+ 平滑平移与 zoom 18 街道级视角。
   - 已走路线灰化、前方 Google 蓝高亮、蓝底白箭头固定下方居中、底部「全览 / 跟随」一键切换。
   - 未填 Google Key 时自动降级清晰暗黑底图瓦片兜底（免 Key 同样无马赛克）。
2. **海外搜索新增持久化历史记录（`GoogleOverseasPlannerActivity.kt`）**
   - 自动保存最近 20 条搜索/选中的地点（去重、最新置顶）。
   - 打开搜索框即可一键选用「最近搜索」，并支持「清空历史」。
3. **5 套新增 BLE 地图样式替换为高清实景预览图**
   - 将 `theme_{10,14,15,16,17}` 从简单色块矢量替换为独立生成的 320×320 圆屏实景渲染预览 PNG（卫星图航拍、GTA6 迈阿密霓虹日落、矢量 3D 鸟瞰白模、昼夜双景毛玻璃、VICE 霓虹毛玻璃）。
