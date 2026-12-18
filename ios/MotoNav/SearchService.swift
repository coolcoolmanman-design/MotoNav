import Foundation
import ObjectiveC
import CoreLocation
import MapKit

/// 版本：跟随 App 版本（见 Config.swift）
///
/// 目的地搜索：高德“输入提示”接口，优先显示附近的地方。
/// iOS v0.2.1 起只在按“搜索”时才查（原来边打字边查，拼音输入时每个字母都查一次，太费高德额度）；
/// 同样的关键词这次打开 App 查过就直接用上次的结果，不再查。
final class SearchService: NSObject, ObservableObject {
    static let shared = SearchService()

    struct Place: Identifiable {
        let id = UUID()
        let name: String
        let address: String
        let lat: Double
        let lng: Double
    }

    @Published var results: [Place] = []
    @Published var status = ""
    private var api: AMapSearchAPI?
    private var cache: [String: [Place]] = [:]         // 关键词 → 结果（只存在内存里）

    override init() {
        super.init()
        // 和 NaviBridge 一样：运行时登记协议，避免 Swift 方法名冲突
        class_addProtocol(SearchService.self, AMapSearchDelegate.self)
        rebuildAPI()
    }

    /// iOS v0.7 填了（或换了）高德 key 后重建搜索服务，不用重启 App
    func rebuildAPI() {
        api?.delegate = nil
        api = AMapSearchAPI()
        if let d = (self as AnyObject) as? AMapSearchDelegate { api?.delegate = d }
        cache = [:]
    }

    /// 按了“搜索”时调用（每按一次最多查一次）。
    /// 0.16.2.182：国外导航分流到 Apple MKLocalSearch / Google Places (New)，返回 WGS-84；
    /// 国内链路（高德输入提示 + wgs→gcj）一行不动。
    func search(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { clear(); return }
        if let r = cache[t], !r.isEmpty {               // 查过的不再花额度
            // 区域已切换时旧缓存坐标/源不符，弃用重搜
            let cachedOverseas = !Self.inChina(r[0].lat, r[0].lng)
            if cachedOverseas == Settings.shared.overseasNav {
                results = r
                status = ""
                return
            }
            cache.removeValue(forKey: t)
        }
        if Settings.shared.overseasNav {
            if Settings.shared.overseasProvider == .google {
                searchGoogle(text: t)
            } else {
                searchApple(text: t)
            }
            return
        }
        searchAmap(text: t)
    }

    private func searchAmap(text: String) {
        let req = AMapInputTipsSearchRequest()
        req.keywords = text
        if let loc = LocationService.shared.location {
            let g = MapGeo.wgsToGcj(loc.coordinate.latitude, loc.coordinate.longitude)   // 高德要高德坐标
            req.location = String(format: "%.6f,%.6f", g.lng, g.lat)                   // 附近优先
        }
        status = "搜索中…"
        api?.aMapInputTipsSearch(req)
    }

