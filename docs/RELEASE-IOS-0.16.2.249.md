# MotoNav iOS 0.16.2.249 (Draft · 已剥离 Watch)

基于 `0.16.2.248` 修复 **iOS 27.3.1 启动即闪退** 问题。

## 修复内容
1. **修复启动期 SwiftUI 泛型类型元数据栈溢出（`EXC_BAD_ACCESS` on Stack Guard）**
   - 根因：`ContentView.systemTabPage` → `pages()` → `homeTopCard()` 将 5 个 Tab 视图（含 247 扩展后的国内外途经点/收藏顶卡）全部内联进同一层 `some View` 嵌套泛型类型；CI（Xcode 26.2）编译出的深层 Mangled Type 在 iOS 27.3.1 首次启动调用 `TypeDecoder::decodeMangledType` 时递归超 104 层，撞穿 1MB 主线程栈保护页导致秒退。
   - 修复：在 `pages()` 各 Tab 分支及 `homeTopCard()`（国内外顶卡分流处）加入 `AnyView` 类型擦除，将首帧泛型嵌套深度从 104+ 层降至个位数，彻底消除启动栈溢出（各 Tab ID 稳定，不影响页面状态保留）。
2. **保留 `0.16.2.248` 全部升级内容**
   - 新版微雪 1.75 寸 C 型 CNC 鹅卵石连接动画 + 黑夜模式同步；
   - 海外样式 16/17 防底图丢失、3D 建筑并行加速、国内样式 0 自适应、2.0m/px 高清卫星图；
   - 保持剥离 Apple Watch。

## 配套固件
- 沿用 **`musicA.235`** Draft 固件（无需重刷）。
