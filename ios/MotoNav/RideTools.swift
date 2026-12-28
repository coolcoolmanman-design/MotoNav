import SwiftUI
import CoreLocation

final class Favorites: ObservableObject {
    static let shared = Favorites()
    struct Place: Codable, Identifiable {
        var id = UUID(); var name: String; var address: String; var lat: Double; var lng: Double
        /// 0.16.2.247：区分海外/国内收藏（老数据 nil 按坐标自动判断）
        var overseas: Bool? = nil
        var isOverseas: Bool { overseas ?? MapGeo.outOfChina(lat, lng) }
        var searchPlace: SearchService.Place { .init(name: name, address: address, lat: lat, lng: lng) }
    }
    @Published private(set) var places: [Place] = []
    private init() {
        if let data = UserDefaults.standard.data(forKey: "favorite_places") { places = (try? JSONDecoder().decode([Place].self, from: data)) ?? [] }
    }
    func contains(lat: Double, lng: Double) -> Bool {
        places.contains { NaviBridge.distM($0.lat, $0.lng, lat, lng) < 50 }
    }
    func add(_ p: SearchService.Place, overseas: Bool? = nil) {
        guard !contains(lat: p.lat, lng: p.lng) else { return }
        places.insert(Place(name: p.name, address: p.address, lat: p.lat, lng: p.lng, overseas: overseas), at: 0); save()
    }
    func toggle(_ p: SearchService.Place, overseas: Bool? = nil) {
        if let idx = places.firstIndex(where: { NaviBridge.distM($0.lat, $0.lng, p.lat, p.lng) < 50 }) {
            places.remove(at: idx); save()
        } else {
            places.insert(Place(name: p.name, address: p.address, lat: p.lat, lng: p.lng, overseas: overseas), at: 0); save()
        }
    }
    func remove(_ p: Place) { places.removeAll { $0.id == p.id }; save() }
    private func save() { if let data = try? JSONEncoder().encode(places) { UserDefaults.standard.set(data, forKey: "favorite_places") } }
}

/// WGS84 fixes only. 模拟导航 must never enter 轨迹 history; each accepted fix is atomically checkpointed.
final class RideRecorder: ObservableObject {
    static let shared = RideRecorder()

    struct Fix: Codable {
        let lat: Double
        let lng: Double
        let time: Date
        let speed: Double          // m/s
        // 0.16.2.242 骑行健身扩展字段（全部 Optional，100% 兼容历史行程 JSON）
        var ele: Double? = nil     // 融合海拔（米）
        var grade: Double? = nil   // 实时坡度（%）
        var hr: Int? = nil         // 实时心率（BPM）
        var cadence: Int? = nil    // 踏频（RPM）
        var power: Int? = nil      // 估算/实测功率（W）
        var lap: Int? = nil        // 所属圈号（1-based）
    }

    struct LapSummary: Codable, Identifiable {
        var id: Int { index }
        let index: Int
        let started: Date
        let durationSec: Double
        let meters: Double
        let avgKmh: Double
        let avgHr: Int
        let ascentM: Double
    }

    struct Ride: Codable, Identifiable {
        var id = UUID()
        let started: Date
        var ended: Date?
        var mode: String
        var fixes: [Fix] = []
        var meters = 0.0
        // 0.16.2.242 骑行码表汇总字段（Optional，老数据自动为 nil）
        var isCycling: Bool? = nil
        var movingSec: Double? = nil
        var maxKmh: Double? = nil
        var ascentM: Double? = nil
        var descentM: Double? = nil
        var avgHr: Int? = nil
        var maxHr: Int? = nil
        var kcal: Double? = nil
        var avgPowerW: Int? = nil
        var zoneSeconds: [Int]? = nil
        var laps: [LapSummary]? = nil
        var savedToHealth: Bool? = nil

        var isFitnessCycling: Bool {
            isCycling == true || mode.contains("健身骑行") || mode.contains("自由骑行") || mode.contains("路线骑行")
        }
    }

    enum TripCategoryFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case driving = "导航驾车"
        case cycling = "健身骑行"
        var id: String { rawValue }

