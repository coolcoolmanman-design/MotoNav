// ExternalLightReceiver.swift
// MotoNav
//
// 0.16.2.209（方向 B）：外部红绿灯读秒接收器
//  - 局域网 UDP 广播监听（端口 19876，iPhone 开个人热点给安卓副机/车机时零配置直连）
//  - 可选 HTTP JSON 轮询（1Hz，支持自建局域网/公网中继 URL）
//  - 兼容高德车机版 KEY_TYPE=60073 JSON（clearLights / lightsData:[{status,countdown,dir}] / 单灯）
//  - 0.16.2.262：自研高德桥接 MotoBridge-1 扩展（cruise 巡航状态 / lightNodes 全路线灯表 /
//    distance 到灯距离 / keepalive 心跳，规格见 docs/AMAP-BRIDGE-FIELDS.md）
//  - 收到有效读秒后写入 ExternalLightStore.applyExternalLights，同时驱动 iPhone HUD 与圆屏 #TL/#TLS

import Foundation
import CoreLocation
import Network

/// 纯 Swift 外部红绿灯读秒状态（零第三方 SDK 依赖；仅接收 UDP 19876 / HTTP JSON）
final class ExternalLightStore: ObservableObject {
    static let shared = ExternalLightStore()

    struct Light {
        var state = -99          // 0红 1绿 2黄；-99 = 无数据
        var countdown = -1       // 当前灯态剩余秒
        var distance = -1        // 到路口沿路线剩余距离（米）
        var at = Date.distantPast
    }
    struct JunctionLight: Identifiable {
        let id: String
        var state: Int
        var countdown: Int
        var distance: Int
        var coord: CLLocationCoordinate2D
        var at: Date
    }

    @Published private(set) var light = Light()
    @Published private(set) var junctionLights: [JunctionLight] = []
    /// 0.16.2.262 桥接状态：巡航中/灯表数量/最近包时间（诊断显示用）
    @Published private(set) var bridgeCruise: Bool? = nil
    @Published private(set) var bridgeNodeCount = 0
    @Published private(set) var bridgeLastAt = Date.distantPast
    /// 0.16.2.263 探针诊断透传：probe 状态码 / cruise 置位来源 / 事件计数
    @Published private(set) var bridgeProbe = ""
    @Published private(set) var bridgeCruiseSrc = ""
    @Published private(set) var bridgeEvt = ""
    @Published private(set) var bridgeReg = ""
    var bridgeSummary: String {
        guard bridgeLastAt != .distantPast, Date().timeIntervalSince(bridgeLastAt) < 10 else { return "" }
        let cruiseTag = bridgeCruise == true ? "巡航中" : (bridgeCruise == false ? "待机" : "在线")
        let nodeTag = bridgeNodeCount > 0 ? " 灯表\(bridgeNodeCount)" : ""
        let distTag = light.distance >= 0 ? " 距\(light.distance)m" : ""
        let probeTag = bridgeProbe.isEmpty ? "" : " probe=\(bridgeProbe)"
        let srcTag = bridgeCruiseSrc.isEmpty ? "" : " src=\(bridgeCruiseSrc)"
        let evtTag = bridgeEvt.isEmpty ? "" : " evt=\(bridgeEvt)"
        let regTag = bridgeReg.isEmpty ? "" : " reg=\(bridgeReg)"
        return " | 桥接:\(cruiseTag)\(nodeTag)\(distTag)\(probeTag)\(srcTag)\(evtTag)\(regTag)"
    }
    func noteBridge(cruise: Bool?, nodeCount: Int,
                    probe: String? = nil, cruiseSrc: String? = nil, evt: String? = nil,
                    reg: String? = nil) {
        if let cruise { bridgeCruise = cruise }
        bridgeNodeCount = nodeCount
        if let probe { bridgeProbe = probe }
        if let cruiseSrc { bridgeCruiseSrc = cruiseSrc }
        if let evt { bridgeEvt = evt }
        if let reg { bridgeReg = reg }
        bridgeLastAt = Date()
    }
    var onLightChange: (() -> Void)?

    var displayLights: [JunctionLight] {
        let now = Date()
        return junctionLights.filter {
            now.timeIntervalSince($0.at) < 8 && $0.state >= 0 && $0.state <= 2 && $0.distance >= 0 && $0.countdown >= 0
        }
    }

