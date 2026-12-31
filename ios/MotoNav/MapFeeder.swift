import Foundation
import UIKit

/// 版本：跟随 App 版本（见 Config.swift，iOS v0.2 新增；和安卓版 MapFeeder.kt 一样）
///
/// 小地图数据：
/// - 导航时下载当前位置附近约 2.4 公里见方的地图（高德 SDK 截图底图），
///   快开出这一块时自动下载下一块（向前方偏移，前面的路多下载一些）。
/// - 地图来源「天地图」：HTTP vec_w 瓦片 → 同套 RLE/BLE（可与高德 A/B；不恢复 SoftAP）。
/// - 0.16.2.90 混合：天地图底图 + 罪恶都市时用高德双截图叠建筑轮廓；锁屏只发已缓存包，不新开楼块提取。
/// - 选了“卫星图”风格时用天地图 img_w 卫星瓦片（半边 1000 米 → 2000m 见方，16 色 + 调色板）。
///   v0.16.2.44：高速/锁屏不再停更，按车速提前换块 + 前方剩余覆盖兜底 + 沿路瓦片预取。
/// - 导航路线（连同路上的红绿灯位置）单独打包发给圆屏。
/// - iOS v0.3 原路线（导入的高德分享路线）：大块数据类型 4，圆屏画成橙色细线；"#o" 不显示
/// - 每次定位把当前位置、朝向、车速发给圆屏："#p,坐标系,x分米,y分米,朝向,车速"。
/// - 圆屏收齐一份地图/路线后回 "K,类型,编号"；没确认的 8 秒后重发，重连后也全部重发。
/// 状态都在主线程里读写，下载和计算在后台队列里做。
final class MapFeeder: ObservableObject {
    static let shared = MapFeeder()

    private let HALF = 1200.0            // 地图块半边长（米）
    private let REFRESH = 650.0          // 离地图块中心超过这个距离就准备下一块
    private let AHEAD = 750.0            // 0.16.2.91：新块中心前移 450→750 m（加长前台预取）
    private let SAT_HALF = 800.0        // 0.16.2.259：1600m×1600m 黄金平衡覆盖（Z=16 仅 16~25 瓦片秒下 + ≤138KB BLE 极速必达杜绝空白断图）
    private let SAT_REFRESH = 280.0      // 低速换块阈值；高速由 satRefresh(kmh:) 提前到 210~260m
    private let SAT_AHEAD = 160.0        // 新块中心前移量，严格 < 最小 refresh(210m)，杜绝换完即触发死循环
    private let satWarmQueue = DispatchQueue(label: "motonav.map.satwarm", qos: .utility)
    private var lastSatWarmAt = Date.distantPast
    static let MAX_BYTES = 190_000       // 圆屏线条地图缓冲 200KB，留余量
    static let MAX_FEAT = 7000
    private let RESEND = 8.0             // 秒

    static let TYPE_CHUNK = 1
    static let TYPE_ROUTE = 2
    static let TYPE_RASTER = 3
    static let TYPE_GHOST = 4
    static let TYPE_PERSP = 13          // 0.16.2.137：原生 3D 底图（高德透视截图 + 距离表）
    static let TYPE_MAPFC = 14          // 0.16.2.168：样式18「晨昏双景」m04 16 类语义帧
    static let perspMinInterval: TimeInterval = 3   // musicA.168：屏幕直出，最短 3 s 一帧
    static let perspMoveM = 20.0                    // 挪 20 m 换帧（固件 40 m 内仍可用）
    static let perspTurnDeg = 6.0                   // 转 6° 换帧（固件 8° 内可用）

    static let SRC_TDT = 1
    static let SRC_AMAP = 3
    static let THEME_SAT = 10
    /// 0.16.2.256：精简至 7 款核心样式后，仅龙珠雷达(11) 无需底图；已下线大字转向(12)/矢量简图(13)。
    static let THEME_NO_BASEMAP: Set<Int> = [11]
    static let THEME_ROADNET: Set<Int> = []

    @Published var status = "（导航时自动下载附近地图）"
    @Published var offlineStatus = "选择路线后，在前台自动准备沿线离线底图"
    @Published var chunkInfo = ""
    @Published var buildingInfo = ""
    @Published var perspInfo = ""
    /// 一帧 3D 底图当前被哪条门槛挡住（空 = 没有拦截条件）
    @Published var perspBlock = "等待定位/导航"
    /// 不拦、但值得提示的状态（典型：圆屏还没回底图 ACK）
    @Published var perspNote = ""
    @Published var routeInfo = ""
    /// 海外底图最近一次取图结果（成功/失败原因），用于在设置页直接看到是 Google Static
    /// 未启用、Key 受限，还是 Apple 快照失败，不用连串口。
    @Published var overseasDiag = ""
    /// 0.16.2.229：M04 3D 独立状态行（源/Key 注册/楼栋/像素/上带/原因码/门闸/冷却），
    /// 不写 map.status——旧版楼数只写 status 被 2D 语义块状态覆盖，用户看不到 M04 是否在场（断点 3）。
    @Published var mfcStatus = "M04：未取图"
    @Published var chunkAcked = false
    private var chunkResendN = 0          // 同一块的补发次数，封顶 3 次（见 checkResend）
    @Published var routeAcked = false

    private let worker = DispatchQueue(label: "motonav.map", qos: .userInitiated)
    private let bld3dQueue = DispatchQueue(label: "motonav.bld3d", qos: .userInitiated)
    private(set) var frame: MapGeo.Frame?

    // 当前地图块
    private var chunkCx = 0.0, chunkCy = 0.0
    private var haveChunk = false
    private var fetching = false
    private var fetchingCenter: (x: Double, y: Double)?
    private var fetchingBaseReady = false
    private var lastFetchFail = Date.distantPast
    private var lastBuildingTry = Date.distantPast
    private var chunkId = 0
    private var nextChunkId = 0
    private var netId = 1                 // musicA.59/247：矢量底图要素（bulk type 1，id 1..127）
    private var netSerial = 0
    private var netBusy = false
    private var netKey = ""
    private var netBytes: Data?
    private var netAcked = true
    private var netSentAt = Date.distantPast
    private var netResendN = 0
    private var bld3dId = 128             // musicA.227/247：矢量 2D/3D 建筑包（bulk type 1，"B3D1"，id 128..255）
    private var bld3dSerial = 0
    private var bld3dBusy = false
    private var bld3dKey = ""
    private var bld3dBytes: Data?
    private var bld3dAcked = true
    private var bld3dSentAt = Date.distantPast
    private var bld3dResendN = 0
    private var bld3dSourcePacket: Data?
    private var bld3dPendingCenter: (x: Double, y: Double)?
    private var chunkType = TYPE_CHUNK
    private var chunkBytes: Data?
    private var chunkRoadBytes=0
    private var chunkStyle:Int?
    private var handoff=MapHandoffBuffer()
    private var chunkSat = false
    private var chunkSentAt = Date.distantPast

    // 当前路线
    private var routeKey = ""
    private var routeBuildSerial = 0
    private var routeId = 0
    private var routeBytes: Data?
    private var routeSentAt = Date.distantPast

    // 原路线
    private var ghostCoords: [(lat: Double, lng: Double)]?   // 还没有坐标系时先存着
    private var ghostId = 0
    private var ghostBytes: Data?
    private var ghostAcked = false
    private var ghostSentAt = Date.distantPast

    // 原生 3D 底图（P3D，bulk type 13）：高德按俯仰角渲染的透视图 + 距离→行查找表
    private var perspBytes: Data?
    private var perspId = 0
    private var perspAcked = true
    private var perspBusy = false
    private var perspSentAt = Date.distantPast
    private var perspLastTry = Date.distantPast
    private var perspAnchor: (x: Double, y: Double)?
    private var perspBearing = Double.nan

    // 样式18「晨昏双景」m04 语义帧（bulk type 14）
    private var mfcBytes: Data?
    private var mfcId = 0
    private var mfcAcked = true
    private var mfcBusy = false
    private var mfcLastTry = Date.distantPast
    private var mfcAnchor: (x: Double, y: Double)?
    private var mfcBearing = Double.nan
    /// 0.16.2.223（E1）：Google M04 失败后的冷却截止时间；冷却期内海外 3D 直走 Apple 兜底，
    /// 避免每帧先等 GMS 超时（最长 15s）才出帧；冷却到期后下一帧自动重试 Google。
    private var googleM04CooldownUntil = Date.distantPast
    // 0.16.2.229 mfcStatus 两段式：最近一次 M04 结果 + 当前门闸拦截（门闸不覆盖结果段）
    private var mfcResultText = "M04：未取图"
    private var mfcGateText = ""
    private func refreshMfcStatus() {
        // 0.16.2.231：状态行常驻缓存段（帧数/最近锚点距离/后台未命中原因），切后台前就能看出缓存够不够
        var cacheSeg = "｜缓存\(mfcCache.count)帧"
        if let p = pose, let f = frame {
            let near = mfcCache.filter { $0.frameId == f.id }.map { hypot($0.x - p.x, $0.y - p.y) }.min()
            cacheSeg += near.map { " 最近锚点\(Int($0.rounded()))m" } ?? " 无锚点"
        }
        if !mfcBgMissReason.isEmpty { cacheSeg += " 后台:\(mfcBgMissReason)" }
        let s = (mfcGateText.isEmpty ? mfcResultText : mfcResultText + "｜门闸:" + mfcGateText) + cacheSeg
        if s != mfcStatus { mfcStatus = s }
    }
    private func setMfcResult(_ text: String) { mfcResultText = text; refreshMfcStatus() }
    private func setMfcGate(_ text: String) { mfcGateText = text; refreshMfcStatus() }
    /// Google Key 状态：无 Key / 已填未注册（GMS 尚未 provideAPIKey）/ 已注册
    private var mfcKeyState: String {
        if Settings.shared.googleKeyInUse.isEmpty { return "无Key" }
        return OverseasMotorMap.apiKeyRegistered ? "Key已注册" : "Key已填未注册"
    }
    private var googleCooldownLeft: Int {
        max(0, Int(googleM04CooldownUntil.timeIntervalSinceNow.rounded(.up)))
    }
    /// 下一帧 M04 实际会走的源（含切源原因），状态行显示用
    private var mfcIntendedSrc: String {
        guard Settings.shared.overseasNav else { return "高德源" }
        if Settings.shared.overseasProvider == .apple { return "Apple源(手动)" }
        if Settings.shared.googleKeyInUse.isEmpty { return "Apple源(无Key)" }
        if googleCooldownLeft > 0 { return "Apple源(Google冷却剩\(googleCooldownLeft)s)" }
        return "Google源"
    }
    private func mfcSrcLabel(_ baseKind: MapfcEncoder.BaseKind) -> String {
        baseKind == .apple ? "Apple源" : (baseKind == .googleSemantic ? "Google源" : "高德源")
    }
    static let THEME_M04: Set<Int> = [16]  // 0.16.2.258：国内晨昏双景(#16 完整昼夜通透) 前台走 M04 3D 融合鸟瞰 + 后台 2D 兜底；海外 #16 走自研全矢量 3D
    /// 0.16.2.258：全矢量地面样式（Beeline 20 / 罪恶都市 1 / 立体城市3D 19 / 海外晨昏双景 16）
    private var isVectorGroundStyle: Bool {
        let t = Settings.shared.theme
        return t == 20 || t == 1 || t == 19 || (Settings.shared.overseasNav && t == 16)
    }
    /// 需要矢量建筑包（'B3D1'，bulk type 1）的样式：罪恶都市(1，2D轮廓) + 立体城市3D(19) + 海外晨昏双景(16)
    private var usesVecBld3D: Bool {
        let t = Settings.shared.theme
        return t == 1 || t == 19 || (Settings.shared.overseasNav && t == 16)
    }
    /// 海外样式 1「罪恶都市」/ 16「晨昏双景」/ 19「立体城市3D」均走 OpenFreeMap/VersaTiles/Overpass/Google 四级矢量建筑（"B3D1"）。
    private var usesOverseasBld3D: Bool {
        Settings.shared.overseasNav && (Settings.shared.theme == 1 || Settings.shared.theme == 16 || Settings.shared.theme == 19)
    }
    /// 海外全矢量样式优先直取 OpenFreeMap / VersaTiles 原生 MVT 矢量道路/水系/公园，无需走截图栅格。
    private var usesOverseasMvtGround: Bool {
        Settings.shared.overseasNav && isVectorGroundStyle
    }
    /// 实际启用 M04 3D 帧流（type 14）：仅国内样式 16（海外 16 走自研全矢量地面 + B3D1 3D 棱柱）。
    private var usesMapfc: Bool {
        !Settings.shared.overseasNav && Self.THEME_M04.contains(Settings.shared.theme)
    }
    static let mfcMinInterval: TimeInterval = 1.2   // 0.16.2.266 0.6→1.2：M04 帧 51KB 级，取图+传输争抢 BLE/固件 RX，拉开节奏保帧率
    static let mfcMoveM = 20.0
    static let mfcTurnDeg = 8.0

    private var lastBearing: Double?
    private var requestSerial = 0
    private var workToken = MapWorkToken()
    private var offlineMaps: RouteOfflineMaps?
    private var preparedKey = ""
    private var preparedCoords: [(lat: Double, lng: Double)] = []
    private var offlineKey = ""
    private var routeProgress = -1.0
    private var pose: (x: Double, y: Double, kmh: Int)?
    private var chunkBuildingsComplete = false
    private var lastRoofUpgradeProbe=Date.distantPast
    private var deferredRoofs:MapHandoffBuffer.Packet?
    private var upgradeBase:(packet:MapHandoffBuffer.Packet,id:Int)?
    private var confirmedCenter: (x: Double, y: Double)?
    private var lastCoverageTrace = Date.distantPast
    private var renderingAvailable=true
    /// 卫星图 / 天地图 vec_w / 海外 Google Static Maps 只走网络 + CPU，不需要高德截图 / UIKit 渲染：锁屏、息屏、SDK 渲染暂停时仍可取底图。
    private var httpBasemap: Bool {
        if Settings.shared.overseasNav {
            return usesOverseasMvtGround || Settings.shared.overseasProvider == .google
        }
        return isVectorGroundStyle || satMode || Settings.shared.mapSource == Self.SRC_TDT || lockscreenHttpFallback || Self.THEME_M04.contains(Settings.shared.theme)
    }
    /// 0.16.2.177/236：国内样式 16/17/18/19 后台缓存未命中时改走免 Key 高德 HTTP 2D 矢量瓦片兜底（19 优先用已预缓存的 3D 建筑栅格包）。
    private var lockscreenHttpFallback: Bool {
        guard !Settings.shared.overseasNav, !appActive, !satMode else { return false }
        let t = Settings.shared.theme
        if Self.THEME_M04.contains(t) || t == 19 { return true }
        guard Settings.shared.mapSource == Self.SRC_AMAP else { return false }
        return t == 15 && !Settings.shared.tdtKeyInUse.isEmpty
    }
    private var appActive: Bool { renderingAvailable && UIApplication.shared.applicationState == .active }
    /// 底图：HTTP（天地图/卫星/高德HTTP/海外Google）可在锁屏取；高德/Apple 截图须前台。
    private var canCapture: Bool { httpBasemap || appActive }
    /// 建筑轮廓模式：
    /// - 0.16.2.200：样式 16/17 无论国内/海外均统一由手机 M04 3D（前台实时 + 沿线预缓存供锁屏/后台）驱动，
    ///   不再走旧版密麻白块 Tilt3DRaster 挤出；样式 1/14/15 维持原有建筑轮廓。
    private var buildingMode: Bool {
        let t = Settings.shared.theme
        guard BleLink.shared.buildingsSupported else { return false }
        if t == 16 || t == 17 || t == 18 { return false }
        if Settings.shared.overseasNav {
            return t == 15 || t == 19 || ((t == 1 || t == 14) && Settings.shared.buildings)
        }
        return (t == 19 || ((t == 1 || t == 14 || t == 15) && Settings.shared.buildings))
            && (Settings.shared.mapSource == Self.SRC_AMAP || Settings.shared.mapSource == Self.SRC_TDT)
    }
    private var canCaptureBuildings: Bool {
        if Settings.shared.overseasNav && Settings.shared.overseasProvider == .google {
            return buildingMode
        }
        return buildingMode && appActive
    }
    private var coverageSource: Bool {
        if Settings.shared.overseasNav { return true }
        let src = Settings.shared.mapSource
        return src == Self.SRC_AMAP || src == Self.SRC_TDT
    }

    /// 车速越快越早换块，给瓦片下载 + BLE 传输留提前量。
    /// 下限 210m 严格大于 SAT_AHEAD(160m)，否则刚换完的新块会立刻被判为过期。
    private func satRefresh(kmh:Int)->Double {
        if kmh >= 100 { return 210 }
        if kmh >= 80  { return 240 }
        if kmh >= 50  { return 260 }
        return SAT_REFRESH
    }
    /// 按固件 rasterCoversView 的几何估算：视口前方剩余覆盖是否不足。
    /// 车相对图块中心在前进方向上的位移越大，前方剩得越少；不足就提前换块。
    private func satForwardShortfall(x:Double,y:Double,bearing:Double,kmh:Int)->Bool {
        guard satMode,haveChunk,chunkSat else {return false}
        let a=bearing * .pi / 180
        let fwd=(x-chunkCx)*sin(a)+(y-chunkCy)*cos(a)
        let sc=max(0.54,0.96-Double(kmh)*0.0050)
        let viewR=(233.0+29.0+30.0)/sc        // 与固件卫星缩放曲线对齐
        return (SAT_HALF-fwd) < (viewR+100.0) // 额外预留 100m 给瓦片下载/BLE 传输
    }
    /// 沿导航方向预取下一块卫星瓦片到磁盘缓存（低优先级、限频，不阻塞主线程）。
    private func warmSatelliteAhead(_ f:MapGeo.Frame,x:Double,y:Double,bearing:Double) {
        guard satMode,Date().timeIntervalSince(lastSatWarmAt)>12,
              Settings.shared.tdtKeyInUse.isEmpty == false else {return}
        lastSatWarmAt=Date()
        let a=bearing * .pi / 180
        let cx=x+sin(a)*480
        let cy=y+cos(a)*480
        let half=SAT_HALF
        let key=Settings.shared.tdtKeyInUse
        satWarmQueue.async { TdtRaster.warmTiles(around:f,cx:cx,cy:cy,half:half,key:key) }
    }


