import Foundation
import ClockKit
import UIKit
import WatchConnectivity

/// 表盘 Complication（0.16.2.167 升级版）：
/// - 矩形表盘：完整 3 行（彩色转向+距离 / 路名 / 剩余里程·ETA·胎压），低压自动红字告警
/// - 圆形表盘：导航态用 500m 开口进度环 + 彩色转向图标；待机显示彩色胎压
/// - 角落表盘：导航态用 500m 进度条 + 距离/方向；待机显示胎压
final class ComplicationProvider: NSObject, CLKComplicationDataSource {

    static let snapshotKey = "complication.nav.snapshot"

    private static let orangeTint = UIColor(red: 1.0, green: 0.42, blue: 0.12, alpha: 1.0)
    private static let coralTint = UIColor(red: 1.0, green: 0.28, blue: 0.18, alpha: 1.0)
    private static let greenTint = UIColor(red: 0.16, green: 0.86, blue: 0.52, alpha: 1.0)
    private static let redTint = UIColor(red: 1.0, green: 0.24, blue: 0.22, alpha: 1.0)

    private struct Snap {
        var dir = "S"
        var dist = -1
        var road = ""
        var angle = 0
        var nav = false
        var tp: String? = nil
        var tpLow = false
        var remainM = 0
        var eta = 0
        var speed = 0
    }

    private var snap: Snap {
        let u = UserDefaults.standard
        var s = Snap()
        if let d = u.dictionary(forKey: Self.snapshotKey) {
            s.dir = (d["dir"] as? String) ?? "S"
            s.dist = (d["dist"] as? NSNumber)?.intValue ?? -1
            s.road = (d["road"] as? String) ?? ""
            s.angle = (d["angle"] as? NSNumber)?.intValue ?? 0
            s.nav = (d["nav"] as? NSNumber)?.boolValue ?? false
            s.tp = d["tp"] as? String
            s.tpLow = (d["tpLow"] as? NSNumber)?.boolValue ?? false
            s.remainM = (d["remainM"] as? NSNumber)?.intValue ?? 0
            s.eta = (d["eta"] as? NSNumber)?.intValue ?? 0
            s.speed = (d["speed"] as? NSNumber)?.intValue ?? 0
        }
        // 待机挂起兜底：直接读系统缓存的最后一份手机推送补胎压、低压和导航态。
        if WCSession.isSupported() {
            let ctx = WCSession.default.receivedApplicationContext
            if let st = ctx["state"] as? String { s.nav = (st == "nav") }
            if let d = ctx["dir"] as? String { s.dir = d }
            if ctx["dist"] != nil { s.dist = Self.ctxInt(ctx["dist"]) }
            if let r = ctx["road"] as? String { s.road = r }
            if ctx["remainM"] != nil { s.remainM = Self.ctxInt(ctx["remainM"]) }
            if ctx["eta"] != nil { s.eta = Self.ctxInt(ctx["eta"]) }
            if ctx["speed"] != nil { s.speed = Self.ctxInt(ctx["speed"]) }
            let f = Self.ctxInt(ctx["tpF"])
            let r = Self.ctxInt(ctx["tpR"])
            let low = Self.ctxInt(ctx["tpLow"])
            let age = Self.ctxInt(ctx["tpAge"])
            let fresh = age >= 0 && age < 300
            func ok(_ kpa: Int) -> Bool { kpa > 0 && fresh }
            if ok(f) || ok(r) {
                func bar(_ kpa: Int, _ good: Bool) -> String {
                    good ? String(format: "%.1f", Double(kpa) / 100.0) : "--"
                }
                s.tp = "\(bar(f, ok(f))) / \(bar(r, ok(r)))"
                s.tpLow = (ok(f) && low > 0 && f < low) || (ok(r) && low > 0 && r < low)
            }
        }
        return s
    }

    private static func ctxInt(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        return -1
    }

    // MARK: - 快照写入 + 时间线刷新（由 WatchNaviModel 调）

    static func storeSnapshot(dir: String, dist: Int, road: String, angle: Int,
                              nav: Bool, tp: String?, tpLow: Bool,
                              remainM: Int, eta: Int, speed: Int) {
        var d: [String: Any] = [
            "dir": dir, "dist": dist, "road": road, "angle": angle,
            "nav": nav, "tpLow": tpLow, "remainM": remainM, "eta": eta, "speed": speed
        ]
        if let tp = tp { d["tp"] = tp }
        UserDefaults.standard.set(d, forKey: snapshotKey)
    }

