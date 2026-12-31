import Foundation

/// 版本：跟随 App 版本（见 Config.swift）
///
/// 圆屏相关的设置（存在手机里，连上圆屏时发过去）
final class Settings: ObservableObject {
    static let shared = Settings()
    private let ud = UserDefaults.standard

    /// 0.16.2.258：7 款高辨识度核心样式国内海外统一开放，正式恢复 #16 作为国内外「晨昏双景(完整昼夜通透 HUD + 3D 俯视)」
    static let themeOrder = [20, 19, 16, 1, 10, 11, 0]
    static let overseasThemeOrder = [20, 19, 16, 1, 10, 11, 0]
    /// 这些样式下固件不叠路口放大图，App 直接跳过编码/传输，省 BLE 带宽。
    static let crossHiddenThemes: Set<Int> = [20]
    /// 旧版下线/合并样式平滑迁移：5/12/13→20 Beeline，15→19 立体城市3D，16/17/18→16 晨昏双景，14/其余→1 罪恶都市。
    static func migrateTheme(_ raw: Int) -> Int {
        switch raw {
        case 0, 1, 10, 11, 16, 19, 20: return raw
        case 5, 12, 13: return 20
        case 15: return 19
        case 17, 18: return 16
        default: return 1
        }
    }
    static func themeName(_ t: Int) -> String {
        switch t {
        case 20: return "极简线稿 Beeline"
        case 11: return "龙珠雷达"
        case 12: return "大字转向"
        case 13: return "矢量简图"
        case 14: return "GTA6"
        case 15: return "矢量3D鸟瞰"
        case 16: return "晨昏双景"
        case 17: return "VICE 通透"
        case 18: return "晨昏双景"
        case 19: return "立体城市3D"
        case 0: return "原版"; case 2: return "GTA5"; case 3: return "赛博霓虹"; case 4: return "复古纸地图"
        case 5: return "极简黑白"; case 6: return "蓝图"; case 7: return "掌机像素"; case 8: return "雷达"
        case 9: return "寻宝罗盘"; case 10: return "卫星图"; default: return "罪恶都市"
        }
    }
    /// iOS v0.6 风格的一句话说明（和安卓版一样）
    static func themeDesc(_ t: Int) -> String {
        switch t {
        case 20: return "纯黑 OLED 全矢量极简黑白线稿导航：O(L) 极速径向渐隐抗锯齿路网 + 11px 纯白高亮主路线 + 单指无损缩放 + 两档极简/轻增强切换；需 musicA.248+ 固件"
        case 11: return "绿色雷达、路线与目标；不下载底图"
        case 12: return "无底图大字排版：超大转向与距离，晴空蓝日间 / 深蓝琥珀夜间；路口图与车道自动隐藏，不下载底图"
        case 13: return "倾斜矢量简图 + GTA HUD：粉虚线路线、白三角、粉目的地青准星；不下载栅格底图"
        case 14: return "Leonida 色板（青水/深绿园/白路/粉虚线），采集与轮廓同罪恶都市"
        case 15: return "Tilt3D 栅格透视鸟瞰 + 楼块拉伸；浅灰白地 / 导航蓝路线；路口放大图已恢复（musicA.136+ 固定均衡密楼）"
        case 16: return "晨昏双景（原昼夜通透完整回归）：专属 Bahnschrift 巨字/圆角箭头/渐变毛玻璃胶囊/280°倒计光柱 + Tilt3D 斜俯视；国内前台高德 M04 3D 融合鸟瞰，海外自动切自研矢量地面 + 3D 玻璃棱柱；需 musicA.248+ 固件"
        case 17: return "GTA6 VICE 配色 + 昼夜通透布局：粉红导航线、霓虹/夕阳三面光影 3D 建筑；需配套 musicA.248+ 固件"
        case 18: return "晨昏双景（已合并升级至 #16 完整昼夜通透版）"
        case 19: return "全矢量立体城市3D：单遍极速矢量透视路网/水系/公园 + 三面光影 3D 棱柱建筑（国内高德矢量化 / 海外原生 MVT 矢量），单指上下无损缩放（250m–1100m）；需 musicA.248+ 固件"
        case 2: return "深色地面、浅色道路、紫色路线"
        case 3: return "黑底青色道路、品红路线，夜里最酷"
        case 4: return "米黄纸色，白天太阳下最清楚；夜间配色时自动换成霓虹"
        case 5: return "独立黑白道路网和导航路线，不含建筑、绿地、水面和文字"
        case 6: return "深蓝底 + 跟着地图走的网格"
        case 7: return "老掌机的 4 色绿屏，大像素，帧率更高"
        case 8: return "墨绿单色 + 转动的扫描线和距离圈"
        case 9: return "六边形网格、罗盘刻度、目的地菱形脉冲"
        case 10: return "Z=17 近景高清卫星实景（1300m 覆盖、1.625m/px 原采 + 固件边缘锐化插值 + 单指上下缩放 250m–900m，国内外双源兜底）"
        case 0: return "高德/海外纯净无字高清原版底图（1200²/800² 自适应压缩，干净锐利）"
        default: return "全矢量暖沙色街区 + 极速锐利 2D 建筑轮廓 + 抗锯齿粉紫路线（支持单指无损缩放）；需 musicA.248+ 固件"
        }
    }

    // IDs 对齐 BootAnimation.h：17 塞尔达 / 18 GTA VI / 19 申花 / 20 关闭
    static let bootBrands = ["MotoNav 默认", "本田 Honda", "雅马哈 Yamaha", "铃木 Suzuki", "川崎 Kawasaki", "宝马 BMW", "杜卡迪 Ducati", "KTM", "凯旋 Triumph", "哈雷 Harley-Davidson", "阿普利亚 Aprilia", "春风 CFMOTO", "钱江 QJMOTOR", "无极 VOGE", "升仕 ZONTES", "贝纳利 Benelli", "皇家恩菲尔德 Royal Enfield", "塞尔达40周年特别版", "GTA VI", "申花", "关闭开机动画"]
    @Published var bootBrand = UserDefaults.standard.integer(forKey: "boot_brand") {
        didSet { ud.set(bootBrand, forKey: "boot_brand"); syncBootBrand() }
    }
    @Published var bootStatus = "连接圆屏后自动同步"
    func syncBootBrand() {
        bootStatus = "等待圆屏确认（需支持开机动画的固件）"
        BleLink.shared.send("#BOOT,\(bootBrand)")
    }
    func bootReply(_ id: Int) {
        bootStatus = id == bootBrand ? "已保存，下次开机生效" : "保存失败，请重新选择"
    }