    private var enabled: Bool { Settings.shared.mapOn }
    private var satMode: Bool { Settings.shared.theme == MapFeeder.THEME_SAT }

    /// Preserve prepared offline packets when navigation starts.
    func onNaviStart() { routeKey = "" }
    /// Cache reads and BLE keep running while UIKit/SDK graphics are unavailable.
    func setRenderingAvailable(_ active:Bool) {
        renderingAvailable=active
        if !active {
            // 锁屏：立刻停高德截图。若可能在叠建筑，取消在途 worker（避免锁后继续双截图）；
            // 纯 HTTP 底图（无建筑模式）可保留在途取图。
            AmapCaptureHost.shared.cancel()
            GmsCaptureHost.shared.cancel()
            // 0.16.2.136：HTTP 底图（天地图源 / 高德锁屏回退）锁屏时仍有在途下载，
            // 不能因 buildingMode 无条件 cancel，否则瓦片被丢弃且回前台未必补发。
            let pureHttp = httpBasemap && (Settings.shared.mapSource == Self.SRC_TDT || lockscreenHttpFallback)
            if !httpBasemap || (buildingMode && !pureHttp) {
                workToken.cancel(); requestSerial += 1; fetching = false
            }
            offlineMaps?.suspendCapture()
            // 0.16.2.200：国内样式 16/17/18 切后台优先继续发沿线预缓存的 M04 3D 帧；无缓存覆盖时再发 #mfc,0 瞬切 2D 兜底
            if usesMapfc, let f = frame, let p = pose {
                if !trySendCachedMfc(frameId: f.id, x: p.x, y: p.y, force: true) {
                    // 0.16.2.224：单次未命中（BLE 未就绪/pose 瞬时为空）不立刻 #mfc,0 清掉固件好帧，
                    // 保留现有帧靠固件新鲜度门闸（musicA.213 起 90s）过渡；从未发过帧才立即退 2D。
                    if mfcBytes == nil { BleLink.shared.send("#mfc,0") }
                    if !Settings.shared.overseasNav, lockscreenHttpFallback, !fetching {
                        lastFetchFail = .distantPast
                        fetchChunk(f, p.x, p.y)
                    }
                }
            }
            MapPipelineTrace.event("rendering-paused",["satMode":satMode,"tdt":Settings.shared.mapSource==Self.SRC_TDT,"buildings":buildingMode])
        } else {
            // 回前台：清失败退避，立刻补齐缺口建筑包（锁屏期间只缓存了底图）。
            lastFetchFail = .distantPast
            lastBuildingTry = .distantPast
            lastRoofUpgradeProbe = .distantPast
            offlineMaps?.resumeForegroundCatchUp()
            tryUpgradeBuildings()
            if usesMapfc, let p = pose {
                // 0.16.2.231：回前台先发最新缓存帧立刻恢复 3D，再取新帧（取图期间缓存帧在 BLE 上发完，
                // 发送端保险保证新帧不 replace 掐断它）；已 ACK 同帧 trySendCachedMfc 不重发。
                if let f = frame { _ = trySendCachedMfc(frameId: f.id, x: p.x, y: p.y, force: true) }
                mfcLastTry = .distantPast
                maybePushMapfc(x: p.x, y: p.y, bearing: lastBearing ?? 0, kmh: p.kmh, force: true)
            } else if buildingMode, let f = frame, let p = pose, !chunkBuildingsComplete, !fetching {
                fetchChunk(f, p.x, p.y)
            }
            MapPipelineTrace.event("rendering-resumed", ["buildings": buildingMode, "chunkComplete": chunkBuildingsComplete])
        }
    }
    func onNaviEnd() {
        offlineMaps?.close(); offlineMaps = nil; offlineKey = ""
        handoff.clear()
        deferredRoofs=nil;upgradeBase=nil
        preparedCoords = []; preparedKey = ""; offlineStatus = "沿线下载已暂停，重新选择路线后继续"
        workToken.cancel(); requestSerial += 1; routeBuildSerial += 1; fetching = false
    }
    /// 0.16.2.164：模拟导航结束后清掉模拟位姿与坐标系，避免后续规划/底图仍停留在模拟终点
    func clearSimulatedState() {
        pose = nil; frame = nil; confirmedCenter = nil
        haveChunk = false; chunkBytes = nil; chunkStyle = nil; chunkAcked = false
    }
    /// 国内/国外导航区域切换：连同坐标系原点一起清掉，避免跨国/跨城市沿用旧 frame 导致位置错乱。
    func resetForRegionSwitch() {
        frame = nil
        preparedCoords = []; preparedKey = ""
        BleLink.shared.send("#mfc,2")
        resetChunk()
    }

    func resetChunk() {
        Settings.shared.syncBuildingContinuity()
        handoff.clear();confirmedCenter=nil;deferredRoofs=nil;upgradeBase=nil;lastRoofUpgradeProbe = .distantPast
        buildingInfo = ""; lastBuildingTry = .distantPast
        bld3dSerial += 1; bld3dBusy = false; bld3dKey = ""; bld3dBytes = nil
        bld3dAcked = true; bld3dResendN = 0; bld3dSourcePacket = nil; bld3dPendingCenter = nil
        netSerial += 1; netBusy = false; netKey = ""; netBytes = nil
        netAcked = true; netResendN = 0; netSentAt = .distantPast
        resetPersp()
        resetMapfc()
        workToken.cancel(); requestSerial += 1; fetching = false
        haveChunk = false; lastFetchFail = .distantPast
        chunkBytes=nil;chunkStyle=nil;chunkAcked=false
        BleLink.shared.cancelMapTransfers()
        offlineMaps?.close(); offlineMaps = nil; offlineKey = ""; routeProgress = -1
        if preparedCoords.count >= 2 { prepareRoute(key: preparedKey, coords: preparedCoords) }
        // A style change must fetch new data even while simulation/location is paused.
        let requestedStyle=Settings.shared.theme
        DispatchQueue.main.async { [weak self] in
            guard let self=self,Settings.shared.theme==requestedStyle,self.enabled,requestedStyle != 11,
                  let f=self.frame,let p=self.pose else {return}
            if self.usesMapfc {
                self.maybePushMapfc(x: p.x, y: p.y, bearing: self.lastBearing ?? 0, kmh: p.kmh, force: true)
                return
            }
            guard !self.fetching else {return}
            self.fetchChunk(f,p.x,p.y)
        }
    }
    func requestMapSample() {
        guard [0,1,5].contains(Settings.shared.theme),frame != nil,pose != nil else {
            MapSampleReport.shared.fail("请先开始一次导航或模拟，再生成地图对照图。");return
        }
        let f=frame!,p=pose!
        resetChunk()
        // No cache node: the report must come from a new capture of the current area.
        fetchChunk(f,p.x,p.y)
    }
    func onBuildingCapability() {
        if Settings.shared.mapSource == Self.SRC_AMAP || Settings.shared.mapSource == Self.SRC_TDT { resetChunk() }
    }
    private func ensureFrame(lat: Double, lng: Double) -> MapGeo.Frame {
        if let f = frame { return f }
        let la = (lat * 10).rounded() / 10, lo = (lng * 10).rounded() / 10
        let id = ((Int((la * 10).rounded()) * 7919 + Int((lo * 10).rounded()) * 104729) & 0x7FFF) | 1
        let f = MapGeo.Frame(refLat: la, refLng: lo, id: id); frame = f; return f
    }
    /// Called when selecting a route, before departure, and after a reroute.
    func prepareRoute(key: String, coords: [(lat: Double, lng: Double)]) {
        guard coords.count >= 2 else { return }
        preparedKey = key; preparedCoords = coords
        let f = ensureFrame(lat: coords[0].lat, lng: coords[0].lng), src = Settings.shared.mapSource
        // 0.16.2.195：国内样式 16/17 也开启沿线 3D 建筑栅格预缓存（锁屏无缝保 3D 楼），仅跳过样式 18；海外支持全样式预取。
        let overseas = Settings.shared.overseasNav
        let style = Settings.shared.theme
        guard enabled, !satMode, (overseas || style != 18),
              !Self.THEME_NO_BASEMAP.contains(style) else { return }
        var hasher = Hasher()
        for c in coords { hasher.combine(c.lat); hasher.combine(c.lng) }
        let cacheSrc = overseas ? (100 + Settings.shared.overseasProviderRaw) : src
        let identity = "\(key)|\(hasher.finalize())|\(cacheSrc)|\(style)|\(buildingMode)"
        if identity == offlineKey, offlineMaps != nil { return }
        handoff.clear()
        offlineMaps?.close(); offlineKey = identity; routeProgress = -1
        workToken.cancel(); requestSerial += 1; fetching = false
        do {
            let plan = try RouteMapPlan(coords.map { (x: f.x($0.lng), y: f.y($0.lat)) })
            let maps = RouteOfflineMaps(frame: f, plan: plan, source: cacheSrc, buildings: buildingMode,
                foregroundBusy: { [weak self] in
                    guard let self else { return true }
                    if self.fetching || self.mfcBusy { return true }
                    // 0.16.2.198/240：仅国内 M04 样式在前台让路给 AmapCaptureHost；海外 16/17 已改走矢量 B3D1，沿线 2D 预缓存全速运行不被饥饿
                    if self.usesMapfc {
                        if !self.mfcAcked || Date().timeIntervalSince(self.mfcLastTry) < 6.0 { return true }
                    }
                    return false
                },
                currentSpeed: { [weak self] in self?.pose?.kmh ?? 0 },
                onReady: { [weak self] node in
                    guard let self = self, self.offlineKey == identity, self.enabled else { return }
                    if self.haveChunk,abs(self.chunkCx-node.x)<1,abs(self.chunkCy-node.y)<1 {
                        self.tryUpgradeBuildings();return
                    }
                    let progress = self.pose.map { plan.progress(x: $0.x, y: $0.y, previous: self.routeProgress) } ?? 0
                    let onRoute = plan.at(progress)
                    if let p = self.pose, hypot(p.x - onRoute.x, p.y - onRoute.y) >= 400 { return }
                    let wantedIndex = self.pose.map { plan.displayTarget(progress: progress, x: $0.x, y: $0.y, kmh: $0.kmh) }
                        ?? plan.target(progress: progress, initial: true)
                    let wanted = plan.nodes[wantedIndex]
                    guard wanted == node else { return }
                    if self.haveChunk && abs(self.chunkCx - node.x) < 1 && abs(self.chunkCy - node.y) < 1 {
                        if !self.buildingMode || self.chunkBuildingsComplete { return }
                        if let packet = self.offlineMaps?.read(node), !RasterPacket.isBuilding(packet) { return }
                    }
                    if !self.useCachedMap(f,node:node),self.canCapture,!self.fetching {
                        self.fetchChunk(f,node.x,node.y,node:node)
                    }
                }, onStatus: { [weak self] status in
                    if self?.offlineKey == identity { self?.offlineStatus = status }
                })
            offlineMaps = maps; maps.start()
        } catch { offlineStatus = "沿线离线地图：\(error.localizedDescription)" }
    }
    /// 0.16.2.266 轻量位姿推送：只发 #p 不跑取图/换块逻辑。
    /// 卫星图/矢量样式固件画一帧 100ms+、定位回调约 1Hz，转向时车标航向
    /// 若只靠定位帧更新必然滞后一弯；NaviBridge tick 以 5Hz 用航向角速度
    /// 外推调用本方法，航向更新不再被低帧率渲染/取图阻塞。
    func sendPoseOnly(lat: Double, lng: Double, bearing: Double, kmh: Int) {
        let f = ensureFrame(lat: lat, lng: lng), x = f.x(lng), y = f.y(lat)
        pose = (x, y, kmh)
        var hdg = bearing
        if hdg.isFinite {
            hdg = hdg.truncatingRemainder(dividingBy: 360)
            if hdg < 0 { hdg += 360 }
            lastBearing = hdg
        } else if let lb = lastBearing { hdg = lb }
        BleLink.shared.send("#p,\(f.id),\(Int((x * 10).rounded())),\(Int((y * 10).rounded())),\(Int(hdg.isFinite ? hdg.rounded() : 0)),\(kmh)")
    }
    func onLocation(lat: Double, lng: Double, bearing: Double, kmh: Int) {
        let f = ensureFrame(lat: lat, lng: lng), x = f.x(lng), y = f.y(lat)
        pose = (x, y, kmh)
        if !canCapture,fetching {
            workToken.cancel();requestSerial += 1;fetching=false;offlineMaps?.suspendCapture()
        }
        protectBaseDuringRoofTransfer()
        flushPreparedMap()
        if enabled, Date().timeIntervalSince(lastCoverageTrace) >= 2 {
            lastCoverageTrace = Date()
            MapPipelineTrace.event("view-coverage", ["kmh": kmh, "ready": BleLink.shared.isReady,
                "sat": satMode, "satHalfM": SAT_HALF, "satRefreshM": satRefresh(kmh: kmh),
                "sentCovered": haveChunk && MapCoveragePolicy.covers(x: x, y: y, cx: chunkCx, cy: chunkCy, kmh: max(120, kmh)),
                "bytes":chunkBytes?.count ?? 0,"awaitAck":!chunkAcked,
                "transferPending":BleLink.shared.bulkPending(type:chunkType,id:chunkId),
                "preparedOffsetM":handoff.pending.map{max(abs(x-$0.cx),abs(y-$0.cy))} ?? -1,
                "viewportOffsetM":confirmedCenter.map{max(abs(x-$0.x),abs(y-$0.y))} ?? -1,
                "confirmedCovered": confirmedCenter.map { MapCoveragePolicy.covers(x: x, y: y, cx: $0.x, cy: $0.y, kmh: max(120, kmh)) } ?? false])
        }
        var hdg = bearing
        // .200：低速（等红灯）时不再把朝向冻结成旧值。
        // 旧写法「kmh>=4 才更新 lastBearing，否则沿用旧值」在车速频繁归 0 时
        // 会让圆屏地图朝向长时间停在旧方向——这正是「定位不准」的直接观感来源。
        // 现在只要 bearing 有效就采用；无效才回退到上一个有效值。
        // .186：先把 bearing 归一到 0~360 再判断有效性。海外导航（WebMotor）的朝向
        // 用 atan2 路线几何计算，取值 -180~180；旧写法 `bearing >= 0` 会把西/西南向的
        // 负值当无效丢弃，#p 朝向冻结在旧值 → 圆屏小地图不随车头旋转。国内走高德
        // SDK course（恒 0~360）从未触发，海外必现。归一后负值也是有效朝向。
        if hdg.isFinite {
            hdg = hdg.truncatingRemainder(dividingBy: 360)
            if hdg < 0 { hdg += 360 }
        }
        if hdg.isFinite, hdg >= 0 { lastBearing = hdg } else if let lb = lastBearing { hdg = lb }
        BleLink.shared.send("#p,\(f.id),\(Int((x * 10).rounded())),\(Int((y * 10).rounded())),\(Int(hdg.isFinite ? hdg.rounded() : 0)),\(kmh)")
        // 0.16.2.240：国内样式 16/17/18 走 M04 3D 语义楼宇；海外样式 16/17/19 跳过 M04，统一走下方沿线预缓存 2D 底图 + 矢量 B3D1。
        if usesMapfc {
            if appActive {
                // 0.16.2.231：预缓存优先 tick（ACK 后前方有洞/每 3 帧触发）先 warm，
                // warm 没启动（无目标/门闸）则清标志同 tick 照常前景帧，绝不饿死前景。
                // 0.16.2.232 回归修复：.231 标志只在 warm 没启动时清零，成功启动后不清——
                // warm 连环取图（前方 4km/170m 约23帧、只入缓存不发送）饿死前景帧，
                // 车开出首帧覆盖后固件拦截，建筑整片消失（.230有楼/.231无楼）。
                // 改一次性触发 + 前景锚点位移超阈值/好帧超6s 时前景优先不插队。
                var warmed = false
                let fgStale = (mfcAnchor.map { hypot(x - $0.x, y - $0.y) >= 15.0 } ?? true)
                    || Date().timeIntervalSince(mfcLastGoodAt) > 6.0
                if mfcWarmPriority && !mfcBusy && !fgStale {
                    warmed = warmNextRouteMfc(frame: f, x: x, y: y, priority: true)
                    mfcWarmPriority = false
                } else if fgStale {
                    mfcWarmPriority = false
                }
                if !warmed {
                    maybePushMapfc(x: x, y: y, bearing: hdg, kmh: kmh)
                    warmNextRouteMfc(frame: f, x: x, y: y)
                }
                if enabled, !fetching,
                   (!haveChunk || hypot(x - chunkCx, y - chunkCy) > 600),
                   Date().timeIntervalSince(lastFetchFail) > 10 {
                    fetchChunk(f, x, y)
                }
                if ghostCoords != nil && ghostBytes == nil { encodeGhost() }
                checkResend()
                return
            } else {
                // 后台/锁屏：优先发沿线预缓存 M04 3D 帧（无需 GPU）；若无覆盖再发 #mfc,0 回退 2D
                if trySendCachedMfc(frameId: f.id, x: x, y: y, force: false) {
                    if enabled, !fetching,
                       (!haveChunk || hypot(x - chunkCx, y - chunkCy) > 600),
                       Date().timeIntervalSince(lastFetchFail) > 10 {
                        fetchChunk(f, x, y)
                    }
                    if ghostCoords != nil && ghostBytes == nil { encodeGhost() }
                    checkResend()
                    return
                } else {
                    mfcBgMissCount += 1
                    refreshMfcStatus()   // 0.16.2.231：未命中原因进 mfcStatus
                    // 0.16.2.226：有过好帧就不再 #mfc,0 清图（Apple 切后台地图消失）——
                    // 保留固件最后一帧，车出帧范围/超 90s 时固件自己退 2D；
                    // 同时走下方 2D 取图补底图。从未有帧才立即退 2D。
                    if mfcBgMissCount >= 3 && !mfcBgFallbackSent && mfcBytes == nil {
                        mfcBgFallbackSent = true
                        BleLink.shared.send("#mfc,0")
                    }
                    if enabled, !fetching,
                       (!haveChunk || hypot(x - chunkCx, y - chunkCy) > 600),
                       Date().timeIntervalSince(lastFetchFail) > 10 {
                        fetchChunk(f, x, y)
                    }
                }
            }
        }
        if ghostCoords != nil && ghostBytes == nil { encodeGhost() }
        // P3D 与瓦片（小地图）开关独立：瓦片关着也要推 P3D
        if !enabled { return }
        if Self.THEME_NO_BASEMAP.contains(Settings.shared.theme) {
            status = Settings.themeName(Settings.shared.theme) + "（无需底图）"; checkResend(); return
        }
        var node: RouteMapPlan.Node?
        var futureNode:RouteMapPlan.Node?
        if let maps = offlineMaps {
            routeProgress = maps.plan.progress(x: x, y: y, previous: routeProgress)
            let projected = maps.plan.at(routeProgress), index = maps.plan.displayTarget(progress: routeProgress, x: x, y: y, kmh: kmh)
            let preparationIndex=maps.plan.preparationTarget(progress:routeProgress,kmh:kmh)
            maps.update(preparationIndex,display:index)
            let candidate = maps.plan.nodes[index]
            if hypot(x - projected.x, y - projected.y) < 400,
               MapCoveragePolicy.covers(x: x, y: y, cx: candidate.x, cy: candidate.y, kmh: max(120, kmh), margin: 50) {
                node = candidate
                futureNode=maps.plan.nodes[preparationIndex]
            }
        }
        if let current=node {
            var relevant=[(x:current.x,y:current.y)]
            if let future=futureNode {relevant.append((x:future.x,y:future.y))}
            if handoff.discardObsolete(x:x,y:y,kmh:kmh,allowed:relevant) {
                MapPipelineTrace.event("staged-map-expired",["kmh":kmh])
            }
        }
        let confirmedCovered=confirmedCenter.map{MapCoveragePolicy.covers(x:x,y:y,cx:$0.x,cy:$0.y,kmh:max(120,kmh),margin:50)} ?? false
        let recovering=haveChunk && !confirmedCovered
        let distance = hypot(x - chunkCx, y - chunkCy)
        let refresh = chunkSat ? satRefresh(kmh: kmh) : REFRESH
        let satShortfall = satForwardShortfall(x:x,y:y,bearing:bearing,kmh:kmh)
        let changedNode = node.map { abs($0.x - chunkCx) >= 1 || abs($0.y - chunkCy) >= 1 } ?? false
        let needsCoverage = !satMode && coverageSource && !MapCoveragePolicy.covers(x: x, y: y, cx: chunkCx, cy: chunkCy, kmh: max(120, kmh), margin: 50)
        let prepareEarly = !satMode && coverageSource &&
            MapCoveragePolicy.needsRefresh(x: x, y: y, cx: chunkCx, cy: chunkCy, bearing: bearing, kmh: kmh)
        // A building pass must yield before movement leaves its base map. Cached bases can switch immediately.
        // 天地图无建筑二阶段；仅在高德且已出基础底图时按移动取消。
        // 0.16.2.136：样式16天地图源也会走高德建筑双截图，移动时同样要能打断，
        // 否则在途建筑提取阻塞新块 fetch（376 行 !fetching 门槛）→ 旧瓦片过期后补不上。
        if fetching, !satMode, let center = fetchingCenter,
           (fetchingBaseReady && (needsCoverage || changedNode) || !MapHandoffBuffer.mayPrepare(x:x,y:y,cx:center.x,cy:center.y)) {
            MapPipelineTrace.event("movement-cancel", ["serial": requestSerial, "baseReady": fetchingBaseReady, "needsCoverage": needsCoverage, "nextBlock": changedNode, "kmh": kmh])
            workToken.cancel(); requestSerial += 1; fetching = false
        }
        let isVecBld = (Settings.shared.theme == 19 || Settings.shared.theme == 1)
        let retryBuildings = (offlineMaps == nil || (isVecBld && !Settings.shared.overseasNav)) && canCaptureBuildings && (isVecBld || MapCoveragePolicy.mayCaptureBuildings(kmh:kmh)) && !chunkBuildingsComplete && Date().timeIntervalSince(lastBuildingTry) >= (isVecBld ? 2.5 : 10)
        // Preparation and display targets differ: a future block may be captured now,
        // then held until it covers the viewport and the previous ATT transfer finishes.
        let wanted = haveChunk && prepareEarly && !recovering ? (futureNode ?? node) : node
        let a = bearing * .pi / 180, ahead = kmh > 5 ? (satMode ? SAT_AHEAD : MapCoveragePolicy.lookahead(kmh: kmh, preferred: AHEAD)) : 0
        let targetX=wanted?.x ?? (x+sin(a)*ahead), targetY=wanted?.y ?? (y+cos(a)*ahead)
        let sameCurrent=haveChunk && abs(targetX-chunkCx)<1 && abs(targetY-chunkCy)<1
        let alreadyPrepared=handoff.contains(cx:targetX,cy:targetY,style:Settings.shared.theme)
        let needsMap = !haveChunk || distance > refresh || needsCoverage || changedNode || (prepareEarly && !sameCurrent) || retryBuildings || satShortfall
        var servedCache=false
        if needsMap,!alreadyPrepared {
            let cacheNode=wanted ?? RouteMapPlan.Node(x:(targetX/2).rounded(.toNearestOrEven)*2,y:(targetY/2).rounded(.toNearestOrEven)*2,distance:0)
            servedCache=useCachedMap(f,node:cacheNode)
            if !servedCache,!canCapture,!httpBasemap,!confirmedCovered,
               let nearby=RouteMapCache.shared.covering(frame:f,source:Settings.shared.overseasNav ? (100 + Settings.shared.overseasProviderRaw) : Settings.shared.mapSource,style:Settings.shared.theme,x:x,y:y,kmh:kmh) {
                acceptChunk(nearby.bytes,cx:nearby.node.x,cy:nearby.node.y,sat:false,type:Self.TYPE_RASTER,info:"复用附近已缓存底图",src:Settings.shared.overseasNav ? (100 + Settings.shared.overseasProviderRaw) : Settings.shared.mapSource)
                servedCache=true
            }
        }
        let satInFlight = satMode && haveChunk && !chunkAcked && BleLink.shared.bulkPending(type: Self.TYPE_RASTER, id: chunkId) && distance < 550
        let backoff = httpBasemap ? 6.0 : 15.0   // HTTP 瓦片失败重试更快
        if canCapture,!servedCache,!fetching && !satInFlight && handoff.pending == nil && !alreadyPrepared && needsMap && Date().timeIntervalSince(lastFetchFail) > backoff {
            fetchChunk(f,targetX,targetY,node:wanted)
        }
        if !canCapture,needsMap,!servedCache,!confirmedCovered {
            status="此处底图尚未缓存，保留已有地图；回前台补充"
        }
        warmSatelliteAhead(f,x:x,y:y,bearing:bearing)
        tryUpgradeBuildings();checkResend()
    }
    private func roofDeliveryAllowed(_ bytes:Data,cx:Double,cy:Double)->Bool {
        guard haveChunk,chunkAcked,let p=pose,let center=confirmedCenter,
              abs(center.x-chunkCx)<1,abs(center.y-chunkCy)<1 else {return false}
        let seconds=MapCoveragePolicy.remainingSeconds(x:p.x,y:p.y,cx:center.x,cy:center.y,
            kmh:p.kmh,bearing:lastBearing,plan:offlineMaps?.plan,progress:routeProgress)
        let candidateSeconds=MapCoveragePolicy.remainingSeconds(x:p.x,y:p.y,cx:cx,cy:cy,
            kmh:p.kmh,bearing:lastBearing,plan:offlineMaps?.plan,progress:routeProgress)
        guard seconds>0,candidateSeconds>0 else {return false}
        // Admission and in-flight protection reserve the same essential-road
        // budget, including a new centre. Roof bytes are never a road reserve.
        let reserve=max(chunkRoadBytes,handoff.pending?.roadBytes ?? 0)
        return MapDeliveryPolicy.roofsFit(kmh:p.kmh,bytes:bytes.count,rate:BleLink.shared.mapBytesPerSecond,
            coverageSeconds:min(seconds,candidateSeconds),nextBaseBytes:reserve)
    }
    /// A detail transfer begun while stopped must yield if departure makes its
    /// remaining bytes unsafe. Restore the genuinely acknowledged base state;
    /// do not claim the abandoned building packet was received.
    private func protectBaseDuringRoofTransfer() {
        guard !chunkAcked,let saved=upgradeBase,let p=pose else {return}
        let remaining=BleLink.shared.mapPayloadRemaining(id:chunkId)
        guard remaining>0 else {return} // Already awaiting K: let bounded receipt recovery finish.
        let old=saved.packet
        let seconds=MapCoveragePolicy.remainingSeconds(x:p.x,y:p.y,cx:old.cx,cy:old.cy,
            kmh:p.kmh,bearing:lastBearing,plan:offlineMaps?.plan,progress:routeProgress)
        let candidateSeconds=MapCoveragePolicy.remainingSeconds(x:p.x,y:p.y,cx:chunkCx,cy:chunkCy,
            kmh:p.kmh,bearing:lastBearing,plan:offlineMaps?.plan,progress:routeProgress)
        let reserve=max(old.roadBytes,handoff.pending?.roadBytes ?? 0)
        guard min(seconds,candidateSeconds)<=0 || !MapDeliveryPolicy.roofsFit(kmh:p.kmh,bytes:remaining,
            rate:BleLink.shared.mapBytesPerSecond,coverageSeconds:min(seconds,candidateSeconds),nextBaseBytes:reserve) else {return}
        MapPipelineTrace.event("roof-yield",["id":chunkId,"bytes":remaining,"kmh":p.kmh])
        if let bytes=chunkBytes,RasterPacket.isBuilding(bytes) {
            deferredRoofs = .init(bytes:bytes,cx:chunkCx,cy:chunkCy,sat:chunkSat,type:chunkType,info:"暂缓建筑包",source:Settings.shared.mapSource,style:chunkStyle ?? Settings.shared.theme)
        }
        BleLink.shared.cancelMapTransfers()
        chunkBytes=old.bytes;chunkRoadBytes=old.roadBytes;chunkCx=old.cx;chunkCy=old.cy;chunkId=saved.id
        chunkType=old.type;chunkSat=old.sat;chunkStyle=old.style
        chunkAcked=true;chunkBuildingsComplete=RasterPacket.isBuilding(old.bytes)
        confirmedCenter=(old.cx,old.cy);upgradeBase=nil;lastRoofUpgradeProbe=Date()
        status="保留已确认底图，优先准备前方道路";chunkInfo="地图块 #\(chunkId)：已确认底图"
    }
    private func tryUpgradeBuildings() {
        guard enabled,buildingMode,haveChunk,chunkAcked,!chunkBuildingsComplete,!fetching,
              BleLink.shared.isReady,!BleLink.shared.bulkPending,
              Date().timeIntervalSince(lastRoofUpgradeProbe)>=2 else {return}
        lastRoofUpgradeProbe=Date()
        let saved=deferredRoofs.flatMap{p -> MapHandoffBuffer.Packet? in
            p.style==Settings.shared.theme && abs(p.cx-chunkCx)<1 && abs(p.cy-chunkCy)<1 ? p:nil
        }
        let candidate:MapHandoffBuffer.Packet?
        if let saved=saved {candidate=saved}
        else if let maps=offlineMaps,let node=maps.plan.nodes.first(where:{abs($0.x-chunkCx)<1 && abs($0.y-chunkCy)<1}),
                let bytes=maps.read(node),RasterPacket.isBuilding(bytes) {
            candidate = .init(bytes:bytes,cx:node.x,cy:node.y,sat:false,type:Self.TYPE_RASTER,info:"沿线建筑包",source:Settings.shared.mapSource,style:Settings.shared.theme)
        } else {candidate=nil}
        guard let candidate=candidate else {return}
        guard Settings.shared.theme == 19 || roofDeliveryAllowed(candidate.bytes,cx:candidate.cx,cy:candidate.cy) else {
            MapPipelineTrace.event("roof-deferred",["bytes":candidate.bytes.count,"kmh":pose?.kmh ?? 0,"rate":BleLink.shared.mapBytesPerSecond ?? 0]);return
        }
        MapPipelineTrace.event("roof-upgrade",["bytes":candidate.bytes.count,"kmh":pose?.kmh ?? 0,"rate":BleLink.shared.mapBytesPerSecond ?? 0])
        acceptChunk(candidate.bytes,cx:candidate.cx,cy:candidate.cy,sat:candidate.sat,type:candidate.type,info:candidate.info,src:candidate.source)
    }
    private func acceptVectorChunk(_ data: Data, cx: Double, cy: Double, info: String) {
        let style = Settings.shared.theme
        guard enabled, !Self.THEME_NO_BASEMAP.contains(style) else { return }
        haveChunk = true; chunkSat = false; chunkCx = cx; chunkCy = cy
        chunkStyle = style; chunkType = Self.TYPE_CHUNK
        chunkBytes = data; chunkRoadBytes = data.count
        chunkBuildingsComplete = (Settings.shared.overseasNav || !(style == 1 || style == 19))
        chunkAcked = false; chunkResendN = 0
        netBytes = data; netKey = "mvt-\(frame?.id ?? 0)-\(Int(cx.rounded()))-\(Int(cy.rounded()))-\(style)"
        netId = 1 + (netId % 127)
        chunkId = netId
        netAcked = false; netResendN = 0
        let kb = String(format: "%.1f", Double(data.count) / 1024.0)
        status = "全矢量地图已就绪（\(kb) KB）"
        chunkInfo = "矢量块 #\(netId)：\(info)，\(kb) KB"
        flushType1Queue()
        if usesOverseasBld3D {
            sendOverseasMvtBld3D(cx: cx, cy: cy)
        }
    }