    enum ComplicationSync {
        private static var lastReload = Date.distantPast

        /// 每帧存快照；时间线刷新限流到 5 秒一次（避免 1Hz 把表盘刷爆）。
        static func push(dir: String, dist: Int, road: String, angle: Int,
                         nav: Bool = true, tp: String? = nil, tpLow: Bool = false,
                         remainM: Int = 0, eta: Int = 0, speed: Int = 0,
                         force: Bool = false) {
            ComplicationProvider.storeSnapshot(
                dir: dir, dist: dist, road: road, angle: angle,
                nav: nav, tp: tp, tpLow: tpLow,
                remainM: remainM, eta: eta, speed: speed
            )
            let now = Date()
            guard force || now.timeIntervalSince(lastReload) >= 5.0 else { return }
            lastReload = now
            let server = CLKComplicationServer.sharedInstance()
            server.activeComplications?.forEach { server.reloadTimeline(for: $0) }
        }
    }

    // MARK: - 渲染工具

    private static func amount(_ m: Int) -> String {
        if m < 0 { return "--" }
        return m >= 1000 ? String(format: "%.1fkm", Double(m) / 1000.0)
                         : "\(max(10, (m / 10) * 10))m"
    }

    private static func dirLabel(_ dir: String) -> String {
        switch dir {
        case "L": return "左转"
        case "R": return "右转"
        case "SL": return "左前"
        case "SR": return "右前"
        case "U": return "掉头"
        case "A": return "到达"
        default: return "直行"
        }
    }

    private static func dirGlyph(_ dir: String) -> String {
        switch dir {
        case "L": return "↰"
        case "R": return "↱"
        case "SL": return "↖"
        case "SR": return "↗"
        case "U": return "↶"
        case "A": return "⚑"
        default: return "↑"
        }
    }

    private static func symbolName(_ dir: String) -> String {
        switch dir {
        case "L": return "arrow.turn.up.left"
        case "R": return "arrow.turn.up.right"
        case "SL": return "arrow.up.left"
        case "SR": return "arrow.up.right"
        case "U": return "arrow.uturn.left"
        case "A": return "flag.checkered"
        default: return "arrow.up"
        }
    }