    // MARK: 六槽表盘自定义（musicA.17：背景 + 六槽；固件侧需支持 #FC2/#FV 的版本）
    /// 六槽 = 上方 + 左上/右上/下方 + 中央 + 连接态；电量顶栏显隐单独开关（musicA.40）。
    /// payload 约 60 字节（#FC2,…），圆屏收到即整页重绘，秒切。
    static let slotColorNames = ["自动", "白", "金", "青", "绿", "橙", "红", "粉", "灰"]
    static let slotColorValues: [UInt32] = [0, 0xFFFF, 0xFE27, 0x07FF, 0x07E0, 0xFBC3, 0xF800, 0xF81F, 0x8C73]
    /// 左上/右上/下方槽功能：0 速度 1 实时G值 2 胎压 3 天气 4 隐藏（musicA.21 起 G 槽显示实时值，不再是峰值）
    static let slotFuncNames = ["速度", "实时G值", "胎压", "天气", "隐藏"]
    @Published var slotTimeOn = UserDefaults.standard.object(forKey: "slot_time_on") as? Bool ?? true {
        didSet { ud.set(slotTimeOn, forKey: "slot_time_on"); syncFaceCfg() }
    }
    @Published var slotConnOn = UserDefaults.standard.object(forKey: "slot_conn_on") as? Bool ?? true {
        didSet { ud.set(slotConnOn, forKey: "slot_conn_on"); syncFaceCfg() }
    }
    /// musicA.40：电量显隐开关（与连接态并列；#FC2 bit1，固件不再强制恒显）
    @Published var slotBattOn = UserDefaults.standard.object(forKey: "slot_batt_on") as? Bool ?? true {
        didSet { ud.set(slotBattOn, forKey: "slot_batt_on"); syncFaceCfg() }
    }
    @Published var slotVehOn = UserDefaults.standard.object(forKey: "slot_veh_on") as? Bool ?? true {
        didSet { ud.set(slotVehOn, forKey: "slot_veh_on"); syncFaceCfg() }
    }
    @Published var timeColorIdx = UserDefaults.standard.integer(forKey: "slot_time_c") {
        didSet { ud.set(timeColorIdx, forKey: "slot_time_c"); syncFaceCfg() }
    }
    @Published var connColorIdx = UserDefaults.standard.integer(forKey: "slot_conn_c") {
        didSet { ud.set(connColorIdx, forKey: "slot_conn_c"); syncFaceCfg() }
    }
    @Published var vehColorIdx = UserDefaults.standard.integer(forKey: "slot_veh_c") {
        didSet { ud.set(vehColorIdx, forKey: "slot_veh_c"); syncFaceCfg() }
    }
    /// musicA.40：新鲜安装默认速度 / 胎压 / 天气 `{0,2,3}`（对齐固件出厂）；旧全速度三元组一次性迁移
    @Published var slotFuncTL = UserDefaults.standard.object(forKey: "slot_f_tl") as? Int ?? 0 {
        didSet { ud.set(slotFuncTL, forKey: "slot_f_tl"); syncFaceCfg() }
    }
    @Published var slotFuncTR = UserDefaults.standard.object(forKey: "slot_f_tr") as? Int ?? 2 {
        didSet { ud.set(slotFuncTR, forKey: "slot_f_tr"); syncFaceCfg() }
    }
    @Published var slotFuncBT = UserDefaults.standard.object(forKey: "slot_f_bt") as? Int ?? 3 {
        didSet { ud.set(slotFuncBT, forKey: "slot_f_bt"); syncFaceCfg() }
    }
    @Published var slotTLColorIdx = UserDefaults.standard.integer(forKey: "slot_tl_c") {
        didSet { ud.set(slotTLColorIdx, forKey: "slot_tl_c"); syncFaceCfg() }
    }
    @Published var slotTRColorIdx = UserDefaults.standard.integer(forKey: "slot_tr_c") {
        didSet { ud.set(slotTRColorIdx, forKey: "slot_tr_c"); syncFaceCfg() }
    }
    @Published var slotBTColorIdx = UserDefaults.standard.integer(forKey: "slot_bt_c") {
        didSet { ud.set(slotBTColorIdx, forKey: "slot_bt_c"); syncFaceCfg() }
    }
    @Published var battColorIdx = UserDefaults.standard.integer(forKey: "slot_batt_c") {
        didSet { ud.set(battColorIdx, forKey: "slot_batt_c"); syncFaceCfg() }
    }
    @Published var faceCfgStatus = "连接圆屏后自动同步"
    /// musicA.40：bit0←上方=时间；bit1←电量开关；bit2←连接态；bit3←中央≠隐藏
    var faceCfgMask: Int {
        (topFunc == 0 ? 1 : 0)
            | (slotBattOn ? 2 : 0)
            | (slotConnOn ? 4 : 0)
            | (centerFunc != 3 ? 8 : 0)
    }
    /// 下发六槽配置（#FC2）；开关/颜色/功能一改就发（连续调整时圆屏按最后一条生效，秒切）
    func syncFaceCfg() {
        faceCfgStatus = "等待圆屏确认（需支持六槽表盘固件）"
        let v = Self.slotColorValues
        let tc = v[min(timeColorIdx, v.count - 1)]
        let bc = v[min(battColorIdx, v.count - 1)]
        let cc = v[min(connColorIdx, v.count - 1)]
        let c0 = v[min(slotTLColorIdx, v.count - 1)]
        let c1 = v[min(slotTRColorIdx, v.count - 1)]
        let c2 = v[min(slotBTColorIdx, v.count - 1)]
        let cv = v[min(vehColorIdx, v.count - 1)]
        BleLink.shared.send("#FC2,\(tc),\(bc),\(cc),\(faceCfgMask),\(slotFuncTL),\(slotFuncTR),\(slotFuncBT),\(c0),\(c1),\(c2),\(cv)")
    }
    /// 圆屏回执 FC2,<tc>,<bc>,<cc>,<mk>,<f0>,<f1>,<f2>,<c0>,<c1>,<c2>,<cv>（首字段 -1 = 保存失败）
    func faceCfg2Reply(_ parts: [String]) {
        guard parts.count >= 13, let tc = Int(parts[1]), tc >= 0 else {
            faceCfgStatus = "保存失败，请重试"; return
        }
        faceCfgStatus = "已应用，立即生效"
    }
    // MARK: 六槽改造（musicA.40：#FC3；上方 时间/隐藏；中央 动画/时间/全屏指针/隐藏）
    /// 上方槽：0 时间（绑定顶栏小日期+大时钟）/ 5 隐藏。协议保留 1..4 兼容旧固件，App 不再露出。
    static let topFuncNames = ["时间", "隐藏"]
    static let topFuncValues = [0, 5]
    static let centerFuncNames = ["动画", "时间", "全屏指针表盘", "隐藏"]
    // fix4：中央槽=时间 只用 0..5（6 款数字）；全屏指针表盘 用 6..8（3 款指针）。
    static let clockStyleNames = ["立体银白大数字", "荧光七段", "线框纵向", "LED 点阵",
                                  "斜体粗体 + 蓝线", "潮流纵向双色",
                                  "石英三针", "运动三针", "罗马时标"]
    /// fix4：新固件的 FC3 回执带 schema=2；收到后按新语义做一次样式重置（只做一次）。
    static let clockSchemaKey = "clock_schema2_migrated"
    // musicA.58：C Infograph（烘焙四弧底图 + 固件叠针/数据）
    static let fullFaceModes = ["A 纯净", "B 外环", "C Infograph"]
    @Published var topFunc = UserDefaults.standard.integer(forKey: "fc3_top") {
        didSet { ud.set(topFunc, forKey: "fc3_top"); syncFaceCfg(); syncSlotModes() }
    }
    @Published var centerFunc = UserDefaults.standard.integer(forKey: "fc3_ctr") {
        didSet {
            ud.set(centerFunc, forKey: "fc3_ctr")
            // FO-203：切出全屏指针（含 Infograph）须清烘焙底图，禁止残影叠动画/时间
            if oldValue == 2 && centerFunc != 2 {
                BackgroundBridge.shared.clearInfographBaseIfActive()
            }
            syncFaceCfg(); syncSlotModes()
        }
    }
    @Published var clockStyle = UserDefaults.standard.integer(forKey: "fc3_sty") {
        didSet { ud.set(clockStyle, forKey: "fc3_sty"); syncSlotModes() }
    }
    @Published var fullFaceAB = UserDefaults.standard.integer(forKey: "fc3_ab") {
        didSet {
            ud.set(fullFaceAB, forKey: "fc3_ab")
            if fullFaceAB == 2 {
                BackgroundBridge.shared.applyInfographBase(push: true)
            } else if oldValue == 2 {
                // 离开 C Infograph（改 A/B）同样清底图
                BackgroundBridge.shared.clearInfographBaseIfActive()
            }
            syncSlotModes()
        }
    }
    @Published var slotModesStatus = "连接圆屏后自动同步"
    func syncSlotModes() {
        slotModesStatus = "等待圆屏确认（需支持六槽改造固件）"
        BleLink.shared.send("#FC3,\(topFunc),\(centerFunc),\(clockStyle),\(fullFaceAB)")
    }
    /// 圆屏回执 FC3,<top>,<center>,<style>,<ab>（首字段 -1 = 保存失败）
    func slotModesReply(_ parts: [String]) {
        guard parts.count >= 5, let t = Int(parts[1]), t >= 0 else {
            slotModesStatus = "保存失败，请重试"; return
        }
        // fix4：仅当固件回报 schema=2（新语义）且本 App 尚未迁移过，做一次性重置。
        // 旧 st 5 是「石英三针」小盘、6..8 是其它盘；新语义 5 是数字、6..8 才是盘。
        if parts.count >= 6, parts[5] == "2", !ud.bool(forKey: Settings.clockSchemaKey) {
            ud.set(true, forKey: Settings.clockSchemaKey)
            let old = clockStyle
            if centerFunc == 2 {
                clockStyle = (old >= 5 && old <= 8) ? min(8, max(6, old + 1)) : 6
            } else if old > 5 {
                clockStyle = 0
            }
            if clockStyle != old {
                ud.set(clockStyle, forKey: "fc3_sty")
                slotModesStatus = "已按新版表盘语义重置样式（\(old) → \(clockStyle)）"
                syncFaceCfg()
                return
            }
        }
        slotModesStatus = "已应用，立即生效"
    }