    private func acceptChunk(_ incoming: Data, cx: Double, cy: Double, sat: Bool, type: Int, info: String, src: Int) {
        guard enabled, !Self.THEME_NO_BASEMAP.contains(Settings.shared.theme) else { return }
        let kmh=pose?.kmh ?? 0
        let isVecBld = (Settings.shared.theme == 19 || Settings.shared.theme == 1)
        let incomingHasBld = RasterPacket.isBuilding(incoming)
        if buildingMode,incomingHasBld {
            deferredRoofs = .init(bytes:incoming,cx:cx,cy:cy,sat:sat,type:type,info:info,source:src,style:Settings.shared.theme)
        }
        // 0.16.2.257：样式 1/19 地面层已改全矢量，建筑独立走 ~14KB B3D1 矢量包（bulk type 1），首帧/高速/导航全程瞬出建筑轮廓
        let allowRoofs = !isVecBld && buildingMode && roofDeliveryAllowed(incoming,cx:cx,cy:cy)
        let styled = sat ? incoming : MapStyleTransfer.adapt(incoming, style: Settings.shared.theme)
        let b=allowRoofs ? styled:MapDeliveryPolicy.compactBase(styled)
        if !isVecBld, b.count<incoming.count {
            MapPipelineTrace.event("map-base-priority",["beforeBytes":incoming.count,"bytes":b.count,"kmh":kmh])
            if kmh>=60 {buildingInfo="高速行驶优先保证底图，稍后补充建筑"}
        }
        guard sat || MapStyleTransfer.matches(b,style:Settings.shared.theme) else {return}
        guard !(src == Self.SRC_AMAP || src == Self.SRC_TDT) || Settings.shared.theme != 1 || RasterPacket.hasMapContent(b) else {
            status="底图尚未准备完整，保留已有地图";return
        }
        let complete = isVecBld ? (Settings.shared.overseasNav || incomingHasBld) : (usesOverseasBld3D ? true : RasterPacket.isBuilding(b))
        // 0.16.2.136：若旧包已 ACK 且发送超过 RESEND 仍无新确认，视为固件侧丢失，允许底图替换。
        let ackLost = haveChunk && chunkAcked && Date().timeIntervalSince(chunkSentAt) > 8.0
        if haveChunk,chunkType==type,chunkSat==sat,chunkBuildingsComplete,!complete,
           abs(cx-chunkCx)<1,abs(cy-chunkCy)<1, !ackLost {
            // A repeated base callback is not a newer building observation.
            // Preserve already-delivered or in-flight detail at the same location.
            MapPipelineTrace.event("roof-downgrade-blocked",["id":chunkId]);return
        }
        if haveChunk, chunkType == type, chunkSat == sat, abs(cx - chunkCx) < 1, abs(cy - chunkCy) < 1,
           !complete, !chunkAcked, Date().timeIntervalSince(chunkSentAt) <= 8.0 {
            MapPipelineTrace.event("base-kept-inflight", ["id": chunkId])
            return
        }
        // The complete incoming detail packet was budgeted; do not inflate it
        // by carrying extra roofs from an older map after that decision.
        let displayBytes = b
        if isVecBld, incomingHasBld, haveChunk, chunkType == type, chunkSat == sat,
           abs(cx - chunkCx) < 1, abs(cy - chunkCy) < 1, displayBytes == chunkBytes {
            chunkBuildingsComplete = true
            bld3dSourcePacket = incoming
            if deferredRoofs?.cx == cx, deferredRoofs?.cy == cy { deferredRoofs = nil }
            status = Settings.shared.theme == 19 ? "立体 3D 建筑已就绪" : "矢量建筑轮廓已就绪"
            chunkInfo = "地图块 #\(chunkId)：\(info)，\(b.count / 1024) KB"
            sendBld3D(incoming)
            return
        }
        if haveChunk, chunkType == type, chunkSat == sat, abs(cx - chunkCx) < 1, abs(cy - chunkCy) < 1,
           displayBytes == chunkBytes, chunkAcked {
            // Cached base then screenshot base often encode the exact same map.
            // Keep the transfer ID so the second callback cannot invalidate fragments already received.
            chunkBuildingsComplete = chunkBuildingsComplete || complete
            return
        }
        let transferPending = haveChunk && !chunkAcked && BleLink.shared.bulkPending(type:chunkType,id:chunkId)
        let outsideView = pose.map { !sat && (src == Self.SRC_AMAP || src == Self.SRC_TDT) && !MapCoveragePolicy.covers(x:$0.x,y:$0.y,cx:cx,cy:cy,kmh:max(120,$0.kmh),margin:50) } ?? false
        if transferPending || outsideView {
            if pose.map({MapHandoffBuffer.mayPrepare(x:$0.x,y:$0.y,cx:cx,cy:cy)}) ?? true {
                // Keep cached roofs until the packet actually becomes displayable.
                // A premature compact-only stage forces a second raster decode even
                // when the full packet later fits the measured delivery window.
                handoff.stage(.init(bytes:incoming,cx:cx,cy:cy,sat:sat,type:type,info:info,source:src,style:Settings.shared.theme))
                MapPipelineTrace.event("map-staged",["transferPending":transferPending,"outsideView":outsideView])
            }
            return
        }
        if handoff.contains(cx:cx,cy:cy,style:Settings.shared.theme) {handoff.clear()}
        if !isVecBld, !usesOverseasBld3D, complete, haveChunk, chunkAcked,
           abs(cx - chunkCx) < 1, abs(cy - chunkCy) < 1, let previous = chunkBytes {
            upgradeBase=(.init(bytes:previous,cx:chunkCx,cy:chunkCy,sat:chunkSat,type:chunkType,info:"已确认底图",source:src,style:chunkStyle ?? Settings.shared.theme),chunkId)
        } else {upgradeBase=nil}
        chunkBytes = displayBytes
        chunkRoadBytes=MapDeliveryPolicy.compactBase(displayBytes).count
        chunkStyle=Settings.shared.theme
        chunkBuildingsComplete = complete
        bld3dSourcePacket = (isVecBld && incomingHasBld) ? incoming : nil
        if complete,deferredRoofs?.cx==cx,deferredRoofs?.cy==cy {deferredRoofs=nil}
        haveChunk = true; chunkSat = sat; chunkCx = cx; chunkCy = cy
        nextChunkId = (nextChunkId + 1) & 0xFF;chunkId=nextChunkId;chunkType = type; chunkAcked = false;chunkResendN = 0
        status = complete ? "高德建筑底图已就绪" : "地图已就绪"
        chunkInfo = "地图块 #\(chunkId)：\(info)，\(b.count / 1024) KB" + (buildingMode && !complete ? "（建筑尚未完成，显示普通底图）" : "")
        sendChunk()
    }
    private func useCachedMap(_ f:MapGeo.Frame,node:RouteMapPlan.Node)->Bool {
        guard !satMode,!Self.THEME_NO_BASEMAP.contains(Settings.shared.theme) else {return false}
        // 0.16.2.260：全矢量地面样式（Beeline/罪恶都市/立体3D/海外晨昏）在线时优先直取原生 MVT 矢量路网，不被旧栅格缓存截胡
        if isVectorGroundStyle && canCapture { return false }
        // 0.16.2.136：未确认的旧包不能挡住缓存刷新（固件丢 K 后靠这里补发）
        if haveChunk,chunkAcked,chunkStyle==Settings.shared.theme,chunkBuildingsComplete,abs(chunkCx-node.x)<1,abs(chunkCy-node.y)<1 {return true}
        let src=Settings.shared.overseasNav ? (100 + Settings.shared.overseasProviderRaw) : Settings.shared.mapSource,style=Settings.shared.theme
        let roofs=buildingMode ? readMapCache(f,source:src,buildings:true,node:node,style:style):nil
        if (style == 19 || style == 1), !Settings.shared.overseasNav, roofs == nil, haveChunk, chunkStyle == style, !chunkBuildingsComplete,
           abs(chunkCx - node.x) < 1, abs(chunkCy - node.y) < 1, canCaptureBuildings {
            return false
        }
        guard let bytes=roofs ?? readMapCache(f,source:src,buildings:false,node:node,style:style) else {return false}
        acceptChunk(bytes,cx:node.x,cy:node.y,sat:false,type:Self.TYPE_RASTER,info:"沿线缓存底图",src:src)
        MapPipelineTrace.event("cache-map-selected",["buildings":RasterPacket.isBuilding(bytes),"bytes":bytes.count])
        return true
    }
    /// 0.16.2.259：海外严格按当前所选源读缓存（禁止 Google 101 跨读 Apple 100 缓存导致选 Google 仍出 Apple 原版图）。
    private func readMapCache(_ f: MapGeo.Frame, source: Int, buildings: Bool,
                              node: RouteMapPlan.Node, style: Int) -> Data? {
        RouteMapCache.shared.read(frame: f, source: source, buildings: buildings, node: node, style: style)
    }
    private func fetchChunk(_ f: MapGeo.Frame, _ requestedX: Double, _ requestedY: Double, node: RouteMapPlan.Node? = nil) {
        let cacheNode=node ?? RouteMapPlan.Node(x:(requestedX/2).rounded(.toNearestOrEven)*2,y:(requestedY/2).rounded(.toNearestOrEven)*2,distance:0)
        let cx=cacheNode.x,cy=cacheNode.y
        // Cached maps are independent of screenshot jobs and their failure backoff.
        if !canCapture { _=useCachedMap(f,node:cacheNode);return }
        fetching = true; status = "正在准备附近地图…"; requestSerial += 1
        if Settings.shared.overseasNav {
            overseasDiag = "正在获取海外底图（\(Settings.shared.overseasProvider.label)）…"
            if usesOverseasBld3D {
                BleLink.shared.send("#mfc,2")
                // 0.16.2.248：海外 3D 建筑与 2D 底图并行预拉取，不再等底图下载完才开始查楼，大幅缩短出楼等待
                sendOverseasMvtBld3D(cx: cx, cy: cy)
            }
        }
        fetchingCenter = (cx, cy); fetchingBaseReady = false
        let serial = requestSerial
        MapPipelineTrace.event("fetch-start", ["serial": serial, "buildings": buildingMode, "source": Settings.shared.mapSource])
        workToken.cancel(); let token = MapWorkToken(); workToken = token
        let overseas = Settings.shared.overseasNav
        let src = overseas ? (100 + Settings.shared.overseasProviderRaw) : Settings.shared.mapSource
        let sat = satMode, style = Settings.shared.theme
        // 0.16.2.257：国内样式 1「罪恶都市」与样式 19「立体城市3D」均即时提取当前视口矢量建筑（不再因导航有路线 node != nil 而跳过建筑提取！）
        let isVecBldStyle = (style == 19 || style == 1)
        let buildings = (overseas || isVecBldStyle || node == nil) && canCaptureBuildings && (overseas || isVecBldStyle || MapCoveragePolicy.mayCaptureBuildings(kmh: pose?.kmh ?? 0))
        let wantOverseasMvtGround = overseas && (style == 20 || style == 1 || style == 16 || style == 19)
        let wantDomesticMvtGround = !overseas && (style == 20 || style == 1 || style == 19)
        let half = HALF, satHalf = SAT_HALF
        let tdtKey = Settings.shared.tdtKeyInUse        // 主线程取值，后台只做网络/编码
        let canUseSdkSat = appActive
        // 0.16.2.177/236：国内样式 16/17/18 始终、样式 19 锁屏且无天地图 Key 缓存未命中时的 2D 兜底走免 Key 高德 HTTP 瓦片
        let amapHttpFallback = !overseas && (Self.THEME_M04.contains(style) || (style == 19 && !appActive && tdtKey.isEmpty))
        let tdtFallback = lockscreenHttpFallback && !amapHttpFallback
        let baseSrc = tdtFallback ? Self.SRC_TDT : src
        // Cached packets can be read and sent even when iOS has suspended graphics rendering.
        let cachedBld = buildingMode ? readMapCache(f,source:src,buildings:true,node:cacheNode,style:style) : nil
        let cached = cachedBld ?? readMapCache(f,source:src,buildings:false,node:cacheNode,style:style)
        if let cached = cached, !sat, !wantDomesticMvtGround, !wantOverseasMvtGround {
            acceptChunk(cached, cx: cx, cy: cy, sat: false, type: Self.TYPE_RASTER, info: "沿线离线包", src: src)
            fetchingBaseReady = true
            if !buildings || RasterPacket.isBuilding(cached) || !canCaptureBuildings { fetching = false; return }
            // A cached base is usable immediately, but must not suppress building extraction.
        }
        if buildings { lastBuildingTry = Date() }
        if !canCapture {
            fetching = false
            if buildingMode && !appActive {
                buildingInfo = "回到 App 前台继续提取建筑；已保存底图仍可使用"
            }
            return
        }
        // 锁屏：可继续天地图 HTTP 底图，但禁止建筑提取（上面 buildings 已为 false）
        if buildingMode && !buildings && !appActive {
            buildingInfo = tdtFallback
                ? "锁屏改用天地图网络底图（无楼块）；回前台恢复高德底图与建筑轮廓"
                : "锁屏只用已缓存地图包；回前台再提取高德建筑轮廓"
        } else if !appActive && !satMode && cached == nil {
            // 锁屏且没有天地图 Key：高德截图取不到，只能靠沿线缓存
            if Settings.shared.mapSource == Self.SRC_AMAP && Settings.shared.tdtKeyInUse.isEmpty {
                buildingInfo = "锁屏无法取高德底图：配置天地图 Key 或把地图来源切到天地图（musicA.150 样式 15/16 推荐）"
            }
        }
        worker.async {
            var bytes: Data?, type = Self.TYPE_RASTER, gotSat = false, errorText = "", info = "", storeSrc = src
            do {
                if token.isCancelled { throw MapProcessingError.cancelled }
                if overseas {
                    // 0.16.2.260：海外全矢量样式（20 Beeline / 1 罪恶都市 / 16 晨昏双景 / 19 立体城市3D）全量保留支路/街巷（includeMinorRoads: true），告别 Beeline 街网空荡
                    if wantOverseasMvtGround {
                        let mvt = OverseasMvtBuildings.fetchVectorGround(
                            frame: f, cx: cx, cy: cy, half: 1100.0,
                            includePolys: style != 20,
                            includeMinorRoads: true,
                            maxBytes: 36_000, maxFeat: 900,  // 0.16.2.266 帧率减负：要素/字节上限下调，固件每帧少画约 1/4 段
                            gcjShift: false,
                            shouldCancel: { token.isCancelled })
                        if let vecData = mvt.data {
                            bytes = vecData
                            type = Self.TYPE_CHUNK
                            gotSat = false
                            info = "原生矢量(\(mvt.source))·\(mvt.features)要素"
                        }
                    }
                    if bytes == nil {
                        let r = try OverseasRaster.build(f, cx: cx, cy: cy,
                            provider: Settings.shared.overseasProvider,
                            style: style,
                            includeBuildings: buildings,
                            shouldCancel: { token.isCancelled })
                        bytes = r.packet
                        gotSat = sat
                        storeSrc = 100 + r.used.rawValue
                        let noteSeg = r.fallbackNote.map { "（\($0)）" } ?? ""
                        info = "\(r.used.label)·\(Settings.themeName(style))\(RasterPacket.isBuilding(r.packet) ? "·3D建筑" : "")\(noteSeg)"
                    }
                } else if sat {
                    // 0.16.2.256：国内卫星图三级零盲区兜底：天地图 img_w（已填 Key）→ 免 Key 高德 HTTP 卫星（锁屏可用）→ 高德 SDK 卫星（前台）
                    var satRes: Data?
                    var satErr = ""
                    if !tdtKey.isEmpty {
                        do {
                            satRes = try TdtRaster.buildSat(f, cx: cx, cy: cy, half: satHalf, key: tdtKey).bytes
                            info = "天地图卫星图（img_w）"
                        } catch {
                            satErr = "天地图：\(error.localizedDescription)"
                        }
                    }
                    if satRes == nil {
                        do {
                            let r = try TdtRaster.buildAmapHttpSat(f, cx: cx, cy: cy, half: satHalf, shouldCancel: { token.isCancelled })
                            satRes = r.bytes
                            info = "高德高清卫星图（\(r.tiles) 瓦片，缓存 \(r.fromCache)）"
                        } catch {
                            if let e = error as? MapProcessingError, case .cancelled = e { throw error }
                            satErr += (satErr.isEmpty ? "" : "；") + "高德HTTP卫星：\(error.localizedDescription)"
                        }
                    }
                    if satRes == nil && canUseSdkSat {
                        satRes = try AmapSdkRaster.build(f, cx: cx, cy: cy, includeBuildings: false,
                                                         shouldCancel: { token.isCancelled }, satellite: true, style: 10).bytes
                        info = "高德 SDK 卫星图"
                    }
                    guard let finalSat = satRes else {
                        throw TdtRaster.Fail(satErr.isEmpty ? "卫星图获取失败" : satErr)
                    }
                    bytes = finalSat
                    gotSat = true
                } else if wantDomesticMvtGround {
                    // 0.16.2.260：国内全矢量样式（20 Beeline / 1 罪恶都市 / 19 立体城市3D）三级无缝管线：
                    // Tier 1：直取 OpenFreeMap/VersaTiles 原生 MVT 矢量路网+绿地+水系（自动 GCJ-02 零偏移，0.7s 极速出全城笔直道路，锁屏可用）；
                    //         罪恶都市/立体3D 同步并行/紧接补发高德 z17 锐利建筑 B3D1（不拍慢速 1200² 2D 底图）；
                    // Tier 2：若 MVT 离线/受限，瞬切免 Key 高德 wprd0x 无字高清瓦片（style=7&scl=2&ltype=3 z15 仅 9 瓦片）+ 矢量化；
                    // Tier 3：最终兜底高德 SDK 1024pt 截图。
                    let mvt = OverseasMvtBuildings.fetchVectorGround(
                        frame: f, cx: cx, cy: cy, half: 1100.0,
                        includePolys: style != 20,
                        includeMinorRoads: true,
                        maxBytes: 36_000, maxFeat: 900,  // 0.16.2.266 帧率减负：要素/字节上限下调，固件每帧少画约 1/4 段
                        gcjShift: true,
                        shouldCancel: { token.isCancelled })
                    if let vecData = mvt.data {
                        let vecInfo = "国内原生矢量(\(mvt.source))·\(mvt.features)要素"
                        DispatchQueue.main.async {
                            guard serial == self.requestSerial, !token.isCancelled else { return }
                            self.fetchingBaseReady = true
                            self.acceptVectorChunk(vecData, cx: cx, cy: cy, info: vecInfo)
                            if let cb = cachedBld, (style == 1 || style == 19) {
                                self.chunkBuildingsComplete = true
                                self.bld3dSourcePacket = cb
                                self.sendBld3D(cb)
                            }
                        }
                        if (style == 1 || style == 19), buildings, cachedBld == nil, canUseSdkSat, !token.isCancelled {
                            if let bldPkt = try? AmapSdkRaster.captureBuildingsOnly(f, cx: cx, cy: cy, style: style, shouldCancel: { token.isCancelled }, onBuildingStatus: { message in
                                DispatchQueue.main.async {
                                    if serial == self.requestSerial && !token.isCancelled { self.buildingInfo = message }
                                }
                            }) {
                                try? RouteMapCache.shared.store(bldPkt, frame: f, source: src, node: cacheNode, style: style)
                                DispatchQueue.main.async {
                                    guard serial == self.requestSerial, !token.isCancelled, self.enabled else { return }
                                    self.chunkBuildingsComplete = true
                                    self.bld3dSourcePacket = bldPkt
                                    self.sendBld3D(bldPkt)
                                }
                            }
                        }
                        DispatchQueue.main.async {
                            guard serial == self.requestSerial, !token.isCancelled else { return }
                            self.fetching = false
                        }
                        return
                    }
                    // Tier 2：免 Key 高德 wprd0x 无字高清瓦片（9 张 512² 瓦片，国内 CDN 0.4s 必达）
                    if let r = try? TdtRaster.buildAmapHttp(f, cx: cx, cy: cy, half: half) {
                        let basePacket = MapStyleTransfer.adapt(r.bytes, style: style)
                        try? RouteMapCache.shared.store(basePacket, frame: f, source: src, node: cacheNode, style: style)
                        info = "高德无字高清路网（\(r.tiles) 瓦片，缓存 \(r.fromCache)）"
                        DispatchQueue.main.async {
                            if serial == self.requestSerial && !token.isCancelled {
                                self.fetchingBaseReady = true
                                self.acceptChunk(basePacket, cx: cx, cy: cy, sat: false, type: Self.TYPE_RASTER, info: info, src: src)
                            }
                        }
                        if buildings, canUseSdkSat, (style == 1 || style == 19) {
                            let hybrid = try AmapSdkRaster.overlayBuildings(onto: basePacket, frame: f, style: style, shouldCancel: { token.isCancelled }, onBuildingStatus: { message in
                                DispatchQueue.main.async {
                                    if serial == self.requestSerial && !token.isCancelled { self.buildingInfo = message }
                                }
                            })
                            bytes = hybrid.bytes
                            if RasterPacket.isBuilding(hybrid.bytes) { info = "高德无字高清路网 + z17 建筑轮廓" }
                        } else {
                            bytes = basePacket
                        }
                    } else if let cached {
                        bytes = cached
                        info = "沿线离线包"
                    } else {
                        bytes = try AmapSdkRaster.build(f, cx: cx, cy: cy, includeBuildings: buildings, shouldCancel: { token.isCancelled }, onBaseReady: { base in
                            try? RouteMapCache.shared.store(base, frame: f, source: src, node: cacheNode, style: style)
                            DispatchQueue.main.async {
                                if serial == self.requestSerial && !token.isCancelled {
                                    self.fetchingBaseReady = true
                                    self.acceptChunk(base, cx: cx, cy: cy, sat: false, type: Self.TYPE_RASTER, info: "高德无字底图，2 米/像素", src: src)
                                }
                            }
                        }, onBuildingStatus: { message in
                            DispatchQueue.main.async {
                                if serial == self.requestSerial && !token.isCancelled { self.buildingInfo = message }
                            }
                        }, style: style, preparedBase: cached).bytes
                        info = "高德无字底图，2 米/像素"
                    }
                } else if amapHttpFallback {
                    let r = try TdtRaster.buildAmapHttp(f, cx: cx, cy: cy, half: half)
                    let basePacket = MapStyleTransfer.adapt(r.bytes, style: style)
                    info = "高德 HTTP 2D 兜底（\(r.tiles) 瓦片，缓存 \(r.fromCache)）"
                    bytes = basePacket
                } else if src == Self.SRC_TDT || tdtFallback {
                    // 底图：天地图 vec_w；可选叠高德建筑（仅 buildings==true / 前台）
                    // TDT always emits classified flags=2000 — adapt for style 0/5 before match/store.
                    let baseCached = RouteMapCache.shared.read(frame: f, source: baseSrc, buildings: false, node: cacheNode, style: style)
                        ?? (cached.flatMap { RasterPacket.isBuilding($0) ? nil : $0 })
                    let basePacket: Data
                    if let baseCached, RasterPacket.valid(baseCached) {
                        basePacket = MapStyleTransfer.adapt(baseCached, style: style)
                        info = "天地图缓存底图"
                    } else {
                        let r = try TdtRaster.build(f, cx: cx, cy: cy, half: half, key: tdtKey)
                        basePacket = MapStyleTransfer.adapt(r.bytes, style: style)
                        info = "天地图 vec_w（\(r.tiles) 瓦片，缓存 \(r.fromCache)）"
                    }
                    try? RouteMapCache.shared.store(basePacket, frame: f, source: baseSrc, node: cacheNode, style: style)
                    DispatchQueue.main.async {
                        if serial == self.requestSerial && !token.isCancelled {
                            self.fetchingBaseReady = true
                            self.acceptChunk(basePacket, cx: cx, cy: cy, sat: false, type: Self.TYPE_RASTER, info: info, src: src)
                        }
                    }
                    if buildings {
                        let hybrid = try AmapSdkRaster.overlayBuildings(onto: basePacket, frame: f, style: style, shouldCancel: { token.isCancelled }, onBuildingStatus: { message in
                            DispatchQueue.main.async {
                                if serial == self.requestSerial && !token.isCancelled { self.buildingInfo = message }
                            }
                        })
                        bytes = hybrid.bytes
                        if RasterPacket.isBuilding(hybrid.bytes) { info = "天地图底图 + 高德建筑轮廓" }
                    } else {
                        bytes = basePacket
                    }
                } else if src == Self.SRC_AMAP {
                    bytes = try AmapSdkRaster.build(f, cx: cx, cy: cy, includeBuildings: buildings, shouldCancel: { token.isCancelled }, onBaseReady: { base in
                        try? RouteMapCache.shared.store(base, frame: f, source: src, node: cacheNode, style: style)
                        DispatchQueue.main.async {
                            if serial == self.requestSerial && !token.isCancelled {
                                self.fetchingBaseReady = true
                                self.acceptChunk(base, cx: cx, cy: cy, sat: false, type: Self.TYPE_RASTER, info: "高德无字底图，2 米/像素", src: src)
                            }
                        }
                    }, onBuildingStatus: { message in
                        DispatchQueue.main.async {
                            if serial == self.requestSerial && !token.isCancelled { self.buildingInfo = message }
                        }
                    }, style: style,preparedBase:cached).bytes
                    info = "高德无字底图，2 米/像素"
                } else {
                    throw TdtRaster.Fail("未知地图来源 \(src)")
                }
                if let packet = bytes, !sat, type == Self.TYPE_RASTER, !token.isCancelled {
                    try? RouteMapCache.shared.store(packet, frame: f, source: storeSrc, node: cacheNode, style: style)
                }
            } catch { errorText = error.localizedDescription }
            DispatchQueue.main.async {
                guard serial == self.requestSerial, !token.isCancelled else { return }
                self.fetching = false
                guard let packet = bytes else {
                    self.lastFetchFail = Date();self.status = "地图准备失败，保留已有地图：\(errorText)"
                    if Settings.shared.overseasNav {
                        self.overseasDiag = "海外底图失败：\(errorText)"
                    }
                    MapSampleReport.shared.failIfWaiting("本次取图未完成，请保持 App 前台后重试。");return
                }
                if Settings.shared.overseasNav {
                    let kb = String(format: "%.1f", Double(packet.count) / 1024.0)
                    self.overseasDiag = "海外地图已生成 \(kb) KB：\(info)"
                }
                if type == Self.TYPE_CHUNK {
                    self.acceptVectorChunk(packet, cx: cx, cy: cy, info: info)
                } else {
                    self.acceptChunk(packet, cx: cx, cy: cy, sat: gotSat, type: type, info: info, src: src)
                }
            }
        }
    }