    // MARK: - 国外搜索（0.16.2.182）
    /// Apple：MKLocalSearch，系统框架免 key，返回 WGS-84。
    /// 0.16.2.187 修复：MKLocalSearch 不设 region 时以设备当前位置做强偏置——人在国内搜海外地址，
    /// 返回的全是国内同名/近似 POI（.182 当时以为不设 region 就是全球检索，实测不成立）。
    /// 现在三层：① 已知海外锚点做 region 偏置；② 结果过滤国内点；③ 只剩国内点时 CLGeocoder 全球地理编码兜底。
    private var appleSearch: MKLocalSearch?
    private func searchApple(text: String) {
        status = "搜索中…"
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = text
        if let c = Self.overseasAnchor() {
            req.region = MKCoordinateRegion(center: c, latitudinalMeters: 60000, longitudinalMeters: 60000)
        }
        appleSearch?.cancel()          // 防上一次未回的搜索覆盖新结果
        let search = MKLocalSearch(request: req)
        appleSearch = search
        search.start { [weak self] response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let all = (response?.mapItems ?? []).prefix(20).map { item -> Place in
                    let c = item.placemark.coordinate
                    return Place(name: item.name ?? "", address: self.appleAddress(item.placemark),
                                 lat: c.latitude, lng: c.longitude)
                }
                // 海外态只留海外点（inChina 边界框与固件判定一致）
                let items = all.filter { !Self.inChina($0.lat, $0.lng) }
                if !items.isEmpty {
                    self.results = items
                    self.cache[text] = items
                    self.status = ""
                    return
                }
                // 0.16.2.198：MKLocalSearch 空手而归 → CLGeocoder → OSM Nominatim 全球免 Key 兜底（解决国内 IP 下 Apple MapKit 无法搜海外地址）
                self.geocodeApple(text) { geo in
                    if !geo.isEmpty {
                        self.results = geo
                        self.cache[text] = geo
                        self.status = ""
                        return
                    }
                    self.searchNominatim(text) { osm in
                        self.results = osm
                        self.cache[text] = osm
                        if !osm.isEmpty {
                            self.status = ""
                        } else if let e = error {
                            self.status = ((e as? MKError)?.code == .placemarkNotFound)
                                ? "没找到。海外搜索建议带城市名，如「东京 银座」"
                                : "Apple 搜索失败：\(e.localizedDescription)"
                        } else {
                            self.status = "没找到。海外搜索建议带城市名，如「东京 银座」"
                        }
                    }
                }
            }
        }
    }

    /// 0.16.2.198：免 Key OpenStreetMap Nominatim 全球搜索兜底（WGS-84），解决国内网络下 Apple MKLocalSearch/CLGeocoder 搜不到海外地点的问题。
    private var nominatimTask: URLSessionDataTask?
    private func searchNominatim(_ text: String, done: @escaping ([Place]) -> Void) {
        nominatimTask?.cancel()
        var comp = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        comp.queryItems = [
            .init(name: "q", value: text),
            .init(name: "format", value: "json"),
            .init(name: "limit", value: "12"),
            .init(name: "addressdetails", value: "1"),
            .init(name: "accept-language", value: "zh-CN,en"),
        ]
        guard let url = comp.url else { done([]); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("MotoNav/0.16.2 (iOS)", forHTTPHeaderField: "User-Agent")
        let task = URLSession.shared.dataTask(with: req) { data, response, _ in
            var items: [Place] = []
            if (response as? HTTPURLResponse)?.statusCode == 200,
               let data,
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for obj in arr {
                    guard let latStr = obj["lat"] as? String, let lngStr = obj["lon"] as? String,
                          let lat = Double(latStr), let lng = Double(lngStr),
                          !Self.inChina(lat, lng) else { continue }
                    let display = obj["display_name"] as? String ?? ""
                    let rawName = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let name = rawName.isEmpty ? (display.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? text) : rawName
                    items.append(Place(name: name, address: display, lat: lat, lng: lng))
                }
            }
            DispatchQueue.main.async { done(items) }
        }
        nominatimTask = task
        task.resume()
    }

    /// 0.16.2.187：海外搜索的 region 偏置锚点（WGS-84）。
    /// 优先手动起点（海外），其次最近一次选中的海外历史点；都没有则 nil（不偏置，走 CLGeocoder 兜底）。
    private static func overseasAnchor() -> CLLocationCoordinate2D? {
        if let s = NaviBridge.shared.manualStart, !inChina(s.lat, s.lng) {
            return CLLocationCoordinate2D(latitude: s.lat, longitude: s.lng)
        }
        if let h = History.shared.placesOV.first {
            return CLLocationCoordinate2D(latitude: h.lat, longitude: h.lng)
        }
        return nil
    }

    /// 0.16.2.187：Apple 全球地理编码兜底（免 key），只留海外点，返回 WGS-84。
    private func geocodeApple(_ text: String, done: @escaping ([Place]) -> Void) {
        CLGeocoder().geocodeAddressString(text) { placemarks, _ in
            DispatchQueue.main.async {
                let items = (placemarks ?? []).prefix(20).compactMap { pm -> Place? in
                    guard let c = pm.location?.coordinate, !Self.inChina(c.latitude, c.longitude) else { return nil }
                    let name = pm.name ?? text
                    let addr = [pm.locality, pm.administrativeArea, pm.country, pm.thoroughfare, pm.subThoroughfare]
                        .compactMap { $0 }.joined(separator: " ")
                    return Place(name: name, address: addr, lat: c.latitude, lng: c.longitude)
                }
                done(items)
            }
        }
    }

    private func appleAddress(_ p: MKPlacemark) -> String {
        [p.locality, p.administrativeArea, p.country, p.thoroughfare, p.subThoroughfare]
            .compactMap { $0 }.joined(separator: " ")
    }

    /// Google：Places API (New) Text Search（POST + fieldMask），返回 WGS-84。
    private func searchGoogle(text: String) {
        let key = Settings.shared.googleKeyInUse
        guard !key.isEmpty else { status = "请先在 Key 设置填写 Google Maps API Key（Places API）"; return }
        status = "搜索中…"
        guard let url = URL(string: "https://places.googleapis.com/v1/places:searchText") else {
            status = "Google Places 地址无效"; return
        }
        var body: [String: Any] = ["textQuery": text]
        if let c = LocationService.shared.location?.coordinate {
            body["locationBias"] = ["circle": [
                "center": ["latitude": c.latitude, "longitude": c.longitude],
                "radius": 50000
            ]]
        }
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            status = "Google Places 请求编码失败"; return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        req.setValue("places.displayName,places.formattedAddress,places.location", forHTTPHeaderField: "X-Goog-FieldMask")
        req.httpBody = httpBody
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error { self.status = "Google 搜索失败：\(error.localizedDescription)"; return }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200, let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.status = "Google Places 请求失败(\(code))：检查 Key 是否启用 Places API (New)"
                    return
                }
                let places = (json["places"] as? [[String: Any]] ?? []).prefix(20)
                let items: [Place] = places.compactMap { p in
                    guard let loc = p["location"] as? [String: Any],
                          let lat = loc["latitude"] as? Double, let lng = loc["longitude"] as? Double else { return nil }
                    let name = (p["displayName"] as? [String: Any])?["text"] as? String ?? ""
                    return Place(name: name, address: p["formattedAddress"] as? String ?? "", lat: lat, lng: lng)
                }
                // 区域由首页显式选择，搜索不再按坐标自动切源。
                self.results = items
                self.cache[text] = items
                self.status = items.isEmpty ? "没找到，换个说法试试" : ""
            }
        }.resume()
    }

    func clear() { results = []; status = "" }

    // MARK: - 区域自动识别（0.16.2.182）
    /// 中国边界框（与 MapGeo.outOfChina 一致）。GCJ 与 WGS 在这个尺度上判定结果相同。
    /// 中国边界框（与固件判定一致）。fileprivate：同文件的 History 分桶也要用。
    fileprivate static func inChina(_ lat: Double, _ lng: Double) -> Bool {
        lng >= 72.004 && lng <= 137.8347 && lat >= 0.8293 && lat <= 55.8271
    }

    @objc(onInputTipsSearchDone:response:)
    func mnTipsDone(_ request: AMapInputTipsSearchRequest?, response: AMapInputTipsSearchResponse?) {
        let tips = response?.tips ?? []
        let items = tips.compactMap { (tip: AMapTip) -> Place? in
            guard let p = tip.location else { return nil }          // 没有坐标的是“搜索建议词”，跳过
            return Place(name: tip.name ?? "", address: (tip.district ?? "") + (tip.address ?? ""),
                         lat: Double(p.latitude), lng: Double(p.longitude))
        }
        let text = request?.keywords ?? ""
        // 区域由首页「导航区域」显式选择，高德搜索保持国内链路，不再按坐标自动切源。
        results = items
        if !text.isEmpty { cache[text] = items }
        status = items.isEmpty ? "没找到，换个说法试试" : ""
    }

    @objc(AMapSearchRequest:didFailWithError:)
    func mnSearchFail(_ request: Any?, error: NSError?) {
        let code = error?.code ?? 0
        let bid = Bundle.main.bundleIdentifier ?? ""
        switch code {
        case 1008, 1009:    // iOS v0.7.2 key 绑定的 Bundle ID / 平台和这个 App 对不上：说清楚去哪改
            status = "搜索失败（\(code)）：高德 key 和这个 App 对不上。去高德开放平台控制台，把这个 key 的服务平台设为「iOS 平台」、" +
                "安全码（Bundle ID）改成 \(bid)，保存后等一两分钟再搜"
        case 1002, 1013:
            status = "搜索失败（\(code)）：高德 key 不对或已经被删除，到「Key 设置」重新填一个"
        case 1004, 1010:
            status = "搜索失败（\(code)）：这个高德 key 今天的搜索次数用完了，明天再试或换一个 key"
        case 1003, 1012:
            status = "搜索失败（\(code)）：这个高德 key 没有搜索权限，到高德控制台检查这个 key 开通的服务"
        default:
            status = "搜索失败：\(error?.localizedDescription ?? "未知错误")（\(code)）"
        }
    }
}

