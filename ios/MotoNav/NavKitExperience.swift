import SwiftUI
import UIKit
import MapKit
import CoreLocation
import ObjectiveC

// MARK: - NavKit 级沉浸式全屏地图 + 灵动胶囊 + 选点两键卡 + 3 联路线对比 + 上拉逐段转向抽屉（iOS v0.16.2.253）

/// 统一逐段转向条目（高德 SDK 与海外/摩托引擎共用）
struct NavKitStepRow: Identifiable, Equatable {
    let id: Int
    let dir: String
    let distM: Int
    let title: String
}

/// 地图直接轻点选中的 POI
struct NavKitDroppedPoi: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var address: String
    let lat: Double          // 国内为 GCJ-02，海外为 WGS-84（与各引擎坐标系一致）
    let lng: Double
    let isOverseas: Bool
    var resolving: Bool = false

    var place: SearchService.Place {
        SearchService.Place(name: name, address: address, lat: lat, lng: lng)
    }
}

// MARK: - 1. 首页全屏可交互地图（国内高德 MAMapView / 海外 Apple MKMapView，支持单点/长按直选 POI 与多路线叠加）

struct NavKitHomeMapView: View {
    let overseas: Bool
    let night: Bool
    let cnRoutes: [NaviBridge.RouteOption]
    let cnSelectedId: Int
    let cnGhost: [CLLocationCoordinate2D]
    let cnDest: CLLocationCoordinate2D?
    let cnVias: [CLLocationCoordinate2D]
    let ovRoutes: [MotorRoute]
    let ovSelectedIdx: Int
    let droppedPoi: NavKitDroppedPoi?
    let recenterToken: Int
    let onTapCoordinate: (_ lat: Double, _ lng: Double, _ isOverseas: Bool) -> Void