    private func flushPreparedMap() {
        guard enabled,let p=pose else {return}
        let blocked=haveChunk && !chunkAcked && BleLink.shared.bulkPending(type:chunkType,id:chunkId)
        if let next=handoff.take(x:p.x,y:p.y,kmh:p.kmh,style:Settings.shared.theme,transferPending:blocked) {
            acceptChunk(next.bytes,cx:next.cx,cy:next.cy,sat:next.sat,type:next.type,info:next.info,src:next.source)
        }
    }
    /// 0.16.2.257：Bulk Type 1 严格串行调度（先传矢量底图 id 1..127，ACK 后立即续传 B3D1 建筑 id 128..255，杜绝同通道抢占覆盖）
    @discardableResult
    private func flushType1Queue() -> Bool {
        guard BleLink.shared.isReady, !BleLink.shared.bulkPending(type: Self.TYPE_CHUNK) else { return false }
        if isVectorGroundStyle, let nb = netBytes, !netAcked {
            if BleLink.shared.sendBulk(type: Self.TYPE_CHUNK, id: netId, data: nb, prio: 6) {
                netSentAt = Date()
                chunkSentAt = Date()
                return true
            }
            return false
        }
        if usesVecBld3D, let b3d = bld3dBytes, !bld3dAcked {
            if BleLink.shared.sendBulk(type: Self.TYPE_CHUNK, id: bld3dId, data: b3d, prio: 4) {
                bld3dSentAt = Date()
                return true
            }
        }
        return false
    }