/// iOS v0.4 最近去过（和安卓版一样：最多 12 个，同名且相距 50 米以内算同一个地方，存在手机上）
/// 0.16.2.190：按中国边界框拆成国内/海外两个桶——海外点不再混进国内「最近去过」，
/// 国内卡片只显示国内历史，海外卡片/起点选择器只显示海外历史。
/// 旧版单列表（key "nav_history"）首次启动自动按坐标迁移拆分，海外点自动归位。
final class History: ObservableObject {
    static let shared = History()
    /// 国内历史（点在中国边界框内）
    @Published private(set) var placesCN: [SearchService.Place] = []
    /// 海外历史（点在中国边界框外）
    @Published private(set) var placesOV: [SearchService.Place] = []
    /// 兼容旧调用点：跟随当前导航区域态（国内卡片看国内桶，海外卡片看海外桶）。
    var places: [SearchService.Place] { Settings.shared.overseasNav ? placesOV : placesCN }
    private let keyCN = "nav_history"
    private let keyOV = "nav_history_overseas"

    private init() {
        let ud = UserDefaults.standard
        if ud.array(forKey: keyOV) == nil, let arr = ud.array(forKey: keyCN) as? [[String: Any]] {
            // 0.16.2.190 迁移：旧单列表按坐标拆两桶（海外点自动从国内列表里分出去）
            for p in arr.compactMap(Self.decode) {
                if SearchService.inChina(p.lat, p.lng) { placesCN.append(p) } else { placesOV.append(p) }
            }
            saveCN(); saveOV()
        } else {
            placesCN = (ud.array(forKey: keyCN) as? [[String: Any]] ?? []).compactMap(Self.decode)
            placesOV = (ud.array(forKey: keyOV) as? [[String: Any]] ?? []).compactMap(Self.decode)
        }
    }

