import Foundation
import ClockKit
import UIKit

/// 表盘 Complication（中成本 .159）：SwiftUI 生命周期 app 内实现 CLKComplicationDataSource，
/// 不需要独立 widget 扩展 target，也不需要 App Group（数据源与主 app 同进程）。
/// 手表 app 收到导航帧时把快照写进 UserDefaults，Complication 渲染时直接读。
/// 数据最多滞后一帧；app 被挂起后表盘仍显示最后一次路口信息（无导航时显示胎压）。
///
/// 注意：ClockKit 在 watchOS 10 起标记废弃（仅告警），族名用 graphicXxx，
/// 不是 WidgetKit 的 accessoryXxx（两者互不相同，写错会直接编不过）。
final class ComplicationProvider: NSObject, CLKComplicationDataSource {

    static let snapshotKey = "complication.nav.snapshot"

    private struct Snap {
        var dir = "S"
        var dist = -1
        var road = ""
        var angle = 0
        /// 导航中为 true；待机时表盘该显示胎压而不是旧路口
        var nav = false
        var tp: String? = nil
    }

    private var snap: Snap {
        let u = UserDefaults.standard
        guard let d = u.dictionary(forKey: Self.snapshotKey) else { return Snap() }
        var s = Snap()
        s.dir = (d["dir"] as? String) ?? "S"
        s.dist = (d["dist"] as? NSNumber)?.intValue ?? -1
        s.road = (d["road"] as? String) ?? ""
        s.angle = (d["angle"] as? NSNumber)?.intValue ?? 0
        s.nav = (d["nav"] as? NSNumber)?.boolValue ?? false
        s.tp = d["tp"] as? String
        return s
    }

    // MARK: - 快照写入 + 时间线刷新（由 WatchNaviModel 调）

    static func storeSnapshot(dir: String, dist: Int, road: String, angle: Int,
                              nav: Bool, tp: String?) {
        var d: [String: Any] = ["dir": dir, "dist": dist, "road": road, "angle": angle,
                                "nav": nav]
        if let tp = tp { d["tp"] = tp }
        UserDefaults.standard.set(d, forKey: snapshotKey)
    }

    enum ComplicationSync {
        private static var lastReload = Date.distantPast

        /// 每帧存快照；时间线刷新限流到 5 秒一次（避免 1Hz 把表盘刷爆）。
        static func push(dir: String, dist: Int, road: String, angle: Int,
                         nav: Bool = true, tp: String? = nil, force: Bool = false) {
            ComplicationProvider.storeSnapshot(dir: dir, dist: dist, road: road, angle: angle,
                                               nav: nav, tp: tp)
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

    private static func symbolName(_ dir: String) -> String {
        switch dir {
        case "L": return "arrow.turn.up.left"
        case "R": return "arrow.turn.up.right"
        case "SL": return "arrow.up.left"
        case "SR": return "arrow.up.right"
        case "U": return "arrow.uturn.up"
        case "A": return "flag.checkered"
        default: return "arrow.up"
        }
    }

    private static func arrowImage(_ dir: String) -> UIImage? {
        UIImage(systemName: symbolName(dir))?
            .applyingSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))
    }

    private static func tpLine(_ s: Snap) -> String {
        guard let tp = s.tp, !tp.isEmpty else { return "-- / --" }
        return tp
    }

    private static func template(for family: CLKComplicationFamily,
                                 snap s: Snap) -> CLKComplicationTemplate? {
        // 待机（没有导航）+ 有胎压读数时显示胎压，别停在最后一次路口。
        let showTp = !s.nav
        switch family {
        case .graphicCircular:
            if showTp {
                return CLKComplicationTemplateGraphicCircularStackText(
                    line1TextProvider: CLKSimpleTextProvider(text: "胎压"),
                    line2TextProvider: CLKSimpleTextProvider(text: tpLine(s)))
            }
            guard let img = arrowImage(s.dir) else { return nil }
            return CLKComplicationTemplateGraphicCircularStackImage(
                line1ImageProvider: CLKFullColorImageProvider(fullColorImage: img),
                line2TextProvider: CLKSimpleTextProvider(text: amount(s.dist)))
        case .graphicRectangular:
            if showTp {
                return CLKComplicationTemplateGraphicRectangularStandardBody(
                    headerTextProvider: CLKSimpleTextProvider(text: "胎压监测"),
                    body1TextProvider: CLKSimpleTextProvider(text: "\(tpLine(s)) bar"),
                    body2TextProvider: CLKSimpleTextProvider(text: "前 / 后"))
            }
            let arrow = s.dir == "S" ? "↑" : (s.dir == "L" ? "↰" : (s.dir == "R" ? "↱" : (s.dir == "U" ? "⤸" : "⇗")))
            return CLKComplicationTemplateGraphicRectangularStandardBody(
                headerTextProvider: CLKSimpleTextProvider(text: "\(arrow) \(amount(s.dist))"),
                body1TextProvider: CLKSimpleTextProvider(text: s.road.isEmpty ? "MotoNav" : s.road),
                body2TextProvider: nil)
        case .graphicCorner:
            return CLKComplicationTemplateGraphicCornerStackText(
                innerTextProvider: CLKSimpleTextProvider(text: showTp ? tpLine(s) : amount(s.dist)),
                outerTextProvider: CLKSimpleTextProvider(text: showTp ? "胎压" : "MotoNav"))
        default:
            return nil
        }
    }

    // MARK: - CLKComplicationDataSource（回调式，最兼容的一组实现）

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
        let sample = Snap(dir: "R", dist: 180, road: "示例路口", angle: 90,
                          nav: true, tp: "2.3 / 2.5")
        handler(Self.template(for: complication.family, snap: sample))
    }

    /// 锁屏表盘也直接显示（导航/胎压对骑行安全有用，不当作隐私隐藏）。
    func getPrivacyBehavior(for complication: CLKComplication,
                            withHandler handler: @escaping (CLKComplicationPrivacyBehavior) -> Void) {
        handler(.showOnLockScreen)
    }
}