    @discardableResult
    private func sendChunk() -> Bool {
        guard let b = chunkBytes, enabled, !Self.THEME_NO_BASEMAP.contains(Settings.shared.theme), chunkStyle == Settings.shared.theme else { return false }
        // 0.16.2.257：全矢量风格（Beeline 20 / 罪恶都市 1 / 立体城市3D 19 / 海外晨昏双景 18）：
        // 若已是原生矢量块（TYPE_CHUNK）直接走 Type 1 串行队列；若为国内语义栅格则本地矢量化后发 15~35KB 矢量块（大幅提速省带宽）。
        if isVectorGroundStyle {
            if chunkType == Self.TYPE_CHUNK {
                let queued = flushType1Queue()
                if usesOverseasBld3D { sendOverseasMvtBld3D(cx: chunkCx, cy: chunkCy) }
                return queued
            }
            sendRoadNet(b)
            if usesOverseasBld3D {
                sendOverseasMvtBld3D(cx: chunkCx, cy: chunkCy)
            } else if usesVecBld3D, let srcPkt = bld3dSourcePacket {
                sendBld3D(srcPkt)
            }
            return true
        }
        let wire = BleLink.shared.buildingsSupported ? b : RasterPacket.forLegacy(b)
        MapPipelineTrace.packet(wire, type: chunkType, id: chunkId, ready: BleLink.shared.isReady)
        let prio = (usesMapfc && (!chunkAcked || !appActive)) ? 10 : -1
        let queued = BleLink.shared.sendBulk(type: chunkType, id: chunkId, data: wire, prio: prio)
        if queued { chunkSentAt = Date() }
        return queued
    }

    private func sendRasterFallback(_ b: Data) {
        let wire = BleLink.shared.buildingsSupported ? b : RasterPacket.forLegacy(b)
        if BleLink.shared.sendBulk(type: Self.TYPE_RASTER, id: chunkId, data: wire) {
            chunkSentAt = Date()
        }
    }

    /// 0.16.2.240 海外样式 16「昼夜通透」/ 17「VICE 通透」/ 19「立体城市3D」：独立队列拉取 OpenFreeMap → Overpass 双环 → Google 三级海外 3D 建筑，
    /// 绝不阻塞底图队列，且换块期间排队续接最新中心不静默丢包。
    private func sendOverseasMvtBld3D(cx: Double, cy: Double) {
        guard usesOverseasBld3D, let f = frame else { return }
        let ox = Int(cx.rounded()), oy = Int(cy.rounded())
        let key = "mvt-\(f.id)-\(ox)-\(oy)"
        if let cached = bld3dBytes, bld3dKey == key {
            if !bld3dAcked && !BleLink.shared.bulkPending(type: Self.TYPE_CHUNK) {
                if BleLink.shared.sendBulk(type: Self.TYPE_CHUNK, id: bld3dId, data: cached) {
                    bld3dSentAt = Date()
                }
            }
            return
        }
        if bld3dBusy {
            bld3dPendingCenter = (cx, cy)
            return
        }
        bld3dBusy = true
        bld3dPendingCenter = nil
        bld3dSerial += 1
        let serial = bld3dSerial
        let googleKey = Settings.shared.googleKeyInUse
        buildingInfo = "正在获取海外 3D 矢量建筑（OFM/VT/Overpass）…"
        bld3dQueue.async { [weak self] in
            guard let self else { return }
            let res = OverseasMvtBuildings.fetch(frame: f, cx: cx, cy: cy, half: self.HALF,
                                                 googleKey: googleKey,
                                                 shouldCancel: { [weak self] in
                                                     guard let self else { return true }
                                                     return self.bld3dSerial != serial
                                                 })
            DispatchQueue.main.async {
                self.bld3dBusy = false
                let pending = self.bld3dPendingCenter
                self.bld3dPendingCenter = nil
                guard self.bld3dSerial == serial, self.enabled,
                      self.usesOverseasBld3D else { return }
                if let out = res.output, hypot(self.chunkCx - cx, self.chunkCy - cy) < 1050 {
                    self.bld3dBytes = out.data
                    self.bld3dKey = key
                    self.bld3dId = 128 + ((self.bld3dId - 128 + 1) & 0x7F)
                    self.bld3dAcked = false
                    self.bld3dResendN = 0
                    self.flushType1Queue()
                    let kb = String(format: "%.1f", Double(out.data.count) / 1024.0)
                    self.buildingInfo = "海外矢量建筑(\(res.source))：\(out.buildings) 栋 · \(out.vertices) 顶点 · \(kb) KB"
                    self.overseasDiag = "海外矢量建筑(\(res.source))：\(out.buildings) 栋 · \(kb) KB"
                    MapPipelineTrace.event("bld3d-send", ["id": self.bld3dId, "bytes": out.data.count])
                } else if res.output == nil {
                    self.bld3dSentAt = Date()
                    let err = res.error.isEmpty ? "无数据" : res.error
                    self.buildingInfo = "海外 3D 建筑暂不可用(\(err))，10s 后重试"
                    self.overseasDiag = "海外 3D 建筑失败：\(err)"
                }
                if let next = pending, hypot(next.x - cx, next.y - cy) >= 1 {
                    self.sendOverseasMvtBld3D(cx: next.x, cy: next.y)
                }
            }
        }
    }

    /// 0.16.2.257：国内样式 1「罪恶都市」与样式 19「立体城市3D」：将建筑栅格包矢量化为旋转矩形（OBB）与平滑多边形（"B3D1"），经 Type 1 串行队列下发（~12-20KB）。
    private func sendBld3D(_ packet: Data) {
        let style = Settings.shared.theme
        guard (style == 19 || style == 1), RasterPacket.isBuilding(packet), packet.count >= 16 else { return }
        let head = Array(packet.prefix(16))
        let fid = RasterPacket.u16(head, 0)
        let x0 = RasterPacket.i32(head, 2), y0 = RasterPacket.i32(head, 6)
        let w = RasterPacket.u16(head, 10), h = RasterPacket.u16(head, 12)
        let key = "\(fid)-\(x0)-\(y0)"
        if let cached = bld3dBytes, bld3dKey == key {
            if !bld3dAcked { flushType1Queue() }
            return
        }
        guard !bld3dBusy else { return }
        bld3dBusy = true
        bld3dSerial += 1
        let serial = bld3dSerial
        let cx = chunkCx, cy = chunkCy
        worker.async { [weak self] in
            guard let self else { return }
            var out: Bld3DEncoder.Output?
            if self.bld3dSerial == serial, self.enabled,
               let idx = RasterPacket.decode(packet) {
                out = Bld3DEncoder.build(frameId: fid, idx: idx, w: w, h: h, x0: x0, y0: y0, mpp: 2.0)
            }
            DispatchQueue.main.async {
                self.bld3dBusy = false
                guard self.bld3dSerial == serial, self.enabled,
                      (Settings.shared.theme == 19 || Settings.shared.theme == 1),
                      abs(self.chunkCx - cx) < 1, abs(self.chunkCy - cy) < 1 else { return }
                guard let out else {
                    self.buildingInfo = "此区域暂无独立矢量建筑"
                    return
                }
                self.bld3dBytes = out.data
                self.bld3dKey = key
                self.bld3dId = 128 + ((self.bld3dId - 128 + 1) & 0x7F)
                self.bld3dAcked = false
                self.bld3dResendN = 0
                self.flushType1Queue()
                let kb = String(format: "%.1f", Double(out.data.count) / 1024.0)
                self.buildingInfo = (Settings.shared.theme == 19 ? "立体 3D 棱柱" : "罪恶都市矢量建筑") + "：\(out.buildings) 栋 · \(out.vertices) 顶点 · \(kb) KB"
                MapPipelineTrace.event("bld3d-send", ["id": self.bld3dId, "bytes": out.data.count])
            }
        }
    }

    /// 0.16.2.257：国内全矢量地面（Beeline 20 / 罪恶都市 1 / 立体城市3D 19）：将语义栅格抽为平滑分级道路 + 水系/公园多边形，
    /// 走 bulk type 1（15~38 KB 极速秒传），若提取失败则自动回退发送原栅格兜底。
    private func sendRoadNet(_ packet: Data) {
        guard let f = frame else { return }
        let style = Settings.shared.theme
        let key = "\(f.id)-\(Int(chunkCx.rounded()))-\(Int(chunkCy.rounded()))-\(style)"
        if let cached = netBytes, netKey == key {
            if !netAcked { flushType1Queue() }
            return
        }
        guard !netBusy else { return }
        netBusy = true
        chunkSentAt = Date()
        netSerial += 1
        let serial = netSerial
        let cx = chunkCx, cy = chunkCy
        let includePolys = (style != 20)
        let includeMinor = true
        worker.async { [weak self] in
            guard let self else { return }
            var out: RoadNetVectorizer.Output?
            if self.netSerial == serial, self.enabled,
               let idx = RasterPacket.decode(packet) {
                let head = [UInt8](packet)
                let x0 = Double(RasterPacket.i32(head, 2)), y0 = Double(RasterPacket.i32(head, 6))
                let w = RasterPacket.u16(head, 10), h = RasterPacket.u16(head, 12)
                out = RoadNetVectorizer.buildScene(
                    frameId: f.id, idx: idx, w: w, h: h,
                    originX: x0, originY: y0, mpp: 2.0,
                    includePolys: includePolys, includeMinorRoads: includeMinor,
                    maxBytes: includePolys ? 36_000 : 28_000, maxFeat: 1_000)  // 0.16.2.266 同上
            }
            DispatchQueue.main.async {
                self.netBusy = false
                self.chunkSentAt = Date()
                guard self.netSerial == serial, self.enabled,
                      Settings.shared.theme == style, self.isVectorGroundStyle,
                      abs(self.chunkCx - cx) < 1, abs(self.chunkCy - cy) < 1 else { return }
                guard let out else {
                    self.status = "矢量提取不足，改发栅格兜底"
                    self.sendRasterFallback(packet)
                    return
                }
                self.netBytes = out.data
                self.netKey = key
                self.netId = 1 + (self.netId % 127)
                self.netAcked = false
                self.netResendN = 0
                self.flushType1Queue()
                let kb = String(format: "%.1f", Double(out.data.count) / 1024.0)
                self.status = "全矢量地面已就绪：\(out.lines) 要素 · \(out.points) 点 · \(kb) KB"
            }
        }
    }


    // MARK: - 原生 3D 底图（P3D，bulk type 13）