    private static func decode(_ o: [String: Any]) -> SearchService.Place? {
        guard let n = o["n"] as? String, let la = o["la"] as? Double, let lo = o["lo"] as? Double else { return nil }
        return SearchService.Place(name: n, address: o["a"] as? String ?? "", lat: la, lng: lo)
    }
    private static func encode(_ p: SearchService.Place) -> [String: Any] {
        ["n": p.name, "a": p.address, "la": p.lat, "lo": p.lng]
    }

    /// 按坐标自动归桶：国内点进国内历史，海外点进海外历史（搜索点选/规划/导入分享统一走这里，调用方不用关心区域）。
    func add(_ p: SearchService.Place) {
        if SearchService.inChina(p.lat, p.lng) { add(p, to: &placesCN) } else { add(p, to: &placesOV) }
        saveCN(); saveOV()
    }

    private func add(_ p: SearchService.Place, to list: inout [SearchService.Place]) {
        var next = [p]
        for o in list where !(o.name == p.name && NaviBridge.distM(o.lat, o.lng, p.lat, p.lng) < 50) {
            if next.count >= 12 { break }
            next.append(o)
        }
        list = next
    }

    /// 清除当前区域态的历史（国内卡片按钮清国内桶，海外卡片清海外桶）。
    func clear() {
        if Settings.shared.overseasNav { placesOV = [] } else { placesCN = [] }
        saveCN(); saveOV()
    }

    private func saveCN() { UserDefaults.standard.set(placesCN.map(Self.encode), forKey: keyCN) }
    private func saveOV() { UserDefaults.standard.set(placesOV.map(Self.encode), forKey: keyOV) }
}

