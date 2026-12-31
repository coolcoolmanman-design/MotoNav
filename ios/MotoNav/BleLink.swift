import Foundation
import CoreBluetooth
import UIKit
import CoreMotion

/// 版本：跟随 App 版本（见 Config.swift 的 APP_VERSION）
///
/// 和圆屏的蓝牙连接（低功耗蓝牙）。协议和安卓版完全一样：
/// - 收件箱 RX：手机写文字指令（"R,120"、"#v,42"…）、文字图片（'B' 开头的二进制包）、
///   小地图大块数据（'M' 开头，iOS v0.2 起：地图块、路线，导航消息优先，空闲时再发）
/// - 发件箱 TX：圆屏通知手机（"T,W" 要天气、"S,…" 帧率统计、"K,类型,编号" 大块数据收齐…）
/// - 同一类状态消息在队列里只留最新一条；连上后把所有状态补发一遍
final class BleLink: NSObject, ObservableObject {
    static let shared = BleLink()

    private let serviceUUID = CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e")
    private let rxUUID = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")
    private let txUUID = CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")
    private let MAX_WRITE = 500
    private let IMG_HEADER = 10
    private let BULK_HEADER = 15

    @Published var status = "未连接"
    struct ScreenChoice:Identifiable { let id:UUID;let name:String }
    /// 曾连接圆屏（UserDefaults `ble_screen_history`）；换屏 sheet「历史设备」。
    struct ScreenHistoryEntry: Identifiable, Codable, Equatable {
        let id: UUID
        var name: String
        var lastConnectedAt: Date
    }
    @Published private(set) var screenName=""
    @Published private(set) var screenBattery:Int?
    /// Connect / 圆屏 Tab 仍读 batteryPercent / peripheralName（fork 壳）
    var batteryPercent: Int? { screenBattery }
    var peripheralName: String? { peripheral?.name ?? (screenName.isEmpty ? nil : screenName) }
    /// #G 传感器通道是否就绪
    var sensorChannelReady: Bool { isReady && txNotifyReady }
    @Published private(set) var screenCharging=false
    /// musicA.50：电量管理页电压 / 近几小时折线
    @Published private(set) var batteryMillivolts: Int?
    struct BatterySample: Identifiable {
        let id = UUID()
        let date: Date
        let percent: Int
    }
    @Published private(set) var batteryHistory: [BatterySample] = []
    private let batteryHistoryMaxAge: TimeInterval = 6 * 3600
    private let batteryHistoryMinGap: TimeInterval = 60
    @Published private(set) var availableScreens:[ScreenChoice]=[]
    /// FO-287：持久化历史设备（点按即可换连，无需杀进程）
    @Published private(set) var screenHistory:[ScreenHistoryEntry]=[]
    private let screenHistoryKey = "ble_screen_history"
    private let screenHistoryLimit = 12
    private var screenChoices:[UUID:CBPeripheral]=[:]
    private var choosingScreen=false
    @Published private(set) var mediaLyricsSupported = false
    @Published private(set) var mediaLyricsActive = false
    @Published private(set) var mediaAMSControls = 0
    @Published var mediaLyricsStatus = ""
    @Published var mediaSongInfo = ""
    @Published private(set) var mediaHIDSupported = false
    @Published private(set) var mediaHIDReady = false
    @Published private(set) var mediaHIDMode = false
    @Published private(set) var verified = false
    private var buildingProbe = BleCapabilityProbe()
    private var buildingQueries: Int { buildingProbe.attempts }
    private var txNotifyReady = false
    @Published private(set) var buildingsSupported = false
    @Published private(set) var crossSupported = false          // musicA.26 路口放大图（bulk type 9）
    @Published var isReady = false
    private(set) var sentCount = 0
    @Published private(set) var sentCountUI = 0
    @Published var lastSent = ""
    private var lastSentPublishAt = Date.distantPast
    @Published var screenStats = ""
    // iOS v0.6 圆屏每 2 秒回报的 "S,帧率,画一帧,推屏,屏幕MHz,画地图,画边框,快速刷屏,底图,核心数"（只在显示小地图时才发）
    @Published var screenFps = ""
    @Published var screenMHz = -1                   // -1 = 还不知道
    @Published var screenFast = -1
    @Published var statAt = Date.distantPast

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var txChar: CBCharacteristic?
    private var wantConnected = true
    private var handshake=BleHandshakeClock()
    private var connectionRetries=0
    private var retryAfter=0.0
    // 0.16.2.266 断联诊断计数（调试信息「蓝牙链路」行）
    @Published private(set) var linkDiagSummary = "断联0次"
    private var disconnectCount = 0
    private var lastDisconnectReason = ""
    private var bulkTimeoutCount = 0
    private var reconnectCount = 0
    private var readySince: Date?
    private var lastWatchdogAt = Date.distantPast
    private func refreshLinkDiag() {
        let reason = lastDisconnectReason.isEmpty ? "" : " 最近:\(lastDisconnectReason)"
        linkDiagSummary = "断联\(disconnectCount)次 重连\(reconnectCount)次 大包写超时\(bulkTimeoutCount)次\(reason)"
    }

    // 发送队列
    private struct Out { let key: String?; var data: Data }
    private var queue: [Out] = []
    private var bulkQ = BleBulkWriteQueue()
    private var bulkWriteSerial = 0
    private var bulkBarrier = BleBulkBarrier()
    private var mapReceipt=BleMapReceipt()
    private var mapMeter=BleMapWireMeter()
    private var lastWasCommand=false
    private var lastBackpressureAt=0.0
    var mapBytesPerSecond:Double? {mapMeter.rate}
    private var lastState: [String: String] = [:]          // 文字状态（重连后补发）
    private var stateOrder: [String] = []
    private var lastImg: [Int: (w: Int, h: Int, data: Data)] = [:]
    private var imgId = [Int](repeating: 0, count: 15)
    private var phoneClock=PhoneClockSync()
    private var clockWriteID=0
    private var clockObserver:NSObjectProtocol?
    private var heartbeat: Timer?
    private var lastWriteAt = Date.distantPast
    private var writePacer = BleWritePacer()
    private var pumpScheduled = false
    private var lastBulkProgressAt=0.0
    private var attWriteStartedAt=0.0
    private var lastATTTraceAt=0.0

    /// 圆屏发来的通知（主线程回调）
    var onNotify: ((String) -> Void)?