    // MARK: 动态背景（musicA.40：辉光类始终深色；FO-220 起 6/7 夜/昼像素城；musicA.90：8 申花体育场）
    static let dynBgNames = ["现有静态", "呼吸金纹", "流动极光", "星尘粒子", "斜向光扫", "同心涟漪", "像素夜景", "像素白天", "申花体育场"]
    static let dynBgSpeedNames = ["慢 ×1.0", "标准 ×1.8", "快 ×2.6"]
    static let dynBgSpeedValues = [10, 18, 26]
    @Published var dynBgOn = UserDefaults.standard.object(forKey: "bg_on") as? Bool ?? true {
        didSet { ud.set(dynBgOn, forKey: "bg_on"); syncDynBg() }
    }
    @Published var dynBgStyle = UserDefaults.standard.object(forKey: "bg_sty") as? Int ?? 2 {
        didSet { ud.set(dynBgStyle, forKey: "bg_sty"); syncDynBg() }
    }
    @Published var dynBgSpeedIdx = UserDefaults.standard.object(forKey: "bg_spd_idx") as? Int ?? 1 {
        didSet { ud.set(dynBgSpeedIdx, forKey: "bg_spd_idx"); syncDynBg() }
    }
    /// 保留字段兼容旧 NVS；musicA.40 起 UI 已删除，下发恒为 0（固件侧始终夜色）
    @Published var dynBgAuto = false
    @Published var dynBgStatus = "连接圆屏后自动同步"
    func syncDynBg() {
        let i = min(max(dynBgSpeedIdx, 0), Self.dynBgSpeedValues.count - 1)
        dynBgStatus = "等待圆屏确认（需支持动态背景固件）"
        BleLink.shared.send("#BG,\(dynBgOn ? 1 : 0),\(dynBgStyle),\(Self.dynBgSpeedValues[i]),0")
    }
    /// 圆屏回执 BG,<on>,<style>,<speed>,<auto>（首字段 -1 = 保存失败）
    func dynBgReply(_ parts: [String]) {
        guard parts.count >= 5, let on = Int(parts[1]), on >= 0 else {
            dynBgStatus = "保存失败，请重试"; return
        }
        dynBgStatus = "已应用，立即生效"
    }

    // MARK: 中央动画载具（musicA.17/46/52/80：#FV；0 塞尔达 1 像素摩托 2 自行车(隐藏) 3 GTA VI 4 组合 5 申花）
    // 稳定 id 对齐固件；UI 用 vehBrandChoices 隐藏「小人×自行车」。
    static let vehBrands = ["塞尔达×摩托", "像素小人×摩托", "小人×自行车", "GTA VI", "组合", "申花"]
    /// 可选样式（去掉 index 2 小人自行车；资源/固件 draw 可留）
    static let vehBrandChoices: [(id: Int, title: String)] = [
        (0, "塞尔达×摩托"), (1, "像素小人×摩托"), (3, "GTA VI"), (4, "组合"), (5, "申花")
    ]
    @Published var vehId = UserDefaults.standard.integer(forKey: "veh_id") {
        didSet { ud.set(vehId, forKey: "veh_id"); syncVehicle() }
    }
    @Published var vehStatus = "连接圆屏后自动同步"
    func syncVehicle() {
        vehStatus = "等待圆屏确认（需支持载具切换固件）"
        BleLink.shared.send("#FV,\(vehId)")
    }
    func vehReply(_ id: Int) {
        vehStatus = id == vehId ? "已应用，立即生效" : "保存失败，请重新选择"
    }

    // MARK: 电量管理（musicA.50：#LP / #LPA / #PBO）
    private var suppressLpEcho = false
    @Published var lowPowerOn = UserDefaults.standard.bool(forKey: "lp_on") {
        didSet {
            ud.set(lowPowerOn, forKey: "lp_on")
            if !suppressLpEcho { syncLowPower() }
        }
    }
    @Published var lowPowerAuto = UserDefaults.standard.object(forKey: "lp_auto") as? Bool ?? true {
        didSet {
            ud.set(lowPowerAuto, forKey: "lp_auto")
            if !suppressLpEcho { syncLowPowerAuto() }
        }
    }
    @Published var pwrBatOffAllow = UserDefaults.standard.bool(forKey: "pwr_bat_off") {
        didSet {
            ud.set(pwrBatOffAllow, forKey: "pwr_bat_off")
            if !suppressLpEcho { syncPwrBatOff() }
        }
    }
    @Published var lowPowerStatus = "连接圆屏后自动同步"
    @Published var pwrBatOffStatus = "连接圆屏后自动同步"
    /// musicA.106：未插电闲置 5 分钟自动关机总开关，圆屏存 NVS，默认开
    @Published var idleAutoOff = UserDefaults.standard.object(forKey: "idle_off") as? Bool ?? true {
        didSet {
            ud.set(idleAutoOff, forKey: "idle_off")
            if !suppressLpEcho { syncIdleAutoOff() }
        }
    }
    @Published var idleAutoOffStatus = "连接圆屏后自动同步"
    func syncLowPower() {
        lowPowerStatus = "等待圆屏确认"
        BleLink.shared.send("#LP,\(lowPowerOn ? 1 : 0)")
    }
    func syncLowPowerAuto() {
        BleLink.shared.send("#LPA,\(lowPowerAuto ? 1 : 0)")
    }
    func syncPwrBatOff() {
        pwrBatOffStatus = "等待圆屏确认"
        BleLink.shared.send("#PBO,\(pwrBatOffAllow ? 1 : 0)")
    }
    func syncIdleAutoOff() {
        idleAutoOffStatus = "等待圆屏确认"
        BleLink.shared.send("#IDLEOFF,\(idleAutoOff ? 1 : 0)")
    }
    func lowPowerReply(_ on: Int) {
        if on < 0 { lowPowerStatus = "保存失败，请重试"; return }
        let want = on != 0
        if lowPowerOn != want {
            suppressLpEcho = true
            lowPowerOn = want
            suppressLpEcho = false
        }
        lowPowerStatus = "已应用，立即生效"
    }
    func lowPowerAutoReply(_ on: Int) {
        if on < 0 { return }
        let want = on != 0
        if lowPowerAuto != want {
            suppressLpEcho = true
            lowPowerAuto = want
            suppressLpEcho = false
        }
    }
    func pwrBatOffReply(_ on: Int) {
        if on < 0 { pwrBatOffStatus = "保存失败，请重试"; return }
        let want = on != 0
        if pwrBatOffAllow != want {
            suppressLpEcho = true
            pwrBatOffAllow = want
            suppressLpEcho = false
        }
        pwrBatOffStatus = "已应用，立即生效"
    }
    func idleAutoOffReply(_ on: Int) {
        if on < 0 { idleAutoOffStatus = "保存失败，请重试"; return }
        let want = on != 0
        if idleAutoOff != want {
            suppressLpEcho = true
            idleAutoOff = want
            suppressLpEcho = false
        }
        idleAutoOffStatus = "已应用，立即生效"
    }

    // MARK: 音乐封面旋转（v7.12.10 起；圆屏侧需支持 #RC 的固件）
    @Published var coverSpin = UserDefaults.standard.object(forKey: "cover_spin") as? Bool ?? true {
        didSet { ud.set(coverSpin, forKey: "cover_spin"); syncCoverSpin() }
    }
    @Published var coverSpinStatus = "连接圆屏后自动同步"
    func syncCoverSpin() {
        coverSpinStatus = "等待圆屏确认（需支持封面旋转固件）"
        BleLink.shared.send("#RC,\(coverSpin ? 1 : 0)")
    }
    func coverSpinReply(_ on: Int) {
        coverSpinStatus = on == (coverSpin ? 1 : 0) ? "已应用，立即生效" : "保存失败，请重试"
    }

    // MARK: 音乐样式（0.16.2.251 / musicA.237 精简整合为 4 套旗舰风格：0 经典黑胶 / 1 悬浮唱片 / 2 封面流 / 3 沉浸歌词）
    static let musicStyleNames = ["经典黑胶（Hi-Fi 唱针）", "悬浮唱片", "封面流 Cover Flow", "沉浸歌词"]
    @Published var musicStyle: Int = {
        let raw = UserDefaults.standard.integer(forKey: "music_style")
        switch raw {
        case 0...3: return raw
        case 6: return 0   // 旧「黑胶唱片」→ 新「经典黑胶」
        case 7: return 2   // 旧「封面流」→ 新「封面流」
        default: return 0
        }
    }() {
        didSet { ud.set(musicStyle, forKey: "music_style"); syncMusicStyle() }
    }
    @Published var musicStyleStatus = "连接圆屏后自动同步"
    func syncMusicStyle() {
        let id = min(max(musicStyle, 0), Self.musicStyleNames.count - 1)
        musicStyleStatus = "等待圆屏确认（需支持音乐样式固件）"
        BleLink.shared.send("#MS,\(id)")
        if id == 2 { CoverQueueBridge.shared.resend() }   // 切到封面流先补一份队列
    }
    /// 圆屏回执 MS,<id>（-1 = 保存失败）
    func musicStyleReply(_ id: Int) {
        musicStyleStatus = id == musicStyle ? "已应用，立即生效" : "保存失败，请重新选择"
    }