    var body: some View {
        Group {
            if overseas {
                NavKitOverseasHomeMapRep(
                    night: night,
                    routes: ovRoutes,
                    selectedIdx: ovSelectedIdx,
                    droppedPoi: droppedPoi,
                    recenterToken: recenterToken,
                    onTap: { lat, lng in onTapCoordinate(lat, lng, true) }
                )
            } else {
                NavKitChinaHomeMapRep(
                    night: night,
                    routes: cnRoutes,
                    selectedId: cnSelectedId,
                    ghost: cnGhost,
                    dest: cnDest,
                    vias: cnVias,
                    droppedPoi: droppedPoi,
                    recenterToken: recenterToken,
                    onTap: { lat, lng in onTapCoordinate(lat, lng, false) }
                )
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: 国内高德全屏可交互首页地图

private final class NavKitChinaMapCoordinator: RouteMapDelegate, UIGestureRecognizerDelegate {
    var onTap: ((Double, Double) -> Void)?
    var lastRecenterToken = -1
    var didInitialCenter = false
    var droppedKey = ""
    weak var mapView: MAMapView?

    @objc func handleMapTap(_ gr: UITapGestureRecognizer) {
        guard gr.state == .ended, let m = mapView else { return }
        let pt = gr.location(in: m)
        let coord = m.convert(pt, toCoordinateFrom: m)
        guard coord.latitude.isFinite, coord.longitude.isFinite else { return }
        onTap?(coord.latitude, coord.longitude)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

private struct NavKitChinaHomeMapRep: UIViewRepresentable {
    let night: Bool
    let routes: [NaviBridge.RouteOption]
    let selectedId: Int
    let ghost: [CLLocationCoordinate2D]
    let dest: CLLocationCoordinate2D?
    let vias: [CLLocationCoordinate2D]
    let droppedPoi: NavKitDroppedPoi?
    let recenterToken: Int
    let onTap: (Double, Double) -> Void

    func makeCoordinator() -> NavKitChinaMapCoordinator { NavKitChinaMapCoordinator() }

    func makeUIView(context: Context) -> MAMapView {
        let m = MAMapView(frame: .zero)
        m.mapType = night ? .standardNight : .standard
        m.showsUserLocation = true
        m.userTrackingMode = .follow
        m.isZoomEnabled = true
        m.isScrollEnabled = true
        m.isRotateEnabled = true
        m.isRotateCameraEnabled = false
        m.showsCompass = false
        m.showsScale = false
        m.zoomLevel = 15.2
        m.delegate = context.coordinator.asDelegate
        context.coordinator.mapView = m
        context.coordinator.onTap = onTap

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(NavKitChinaMapCoordinator.handleMapTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        // 避免双击放大误触发选点
        if let doubleTap = m.gestureRecognizers?.compactMap({ $0 as? UITapGestureRecognizer }).first(where: { $0.numberOfTapsRequired == 2 }) {
            tap.require(toFail: doubleTap)
        }
        m.addGestureRecognizer(tap)

        if let me = NaviBridge.shared.myPosition() {
            m.setCenter(CLLocationCoordinate2D(latitude: me.lat, longitude: me.lng), animated: false)
            context.coordinator.didInitialCenter = true
        }
        return m
    }

    func updateUIView(_ m: MAMapView, context: Context) {
        context.coordinator.onTap = onTap
        let type: MAMapType = night ? .standardNight : .standard
        if m.mapType != type { m.mapType = type }

        // 首次定位居中或点击归中
        if (!context.coordinator.didInitialCenter && routes.isEmpty) || context.coordinator.lastRecenterToken != recenterToken {
            if let me = NaviBridge.shared.myPosition() {
                let first = !context.coordinator.didInitialCenter
                context.coordinator.didInitialCenter = true
                context.coordinator.lastRecenterToken = recenterToken
                m.setCenter(CLLocationCoordinate2D(latitude: me.lat, longitude: me.lng), animated: !first)
                if m.zoomLevel < 14.5 { m.setZoomLevel(15.5, animated: !first) }
            }
        }

        let start = routes.first(where: { $0.id == selectedId })?.coords.first
        let poiStr = droppedPoi.map { "\($0.lat),\($0.lng)" } ?? ""
        let key = routes.map { "\($0.id):\($0.coords.count)" }.joined(separator: ",")
            + "|\(selectedId)|\(ghost.count)|"
            + (dest.map { "\($0.latitude),\($0.longitude)" } ?? "") + "|"
            + vias.map { "\($0.latitude),\($0.longitude)" }.joined(separator: ";") + "|"
            + (start.map { "\($0.latitude),\($0.longitude)" } ?? "") + "|"
            + poiStr
        if context.coordinator.key == key { return }
        context.coordinator.key = key

        if let old = m.overlays { m.removeOverlays(old) }
        let oldPins = (m.annotations ?? []).compactMap { $0 as? MAPointAnnotation }
        if !oldPins.isEmpty { m.removeAnnotations(oldPins) }

        var pins: [MAPointAnnotation] = []
        if let s = start {
            let a = MAPointAnnotation(); a.coordinate = s; a.title = "起点"; pins.append(a)
        }
        for (i, v) in vias.enumerated() {
            let a = MAPointAnnotation(); a.coordinate = v; a.title = "途经 \(i + 1)"; pins.append(a)
        }
        if let d = dest {
            let a = MAPointAnnotation(); a.coordinate = d; a.title = "目的地"; pins.append(a)
        } else if let poi = droppedPoi {
            let a = MAPointAnnotation()
            a.coordinate = CLLocationCoordinate2D(latitude: poi.lat, longitude: poi.lng)
            a.title = "目的地"
            pins.append(a)
        }
        if !pins.isEmpty { m.addAnnotations(pins) }

        var lines: [MAPolyline] = []
        func add(_ coords: [CLLocationCoordinate2D], _ kind: String) {
            guard coords.count >= 2 else { return }
            var c = coords
            if let l = MAPolyline(coordinates: &c, count: UInt(c.count)) { l.title = kind; lines.append(l) }
        }
        add(ghost, "ghost")
        for r in routes where r.id != selectedId { add(r.coords, "alt") }
        if let s = routes.first(where: { $0.id == selectedId }) { add(s.coords, "sel") }
        if !lines.isEmpty {
            m.addOverlays(lines)
            m.showOverlays(lines, edgePadding: UIEdgeInsets(top: 110, left: 36, bottom: 330, right: 36), animated: true)
        } else if let poi = droppedPoi, context.coordinator.droppedKey != poiStr {
            context.coordinator.droppedKey = poiStr
            m.setCenter(CLLocationCoordinate2D(latitude: poi.lat, longitude: poi.lng), animated: true)
        }
    }
}

// MARK: 海外 Apple MKMapView 全屏可交互首页地图

private final class NavKitOverseasMapCoordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
    var onTap: ((Double, Double) -> Void)?
    var lastKey = ""
    var lastRecenterToken = -1
    var didInitialCenter = false
    weak var mapView: MKMapView?

    @objc func handleTap(_ gr: UITapGestureRecognizer) {
        guard gr.state == .ended, let m = mapView else { return }
        let pt = gr.location(in: m)
        let coord = m.convert(pt, toCoordinateFrom: m)
        guard coord.latitude.isFinite, coord.longitude.isFinite else { return }
        onTap?(coord.latitude, coord.longitude)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let pl = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let r = MKPolylineRenderer(polyline: pl)
        r.lineCap = .round
        r.lineJoin = .round
        if pl.title == "sel" {
            r.strokeColor = UIColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
            r.lineWidth = 7
        } else {
            r.strokeColor = UIColor.systemGray.withAlphaComponent(0.65)
            r.lineWidth = 5
        }
        return r
    }
}

private struct NavKitOverseasHomeMapRep: UIViewRepresentable {
    let night: Bool
    let routes: [MotorRoute]
    let selectedIdx: Int
    let droppedPoi: NavKitDroppedPoi?
    let recenterToken: Int
    let onTap: (Double, Double) -> Void

    func makeCoordinator() -> NavKitOverseasMapCoordinator { NavKitOverseasMapCoordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView(frame: .zero)
        m.showsUserLocation = true
        m.showsCompass = false
        m.showsScale = false
        m.delegate = context.coordinator
        m.overrideUserInterfaceStyle = night ? .dark : .light
        context.coordinator.mapView = m
        context.coordinator.onTap = onTap

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(NavKitOverseasMapCoordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        m.addGestureRecognizer(tap)

        if let c = LocationService.shared.location?.coordinate {
            m.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 2200, longitudinalMeters: 2200), animated: false)
            context.coordinator.didInitialCenter = true
        }
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        context.coordinator.onTap = onTap
        m.overrideUserInterfaceStyle = night ? .dark : .light

        if (!context.coordinator.didInitialCenter && routes.isEmpty) || context.coordinator.lastRecenterToken != recenterToken {
            if let c = LocationService.shared.location?.coordinate {
                let first = !context.coordinator.didInitialCenter
                context.coordinator.didInitialCenter = true
                context.coordinator.lastRecenterToken = recenterToken
                m.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 2000, longitudinalMeters: 2000), animated: !first)
            }
        }

        let poiStr = droppedPoi.map { "\($0.lat),\($0.lng)" } ?? ""
        let key = routes.map { $0.id.uuidString }.joined(separator: ",") + "|\(selectedIdx)|" + poiStr
        if context.coordinator.lastKey == key { return }
        context.coordinator.lastKey = key

        m.removeOverlays(m.overlays)
        m.removeAnnotations(m.annotations.filter { !($0 is MKUserLocation) })

        var bounding = MKMapRect.null
        for (i, r) in routes.enumerated() where i != selectedIdx {
            var coords = r.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) }
            guard coords.count >= 2 else { continue }
            let pl = MKPolyline(coordinates: &coords, count: coords.count)
            pl.title = "alt"
            m.addOverlay(pl)
            bounding = bounding.union(pl.boundingMapRect)
        }
        if routes.indices.contains(selectedIdx) {
            let r = routes[selectedIdx]
            var coords = r.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) }
            if coords.count >= 2 {
                let pl = MKPolyline(coordinates: &coords, count: coords.count)
                pl.title = "sel"
                m.addOverlay(pl)
                bounding = bounding.union(pl.boundingMapRect)
            }
            if let first = coords.first {
                let a = MKPointAnnotation(); a.coordinate = first; a.title = "起点"; m.addAnnotation(a)
            }
            if let last = coords.last {
                let a = MKPointAnnotation(); a.coordinate = last; a.title = r.request.end.name.isEmpty ? "目的地" : r.request.end.name; m.addAnnotation(a)
            }
        } else if let poi = droppedPoi {
            let c = CLLocationCoordinate2D(latitude: poi.lat, longitude: poi.lng)
            let a = MKPointAnnotation(); a.coordinate = c; a.title = poi.name; m.addAnnotation(a)
            m.setCenter(c, animated: true)
        }