    override init() {
        super.init()
        screenHistory = Self.loadScreenHistory(key: screenHistoryKey)
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "motonav.central"])
        clockObserver=NotificationCenter.default.addObserver(forName:UIApplication.significantTimeChangeNotification,object:nil,queue:.main){[weak self] _ in self?.syncPhoneClock(force:true)}
        heartbeat = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in   // 0.16.2.220（L4）.common mode 见下行
            self?.syncPhoneClock()
            self?.checkConnectionSetup()
            self?.watchdogReconnect()
            self?.requestBuildingCapability()
            MusicBridge.shared.syncLyrics()
            MusicBridge.shared.pollMetadata()
            guard let self = self, self.isReady, self.queue.isEmpty, !self.bulkQ.hasData,
                  Date().timeIntervalSince(self.lastWriteAt) > 1.5 else { return }
            self.send("P")
        }
        if let heartbeat { RunLoop.main.add(heartbeat, forMode: .common) }
    }

    var bluetoothAvailable:Bool {central.state == .poweredOn}

    var connectionSummary:String {
        if isReady {
            if !verified { return "请按圆屏提示完成配对" }
            let name=screenName.isEmpty ? "圆屏":screenName
            return name+" 已连接"+(screenBattery.map{" · \($0)%"+(screenCharging ? " 充电中":"")} ?? "")
        }
        if status.contains("权限") { return "请在 iPhone 设置中允许蓝牙访问" }
        if status.contains("没打开") { return "请打开 iPhone 蓝牙" }
        if status.contains("搜索") { return "正在搜索圆屏…" }
        if status.contains("连接") && !status.contains("未连接") { return "正在连接圆屏…" }
        if status.contains("不可用") || status.contains("找不到") { return "圆屏暂不可用，请检查电源后重试" }
        return "圆屏未连接"
    }

    // MARK: - 连接

    func beginScreenSelection() {
        choosingScreen=true;availableScreens=[];screenChoices=[:]
        if let p=peripheral {addScreenChoice(p)}
        // 历史设备：系统已知外设预热进 screenChoices，点按即可换连（无需正在广播）
        if central.state == .poweredOn, !screenHistory.isEmpty {
            let ids = screenHistory.map(\.id)
            for p in central.retrievePeripherals(withIdentifiers: ids) {
                screenChoices[p.identifier] = p
            }
        }
        guard central.state == .poweredOn else{return}
        central.scanForPeripherals(withServices:[serviceUUID],options:nil)
    }
    func endScreenSelection() {
        guard choosingScreen else{return}
        choosingScreen=false;central.stopScan()
        if wantConnected && (peripheral == nil || peripheral?.state == .disconnected) {connect()}
    }
    private func addScreenChoice(_ p:CBPeripheral) {
        screenChoices[p.identifier]=p
        if !availableScreens.contains(where:{$0.id==p.identifier}) {
            availableScreens.append(ScreenChoice(id:p.identifier,name:p.name ?? "MotoNav 圆屏"))
        }
    }
    /// 选定圆屏：断开当前 → 绑定并连接（历史 / 附近同一路径；热切换）。
    func selectScreen(_ id:UUID) {
        guard central.state == .poweredOn else{return}
        let chosen: CBPeripheral?
        if let cached = screenChoices[id] {
            chosen = cached
        } else if let retrieved = central.retrievePeripherals(withIdentifiers: [id]).first {
            screenChoices[id] = retrieved
            chosen = retrieved
        } else {
            status = "找不到该圆屏，请靠近后重新搜索"
            return
        }
        guard let chosen else { return }
        choosingScreen=false;central.stopScan()
        if peripheral === chosen,chosen.state == .connected {return}
        // 先断当前，再连所选（历史设备可达，无需杀 App）
        if let old=peripheral, old !== chosen {central.cancelPeripheralConnection(old)}
        peripheral=nil;wantConnected=true;connectionRetries=0;retryAfter=0
        UserDefaults.standard.set(id.uuidString,forKey:"ble_peripheral")
        let histName = screenHistory.first(where:{$0.id==id})?.name
        rememberScreen(id: id, name: chosen.name ?? histName ?? "MotoNav 圆屏")
        attach(chosen)
    }

    private func rememberScreen(id: UUID, name: String) {
        var next = screenHistory.filter { $0.id != id }
        next.insert(ScreenHistoryEntry(id: id, name: name, lastConnectedAt: Date()), at: 0)
        if next.count > screenHistoryLimit { next = Array(next.prefix(screenHistoryLimit)) }
        screenHistory = next
        Self.saveScreenHistory(next, key: screenHistoryKey)
    }

    private static func loadScreenHistory(key: String) -> [ScreenHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: key) else {
            // 迁移：仅有 ble_peripheral 时也进历史，方便首次打开 sheet
            if let idStr = UserDefaults.standard.string(forKey: "ble_peripheral"),
               let id = UUID(uuidString: idStr) {
                return [ScreenHistoryEntry(id: id, name: "MotoNav 圆屏", lastConnectedAt: Date())]
            }
            return []
        }
        return (try? JSONDecoder().decode([ScreenHistoryEntry].self, from: data)) ?? []
    }

    private static func saveScreenHistory(_ entries: [ScreenHistoryEntry], key: String) {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
    func forgetOtherPhones() {
        guard isReady,verified else{return}
        sendOnce("#UNPAIR")
    }

    func connect() {
        connectionRetries=0;retryAfter=0
        wantConnected = true
        guard central.state == .poweredOn else { status = "蓝牙没打开"; return }
        if let p = peripheral,p.state == .connected {
            if !isReady { discover(p) };return
        }
        if let p = peripheral,p.state == .connecting { return }
        // 先找系统已经连着的（比如 App 重启后）
        let known = central.retrieveConnectedPeripherals(withServices: [serviceUUID])
        if let p = known.first { attach(p); return }
        if let idStr = UserDefaults.standard.string(forKey: "ble_peripheral"), let id = UUID(uuidString: idStr),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            attach(p)                                   // 直接连上次那块（不用扫描，圆屏开机就自动连上）
            return
        }
        status = "正在搜索圆屏…"
        central.scanForPeripherals(withServices: [serviceUUID], options: nil)
    }

    func disconnect() {
        wantConnected = false
        // musicA.86+/0.16.2.80+：立刻假离线，停心跳 P / 时钟，避免 #OFF 后又写出队尾消息清掉固件 appBye。
        isReady = false
        txNotifyReady = false
        verified = false
        handshake.begin(.idle,now:ProcessInfo.processInfo.systemUptime)
        central.stopScan()
        queue.removeAll()
        bulkQ.reset(); bulkBarrier.reset(); bulkWriteSerial += 1
        mapReceipt.reset(); mapMeter.reset(); lastWasCommand = false
        if let p = peripheral, let rx = rxChar {
            // zelda40.2：发 #OFF 强制离线，挡住 HID 自动重连后的假 ready。
            // 直接写特征值（isReady 已 false，pump/sendOnce 不会再发别的）。
            let off = Data("#OFF".utf8)
            let useResponse = rx.properties.contains(.write)
                && off.count <= p.maximumWriteValueLength(for: .withResponse)
            p.writeValue(off, for: rx, type: useResponse ? .withResponse : .withoutResponse)
            lastWriteAt = Date()
            // 0.16.2.220（审核 M1）：捕获断开时的 peripheral 并校验同一性。
            // 旧版取执行时的 self.peripheral，点断开立刻点连接时新外设会被误杀。
            let target = p
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self, self.peripheral === target else { return }
                self.rxChar = nil; self.txChar = nil
                self.central.cancelPeripheralConnection(target)
            }
        } else if let p = peripheral {
            rxChar = nil; txChar = nil
            central.cancelPeripheralConnection(p)
        }
        MotionG.shared.stop()
        MusicBridge.shared.resetAMS()
        status = "未连接"
    }

    private func attach(_ p: CBPeripheral) {
        isReady = false; txNotifyReady = false
        screenName=p.name ?? "MotoNav";screenBattery=nil;screenCharging=false
        buildingsSupported = false
        crossSupported = false
        mediaHIDSupported = false; mediaHIDReady = false; mediaHIDMode = false; mediaLyricsSupported = false; mediaLyricsActive = false; mediaAMSControls = 0; verified = false; buildingProbe.reset()
        MusicBridge.shared.resetAMS()
        peripheral = p
        p.delegate = self
        rxChar=nil;txChar=nil
        if p.state == .connected { discover(p);return }
        status = "正在连接…"
        handshake.begin(.connecting,now:ProcessInfo.processInfo.systemUptime)
        central.connect(p, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
                                      CBConnectPeripheralOptionNotifyOnConnectionKey: true])   // 0.16.2.266 后台断/连唤醒
    }

    private func discover(_ p: CBPeripheral) {
        guard p === peripheral else { return }
        status="已连接，正在读取圆屏服务…"
        handshake.begin(.services,now:ProcessInfo.processInfo.systemUptime)
        p.discoverServices([serviceUUID])
    }
    private func checkConnectionSetup() {
        guard wantConnected,central.state == .poweredOn,handshake.expired(now:ProcessInfo.processInfo.systemUptime) else { return }
        connectionRetries += 1
        retryAfter=ProcessInfo.processInfo.systemUptime+(connectionRetries>=3 ? 10 : 2)   // 0.16.2.266 同上
        if connectionRetries>=3 { status="圆屏暂不可用，稍后自动重试；也可点连接重试" }
        else { status="连接步骤超时，正在重新连接（\(connectionRetries)/3）" }
        if let p=peripheral {central.cancelPeripheralConnection(p)}
    }
    private func retryConnection(_ p:CBPeripheral) {
        let delay=max(0,retryAfter-ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline:.now()+delay){[weak self] in
            guard let self=self,self.wantConnected,!self.choosingScreen,self.central.state == .poweredOn,self.peripheral === p,p.state == .disconnected else{return}
            self.attach(p)
        }
    }

    /// 0.16.2.266 重连看门狗：didDisconnect 的一次性 retryConnection 若因
    /// 蓝牙未就绪/正在选屏/外设被换等 guard 落空，旧版再无任何重触发，
    /// 导航中就一直断着。每 2s 心跳兜底检查，5s 节流自动重连。
    private func watchdogReconnect() {
        guard wantConnected, !choosingScreen, central.state == .poweredOn, !isReady else { return }
        guard Date().timeIntervalSince(lastWatchdogAt) >= 5 else { return }
        if let p = peripheral {
            guard p.state == .disconnected else { return }
            lastWatchdogAt = Date(); reconnectCount += 1; refreshLinkDiag()
            attach(p)
        } else {
            lastWatchdogAt = Date(); reconnectCount += 1; refreshLinkDiag()
            connect()
        }
    }
    private func requestBuildingCapability() {
        guard buildingProbe.next(ready: isReady && txNotifyReady, supported: buildingsSupported, now: Date().timeIntervalSinceReferenceDate) else { return }
        sendOnce("#GB?")
    }

    func retryBuildingCapability() { buildingProbe.reset(); requestBuildingCapability() }

    var maxWrite: Int {
        guard let p = peripheral else { return 20 }
        let response = rxChar?.properties.contains(.write) == true ? p.maximumWriteValueLength(for: .withResponse) : MAX_WRITE
        return min(min(p.maximumWriteValueLength(for: .withoutResponse), response), MAX_WRITE)
    }

    func syncPhoneClock(force:Bool=false) {
        guard isReady,verified else{return}
        let now=Date()
        if let message=phoneClock.message(wall:now.timeIntervalSince1970,uptime:ProcessInfo.processInfo.systemUptime,
            offset:TimeZone.current.secondsFromGMT(for:now),force:force){sendClock(message)}
    }
    private func sendClock(_ message:String) {
        guard isReady,let p=peripheral,let rx=rxChar else {return}
        let data=Data(message.utf8)
        // #TIME is 22 bytes in UTC+8, exceeding a default 20-byte command write.
        // Share the existing one-in-flight ATT queue so this write is acknowledged
        // and never overlaps a map's acknowledged write. It is not an M packet.
        if rx.properties.contains(.write),data.count<=p.maximumWriteValueLength(for:.withResponse) {
            clockWriteID=(clockWriteID+1)&255
            bulkQ.replace(type:0,id:clockWriteID,packets:[data],prioritize:true)
            pump()
        } else if data.count<=p.maximumWriteValueLength(for:.withoutResponse) {sendOnce(message)}
    }

    // MARK: - 发送

    private func keyOf(_ msg: String) -> String {
        if msg.hasPrefix("#") { return String(msg.split(separator: ",", maxSplits: 1).first ?? "") }
        if msg == "P" { return "P" }
        return "NAV"                                    // 导航方向、到达 A、清屏 C
    }

    /// 发一条文字消息（同类型只留最新）
    func send(_ msg: String) {
        if msg.hasPrefix("#TIME,"){sendClock(msg);return}
        let k = keyOf(msg)
        if msg == "C" {                                 // 清屏：状态全部忘掉（亮度、风格、方向这些设置除外）
            let keep: Set<String> = ["#b", "#t", "#BC", "#R", "#Q", "#n", "#m", "#r", "#w", "#3D", "#ATMO", "#BEE", "#WF"]   // 0.16.2.253 保留 Beeline 档位与表盘状态
            lastState = lastState.filter { keep.contains($0.key) }
            stateOrder = stateOrder.filter { keep.contains($0) }
            lastImg.removeAll()
            queue.removeAll { $0.key?.hasPrefix("B") == true }
        }
        // ui.5：到达帧 "A,0" 是一次性事件，不进重连补发缓存。否则断连重连时
        // onLinkReady() 会整批复发，固件收到就 inNav=true / navDist=0，
        // 圆屏从待机页跳回「剩余 0」的导航页。本帧仍正常入队，庆祝动画不受影响。
        let arrivalFrame = (msg == "A,0")
        let tripSummary = msg.hasPrefix("#O")   // 行程总结也是一次性帧，别在 lastState 里越攒越多
        if k != "P" && !arrivalFrame && !tripSummary {
            if lastState[k] == nil { stateOrder.append(k) }
            lastState[k] = msg
        }
        enqueue(k, Data(msg.utf8))
        pump()
    }

    /// 只发一次、不记下来重连后补发（屏幕速度 #q、快速刷屏 #f：圆屏收到会存起来并重启，补发会造成反复重启）
    func sendOnce(_ msg: String) {
        // 0.16.2.220（审核 L3）：断连期间 sendOnce 入队后会在 onLinkReady 被
        // removeAll 静默丢弃（发了等于没发且无提示）。未就绪时直接丢弃并记状态，
        // 让调用方/用户知道没发出去（#q/#f 这类重启类命令尤其不能假装成功）。
        guard isReady else {
            status = "圆屏未连接，命令未发送：\(msg)"
            MapPipelineTrace.event("sendonce-dropped-offline", ["msg": msg])
            return
        }
        enqueue(keyOf(msg), Data(msg.utf8))
        pump()
    }

    /// 圆屏屏幕数据线速度 40 / 60 / 80 MHz（圆屏保存后自动重启）
    func setScreenMHz(_ v: Int) {
        guard [40, 60, 80].contains(v) else { return }
        screenMHz = v
        sendOnce("#q,\(v)")
    }

    /// 快速刷屏开 / 关（圆屏保存后自动重启）
    func setScreenFast(_ on: Bool) {
        screenFast = on ? 1 : 0
        sendOnce(on ? "#f,1" : "#f,0")
    }

    /// 导航会话结束：丢弃导航瞬时帧的缓存与未发送队列项。
    /// onLinkReady() 重连时会整批补发 lastState；若不清除，上一趟的 A,0 / 方向帧 /
    /// #e 剩余里程会把圆屏重新拉回导航页（剩余显示 0）。队列里排在 C 之后的尾帧同理，
    /// BLE 写有 pacer，看起来就像「结束后过一会儿又自己回去了」。
    /// 只清缓存与队列，不向圆屏发任何命令，避免抢关到达庆祝和设备端 OK。
    /// #z（巡航）、#M1/#M0（进度开关）是持久状态，故意保留；导航途中重连还要靠
    /// "NAV" 缓存恢复画面，所以本方法只在会话真正结束时调用。
    func dropNavigationTransient() {
        let keys: Set<String> = ["NAV", "#e", "#p", "#v", "#g", "#k", "#c", "#j",
                                 "#u", "#x", "#y", "#h", "#o", "#J"]
        func isNav(_ key: String) -> Bool {
            keys.contains(key) || key.hasPrefix("#O")
        }
        lastState = lastState.filter { !isNav($0.key) }
        stateOrder.removeAll { isNav($0) }
        queue.removeAll { out in
            guard let key = out.key else { return false }
            return isNav(key)
        }
    }

    /// Drop cached weather before resetting the screen; reconnect must not replay stale data.
    func clearWeather() {
        let slots = [3, 4, 7, 8, 9, 10, 11]
        for key in ["#W", "#WX"] { lastState.removeValue(forKey: key) }
        stateOrder.removeAll { $0 == "#W" || $0 == "#WX" }
        for slot in slots { lastImg.removeValue(forKey: slot) }
        queue.removeAll { out in
            guard let key = out.key else { return false }
            return key == "#W" || key == "#WX" || slots.contains { key.hasPrefix("B\($0):") }
        }
        for slot in slots { enqueueImage(slot: slot, w: 0, h: 0, data: Data()) }
        sendOnce("#WXRESET")
    }

    /// Remove queued/cached lyrics before an OFF command; no media-mode command here.
    func sendLyricsMode(_ message: String) {
        if message == "#ML,0" {
            queue.removeAll { $0.key == "#LY" || $0.key?.hasPrefix("B12:") == true }
            lastState.removeValue(forKey: "#LY"); stateOrder.removeAll { $0 == "#LY" }
        }
        send(message)
        if message == "#ML,0" { sendImage(slot: 12, w: 0, h: 0, data: Data()) }
    }

    /// 发一张文字图片（4 位灰度，两个像素一个字节）；w = 0 表示清空这一栏
    func sendImage(slot: Int, w: Int, h: Int, data: Data) {
        guard imgId.indices.contains(slot) else { return }
        lastImg[slot] = (w, h, data)
        enqueueImage(slot: slot, w: w, h: h, data: data)
        pump()
    }

    /// 发一份小地图大块数据（地图块 / 路线）。同类型还没发完的旧数据直接作废。
    /// 每片：'M' 类型 编号 总片数(2) 片序号(2) 总字节(4) 偏移(4) + 数据
    /// prio：插队优先级（预览 20 > 路口图全图/路线 10 > 底图 0）；pumpNow=false 只入队不启动，
    /// 让调用方能把两段数据按顺序摆好再一次性开闸（两段式路口图就靠这个）。
    /// 0.16.2.233：返回是否真入队。guard 丢弃（type14 在途/BLE 未就绪/包太小）
    /// 返回 false，调用方据此回滚状态——.232 静默丢弃后 mfcId/mfcAcked/补发
    /// 计数照常递增，状态与固件实际不一致，补发指向从未发出的帧。
    @discardableResult
    func sendBulk(type: Int, id: Int, data: Data, prio: Int = -1, pumpNow: Bool = true, append: Bool = false) -> Bool {
        guard isReady else { return false }
        if type==3,bulkPending(type:type,id:id) {return false}
        // 0.16.2.232：type14 大帧（实测 51KB/107片）BLE 发完需数秒，期间新帧/补发
        // replace 会删掉在途帧剩余分片，固件永远收不齐整帧（串口 rx start 连跳 id、
        // 无 [MFC] ok）。在途时新帧直接丢弃（下一周期再取），绝不 replace 掐断；
        // ACK 丢失补发走队列已空路径，不受影响。.233 流水线化后取图可与传输
        // 并行，但发送端这条 guard 不变（.230 教训）。
        if type==14,bulkQ.contains(type:type) {return false}
        let payload = maxWrite - BULK_HEADER
        if payload < 100 { return false }               // 没协商到大数据包就不发
        let parts = (data.count + payload - 1) / payload
        if parts == 0 || parts > 4000 { return false }
        let total = data.count
        MapPipelineTrace.event("bulk-queued",["type":type,"id":id,"bytes":total,"parts":parts,"maxWrite":maxWrite,"payload":payload])
        var packets: [Data] = []
        for p in 0..<parts {
            let off = p * payload
            let len = min(payload, total - off)
            var pkt = Data([UInt8(ascii: "M"), UInt8(type), UInt8(id & 0xFF),
                            UInt8(parts & 0xFF), UInt8((parts >> 8) & 0xFF), UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF),
                            UInt8(total & 0xFF), UInt8((total >> 8) & 0xFF), UInt8((total >> 16) & 0xFF), UInt8((total >> 24) & 0xFF),
                            UInt8(off & 0xFF), UInt8((off >> 8) & 0xFF), UInt8((off >> 16) & 0xFF), UInt8((off >> 24) & 0xFF)])
            pkt.append(data.subdata(in: off..<(off + len)))
            packets.append(pkt)
        }
        if type==3,let tail=packets.last {
            mapReceipt.begin(id:id,tail:tail)
            mapMeter.begin(id:id,bytes:total,at:ProcessInfo.processInfo.systemUptime)
        }
        // 路线（2）、路口图（9 全图 / 10 预览）都有时效性：路口图排在几百片底图后面会晚 2~3 秒，
        // 路上就是「过了路口才闪一下」。预览优先于全图，全图优先于底图。
        // 这里写死 9/10 而不引用 CrossImageSender：那个文件被 #if canImport(UIKit) 包着，
        // 让 BleLink 反向依赖它会平白多一层编译条件。
        let p = prio >= 0 ? prio : (type == 10 ? 20 : (type == MapFeeder.TYPE_ROUTE || type == 9 ? 10 : 0))
        bulkQ.replace(type:type,id:id,packets:packets,prioritize:p > 0,prio:p,append:append)
        bulkKB += total / 1024
        if pumpNow { pump() }
        return true
    }

    /// 还有大块数据没发完
    var bulkPending: Bool {bulkQ.hasData || (mapReceipt.current.map{mapReceipt.blocks(id:$0.id,now:ProcessInfo.processInfo.systemUptime)} ?? false)}
    func bulkPending(type:Int,id:Int)->Bool {
        bulkQ.contains(type:type,id:id) || (type==3 && mapReceipt.blocks(id:id,now:ProcessInfo.processInfo.systemUptime))
    }
    /// 0.16.2.256：大包（type 3 原版/卫星图等）发完最后一片后等待固件解码回 K,3 的收据窗口也视为在途，
    /// 彻底杜绝 checkResend 在收据窗内误把 3 次重试空烧完导致丢片后永久空白！
    func bulkPending(type:Int)->Bool { bulkQ.contains(type:type) || (type == 3 && mapReceipt.current != nil) }
    func cancelMapTransfers() {bulkQ.cancel(types:[1,3]);mapReceipt.reset();mapMeter.cancel()}
    /// 作废某一 bulk 类型尚未发完的分包（电子吧唧 type 7 在导航开始时调用）。
    func cancelBulk(type: Int) { bulkQ.cancel(types: [type]) }
    /// WiFi 接管某类大块时清掉 BLE 队列里同类型碎片，避免双通道抢带宽（WiFi 地图加速）
    func clearBulk(type: Int) {
        bulkQ.cancel(types: [type])
        bulkWriteSerial += 1
        pump()
    }
    func mapPayloadRemaining(id:Int)->Int {bulkQ.payloadRemaining(type:3,id:id)}
    @Published var bulkKB = 0                         // 累计发了多少 KB 地图数据（调试用）

    private func enqueue(_ key: String, _ data: Data) {
        if let i = queue.firstIndex(where: { $0.key == key }) { queue[i].data = data }
        else { queue.append(Out(key: key, data: data)) }
    }

    private func header(_ slot: Int, _ id: Int, _ part: Int, _ parts: Int, _ w: Int, _ h: Int, _ off: Int) -> Data {
        Data([UInt8(ascii: "B"), UInt8(slot), UInt8(id & 0xFF), UInt8(part), UInt8(parts),
              UInt8(w & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(h & 0xFF),
              UInt8(off & 0xFF), UInt8((off >> 8) & 0xFF)])
    }

    private func enqueueImage(slot: Int, w: Int, h: Int, data: Data) {
        queue.removeAll { $0.key?.hasPrefix("B\(slot):") == true }
        imgId[slot] = (imgId[slot] + 1) & 0xFF
        let id = imgId[slot]
        if w == 0 || data.isEmpty {
            queue.append(Out(key: "B\(slot):\(id):0", data: header(slot, id, 0, 1, 0, 0, 0)))
            return
        }
        let payload = maxWrite - IMG_HEADER
        if payload < 16 { return }
        let parts = (data.count + payload - 1) / payload
        if parts > 32 { return }
        for p in 0..<parts {
            let off = p * payload
            let len = min(payload, data.count - off)
            var pkt = header(slot, id, p, parts, w, h, off)
            pkt.append(data.subdata(in: off..<(off + len)))
            queue.append(Out(key: "B\(slot):\(id):\(p)", data: pkt))
        }
    }

    /// Position/turn commands retain priority. Maps use one acknowledged ATT write at a time;
    /// decorative text bitmaps yield until the map transfer finishes.
    private func pump() {
        guard isReady, let p = peripheral, let rx = rxChar else { return }
        let responses = rx.properties.contains(.write)
        while true {
            let command = queue.firstIndex { $0.key?.hasPrefix("B") != true }
            let now=ProcessInfo.processInfo.systemUptime
            let head=bulkQ.peek
            let responseRequired=head.map{part -> Bool in
                guard responses else {return false}
                if part.type==0 || !rx.properties.contains(.writeWithoutResponse) {return true}
                let seq=Int(part.data[5])|Int(part.data[6])<<8
                let count=Int(part.data[3])|Int(part.data[4])<<8
                return bulkBarrier.requiresResponse(seq:seq,parts:count,retry:part.attempts>0)
            } ?? false
            let bulkReady=bulkQ.canStart && BleBulkBarrier.canStart(response:responseRequired,canWithout:p.canSendWriteWithoutResponse)
            let favorBulk=lastWasCommand && (command.map{queue[$0].key=="#p"} ?? false)
            let choice = BleOutboundPriority.choose(commandReady: command != nil && p.canSendWriteWithoutResponse,
                bulkReady:bulkReady,bulkPending:bulkQ.hasData,
                imageReady:!queue.isEmpty && p.canSendWriteWithoutResponse,favorBulk:favorBulk)
            if choice == .idle {
                if bulkQ.canStart,!bulkReady,now-lastBackpressureAt>=1 {
                    lastBackpressureAt=now
                    MapPipelineTrace.event("bulk-backpressure",["canWithout":p.canSendWriteWithoutResponse,"needsResponse":responseRequired,"bulkQueued":bulkQ.queuedCount])
                }
                return
            }
            guard writePacer.take(now: now) else {
                if !pumpScheduled {
                    pumpScheduled = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + writePacer.delay(now: now)) { [weak self] in
                        guard let self = self else { return }
                        self.pumpScheduled = false; self.pump()
                    }
                }
                return
            }
            if choice == .bulk, let part = bulkQ.next() {
                let clockCommand=part.type == 0
                let seq = clockCommand ? 0 : Int(part.data[5]) | Int(part.data[6]) << 8
                let parts = clockCommand ? 1 : Int(part.data[3]) | Int(part.data[4]) << 8
                lastWasCommand=false
                let response = responses && (clockCommand || !rx.properties.contains(.writeWithoutResponse) || bulkBarrier.needsResponse(seq: seq, parts: parts,
                    retry: part.attempts > 1, commandReady: p.canSendWriteWithoutResponse))
                traceBulk(part, event: "bulk-write", response: response)
                if part.type==3,seq==parts-1 {mapMeter.tailIssued(id:part.id)}
                if response {
                    bulkWriteSerial += 1; let serial = bulkWriteSerial
                    attWriteStartedAt=ProcessInfo.processInfo.systemUptime
                    p.writeValue(part.data, for: rx, type: .withResponse)
                    // 0.16.2.266：旧版 ATT 写 5s 无回执直接 cancel 连接——导航中
                    // 大包传输+固件忙于画帧（100ms+/帧）时回执偶发迟到就自断联，
                    // 是「不定时断联」的头号嫌疑。改三段宽限 5/10/15s，计数诊断，
                    // 满 15s 仍无回执才判定链路真死并断开重连。
                    for (stage, delay) in [(1, 5.0), (2, 10.0), (3, 15.0)] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard let self = self, self.isReady, self.bulkWriteSerial == serial, self.bulkQ.inFlight != nil else { return }
                            self.bulkTimeoutCount += 1; self.refreshLinkDiag()
                            MapPipelineTrace.event("bulk-write-timeout", ["type": part.type, "id": part.id, "stage": stage])
                            if stage == 3 {
                                self.lastDisconnectReason = "大包写15s无回执(type\(part.type))"
                                self.isReady = false; self.central.cancelPeripheralConnection(p)
                            }
                        }
                    }
                } else {
                    p.writeValue(part.data, for: rx, type: .withoutResponse)
                    _ = bulkQ.complete(success: true)
                    mapPartCompleted(part)
                }
            } else {
                lastWasCommand=choice == .command
                var o = queue.remove(at: choice == .command ? command! : 0)
                // 0.16.2.220（审核 M2）：文字命令不查 MTU 整包 writeWithoutResponse，
                // #u 路况包可达 480 字节，MTU 小时被截断/丢弃且无日志。
                // 超限时在逗号边界截断（#u/#c 等逗号分隔协议保留完整字段，
                // 优先保留前方路段）；图片分片（B key）本就按 maxWrite 切，不动。
                let writeCap = p.maximumWriteValueLength(for: .withoutResponse)
                if o.key?.hasPrefix("B") != true, o.data.count > writeCap, writeCap >= 20 {
                    var cut = Data(o.data.prefix(writeCap))
                    if let text = String(data: cut, encoding: .utf8),
                       let comma = text.lastIndex(of: ",") {
                        cut = Data(text[..<comma].utf8)
                    }
                    MapPipelineTrace.event("cmd-truncated", ["key": o.key ?? "", "from": o.data.count, "to": cut.count, "cap": writeCap])
                    o.data = cut
                }
                p.writeValue(o.data, for: rx, type: .withoutResponse)
                sentCount += 1
                if sentCount - sentCountUI >= 20 || Date().timeIntervalSince(lastSentPublishAt) >= 1 {
                    sentCountUI = sentCount
                    lastSentPublishAt = Date()
                    if o.key?.hasPrefix("B") != true, o.key != "P" {
                        lastSent = String(data: o.data, encoding: .utf8) ?? ""
                    }
                }
            }
            lastWriteAt = Date()
        }
    }

    private func mapPartCompleted(_ part:BleBulkWriteQueue.Part) {
        guard part.type==3,part.data.count>=BULK_HEADER else {return}
        let seq=Int(part.data[5])|Int(part.data[6])<<8, count=Int(part.data[3])|Int(part.data[4])<<8
        guard seq==count-1 else {return}
        let now=ProcessInfo.processInfo.systemUptime
        if let result=mapMeter.finish(id:part.id,at:now) {
            MapPipelineTrace.event("map-wire-finished",["id":part.id,"bytes":result.bytes,"seconds":result.seconds,"rate":mapMeter.rate ?? 0])
        }
        if mapReceipt.wireFinished(id:part.id,at:now) {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.3){[weak self] in self?.pollMapReceipt()}
        }
    }
    private func pollMapReceipt() {
        guard isReady,mapReceipt.waiting else {return}
        let now=ProcessInfo.processInfo.systemUptime
        if let id=mapReceipt.expire(now:now) {
            MapPipelineTrace.event("map-receipt-timeout",["id":id]);return
        }
        if let probe=mapReceipt.probe(now:now) {
            MapPipelineTrace.event("map-receipt-probe",["id":probe.id,"probe":probe.probes,"bytes":probe.tail.count])
            bulkQ.replace(type:3,id:probe.id,packets:[probe.tail],prioritize:true);pump()
        }
        if mapReceipt.waiting {DispatchQueue.main.asyncAfter(deadline:.now()+0.3){[weak self] in self?.pollMapReceipt()}}
    }
    private func traceBulk(_ part: BleBulkWriteQueue.Part, event: String, response: Bool = true) {
        guard part.type != 0 else {return}
        guard part.data.count >= BULK_HEADER else { return }
        let seq = Int(part.data[5]) | Int(part.data[6]) << 8
        let count = Int(part.data[3]) | Int(part.data[4]) << 8
        let now=ProcessInfo.processInfo.systemUptime
        if seq == 0 || seq == count - 1 || part.attempts > 1 || now-lastBulkProgressAt>=1 {
            lastBulkProgressAt=now
            MapPipelineTrace.event(event, ["type": part.type, "id": part.id, "seq": seq, "parts": count,
                "attempt": part.attempts, "response": response, "commandsQueued": queue.count, "bulkQueued": bulkQ.queuedCount])
        }
    }

    /// 连上后：设置类消息放最前，再补发其他状态和文字图片
    private func onLinkReady() {
        guard !isReady, txNotifyReady else { return }
        isReady = true
        readySince = Date()
        MapPipelineTrace.event("link-ready",["maxWrite":maxWrite,"ready":true])
        handshake.begin(.ready,now:ProcessInfo.processInfo.systemUptime)
        connectionRetries=0
        writePacer.reset()
        status = "已连接（数据包 \(maxWrite) 字节）"
        queue.removeAll()
        phoneClock=PhoneClockSync()
        bulkQ.reset(); bulkBarrier.reset(); bulkWriteSerial += 1
        mapReceipt.reset();mapMeter.reset();lastWasCommand=false
        if let b = lastState["#b"] { enqueue("#b", Data(b.utf8)) }
        for k in stateOrder where k != "#b" { if let v = lastState[k] { enqueue(k, Data(v.utf8)) } }
        for (slot, img) in lastImg { enqueueImage(slot: slot, w: img.w, h: img.h, data: img.data) }
        pump()
        Settings.shared.pushAll()
        requestBuildingCapability()
        MapFeeder.shared.resendAll()                    // 圆屏可能重启过：地图块和路线重发
        MotionG.shared.start()                          // 手机传感器 G 值兜底
        CoverBridge.shared.resendLast()                 // 封面 type 5 补发
        CoverQueueBridge.shared.resend()                // FO-225b：封面流队列 type 12 补发
        MusicBridge.shared.refresh(force: true)
        // 已绑气嘴时强制续发 #TP；async 避开 onLinkReady 同栈重入
        DispatchQueue.main.async { TpmsManager.shared.forceResend() }
    }
}