    func currentFields() -> (state: Int, sec: Int, dist: Int)? {
        guard light.at != .distantPast else { return nil }
        guard Date().timeIntervalSince(light.at) < 8 else { return nil }
        guard light.state >= 0, light.state <= 2 else { return nil }
        return (light.state, light.countdown, light.distance)
    }

    func applyExternalLights(_ items: [(state: Int, sec: Int, dir: Int, dist: Int)], clear: Bool) {
        let now = Date()
        if clear || items.isEmpty {
            light = Light()
            junctionLights = []
            BleLink.shared.send("#TL,0")
            onLightChange?()
            return
        }
        let zeroCoord = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        junctionLights = items.prefix(2).enumerated().map { idx, item in
            JunctionLight(id: "ext-\(idx)-\(item.dir)", state: item.state, countdown: item.sec, distance: max(item.dist, 0), coord: zeroCoord, at: now)
        }
        if let first = items.first {
            light = Light(state: first.state, countdown: first.sec, distance: first.dist, at: now)
        }
        pushMultiToRoundScreen(items)
        onLightChange?()
    }

    private func pushMultiToRoundScreen(_ items: [(state: Int, sec: Int, dir: Int, dist: Int)]) {
        var rows: [(fwDir: Int, fwStatus: Int, ms: Int, dist: Int)] = []
        var usedDirs = Set<Int>()
        for item in items {
            guard item.state >= 0, item.state <= 2, item.sec > 0 else { continue }
            let fwStatus: Int = (item.state == 0) ? 1 : (item.state == 1 ? 4 : -1)
            let fwDir: Int
            switch item.dir {
            case 1: fwDir = 1
            case 2: fwDir = 4
            case 3: fwDir = 2
            default:
                let d = NaviBridge.shared.uiDir
                fwDir = (d == "L" || d == "SL") ? 1 : ((d == "R" || d == "SR") ? 2 : 4)
            }
            if usedDirs.contains(fwDir) { continue }
            usedDirs.insert(fwDir)
            rows.append((fwDir, fwStatus, min(item.sec, 999) * 1000, item.dist))
            if rows.count >= 4 { break }
        }
        if rows.isEmpty {
            BleLink.shared.send("#TL,0")
            return
        }
        if rows.count == 1, let r = rows.first {
            BleLink.shared.send("#TL,1,\(r.fwStatus),\(r.ms),\(r.fwDir),0,1,3000")
        } else {
            let body = rows.map { "\($0.fwDir),\($0.fwStatus),\($0.ms),0,1,3000" }.joined(separator: ",")
            BleLink.shared.send("#TLS,1,\(rows.count),\(body)")
        }
        // 0.16.2.262：到灯距离走追加命令 #TLD（#TL 第 4 字段是 wait 等待周期数而非距离；
        // 旧固件忽略未知命令不回归，新固件在灯行左下显示距离）
        for r in rows where r.dist >= 0 {
            BleLink.shared.send("#TLD,\(r.fwDir),\(min(r.dist, 9999))")
        }
    }
}

final class ExternalLightReceiver: ObservableObject {
    static let shared = ExternalLightReceiver()
    static let udpPort: UInt16 = 19876

    @Published private(set) var diagSummary = "未开启"

    private let queue = DispatchQueue(label: "motonav.extlight", qos: .utility)
    private var listener: NWListener?
    private var activeConns: [ObjectIdentifier: NWConnection] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var expireTimer: DispatchSourceTimer?
    private var pollingInFlight = false

    private var rxCount = 0
    private var lastRxAt = Date.distantPast
    private var lastValidLightAt = Date.distantPast
    private var udpState = "未监听"
    private var lastSource = ""
    private var lastDetail = "等待数据"
    private var currentEnabled = false
    private var currentUrl = ""

    private lazy var urlSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.0
        cfg.timeoutIntervalForResource = 2.5
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    private init() {}

    /// 按当前 Settings 启停 UDP 监听与 HTTP 轮询（可在主线程随时调用）
    func applySettings() {
        let enabled = Settings.shared.extLightEnabled
        let url = Settings.shared.extLightUrlInUse
        queue.async { [weak self] in
            guard let self else { return }
            let changed = (enabled != self.currentEnabled) || (url != self.currentUrl)
            self.currentEnabled = enabled
            self.currentUrl = url
            if !enabled {
                self.stopAllLocked()
                self.publishDiagLocked()
                return
            }
            if changed || self.listener == nil {
                self.startUdpLocked()
                self.startHttpPollLocked(urlString: url)
                self.startExpireTimerLocked()
            }
            self.publishDiagLocked()
        }
    }