/// 手机当前位置（搜索时优先附近、查天气、规划路线起点用）。导航中直接用高德导航的定位。
/// iOS v0.3 巡航模式时切成高精度、锁屏后台也继续定位，位置交给 NaviBridge（小地图、车速、测速牌）。
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationService()
    private let lm = CLLocationManager()
    @Published var location: CLLocation?
    @Published private(set) var backgroundPermissionNotGranted = false

    // .160 速度兜底：CLLocation.speed 在真机导航中可能是 -1（无效），
    // 诊断里的 max(0, speed) 会把它伪装成 0.0，导航就永远显示 0。
    // 用手机 GPS 相邻定点位移反推，窗口 0.7~3s、精度 <=60m、位移 >=2m，
    // 且只在 1Hz 低频锚点上算，避免 .153 那种每帧抖动。
    private var speedAnchor: CLLocation?
    private(set) var derivedSpeedKmh = -1    // -1 = 没有有效位移样本
    private(set) var derivedSpeedAt = Date.distantPast
    private var lastFixAt = Date.distantPast
    private var preciseRequested = false
    private var bgActivitySession: Any?    // iOS 17+ CLBackgroundActivitySession，防止锁屏/灵动岛期间系统降频 GNSS
    private var suspendedForAmap = false   // 0.16.2.211：国内高德真实导航期间彻底暂停本机第二个 CLLocationManager，完全交由高德 SDK 独占定位

    /// 0.16.2.211：国内高德真实导航期间挂起 LocationService，避免多 CLLocationManager 争抢 GNSS 硬件；退出导航后恢复。
    func suspendForAmapNavi(_ suspend: Bool) {
        suspendedForAmap = suspend
        if suspend {
            preciseRequested = false
            lm.stopUpdatingLocation()
            lm.allowsBackgroundLocationUpdates = false
            lm.showsBackgroundLocationIndicator = false
            if #available(iOS 17.0, *) {
                (bgActivitySession as? CLBackgroundActivitySession)?.invalidate()
                bgActivitySession = nil
            }
            refreshBackgroundPermissionWarning()
        } else {
            lm.desiredAccuracy = kCLLocationAccuracyBest
            lm.distanceFilter = kCLDistanceFilterNone
            lm.pausesLocationUpdatesAutomatically = true
            lm.allowsBackgroundLocationUpdates = false
            lm.showsBackgroundLocationIndicator = false
            lm.startUpdatingLocation()
        }
    }

    /// 硬件多普勒车速可用时才采用；精度过差（>6m/s）时才拒绝，未知(-1)但速度有效仍放行。
    static func hasValidDopplerSpeed(_ c: CLLocation) -> Bool {
        guard c.speed >= 0,
              c.horizontalAccuracy >= 0, c.horizontalAccuracy <= 100 else { return false }
        if #available(iOS 13.4, *) {
            if c.speedAccuracy >= 0 && c.speedAccuracy > 6.0 { return false }
        }
        return true
    }

    private func refreshBackgroundPermissionWarning() {
        backgroundPermissionNotGranted = preciseRequested && CLLocationManager.authorizationStatus() != .authorizedAlways
    }

    override init() {
        super.init()
        lm.delegate = self
        // 0.16.2.207：冷启动即用 Best 预热卫星（不再用 HundredMeters 关掉 GNSS 芯片）
        lm.desiredAccuracy = kCLLocationAccuracyBest
        lm.distanceFilter = kCLDistanceFilterNone
    }

    func start() {
        lm.requestWhenInUseAuthorization()
        lm.startUpdatingLocation()
    }

    /// 巡航/真实导航时打开：高精度、后台持续（蓝条保活 + iOS 17+ CLBackgroundActivitySession 防 GNSS 降频）
    func setPrecise(_ on: Bool) {
        preciseRequested = on
        suspendedForAmap = false          // 0.16.2.219：setPrecise 即恢复/保持 App 定位，不再被旧的挂起标记拦住
        lm.desiredAccuracy = on ? kCLLocationAccuracyBestForNavigation : kCLLocationAccuracyBest
        lm.distanceFilter = kCLDistanceFilterNone
        // .otherNavigation：保留 1Hz 卫星 GNSS + 硬件多普勒测速，同时避免车载 CarPlay 外部 GPS 劫持/混入劣质定位
        lm.activityType = on ? (WebMotorSession.shared.running && WebMotorSession.shared.route?.request.bicycle == true ? .fitness : .otherNavigation) : .other
        lm.pausesLocationUpdatesAutomatically = !on
        lm.allowsBackgroundLocationUpdates = on
        lm.showsBackgroundLocationIndicator = on
        if #available(iOS 17.0, *) {
            if on {
                if bgActivitySession == nil { bgActivitySession = CLBackgroundActivitySession() }
            } else {
                (bgActivitySession as? CLBackgroundActivitySession)?.invalidate()
                bgActivitySession = nil
            }
        }
        if on && CLLocationManager.authorizationStatus() == .authorizedWhenInUse {
            lm.requestAlwaysAuthorization()
        }
        refreshBackgroundPermissionWarning()
        lm.startUpdatingLocation()
    }

    /// GPS 诊断：权限、精确档、最后一帧的位置和新鲜度。
    var debugStatus: String {
        let st: String
        switch CLLocationManager.authorizationStatus() {
        case .notDetermined: st = "未授权"
        case .denied: st = "已拒绝"
        case .restricted: st = "受限"
        case .authorizedWhenInUse: st = "使用期间"
        case .authorizedAlways: st = "始终"
        @unknown default: st = "?"
        }
        var accNote = ""
        if #available(iOS 14.0, *), lm.accuracyAuthorization == .reducedAccuracy {
            accNote = " ⚠️精确定位已关"
        }
        if let c = location {
            let age = Int(Date().timeIntervalSince(c.timestamp))
            let raw = String(format: "%.1f", c.speed)
            let rawText = c.speed < 0 ? "无效" : raw
            let speedAccuracy: String
            if #available(iOS 13.4, *) {
                speedAccuracy = c.speedAccuracy >= 0 ? String(format: "%.1f", c.speedAccuracy) : "无效"
            } else { speedAccuracy = "不支持" }
            let dText = (derivedSpeedKmh >= 0 && Date().timeIntervalSince(derivedSpeedAt) < 12) ? "\(derivedSpeedKmh)" : "无"
            var srcTag = ""
            if #available(iOS 15.0, *), let si = c.sourceInformation {
                if si.isProducedByAccessory { srcTag = " 源=车载外设" }
                else if si.isSimulatedBySoftware { srcTag = " 源=模拟" }
                else { srcTag = " 源=机内" }
            }
            let reqTag = preciseRequested ? "BestNav" : "Best"
            return "权限\(st)\(accNote) 档=\(reqTag)\(srcTag) 精度\(Int(c.horizontalAccuracy))m 上报\(age)s前 坐标\(String(format: "%.5f,%.5f", c.coordinate.latitude, c.coordinate.longitude)) 原始spd=\(rawText) spdAcc=\(speedAccuracy) crs=\(Int(c.course)) 位移推速=\(dText)"
        }
        return "权限\(st)\(accNote) 还没有任何定位帧"
    }

    /// .163：用手机 GPS 位移反推车速（km/h）。窗口放宽至 0.7~12s、精度 <=100m，
    /// 避免 iOS 节流到 4~5s 一帧时把位移推速直接清零成 -1。
    /// .200：恢复 .163 的宽松门槛（.178 收紧到 dt<=6s / acc<=40m / 噪声地板 acc*0.25，
    /// 在 iOS 节流到 4~6s 一帧 + acc≈18m 的实测条件下双路车速同时失效 → 圆屏车速恒 0）。
    /// 同时修掉 .178 引入的锚点污染：多普勒有效时不再无条件覆盖 speedAnchor，
    /// 否则多普勒一失效，位移窗口只剩一帧间隔、必然推不出速度。
    private func updateDerivedSpeed(_ c: CLLocation) {
        // 0.16.2.207：收紧位移推速精度上限 100m → 35m，并按精度加噪声地板，避免 71m/167m 基站跳变推出虚高车速
        guard c.horizontalAccuracy >= 0, c.horizontalAccuracy <= 35 else { return }
        if LocationService.hasValidDopplerSpeed(c) {
            if speedAnchor == nil || c.timestamp.timeIntervalSince(speedAnchor!.timestamp) >= 1.0 {
                speedAnchor = c
            }
            derivedSpeedKmh = Int((c.speed * 3.6).rounded())
            derivedSpeedAt = Date()
            return
        }
        let now = c.timestamp
        guard let a = speedAnchor else { speedAnchor = c; return }
        let dt = now.timeIntervalSince(a.timestamp)
        guard dt >= 0.7 else { return }
        speedAnchor = c
        if dt > 12.0 { derivedSpeedKmh = -1; return }
        let d = c.distance(from: a)
        let noiseFloor = max(2.0, c.horizontalAccuracy * 0.35)
        if d < noiseFloor {
            derivedSpeedKmh = 0
            derivedSpeedAt = Date()
            return
        }
        let rawKmh = min(300.0, d / dt * 3.6)
        if derivedSpeedKmh > 0 && Date().timeIntervalSince(derivedSpeedAt) < 4.0 {
            derivedSpeedKmh = Int((rawKmh * 0.65 + Double(derivedSpeedKmh) * 0.35).rounded())
        } else {
            derivedSpeedKmh = Int(rawKmh.rounded())
        }
        derivedSpeedAt = Date()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !suspendedForAmap else { return }
        location = locations.last
        if let l = locations.last {
            updateDerivedSpeed(l)
            RideRecorder.shared.fix(l); WebMotorSession.shared.onFix(l)
            if NaviBridge.shared.cruising {
                NaviBridge.shared.onCruiseLocation(l)
            } else if NaviBridge.shared.navigating {
                // 0.16.2.219：高德强定位断流时手机 GPS 接管位置/车速（内部有 2.5s 门槛与精度过滤）
                NaviBridge.shared.onPhoneNavLocation(l)
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let authorized = manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
        if authorized { manager.startUpdatingLocation() }
        if preciseRequested && manager.authorizationStatus == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
        refreshBackgroundPermissionWarning()
    }
}
