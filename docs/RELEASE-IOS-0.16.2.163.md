# MotoNav iOS 0.16.2.163（GPS 定位与车速归零修复）

## 修复内容
1. **修复 iOS 后台/「使用期间」权限下 GPS 被节流成 5s/49m、`speed=-1`**：
   - `LocationService.setPrecise(true)` 先 `stopUpdatingLocation()` 再切换 `kCLLocationAccuracyBestForNavigation` 并开启 `showsBackgroundLocationIndicator = true`；
   - 诊断信息新增 `⚠️精确定位已关` 检测提示。
2. **修复位移推速在 3s 以上间隔时恒返回「无」导致车速为 0**：
   - 有效位移推速窗口从 `3s / 60m` 放宽到 `12s / 100m` 并加入平滑滤波。
3. **修复高德 `mnLocation` 断流导致圆屏车速归零、定位冻结**：
   - 真实导航中手机 GPS 每帧直接刷新车速并下发 `#v`；
   - 高德 `mnLocation` 超过 2.5s 无帧时，自动用手机 GPS（WGS-84 → GCJ-02）无缝接管圆屏定位与朝向。
4. **增加第三层高德坐标位移推速兜底**，确保行驶中不再卡 0。