    private func stopAllLocked() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for (_, c) in activeConns { c.cancel() }
        activeConns.removeAll()
        pollTimer?.cancel()
        pollTimer = nil
        expireTimer?.cancel()
        expireTimer = nil
        pollingInFlight = false
        udpState = "未监听"
        lastDetail = "已关闭"
        if lastValidLightAt != .distantPast {
            lastValidLightAt = .distantPast
            DispatchQueue.main.async {
                ExternalLightStore.shared.applyExternalLights([], clear: true)
            }
        }
    }

    // MARK: - UDP 19876 广播监听

    private func startUdpLocked() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for (_, c) in activeConns { c.cancel() }
        activeConns.removeAll()

        guard let port = NWEndpoint.Port(rawValue: Self.udpPort) else {
            udpState = "端口无效"
            return
        }
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params, on: port)
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.udpState = "UDP:\(Self.udpPort)监听中"
                case .failed(let err):
                    self.udpState = "UDP失败(\(err.localizedDescription))"
                case .waiting(let err):
                    self.udpState = "UDP等待(\(err.localizedDescription))"
                case .cancelled:
                    self.udpState = "UDP已停"
                default:
                    self.udpState = "UDP启动中"
                }
                self.publishDiagLocked()
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.acceptUdpConnectionLocked(conn)
            }
            l.start(queue: queue)
            listener = l
            udpState = "UDP启动中"
        } catch {
            udpState = "UDP创建失败(\(error.localizedDescription))"
        }
    }

    private func acceptUdpConnectionLocked(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        // 控制并发对端数量，避免旧连接堆积
        if activeConns.count >= 16, let firstKey = activeConns.keys.first, let old = activeConns.removeValue(forKey: firstKey) {
            old.cancel()
        }
        activeConns[key] = conn
        conn.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.activeConns.removeValue(forKey: key)
                conn.cancel()
            } else if case .cancelled = state {
                self?.activeConns.removeValue(forKey: key)
            }
        }
        conn.start(queue: queue)
        receiveNextUdpLocked(conn: conn, key: key)
    }

    private func receiveNextUdpLocked(conn: NWConnection, key: ObjectIdentifier) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.handlePayloadLocked(data, source: "UDP")
            }
            if error != nil || !self.currentEnabled {
                self.activeConns.removeValue(forKey: key)
                conn.cancel()
                return
            }
            self.receiveNextUdpLocked(conn: conn, key: key)
        }
    }

    // MARK: - 可选 HTTP JSON 1Hz 轮询

    private func startHttpPollLocked(urlString: String) {
        pollTimer?.cancel()
        pollTimer = nil
        pollingInFlight = false
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return }

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 1.0)
        t.setEventHandler { [weak self] in
            guard let self, self.currentEnabled, !self.pollingInFlight else { return }
            self.pollingInFlight = true
            let task = self.urlSession.dataTask(with: url) { [weak self] data, _, _ in
                guard let self else { return }
                self.queue.async {
                    self.pollingInFlight = false
                    guard self.currentEnabled else { return }
                    if let data, !data.isEmpty {
                        self.handlePayloadLocked(data, source: "HTTP")
                    }
                }
            }
            task.resume()
        }
        t.resume()
        pollTimer = t
    }

    /// 超过 5 秒未收到外部读秒时自动清空，避免过时读秒滞留屏幕
    private func startExpireTimerLocked() {
        expireTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2.0, repeating: 1.0)
        t.setEventHandler { [weak self] in
            guard let self, self.currentEnabled else { return }
            if self.lastValidLightAt != .distantPast, Date().timeIntervalSince(self.lastValidLightAt) >= 5.0 {
                self.lastValidLightAt = .distantPast
                self.lastDetail = "读秒超时已清"
                self.publishDiagLocked()
                DispatchQueue.main.async {
                    ExternalLightStore.shared.applyExternalLights([], clear: true)
                }
            }
        }
        t.resume()
        expireTimer = t
    }

    // MARK: - 协议解析（兼容高德车机版 60073 JSON / 单灯 JSON）

    private func handlePayloadLocked(_ data: Data, source: String) {
        guard let rawText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawText.isEmpty else { return }

        rxCount += 1
        lastRxAt = Date()
        lastSource = source

        if rawText == "#TL,0" {
            lastValidLightAt = .distantPast
            lastDetail = "已清空(#TL,0)"
            publishDiagLocked()
            DispatchQueue.main.async {
                ExternalLightStore.shared.applyExternalLights([], clear: true)
            }
            return
        }

        guard let jsonData = rawText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) else {
            lastDetail = "非JSON(\(rawText.prefix(24)))"
            publishDiagLocked()
            return
        }

        if let dict = obj as? [String: Any] {
            let clearFlag = Self.boolVal(dict["clearLights"]) || Self.boolVal(dict["EXTRA_CLEAR_LIGHTS"])
            if clearFlag {
                if (dict["source"] as? String) == "motonav-bridge" {
                    let probe = dict["probe"] as? String
                    let cruiseSrc = dict["cruiseSrc"] as? String
                    let evt = dict["evt"] as? String
                    let reg = dict["reg"] as? String
                    DispatchQueue.main.async {
                        ExternalLightStore.shared.noteBridge(cruise: false, nodeCount: 0,
                                                             probe: probe, cruiseSrc: cruiseSrc, evt: evt, reg: reg)
                    }
                }
                lastValidLightAt = .distantPast
                lastDetail = "已过路口(clear)"
                publishDiagLocked()
                DispatchQueue.main.async {
                    ExternalLightStore.shared.applyExternalLights([], clear: true)
                }
                return
            }

            // 0.16.2.262 桥接扩展：cruise 状态 / lightNodes 灯表 / keepalive 心跳
            let isBridge = (dict["source"] as? String) == "motonav-bridge"
                || ((dict["schema"] as? String)?.hasPrefix("MotoBridge") ?? false)
            var bridgeCruise: Bool? = nil
            if let c = dict["cruise"] { bridgeCruise = Self.boolVal(c) }
            var nodeItems: [(state: Int, sec: Int, dir: Int, dist: Int)] = []
            if let nodes = Self.extractArray(dict["lightNodes"]) {
                for el in nodes {
                    if let m = el as? [String: Any], let parsed = Self.parseSingle(m) {
                        nodeItems.append(parsed)
                    }
                }
            }
            if isBridge {
                let nodeCount = nodeItems.count
                let probe = dict["probe"] as? String
                let cruiseSrc = dict["cruiseSrc"] as? String
                let evt = dict["evt"] as? String
                let reg = dict["reg"] as? String
                DispatchQueue.main.async {
                    ExternalLightStore.shared.noteBridge(cruise: bridgeCruise, nodeCount: nodeCount,
                                                         probe: probe, cruiseSrc: cruiseSrc, evt: evt, reg: reg)
                }
                if bridgeCruise == false {
                    lastValidLightAt = .distantPast
                    lastDetail = "桥接:退出巡航"
                    publishDiagLocked()
                    DispatchQueue.main.async {
                        ExternalLightStore.shared.applyExternalLights([], clear: true)
                    }
                    return
                }
                if (dict["type"] as? String) == "keepalive" {
                    lastDetail = bridgeCruise == true ? "桥接:巡航中" : "桥接:在线"
                    publishDiagLocked()
                    return
                }
            }

            var items: [(state: Int, sec: Int, dir: Int, dist: Int)] = []
            if let arr = Self.extractArray(dict["lightsData"]) ?? Self.extractArray(dict["lights"]) {
                for el in arr {
                    if let m = el as? [String: Any], let parsed = Self.parseSingle(m) {
                        items.append(parsed)
                    }
                }
            } else if let single = Self.parseSingle(dict) {
                items.append(single)
            }

            if items.isEmpty, !nodeItems.isEmpty {
                // 桥接只发灯表时取距离最近的灯（距离未知排最后）
                items = [nodeItems.min(by: {
                    ($0.dist < 0 ? Int.max : $0.dist) < ($1.dist < 0 ? Int.max : $1.dist)
                })!]
            }
            if items.isEmpty {
                // lightsCount == 0 且无有效项 → 清空
                if let cnt = Self.intVal(dict["lightsCount"]), cnt == 0 {
                    lastValidLightAt = .distantPast
                    lastDetail = "无灯(count=0)"
                    publishDiagLocked()
                    DispatchQueue.main.async {
                        ExternalLightStore.shared.applyExternalLights([], clear: true)
                    }
                } else {
                    lastDetail = "无有效读秒字段"
                    publishDiagLocked()
                }
                return
            }

            lastValidLightAt = Date()
            lastDetail = items.map { "\(Self.dirLabel($0.dir)):\(Self.stateLabel($0.state))\($0.sec)s" }.joined(separator: " ")
            publishDiagLocked()
            DispatchQueue.main.async {
                ExternalLightStore.shared.applyExternalLights(items, clear: false)
            }
        } else if let arr = obj as? [[String: Any]] {
            let items = arr.compactMap { Self.parseSingle($0) }
            if items.isEmpty {
                lastValidLightAt = .distantPast
                lastDetail = "空列表"
                publishDiagLocked()
                DispatchQueue.main.async {
                    ExternalLightStore.shared.applyExternalLights([], clear: true)
                }
            } else {
                lastValidLightAt = Date()
                lastDetail = items.map { "\(Self.dirLabel($0.dir)):\(Self.stateLabel($0.state))\($0.sec)s" }.joined(separator: " ")
                publishDiagLocked()
                DispatchQueue.main.async {
                    ExternalLightStore.shared.applyExternalLights(items, clear: false)
                }
            }
        }
    }

    private static func extractArray(_ value: Any?) -> [Any]? {
        if let arr = value as? [Any] { return arr }
        if let s = value as? String,
           let d = s.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] {
            return arr
        }
        return nil
    }

    private static func parseSingle(_ dict: [String: Any]) -> (state: Int, sec: Int, dir: Int, dist: Int)? {
        let rawSec = intVal(dict["countdown"]) ?? intVal(dict["sec"]) ?? intVal(dict["redLightCountDownSeconds"])
        guard let sec = rawSec, sec > 0, sec <= 999 else { return nil }
        let rawSt = intVal(dict["status"]) ?? intVal(dict["state"]) ?? intVal(dict["trafficLightStatus"]) ?? 0
        let state: Int
        switch rawSt {
        case 0: state = 0       // 红
        case 1: state = 1       // 绿
        case 2: state = 2       // 黄
        case 4: state = 1       // 兼容固件绿灯码
        case -1: state = 2      // 兼容固件黄灯码
        default: return nil
        }
        let dir = parseDir(dict["dir"] ?? dict["direction"])
        let dist = intVal(dict["distance"]) ?? intVal(dict["dist"])
            ?? intVal(dict["distanceM"]) ?? intVal(dict["remainDistance"]) ?? -1
        return (state, sec, dir, dist)
    }

    /// 归一化方向：1=左 2=直 3=右 0=未知（与高德车机版 60073 对齐）
    private static func parseDir(_ val: Any?) -> Int {
        if let n = intVal(val) {
            switch n {
            case 1: return 1    // 左转
            case 2: return 2    // 直行
            case 3: return 3    // 右转
            case 4: return 2    // 掉头/直行兜底
            default: return 0
            }
        }
        if let s = (val as? String)?.uppercased() {
            if s.hasPrefix("L") || s == "左" { return 1 }
            if s.hasPrefix("S") || s == "直" { return 2 }
            if s.hasPrefix("R") || s == "右" { return 3 }
        }
        return 0
    }

    private static func intVal(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func boolVal(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = (v as? String)?.lowercased() { return s == "true" || s == "1" }
        return false
    }

    private static func dirLabel(_ d: Int) -> String {
        switch d {
        case 1: return "左"
        case 2: return "直"
        case 3: return "右"
        default: return "灯"
        }
    }

    private static func stateLabel(_ s: Int) -> String {
        switch s {
        case 0: return "红"
        case 1: return "绿"
        case 2: return "黄"
        default: return "?"
        }
    }

    private func publishDiagLocked() {
        let text: String
        if !currentEnabled {
            text = "未开启"
        } else {
            let httpTag = currentUrl.isEmpty ? "" : " + HTTP轮询"
            let srcTag = lastSource.isEmpty ? "" : "(\(lastSource))"
            text = "\(udpState)\(httpTag) | 收\(rxCount)包\(srcTag) | \(lastDetail)"
                + ExternalLightStore.shared.bridgeSummary
        }
        DispatchQueue.main.async { [weak self] in
            self?.diagSummary = text
        }
    }
}