    // MARK: 音乐封面风格化背景（0.16.2.251 / musicA.237：4 档全新高辨识度背景，4 套播放风格 100% 共用生效）
    static let musicBgNames = ["纯净深黑", "氛围流光（推荐）", "封面柔焦", "复古双色"]
    @Published var musicBgMode: Int = {
        let saved = UserDefaults.standard.object(forKey: "music_bg_mode") as? Int
        return min(max(saved ?? 1, 0), 3)
    }() {
        didSet { ud.set(musicBgMode, forKey: "music_bg_mode"); syncMusicBg() }
    }
    @Published var musicBgStatus = "连接圆屏后自动同步"
    func syncMusicBg() {
        let m = min(max(musicBgMode, 0), Self.musicBgNames.count - 1)
        musicBgStatus = "等待圆屏确认（需支持封面风格化背景固件）"
        BleLink.shared.send("#MBG,\(m)")
    }
    /// 圆屏回执 MBG,<mode>（-1 = 保存失败）
    func musicBgReply(_ m: Int) {
        musicBgStatus = m == musicBgMode ? "已应用，立即生效" : "保存失败，请重新选择"
    }

    /// 0.16.2.253 / musicA.242：Beeline 极简线稿导航两档切换（false=模式 A 纯净极简 / true=模式 B 路名读秒轻增强）
    private var suppressBeeEcho = false
    @Published var beelineEnhanced: Bool = UserDefaults.standard.bool(forKey: "beeline_enhanced") {
        didSet {
            ud.set(beelineEnhanced, forKey: "beeline_enhanced")
            if !suppressBeeEcho { syncBeelineMode() }
        }
    }
    func syncBeelineMode() {
        BleLink.shared.send("#BEE,\(beelineEnhanced ? 1 : 0)")
    }
    func beelineReply(_ mode: Int) {
        let enhanced = (mode != 0)
        if beelineEnhanced != enhanced {
            suppressBeeEcho = true
            beelineEnhanced = enhanced
            suppressBeeEcho = false
        }
    }