        if !bounding.isNull {
            m.setVisibleMapRect(bounding, edgePadding: UIEdgeInsets(top: 110, left: 36, bottom: 330, right: 36), animated: true)
        }
    }
}

// MARK: - 2. 顶部左上角灵动收缩蓝牙胶囊（连接瞬间展开 2.2s 报电量，随后弹性收成干净圆标）

struct DynamicBluetoothPill: View {
    @ObservedObject var ble = BleLink.shared
    var onOpenDeviceHub: () -> Void

    @State private var expanded = false
    @State private var collapseWork: DispatchWorkItem?

    private var isConnecting: Bool {
        !ble.isReady && (ble.status.contains("扫描") || ble.status.contains("连接") || ble.status.contains("重连"))
    }

    private var pillLabel: String {
        if ble.isReady {
            if let b = ble.screenBattery { return "圆屏已连 · \(b)%" }
            return "圆屏已连接"
        }
        return isConnecting ? "正在连接圆屏…" : "点击连接圆屏"
    }

    var body: some View {
        Button {
            if ble.isReady {
                if expanded {
                    onOpenDeviceHub()
                } else {
                    triggerExpand(autoCollapse: true)
                    onOpenDeviceHub()
                }
            } else {
                ConnectAnimationCoordinator.shared.connectManually()
                triggerExpand(autoCollapse: true)
            }
        } label: {
            HStack(spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: ble.isReady ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(ble.isReady ? AppTheme.accent : AppTheme.text.opacity(0.8))
                        .frame(width: 24, height: 24)
                    Circle()
                        .fill(ble.isReady ? AppTheme.green : (isConnecting ? Color.orange : Color.gray))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(Color.black.opacity(0.25), lineWidth: 1))
                        .offset(x: 2, y: 2)
                }

                if expanded || isConnecting {
                    Text(pillLabel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.text)
                        .lineLimit(1)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
            }
            .padding(.horizontal, (expanded || isConnecting) ? 14 : 10)
            .frame(height: 44)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule().stroke(
                    ble.isReady ? AppTheme.green.opacity(0.45) : AppTheme.stroke.opacity(0.55),
                    lineWidth: 0.9
                )
            )
            .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.36, dampingFraction: 0.78), value: expanded)
        .animation(.spring(response: 0.36, dampingFraction: 0.78), value: isConnecting)
        .onAppear {
            if ble.isReady { triggerExpand(autoCollapse: true) }
        }
        .onChange(of: ble.isReady) { ready in
            if ready { triggerExpand(autoCollapse: true) }
            else { expanded = false }
        }
        .accessibilityLabel(pillLabel)
    }

    private func triggerExpand(autoCollapse: Bool) {
        collapseWork?.cancel()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
            expanded = true
        }
        if autoCollapse {
            let work = DispatchWorkItem {
                withAnimation(.spring(response: 0.40, dampingFraction: 0.82)) {
                    expanded = false
                }
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
        }
    }
}

