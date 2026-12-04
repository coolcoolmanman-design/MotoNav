import Foundation
import ClockKit
import UIKit

/// 表盘 Complication（中成本 .159）：SwiftUI 生命周期 app 内实现 CLKComplicationDataSource，
/// 不需要独立 widget 扩展 target，也不需要 App Group（数据源与主 app 同进程）。
/// 手表 app 收到导航帧时把快照写进 UserDefaults，Complication 渲染时直接读。
/// 数据最多滞后一帧；app 被挂起后表盘仍显示最后一次路口信息。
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

        /// 每帧存快照；时间线刷新限流到 5 秒一次（距离变化超过 50 米立即刷）。
        static func push(dir: String, dist: Int, road: String, angle: Int,
                         nav: Bool = true, tp: String? = nil, force: Bool = false) {
            ComplicationProvider.storeSnapshot(dir: dir, dist: dist, road: road, angle: angle,
                                               nav: nav, tp: tp)
            let now = Date()
            guard force || now.timeIntervalSince(lastReload) >= 5.0 else { return }
            lastReload = now
            let server = CLKComplicationServer.sharedInstance()
            server.activeComplications?.forEach { $0.reloadTimeline() }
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

    private static func template(for family: CLKComplicationFamily, snap s: Snap) -> CLKComplicationTemplate? {
        let distText = amount(s.dist)
        // 待机（没有导航）+ 有胎压读数时，表盘改显示胎压，别停在最后一次路口。
        let tpText = s.tp.map { "\($0)" }
        let showTp = !s.nav && (tpText?.isEmpty == false)
        switch family {
        case .accessoryCircular:
            if showTp, let tp = tpText {
                return CLKComplicationTemplateCircularSmallSimpleText(
                    textProvider: CLKSimpleTextProvider(text: tp))
            }
            guard let img = arrowImage(s.dir) else { return nil }
            return CLKComplicationTemplateCircularSmallStackImage(
                topLineImageProvider: CLKImageProvider(oneLineImage: img),
                bottomLineTextProvider: CLKSimpleTextProvider(text: distText))
        case .accessoryRectangular:
            if showTp, let tp = tpText {
                return CLKComplicationTemplateRectangularSmallStackLine1Line2(
                    line1TextProvider: CLKSimpleTextProvider(text: "胎压 \(tp)"),
                    line2TextProvider: CLKSimpleTextProvider(text: "bar · 前/后"))
            }
            let arrow = s.dir == "S" ? "↑" : (s.dir == "L" ? "↰" : (s.dir == "R" ? "↱" : (s.dir == "U" ? "⤸" : "⇗")))
            return CLKComplicationTemplateRectangularSmallStackLine1Line2(
                line1TextProvider: CLKSimpleTextProvider(text: "\(arrow) \(distText)"),
                line2TextProvider: CLKSimpleTextProvider(text: s.road.isEmpty ? "MotoNav" : s.road))
        case .accessoryCorner:
            guard let img = arrowImage(s.dir) else { return nil }
            return CLKComplicationTemplateCornerCircularImage(
                imageProvider: CLKFullColorImageProvider(fullColorImage: img),
                textProvider: CLKSimpleTextProvider(text: showTp ? (tpText ?? distText) : distText))
        case .accessoryInline:
            guard let img = arrowImage(s.dir) else { return nil }
            let text = showTp ? "胎压 \(tpText ?? "--")" : distText
            return CLKComplicationTemplateInlineImageText(
                imageProvider: CLKImageProvider(oneLineImage: img),
                textProvider: CLKSimpleTextProvider(text: text))
        default:
            return nil
        }
    }

    // MARK: - CLKComplicationDataSource

    func complicationDescriptors() -> [CLKComplicationDescriptor] {
        [CLKComplicationDescriptor(identifier: "nav", displayName: "MotoNav 导航",
            supportedFamilies: [.accessoryCircular, .accessoryRectangular,
                                .accessoryCorner, .accessoryInline])]
    }

    func currentTimelineEntry(for complication: CLKComplication) -> CLKComplicationTimelineEntry? {
        guard let tmpl = Self.template(for: complication.family, snap: snap) else { return nil }
        return CLKComplicationTimelineEntry(date: Date(), complicationTemplate: tmpl)
    }

    func localizableSampleTemplate(for complication: CLKComplication) async -> CLKComplicationTemplate? {
        let sample = Snap(dir: "R", dist: 180, road: "示例路口", angle: 90, nav: true, tp: "2.3 / 2.5")
        return Self.template(for: complication.family, snap: sample)
    }

    /// 锁屏表盘也直接显示（导航信息对骑行安全有用，不当作隐私隐藏）。
    func getPrivacyBehavior(for complication: CLKComplication,
                            withHandler handler: @escaping (CLKComplicationPrivacyBehavior) -> Void) {
        handler(.showOnLockScreen)
    }
}