    /// 「现在能不能发一帧 3D 底图」：nil = 可以，否则返回被拦的原因（设置页原样显示）。
    /// force = 设置页「立即传一帧」，只跳过 7s / 40m / 块中心三个节流，其它门槛照旧。
    func perspGate(x: Double, y: Double, bearing: Double, force: Bool) -> String? {
        let theme = Settings.shared.theme
        if !Settings.shared.persp3D { return "开关未开" }
        if Settings.shared.mapSource != Self.SRC_AMAP { return "底图源是天地图（P3D 只走高德）" }
        if theme != 15 && theme != 16 { return "主题 \(theme) 不是 15/16" }
        if !appActive { return "App 不在前台（锁屏不抓图）" }
        if frame == nil { return "还没有坐标系（等定位）" }
        // musicA.168：P3D 自带锚点、朝向和屏幕图，不依赖瓦片的 chunk/fetch/handoff，也不再被 tile 队列挡住。
        if perspBusy { return "上一帧还在抓图" }
        if !BleLink.shared.isReady { return "蓝牙未连接" }
        if force { return nil }
        let since = Date().timeIntervalSince(perspLastTry)
        if since < Self.perspMinInterval { return String(format: "距上一帧 %.1fs，要 ≥%.0fs", since, Self.perspMinInterval) }
        var delta = abs(bearing - (perspBearing.isNaN ? bearing : perspBearing)).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta = 360 - delta }
        let moved = perspAnchor.map { hypot(x - $0.x, y - $0.y) } ?? 1e9
        // 固件允许 8° / 40 m 内复用；这里 6° / 20 m 就换帧，保证画面不超出固件容忍
        if perspBytes != nil, moved < Self.perspMoveM, delta < Self.perspTurnDeg {
            return String(format: "没挪 %.0fm（%.0fm）也没转 %.0f°（%.0f°）", Self.perspMoveM, moved, Self.perspTurnDeg, delta)
        }
        return nil
    }

    /// 只在样式 15/16 + 高德源 + 前台 + 底图已确认时补一帧透视底图。
    /// 固件收到 type 13 就用它当底图（楼块、侧面、立交桥都是高德画的，不再逐像素挤楼块）；
    /// 没收到、或朝向差超过 8°，固件自己回退到原来的 rasterRows3D，不会变空屏。
    private func maybePushPersp(x: Double, y: Double, bearing: Double, kmh: Int, force: Bool = false) {
        let block = perspGate(x: x, y: y, bearing: bearing, force: force)
        perspBlock = block ?? ""
        perspNote = chunkAcked ? "" : String(format: "圆屏底图还没回执（已 %.0fs），不影响 3D 底图",
                                             Date().timeIntervalSince(chunkSentAt))
        guard block == nil, let f = frame else { return }
        perspLastTry = Date(); perspBusy = true
        perspBearing = bearing; perspAnchor = (x, y)
        worker.async { [weak self] in
            var packet: Data?
            var detail = ""
            do {
                let built = try AmapSdkRaster.buildPersp(f, ax: x, ay: y, bearing: bearing, shouldCancel: { false })
                packet = built.packet
                detail = "\(built.shot.width)×\(built.shot.height) \(built.shot.dMin)…\(built.shot.dMax)m z\(String(format: "%.1f", built.shot.zoom))"
            } catch { detail = error.localizedDescription }
            DispatchQueue.main.async {
                guard let self else { return }
                self.perspBusy = false
                guard let packet = packet else {
                    self.perspInfo = "3D 底图：\(detail)"
                    MapPipelineTrace.event("persp-failed", ["reason": detail])
                    return
                }
                self.perspBytes = packet
                self.perspId = (self.perspId + 1) & 0xFF
                self.perspAcked = false
                self.perspInfo = "3D 底图 #\(self.perspId)：\(packet.count / 1024) KB，\(detail)"
                MapPipelineTrace.event("persp-ready", ["id": self.perspId, "bytes": packet.count, "detail": detail])
                self.sendPersp()
            }
        }
    }

    private func sendPersp() {
        // P3D 与瓦片（小地图）开关独立：瓦片关着也必须发，否则圆屏只有底色
        guard let b = perspBytes, Settings.shared.persp3D else { return }
        perspSentAt = Date()
        MapPipelineTrace.event("persp-send", ["id": perspId, "bytes": b.count, "ready": BleLink.shared.isReady])
        // prio 10：插到 tile 前面发，否则 P3D 永远排在整块底图后面，圆屏一直显示旧瓦片
        BleLink.shared.sendBulk(type: Self.TYPE_PERSP, id: perspId, data: b, prio: 10)
    }

    private func resetPersp() {
        perspBytes = nil; perspAcked = true; perspBusy = false
        perspAnchor = nil; perspBearing = Double.nan; perspInfo = ""; perspNote = ""
    }

    /// 设置页「立即传一帧」：跳过 7s / 40m / 块中心节流，立刻抢一帧
    func forcePersp() {
        let p = pose ?? (x: 0.0, y: 0.0, kmh: 0)
        perspLastTry = .distantPast
        maybePushPersp(x: p.x, y: p.y, bearing: lastBearing ?? 0, kmh: p.kmh, force: true)
        mfcLastTry = .distantPast
        maybePushMapfc(x: p.x, y: p.y, bearing: lastBearing ?? 0, force: true)
    }

    // MARK: - 国内 & 海外样式 16/17/18 M04 3D 语义帧 + 沿线预缓存（0.16.2.200）

    private struct MfcCachedFrame {
        let frameId: Int
        let x: Double
        let y: Double
        let bearing: Double
        let data: Data
        var covM: Double = 230   // 0.16.2.226：帧几何覆盖半径（按 mmX 折算），后台命中判据
    }
    private var mfcCache: [MfcCachedFrame] = []
    private var mfcCacheKey = ""
    private var mfcWarmLastAt = Date.distantPast
    private var mfcBgSentAt = Date.distantPast
    private var mfcBgLastIdx = -1
    private var mfcBgFallbackSent = false
    private var mfcBgMissCount = 0   // 0.16.2.224：后台连续未命中计数，满 3 次才发 #mfc,0，瞬时未命中不清好帧
    private var mfcZeroBldStreak = 0 // .227：仅 Google 连续零楼计数（Apple 不计、进冷却清零）
    private var mfcLastGoodAt = Date.distantPast
    // 0.16.2.231 预缓存调度：前景帧 ACK 后前方有洞 / 每 3 帧，下一 tick 预缓存优先于前景帧。
    // 旧门闸（mfcAcked + 海外锚点位移<20m + warm 间隔 2.2s）在 60km/h 下无窗口，缓存只有车后轨迹，
    // 切后台约 12s 就开出覆盖。warm 只取图不发 BLE，不会 replace 掐断在途前景帧。
    private var mfcWarmPriority = false
    private var mfcFramesSinceWarm = 0
    private var mfcSentAt = Date.distantPast
    private var mfcResendN = 0
    private var mfcBgMissReason = ""   // 0.16.2.231：后台缓存未命中/未发送原因，mfcStatus 显示
    // 0.16.2.233 第八轮（帧收齐但锚点出帧）：流水线周期实测 EMA（取图启动→编码
    // 完成 + 传输余量），锚点前瞻 = 车速 × 预估周期（初值 10s，封顶 210m）；
    // 上一帧发送锚点/覆盖供补发新鲜度判定（车已开出覆盖的旧帧不补发）。
    private var mfcCycleEst: TimeInterval = 5.5
    private var mfcSentAnchor: (x: Double, y: Double)?
    private var mfcSentCovM = 230.0

    private func cacheMfcFrame(frameId: Int, x: Double, y: Double, bearing: Double, data: Data, mmX: Int = 1000) {
        if mfcCache.count >= 120 { mfcCache.removeFirst() }
        // 0.16.2.226：覆盖半径 = 帧半宽（265px × mmX）封顶 230、下限 120；
        // Apple 帧窄（0.70m/px→185m）旧版一律按 230m 命中会发几何盖不住车位的帧，
        // 固件 cu/cv 检查拒绝后整图消失。替换半径海外收紧到 50m 保留更多锚点。
        let cov = max(120.0, min(230.0, 265.0 * Double(mmX) / 1000.0))
        let replaceR = Settings.shared.overseasNav ? 50.0 : 80.0
        if let idx = mfcCache.firstIndex(where: { $0.frameId == frameId && hypot($0.x - x, $0.y - y) < replaceR }) {
            mfcCache[idx] = MfcCachedFrame(frameId: frameId, x: x, y: y, bearing: bearing, data: data, covM: cov)
        } else {
            mfcCache.append(MfcCachedFrame(frameId: frameId, x: x, y: y, bearing: bearing, data: data, covM: cov))
        }
        refreshMfcStatus()
    }

    /// 锁屏/切后台时从沿线 M04 缓存中挑出覆盖当前位置（<=230m）的 3D 帧直发 BLE（无需 GPU）。
    private func trySendCachedMfc(frameId: Int, x: Double, y: Double, force: Bool) -> Bool {
        guard BleLink.shared.isReady else { mfcBgMissReason = "BLE未就绪"; return false }
        var bestIdx = -1
        var bestD = Double.greatestFiniteMagnitude
        var nearD = Double.greatestFiniteMagnitude
        for (i, item) in mfcCache.enumerated() where item.frameId == frameId {
            let d = hypot(item.x - x, item.y - y)
            if d < nearD { nearD = d }
            if d < item.covM && d < bestD { bestD = d; bestIdx = i }   // 0.16.2.226 按帧覆盖命中
        }
        guard bestIdx >= 0 else {
            mfcBgMissReason = nearD == .greatestFiniteMagnitude ? "无缓存锚点" : "锚点超出覆盖(最近\(Int(nearD.rounded()))m)"
            return false
        }
        mfcBgFallbackSent = false
        mfcBgMissCount = 0
        let hit = mfcCache[bestIdx]
        // 0.16.2.231 切后台 force 不再无条件新 id 重发：上一帧 type14 在途时 replace 会掐断它
        // （后台消失主因之一），在途就等它发完；命中帧已 ACK 也不重发，固件已有此帧。
        if BleLink.shared.bulkPending(type: Self.TYPE_MAPFC) {
            mfcBgMissReason = "上一帧传输中(保在途帧)"
            return true
        }
        if hit.data == mfcBytes && mfcAcked {
            mfcBgMissReason = "已ACK同帧不重发"
            mfcBgLastIdx = bestIdx
            return true
        }
        if !force && bestIdx == mfcBgLastIdx && Date().timeIntervalSince(mfcBgSentAt) < 12.0 {
            return true
        }
        mfcBgLastIdx = bestIdx
        mfcBgSentAt = Date()
        mfcBgMissReason = ""
        mfcBytes = hit.data
        mfcId = (mfcId + 1) & 0xFF
        mfcAcked = false
        mfcResendN = 0
        mfcSentAnchor = (hit.x, hit.y)
        mfcSentCovM = hit.covM
        status = "后台 3D 缓存帧 #\(mfcId)（已缓 \(mfcCache.count) 帧，锚点距 \(Int(bestD.rounded()))m）"
        if !sendMapfc() {   // 0.16.2.233 guard 丢弃不留未确认状态
            mfcAcked = true
            mfcBgMissReason = "type14 入队被拒"
        }
        return true
    }

    /// 0.16.2.231：前方 170~500m 走廊内有无缓存锚点（无 = 预缓存有洞，需优先 warm）
    private func mfcAheadGap() -> Bool {
        guard let p = pose, let f = frame, let brg = lastBearing else { return false }
        let rad = brg * Double.pi / 180
        let fx = sin(rad), fy = cos(rad)
        for item in mfcCache where item.frameId == f.id {
            let dx = item.x - p.x, dy = item.y - p.y
            let fwd = dx * fx + dy * fy
            let lat = dx * fy - dy * fx
            if fwd >= 170 && fwd <= 500 && abs(lat) <= 130 { return false }
        }
        return true
    }

    /// 前台空闲时顺着当前路线每隔 260m 自动预拍前方 M04 3D 帧存入 mfcCache，供切后台/锁屏无缝继续显示 3D 楼宇。
    /// 返回是否真的启动了预缓存取图。priority = ACK 后前方有洞/每 3 帧插入（0.16.2.231）：
    /// 绕过 mfcAcked/位移让行/2.2s 间隔门闸——旧门闸 60km/h 无窗口，缓存只有车后轨迹。
    /// warm 只取图入缓存不发 BLE，前景在途帧不受影响；代价是前景下一帧晚一个取图周期，
    /// 仅前方 170~500m 无锚点时触发，填上即停。≥40km/h 亦有窗口。
    @discardableResult
    private func warmNextRouteMfc(frame f: MapGeo.Frame, x: Double, y: Double, priority: Bool = false) -> Bool {
        guard appActive, !mfcBusy else { return false }
        if !priority {
            guard mfcAcked else { return false }
            guard Date().timeIntervalSince(mfcWarmLastAt) >= 2.2 else { return false }
            guard Date().timeIntervalSince(mfcLastTry) >= 1.2 else { return false }
            // 0.16.2.224：前景优先——车已移动 ≥20m（前景帧即将到期）时海外普通预缓存让行
            if Settings.shared.overseasNav, let a = mfcAnchor, hypot(x - a.x, y - a.y) >= 20 { return false }
        } else {
            guard Date().timeIntervalSince(mfcWarmLastAt) >= 1.0 else { return false }   // 防无目标时每 tick 扫描
        }
        if !Settings.shared.overseasNav && Settings.shared.amapKeyInUse.isEmpty { return false }

        var target: (x: Double, y: Double, brg: Double)?
        if preparedCoords.count < 2 {
            // 0.16.2.231 无路线（自由驾驶）也要有前方缓存：沿当前朝向 300m 处预拍一帧
            if let brg = lastBearing {
                let rad = brg * Double.pi / 180
                let tx = x + sin(rad) * 300, ty = y + cos(rad) * 300
                if !mfcCache.contains(where: { $0.frameId == f.id && hypot($0.x - tx, $0.y - ty) < 110 }) {
                    target = (tx, ty, brg)
                }
            }
        } else {
        // 找离当前车位最近的路线点，沿前方每隔 260m 选一个尚未预缓存的锚点（最多预拍前方 ~4km）
        var nearIdx = 0
        var nearD = Double.greatestFiniteMagnitude
        let pts: [(x: Double, y: Double)] = preparedCoords.map { (f.x($0.lng), f.y($0.lat)) }
        for (i, pt) in pts.enumerated() {
            let d = hypot(pt.x - x, pt.y - y)
            if d < nearD { nearD = d; nearIdx = i }
        }
        var acc = 0.0
        // 0.16.2.226：海外锚点加密（Apple 帧覆盖 ~185m，260m 间距必留洞）
        let warmStep = Settings.shared.overseasNav ? 170.0 : 260.0
        var nextStop = Settings.shared.overseasNav ? 170.0 : 240.0
        for i in nearIdx..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            let seg = hypot(b.x - a.x, b.y - a.y)
            acc += seg
            if acc > 4200 { break }
            if acc >= nextStop {
                nextStop += warmStep
                let already = mfcCache.contains { $0.frameId == f.id && hypot($0.x - b.x, $0.y - b.y) < (Settings.shared.overseasNav ? 110 : 160) }
                if !already {
                    var brg = atan2(b.x - a.x, b.y - a.y) * 180.0 / .pi
                    if brg < 0 { brg += 360.0 }
                    target = (b.x, b.y, brg)
                    break
                }
            }
        }
        }
        guard let t = target else {
            mfcWarmLastAt = Date()   // 无目标也记时刻，priority 不每 tick 重扫路线
            mfcFramesSinceWarm = 0
            return false
        }
        mfcWarmLastAt = Date()
        mfcFramesSinceWarm = 0
        mfcBusy = true
        let isGlass = Settings.shared.theme == 16 || Settings.shared.theme == 17
        let targetMpp = isGlass ? AmapCaptureHost.m04GlassTargetMpp : AmapCaptureHost.m04TargetMpp
        let centerFwd = isGlass ? 95.0 : 55.0
        let ax = t.x.rounded(), ay = t.y.rounded()
        let lat = f.lat(ay), lon = f.lng(ax)
        let handleShot: (Result<AmapCaptureHost.M04Shot, Error>, MapfcEncoder.BaseKind) -> Void = { [weak self] res, baseKind in
            guard let self else { return }
            switch res {
            case .failure(let err):
                self.mfcBusy = false
                self.setMfcResult("M04 预缓存 \(self.mfcSrcLabel(baseKind)) \(self.mfcKeyState) 失败：\(err.localizedDescription)")
            case .success(let shot):
                self.worker.async { [weak self] in
                    guard let self else { return }
                    let isOverseas = Settings.shared.overseasNav
                    let meta = MapfcEncoder.Meta(
                        tok: isOverseas ? 2 : 1, frame: f.id,
                        xDm: Int32((ax * 10).rounded()), yDm: Int32((ay * 10).rounded()),
                        lat: lat, lon: lon, bearing: shot.bearing,
                        mmX: shot.mmX, mmY: shot.mmY, zoom: Float(shot.zoom), tilt: Int(shot.pitch.rounded()),
                        route: false, w: shot.width, h: shot.height, au: shot.au, av: shot.av
                    )
                    let encoded = MapfcEncoder.encodeM04(
                        plain: shot.plain, withBuildings: shot.withBuildings,
                        w: shot.width, h: shot.height, meta: meta,
                        baseKind: baseKind
                    )
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.mfcBusy = false
                        // 0.16.2.224：零楼帧不入缓存，避免后台回放无楼帧冒充 3D
                        if let encoded {
                            self.setMfcResult("M04 预缓存 \(self.mfcSrcLabel(baseKind)) \(self.mfcKeyState)：楼 \(encoded.bldCount) 栋/\(encoded.bldPixels)px 上带\(encoded.topPixels) 差分\(encoded.diffPixels) mmX\(shot.mmX) mmY\(shot.mmY) au\(shot.au) av\(shot.av) \(encoded.data.count)B")
                        }
                        if let encoded, encoded.bldCount > 0 {
                            self.cacheMfcFrame(frameId: f.id, x: ax, y: ay, bearing: shot.bearing, data: encoded.data, mmX: shot.mmX)
                            self.offlineStatus = "沿线 3D 预缓存：已备好 \(self.mfcCache.count) 帧（锁屏/后台可继续显示 3D）"
                        }
                    }
                }
            }
        }
        if Settings.shared.overseasNav {
            captureOverseasM04(frame: f, ax: ax, ay: ay, bearing: t.brg, completion: handleShot)
        } else {
            AmapCaptureHost.shared.captureM04(frame: f, ax: ax, ay: ay, bearing: t.brg,
                                              targetMpp: targetMpp, centerForward: centerFwd) { res in
                handleShot(res, .amap)
            }
        }
        return true
    }

    /// 0.16.2.223（E1）：海外 M04 3D 取图统一入口（前景帧与沿线预缓存共用）。
    /// 选源：有 Google Key 且不在失败冷却期 → GMS（主力，帧率/相机控制最好）；
    /// 无 Key / 冷却期 → Apple MKMapSnapshotter 兜底（免 Key，baseKind=.apple，tok 仍 2）。
    /// GMS 本帧失败（非取消、非「上一帧在途」）→ 同帧立刻改走 Apple 出帧并进入 120s 冷却，
    /// 帧流不断；Apple 再失败则把 Apple 的错误上抛，由调用方清 mfcBusy 并显示失败状态。
    /// 取消（切后台/锁屏触发 GmsCaptureHost.cancel）不回退：此时 Apple 也必然因非前台失败，
    /// 直接上抛取消让调用方立刻释放 mfcBusy。回调恒在主队列（GMS/Apple 两边均如此）。
    private func captureOverseasM04(frame f: MapGeo.Frame, ax: Double, ay: Double, bearing: Double,
                                    deadline: Date? = nil,   // 0.16.2.233 移动中硬截止（Google/Apple 共用同一截止）
                                    completion: @escaping (Result<AmapCaptureHost.M04Shot, Error>, MapfcEncoder.BaseKind) -> Void) {
        precondition(Thread.isMainThread)
        // 0.16.2.224：手动选 Apple 必须真走 Apple M04（旧版 overseasProvider 从未被 M04 路径读取，
        // 有 Key 时永远 Google，用户测不到 Apple 托底）。选 Google 时维持 Key/冷却选源。
        // 0.16.2.226：centerForward 160→140m——160 时上带太远、楼像素太小，
        // 覆盖率验收常因上带 <60px 触发重试（旧重试反复开关楼，见 GmsCaptureHost）。
        let useGoogle = Settings.shared.overseasProvider == .google
            && !Settings.shared.googleKeyInUse.isEmpty && Date() >= googleM04CooldownUntil
        if !useGoogle {
            // 0.16.2.229：切源不再静默（断点 2/3）——手动 Apple/无 Key/冷却剩余都写 mfcStatus
            setMfcResult("M04 \(mfcIntendedSrc) \(mfcKeyState)：取图中共…")
            OverseasRaster.captureM04(frame: f, ax: ax, ay: ay, bearing: bearing,
                                      targetMpp: 0.85, centerForward: 140.0, deadline: deadline) { res in
                completion(res, .apple)
            }
            return
        }
        GmsCaptureHost.shared.captureM04(frame: f, ax: ax, ay: ay, bearing: bearing,
                                        targetMpp: 1.10, centerForward: 110.0, deadline: deadline) { [weak self] res in   // 0.16.2.231 宽幅
            switch res {
            case .success:
                self?.googleM04CooldownUntil = .distantPast
                completion(res, .googleSemantic)
            case .failure(let err):
                if let e = err as? MapProcessingError, case .cancelled = e {
                    completion(res, .googleSemantic)
                    return
                }
                // GMS 上一帧仍在途时其原回调稍后还会触发，本帧若改走 Apple 会双重完成，禁止回退。
                if err.localizedDescription.contains("正在取上一帧") {
                    completion(res, .googleSemantic)
                    return
                }
                // .234：截止/超时类失败只冷却 15s（.233 一帧超时锁 Google 60s、期间 Apple 双拍也完不成即零帧）；NO_BLD 等内容失败仍 60s
                let isTimeout = err.localizedDescription.contains("截止") || err.localizedDescription.contains("超时")
                self?.googleM04CooldownUntil = Date().addingTimeInterval(isTimeout ? 15 : 60)
                // 0.16.2.229：SRC_SWITCH 可观测——Google 失败原因 + 冷却写 mfcStatus
                if let self {
                    self.setMfcResult("M04 Google源 \(self.mfcKeyState) 失败 SRC_SWITCH→Apple：\(err.localizedDescription)（Google冷却\(isTimeout ? 15 : 60)s）")
                }
                MapPipelineTrace.event("mfc-google-fallback-apple", ["reason": err.localizedDescription])
                // 0.16.2.233 硬截止：Google 已耗尽预算就不再串行回退 Apple 双拍
                // （旧版最坏 Google 15s + Apple 15s，帧注定出帧）；剩余够才回退，
                // 且 Apple 受同一截止约束。宁可本帧放弃、下一 tick 按新车位重取。
                if let deadline, deadline.timeIntervalSinceNow < 1.2 {
                    completion(.failure(MapProcessingError.invalid("Google M04 失败且取图截止已到，不再回退 Apple：\(err.localizedDescription)")), .googleSemantic)
                    return
                }
                OverseasRaster.captureM04(frame: f, ax: ax, ay: ay, bearing: bearing,
                                          targetMpp: 0.85, centerForward: 140.0, deadline: deadline) { appleRes in
                    completion(appleRes, .apple)
                }
            }
        }
    }

    /// 0.16.2.234 第九轮放宽：.233 截止 360/kmh（60km/h=6s）余量太薄——
    /// 双拍固定沉降下限 1.65s、最坏重试链 4.3s，瓦片/渲染等待即全杀，
    /// Google 超时进 60s 冷却直走 Apple、Apple 双拍 6s 内完不成，零 type14
    /// （实测串口无 BULK/MFC、RAST age 增长）。改 600/kmh 夹 [8,15]s：
    /// 60km/h=10s、100km/h=8s、40km/h=15s；迟到帧由前瞻+固件 partial-cover
    /// 兜底，好过整帧放弃。低速/静止仍不设截止。
    private func mfcCaptureDeadline(kmh: Int) -> Date? {
        guard kmh >= 20 else { return nil }
        return Date().addingTimeInterval(min(15.0, max(8.0, 600.0 / Double(kmh))))
    }

    /// 0.16.2.233 借鉴5：锚点位移阈值随车速——高速加密触发（锚点更贴车），
    /// 低速放宽省电。实际出帧节奏仍由取图/传输周期决定，阈值只管触发时机。
    private func mfcMoveThreshold(kmh: Int) -> Double {
        let isGlass = Settings.shared.theme == 16 || Settings.shared.theme == 17
        let base = isGlass ? (Settings.shared.overseasNav ? 15.0 : 35.0) : Self.mfcMoveM   // 0.16.2.266 国内 25→35m（帧覆盖半径约 260m，35m 步进仍在覆盖内）
        if kmh >= 80 { return base * 0.7 }
        if kmh >= 40 { return base }
        if kmh >= 15 { return base * 1.6 }
        return base * 2.5
    }

    private func mfcGate(x: Double, y: Double, bearing: Double, kmh: Int = 0, force: Bool) -> String? {
        guard usesMapfc else { return "非 M04 样式" }
        if Settings.shared.overseasNav {
            // 0.16.2.223（E1）：海外不再要求 Google Key——有 Key 走 GMS 主力，
            // 无 Key / Google 失败走 Apple M04 3D 兜底（见 captureOverseasM04），不再退回 2D。
        } else {
            guard !Settings.shared.amapKeyInUse.isEmpty else { return "未填高德 Key" }
        }
        guard BleLink.shared.isReady else { return "BLE 未就绪" }
        guard UIApplication.shared.applicationState == .active else { return "后台不取图" }
        if mfcBusy { return "正在取图" }
        // 0.16.2.233 恢复流水线：上一帧 type14 BLE 传输期间允许取下一帧。
        // .230 在途门闸把取图+传输串行化，周期拖到 20-25s、锚点出帧（第八轮）。
        // 发送端仍绝不 replace 在途 type14：编码后新鲜度检查 + sendBulk guard
        // 兜底（.230 教训不变），在途时新帧只入缓存不发送。
        if force { return nil }
        if Date().timeIntervalSince(mfcLastTry) < Self.mfcMinInterval { return "太快" }
        // 借鉴5 保活刷新随车速：高速 3s / 中速 6s / 低速 8s（固件 25s 门闸内消除空窗，低速省电）
        let keepAlive: TimeInterval = kmh >= 60 ? 5.0 : (kmh >= 25 ? 8.0 : 10.0)   // 0.16.2.266 保活放宽，减少无谓重取图
        if Date().timeIntervalSince(mfcLastTry) > keepAlive { return nil }
        let moveThreshold = mfcMoveThreshold(kmh: kmh)
        if let a = mfcAnchor, hypot(x - a.x, y - a.y) < moveThreshold,
           !mfcBearing.isNaN, abs(bearing - mfcBearing) < Self.mfcTurnDeg { return "位移/转向不足" }
        return nil
    }

    /// 国内 & 海外样式 16/17/18 统一 M04 3D 语义帧（国内高德双截图 / 海外 GMS 24° 主力 + Apple 24° 兜底双截图 → fmt 3 → type14）。
    private func maybePushMapfc(x: Double, y: Double, bearing: Double, kmh: Int = 0, force: Bool = false) {
        let block = mfcGate(x: x, y: y, bearing: bearing, kmh: kmh, force: force)
        // 0.16.2.229：门闸拦截不再静默 return（断点 3），原因+实际源+冷却写 mfcStatus 门闸段
        if let block {
            let cd = googleCooldownLeft > 0 ? " Google冷却剩\(googleCooldownLeft)s" : ""
            setMfcGate("\(block) 源:\(mfcIntendedSrc) \(mfcKeyState)\(cd)")
            return
        }
        guard let f = frame else { setMfcGate("无坐标系 源:\(mfcIntendedSrc)"); return }
        setMfcGate("")
        mfcLastTry = Date(); mfcBusy = true; mfcBgFallbackSent = false
        mfcAnchor = (x, y); mfcBearing = bearing
        // 0.16.2.233 锚点前瞻按实测流水线周期：lead = 车速 × 预估周期（初值
        // 10s，每帧编码完成 EMA 更新），封顶 210m。旧版固定 2s/65m，而真实
        // 周期 20-25s，帧收齐时车已开出锚点覆盖（[MFC] unusable out-of-frame）。
        // 硬截止+流水线把周期压回数秒后 lead 自动收敛，不会长期过度前瞻。
        let leadM = min(100.0, max(0.0, Double(kmh) / 3.6 * mfcCycleEst))
        let captureStartedAt = Date()
        let deadline = mfcCaptureDeadline(kmh: kmh)
        let rad = bearing * Double.pi / 180
        let axLead = (x + sin(rad) * leadM).rounded()
        let ayLead = (y + cos(rad) * leadM).rounded()
        let lat = f.lat(ayLead)
        let lon = f.lng(axLead)
        let isGlass = Settings.shared.theme == 16 || Settings.shared.theme == 17
        let targetMpp = isGlass ? AmapCaptureHost.m04GlassTargetMpp : AmapCaptureHost.m04TargetMpp
        let centerFwd = isGlass ? 95.0 : 55.0
        let onShot: (Result<AmapCaptureHost.M04Shot, Error>, MapfcEncoder.BaseKind) -> Void = { [weak self] res, baseKind in
            guard let self else { return }
            switch res {
            case .failure(let err):
                self.mfcBusy = false
                self.status = "M04 取图失败：\(err.localizedDescription)"
                let cd = self.googleCooldownLeft > 0 ? " Google冷却剩\(self.googleCooldownLeft)s" : ""
                self.setMfcResult("M04 \(self.mfcSrcLabel(baseKind)) \(self.mfcKeyState) 取图失败：\(err.localizedDescription)\(cd)")
                MapPipelineTrace.event("mfc-failed", ["reason": err.localizedDescription])
            case .success(let shot):
                self.worker.async { [weak self] in
                    guard let self else { return }
                    let isOverseas = Settings.shared.overseasNav
                    let meta = MapfcEncoder.Meta(
                        tok: isOverseas ? 2 : 1, frame: f.id,
                        xDm: Int32((axLead * 10).rounded()), yDm: Int32((ayLead * 10).rounded()),
                        lat: lat, lon: lon, bearing: shot.bearing,
                        mmX: shot.mmX, mmY: shot.mmY, zoom: Float(shot.zoom), tilt: Int(shot.pitch.rounded()),
                        route: false, w: shot.width, h: shot.height, au: shot.au, av: shot.av
                    )
                    let encoded = MapfcEncoder.encodeM04(
                        plain: shot.plain, withBuildings: shot.withBuildings,
                        w: shot.width, h: shot.height, meta: meta,
                        baseKind: baseKind
                    )
                    let srcLabel = self.mfcSrcLabel(baseKind)
                    let detail = "\(srcLabel) \(shot.width)×\(shot.height) mmX\(shot.mmX) mmY\(shot.mmY) au\(shot.au) av\(shot.av) z\(String(format: "%.1f", shot.zoom))"   // 0.16.2.231 detail 行加 mmY/au/av
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.mfcBusy = false
                        guard let encoded else {
                            self.status = "M04 编码失败：\(detail)"
                            self.setMfcResult("M04 \(srcLabel) \(self.mfcKeyState) 编码失败")
                            MapPipelineTrace.event("mfc-failed", ["reason": "encode"])
                            return
                        }
                        // 0.16.2.229 原因码（encodeM04 回传差分统计）：NO_BLD=差分0（plain/with 无楼差）；
                        // MASK_NIL=差分>0 但掩膜 nil（超载）；CLS_KILL=差分>0 掩膜在但楼像素被块过滤清零；
                        // SRC_SWITCH=选 Google 实际走 Apple 且有楼。旧 CLS_KILL（pixels>0&&count=0）不可达已弃。
                        let reason: String
                        if !isOverseas { reason = "OK" }
                        else if encoded.diffPixels == 0 { reason = "NO_BLD" }
                        else if encoded.maskNil { reason = "MASK_NIL" }
                        else if encoded.bldPixels == 0 { reason = "CLS_KILL" }
                        else if baseKind == .apple && Settings.shared.overseasProvider == .google { reason = "SRC_SWITCH" }
                        else { reason = "OK" }
                        if isOverseas && encoded.bldCount == 0 {
                            if baseKind == .googleSemantic {
                                self.mfcZeroBldStreak += 1
                                if self.mfcZeroBldStreak >= 2 {
                                    self.googleM04CooldownUntil = Date().addingTimeInterval(60)
                                    self.mfcZeroBldStreak = 0
                                    MapPipelineTrace.event("mfc-google-zero-bld-fallback-apple", ["reason": reason])
                                }
                            }
                        } else {
                            self.mfcZeroBldStreak = 0
                            self.mfcLastGoodAt = Date()
                            self.cacheMfcFrame(frameId: f.id, x: axLead, y: ayLead, bearing: shot.bearing, data: encoded.data, mmX: shot.mmX)
                        }
                        self.status = "M04 \(detail) \(encoded.data.count)B：楼 \(encoded.bldCount) 栋/\(encoded.bldPixels)px 上带\(encoded.topPixels) 原因:\(reason)"
                        // 0.16.2.229：独立 mfcStatus 写源/Key/楼栋/像素/上带/差分/原因码/冷却，不被 2D 块覆盖
                        let cd = self.googleCooldownLeft > 0 ? " Google冷却剩\(self.googleCooldownLeft)s" : ""
                        self.setMfcResult("M04 \(srcLabel) \(self.mfcKeyState)：楼 \(encoded.bldCount) 栋/\(encoded.bldPixels)px 上带\(encoded.topPixels) 差分\(encoded.diffPixels) 原因:\(reason) mmX\(shot.mmX) mmY\(shot.mmY) au\(shot.au) av\(shot.av) \(encoded.data.count)B\(cd)")
                        MapPipelineTrace.event("mfc-ready", ["id": self.mfcId, "bytes": encoded.data.count, "blds": encoded.bldCount, "bldPx": encoded.bldPixels, "topPx": encoded.topPixels, "diffPx": encoded.diffPixels, "reason": reason, "src": srcLabel])
                        // 0.16.2.229 零楼不发（断点 1b）：已有 2D 语义块或已有 M04 帧时零楼 M04 一律不下发，
                        // 圆屏保留 2D 块 Tilt3D 渲染；仅两者皆无时才发零楼帧保底图。
                        if isOverseas && encoded.bldCount == 0 && (self.haveChunk || self.mfcBytes != nil) {
                            self.setMfcResult("M04 \(srcLabel) \(self.mfcKeyState)：楼 0 栋/\(encoded.bldPixels)px 上带\(encoded.topPixels) 差分\(encoded.diffPixels) 原因:\(reason)（零楼不发，保留2D块）\(cd)")
                            return
                        }
                        // 0.16.2.233 流水线周期实测（取图→编码完成 +1.5s 传输余量）
                        // EMA 供下一帧锚点前瞻，夹 [3, 15]s 防单帧异常带偏 lead。
                        let cycleSample = min(15.0, max(3.0, Date().timeIntervalSince(captureStartedAt) + 1.5))  // .235 传输余量 1.5→3s（lead 原不含 BLE 传输时长）
                        self.mfcCycleEst = self.mfcCycleEst * 0.35 + cycleSample * 0.65
                        // 0.16.2.233 编码后新鲜度检查：车已开出本帧锚点覆盖（注定被
                        // 固件 out-of-frame 拒绝）则丢弃不发，下一 tick 按新车位重取，
                        // 不浪费 BLE 带宽发注定无用的 51KB。帧已入缓存供后台命中判定。
                        let covM = max(260.0, min(320.0, 265.0 * Double(shot.mmX) / 1000.0))   // .234 地板抬到 260>lead 封顶 210，mmX 异常时不再过冲全丢
                        if let p = self.pose, hypot(p.x - axLead, p.y - ayLead) > covM {
                            self.setMfcGate("本帧锚点已出覆盖（丢弃重取）")
                            MapPipelineTrace.event("mfc-stale-drop", ["kmh": p.kmh])
                            return
                        }
                        // 0.16.2.230/.233 发送端保险：上一帧 type14 仍在途则本帧只入
                        // 缓存不发送，绝不 replace 掐断在途帧；id/acked/补发计数
                        // 一律不递增（.232 状态不一致），下一 tick 流水线重取更新帧。
                        if BleLink.shared.bulkPending(type: Self.TYPE_MAPFC) {
                            self.setMfcGate("上一帧正在蓝牙传输（本帧入缓存不发送）")
                            return
                        }
                        self.mfcBytes = encoded.data
                        self.mfcId = (self.mfcId + 1) & 0xFF
                        self.mfcAcked = false
                        self.mfcResendN = 0
                        self.mfcSentAnchor = (axLead, ayLead)
                        self.mfcSentCovM = covM
                        self.mfcFramesSinceWarm += 1   // 0.16.2.231：每 3 帧插入一次预缓存（ACK 时判定）
                        if !self.sendMapfc() {
                            // guard 丢弃（入队失败）：回滚未确认状态，避免补发/ACK
                            // 等待指向一帧从未发出的帧。
                            self.mfcAcked = true
                            self.setMfcGate("type14 入队被拒（状态已回滚）")
                        }
                    }
                }
            }
        }
        if Settings.shared.overseasNav {
            captureOverseasM04(frame: f, ax: axLead, ay: ayLead, bearing: bearing, deadline: deadline, completion: onShot)
        } else {
            AmapCaptureHost.shared.captureM04(frame: f, ax: axLead, ay: ayLead, bearing: bearing,
                                              targetMpp: targetMpp, centerForward: centerFwd, deadline: deadline) { res in
                onShot(res, .amap)
            }
        }
    }

    /// 0.16.2.233：返回是否真入队；只有入队成功才记发送时刻，
    /// guard 丢弃不刷新补发计时、不递增补发计数（调用方判定）。
    @discardableResult
    private func sendMapfc() -> Bool {
        guard let b = mfcBytes, usesMapfc else { return false }
        let queued = BleLink.shared.sendBulk(type: Self.TYPE_MAPFC, id: mfcId, data: b, prio: 10)
        if queued { mfcSentAt = Date() }
        MapPipelineTrace.event("mfc-send", ["id": mfcId, "bytes": b.count, "ready": BleLink.shared.isReady])
        return queued
    }

    private func resetMapfc() {
        let hadMfc = mfcBytes != nil
        mfcBytes = nil; mfcAcked = true; mfcBusy = false
        if BleLink.shared.isReady && (hadMfc || usesOverseasBld3D) {
            BleLink.shared.send("#mfc,0")
        }
        mfcAnchor = nil; mfcBearing = Double.nan; mfcLastTry = .distantPast
        mfcCache.removeAll(); mfcBgLastIdx = -1; mfcBgFallbackSent = false
        // 0.16.2.229（断点 2）：重置必须清 Google 冷却/零楼 streak/上次好帧，
        // 否则切源/切样式/改 Key 后仍被旧冷却静默切 Apple 且状态无从解释。
        googleM04CooldownUntil = .distantPast
        mfcZeroBldStreak = 0
        mfcLastGoodAt = .distantPast
        mfcBgMissCount = 0
        mfcWarmPriority = false; mfcFramesSinceWarm = 0; mfcResendN = 0; mfcBgMissReason = ""
        mfcCycleEst = 10.0; mfcSentAnchor = nil; mfcSentCovM = 230.0   // 0.16.2.233 周期估计回初值
        mfcGateText = ""
        setMfcResult("M04：已重置 源:\(mfcIntendedSrc) \(mfcKeyState)（冷却/streak已清）")
    }

    // MARK: - 路线

    /// 每次收到导航信息时调用，路线变了（新规划 / 偏航重算）就重新发送。
    /// coords、lights 都是高德坐标（纬度, 经度）。还没有坐标系（没定位）时返回 false，稍后再试。
    func onRoute(key: String, coords: [(lat: Double, lng: Double)], lights: [(lat: Double, lng: Double)]) -> Bool {
        guard let f = frame else { return false }
        if key == routeKey { return true }
        if coords.count < 2 { return false }
        routeKey = key
        prepareRoute(key: key, coords: coords)
        routeBuildSerial += 1; let serial = routeBuildSerial
        worker.async {
            var pts = [Double](repeating: 0, count: coords.count * 2)
            for (i, c) in coords.enumerated() { pts[2 * i] = f.x(c.lng); pts[2 * i + 1] = f.y(c.lat) }
            var lp = [Double](repeating: 0, count: lights.count * 2)
            for (i, c) in lights.enumerated() { lp[2 * i] = f.x(c.lng); lp[2 * i + 1] = f.y(c.lat) }
            let b = MapGeo.encodeRoute(frameId: f.id, pts: pts, maxPts: 20000, lights: lp)
            DispatchQueue.main.async {
                guard serial == self.routeBuildSerial else { return }
                self.routeId = (self.routeId + 1) & 0xFF
                self.routeBytes = b
                self.routeAcked = false
                self.routeInfo = "路线 #\(self.routeId)：\(coords.count) 个点、\(lights.count) 个红绿灯 → \(max(1, b.count / 1024)) KB"
                self.sendRoute()
            }
        }
        return true
    }

    private func sendRoute() {
        // 路线与瓦片开关独立：关掉小地图也要画导航线
        guard let b = routeBytes else { return }
        if BleLink.shared.sendBulk(type: MapFeeder.TYPE_ROUTE, id: routeId, data: b) { routeSentAt = Date() }
    }

    // MARK: - 原路线

    /// 开始导航时调用：把导入的分享路线发给圆屏画成细线；nil = 不显示
    func setGhost(_ coords: [(lat: Double, lng: Double)]?) {
        ghostCoords = coords
        ghostBytes = nil; ghostAcked = false
        if coords == nil { BleLink.shared.send("#o"); return }
        encodeGhost()
    }

    private func encodeGhost() {
        guard let f = frame, let c = ghostCoords, c.count >= 2 else { return }
        var pts = [Double](repeating: 0, count: c.count * 2)
        for (i, p) in c.enumerated() { pts[2 * i] = f.x(p.lng); pts[2 * i + 1] = f.y(p.lat) }
        ghostBytes = MapGeo.encodeRoute(frameId: f.id, pts: pts, maxPts: 5000)
        ghostId = (ghostId + 1) & 0xFF
        ghostAcked = false
        sendGhost()
    }

    private func sendGhost() {
        // 原路（幽灵车道）与瓦片开关独立
        guard let b = ghostBytes else { return }
        if BleLink.shared.sendBulk(type: MapFeeder.TYPE_GHOST, id: ghostId, data: b) { ghostSentAt = Date() }
    }

    // MARK: - 确认与重发

    /// 圆屏回复 "K,类型,编号"：这一份收齐了
    func onAck(type: Int, id: Int) {
        if type == MapFeeder.TYPE_CHUNK, id == netId, isVectorGroundStyle {
            netAcked = true; netResendN = 0
            chunkAcked = true; chunkResendN = 0
            confirmedCenter = (chunkCx, chunkCy)
            status = "圆屏已收到矢量地图"
            flushType1Queue()   // 矢量地面确认后立刻续发 B3D1 矢量建筑，零冲突！
            DispatchQueue.main.async { [weak self] in self?.flushPreparedMap() }
            return
        }
        if type == MapFeeder.TYPE_CHUNK, id == bld3dId, usesVecBld3D {
            bld3dAcked = true
            bld3dResendN = 0
            return
        }
        if type == chunkType && id == chunkId {
            chunkAcked = true; chunkResendN = 0; status = "圆屏已收到地图"
            upgradeBase=nil
            confirmedCenter = (chunkCx, chunkCy);lastRoofUpgradeProbe = .distantPast
            DispatchQueue.main.async { [weak self] in self?.flushPreparedMap();self?.tryUpgradeBuildings() }
            MapPipelineTrace.event("map-ack", ["type": type, "id": id, "buildings": chunkBytes.map(RasterPacket.isBuilding) ?? false])
        }
        if type == MapFeeder.TYPE_ROUTE && id == routeId { routeAcked = true }
        if type == MapFeeder.TYPE_GHOST && id == ghostId { ghostAcked = true }
        if type == Self.TYPE_PERSP && id == perspId { perspAcked = true }
        if type == Self.TYPE_MAPFC && id == mfcId {
            mfcAcked = true; mfcResendN = 0
            // 0.16.2.231：前景帧 ACK 后前方 170~500m 无缓存锚点（或已连发 3 帧未 warm），
            // 下一 tick 预缓存优先——高速下也保证有预缓存窗口，不再只有车后轨迹。
            if appActive, usesMapfc,
               mfcFramesSinceWarm >= 3 || mfcAheadGap() {
                mfcWarmPriority = true
            }
        }
    }

    /// 0.16.2.256/257：圆屏回复 "N,类型,编号"（分片丢失/毒化）：立刻重发当前大块底图或矢量包
    func onNack(type: Int, id: Int) {
        if type == Self.TYPE_CHUNK {
            if id == netId && !netAcked && netBytes != nil && netResendN < 5 {
                if flushType1Queue() { netResendN += 1 }
            } else if id == bld3dId && !bld3dAcked && bld3dBytes != nil && bld3dResendN < 4 {
                if flushType1Queue() { bld3dResendN += 1 }
            }
            return
        }
        if type == chunkType && id == chunkId && !chunkAcked && chunkBytes != nil && chunkResendN < 5 {
            if sendChunk() { chunkResendN += 1 }
        }
    }

    /// 蓝牙重新连上 / 小地图重新打开：圆屏可能重启过，全部重发
    func resendAll() {
        chunkAcked = false; routeAcked = false; ghostAcked = false; chunkResendN = 0
        netAcked = false; netResendN = 0
        bld3dAcked = false; bld3dResendN = 0
        sendChunk(); sendRoute(); sendGhost()
        if perspBytes != nil { perspAcked = false; sendPersp() }
        if mfcBytes != nil { mfcAcked = false; mfcResendN = 0; sendMapfc() }   // 0.16.2.231 重连补发 M04 帧
    }

    private func checkResend() {
        let b = BleLink.shared
        if !b.isReady { return }
        if isVectorGroundStyle {
            if netBytes != nil, !netAcked, netResendN < 5, Date().timeIntervalSince(netSentAt) > 2.5,
               !b.bulkPending(type: Self.TYPE_CHUNK) {
                if flushType1Queue() { netResendN += 1 }
            } else if netBytes == nil, !netBusy, chunkBytes != nil, chunkType == Self.TYPE_RASTER,
                      !chunkAcked, chunkResendN < 5, Date().timeIntervalSince(chunkSentAt) > 2.5,
                      !b.bulkPending(type: Self.TYPE_RASTER), !b.bulkPending(type: Self.TYPE_CHUNK) {
                if sendChunk() { chunkResendN += 1 }
            } else if usesVecBld3D, bld3dBytes != nil, !bld3dAcked, bld3dResendN < 4,
                      Date().timeIntervalSince(bld3dSentAt) > 2.5,
                      !b.bulkPending(type: Self.TYPE_CHUNK) {
                if flushType1Queue() { bld3dResendN += 1 }
            }
        } else {
            let chunkWait: TimeInterval = (chunkSat || Settings.shared.theme == 0) ? 3.0 : 2.0
            if chunkBytes != nil, !chunkAcked, chunkResendN < 5, Date().timeIntervalSince(chunkSentAt) > chunkWait,
               !b.bulkPending(type: chunkType), !b.bulkPending(type: Self.TYPE_CHUNK) {
                if sendChunk() { chunkResendN += 1 }
            }
        }
        if usesOverseasBld3D, haveChunk, !bld3dBusy,
           let f = frame,
           bld3dKey != "mvt-\(f.id)-\(Int(chunkCx.rounded()))-\(Int(chunkCy.rounded()))",
           Date().timeIntervalSince(bld3dSentAt) > 10.0 {
            sendOverseasMvtBld3D(cx: chunkCx, cy: chunkCy)
        }
        // 0.16.2.231：mfcBytes 未 ACK 同 id 补发、封顶 3 次。
        // 0.16.2.233：车已开出该帧锚点覆盖则不补发（补发只会再被固件
        // out-of-frame 拒绝并占带宽），放弃旧帧等下一帧新锚点。
        // 0.16.2.234 队列卡死看门狗：type14 在途超 12s 判定 ATT 回调丢失/pump
        // 停滞（pending 永久为真会让新鲜度后丢弃+guard+补发三处同源锁死、
        // 帧永不发），作废在途分片解锁，下一帧照常发送。
        if b.bulkPending(type: Self.TYPE_MAPFC), Date().timeIntervalSince(mfcSentAt) > 12.0 {
            b.cancelBulk(type: Self.TYPE_MAPFC)
            mfcAcked = true
            setMfcGate("type14 在途超12s 已作废解锁")
        }
        if mfcBytes != nil, !mfcAcked, mfcResendN < 3, Date().timeIntervalSince(mfcSentAt) > 4.0,
           !b.bulkPending(type: Self.TYPE_MAPFC) {
            let outOfCover = pose.flatMap { p in mfcSentAnchor.map { hypot(p.x - $0.x, p.y - $0.y) > mfcSentCovM } } ?? false
            if outOfCover {
                mfcAcked = true   // 放弃旧帧补发，状态与固件实际一致（无此帧）
                setMfcGate("旧帧锚点已出覆盖，不补发")
            } else if sendMapfc() {
                mfcResendN += 1
            }
        }
        if routeBytes != nil && !routeAcked && Date().timeIntervalSince(routeSentAt) > RESEND,
           !b.bulkPending(type: Self.TYPE_ROUTE) { sendRoute() }
        if ghostBytes != nil && !ghostAcked && Date().timeIntervalSince(ghostSentAt) > RESEND,
           !b.bulkPending(type: Self.TYPE_GHOST) { sendGhost() }
    }

    /// 高德坐标 → 小地图平面坐标（米）；还没有坐标系时返回 nil
    func toFrame(_ lat: Double, _ lng: Double) -> (x: Int, y: Int)? {
        guard let f = frame else { return nil }
        return (Int(f.x(lng).rounded()), Int(f.y(lat).rounded()))
    }

    /// iOS v0.6 首页用的一句话状态
    var shortStatus: String {
        if !enabled { return "已关闭" }
        if Settings.shared.overseasNav {
            if usesMapfc {
                if mfcAcked && mfcBytes != nil { return "圆屏已收到海外实时 3D 地图" }
                if mfcBusy { return "正在生成海外实时 3D 地图" }
            }
            // 海外：优先显示最近一次取图结果，避免把失败原因藏成「导航时自动下载」。
            if chunkAcked && haveChunk { return "圆屏已收到地图" }
            if !overseasDiag.isEmpty { return String(overseasDiag.prefix(120)) }
            if haveChunk { return "已下载，等圆屏收" }
            return "导航时自动下载海外底图"
        }
        if Self.THEME_M04.contains(Settings.shared.theme) {
            if !appActive {
                if chunkAcked {
                    return chunkBuildingsComplete ? "后台 3D 建筑缓存中（回前台切实时 3D）" : "后台 2D 地图兜底中（回前台恢复 3D）"
                }
                return "后台正在传输缓存地图…"
            }
            if mfcAcked && mfcBytes != nil { return "圆屏已收到实时 3D 地图" }
            if mfcBusy { return "正在生成实时 3D 地图" }
            if mfcBytes != nil { return "正在传输实时 3D 地图" }
            return "导航时自动生成实时 3D 地图"
        }
        if chunkAcked { return "圆屏已收到地图" }
        if status.hasPrefix("地图下载失败") { return "下载失败，稍后自动重试" }
        if status.hasPrefix("正在下载") { return "正在下载" }
        // 不要把海外底图的失败原因藏成「导航时自动下载」；设置页/圆屏页要能直接看到是
        // Google Static 没开、Key 受限，还是 Apple 快照超时（0.16.2.184）。
        if status.contains("失败") || status.contains("不可用") || status.contains("超时") {
            return String(status.prefix(90))
        }
        if haveChunk { return "已下载，等圆屏收" }
        return "导航时自动下载"
    }

    /// 0.16.2.240：手动清理所有离线底图与海外 3D 矢量建筑缓存，并在有当前路线时自动重启预缓存。
    @discardableResult
    func clearAllMapCaches() -> Int64 {
        let freed = RouteMapCache.shared.clearAll() + OverseasMvtBuildings.clearCache()
        mfcCache.removeAll(); mfcBgLastIdx = -1
        offlineMaps?.close(); offlineMaps = nil; offlineKey = ""
        offlineStatus = "地图缓存已清理（0 MB / 512 MB）"
        if preparedCoords.count >= 2 {
            prepareRoute(key: preparedKey, coords: preparedCoords)
        }
        return freed
    }

    var infoText: String {
        if !enabled { return "小地图已关闭" }
        let mfcLine = usesMapfc ? "\n\(mfcStatus)" : ""
        let diag = "\n帧诊断：样式\(Settings.shared.theme) 底图\((chunkBytes?.count ?? 0)/1024)KB 矢量\((netBytes?.count ?? 0)/1024)KB 建筑\((bld3dBytes?.count ?? 0)/1024)KB M04\((mfcBytes?.count ?? 0)/1024)KB"
        return "\(status)\(mfcLine)\(diag)\n\(chunkInfo)\(chunkAcked ? "（圆屏已确认）" : "")\n\(routeInfo)\(routeAcked ? "（圆屏已确认）" : "")\n\(offlineStatus)" + (buildingInfo.isEmpty ? "" : "\n3D建筑：\(buildingInfo)\(bld3dAcked && bld3dBytes != nil ? "（圆屏已确认）" : "")") + (overseasDiag.isEmpty ? "" : "\n\(overseasDiag)") + (perspInfo.isEmpty ? "" : "\n\(perspInfo)")
    }
}