// MARK: - 3. 地图直点 POI 两键极简卡片（☆ 收藏 + ➤ 导航到这里）

struct NavKitPoiCard: View {
    let poi: NavKitDroppedPoi
    let distanceText: String?
    let isFavorited: Bool
    let onToggleFavorite: () -> Void
    let onNavigate: () -> Void
    let onClose: () -> Void

    @State private var showStreetView = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(poi.name)
                            .font(.title3.weight(.bold))
                            .foregroundColor(AppTheme.text)
                            .lineLimit(2)
                        if poi.resolving {
                            ProgressView().scaleEffect(0.75)
                        }
                    }
                    HStack(spacing: 6) {
                        if let d = distanceText {
                            Text("直线 \(d)")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(AppTheme.accent)
                                .monospacedDigit()
                        }
                        if !poi.address.isEmpty {
                            Text(poi.address)
                                .font(.caption)
                                .foregroundColor(AppTheme.sub)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(AppTheme.sub)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(AppTheme.secondaryFill))
                }
                .buttonStyle(.plain)
            }

            if poi.isOverseas {
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) { showStreetView.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "binoculars.fill").font(.caption)
                        Text(showStreetView ? "收起实景街景" : "查看实景街景（Look Around / Google）")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Image(systemName: showStreetView ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                    .foregroundColor(AppTheme.cyan)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.sunken.opacity(0.7)))
                }
                .buttonStyle(.plain)

                if showStreetView {
                    OverseasLookAroundCard(lat: poi.lat, lng: poi.lng, name: poi.name)
                }
            }

            HStack(spacing: 10) {
                Button(action: onToggleFavorite) {
                    HStack(spacing: 6) {
                        Image(systemName: isFavorited ? "star.fill" : "star")
                            .foregroundColor(isFavorited ? Color(red: 1.0, green: 0.78, blue: 0.16) : AppTheme.text)
                        Text(isFavorited ? "已收藏" : "收藏")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.text)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(AppTheme.secondaryFill))
                    .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)

                Button(action: onNavigate) {
                    HStack(spacing: 7) {
                        Image(systemName: "location.fill")
                        Text("导航到这里")
                            .font(.headline)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(AppTheme.accent))
                    .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(AppTheme.stroke.opacity(0.45), lineWidth: 0.8))
        .shadow(color: Color.black.opacity(0.18), radius: 18, y: 6)
    }
}

