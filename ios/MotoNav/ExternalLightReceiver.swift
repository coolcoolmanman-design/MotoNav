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
import UIKit
import UserNotifications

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
    private(set) var bridgeLastAt = Date.distantPast   // 0.16.2.266 非 @Published：心跳每秒更新不刷 UI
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
        // 0.16.2.266：心跳 1Hz 无变化时不触发 @Published 全量刷新（手机 UI/主线程减负）
        if let cruise, bridgeCruise != cruise { bridgeCruise = cruise }
        if bridgeNodeCount != nodeCount { bridgeNodeCount = nodeCount }
        if let probe, bridgeProbe != probe { bridgeProbe = probe }
        if let cruiseSrc, bridgeCruiseSrc != cruiseSrc { bridgeCruiseSrc = cruiseSrc }
        if let evt, bridgeEvt != evt { bridgeEvt = evt }
        if let reg, bridgeReg != reg { bridgeReg = reg }
        bridgeLastAt = Date()
        if cruise == true { AmapAutoLaunch.shared.noteBridgeActive() }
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
        AmapAutoLaunch.shared.noteBridgeActive()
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
            case 4: fwDir = 3 // 掉头→固件码3(槽位3)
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
            var rawNodes: [[String: Any]] = []
            if let nodes = Self.extractArray(dict["lightNodes"]) {
                for el in nodes {
                    if let m = el as? [String: Any], let parsed = Self.parseSingle(m) {
                        nodeItems.append(parsed)
                        rawNodes.append(m)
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
                // v7：仅明确的 cruise_state 退出事件才清灯；keepalive / 带灯表的包不再因 cruise=false 被丢弃
                // （探针是真值来源，cruise 标志可能被误报；过期由 5s expireTimer 兜底，不再每秒发 #TL,0）
                if bridgeCruise == false, (dict["type"] as? String) == "cruise_state", nodeItems.isEmpty {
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
            // v7：桥接灯表优先——按自车位置挑「前方最近」的路口，同路口多方向一并给出并带真实距离
            var usedBridgeSelect = false
            if isBridge, !rawNodes.isEmpty {
                if let sel = Self.selectNearestAhead(rawNodes) {
                    items = sel
                    usedBridgeSelect = true
                } else if Self.hasLocation() {
                    // 有定位但前方 800m 内无灯 → 不显示
                    lastDetail = "桥接:前方无灯(\(rawNodes.count)灯表)"
                    publishDiagLocked()
                    return
                }
            }
            if usedBridgeSelect {
                // 已选定，跳过 lightsData
            } else if let arr = Self.extractArray(dict["lightsData"]) ?? Self.extractArray(dict["lights"]) {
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

    // MARK: - v7 灯表按自车位置选「前方最近」路口

    private static func currentGcjFix() -> (lat: Double, lng: Double, course: Double, speed: Double)? {
        var out: (lat: Double, lng: Double, course: Double, speed: Double)?
        let read = {
            if let l = LocationService.shared.location, l.horizontalAccuracy >= 0 {
                let g = MapGeo.wgsToGcj(l.coordinate.latitude, l.coordinate.longitude)
                out = (lat: g.lat, lng: g.lng, course: l.course, speed: l.speed)
            }
        }
        if Thread.isMainThread { read() } else { DispatchQueue.main.sync(execute: read) }
        return out
    }

    private static func hasLocation() -> Bool { currentGcjFix() != nil }

    private static func distMeters(_ aLat: Double, _ aLng: Double, _ bLat: Double, _ bLng: Double) -> Double {
        let r = 6371000.0, d2r = Double.pi / 180
        let dLat = (bLat - aLat) * d2r, dLng = (bLng - aLng) * d2r
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(aLat * d2r) * cos(bLat * d2r) * sin(dLng / 2) * sin(dLng / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    private static func bearingDeg(_ aLat: Double, _ aLng: Double, _ bLat: Double, _ bLng: Double) -> Double {
        let d2r = Double.pi / 180
        let y = sin((bLng - aLng) * d2r) * cos(bLat * d2r)
        let x = cos(aLat * d2r) * sin(bLat * d2r) - sin(aLat * d2r) * cos(bLat * d2r) * cos((bLng - aLng) * d2r)
        return (atan2(y, x) / d2r + 360).truncatingRemainder(dividingBy: 360)
    }

    /// 返回前方最近路口的各方向读秒（带到灯距离）；无定位返回 nil（调用方回退旧逻辑），
    /// 有定位但 800m 内前方无灯也返回 nil（调用方用 hasLocation 区分）。
    private static func selectNearestAhead(_ nodes: [[String: Any]]) -> [(state: Int, sec: Int, dir: Int, dist: Int)]? {
        guard let me = currentGcjFix() else { return nil }
        let useCourse = me.course >= 0 && me.speed > 1.5
        var cands: [(d: Double, link: Int, lat: Double, lng: Double, node: [String: Any])] = []
        for n in nodes {
            guard let lat = (n["lat"] as? NSNumber)?.doubleValue, let lng = (n["lng"] as? NSNumber)?.doubleValue,
                  abs(lat) > 0.001, abs(lng) > 0.001 else { continue }
            let d = distMeters(me.lat, me.lng, lat, lng)
            if d > 800 { continue }
            if useCourse, d > 15 {
                var diff = abs(bearingDeg(me.lat, me.lng, lat, lng) - me.course)
                if diff > 180 { diff = 360 - diff }
                if diff > 100 { continue }   // 在身后
            }
            cands.append((d, intVal(n["linkID"]) ?? 0, lat, lng, n))
        }
        guard let best = cands.min(by: { $0.d < $1.d }) else { return nil }
        // 同一路口：同 linkID 或距最近灯 30m 内
        let group = cands.filter {
            $0.link == best.link || distMeters(best.lat, best.lng, $0.lat, $0.lng) < 30
        }
        var byDir: [Int: (state: Int, sec: Int, dir: Int, dist: Int)] = [:]
        for g in group {
            guard let p = parseSingle(g.node) else { continue }
            let item = (state: p.state, sec: p.sec, dir: p.dir, dist: Int(best.d.rounded()))
            if let old = byDir[p.dir], old.sec <= item.sec { continue }
            byDir[p.dir] = item
        }
        let out = byDir.values.sorted { $0.dir < $1.dir }
        return out.isEmpty ? nil : out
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

    /// 归一化方向：1=左 2=直 3=右 4=掉头 0=未知（桥接 dirRaw=7 已校准为掉头→4）
    private static func parseDir(_ val: Any?) -> Int {
        if let n = intVal(val) {
            switch n {
            case 1: return 1    // 左转
            case 2: return 2    // 直行
            case 3: return 3    // 右转
            case 4: return 4    // 掉头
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
        case 4: return "掉头"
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

// MARK: - 0.16.2.266 一键联动：开始导航自动拉起桥接版高德
//
// 流程：MotoNav 选目的地 → 点「开始导航」（MotoNav 自己先开始导航推圆屏）
//   → 1s 后用高德官方 URL scheme 拉起桥接版高德带同一目的地
//   → 高德导航/巡航开始后桥接经 UDP 19876 回读秒，MotoNav 后台常驻收灯推圆屏。
// scheme 规范（高德开放平台 iOS 指南）：
//   直接导航 iosamap://navi?sourceApplication=&poiname=&lat=&lon=&dev=0&style=2
//   路线规划 iosamap://path?sourceApplication=&dlat=&dlon=&dname=&dev=0&t=0
//     （+ vian/vialons/vialats/vianames 途经点；t=0 驾车，偏好以高德本地设置为准）
//   dev=0 表示坐标已是 GCJ-02（MotoNav 目的地本就是高德坐标），不再加密。
// 无途经点走 navi 直达导航（一键到底）；有途经点走 path 规划页（navi 不支持途经点，
// 需在高德点一次开始导航）。拉起失败（未装高德/canOpenURL 否）回退 path 再试一次。
// 切回：iOS 不允许 App 在后台自行切到前台（openURL 自身 scheme 也会被系统拦），
// 故检测到桥接 cruise=true/首个读秒后发本地通知，点通知回 MotoNav；不点则留后台，
// 靠 location+bluetooth-central 后台模式继续收灯/推圆屏/#p（M04 取图需前台，
// 晨昏双景后台走沿线预缓存帧，缓存未命中退 2D 兜底——这是 iOS 限制下的实际行为）。
final class AmapAutoLaunch: ObservableObject {
    static let shared = AmapAutoLaunch()
    @Published private(set) var status = "未联动"
    /// 联动高德播报期间静音 MotoNav 语音（Speech.speak 检查），结束导航/关开关恢复。
    private(set) var mutedForLink = false
    private var awaitingSince: Date?
    private var notified = false

    func maybeLaunch(destLat: Double, destLng: Double, destName: String,
                     vias: [(name: String, lat: Double, lng: Double)]) {
        guard Settings.shared.autoLaunchAmap else { status = "自动拉起已关"; return }
        guard Settings.shared.extLightEnabled else {
            status = "未拉起（外部读秒未开，无桥接不打扰）"; return
        }
        guard !Settings.shared.overseasNav else { status = "海外导航不拉起高德"; return }
        let name = destName.isEmpty ? "目的地" : destName
        let url: URL?
        if vias.isEmpty {
            var c = URLComponents()
            c.scheme = "iosamap"; c.host = "navi"
            c.queryItems = [
                URLQueryItem(name: "sourceApplication", value: "MotoNav"),
                URLQueryItem(name: "poiname", value: name),
                URLQueryItem(name: "lat", value: String(format: "%.6f", destLat)),
                URLQueryItem(name: "lon", value: String(format: "%.6f", destLng)),
                URLQueryItem(name: "dev", value: "0"),
                URLQueryItem(name: "style", value: "2"),
            ]
            url = c.url
        } else {
            var c = URLComponents()
            c.scheme = "iosamap"; c.host = "path"
            c.queryItems = [
                URLQueryItem(name: "sourceApplication", value: "MotoNav"),
                URLQueryItem(name: "slat", value: ""), URLQueryItem(name: "slon", value: ""),
                URLQueryItem(name: "sname", value: ""),
                URLQueryItem(name: "dlat", value: String(format: "%.6f", destLat)),
                URLQueryItem(name: "dlon", value: String(format: "%.6f", destLng)),
                URLQueryItem(name: "dname", value: name),
                URLQueryItem(name: "dev", value: "0"),
                URLQueryItem(name: "t", value: "0"),
                URLQueryItem(name: "vian", value: String(vias.count)),
                URLQueryItem(name: "vialons", value: vias.map { String(format: "%.6f", $0.lng) }.joined(separator: "|")),
                URLQueryItem(name: "vialats", value: vias.map { String(format: "%.6f", $0.lat) }.joined(separator: "|")),
                URLQueryItem(name: "vianames", value: vias.map { $0.name }.joined(separator: "|")),
            ]
            url = c.url
        }
        guard let url else { status = "拉起 URL 构造失败"; return }
        guard UIApplication.shared.canOpenURL(url) else {
            status = "未检测到高德（iosamap 不可打开），保持 MotoNav 导航"
            return
        }
        awaitingSince = Date(); notified = false; mutedForLink = true
        status = "已拉起高德 → \(name)，等高德导航/巡航开始…"
        UIApplication.shared.open(url, options: [:]) { [weak self] ok in
            DispatchQueue.main.async {
                guard let self else { return }
                if !ok {
                    self.mutedForLink = false; self.awaitingSince = nil
                    self.status = "拉起高德失败，保持 MotoNav 导航"
                }
            }
        }
    }

    /// 桥接包 cruise=true 或首个有效读秒到达 = 高德导航/巡航已开始。
    func noteBridgeActive() {
        guard let since = awaitingSince, !notified else { return }
        notified = true
        let secs = Int(Date().timeIntervalSince(since))
        status = "高德导航已开始（拉起后 \(secs)s 收到桥接），MotoNav 后台收灯推圆屏"
        guard UIApplication.shared.applicationState != .active else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "高德导航已开始，读秒已上圆屏"
            content.body = "点此回 MotoNav（不点也行，后台继续收灯推圆屏）"
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "motonav.amap.link",
                                             content: content, trigger: nil),
                       withCompletionHandler: nil)
        }
    }

    func endLink() {
        awaitingSince = nil; notified = false; mutedForLink = false
        if status != "未联动" { status = "联动结束" }
    }
}
