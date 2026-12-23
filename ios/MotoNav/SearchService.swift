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
    // 0.16.2.220（审核 M7）：cache key 含区域+provider（同关键词切源不命中旧源结果），
    // 上限 50 条 FIFO 淘汰；searchGeneration 让慢请求回来时先验代际，旧结果不覆盖新查询。
    private var cache: [String: [Place]] = [:]
    private var cacheOrder: [String] = []
    private var searchGeneration = 0
    private var googleTask: URLSessionDataTask?

    private func cacheKey(_ text: String) -> String {
        let region = Settings.shared.overseasNav ? "ov" : "cn"
        let provider = Settings.shared.overseasNav
            ? (Settings.shared.overseasProvider == .google ? "google" : "apple")
            : "amap"
        return "\(region)|\(provider)|\(text)"
    }
    private func cacheStore(_ text: String, _ items: [Place]) {
        let key = cacheKey(text)
        if cache[key] == nil { cacheOrder.append(key) }
        cache[key] = items
        while cacheOrder.count > 50 {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
    }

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
        cache = [:]; cacheOrder = []
        searchGeneration += 1
        appleSearch?.cancel(); nominatimTask?.cancel(); googleTask?.cancel()
    }

    /// 按了“搜索”时调用（每按一次最多查一次）。
    /// 0.16.2.182：国外导航分流到 Apple MKLocalSearch / Google Places (New)，返回 WGS-84；
    /// 国内链路（高德输入提示 + wgs→gcj）一行不动。
    func search(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { clear(); return }
        searchGeneration += 1                          // 0.16.2.220（M7）：新查询作废旧请求
        appleSearch?.cancel(); nominatimTask?.cancel(); googleTask?.cancel()
        if let r = cache[cacheKey(t)], !r.isEmpty {    // 查过的不再花额度（key 已含区域+provider）
            results = r
            status = ""
            return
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

    private var amapSearchGeneration = 0
    private func searchAmap(text: String) {
        amapSearchGeneration = searchGeneration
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
        let generation = searchGeneration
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
                guard let self = self, self.searchGeneration == generation else { return }
                // 0.16.2.220（审核 H2）：不再用 GCJ 边界框判国家——首尔/乌兰巴托/河内
                // 都在框内会被全过滤成「搜不到」。改按 placemark 的 isoCountryCode
                // 排除中国大陆结果（人在国内搜海外时 MapKit 强偏置国内同名点）；
                // 国家未知的结果保留，不误杀。
                let items = (response?.mapItems ?? []).prefix(20).compactMap { item -> Place? in
                    if let cc = item.placemark.isoCountryCode, cc == "CN" { return nil }
                    let c = item.placemark.coordinate
                    return Place(name: item.name ?? "", address: self.appleAddress(item.placemark),
                                 lat: c.latitude, lng: c.longitude)
                }
                if !items.isEmpty {
                    self.results = items
                    self.cacheStore(text, items)
                    self.status = ""
                    return
                }
                // 0.16.2.198：MKLocalSearch 空手而归 → CLGeocoder → OSM Nominatim 全球免 Key 兜底（解决国内 IP 下 Apple MapKit 无法搜海外地址）
                self.geocodeApple(text, generation: generation) { geo in
                    guard self.searchGeneration == generation else { return }
                    if !geo.isEmpty {
                        self.results = geo
                        self.cacheStore(text, geo)
                        self.status = ""
                        return
                    }
                    self.searchNominatim(text, generation: generation) { osm in
                        guard self.searchGeneration == generation else { return }
                        self.results = osm
                        self.cacheStore(text, osm)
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
    private func searchNominatim(_ text: String, generation: Int, done: @escaping ([Place]) -> Void) {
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
                    // 0.16.2.220（H2）：按 address.countrycode 排除中国大陆，不用边界框
                    let cc = ((obj["address"] as? [String: Any])?["countrycode"] as? String)?.lowercased()
                    guard let latStr = obj["lat"] as? String, let lngStr = obj["lon"] as? String,
                          let lat = Double(latStr), let lng = Double(lngStr),
                          cc != "cn" else { continue }
                    let display = obj["display_name"] as? String ?? ""
                    let rawName = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let name = rawName.isEmpty ? (display.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? text) : rawName
                    items.append(Place(name: name, address: display, lat: lat, lng: lng))
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.searchGeneration == generation else { return }
                done(items)
            }
        }
        nominatimTask = task
        task.resume()
    }

    /// 0.16.2.187：海外搜索的 region 偏置锚点（WGS-84）。
    /// 优先手动起点（海外），其次最近一次选中的海外历史点；都没有则 nil（不偏置，走 CLGeocoder 兜底）。
    private static func overseasAnchor() -> CLLocationCoordinate2D? {
        // 0.16.2.220（H2）：边界框会把首尔等海外手动起点误判为国内而丢弃锚点。
        // 海外历史桶（按区域态分桶）最可信，优先；手动起点是用户显式选择，次之，
        // 不再用坐标框二次审查。
        if let h = History.shared.placesOV.first {
            return CLLocationCoordinate2D(latitude: h.lat, longitude: h.lng)
        }
        if let s = NaviBridge.shared.manualStart {
            return CLLocationCoordinate2D(latitude: s.lat, longitude: s.lng)
        }
        return nil
    }

    /// 0.16.2.187：Apple 全球地理编码兜底（免 key），只留海外点，返回 WGS-84。
    private func geocodeApple(_ text: String, generation: Int, done: @escaping ([Place]) -> Void) {
        CLGeocoder().geocodeAddressString(text) { [weak self] placemarks, _ in
            DispatchQueue.main.async {
                guard let self, self.searchGeneration == generation else { return }
                let items = (placemarks ?? []).prefix(20).compactMap { pm -> Place? in
                    // 0.16.2.220（H2）：isoCountryCode 排除中国大陆，不用边界框
                    guard let c = pm.location?.coordinate, pm.isoCountryCode != "CN" else { return nil }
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
        let generation = searchGeneration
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
        googleTask?.cancel()
        let task = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self, self.searchGeneration == generation else { return }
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
                self.cacheStore(text, items)
                self.status = items.isEmpty ? "没找到，换个说法试试" : ""
            }
        }
        googleTask = task
        task.resume()
    }

    func clear() {
        // 0.16.2.220（M7）：clear 同时作废在途请求，旧结果不再回填
        searchGeneration += 1
        appleSearch?.cancel(); nominatimTask?.cancel(); googleTask?.cancel()
        results = []; status = ""
    }

    // MARK: - 区域自动识别（0.16.2.182）
    /// 中国边界框（与 MapGeo.outOfChina 一致）。0.16.2.220（审核 H2）：此框只是
    /// GCJ-02 偏移的适用范围，**不是国界**（首尔/乌兰巴托/河内/海参崴都在框内）。
    /// 海外搜索过滤与历史分桶已改按 countryCode / 区域态，不再用它判国家；
    /// 仅保留给旧版历史数据的一次性迁移做粗分。
    fileprivate static func inChina(_ lat: Double, _ lng: Double) -> Bool {
        lng >= 72.004 && lng <= 137.8347 && lat >= 0.8293 && lat <= 55.8271
    }

    @objc(onInputTipsSearchDone:response:)
    func mnTipsDone(_ request: AMapInputTipsSearchRequest?, response: AMapInputTipsSearchResponse?) {
        // 0.16.2.220（M7）：旧查询的回调不覆盖新查询（高德 SDK 无 cancel，靠代际丢弃）
        guard amapSearchGeneration == searchGeneration else { return }
        let tips = response?.tips ?? []
        let items = tips.compactMap { (tip: AMapTip) -> Place? in
            guard let p = tip.location else { return nil }          // 没有坐标的是“搜索建议词”，跳过
            return Place(name: tip.name ?? "", address: (tip.district ?? "") + (tip.address ?? ""),
                         lat: Double(p.latitude), lng: Double(p.longitude))
        }
        let text = request?.keywords ?? ""
        // 区域由首页「导航区域」显式选择，高德搜索保持国内链路，不再按坐标自动切源。
        results = items
        if !text.isEmpty { cacheStore(text, items) }
        status = items.isEmpty ? "没找到，换个说法试试" : ""
    }

    @objc(AMapSearchRequest:didFailWithError:)
    func mnSearchFail(_ request: Any?, error: NSError?) {
        guard amapSearchGeneration == searchGeneration else { return }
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
    /// 国内历史（国内区域态下选过的点）
    @Published private(set) var placesCN: [SearchService.Place] = []
    /// 海外历史（海外区域态下选过的点）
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

    /// 0.16.2.220（审核 H2）：按当前导航区域态归桶，不再用 GCJ 边界框判国家
    /// （首尔等框内海外点旧版被塞进国内桶，海外「最近去过」永远不显示）。
    /// 导入分享等明确国内的入口传 overseas: false 强制国内桶。
    func add(_ p: SearchService.Place, overseas: Bool? = nil) {
        if overseas ?? Settings.shared.overseasNav { add(p, to: &placesOV) } else { add(p, to: &placesCN) }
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

    // 0.16.2.220（.221 基线）：3~6s 滑动位置窗口（环形缓冲）反推车速与航向，修复旧单锚点每 1 秒清零导致
    // 精度 21m 时 26km/h 以下（精度 35m 时 44km/h 以下）位移推速被数学锁死为 0 的问题。
    // 审核 M4 的两窗一致性尖峰抑制叠加在滑窗之上（derivedPrevKmh），不恢复 speedAnchor 旧锚点逻辑。
    private var speedHistory: [CLLocation] = []
    private var derivedPrevKmh = -1          // 审核 M4：上一窗推速，两窗同向才采信大跳变
    private(set) var derivedSpeedKmh = -1    // -1 = 没有有效位移样本
    private(set) var derivedSpeedAt = Date.distantPast
    private(set) var derivedCourseDeg = -1.0 // -1 = 没有有效位移航向
    private(set) var derivedCourseAt = Date.distantPast
    private var lastFixAt = Date.distantPast
    private var preciseRequested = false
    private var bgActivitySession: Any?    // iOS 17+ CLBackgroundActivitySession，防止锁屏/灵动岛期间系统降频 GNSS

    // 0.16.2.220（审核 L9）：删除 suspendForAmapNavi 死代码（已无调用方，且与
    // .219「高德强定位断流时手机 GPS 兜底」需求冲突）；suspendedForAmap 标记一并移除，
    // LocationService 不再有被旧挂起状态拦住的路径。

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
        // 0.16.2.220（审核 L9）：非导航态降到百米级预热，不再常开 Best 耗电；
        // 搜索/规划需要精确起点时会先 setPrecise(true) 或等新鲜帧（H6）。
        lm.desiredAccuracy = on ? kCLLocationAccuracyBestForNavigation : kCLLocationAccuracyHundredMeters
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

    /// 0.16.2.220：用 3~6s 滑动窗口（环形缓冲）从手机 GPS 反推车速与航向。
    /// 窗口随精度自适应（<=20m 用 3s，<=40m 用 4.5s，<=65m 用 6s），不再每 1s 重置锚点，
    /// 彻底解决 acc=20~40m 时中低速被 noiseFloor 数学清零的问题。
    private func updateDerivedSpeed(_ c: CLLocation) {
        let nowWall = Date()
        if c.horizontalAccuracy >= 0, c.horizontalAccuracy <= 65 {
            if let last = speedHistory.last, c.timestamp.timeIntervalSince(last.timestamp) < 0 {
                speedHistory.removeAll()
            }
            let cutoff = c.timestamp.addingTimeInterval(-10.5)
            speedHistory.removeAll { $0.timestamp < cutoff }
            if speedHistory.isEmpty || c.timestamp.timeIntervalSince(speedHistory.last!.timestamp) >= 0.4 {
                speedHistory.append(c)
                if speedHistory.count > 30 { speedHistory.removeFirst(speedHistory.count - 30) }
            }
        }
        if LocationService.hasValidDopplerSpeed(c) {
            derivedSpeedKmh = min(250, Int((c.speed * 3.6).rounded()))   // 审核 M4：多普勒上限 cap
            derivedPrevKmh = derivedSpeedKmh
            derivedSpeedAt = nowWall
            if c.course >= 0 {
                derivedCourseDeg = c.course
                derivedCourseAt = nowWall
            }
            return
        }
        guard c.horizontalAccuracy >= 0, c.horizontalAccuracy <= 65 else { return }
        let acc = c.horizontalAccuracy
        let targetDt: Double = acc <= 20 ? 3.0 : (acc <= 40 ? 4.5 : 6.0)
        let minDt: Double = acc <= 20 ? 1.8 : (acc <= 40 ? 2.8 : 3.8)
        let maxDt: Double = acc <= 20 ? 8.0 : (acc <= 40 ? 9.0 : 10.5)
        var bestAnchor: CLLocation?
        var bestErr = Double.greatestFiniteMagnitude
        for s in speedHistory {
            let dt = c.timestamp.timeIntervalSince(s.timestamp)
            guard dt >= minDt && dt <= maxDt else { continue }
            let err = abs(dt - targetDt)
            if err < bestErr { bestErr = err; bestAnchor = s }
        }
        guard let a = bestAnchor else { return }
        let dt = c.timestamp.timeIntervalSince(a.timestamp)
        let d = c.distance(from: a)
        let effAcc = max(acc, a.horizontalAccuracy)
        // 噪声地板：.221 滑窗版 max(3.5, min(18, effAcc×0.30)) 已等价实现审核 M4
        // 的静止抖动防护且与 3~6s 窗口匹配；M4 原式 max(8, acc×0.8) 是给 0.7~3s
        // 单锚点窗的，套到滑窗会把 acc=35m 时 <22km/h 重新锁死为 0，故不采用原式。
        let noiseFloor = max(3.5, min(18.0, effAcc * 0.30))
        if d < noiseFloor {
            if dt >= targetDt {
                derivedSpeedKmh = 0
                derivedPrevKmh = 0
                derivedSpeedAt = nowWall
            }
            return
        }
        // 审核 M4：上限 cap 160（.221 原 220），摩托车场景以上的位移推速必是跳点
        let rawKmh = min(160.0, d / dt * 3.6)
        let inst = Int(rawKmh.rounded())
        // 审核 M4 两窗一致性：与上一窗差大且上一窗为静止/低速时，先只记不采信，
        // 下一窗同向大速度才放行（真起步/重捕获晚一窗，抖动尖峰被挡）。
        if derivedPrevKmh >= 0, derivedPrevKmh <= 10, inst > 55,
           nowWall.timeIntervalSince(derivedSpeedAt) < 4.0 {
            derivedPrevKmh = inst
            return
        }
        derivedPrevKmh = inst
        if derivedSpeedKmh > 0 && nowWall.timeIntervalSince(derivedSpeedAt) < 5.0 {
            derivedSpeedKmh = Int((rawKmh * 0.55 + Double(derivedSpeedKmh) * 0.45).rounded())
        } else {
            derivedSpeedKmh = inst
        }
        derivedSpeedAt = nowWall
        if d >= noiseFloor * 1.35 {
            let dN = (c.coordinate.latitude - a.coordinate.latitude) * 111_320.0
            let dE = (c.coordinate.longitude - a.coordinate.longitude) * 111_320.0 * cos(a.coordinate.latitude * .pi / 180.0)
            var deg = atan2(dE, dN) * 180.0 / .pi
            if deg < 0 { deg += 360.0 }
            derivedCourseDeg = deg
            derivedCourseAt = nowWall
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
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