// MARK: - 4. 算路 3 联对比卡片 + 顶部悬浮排量/引擎药丸

struct NavKitRouteOptionSummary: Identifiable {
    let id: Int
    let title: String
    let durationText: String
    let distanceText: String
    let badgeText: String
    let isSelected: Bool
}

struct NavKitRoutePlanCard: View {
    @ObservedObject var settings = Settings.shared
    let startName: String
    let destName: String
    let viaNames: [String]
    let calculating: Bool
    let statusText: String
    let options: [NavKitRouteOptionSummary]
    let isFavorited: Bool
    let onSelectOption: (Int) -> Void
    let onTapVehiclePill: () -> Void
    let onAddVia: () -> Void
    let onRemoveVia: (Int) -> Void
    let onSwapEndpoints: () -> Void
    let onToggleFavorite: () -> Void
    let onStartNav: () -> Void
    let onSimulateNav: () -> Void
    let onClose: () -> Void

    private var pillEngineText: String {
        if settings.overseasNav {
            return "海外 · \(settings.overseasProvider.label)"
        }
        return "\(settings.vehicleProfileLabel) · 高德"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 卡片正上方悬浮小巧排量/引擎切换药丸
            HStack {
                Button(action: onTapVehiclePill) {
                    HStack(spacing: 6) {
                        Image(systemName: settings.overseasNav ? "globe" : (settings.vehicleProfile == 3 ? "car.fill" : "bicycle"))
                            .font(.caption.weight(.bold))
                            .foregroundColor(AppTheme.accent)
                        Text(pillEngineText)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(AppTheme.text)
                            .lineLimit(1)
                        if settings.avoidHighway {
                            Text("避高速")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(AppTheme.sub)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(AppTheme.sub)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(AppTheme.stroke.opacity(0.55), lineWidth: 0.8))
                    .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                Spacer()
            }

            // 底部主规划玻璃卡
            VStack(alignment: .leading, spacing: 12) {
                // 起终点紧凑顶栏 + 交换/收藏/关闭
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(destName)
                            .font(.headline)
                            .foregroundColor(AppTheme.text)
                            .lineLimit(1)
                        Text("从 \(startName)\(viaNames.isEmpty ? "" : " · 经 \(viaNames.count) 点")")
                            .font(.caption)
                            .foregroundColor(AppTheme.sub)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button(action: onSwapEndpoints) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(AppTheme.accent)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(AppTheme.secondaryFill))
                    }
                    .buttonStyle(.plain)
                    Button(action: onToggleFavorite) {
                        Image(systemName: isFavorited ? "star.fill" : "star")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(isFavorited ? Color(red: 1.0, green: 0.78, blue: 0.16) : AppTheme.sub)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(AppTheme.secondaryFill))
                    }
                    .buttonStyle(.plain)
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(AppTheme.sub)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(AppTheme.secondaryFill))
                    }
                    .buttonStyle(.plain)
                }

                // 已添加途经点可一键移除
                if !viaNames.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(viaNames.indices, id: \.self) { idx in
                                HStack(spacing: 4) {
                                    Text("经\(idx + 1): \(viaNames[idx])")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(AppTheme.cyan)
                                        .lineLimit(1)
                                    Button { onRemoveVia(idx) } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundColor(AppTheme.sub)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(AppTheme.cyan.opacity(0.14)))
                            }
                        }
                    }
                }

                // 3 联等宽路线对比卡
                if calculating {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(statusText.isEmpty ? "正在规划最优路线…" : statusText)
                            .font(.subheadline)
                            .foregroundColor(AppTheme.sub)
                        Spacer()
                    }
                    .padding(.vertical, 18)
                } else if options.isEmpty {
                    Text(statusText.isEmpty ? "暂无可用路线，请调整起点或重试" : statusText)
                        .font(.footnote)
                        .foregroundColor(AppTheme.warningText)
                        .padding(.vertical, 8)
                } else {
                    HStack(spacing: 8) {
                        ForEach(options.prefix(3)) { opt in
                            Button { onSelectOption(opt.id) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(opt.title)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(opt.isSelected ? AppTheme.accent : AppTheme.sub)
                                        .lineLimit(1)
                                    Text(opt.durationText)
                                        .font(.headline.weight(.bold))
                                        .foregroundColor(AppTheme.text)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                    Text(opt.distanceText)
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(AppTheme.sub)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                    if !opt.badgeText.isEmpty {
                                        Text(opt.badgeText)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(opt.isSelected ? AppTheme.accent : AppTheme.sub)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(opt.isSelected ? AppTheme.accentSoft : AppTheme.sunken.opacity(0.85))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(opt.isSelected ? AppTheme.accent : Color.clear, lineWidth: 1.8)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 底部按钮行：[+ 途经点] + [模拟] + [开始导航]
                HStack(spacing: 8) {
                    Button(action: onAddVia) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.caption.weight(.bold))
                            Text("途经点")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundColor(AppTheme.text)
                        .padding(.horizontal, 13)
                        .frame(height: 48)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.secondaryFill))
                    }
                    .buttonStyle(.plain)
                    .disabled(viaNames.count >= 3)
                    .opacity(viaNames.count >= 3 ? 0.45 : 1)

                    Button(action: onSimulateNav) {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.caption)
                            Text("模拟")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundColor(AppTheme.accent)
                        .padding(.horizontal, 13)
                        .frame(height: 48)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.accentSoft))
                    }
                    .buttonStyle(.plain)
                    .disabled(options.isEmpty || calculating)
                    .opacity(options.isEmpty || calculating ? 0.45 : 1)

                    Button(action: onStartNav) {
                        HStack(spacing: 6) {
                            Image(systemName: "location.fill")
                            Text("开始导航")
                                .font(.headline)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.accent))
                    }
                    .buttonStyle(.plain)
                    .disabled(options.isEmpty || calculating)
                    .opacity(options.isEmpty || calculating ? 0.45 : 1)
                }
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(AppTheme.stroke.opacity(0.45), lineWidth: 0.8))
            .shadow(color: Color.black.opacity(0.18), radius: 18, y: 6)
        }
    }
}