// MARK: - CoreBluetooth 回调

extension BleLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state != .poweredOn {
            isReady = false; txNotifyReady = false; buildingsSupported = false; crossSupported = false; mediaHIDSupported = false; mediaHIDReady = false; mediaHIDMode = false; mediaLyricsSupported = false; mediaLyricsActive = false; mediaAMSControls = 0; verified = false; buildingProbe.reset()
        MusicBridge.shared.resetAMS()
        }
        switch c.state {
        case .poweredOn: if wantConnected { connect() }
        case .unauthorized: status = "没有蓝牙权限：到“设置 → MotoNav”里打开蓝牙"
        case .poweredOff: status = "蓝牙没打开"
        default: status = "蓝牙不可用"
        }
    }

    func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let ps = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral], let p = ps.first {
            peripheral = p
            p.delegate = self
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        if choosingScreen {addScreenChoice(p);return}
        guard wantConnected else{return}
        if let current=peripheral,current.state == .connected || current.state == .connecting {return}
        c.stopScan()
        attach(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === peripheral else { return }
        status = "已连接，正在读取服务…"
        UserDefaults.standard.set(p.identifier.uuidString, forKey: "ble_peripheral")
        rememberScreen(id: p.identifier, name: p.name ?? (screenName.isEmpty ? "MotoNav 圆屏" : screenName))
        discover(p)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p === peripheral else { return }
        status = "连接失败，重试中…"
        mediaHIDSupported = false; mediaHIDReady = false; mediaHIDMode = false; mediaLyricsSupported = false; mediaLyricsActive = false; mediaAMSControls = 0; verified = false; buildingProbe.reset(); txNotifyReady = false
        MusicBridge.shared.resetAMS()
        isReady = false
        connectionRetries+=1
        retryAfter=ProcessInfo.processInfo.systemUptime+(connectionRetries>=3 ? 10 : 2)   // 0.16.2.266 30s→10s，导航中断联恢复更快
        handshake.begin(.idle,now:ProcessInfo.processInfo.systemUptime)
        lastDisconnectReason = "连接失败\((error as NSError?)?.code ?? 0)"
        refreshLinkDiag()
        if connectionRetries>=3 {status="圆屏暂不可用，稍后自动重试"}
        if wantConnected { retryConnection(p) }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p === peripheral else { return }
        disconnectCount += 1
        let nsErr = error as NSError?
        lastDisconnectReason = error == nil ? "无错误(对端断开/超距)"
            : "\(nsErr?.domain ?? "") \(nsErr?.code ?? 0)"
        // 稳定连接过（>30s）后的断联多为瞬时干扰，立即重连不吃历史退避；
        // 连上就断的抖动才走 connectionRetries 退避防打爆。
        if let since = readySince, Date().timeIntervalSince(since) > 30 {
            connectionRetries = 0; retryAfter = 0
        }
        readySince = nil
        refreshLinkDiag()
        screenBattery=nil;screenCharging=false
        MapPipelineTrace.event("link-disconnected",["ready":false])
        MotionG.shared.stop()
        isReady = false
        bulkQ.reset(); bulkBarrier.reset(); bulkWriteSerial += 1
        mapReceipt.reset();mapMeter.reset();lastWasCommand=false
        buildingsSupported = false
        mediaHIDSupported = false; mediaHIDReady = false; mediaHIDMode = false; mediaLyricsSupported = false; mediaLyricsActive = false; mediaAMSControls = 0; verified = false; buildingProbe.reset(); txNotifyReady = false
        MusicBridge.shared.resetAMS()
        MapFeeder.shared.onBuildingCapability()
        rxChar = nil;txChar=nil
        status = wantConnected ? "断开了，等圆屏回来自动重连…" : "未连接"
        handshake.begin(.idle,now:ProcessInfo.processInfo.systemUptime)
        if wantConnected { retryConnection(p) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === peripheral else { return }
        guard let s = p.services?.first(where: { $0.uuid == serviceUUID }) else { status = "找不到圆屏的服务"; return }
        p.discoverCharacteristics([rxUUID, txUUID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p === peripheral else { return }
        handshake.begin(.notifications,now:ProcessInfo.processInfo.systemUptime)
        for ch in s.characteristics ?? [] {
            if ch.uuid == rxUUID { rxChar = ch }
            if ch.uuid == txUUID {
                txChar=ch
                txNotifyReady = ch.isNotifying
                if !ch.isNotifying { p.setNotifyValue(true, for: ch) }
            }
        }
        if rxChar != nil {
            if txNotifyReady { onLinkReady() } else { status = "正在打开圆屏通知通道…" }
        } else { status = "找不到圆屏的收件通道" }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard p === peripheral else { return }
        guard ch === txChar else { return }
        txNotifyReady = error == nil && ch.isNotifying
        guard txNotifyReady else { isReady = false; status = "圆屏通知通道未就绪，请重新连接"; return }
        if rxChar != nil { onLinkReady() }
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) { pump() }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        guard p === peripheral, ch === rxChar, let part = bulkQ.inFlight else { return }
        let now=ProcessInfo.processInfo.systemUptime
        if part.type != 0,now-lastATTTraceAt>=1 {
            lastATTTraceAt=now
            MapPipelineTrace.event("att-response",["type":part.type,"id":part.id,"elapsed":max(0,now-attWriteStartedAt),"bulkQueued":bulkQ.queuedCount])
        }
        traceBulk(part, event: error == nil ? "bulk-write-response" : "bulk-write-error")
        bulkBarrier.reset()
        let result=bulkQ.complete(success:error == nil)
        if error==nil {mapPartCompleted(part)}
        else if result == .failed,part.type==3 {mapReceipt.reset();mapMeter.cancel()}
        pump()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard p === peripheral else { return }
        guard ch === txChar,error == nil, let d = ch.value else { return }
        if d.first == 0xa6 { MusicBridge.shared.receiveAMS(d); return }
        guard let raw = String(data: d, encoding: .utf8) else { return }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if BleAuthenticatedReply.accepts(s), !verified {
            verified = true; syncPhoneClock(force:true); buildingProbe.reset(); requestBuildingCapability(); Settings.shared.pushAll(); MapFeeder.shared.resendAll()
        }
        if s == "U,1" {return}
        if s == "TIME?" { syncPhoneClock(force:true); return }
        if s == "CAP,HID,1" {
            mediaHIDSupported = true
            sendOnce("#AMS?")
            MusicBridge.shared.syncMode(); MusicBridge.shared.refresh(force: true); return
        }
        if s == "CAP,LYR,1" {
            mediaLyricsSupported = true
            MusicBridge.shared.syncMode(); MusicBridge.shared.refresh(force: true); return
        }
        if s.hasPrefix("CAP,BDG,") {
            // 固件 CAP,BDG,2；吧唧 bulk type 7（musicA.46：若稍后 BDG,cached 则跳过）
            BadgeBridge.shared.resendIfPossible()
            return
        }
        if s.hasPrefix("BDG,cached,") {
            let mask = Int(s.split(separator: ",").last ?? "0") ?? 0
            BadgeBridge.shared.noteDeviceCached(mask: mask)
            return
        }
        if s == "CAP,BGR,1" {
            // musicA.17/46：能力广播；有 BGR,cached 则 App 跳过强制重推
            BackgroundBridge.shared.resendIfPossible()
            return
        }
        if s == "BGR,cached,1" {
            BackgroundBridge.shared.noteDeviceCached()
            return
        }
        if s == "CAP,CSP,1" {
            // musicA.50/52 中央组合精灵（bulk type 11）
            CenterSpriteBridge.shared.resendIfPossible()
            return
        }
        if s == "CSP,cached,1" {
            CenterSpriteBridge.shared.noteDeviceCached()
            return
        }
        if s == "CAP,CXG,1" {
            // musicA.26 固件支持路口放大图（bulk type 9）
            if !crossSupported { crossSupported = true }
            return
        }
        if s == "CAP,BLD,1" {
            if !buildingsSupported { buildingsSupported = true; MapFeeder.shared.onBuildingCapability() }
            return
        }
        let parts = s.split(separator: ",").map(String.init)
        if parts.first == "V",parts.count>=3 {
            // musicA.31：圆屏电池在位但油量计读到越界值时，旧固件会发 -1；旧逻辑直接置 nil，
            // 圆屏 tab 的「设备电量」就变成「—」。V,-1 只代表「这次没读到」，不是没电池，
            // 所以保留上一次的有效值（真断连/真拔电池时 didConnect/didDisconnect 会清空）。
            if let v = Int(parts[1]), (0...100).contains(v) {
                screenBattery = v
                recordBatterySample(v)
            }
            screenCharging=parts[2]=="1"
            if parts.count >= 5, let mv = Int(parts[4]), mv > 0 { batteryMillivolts = mv }
            return
        }
        if parts.first == "LP", parts.count >= 2, let on = Int(parts[1]) {
            Settings.shared.lowPowerReply(on)
            return
        }
        if parts.first == "LPA", parts.count >= 2, let on = Int(parts[1]) {
            Settings.shared.lowPowerAutoReply(on)
            return
        }
        if parts.first == "PBO", parts.count >= 2, let on = Int(parts[1]) {
            Settings.shared.pwrBatOffReply(on)
            return
        }
        if parts.first == "IDLEOFF", parts.count >= 2, let on = Int(parts[1]) {
            Settings.shared.idleAutoOffReply(on)
            return
        }
        if parts.first == "ML", parts.count == 2, ["0", "1"].contains(parts[1]) {
            mediaLyricsActive = parts[1] == "1"
            MusicBridge.shared.lyricsReply(mediaLyricsActive); return
        }
        if parts.first == "AMC", parts.count == 2, let mask = Int(parts[1]) {
            mediaAMSControls = mask & 7; return
        }
        if parts.first == "HID", parts.count == 3 {
            mediaHIDMode = parts[1] == "1"; mediaHIDReady = parts[2] == "1"
            MusicBridge.shared.refresh(force: true); return
        }
        if parts.first == "K", parts.count >= 3, let t = Int(parts[1]), let id = Int(parts[2]) {
            MapPipelineTrace.event("map-receipt",["type":t,"id":id])
            if t == 9 { crossSupported = true }      // 圆屏确认收到路口图 → 反证固件支持（CAP 丢了也能自愈）
            if t==3 {
                if let result=mapMeter.finish(id:id,at:ProcessInfo.processInfo.systemUptime) {
                    MapPipelineTrace.event("map-wire-finished",["id":id,"bytes":result.bytes,"seconds":result.seconds,"rate":mapMeter.rate ?? 0])
                }
                mapReceipt.acknowledge(id:id)
            }
            bulkQ.acknowledge(type: t, id: id)
            MapFeeder.shared.onAck(type: t, id: id)
            return
        }
        if parts.first == "N", parts.count >= 3, let t = Int(parts[1]), let id = Int(parts[2]) {
            MapPipelineTrace.event("map-nack", ["type": t, "id": id])
            if t == 3 { mapReceipt.acknowledge(id: id); mapMeter.cancel() }
            bulkQ.cancel(types: [t])
            MapFeeder.shared.onNack(type: t, id: id)
            return
        }
        if parts.first == "S", parts.count >= 4 {
            screenFps = parts[1]
            statAt = Date()
            var t = "小地图 \(parts[1]) 帧/秒（画一帧 \(parts[2]) 毫秒，推屏 \(parts[3]) 毫秒"
            if parts.count >= 5, let m = Int(parts[4]) { screenMHz = m; t += "，屏幕速度 \(m)MHz" }
            t += "）"
            if parts.count >= 8 {
                screenFast = Int(parts[7]) ?? -1
                t += "\n其中画地图 \(parts[5]) 毫秒，画边框和信息 \(parts[6]) 毫秒；快速刷屏\(parts[7] == "1" ? "开" : "关")"
            }
            if parts.count >= 10, parts[8] != "0" { t += "\n画地图里，高德底图占 \(parts[8]) 毫秒（\(parts[9]) 个核心一起画）" }
            screenStats = t
            return
        }
        onNotify?(s)
    }

    /// musicA.50：采样 V 到近几小时折线（最少间隔 60s，保留 6h）
    private func recordBatterySample(_ pct: Int) {
        let now = Date()
        if let last = batteryHistory.last, now.timeIntervalSince(last.date) < batteryHistoryMinGap {
            return
        }
        batteryHistory.append(BatterySample(date: now, percent: pct))
        let cut = now.addingTimeInterval(-batteryHistoryMaxAge)
        batteryHistory.removeAll { $0.date < cut }
    }
}

final class MotionG {
    static let shared = MotionG()
    private let mgr = CMMotionManager()
    private let q = OperationQueue()
    private var lastSent = Date.distantPast

    func start() {
        guard mgr.isDeviceMotionAvailable else { return }
        guard !mgr.isDeviceMotionActive else { return }
        q.maxConcurrentOperationCount = 1
        q.underlyingQueue = DispatchQueue(label: "motiong.sample", qos: .utility)
        mgr.deviceMotionUpdateInterval = 0.1          // 采样 10Hz，发送节流到 2Hz
        mgr.startDeviceMotionUpdates(to: q) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let ua = motion.userAcceleration
            let total = sqrt(ua.x * ua.x + ua.y * ua.y + ua.z * ua.z)   // 动态 G（已去重力）
            let gVal = total < 0.05 ? 0 : total
            let r = motion.rotationRate                             // rad/s
            let deg = sqrt(r.x * r.x + r.y * r.y + r.z * r.z) * 180 / Double.pi
            let msg = String(format: "#G,%.2f,%.0f", gVal, deg)
            DispatchQueue.main.async {                             // BLE 状态只在主线程动
                // 0.16.2.220（审核 L5）：lastSent 只在主线程读写（旧版采样队列读、
                // 主线程写，数据竞争）；节流判断移到入队前的主线程里，
                // 10Hz 采样不再塞多条冗余 #G 进队列。
                guard BleLink.shared.sensorChannelReady else { return }
                guard Date().timeIntervalSince(self.lastSent) >= 0.5 else { return }
                self.lastSent = Date()
                BleLink.shared.sendOnce(msg)
            }
        }
    }

    func stop() {
        if mgr.isDeviceMotionActive { mgr.stopDeviceMotionUpdates() }
        lastSent = Date.distantPast
    }
}