/// Explicitly enabled, bounded timing diagnostics; no images, payloads or coordinates.
enum MapPipelineTrace {
    private static let gate=NSLock()
    private static let queue=DispatchQueue(label:"motonav.map.trace")
    private static var enabled=false
    private static var buffer=MapTraceBuffer()
    private static var startUptime=0.0
    static func begin() {
        gate.lock();defer{gate.unlock()}
        queue.async {buffer=MapTraceBuffer();startUptime=ProcessInfo.processInfo.systemUptime}
        enabled=true
    }
    static func event(_ name:String,_ fields:[String:Any]=[:]) {
        gate.lock();defer{gate.unlock()}
        guard enabled else {return}
        let uptime=ProcessInfo.processInfo.systemUptime
        queue.async {buffer.append(name:name,fields:fields,seconds:uptime-startUptime)}
    }
    static func packet(_ bytes:Data,type:Int,id:Int,ready:Bool) {
        gate.lock();let recording=enabled;gate.unlock()
        guard recording else {return}
        event("map-send",["type":type,"id":id,"bytes":bytes.count,"ready":ready,
            "decodeValid":RasterPacket.valid(bytes),"buildings":RasterPacket.isBuilding(bytes)])
    }
    static func finish(completion:@escaping(URL?)->Void) {
        gate.lock();defer{gate.unlock()};enabled=false
        queue.async {
            let root=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("MotoNav-Diagnostics",isDirectory:true)
            let url=root.appendingPathComponent("map-timing-"+UUID().uuidString+".json")
            var report=buffer.document
            report["version"]=APP_VERSION;report["build"]=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") ?? ""
            report["note"]="User-started timing session. No keys, cookies, raw packets, images, route names or geographic coordinates."
            do {
                try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
                try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:url,options:.atomic)
                DispatchQueue.main.async{completion(url)}
            } catch {DispatchQueue.main.async{completion(nil)}}
        }
    }
}

