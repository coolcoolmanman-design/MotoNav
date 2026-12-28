# MotoNav iOS v0.16.2.248 (Draft · 剥离 Watch)

> 基于周末稿 `0.16.2.247` 优化，本次 Draft 已剥离 Apple Watch 端（仅占 1 个 App ID），配套圆屏固件 `musicA.235`。

## 更新内容
1. **设备连接动画全面升级（微雪 1.75 寸 C 型鹅卵石曲面 + 黑夜模式同步）**
   - `ConnectSheetView.swift` 接入 `@Environment(\.colorScheme)`，黑夜模式同步切换深空灰高光卡片、亮白标题、高对比度翠绿状态及暗色棚拍环境光。
   - `ConnectPuckSceneView.swift` 改为单一无缝连续旋转体（Lathe Profile）鹅卵石 CNC 铝合金外壳 + 2.5D 微弧大屏 + 中间值阳极氧化哑光喷砂质感 + CNC 机加工微细缝双侧键（去除黑圈）+ 5 麦克孔 + 底部硅胶塞，演示屏去除具体路名。
2. **修复海外导航「昼夜通透（样式 16）」/「VICE 通透（样式 17）」途中底图丢失**
   - 修复 `MapFeeder.swift` `acceptChunk` 将海外前进换块误判为同位置建筑升级（触发 `protectBaseDuringRoofTransfer` 取消新块并回滚至身后过期旧块）的根因 Bug。
   - 切换或启动海外样式 16/17 时下发 `#mfc,2` 强制清空固件残留国内 M04 帧。
3. **大幅加速海外 3D 建筑出楼（样式 19 立体城市 3D & 样式 16/17，Google / Apple 双源）**
   - `OverseasMvtBuildings.swift` 将 OpenFreeMap 与 VersaTiles 改为并发竞速（谁先返回立刻采用），缩短 Overpass 超时。
   - `MapFeeder.swift` 在 `fetchChunk` 启动瞬间即并行拉取海外 3D 矢量建筑，不再等 2D 底图下载完才开始查楼。
4. **修复国内「原版（样式 0）」提示底图过大无法显示 + 全量 2D 样式复查**
   - `MapStyles.swift` / `AmapSdkRaster.swift` 新增 `encodeOriginalAdaptive` 三级自适应压缩（1200² 轻度众数去噪 → 600² → 400²），彻底根除「高德原版底图过大」报错。
5. **国内外卫星图（样式 10）高清升级**
   - 从原先 `5.0 m/px`（天地图）/ `3.5 m/px`（高德与海外）+ 3×3 预模糊全面升级为 **`2.0 m/px`（800×800）**，去除破坏锐度的预模糊并改用 `SatelliteRaster.encodeAdaptive`（K-Means 16 色 + 轻度众数去噪 + 超体积自适应降档），清晰度提升 3~6 倍。