    @Published var theme: Int {
        didSet {
            // 海外导航临时切样式时 didSet 被抑制，命令/复位由 applyOverseasDisplayTheme 统一补发。
            guard !suppressThemeSync else { return }
            ud.set(theme, forKey: "map_theme")
            BleLink.shared.send(MapStyleTransfer.command(theme))
            if theme == 20 { syncBeelineMode() }
            let want3D = (theme == 15 || theme == 16 || theme == 17 || theme == 19)
            BleLink.shared.send(want3D ? "#3D,1" : "#3D,0")
            syncBuildingContinuity()
            // 卫星图和普通地图的数据不一样：切换时重新下载
            if oldValue != theme {
                MapSampleReport.shared.failIfWaiting("风格已切换，请重新生成对照图。")
                MapFeeder.shared.resetChunk()
            }
        }
    }
    /// 0.16.2.257：海外已全面支持 18「晨昏双景」（自研 3D 矢量棱柱 + 全矢量地面），无需再强制回退。
    static let overseasFallbackTheme = 19
    private var themeBeforeOverseas: Int?
    private var suppressThemeSync = false
    /// 区域切换时同步样式与固件管线（国内 18 走 M04 发 #3D,0；海外 18 走自研 3D 发 #3D,1）
    private func applyOverseasDisplayTheme() {
        if !overseasNav, let orig = themeBeforeOverseas {
            suppressThemeSync = true
            theme = orig
            themeBeforeOverseas = nil
            suppressThemeSync = false
        }
        BleLink.shared.send(MapStyleTransfer.command(theme))
        if theme == 20 { syncBeelineMode() }
        let want3D = (theme == 15 || theme == 16 || theme == 17 || theme == 19)
        BleLink.shared.send(want3D ? "#3D,1" : "#3D,0")
        syncBuildingContinuity()
        MapFeeder.shared.resetChunk()
    }
    // iOS v0.2 小地图
    @Published var mapOn: Bool {
        didSet {
            ud.set(mapOn, forKey: "map_on")
            BleLink.shared.send(mapOn ? "#m,1" : "#m,0")
            MapFeeder.shared.resetChunk()
            if mapOn { MapFeeder.shared.resendAll() }
        }
    }
    @Published var buildings: Bool = MapDefaults.buildings() {
        didSet { ud.set(buildings, forKey: "map_buildings"); MapFeeder.shared.resetChunk() }
    }
    /// 0.16.2.137：让高德直接渲染带透视的 3D 鸟瞰底图（P3D，bulk type 13），
    /// 固件只做「每行查表 + 横向拷贝」，不再逐像素挤楼块。只在样式 15/16 + 高德源下生效；
    /// 默认关：一帧几十 KB，会占住蓝牙队列，只有真用 3D 样式时才值得开。
    @Published var persp3D: Bool = false {   // P3D removed
        didSet {
            ud.set(persp3D, forKey: "map_persp3d")
                 // 与瓦片（#m）独立
        }
    }
    /// 地图来源：3 高德（默认）/ 1 天地图 vec_w；其它值启动时归一到高德。
    @Published private(set) var mapSource: Int { didSet { ud.set(mapSource, forKey: "map_src"); MapFeeder.shared.resetChunk() } }
    func setMapSource(_ src: Int) {
        let next = (src == MapFeeder.SRC_TDT) ? MapFeeder.SRC_TDT : MapFeeder.SRC_AMAP
        guard next != mapSource else { return }
        mapSource = next
        syncBuildingContinuity()
    }
    /// 走过的路线：1 变灰，2 擦除
    @Published var trail: Int { didSet { ud.set(trail, forKey: "map_trail"); BleLink.shared.send("#r,\(trail)") } }
    /// 清爽模式：小地图保留，去掉红绿灯、电子眼、安全提示、测速牌和行程信息
    @Published var clean: Bool { didSet { ud.set(clean, forKey: "clean_mode"); BleLink.shared.send(clean ? "#w,1" : "#w,0") } }
    /// musicA.80：等红灯微远推（固件 #RZ；默认关；仅导航/巡航会话）
    @Published var redlightZoom: Bool {
        didSet { ud.set(redlightZoom, forKey: "rl_zoom"); BleLink.shared.send(redlightZoom ? "#RZ,1" : "#RZ,0") }
    }
    /// 圆屏方向（度，0~359，顺时针）。iOS v0.5 起 360° 可调：发 "#R,最接近的90°档,角度"，
    /// 固件 v7.10.1 起解析第二项精确角度；旧固件只认第一项，转到最接近的 90°
    @Published var rotationDeg: Int { didSet { ud.set(rotationDeg, forKey: "screen_rot_deg"); sendRotation() } }
    var rotationMsg: String {
        let d = ((rotationDeg % 360) + 360) % 360
        return "#R,\(((d + 45) / 90) & 3),\(d)"
    }
    /// FO-260：圆屏根据板载 IMU 重力吸附四分向朝正；开时忽略手动圆盘，手动 #R 会关自适应。
    @Published var autoRotate: Bool = UserDefaults.standard.object(forKey: "auto_rotate") as? Bool ?? false {
        didSet { ud.set(autoRotate, forKey: "auto_rotate"); BleLink.shared.send("#AR,\(autoRotate ? 1 : 0)") }
    }
    private var rotTimer: Timer?
    private var rotLastSent = Date.distantPast
    /// 转圆盘时最多每 0.15 秒发一次（圆屏跟着手指实时转，又不会每一度都发），停下时补发最后的角度
    private func sendRotation() {
        rotTimer?.invalidate()
        let wait = 0.15 - Date().timeIntervalSince(rotLastSent)
        if wait <= 0 {
            rotLastSent = Date()
            BleLink.shared.send(rotationMsg)
            return
        }
        rotTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.rotLastSent = Date()
            BleLink.shared.send(self.rotationMsg)
        }
    }
    /// 手动亮度（关掉“亮度自动”时用）
    @Published var brightness: Double { didSet { ud.set(brightness, forKey: "bright"); if !brightAuto { sendBrightness() } } }
    /// iOS v0.4 亮度跟着昼夜自动（和安卓版一样：日出后用白天亮度，日落后用夜间亮度）
    @Published var brightAuto: Bool { didSet { ud.set(brightAuto, forKey: "bright_auto"); sendBrightness() } }
    @Published var brightDay: Double { didSet { ud.set(brightDay, forKey: "bright_day"); if brightAuto { sendBrightness() } } }
    @Published var brightNight: Double { didSet { ud.set(brightNight, forKey: "bright_night"); if brightAuto { sendBrightness() } } }
    @Published var brightDesc = ""
    /// 夜间配色：0 自动（按当地日出日落切换），1 一直白天，2 一直夜间（iOS v0.3 起；原来只有开 / 关）
    @Published var nightMode: Int { didSet { ud.set(nightMode, forKey: "night_mode"); applyDayNight(force: true) } }
    @Published var nightDesc = ""                   // 例如“日出 06:12，日落 18:40”
    /// 现在用不用夜间配色（按上面的设置算出来的）；手机上的导航地图、选路线地图也跟着它切换白天 / 夜间样式
    @Published private(set) var paletteNight = false
    /// 规划路线时不走高速（摩托车默认打开）
    @Published var avoidHighway: Bool { didSet { ud.set(avoidHighway, forKey: "avoid_hw") } }
    /// 0.16.2.214：不走收费路（海外 Apple tollPreference = .avoid / Google avoidTolls）
    @Published var avoidTolls: Bool { didSet { ud.set(avoidTolls, forKey: "avoid_tolls") } }
    /// 0.16.2.214：海外 Google 源优先使用摩托车模式（TWO_WHEELER；不支持的国家自动回退 DRIVE）
    @Published var overseasTwoWheeler: Bool { didSet { ud.set(overseasTwoWheeler, forKey: "overseas_two_wheeler") } }
    @Published var curve: Bool { didSet { ud.set(curve, forKey: "map_curve"); BleLink.shared.send(curve ? "#Q,1" : "#Q,0") } }
    @Published var duck: Bool { didSet { ud.set(duck, forKey: "voice_duck") } }
    /// iOS v0.6 导航播报静音（导航画面上的按钮，下次还记得）
    @Published var musicHID: Bool = UserDefaults.standard.object(forKey: "music_hid") as? Bool ?? true {
        didSet {
            ud.set(musicHID, forKey: "music_hid")
            MusicBridge.shared.syncMode()
            MusicBridge.shared.refresh(force: true)
        }
    }
    /// Optional synced lyrics. Disabled on a fresh install and after upgrading existing installs.
    @Published var musicLyrics: Bool = UserDefaults.standard.bool(forKey: "music_lyrics") {
        didSet {
            ud.set(musicLyrics, forKey: "music_lyrics")
            MusicBridge.shared.syncLyrics(force: true)
            MusicBridge.shared.refresh(force: true)
        }
    }
    @Published var progressRing = UserDefaults.standard.object(forKey: "trip_prog") as? Bool ?? true {
        didSet { ud.set(progressRing,forKey:"trip_prog"); BleLink.shared.send(progressRing ? "#M1" : "#M0") }
    }
    /// musicA.25：待机屏保（静置 60 秒后的眼睛动画）总开关，圆屏会存 NVS，默认开
    @Published var saverOn = UserDefaults.standard.object(forKey: "saver_on") as? Bool ?? true {
        didSet { ud.set(saverOn, forKey: "saver_on"); BleLink.shared.send(saverOn ? "#SV,1" : "#SV,0") }
    }
    /// musicA.182：屏保样式 0=机器人表情 1=赛博鱼缸（圆屏存 NVS "saverStyle"，默认表情）
    @Published var saverStyle = UserDefaults.standard.object(forKey: "saver_style") as? Int ?? 0 {
        didSet { ud.set(saverStyle, forKey: "saver_style"); BleLink.shared.send("#SVS,\(saverStyle)") }
    }
    // musicA.26 路口放大图：导航时高德推到手机的路口图，按昼夜配色处理后发到圆屏浮窗显示
    @Published var crossOn = UserDefaults.standard.object(forKey: "cross_on") as? Bool ?? true {
        didSet {
            ud.set(crossOn, forKey: "cross_on")
            BleLink.shared.send(crossOn ? "#CX,1" : "#CX,0")
            if crossOn { NaviBridge.shared.repushCross() }
        }
    }
    @Published var leadMs = UserDefaults.standard.object(forKey: "lead_ms") as? Int ?? 300 {
        didSet { ud.set(leadMs,forKey:"lead_ms"); BleLink.shared.send("#L\(leadMs)") }
    }
    @Published var voiceMuted: Bool { didSet { ud.set(voiceMuted, forKey: "nav_muted") } }

    // Key 设置：用户在 App 里填自己的 key，只存在这台手机上。iOS v0.7 起代码里不再内置任何 key，没填时打开 App 会提醒
    /// 高德 key（iOS 平台，绑定这个 App 的 Bundle ID）：填好后 applyAmapKey() 马上交给高德
    @Published var amapKey: String { didSet { ud.set(amapKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "key_amap") } }
    var amapKeyInUse: String { amapKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// 天地图 key（地图来源「天地图」vec_w / 样式 10「卫星图」img_w；Key 设置填写，只存本机）
    @Published var tdtKey: String { didSet { ud.set(tdtKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "key_tdt") } }
    var tdtKeyInUse: String { tdtKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// 高德 key 必填；仅当主动把普通底图来源切到「天地图」时才需要天地图 key（卫星图现已内置免 Key 高德卫星自动兜底）。
    var keysMissing: Bool {
        amapKeyInUse.isEmpty || (mapSource == MapFeeder.SRC_TDT && tdtKeyInUse.isEmpty)
    }
    /// 0.16.2.221：已移除腾讯位置服务 Key 与腾讯电摩引擎（个人 Key 无红绿灯读秒权限），国内统一纯高德单引擎

    /// 0.16.2.209（方向 B）：外部红绿灯读秒接收（局域网 UDP 19876 广播 + 可选 HTTP JSON 轮询）
    @Published var extLightEnabled: Bool {
        didSet {
            ud.set(extLightEnabled, forKey: "ext_light_on")
            ExternalLightReceiver.shared.applySettings()
        }
    }
    /// 0.16.2.266 一键联动：开始导航时自动拉起桥接版高德带同一目的地。
    /// 默认开，但仅在「接收外部读秒」也开时才真正拉起（没装桥接高德的用户零打扰）。
    @Published var autoLaunchAmap = UserDefaults.standard.object(forKey: "auto_launch_amap") as? Bool ?? true {
        didSet { ud.set(autoLaunchAmap, forKey: "auto_launch_amap") }
    }
    @Published var extLightUrl: String {
        didSet {
            ud.set(extLightUrl.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "ext_light_url")
            ExternalLightReceiver.shared.applySettings()
        }
    }
    var extLightUrlInUse: String { extLightUrl.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: - 国外导航（0.16.2.182 新增；国内高德/天地图链路完全不动）
    /// 导航区域：false = 国内（高德/天地图，原逻辑），true = 国外（Apple/Google 成对切换）。
    @Published var overseasNav: Bool {
        didSet {
            ud.set(overseasNav, forKey: "overseas_nav")
            applyOverseasDisplayTheme()             // 海外态临时切 raster 样式，切回国内恢复原样式
            MapFeeder.shared.resetForRegionSwitch()
        }
    }
    /// 国外数据源成对选择：0 Apple（MKDirections + MKMapSnapshotter）/ 1 Google（Routes API + Static Maps）。
    @Published private(set) var overseasProviderRaw: Int {
        didSet { ud.set(overseasProviderRaw, forKey: "overseas_provider"); MapFeeder.shared.resetChunk() }
    }
    var overseasProvider: OverseasProvider { OverseasProvider(rawValue: overseasProviderRaw) ?? .apple }
    func setOverseasProvider(_ p: OverseasProvider) { if p.rawValue != overseasProviderRaw { overseasProviderRaw = p.rawValue } }
    /// Google Maps API Key（Routes API 算路 + Static Maps 底图；只存本机）。
    @Published var googleKey: String { didSet { ud.set(googleKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "key_google") } }
    var googleKeyInUse: String { googleKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: 外观 + 折叠屏适配（FO-204：自动 / 手动白 / 手动黑）
    /// 外观：0 自动（跟随系统白夜），1 手动白，2 手动黑
    @Published var appearance: Int { didSet { ud.set(appearance, forKey: "appearance") } }
    var appearanceMode: AppearanceMode { AppearanceMode(rawValue: appearance) ?? .system }
    /// 导航条摆位：0 自动（折叠屏外屏→右侧竖栏，其余→底部），1 固定底部，2 固定右侧
    @Published var tabPlacement: Int { didSet { ud.set(tabPlacement, forKey: "tab_placement") } }

    /// 把高德 key 交给高德：搜索服务换成新 key 重建，导航用的 key 也一起换
    func applyAmapKey() {
        AMapServices.shared().apiKey = amapKeyInUse
        SearchService.shared.rebuildAPI()
        NaviBridge.shared.rebuildManager()
        MapFeeder.shared.resetChunk()
    }
    /// 界面上显示用：只露出头尾几位
    static func mask(_ k: String) -> String {
        if k.isEmpty { return "没填" }
        if k.count <= 10 { return "已填" }
        return "已填 \(k.prefix(4))…\(k.suffix(4))"
    }

    private init() {
        amapKey = ud.string(forKey: "key_amap") ?? ""
        tdtKey = ud.string(forKey: "key_tdt") ?? ""
        extLightEnabled = ud.bool(forKey: "ext_light_on")
        extLightUrl = ud.string(forKey: "ext_light_url") ?? ""
        overseasNav = ud.bool(forKey: "overseas_nav")
        overseasProviderRaw = OverseasProvider(rawValue: ud.integer(forKey: "overseas_provider"))?.rawValue ?? OverseasProvider.apple.rawValue
        googleKey = ud.string(forKey: "key_google") ?? ""
        let savedTheme = ud.object(forKey: "map_theme") != nil ? Self.migrateTheme(ud.integer(forKey: "map_theme")) : 1
        theme = savedTheme
        ud.set(savedTheme, forKey: "map_theme")
        rotationDeg = ud.object(forKey: "screen_rot_deg") as? Int
            ?? ((ud.object(forKey: "screen_rot") as? Int ?? 0) & 3) * 90   // 老版本只存了 0~3 档
        autoRotate = ud.bool(forKey: "auto_rotate")                // musicA.110 / FO-260
        brightness = ud.object(forKey: "bright") as? Double ?? 200
        brightAuto = ud.object(forKey: "bright_auto") as? Bool ?? true
        brightDay = ud.object(forKey: "bright_day") as? Double ?? 255
        brightNight = ud.object(forKey: "bright_night") as? Double ?? 70
        if let m = ud.object(forKey: "night_mode") as? Int { nightMode = m }
        else { nightMode = ud.bool(forKey: "night") ? 2 : 0 }       // 老版本的“夜间配色”开关：开 = 一直夜间
        avoidHighway = ud.object(forKey: "avoid_hw") as? Bool ?? true
        avoidTolls = ud.bool(forKey: "avoid_tolls")
        overseasTwoWheeler = ud.bool(forKey: "overseas_two_wheeler")
        curve = ud.bool(forKey: "map_curve")
        duck = ud.object(forKey: "voice_duck") as? Bool ?? true
        voiceMuted = ud.bool(forKey: "nav_muted")
        mapOn = ud.object(forKey: "map_on") as? Bool ?? true
        mapSource = MapDefaults.source(ud)
        trail = ud.object(forKey: "map_trail") as? Int ?? 1
        clean = ud.bool(forKey: "clean_mode")
        redlightZoom = ud.bool(forKey: "rl_zoom")                   // musicA.80：默认关
        ud.removeObject(forKey: "t3d_quality")                      // musicA.136：取消画质三档 UI
        appearance = ud.object(forKey: "appearance") as? Int ?? 0   // 自动白夜：默认跟随系统
        tabPlacement = ud.object(forKey: "tab_placement") as? Int ?? 0
        // musicA.40：上方槽只保留时间/隐藏；旧 1..4 回落为时间
        if topFunc != 0 && topFunc != 5 { topFunc = 0 }
        if centerFunc < 0 || centerFunc > 3 { centerFunc = 0 }
        // musicA.46：开机品牌插入 GTA VI(=18)，旧「关闭」(=18) 迁到 19（写 UD，避免 didSet 误同步）
        if !ud.bool(forKey: "boot_brand_gta6_v46") {
            if ud.integer(forKey: "boot_brand") == 18 { ud.set(19, forKey: "boot_brand") }
            ud.set(true, forKey: "boot_brand_gta6_v46")
        }
        // musicA.80：开机品牌插入申花(=19)，旧「关闭」(=19) 迁到 20
        if !ud.bool(forKey: "boot_brand_shenhua_v80") {
            if ud.integer(forKey: "boot_brand") == 19 { ud.set(20, forKey: "boot_brand") }
            ud.set(true, forKey: "boot_brand_shenhua_v80")
        }
        let bb = ud.integer(forKey: "boot_brand")
        if bb != bootBrand { bootBrand = bb }
        if bootBrand < 0 || bootBrand >= Settings.bootBrands.count {
            ud.set(0, forKey: "boot_brand"); bootBrand = 0
        }
        if vehId < 0 || vehId >= Settings.vehBrands.count {
            ud.set(0, forKey: "veh_id"); vehId = 0
        }
        // musicA.52：下拉不再提供「小人×自行车」；旧值 2 迁回塞尔达
        if !ud.bool(forKey: "veh_hide_bike_v52") {
            if vehId == 2 { ud.set(0, forKey: "veh_id"); vehId = 0 }
            ud.set(true, forKey: "veh_hide_bike_v52")
        }
        // 一次性：旧默认三槽全速度 → 速度/胎压/天气
        if !ud.bool(forKey: "slot_f_defaults_v40") {
            let tl = ud.object(forKey: "slot_f_tl") as? Int ?? 0
            let tr = ud.object(forKey: "slot_f_tr") as? Int ?? 0
            let bt = ud.object(forKey: "slot_f_bt") as? Int ?? 0
            if tl == 0 && tr == 0 && bt == 0 {
                slotFuncTL = 0; slotFuncTR = 2; slotFuncBT = 3
            }
            ud.set(true, forKey: "slot_f_defaults_v40")
        }
        ud.set(false, forKey: "bg_auto")   // 取消昼夜自动；固件始终深色
    }

    private var brightTimer: Timer?
    private var brightSent = -1
    private var isDayNow = true                         // 最近一次按日出日落算出来的

    /// 现在该用的亮度
    var brightnessInUse: Int { brightAuto ? Int(isDayNow ? brightDay : brightNight) : Int(brightness) }

    private func sendBrightness() {
        brightTimer?.invalidate()                       // 拖滑块时别每一下都发
        brightTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            self?.applyDayNight(force: true)
        }
    }

    /// 罪恶都市 / GTA6 / 矢量3D鸟瞰 / 昼夜通透 / VICE通透 / 立体城市3D + 底图开启建筑时，通知圆屏做楼块继承（#BC）。
    func syncBuildingContinuity() {
        let on: Bool
        if overseasNav {
            on = mapOn && (theme == 15 || theme == 16 || theme == 17 || theme == 18 || theme == 19 || ((theme == 1 || theme == 14) && buildings))
        } else {
            let hybridOk = mapSource == MapFeeder.SRC_AMAP || mapSource == MapFeeder.SRC_TDT
            on = mapOn && hybridOk && (theme == 19 || ((theme == 1 || theme == 14 || theme == 15 || theme == 16 || theme == 17) && buildings))
        }
        BleLink.shared.send(on ? "#BC,1" : "#BC,0")
    }

    // MARK: - 0.16.2.225 氛围层（节日/天气，元素层与 19 套主题正交，不新增主题）
    /// 节日氛围三档：0 自动 / 1 手动 / 2 关
    @Published var atmoFestMode = UserDefaults.standard.integer(forKey: "atmo_fest_mode") {
        didSet { ud.set(atmoFestMode, forKey: "atmo_fest_mode"); syncAtmosphere() } }
    /// 手动节日：0 无 1 春节 2 元宵 3 清明 4 端午 5 中秋 6 国庆 7 圣诞 8 元旦
    @Published var atmoFestManual = UserDefaults.standard.integer(forKey: "atmo_fest_manual") {
        didSet { ud.set(atmoFestManual, forKey: "atmo_fest_manual"); syncAtmosphere() } }
    /// 天气氛围三档：0 自动 / 1 手动 / 2 关
    @Published var atmoWxMode = UserDefaults.standard.integer(forKey: "atmo_wx_mode") {
        didSet { ud.set(atmoWxMode, forKey: "atmo_wx_mode"); syncAtmosphere() } }
    /// 手动天气：0 无 1 雨 2 雪 3 雾 4 晴夜星尘 5 樱花花瓣 6 秋日落叶 7 流光金粉
    @Published var atmoWxManual = UserDefaults.standard.integer(forKey: "atmo_wx_manual") {
        didSet { ud.set(atmoWxManual, forKey: "atmo_wx_manual"); syncAtmosphere() } }
    /// 强度：0 轻 / 1 标准 / 2 浓
    @Published var atmoStrength = UserDefaults.standard.object(forKey: "atmo_strength") as? Int ?? 1 {
        didSet { ud.set(atmoStrength, forKey: "atmo_strength"); syncAtmosphere() } }
    /// 0.16.2.261 / musicA.252：显示 A1 圆弧光带微徽 + B1 高定节日车标（关闭则仅保留粒子）
    @Published var atmoShowCrest: Bool = {
        UserDefaults.standard.object(forKey: "atmo_show_crest") as? Bool ?? true
    }() {
        didSet { ud.set(atmoShowCrest, forKey: "atmo_show_crest"); syncAtmosphere() } }
    /// 0.16.2.261 / musicA.252：待机表盘轻叠加粒子（不挡指针/插件，切换立即可见）
    @Published var atmoStandby: Bool = {
        UserDefaults.standard.object(forKey: "atmo_standby") as? Bool ?? true
    }() {
        didSet { ud.set(atmoStandby, forKey: "atmo_standby"); syncAtmosphere() } }
    /// 锁定皮肤：节日/天气都不打扰
    @Published var atmoLock = UserDefaults.standard.bool(forKey: "atmo_lock") {
        didSet { ud.set(atmoLock, forKey: "atmo_lock"); syncAtmosphere() } }
    @Published var atmoDesc = ""
    @Published var atmoStatus = "连接圆屏后自动同步"

    static let atmoFestNames = ["无", "春节", "元宵", "清明", "端午", "中秋", "国庆", "圣诞", "元旦"]
    static let atmoWxNames = ["无", "雨", "雪", "雾", "晴夜星尘", "樱花花瓣", "秋日落叶", "流光金粉"]
    /// 节日 → (粒子, 基础密度, 挂件)；粒子 1雨2雪3花瓣4星尘5金粉6雾7落叶8彩带9柳竹叶10桂花，
    /// 挂件 1灯笼对2圆月3叶簇4五星5松树6彩带弧7灯笼+圆月8双松雪9柳枝10粽子11月+桂枝12双星红弧
    /// 0.16.2.226 八节日补齐：元宵灯笼+月、清明柳叶粒子+柳枝、端午竹叶+粽子、
    /// 中秋桂花粒子+月桂、 国庆双星、圣诞双松、元旦彩带粒子（原金粉与春节无区别）。
    static let atmoFestStyle: [Int: (Int, Int, Int)] = [
        1: (5, 50, 1), 2: (5, 35, 7), 3: (9, 40, 9), 4: (9, 35, 10),
        5: (10, 45, 11), 6: (5, 40, 12), 7: (2, 55, 8), 8: (8, 55, 6)]

    /// 今天的节日 id（自动模式）：公历 + 农历（.chinese，排除闰月）+ 清明日期窗
    static func atmoFestivalToday(_ date: Date = Date()) -> Int {
        let cal = Calendar.current
        let m = cal.component(.month, from: date), d = cal.component(.day, from: date)
        if m == 1 && d == 1 { return 8 }                       // 元旦
        if m == 10 && d >= 1 && d <= 7 { return 6 }            // 国庆
        if m == 12 && d >= 24 && d <= 26 { return 7 }          // 圣诞
        if m == 4 && d >= 4 && d <= 6 { return 3 }             // 清明（节气日期窗，素雅克制）
        var lunar = Calendar(identifier: .chinese)
        lunar.timeZone = .current
        func lunarMD(_ dt: Date) -> (Int, Int, Bool) {
            let c = lunar.dateComponents([.month, .day], from: dt)
            let m = c.month ?? 0, d = c.day ?? 0
            // isLeapMonth 需 iOS 17；回溯法：退到本月初一，前一天月号相同即闰月
            var leap = false
            if let first = cal.date(byAdding: .day, value: -(d - 1), to: dt),
               let prev = cal.date(byAdding: .day, value: -1, to: first) {
                leap = lunar.dateComponents([.month], from: prev).month == m
            }
            return (m, d, leap)
        }
        let (lm, ld, leap) = lunarMD(date)
        if !leap {
            if lm == 1 && ld <= 6 { return 1 }                 // 春节初一至初六
            if lm == 1 && ld == 15 { return 2 }                // 元宵
            if lm == 5 && ld == 5 { return 4 }                 // 端午
            if lm == 8 && ld == 15 { return 5 }                // 中秋
        }
        // 除夕：明天是正月初一
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: date) {
            let (tm, td, tleap) = lunarMD(tomorrow)
            if tm == 1 && td == 1 && !tleap { return 1 }
        }
        return 0
    }

    /// 算好优先级只发一条综合 #ATMO（同前缀互斥，见 BleLink 去重键）：
    /// 锁定 > 节日圆弧微徽/车标保留 + 实景降水(雨/雪)优先 > 节日粒子 > 非降水天气粒子。天气数据过期 >30 分钟回退。
    func syncAtmosphere() {
        if atmoLock {
            atmoDesc = "已锁定皮肤，节日/天气氛围不打扰"
            atmoStatus = "等待圆屏确认…"
            BleLink.shared.send("#ATMO,0,0,0,0,0")
            return
        }
        let fest = atmoFestMode == 2 ? 0 : (atmoFestMode == 1 ? atmoFestManual : Self.atmoFestivalToday())
        let festStyle = Self.atmoFestStyle[fest]
        var particle = festStyle?.0 ?? 0
        var density = festStyle?.1 ?? 0
        let hang = atmoShowCrest ? (festStyle?.2 ?? 0) : 0
        let marker = atmoShowCrest ? fest : 0
        var wxDesc = ""
        if atmoWxMode == 1 {
            let manual: [Int: (Int, Int)] = [
                1: (1, 55), 2: (2, 55), 3: (6, 60), 4: (4, 40),
                5: (3, 48), 6: (7, 48), 7: (5, 50)
            ]
            if let w = manual[atmoWxManual] {
                particle = w.0; density = w.1
                wxDesc = (atmoWxManual > 0 && atmoWxManual < Self.atmoWxNames.count) ? Self.atmoWxNames[atmoWxManual] : "手动天气"
            }
        } else if atmoWxMode == 0, let s = Weather.shared.snapshot,
                  Date().timeIntervalSince(s.at) < 1800,
                  // 0.16.2.226：快照城市与当前模拟/导航位置差 >50km 时不用旧城市天气
                  // （上海下雨模拟到东京的根因之一），等跨城重查回来再上氛围。
                  Weather.targetCoordinate().map({ s.lat.isNaN || NaviBridge.distM($0.lat, $0.lng, s.lat, s.lng) <= 50_000 }) ?? true {
            let rainSum = s.bars.filter { $0 > 0 }.reduce(0, +)
            let isPrecip = [3, 4, 5, 6, 8].contains(s.icon)
            // 0.16.2.261：节日期间仅真实降水（雨/雪/雷阵雨）覆盖节日粒子；晴夜星尘/薄雾不再粗暴顶掉圣诞雪花与春节金粉
            if fest == 0 || isPrecip {
                switch s.icon {
                case 3: particle = 1; density = rainSum > 200 ? 65 : 45; wxDesc = "雨"
                case 4: particle = 1; density = 90; wxDesc = "大雨"
                case 5: particle = 1; density = 70; wxDesc = "雷阵雨"
                case 6, 8: particle = 2; density = 60; wxDesc = "雪"
                case 7: particle = 6; density = s.aqi >= 150 ? 80 : 60; wxDesc = "雾"
                case 9: particle = 7; density = 50; wxDesc = "沙尘落叶"
                case 10: particle = 4; density = 35; wxDesc = "晴夜星尘"
                default: break
                }
                if s.alertLevel >= 3 && particle != 0 { density = min(100, density + 15) }
            }
        }
        let factor = [0.6, 1.0, 1.4][max(0, min(2, atmoStrength))]
        density = particle == 0 ? 0 : max(5, min(100, Int((Double(density) * factor).rounded())))
        let festName = fest > 0 ? Self.atmoFestNames[fest] : ""
        atmoDesc = [festName.isEmpty ? "" : "\(festName)氛围", wxDesc].filter { !$0.isEmpty }.joined(separator: " + ")
        if atmoDesc.isEmpty { atmoDesc = "当前无氛围（节日自动/天气自动待触发）" }
        atmoStatus = "等待圆屏确认…"
        BleLink.shared.send("#ATMO,\(particle),\(density),\(hang),\(marker),\(atmoStandby ? 1 : 0)")
    }

    func atmoReply(_ p: [String]) {
        atmoStatus = "已应用，立即生效"
    }

    /// 连上圆屏时把所有设置发一遍
    func pushAll() {
        let b = BleLink.shared
        syncBootBrand()
        syncFaceCfg()
        syncSlotModes()                                 // musicA.37 六槽改造
        syncDynBg()                                     // musicA.37 预设动态背景
        WatchfaceStore.shared.pushActiveFace()          // 0.16.2.253 13 款暗色表盘工坊（含实时路网）
        WatchfaceStore.shared.pushTodayStats()          // 0.16.2.252 今日骑行三环/指南针/日出日落
        WatchfaceStore.shared.pushCalendar(promptIfNeeded: false, force: true)  // 0.16.2.252 系统日历日程同步
        StandbyRoadWireframePusher.shared.pushIfNeeded(force: true)             // 0.16.2.253 实时所在路网待机
        syncBeelineMode()                                                       // 0.16.2.253 Beeline 两档同步
        syncVehicle()
        CenterSpriteBridge.shared.syncCombo()        // musicA.55：组合索引（固件内置，2 字节）
        syncCoverSpin()
        syncMusicStyle()                                // musicA.38 音乐样式
        syncMusicBg()                                   // ui.6 封面风格化背景
        syncLowPower()                                  // musicA.50 省电
        syncLowPowerAuto()
        syncPwrBatOff()
        syncIdleAutoOff()
        BadgeTextBridge.shared.syncTextMode()           // musicA.18 吧唧图片/滚动模式
        MusicBridge.shared.syncMode()
        MusicBridge.shared.refresh(force: true)
        applyDayNight(force: true)                      // 亮度、夜间配色
        b.send(MapStyleTransfer.command(theme))
        if theme == 20 { syncBeelineMode() }
        let want3D = (theme == 15 || theme == 16 || theme == 17 || theme == 19)
        b.send(want3D ? "#3D,1" : "#3D,0")
        syncBuildingContinuity()
        b.send(rotationMsg)
        b.send(autoRotate ? "#AR,1" : "#AR,0")    // musicA.110 / FO-260
        b.send(curve ? "#Q,1" : "#Q,0")
        b.send(mapOn ? "#m,1" : "#m,0")
                   // musicA.168：原生 3D 底图开关（与瓦片独立）
        b.send("#r,\(trail)")
        b.send(progressRing ? "#M1" : "#M0")
        b.send(saverOn ? "#SV,1" : "#SV,0")
        b.send("#SVS,\(saverStyle)")
        b.send(crossOn ? "#CX,1" : "#CX,0")
        b.send("#L\(leadMs)")
        b.send(clean ? "#w,1" : "#w,0")
        b.send(redlightZoom ? "#RZ,1" : "#RZ,0")
        syncAtmosphere()                                // 0.16.2.225 氛围层
        b.send("#TQ,1")                                             // musicA.136：强制固件回写均衡（清 NVS 0）
    }

    // MARK: - 昼夜自动切换（和安卓版 Brightness.kt 一样：每分钟按当地日出日落检查一次）
    // 夜间配色（自动模式）和亮度（自动时）都跟着它变

    private var nightSent = -1
    private var dayNightTimer: Timer?

    /// App 启动时调用一次
    func startDayNight() {
        dayNightTimer?.invalidate()
        dayNightTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.applyDayNight()
            self?.syncAtmosphere()   // 0.16.2.225 跨零点节日切换
            WatchfaceStore.shared.pushTodayStats()
            StandbyRoadWireframePusher.shared.pushIfNeeded(force: false)
            // 导航中静默刷新天气（600s 缓存节流在 Weather 内），驱动天气氛围
            if NaviBridge.shared.navigating || NaviBridge.shared.cruising || WebMotorSession.shared.running {
                Weather.shared.requestSilent()
            }
        }
        applyDayNight()
    }

    /// 算出现在是白天还是夜间：夜间配色、亮度变了就告诉圆屏
    func applyDayNight(force: Bool = false) {
        let loc = NaviBridge.shared.lastLocation ?? LocationService.shared.location
        let r = SunTimes.isDaytime(lat: loc?.coordinate.latitude, lng: loc?.coordinate.longitude)
        isDayNow = r.day
        let on: Bool
        switch nightMode {
        case 1: on = false; nightDesc = "一直用白天配色"
        case 2: on = true; nightDesc = "一直用夜间配色"
        default:
            on = !r.day
            nightDesc = r.desc + (on ? "（现在是夜间配色）" : "（现在是白天配色）")
        }
        if paletteNight != on {
            paletteNight = on
            #if canImport(UIKit)
            // musicA.32：昼夜配色一变，正在圆屏上显示的路口图要按新主题重发一遍，
            // 否则日出/日落那一刻圆屏会一直留着上一个色调的旧浮窗（App 里地图早已切色）。
            CrossImageSender.onPaletteChanged()
            #endif
        }
        let v = on ? 1 : 0
        if v != nightSent || force {
            nightSent = v
            BleLink.shared.send("#n,\(v)")
        }
        let lv = brightnessInUse
        brightDesc = brightAuto ? "\(r.desc)，现在用\(r.day ? "白天" : "夜间")亮度 \(lv)" : ""
        if lv != brightSent || force {
            brightSent = lv
            BleLink.shared.send("#b,\(lv)")
        }
    }
}