final class MapTraceReport:ObservableObject {
    static let shared=MapTraceReport()
    @Published private(set) var recording=false
    @Published private(set) var exporting=false
    @Published private(set) var files:[URL]=[]
    @Published private(set) var status="开始模拟前记录，出现底图空白后停止并导出。"
    private var timer:Timer?
    private init() {
        let manager=FileManager.default
        let saved=manager.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("MotoNav-Diagnostics",isDirectory:true)
        let legacy=manager.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("map-pipeline",isDirectory:true)
        if let previous=MapReportFiles.latestTiming(in:[saved,legacy]) {
            files=[previous];status="已找到上次保存的衔接记录，可直接保存或分享。"
        }
    }
    func begin() {
        guard !recording && !exporting else {return}
        files=[];recording=true;status="正在记录地图衔接，最长 10 分钟。"
        MapPipelineTrace.begin()
        MapPipelineTrace.event("session-start",["maxWrite":BleLink.shared.maxWrite,"ready":BleLink.shared.isReady,"style":Settings.shared.theme])
        timer=Timer.scheduledTimer(withTimeInterval:600,repeats:false){[weak self] _ in self?.finish()}
    }
    func finish() {
        guard recording else {return}
        timer?.invalidate();timer=nil;recording=false;exporting=true;status="正在整理记录…"
        MapPipelineTrace.event("session-stop")
        MapPipelineTrace.finish{url in
            self.exporting=false
            self.files=url.map{[$0]} ?? []
            self.status=url == nil ? "记录保存失败，请重试。":"记录已保存，仅含地图准备、传输与确认的时间和状态。"
        }
    }
}