// MARK: - 5. 导航中「极简三列底栏 + 上拉抽屉看全程逐段转向 & 圆屏快捷控制」（国内/海外通用）

struct NavKitTurnByTurnDrawer: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var ble = BleLink.shared

    let destinationName: String
    let remainMeters: Int
    let remainSeconds: Int
    let traveledMeters: Int
    let elapsedSeconds: Int
    let currentTurnDir: String
    let currentTurnDistM: Int
    let currentRoad: String
    let steps: [NavKitStepRow]
    let currentStepIdx: Int
    let isOverview: Bool
    let isEmulating: Bool
    let emuPaused: Bool
    let emuSpeed: Int
    let endButtonTitle: String

    let onToggleOverview: () -> Void
    let onToggleMute: () -> Void
    let onToggleEmuPause: (() -> Void)?
    let onCycleEmuSpeed: (() -> Void)?
    let onReturnHome: () -> Void
    let onRequestEndNav: () -> Void

    @State private var expanded = false
    @State private var showAllSteps = false
    @State private var dragOffset: CGFloat = 0
    @State private var copiedDebug = false

    private var etaClock: String {
        guard remainSeconds > 0 else { return "--:--" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: Date().addingTimeInterval(TimeInterval(remainSeconds)))
    }

    private var remainMinText: String {
        guard remainSeconds > 0 else { return "—" }
        let m = max(1, (remainSeconds + 30) / 60)
        return m >= 60 ? "\(m / 60)时\(m % 60)分" : "\(m) 分钟"
    }

    private var remainDistText: String {
        guard remainMeters > 0 else { return "—" }
        return remainMeters >= 1000
            ? String(format: "%.1f km", Double(remainMeters) / 1000.0)
            : "\(remainMeters) m"
    }

    private var upcomingSteps: [NavKitStepRow] {
        guard !steps.isEmpty else { return [] }
        let start = min(max(0, currentStepIdx), steps.count - 1)
        let slice = Array(steps[start...])
        return showAllSteps ? slice : Array(slice.prefix(5))
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部拖拽把手（支持点击或上下拖拽展开/收起）
            VStack(spacing: 6) {
                Capsule()
                    .fill(AppTheme.sub.opacity(0.45))
                    .frame(width: 40, height: 4.5)
                    .padding(.top, 9)

                // 收起态：极简三列核心数据（到达 | 剩余时间 | 剩余里程）
                HStack(spacing: 0) {
                    metricCol(value: etaClock, label: "到达")
                    Divider().frame(height: 28).opacity(0.35)
                    metricCol(value: remainMinText, label: "剩余时间")
                    Divider().frame(height: 28).opacity(0.35)
                    metricCol(value: remainDistText, label: "剩余里程")
                }
                .padding(.horizontal, 12)
                .padding(.bottom, expanded ? 10 : 12)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    expanded.toggle()
                }
            }

            // 展开态：逐段实时转向清单 + MotoNav 圆屏快捷控制条 + 防误触结束导航
            if expanded {
                Divider().opacity(0.35)
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        // 行程进度摘要
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(destinationName.isEmpty ? "导航进行中" : destinationName)
                                    .font(.headline)
                                    .foregroundColor(AppTheme.text)
                                    .lineLimit(1)
                                Text("已行驶 \(NaviBridge.distText(traveledMeters)) · 用时 \(max(1, elapsedSeconds / 60)) 分钟")
                                    .font(.caption)
                                    .foregroundColor(AppTheme.sub)
                                    .monospacedDigit()
                            }
                            Spacer()
                            Button {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { expanded = false }
                            } label: {
                                Text("收起")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(AppTheme.sub)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(AppTheme.secondaryFill))
                            }
                            .buttonStyle(.plain)
                        }

                        // 逐段实时转向列表
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("前方转向指引")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(AppTheme.sub)
                                Spacer()
                                if steps.count > currentStepIdx + 5 {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.2)) { showAllSteps.toggle() }
                                    } label: {
                                        Text(showAllSteps ? "仅看近 5 段" : "展开全部 \(max(0, steps.count - currentStepIdx)) 段")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundColor(AppTheme.accent)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if upcomingSteps.isEmpty {
                                HStack(spacing: 12) {
                                    Image(systemName: Self.symbol(for: currentTurnDir))
                                        .font(.system(size: 18, weight: .bold))
                                        .foregroundColor(.white)
                                        .frame(width: 34, height: 34)
                                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.accent))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(currentTurnDistM > 0 ? NaviBridge.distText(currentTurnDistM) : "沿当前道路")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundColor(AppTheme.text)
                                        Text(currentRoad.isEmpty ? "继续前进" : currentRoad)
                                            .font(.caption)
                                            .foregroundColor(AppTheme.sub)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.accentSoft))
                            } else {
                                VStack(spacing: 6) {
                                    ForEach(Array(upcomingSteps.enumerated()), id: \.element.id) { offset, st in
                                        let isNext = (offset == 0)
                                        let dist = isNext && currentTurnDistM > 0 ? currentTurnDistM : st.distM
                                        HStack(spacing: 11) {
                                            Image(systemName: Self.symbol(for: isNext ? currentTurnDir : st.dir))
                                                .font(.system(size: 15, weight: .bold))
                                                .foregroundColor(isNext ? .white : AppTheme.text)
                                                .frame(width: 32, height: 32)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                        .fill(isNext ? AppTheme.accent : AppTheme.secondaryFill)
                                                )
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(st.title.isEmpty ? "继续直行" : st.title)
                                                    .font(.subheadline.weight(isNext ? .semibold : .regular))
                                                    .foregroundColor(AppTheme.text)
                                                    .lineLimit(1)
                                                Text(dist > 0 ? NaviBridge.distText(dist) : "即将到达")
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundColor(isNext ? AppTheme.accent : AppTheme.sub)
                                            }
                                            Spacer()
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(isNext ? AppTheme.accentSoft : AppTheme.sunken.opacity(0.65))
                                        )
                                    }
                                }
                            }
                        }

                        // MotoNav 圆屏快捷控制条（样式秒切：线稿纯净 / 线稿增强 / 3D 城市 + 亮度 + 静音/全程/调试）
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("圆屏快捷控制")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(AppTheme.sub)
                                Spacer()
                                Text(ble.isReady ? "已连接 · \(Settings.themeName(settings.theme))" : "圆屏未连接")
                                    .font(.caption2)
                                    .foregroundColor(ble.isReady ? AppTheme.green : AppTheme.sub)
                            }
                            HStack(spacing: 8) {
                                quickStyleChip(
                                    title: "线稿纯净",
                                    active: settings.theme == 20 && !settings.beelineEnhanced
                                ) {
                                    settings.theme = 20
                                    settings.beelineEnhanced = false
                                }
                                quickStyleChip(
                                    title: "线稿增强",
                                    active: settings.theme == 20 && settings.beelineEnhanced
                                ) {
                                    settings.theme = 20
                                    settings.beelineEnhanced = true
                                }
                                quickStyleChip(
                                    title: "3D 城市",
                                    active: settings.theme == 19
                                ) {
                                    settings.theme = 19
                                }
                            }

                            HStack(spacing: 10) {
                                Image(systemName: "sun.max.fill")
                                    .font(.caption)
                                    .foregroundColor(AppTheme.sub)
                                Slider(
                                    value: settings.brightAuto
                                        ? (settings.paletteNight ? $settings.brightNight : $settings.brightDay)
                                        : $settings.brightness,
                                    in: 15...255, step: 10
                                )
                                .tint(AppTheme.accent)
                                Text("\(settings.brightnessInUse)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(AppTheme.sub)
                                    .frame(width: 28, alignment: .trailing)
                            }

                            HStack(spacing: 8) {
                                quickActionBtn(icon: isOverview ? "location.fill" : "map", title: isOverview ? "跟随" : "全程", active: isOverview, action: onToggleOverview)
                                quickActionBtn(icon: settings.voiceMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", title: settings.voiceMuted ? "静音" : "播报", active: settings.voiceMuted, action: onToggleMute)
                                quickActionBtn(icon: copiedDebug ? "checkmark" : "doc.on.doc", title: copiedDebug ? "已复制" : "调试", active: copiedDebug) {
                                    let txt = "版本:\(APP_VERSION)\n圆屏:\(ble.status)\n\(ble.screenStats)\nGPS:\(NaviBridge.shared.gpsDebug)\n地图:\(MapFeeder.shared.infoText)"
                                    UIPasteboard.general.string = txt
                                    copiedDebug = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copiedDebug = false }
                                }
                                quickActionBtn(icon: "gearshape", title: "主页", active: false, action: onReturnHome)
                            }

                            if isEmulating {
                                HStack(spacing: 8) {
                                    if let toggle = onToggleEmuPause {
                                        quickActionBtn(icon: emuPaused ? "play.fill" : "pause.fill", title: emuPaused ? "继续模拟" : "暂停模拟", active: emuPaused, action: toggle)
                                    }
                                    if let cycle = onCycleEmuSpeed {
                                        quickActionBtn(icon: "speedometer", title: "车速 \(emuSpeed) km/h", active: false, action: cycle)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AppTheme.sunken.opacity(0.75)))

                        // 底部柔和红「结束导航」防误触按钮
                        Button(action: onRequestEndNav) {
                            Text(endButtonTitle)
                                .font(.headline)
                                .foregroundColor(AppTheme.red)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                                .background(
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .fill(AppTheme.red.opacity(0.14))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .stroke(AppTheme.red.opacity(0.32), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .frame(maxHeight: 380)
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(AppTheme.stroke.opacity(0.45), lineWidth: 0.8))
        .shadow(color: Color.black.opacity(0.18), radius: 16, y: 4)
        .offset(y: dragOffset)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    if expanded {
                        dragOffset = max(0, min(80, value.translation.height))
                    } else {
                        dragOffset = min(0, max(-60, value.translation.height))
                    }
                }
                .onEnded { value in
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                        if !expanded && value.translation.height < -24 {
                            expanded = true
                        } else if expanded && value.translation.height > 36 {
                            expanded = false
                        }
                        dragOffset = 0
                    }
                }
        )
    }

    private func metricCol(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(AppTheme.text)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.caption2)
                .foregroundColor(AppTheme.sub)
        }
        .frame(maxWidth: .infinity)
    }

    private func quickStyleChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(active ? .white : AppTheme.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(active ? AppTheme.accent : AppTheme.secondaryFill))
        }
        .buttonStyle(.plain)
    }

    private func quickActionBtn(icon: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundColor(active ? AppTheme.accent : AppTheme.text)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(active ? AppTheme.accentSoft : AppTheme.secondaryFill))
        }
        .buttonStyle(.plain)
    }

    static func symbol(for dir: String) -> String {
        switch dir {
        case "L":  return "arrow.turn.up.left"
        case "R":  return "arrow.turn.up.right"
        case "SL": return "arrow.up.left"
        case "SR": return "arrow.up.right"
        case "U":  return "arrow.uturn.left"
        case "A":  return "flag.checkered"
        default:   return "arrow.up"
        }
    }
}