/// 当天日出、日落时间（NOAA 简化公式，精度在几分钟以内，够切换昼夜配色用；和安卓版一样）
enum SunTimes {
    /// 现在是不是白天；还没有位置时按 6:30~18:30 算白天
    static func isDaytime(lat: Double?, lng: Double?, now: Date = Date()) -> (day: Bool, desc: String) {
        let cal = Calendar.current
        let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        guard let lat = lat, let lng = lng else { return (nowMin >= 390 && nowMin < 1110, "白天 6:30~18:30（还没有定位）") }
        guard let t = sunTimes(lat, lng, now) else { return (true, "极昼/极夜，按白天处理") }
        let (rise, set) = t
        func fmt(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }
        return (nowMin >= rise && nowMin < set, "日出 \(fmt(rise))，日落 \(fmt(set))")
    }

    /// 当天日出、日落的本地时间（从 0 点起的分钟数）
    static func sunTimes(_ latitude: Double, _ longitude: Double, _ date: Date) -> (Int, Int)? {
        let dayOfYear = Double(Calendar.current.ordinality(of: .day, in: .year, for: date) ?? 1)
        let tzHours = Double(TimeZone.current.secondsFromGMT(for: date)) / 3600.0
        let rad = Double.pi / 180
        func calc(_ rising: Bool) -> Double? {
            let lngHour = longitude / 15.0
            let t = dayOfYear + ((rising ? 6.0 : 18.0) - lngHour) / 24.0
            let m = 0.9856 * t - 3.289
            var l = m + 1.916 * sin(m * rad) + 0.020 * sin(2 * m * rad) + 282.634
            l = (l.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            var ra = atan(0.91764 * tan(l * rad)) / rad
            ra = (ra.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            let lQuad = floor(l / 90.0) * 90.0, raQuad = floor(ra / 90.0) * 90.0
            ra = (ra + (lQuad - raQuad)) / 15.0
            let sinDec = 0.39782 * sin(l * rad)
            let cosDec = cos(asin(sinDec))
            let cosH = (cos(90.833 * rad) - sinDec * sin(latitude * rad)) / (cosDec * cos(latitude * rad))
            if cosH > 1 || cosH < -1 { return nil }
            var h = rising ? 360 - acos(cosH) / rad : acos(cosH) / rad
            h /= 15.0
            let localT = h + ra - 0.06571 * t - 6.622
            let ut = ((localT - lngHour).truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
            return ((ut + tzHours).truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
        }
        guard let rise = calc(true), let set = calc(false) else { return nil }
        return (Int(rise * 60), Int(set * 60))
    }
}