    private static func coloredArrowImage(_ dir: String, tint: UIColor) -> UIImage? {
        UIImage(systemName: symbolName(dir))?
            .applyingSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 18, weight: .bold))?
            .withTintColor(tint, renderingMode: .alwaysOriginal)
    }

    private static func tpLine(_ s: Snap) -> String {
        guard let tp = s.tp, !tp.isEmpty else { return "-- / --" }
        return tp
    }

    private static func remainAndEtaLine(_ s: Snap) -> String {
        var parts: [String] = []
        if s.remainM > 0 {
            parts.append(s.remainM >= 1000
                ? String(format: "%.1fkm", Double(s.remainM) / 1000.0)
                : "\(s.remainM)m")
        }
        if s.eta > 0 {
            parts.append(String(format: "%02d:%02d", s.eta / 100, s.eta % 100))
        }
        if let tp = s.tp, !tp.isEmpty {
            parts.append(tp.replacingOccurrences(of: " ", with: ""))
        }
        return parts.isEmpty ? "MotoNav 导航中" : parts.joined(separator: " · ")
    }

    private static func approachFraction(_ dist: Int) -> Float {
        guard dist >= 0 else { return 0.1 }
        if dist >= 500 { return 0.12 }
        return Float(min(1.0, max(0.12, 1.0 - Double(dist) / 500.0)))
    }

    private static func tintedText(_ text: String, color: UIColor) -> CLKSimpleTextProvider {
        let p = CLKSimpleTextProvider(text: text)
        p.tintColor = color
        return p
    }

    private static func template(for family: CLKComplicationFamily,
                                 snap s: Snap) -> CLKComplicationTemplate? {
        let showTp = !s.nav
        let navColor = s.tpLow ? redTint : ((s.dist >= 0 && s.dist <= 100) ? coralTint : orangeTint)
        let tpColor = s.tpLow ? redTint : greenTint

        switch family {
        case .graphicCircular:
            if showTp {
                return CLKComplicationTemplateGraphicCircularStackText(
                    line1TextProvider: tintedText(s.tpLow ? "⚠低压" : "胎压", color: tpColor),
                    line2TextProvider: CLKSimpleTextProvider(text: tpLine(s).replacingOccurrences(of: " ", with: ""))
                )
            }
            if let img = coloredArrowImage(s.dir, tint: navColor) {
                let gauge = CLKSimpleGaugeProvider(
                    style: .fill,
                    gaugeColor: navColor,
                    fillFraction: approachFraction(s.dist)
                )
                return CLKComplicationTemplateGraphicCircularOpenGaugeImage(
                    gaugeProvider: gauge,
                    bottomImageProvider: CLKFullColorImageProvider(fullColorImage: img),
                    centerTextProvider: CLKSimpleTextProvider(text: amount(s.dist))
                )
            }
            return CLKComplicationTemplateGraphicCircularStackText(
                line1TextProvider: tintedText(dirLabel(s.dir), color: navColor),
                line2TextProvider: CLKSimpleTextProvider(text: amount(s.dist))
            )

        case .graphicRectangular:
            if showTp {
                return CLKComplicationTemplateGraphicRectangularStandardBody(
                    headerTextProvider: tintedText(s.tpLow ? "⚠ 胎压异常" : "胎压监测", color: tpColor),
                    body1TextProvider: CLKSimpleTextProvider(text: "\(tpLine(s)) bar"),
                    body2TextProvider: CLKSimpleTextProvider(text: s.tpLow ? "请安全停车检查" : "前轮 / 后轮 · 正常")
                )
            }
            let header = s.tpLow
                ? "⚠ \(dirGlyph(s.dir)) \(amount(s.dist)) · 低压"
                : "\(dirGlyph(s.dir)) \(amount(s.dist)) · \(dirLabel(s.dir))"
            return CLKComplicationTemplateGraphicRectangularStandardBody(
                headerTextProvider: tintedText(header, color: navColor),
                body1TextProvider: CLKSimpleTextProvider(text: s.road.isEmpty ? "MotoNav" : s.road),
                body2TextProvider: CLKSimpleTextProvider(text: remainAndEtaLine(s))
            )

        case .graphicCorner:
            if showTp {
                return CLKComplicationTemplateGraphicCornerStackText(
                    innerTextProvider: tintedText(tpLine(s).replacingOccurrences(of: " ", with: ""), color: tpColor),
                    outerTextProvider: tintedText(s.tpLow ? "⚠胎压低" : "胎压", color: tpColor)
                )
            }
            let gauge = CLKSimpleGaugeProvider(
                style: .fill,
                gaugeColor: navColor,
                fillFraction: approachFraction(s.dist)
            )
            return CLKComplicationTemplateGraphicCornerGaugeText(
                gaugeProvider: gauge,
                leadingTextProvider: nil,
                trailingTextProvider: nil,
                outerTextProvider: tintedText("\(dirGlyph(s.dir)) \(amount(s.dist))", color: navColor)
            )

        default:
            return nil
        }
    }

    // MARK: - CLKComplicationDataSource

    func getComplicationDescriptors(handler: @escaping ([CLKComplicationDescriptor]) -> Void) {
        let d = CLKComplicationDescriptor(
            identifier: "nav",
            displayName: "MotoNav",
            supportedFamilies: [.graphicCircular, .graphicRectangular, .graphicCorner])
        handler([d])
    }

    func handleSharedComplicationDescriptors(_ complicationDescriptors: [CLKComplicationDescriptor]) {}

    func getCurrentTimelineEntry(for complication: CLKComplication,
                                 withHandler handler: @escaping (CLKComplicationTimelineEntry?) -> Void) {
        guard let tmpl = Self.template(for: complication.family, snap: snap) else {
            handler(nil)
            return
        }
        handler(CLKComplicationTimelineEntry(date: Date(), complicationTemplate: tmpl))
    }

    func getLocalizableSampleTemplate(for complication: CLKComplication,
                                      withHandler handler: @escaping (CLKComplicationTemplate?) -> Void) {
        let sample = Snap(dir: "R", dist: 120, road: "人民路", angle: 90,
                          nav: true, tp: "2.3 / 2.5", tpLow: false,
                          remainM: 8400, eta: 952, speed: 68)
        handler(Self.template(for: complication.family, snap: sample))
    }

    /// 锁屏表盘也直接显示（导航/胎压对骑行安全有用，不当作隐私隐藏）。
    func getPrivacyBehavior(for complication: CLKComplication,
                            withHandler handler: @escaping (CLKComplicationPrivacyBehavior) -> Void) {
        handler(.showOnLockScreen)
    }
}