        func matches(_ ride: Ride) -> Bool {
            switch self {
            case .all: return true
            case .driving: return !ride.isFitnessCycling
            case .cycling: return ride.isFitnessCycling
            }
        }
    }

    @Published private(set) var rides: [Ride] = []
    @Published private(set) var active: Ride?
    @Published var error = ""
    /// When false (模拟导航 session), start/fix are no-ops so GPS churn cannot seed history.
    private(set) var recordingEnabled = true
    private let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Rides", isDirectory: true)
    private init() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
                if var ride = try? JSONDecoder().decode(Ride.self, from: Data(contentsOf: file)) {
                    if ride.ended == nil { ride.ended = ride.fixes.last?.time ?? ride.started; try write(ride) }
                    rides.append(ride)
                }
            }
            rides.sort { $0.started > $1.started }
        } catch { self.error = "导航记录读取失败：\(error.localizedDescription)" }
    }
    private func write(_ ride: Ride) throws {
        try JSONEncoder().encode(ride).write(to: root.appendingPathComponent(ride.id.uuidString + ".json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    /// Gate track writes for 模拟导航. Closing a sim session re-enables recording.
    func setRecordingEnabled(_ on: Bool) {
        if !on { finish() }
        recordingEnabled = on
    }
    func start(_ mode: String) {
        guard recordingEnabled else { return }
        guard !mode.contains("模拟") else { return }
        finish(); active = Ride(started: Date(), mode: mode); checkpoint()
    }
    func fix(_ l: CLLocation) {
        guard recordingEnabled, var ride = active, l.horizontalAccuracy >= 0, l.horizontalAccuracy <= 60,
              abs(l.timestamp.timeIntervalSinceNow) < 15 else { return }
        if let last = ride.fixes.last {
            guard l.timestamp > last.time else { return }
            let distance = CLLocation(latitude: last.lat, longitude: last.lng).distance(from: l)
            guard distance / l.timestamp.timeIntervalSince(last.time) < 90 else { return }
            guard distance >= 3 || l.timestamp.timeIntervalSince(last.time) >= 10 else { return }
            ride.meters += distance
        }
        ride.fixes.append(Fix(lat: l.coordinate.latitude, lng: l.coordinate.longitude, time: l.timestamp, speed: max(0, l.speed)))
        active = ride; checkpoint()
    }
    private func checkpoint() {
        guard let ride = active else { return }
        do { try write(ride) } catch { self.error = "轨迹保存失败：\(error.localizedDescription)" }
    }
    func finish() {
        guard var ride = active else { return }; ride.ended = Date(); active = nil
        do { try write(ride); rides.insert(ride, at: 0) } catch { self.error = "轨迹保存失败：\(error.localizedDescription)" }
    }

    /// 0.16.2.242：「健身」Tab 结束骑行确认保存时写入完整骑行记录（含海拔/心率/坡度/分圈）
    func saveCyclingRide(_ ride: Ride) {
        do {
            try write(ride)
            rides.removeAll { $0.id == ride.id }
            rides.insert(ride, at: 0)
            rides.sort { $0.started > $1.started }
        } catch {
            self.error = "骑行记录保存失败：\(error.localizedDescription)"
        }
    }

    func remove(_ ride: Ride) {
        do { try FileManager.default.removeItem(at: root.appendingPathComponent(ride.id.uuidString + ".json")); rides.removeAll { $0.id == ride.id } }
        catch { self.error = error.localizedDescription }
    }

    /// 导出标准 GPX 1.1（含 Garmin TrackPointExtension v1 心率/踏频 + 海拔 + 功率，兼容 Strava / 行者 / 迈金 / Keep）
    func export(_ ride: Ride) throws -> URL {
        let formatter = ISO8601DateFormatter()
        let hasExt = ride.fixes.contains { $0.hr != nil || $0.cadence != nil || $0.power != nil }
        let points = ride.fixes.map { pt -> String in
            var s = "<trkpt lat=\"\(pt.lat)\" lon=\"\(pt.lng)\">"
            if let ele = pt.ele { s += String(format: "<ele>%.1f</ele>", ele) }
            s += "<time>\(formatter.string(from: pt.time))</time>"
            if pt.hr != nil || pt.cadence != nil || pt.power != nil {
                s += "<extensions>"
                if let pw = pt.power, pw > 0 { s += "<power>\(pw)</power>" }
                if pt.hr != nil || pt.cadence != nil {
                    s += "<gpxtpx:TrackPointExtension>"
                    if let hr = pt.hr, hr > 0 { s += "<gpxtpx:hr>\(hr)</gpxtpx:hr>" }
                    if let cad = pt.cadence, cad > 0 { s += "<gpxtpx:cad>\(cad)</gpxtpx:cad>" }
                    s += "</gpxtpx:TrackPointExtension>"
                }
                s += "</extensions>"
            }
            s += "</trkpt>"
            return s
        }.joined()
        let ns = hasExt
            ? "xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\""
            : "xmlns=\"http://www.topografix.com/GPX/1/1\""
        let trkName = ride.mode.isEmpty ? "MotoNav" : "MotoNav \(ride.mode)"
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><gpx version=\"1.1\" creator=\"MotoNav\" \(ns)><trk><name>\(trkName)</name><trkseg>\(points)</trkseg></trk></gpx>"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MotoNav-\(ride.id).gpx")
        try Data(xml.utf8).write(to: url, options: .atomic); return url
    }
}

struct RideHistoryView: View {
    @ObservedObject var recorder = RideRecorder.shared
    @State private var category: RideRecorder.TripCategoryFilter

    init(initialCategory: RideRecorder.TripCategoryFilter = .all) {
        _category = State(initialValue: initialCategory)
    }

    private var filteredRides: [RideRecorder.Ride] {
        TripStatsEngine.allRealRides(recorder.rides).filter { category.matches($0) }
    }

    var body: some View {
        List {
            Section {
                Picker("行程分类", selection: $category) {
                    ForEach(RideRecorder.TripCategoryFilter.allCases) { c in
                        Text(c.rawValue).tag(c)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
            }
            if let ride = recorder.active, category != .cycling {
                Text("记录中 · \(ride.mode) · \(Int(ride.meters)) 米")
                    .foregroundColor(AppTheme.accent)
            }
            if !recorder.error.isEmpty { Text(recorder.error).foregroundColor(AppTheme.red) }
            ForEach(filteredRides) { ride in
                NavigationLink(destination: RideDestinationView(ride: ride)) {
                    RideListRow(ride: ride)
                }
            }
            .onDelete { idx in
                let targets = idx.compactMap { filteredRides.indices.contains($0) ? filteredRides[$0] : nil }
                targets.forEach { recorder.remove($0) }
            }
            if filteredRides.isEmpty && recorder.active == nil {
                Text(category == .cycling ? "还没有健身骑行记录，可在底部「健身」页开始骑行。" : "真实导航或巡航开始时自动记录；模拟导航不记录。")
                    .foregroundColor(AppTheme.sub)
            }
        }
        .navigationTitle("全部行程记录")
        .navigationBarTitleDisplayMode(.inline)
        .background(InteractivePopEnabler())
    }
}

struct ExportSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
