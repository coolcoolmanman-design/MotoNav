import SwiftUI
import UIKit
import CoreLocation
import CoreMotion
import EventKit
import HealthKit
import MapKit

// MARK: - 13 款纯黑 AMOLED 表盘工坊状态与双向 BLE 同步（iOS v0.16.2.253 / 固件 musicA.242）

struct WatchfaceSlotSpec: Identifiable {
    let id: Int
    let label: String
    let isWideMid: Bool
    /// 466×466 基准坐标系内的点击/预览命中区
    let cx: CGFloat
    let cy: CGFloat
    let w: CGFloat
    let h: CGFloat
    let isCircle: Bool
}

struct WatchfaceMeta: Identifiable {
    let id: Int
    let name: String
    let badge: String
    let specialTitle: String
    let specialDesc: String
    let note: String
    let variantCount: Int
    let slots: [WatchfaceSlotSpec]
}

struct WatchfaceCompOption: Identifiable {
    let id: Int
    let name: String
    let short: String
    let sampleVal: String
    let sampleSub: String
    let color: Color
    let frac: Double
}

struct WatchfacePalette: Identifiable {
    let id: Int
    let name: String
    let pri: Color
    let sec: Color
    let metro: Color
    let cali: Color
    let nike: Color
}

struct WatchfaceFaceConfig: Codable, Equatable {
    var pal: Int
    var variant: Int
    var slots: [Int] // 固定长度 8，未使用位填 12 (隐藏)
}

final class WatchfaceStore: ObservableObject {
    static let shared = WatchfaceStore()

    static let palettes: [WatchfacePalette] = [
        WatchfacePalette(id: 0, name: "Ultra 红橙", pri: Color(red: 1.00, green: 0.27, blue: 0.09), sec: Color(red: 1.00, green: 0.54, blue: 0.24), metro: Color(red: 0.08, green: 0.17, blue: 0.12), cali: Color(red: 0.05, green: 0.12, blue: 0.19), nike: Color(red: 1.00, green: 0.35, blue: 0.12)),
        WatchfacePalette(id: 1, name: "极光冰蓝", pri: Color(red: 0.22, green: 0.74, blue: 0.97), sec: Color(red: 0.51, green: 0.55, blue: 0.97), metro: Color(red: 0.06, green: 0.13, blue: 0.22), cali: Color(red: 0.03, green: 0.05, blue: 0.08), nike: Color(red: 0.22, green: 0.74, blue: 0.97)),
        WatchfacePalette(id: 2, name: "Nike 荧光绿", pri: Color(red: 0.78, green: 1.00, blue: 0.00), sec: Color(red: 0.13, green: 0.83, blue: 0.93), metro: Color(red: 0.08, green: 0.09, blue: 0.11), cali: Color(red: 0.07, green: 0.14, blue: 0.10), nike: Color(red: 0.78, green: 1.00, blue: 0.00)),
        WatchfacePalette(id: 3, name: "爱马仕暗橙", pri: Color(red: 0.95, green: 0.34, blue: 0.07), sec: Color(red: 0.90, green: 0.79, blue: 0.66), metro: Color(red: 0.16, green: 0.08, blue: 0.09), cali: Color(red: 0.13, green: 0.08, blue: 0.05), nike: Color(red: 0.96, green: 0.45, blue: 0.71)),
        WatchfacePalette(id: 4, name: "钛金纯银", pri: Color(red: 0.89, green: 0.91, blue: 0.94), sec: Color(red: 0.58, green: 0.64, blue: 0.72), metro: Color(red: 0.04, green: 0.05, blue: 0.07), cali: Color(red: 0.04, green: 0.04, blue: 0.06), nike: Color(red: 0.97, green: 0.98, blue: 0.99))
    ]

    static let complications: [WatchfaceCompOption] = [
        WatchfaceCompOption(id: 0,  name: "气温高低弧",  short: "TEMP", sampleVal: "22°",  sampleSub: "15/26", color: Color(red: 0.98, green: 0.75, blue: 0.14), frac: 0.68),
        WatchfaceCompOption(id: 1,  name: "2h 降雨预报", short: "RAIN", sampleVal: "30%",  sampleSub: "2H",    color: Color(red: 0.22, green: 0.74, blue: 0.97), frac: 0.30),
        WatchfaceCompOption(id: 2,  name: "AQI 空气",   short: "AQI",  sampleVal: "32",   sampleSub: "GOOD",  color: Color(red: 0.13, green: 0.77, blue: 0.37), frac: 0.24),
        WatchfaceCompOption(id: 3,  name: "UVI 紫外",   short: "UVI",  sampleVal: "4",    sampleSub: "MOD",   color: Color(red: 0.96, green: 0.62, blue: 0.04), frac: 0.42),
        WatchfaceCompOption(id: 4,  name: "指南针/海拔", short: "NE",   sampleVal: "45°",  sampleSub: "42m",   color: Color(red: 1.00, green: 0.34, blue: 0.13), frac: 0.55),
        WatchfaceCompOption(id: 5,  name: "日出日落",   short: "SET",  sampleVal: "17:12",sampleSub: "SUN",   color: Color(red: 0.98, green: 0.57, blue: 0.24), frac: 0.78),
        WatchfaceCompOption(id: 6,  name: "活力三环",   short: "ACT",  sampleVal: "320",  sampleSub: "35M",   color: Color(red: 0.98, green: 0.07, blue: 0.31), frac: 0.80),
        WatchfaceCompOption(id: 7,  name: "双轮胎压",   short: "TPMS", sampleVal: "240",  sampleSub: "R265",  color: Color(red: 0.13, green: 0.77, blue: 0.37), frac: 0.86),
        WatchfaceCompOption(id: 8,  name: "正在播放",   short: "MUS",  sampleVal: "PLAY", sampleSub: "LIVE",  color: Color(red: 0.22, green: 0.74, blue: 0.97), frac: 0.64),
        WatchfaceCompOption(id: 9,  name: "实时心率",   short: "BPM",  sampleVal: "74",   sampleSub: "Z1",    color: Color(red: 1.00, green: 0.23, blue: 0.42), frac: 0.44),
        WatchfaceCompOption(id: 10, name: "圆屏电量",   short: "BAT",  sampleVal: "86",   sampleSub: "%",     color: Color(red: 0.29, green: 0.87, blue: 0.50), frac: 0.86),
        WatchfaceCompOption(id: 11, name: "压弯/倾角",  short: "LEAN", sampleVal: "28°",  sampleSub: "0.6G",  color: Color(red: 0.75, green: 0.52, blue: 0.99), frac: 0.58),
        WatchfaceCompOption(id: 13, name: "今日日程",   short: "CAL",  sampleVal: "14:30",sampleSub: "日程",  color: Color(red: 1.00, green: 0.31, blue: 0.27), frac: 0.52),
        WatchfaceCompOption(id: 14, name: "日期星期",   short: "周二", sampleVal: "29",   sampleSub: "DATE",  color: Color(red: 1.00, green: 0.27, blue: 0.23), frac: 0.50),
        WatchfaceCompOption(id: 12, name: "隐藏留空",   short: "OFF",  sampleVal: "—",    sampleSub: "空",    color: Color.gray, frac: 0.0)
    ]

    static let wideMidOptions: [(id: Int, name: String, sub: String, color: Color)] = [
        (0, "今日心率/海拔柱图", "宽幅趋势图", Color(red: 1.00, green: 0.34, blue: 0.13)),
        (1, "未来 2h 降水柱图", "和风分钟雨", Color(red: 0.22, green: 0.74, blue: 0.97)),
        (2, "Now Playing 播控", "迷你曲目条", Color(red: 0.65, green: 0.55, blue: 0.98)),
        (3, "宽幅电子指南针",   "方位与海拔", Color(red: 0.98, green: 0.75, blue: 0.14)),
        (4, "迷你动画 · 塞尔达", "林克大师摩托", Color(red: 0.13, green: 0.83, blue: 0.93)),
        (5, "迷你动画 · GTA VI", "霓虹追逐",   Color(red: 0.96, green: 0.45, blue: 0.71)),
        (6, "迷你动画 · 申花",   "蓝血主场",   Color(red: 0.23, green: 0.51, blue: 0.96)),
        (7, "今日系统日程",     "自动同步日历", Color(red: 1.00, green: 0.31, blue: 0.27))
    ]

    static let heroOptions: [(id: Int, name: String)] = [
        (0, "纯壁纸(无动画)"),
        (1, "塞尔达 40 周年"),
        (2, "GTA VI 追逐"),
        (3, "申花蓝血"),
        (4, "16 组合骑手"),
        (5, "自定义精灵")
    ]

    static let vignetteNames = ["关", "轻", "中", "强"]

    static let metas: [WatchfaceMeta] = [
        WatchfaceMeta(
            id: 0, name: "动效与壁纸", badge: "方案 A · 全能",
            specialTitle: "时钟布局风格", specialDesc: "顶弧紧凑 ↔ 极简悬浮大字",
            note: "原生承接自定义相册壁纸与 9 款动态背景；中央可切「纯壁纸无遮挡」或塞尔达/GTA/申花动画。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "底部左圆槽", isWideMid: false, cx: 132, cy: 362, w: 72, h: 72, isCircle: true),
                WatchfaceSlotSpec(id: 1, label: "底部中圆槽", isWideMid: false, cx: 233, cy: 378, w: 72, h: 72, isCircle: true),
                WatchfaceSlotSpec(id: 2, label: "底部右圆槽", isWideMid: false, cx: 334, cy: 362, w: 72, h: 72, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 1, name: "Modular Ultra", badge: "7 槽夜视",
            specialTitle: "夜视配色切换", specialDesc: "Ultra 红橙 ↔ 极光冰蓝",
            note: "纯黑 OLED 120 格精细刻度 + 7 个自由槽位，中央宽幅主槽支持柱图、播控、指南针与迷你动画。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "顶部左圆槽", isWideMid: false, cx: 146, cy: 98,  w: 60, h: 60, isCircle: true),
                WatchfaceSlotSpec(id: 1, label: "顶部中圆槽", isWideMid: false, cx: 233, cy: 86,  w: 60, h: 60, isCircle: true),
                WatchfaceSlotSpec(id: 2, label: "顶部右圆槽", isWideMid: false, cx: 320, cy: 98,  w: 60, h: 60, isCircle: true),
                WatchfaceSlotSpec(id: 3, label: "中央宽幅主槽", isWideMid: true, cx: 233, cy: 259, w: 318, h: 90, isCircle: false),
                WatchfaceSlotSpec(id: 4, label: "底部左圆槽", isWideMid: false, cx: 142, cy: 356, w: 68, h: 68, isCircle: true),
                WatchfaceSlotSpec(id: 5, label: "底部中圆槽", isWideMid: false, cx: 233, cy: 372, w: 68, h: 68, isCircle: true),
                WatchfaceSlotSpec(id: 6, label: "底部右圆槽", isWideMid: false, cx: 324, cy: 356, w: 68, h: 68, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 2, name: "Infograph 图文", badge: "纯黑 8 槽",
            specialTitle: "表盘色彩风格", specialDesc: "经典 OLED 炫彩 ↔ 极简钛银",
            note: "固件纯矢量现绘，无需推送烘焙底图！4 象限多彩荧光弧 + 4 个盘内彩色子盘。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "左上彩弧", isWideMid: false, cx: 96,  cy: 96,  w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 1, label: "右上彩弧", isWideMid: false, cx: 370, cy: 96,  w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 2, label: "左下彩弧", isWideMid: false, cx: 96,  cy: 370, w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 3, label: "右下彩弧", isWideMid: false, cx: 370, cy: 370, w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 4, label: "12 点子盘", isWideMid: false, cx: 233, cy: 146, w: 68, h: 68, isCircle: true),
                WatchfaceSlotSpec(id: 5, label: "9 点子盘",  isWideMid: false, cx: 146, cy: 233, w: 72, h: 72, isCircle: true),
                WatchfaceSlotSpec(id: 6, label: "3 点子盘",  isWideMid: false, cx: 320, cy: 233, w: 72, h: 72, isCircle: true),
                WatchfaceSlotSpec(id: 7, label: "6 点子盘",  isWideMid: false, cx: 233, cy: 320, w: 68, h: 68, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 3, name: "Wayfinder 寻路者", badge: "指南针外圈",
            specialTitle: "外圈显示模式", specialDesc: "时间刻度 ↔ 实时电子指南针",
            note: "纯黑外沿无缝融入黑框，在圆屏上轻点中心即可瞬切时间刻度与实时橙黑罗盘。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "外圈左上弧", isWideMid: false, cx: 96,  cy: 96,  w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 1, label: "外圈右上弧", isWideMid: false, cx: 370, cy: 96,  w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 2, label: "内盘左子盘", isWideMid: false, cx: 162, cy: 233, w: 64, h: 64, isCircle: true),
                WatchfaceSlotSpec(id: 3, label: "内盘右子盘", isWideMid: false, cx: 304, cy: 233, w: 64, h: 64, isCircle: true),
                WatchfaceSlotSpec(id: 4, label: "内盘下子盘", isWideMid: false, cx: 233, cy: 300, w: 60, h: 60, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 4, name: "Hermès 爱马仕", badge: "暗夜高定",
            specialTitle: "爱马仕盘面切换", specialDesc: "纯黑幸运马 ↔ 黑橙斜拼",
            note: "纯黑 OLED 幸运马（自动眨眼 + 蓝马蹄铁 + 四叶草）与暗夜黑橙斜拼双风格一键切换。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "左上角槽", isWideMid: false, cx: 112, cy: 112, w: 68, h: 68, isCircle: true),
                WatchfaceSlotSpec(id: 1, label: "右上角槽", isWideMid: false, cx: 354, cy: 112, w: 68, h: 68, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 5, name: "Nike Globe", badge: "3D 线框地球",
            specialTitle: "Nike 盘面切换", specialDesc: "3D 旋转地球 ↔ 纯黑荧光双翼",
            note: "深蓝星穹渐隐纯黑，3D 经纬线框地球自转配 4 枚外圈贴边弧槽。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "左上弧槽", isWideMid: false, cx: 100, cy: 100, w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 1, label: "右上弧槽", isWideMid: false, cx: 366, cy: 100, w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 2, label: "左下弧槽", isWideMid: false, cx: 100, cy: 366, w: 80, h: 80, isCircle: true),
                WatchfaceSlotSpec(id: 3, label: "右下弧槽", isWideMid: false, cx: 366, cy: 366, w: 80, h: 80, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 6, name: "Solar Analog 日晷", badge: "暗夜光影",
            specialTitle: "太阳光影偏角", specialDesc: "切换日晷光影流转方位",
            note: "深邃暗夜钴蓝光影随太阳轨迹旋转，外沿平滑沉入纯黑表圈。",
            variantCount: 4,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "12 点微窗", isWideMid: false, cx: 233, cy: 136, w: 118, h: 32, isCircle: false),
                WatchfaceSlotSpec(id: 1, label: "6 点微窗",  isWideMid: false, cx: 233, cy: 334, w: 118, h: 32, isCircle: false)
            ]
        ),
        WatchfaceMeta(
            id: 7, name: "GMT 百事圈", badge: "机械双时区",
            specialTitle: "24h 表圈配色", specialDesc: "红蓝百事圈 ↔ 黑绿雪碧圈",
            note: "纯黑机械潜水盘面 + 24h 双色昼夜表圈 + 红色 GMT 副针 + 2 枚精密子盘。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "9 点子盘", isWideMid: false, cx: 148, cy: 233, w: 68, h: 68, isCircle: true),
                WatchfaceSlotSpec(id: 1, label: "6 点子盘", isWideMid: false, cx: 233, cy: 314, w: 68, h: 68, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 8, name: "California", badge: "复古混排",
            specialTitle: "表盘暗底色", specialDesc: "深岩蓝 ↔ 纯黑 ↔ 暗林绿",
            note: "经典半罗马半阿拉伯复古混排盘面，暖白夜光刻度配 6 点位子盘。",
            variantCount: 3,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "12 点微窗", isWideMid: false, cx: 233, cy: 142, w: 118, h: 36, isCircle: false),
                WatchfaceSlotSpec(id: 1, label: "6 点子盘",  isWideMid: false, cx: 233, cy: 312, w: 80, h: 80, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 9, name: "Metropolitan", badge: "可拉伸数字",
            specialTitle: "数字字重拉伸", specialDesc: "3 档切换优雅纤长 ↔ 粗壮满屏",
            note: "英伦暗墨绿渐隐纯黑边缘，现代机械数字自带高级腕表气场。",
            variantCount: 3,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "6 点微窗", isWideMid: false, cx: 233, cy: 325, w: 106, h: 34, isCircle: false)
            ]
        ),
        WatchfaceMeta(
            id: 10, name: "Flux 流光", badge: "潮流大数字",
            specialTitle: "数字排版风格", specialDesc: "Flux 液态流光 ↔ 撞色双行巨字",
            note: "OLED 极致纯黑底叠加每秒上涨的霓虹流光幕布，骑行一眼看清时间。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "顶部微插件", isWideMid: false, cx: 233, cy: 62,  w: 166, h: 32, isCircle: false),
                WatchfaceSlotSpec(id: 1, label: "底部微插件", isWideMid: false, cx: 233, cy: 404, w: 190, h: 36, isCircle: false)
            ]
        ),
        WatchfaceMeta(
            id: 11, name: "Activity 活力三环", badge: "骑行激励",
            specialTitle: "目标环模式", specialDesc: "自动同步今日骑行里程 / 时长 / 消耗",
            note: "纯黑 OLED 霓虹红绿青三环，自动汇总今日真实行程达成度。",
            variantCount: 1,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "左下圆槽", isWideMid: false, cx: 128, cy: 356, w: 72, h: 72, isCircle: true),
                WatchfaceSlotSpec(id: 1, label: "正下圆槽", isWideMid: false, cx: 233, cy: 372, w: 72, h: 72, isCircle: true),
                WatchfaceSlotSpec(id: 2, label: "右下圆槽", isWideMid: false, cx: 338, cy: 356, w: 72, h: 72, isCircle: true)
            ]
        ),
        WatchfaceMeta(
            id: 12, name: "实时路网", badge: "极简线稿",
            specialTitle: "待机信息密度", specialDesc: "极简纯路网 ↔ 底部双微胶囊",
            note: "纯黑 OLED 实时渲染当前所在位置周边径向淡隐路网 + 中心呼吸白光点 + 包豪斯大时钟；连接圆屏自动同步当前街区线稿。",
            variantCount: 2,
            slots: [
                WatchfaceSlotSpec(id: 0, label: "左下极简胶囊", isWideMid: false, cx: 158, cy: 361, w: 128, h: 34, isCircle: false),
                WatchfaceSlotSpec(id: 1, label: "右下极简胶囊", isWideMid: false, cx: 308, cy: 361, w: 128, h: 34, isCircle: false)
            ]
        )
    ]

    static let faceCount = 13

    static func defaultConfig(for face: Int) -> WatchfaceFaceConfig {
        switch face {
        case 0:  return WatchfaceFaceConfig(pal: 1, variant: 0, slots: [0, 8, 7, 12, 12, 12, 12, 12])
        case 1:  return WatchfaceFaceConfig(pal: 0, variant: 0, slots: [10, 4, 0, 0, 6, 7, 8, 12])
        case 2:  return WatchfaceFaceConfig(pal: 1, variant: 0, slots: [3, 0, 10, 2, 13, 6, 8, 7])
        case 3:  return WatchfaceFaceConfig(pal: 0, variant: 1, slots: [0, 10, 7, 9, 8, 12, 12, 12])
        case 4:  return WatchfaceFaceConfig(pal: 3, variant: 0, slots: [6, 10, 12, 12, 12, 12, 12, 12])
        case 5:  return WatchfaceFaceConfig(pal: 0, variant: 0, slots: [0, 6, 7, 8, 12, 12, 12, 12])
        case 6:  return WatchfaceFaceConfig(pal: 1, variant: 1, slots: [0, 5, 12, 12, 12, 12, 12, 12])
        case 7:  return WatchfaceFaceConfig(pal: 0, variant: 0, slots: [7, 10, 12, 12, 12, 12, 12, 12])
        case 8:  return WatchfaceFaceConfig(pal: 0, variant: 0, slots: [0, 7, 12, 12, 12, 12, 12, 12])
        case 9:  return WatchfaceFaceConfig(pal: 0, variant: 1, slots: [10, 12, 12, 12, 12, 12, 12, 12])
        case 10: return WatchfaceFaceConfig(pal: 0, variant: 0, slots: [0, 8, 12, 12, 12, 12, 12, 12])
        case 11: return WatchfaceFaceConfig(pal: 2, variant: 0, slots: [6, 9, 7, 12, 12, 12, 12, 12])
        case 12: return WatchfaceFaceConfig(pal: 4, variant: 0, slots: [0, 10, 12, 12, 12, 12, 12, 12])
        default: return WatchfaceFaceConfig(pal: 0, variant: 0, slots: Array(repeating: 12, count: 8))
        }
    }

    private let ud = UserDefaults.standard
    private var suppressPush = false

    @Published var activeFace: Int = 0 {
        didSet {
            ud.set(activeFace, forKey: "wf_active_face")
            if !suppressPush {
                pushActiveFace()
                if activeFace == 12 {
                    StandbyRoadWireframePusher.shared.pushIfNeeded(force: true)
                }
            }
        }
    }
    @Published var stageHero: Int = 1 {
        didSet {
            ud.set(stageHero, forKey: "wf_stage_hero")
            if !suppressPush {
                syncLegacyVehIfNeeded()
                pushActiveFace()
            }
        }
    }
    @Published var stageVig: Int = 2 {
        didSet {
            ud.set(stageVig, forKey: "wf_stage_vig")
            if !suppressPush { pushActiveFace() }
        }
    }
    @Published var configs: [WatchfaceFaceConfig] = (0..<WatchfaceStore.faceCount).map { defaultConfig(for: $0) }
    @Published var syncStatus: String = "连接圆屏后自动双向同步"
    @Published var calendarSummary: String = "今天无日程"
    @Published var calendarAuthorized: Bool = false
    @Published var activitySourceLabel: String = "骑行记录"
    @Published var healthRingsReady: Bool = false

    private let eventStore = EKEventStore()
    private let healthStore = HKHealthStore()
    private let pedometer = CMPedometer()
    private var healthEntitlementBlocked = false
    private var lastCalPushKey: String = ""
    private var calObserver: NSObjectProtocol?

    private init() {
        suppressPush = true
        activeFace = min(max(ud.integer(forKey: "wf_active_face"), 0), Self.faceCount - 1)
        if ud.object(forKey: "wf_stage_hero") != nil {
            stageHero = min(max(ud.integer(forKey: "wf_stage_hero"), 0), 5)
        } else {
            // 首次迁移沿用旧 vehId
            switch Settings.shared.vehId {
            case 0: stageHero = 1
            case 3: stageHero = 2
            case 5: stageHero = 3
            case 4: stageHero = 4
            default: stageHero = 1
            }
        }
        stageVig = ud.object(forKey: "wf_stage_vig") as? Int ?? 2
        if let data = ud.data(forKey: "wf_configs_v1"),
           var saved = try? JSONDecoder().decode([WatchfaceFaceConfig].self, from: data),
           saved.count >= 12 {
            while saved.count < Self.faceCount {
                saved.append(Self.defaultConfig(for: saved.count))
            }
            configs = Array(saved.prefix(Self.faceCount))
        }
        suppressPush = false
        calObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: eventStore, queue: .main
        ) { [weak self] _ in
            self?.pushCalendar(promptIfNeeded: false, force: true)
        }
    }

    var currentMeta: WatchfaceMeta { Self.metas[min(max(activeFace, 0), Self.faceCount - 1)] }
    var currentConfig: WatchfaceFaceConfig { configs[min(max(activeFace, 0), Self.faceCount - 1)] }

    private func saveConfigs() {
        if let data = try? JSONEncoder().encode(configs) {
            ud.set(data, forKey: "wf_configs_v1")
        }
    }

    private func syncLegacyVehIfNeeded() {
        let mapped: Int?
        switch stageHero {
        case 1: mapped = 0
        case 2: mapped = 3
        case 3: mapped = 5
        case 4, 5: mapped = 4
        default: mapped = nil
        }
        if let m = mapped, Settings.shared.vehId != m {
            Settings.shared.vehId = m
        }
    }

    func setPalette(_ pal: Int) {
        let i = min(max(activeFace, 0), Self.faceCount - 1)
        configs[i].pal = min(max(pal, 0), 4)
        saveConfigs()
        pushActiveFace()
    }

    func cycleVariant() {
        let i = min(max(activeFace, 0), Self.faceCount - 1)
        let cnt = max(1, Self.metas[i].variantCount)
        configs[i].variant = (configs[i].variant + 1) % cnt
        saveConfigs()
        pushActiveFace()
    }

    func setSlot(_ slotIdx: Int, value: Int) {
        let i = min(max(activeFace, 0), Self.faceCount - 1)
        guard slotIdx >= 0 && slotIdx < 8 else { return }
        configs[i].slots[slotIdx] = value
        saveConfigs()
        pushActiveFace()
        if value == 13 || (i == 1 && slotIdx == 3 && value == 7) {
            pushCalendar(promptIfNeeded: true, force: true)
        } else if value == 6 {
            pushTodayStats(promptHealthIfNeeded: true)
        }
    }

    func resetCurrentFace() {
        let i = min(max(activeFace, 0), Self.faceCount - 1)
        configs[i] = Self.defaultConfig(for: i)
        if i == 0 { stageVig = 2 }
        saveConfigs()
        pushActiveFace()
    }

    /// 推送当前表盘配置到圆屏（#WF,<face>,<pal>,<var>,<hero>,<vig>,<s0..s7>）
    func pushActiveFace() {
        let i = min(max(activeFace, 0), Self.faceCount - 1)
        let cfg = configs[i]
        let s = (0..<8).map { String($0 < cfg.slots.count ? cfg.slots[$0] : 12) }.joined(separator: ",")
        let cmd = "#WF,\(i),\(cfg.pal),\(cfg.variant),\(stageHero),\(stageVig),\(s)"
        syncStatus = BleLink.shared.isReady ? "正在同步至圆屏…" : "已保存 · 连上圆屏自动同步"
        BleLink.shared.send(cmd)
    }

    /// 圆屏回执或长按原地编辑回传：WF,<face>,<pal>,<var>,<hero>,<vig>,<s0..s7>
    func handleFirmwareReply(_ parts: [String]) {
        guard parts.count >= 14,
              let fi = Int(parts[1]), fi >= 0 && fi < Self.faceCount,
              let pal = Int(parts[2]),
              let vr = Int(parts[3]),
              let hero = Int(parts[4]),
              let vig = Int(parts[5]) else { return }
        var slots = Array(repeating: 12, count: 8)
        for k in 0..<8 {
            slots[k] = Int(parts[6 + k]) ?? 12
        }
        DispatchQueue.main.async {
            self.suppressPush = true
            self.activeFace = fi
            self.stageHero = min(max(hero, 0), 5)
            self.stageVig = min(max(vig, 0), 3)
            self.configs[fi] = WatchfaceFaceConfig(
                pal: min(max(pal, 0), 4),
                variant: min(max(vr, 0), 3),
                slots: slots
            )
            self.saveConfigs()
            self.syncStatus = "已与圆屏双向同步 ✓"
            self.suppressPush = false
        }
    }

    /// 0.16.2.257：推送今日活力三环（三级自动兜底：Apple HealthKit 真实三环 → CoreMotion 手机计步+骑行 → MotoNav 骑行记录）+ 指南针 + 日出日落（#TODAY）
    func pushTodayStats(promptHealthIfNeeded: Bool = false) {
        let cal = Calendar.current
        let todayRides = RideRecorder.shared.rides.filter {
            cal.isDateInToday($0.started) && !$0.mode.contains("模拟")
        }
        let rideM = todayRides.reduce(0.0) { $0 + $1.meters }
        let rideSec = todayRides.reduce(0.0) { acc, r in
            if let mv = r.movingSec, mv > 0 { return acc + mv }
            if let end = r.ended { return acc + max(0, end.timeIntervalSince(r.started)) }
            return acc
        }
        let rideKcal = todayRides.reduce(0.0) { acc, r in
            if let k = r.kcal, k > 0 { return acc + k }
            return acc + (r.meters / 1000.0) * 28.0
        }
        let rideKm10 = Int((rideM / 100.0).rounded())
        let rideMin = Int((rideSec / 60.0).rounded())
        let rideKc = Int(rideKcal.rounded())
        let trips = todayRides.count

        let loc = NaviBridge.shared.lastLocation ?? LocationService.shared.location
        let hdg = (loc != nil && loc!.course >= 0) ? (Int(loc!.course.rounded()) % 360) : 45
        var sr = 6 * 60 + 48, ss = 17 * 60 + 12
        if let c = loc?.coordinate, let t = SunTimes.sunTimes(c.latitude, c.longitude, Date()) {
            sr = t.0; ss = t.1
        }

        func sendPayload(km10: Int, mins: Int, kcal: Int, r0: Int, r1: Int, r2: Int, mode: Int, label: String) {
            DispatchQueue.main.async {
                self.activitySourceLabel = label
                self.healthRingsReady = (mode == 1)
                BleLink.shared.send("#TODAY,\(km10),\(mins),\(kcal),\(trips),\(hdg),\(sr),\(ss),\(r0),\(r1),\(r2),\(mode)")
            }
        }

        func fallbackPedometerOrRide() {
            let now = Date()
            let startOfDay = cal.startOfDay(for: now)
            guard CMPedometer.isStepCountingAvailable() else {
                let r0 = min(1000, Int((Double(rideKm10) / 300.0 * 1000.0).rounded()))
                let r1 = min(1000, Int((Double(rideMin) / 60.0 * 1000.0).rounded()))
                let r2 = min(1000, Int((Double(rideKc) / 500.0 * 1000.0).rounded()))
                sendPayload(km10: rideKm10, mins: rideMin, kcal: rideKc, r0: r0, r1: r1, r2: r2, mode: 0, label: "骑行记录")
                return
            }
            pedometer.queryPedometerData(from: startOfDay, to: now) { data, err in
                if let d = data, err == nil {
                    let steps = d.numberOfSteps.doubleValue
                    let walkM = d.distance?.doubleValue ?? (steps * 0.72)
                    let totalKm10 = Int(((rideM + walkM) / 100.0).rounded())
                    let totalKcal = Int((rideKcal + steps * 0.04).rounded())
                    let totalMin = Int((Double(rideMin) + steps / 110.0).rounded())
                    let r0 = min(1000, max(0, Int((Double(totalKcal) / 400.0 * 1000.0).rounded())))
                    let r1 = min(1000, max(0, Int((Double(totalMin) / 30.0 * 1000.0).rounded())))
                    let r2 = min(1000, max(0, Int((max(steps / 8000.0, (rideM + walkM) / 10000.0) * 1000.0).rounded())))
                    let stepLabel = steps >= 1000 ? String(format: "计步 %.1fK", steps / 1000.0) : "计步 \(Int(steps))步"
                    sendPayload(km10: totalKm10, mins: totalMin, kcal: totalKcal, r0: r0, r1: r1, r2: r2, mode: 2, label: stepLabel)
                } else {
                    let r0 = min(1000, Int((Double(rideKm10) / 300.0 * 1000.0).rounded()))
                    let r1 = min(1000, Int((Double(rideMin) / 60.0 * 1000.0).rounded()))
                    let r2 = min(1000, Int((Double(rideKc) / 500.0 * 1000.0).rounded()))
                    sendPayload(km10: rideKm10, mins: rideMin, kcal: rideKc, r0: r0, r1: r1, r2: r2, mode: 0, label: "骑行记录")
                }
            }
        }

        func queryHealthSummary() {
            var comps = cal.dateComponents([.era, .year, .month, .day], from: Date())
            comps.calendar = cal
            let pred = HKQuery.predicateForActivitySummary(with: comps)
            let q = HKActivitySummaryQuery(predicate: pred) { [weak self] _, summaries, error in
                if let error {
                    let ns = error as NSError
                    if ns.code == HKError.errorAuthorizationDenied.rawValue || ns.domain == HKErrorDomain {
                        self?.healthEntitlementBlocked = (ns.code == 4 || ns.localizedDescription.lowercased().contains("entitlement"))
                    }
                    fallbackPedometerOrRide()
                    return
                }
                guard let s = summaries?.first else {
                    fallbackPedometerOrRide()
                    return
                }
                let kcalUnit = HKUnit.kilocalorie()
                let minUnit = HKUnit.minute()
                let cntUnit = HKUnit.count()
                let moveVal = s.activeEnergyBurned.doubleValue(for: kcalUnit)
                let moveGoal = max(100.0, s.activeEnergyBurnedGoal.doubleValue(for: kcalUnit))
                let exVal = s.appleExerciseTime.doubleValue(for: minUnit)
                let exGoal = max(10.0, s.appleExerciseTimeGoal.doubleValue(for: minUnit))
                let stVal = s.appleStandHours.doubleValue(for: cntUnit)
                let stGoal = max(6.0, s.appleStandHoursGoal.doubleValue(for: cntUnit))
                let r0 = min(1000, max(0, Int((moveVal / moveGoal * 1000.0).rounded())))
                let r1 = min(1000, max(0, Int((exVal / exGoal * 1000.0).rounded())))
                let r2 = min(1000, max(0, Int((stVal / stGoal * 1000.0).rounded())))
                // 仅当 HealthKit 确实有今日数据（任一环 > 0）才采用，否则走 CoreMotion 计步保活
                if moveVal > 0 || exVal > 0 || stVal > 0 {
                    sendPayload(km10: rideKm10, mins: Int(exVal.rounded()), kcal: Int(moveVal.rounded()),
                                r0: r0, r1: r1, r2: r2, mode: 1, label: "Apple 健康 \(Int(moveVal))kcal")
                } else {
                    fallbackPedometerOrRide()
                }
            }
            healthStore.execute(q)
        }

        if HKHealthStore.isHealthDataAvailable() && !healthEntitlementBlocked {
            let summaryType = HKObjectType.activitySummaryType()
            if promptHealthIfNeeded {
                healthStore.requestAuthorization(toShare: nil, read: [summaryType]) { [weak self] ok, err in
                    if ok && err == nil {
                        queryHealthSummary()
                    } else {
                        if let err, err.localizedDescription.lowercased().contains("entitlement") {
                            self?.healthEntitlementBlocked = true
                        }
                        fallbackPedometerOrRide()
                    }
                }
            } else {
                queryHealthSummary()
            }
        } else {
            fallbackPedometerOrRide()
        }
        pushCalendar(promptIfNeeded: false, force: false)
    }

    /// 读取系统日历今日日程并同步至圆屏（#CAL,<count>,<nextHHMM>,<minsLeft> + slot 11 中文位图）
    func pushCalendar(promptIfNeeded: Bool, force: Bool = false) {
        let status = EKEventStore.authorizationStatus(for: .event)
        let isAuthorized: Bool
        if #available(iOS 17.0, *) {
            isAuthorized = (status == .fullAccess || status == .authorized)
        } else {
            isAuthorized = (status == .authorized)
        }
        DispatchQueue.main.async { self.calendarAuthorized = isAuthorized }

        if isAuthorized {
            queryAndSendTodayCalendar(force: force)
            return
        }
        guard status == .notDetermined, promptIfNeeded else { return }
        if #available(iOS 17.0, *) {
            eventStore.requestFullAccessToEvents { [weak self] granted, _ in
                DispatchQueue.main.async {
                    self?.calendarAuthorized = granted
                    if granted { self?.queryAndSendTodayCalendar(force: true) }
                }
            }
        } else {
            eventStore.requestAccess(to: .event) { [weak self] granted, _ in
                DispatchQueue.main.async {
                    self?.calendarAuthorized = granted
                    if granted { self?.queryAndSendTodayCalendar(force: true) }
                }
            }
        }
    }

    private func queryAndSendTodayCalendar(force: Bool) {
        let cal = Calendar.current
        let now = Date()
        let start = cal.startOfDay(for: now)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return }
        let pred = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let all = eventStore.events(matching: pred)
            .filter { $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }

        let timed = all.filter { !$0.isAllDay }
        let nextEvt = timed.first ?? all.first

        let cmd: String
        let banner: String
        if let evt = nextEvt {
            let title = (evt.title ?? "日程").trimmingCharacters(in: .whitespacesAndNewlines)
            if evt.isAllDay {
                cmd = "#CAL,\(all.count),ALL,0"
                banner = title.isEmpty ? "全天日程" : "全天 \(title)"
            } else {
                let f = DateFormatter()
                f.dateFormat = "HH:mm"
                let hhmm = f.string(from: evt.startDate)
                let minsLeft = max(0, Int(evt.startDate.timeIntervalSince(now) / 60.0))
                cmd = "#CAL,\(all.count),\(hhmm),\(minsLeft)"
                banner = title.isEmpty ? "\(hhmm) 日程" : "\(hhmm) \(title)"
            }
        } else {
            cmd = "#CAL,0,,0"
            banner = "今天无日程"
        }

        let key = "\(cmd)|\(banner)"
        DispatchQueue.main.async { self.calendarSummary = banner }
        guard force || key != lastCalPushKey else { return }
        lastCalPushKey = key
        guard BleLink.shared.isReady else { return }
        BleLink.shared.send(cmd)
        // 推送 4-bit 抗锯齿中文位图至 slot 11（Infograph 12 点弧顶 & Modular Ultra 宽槽直接渲染）
        TextImage.send(slot: 11, banner, maxW: 184, size: 19, minSize: 13)
    }
}

// MARK: - 1:1 纯黑 AMOLED 圆屏表盘实况画布（主预览 & 横滑缩略图共用）

struct WatchfaceDialPreview: View {
    let faceIdx: Int
    let config: WatchfaceFaceConfig
    let stageHero: Int
    let stageVig: Int
    let wallpaper: UIImage?
    let dynBgOn: Bool
    let dynBgStyle: Int
    let size: CGFloat
    var showSlotHints: Bool = false
    var onTapSlot: ((Int) -> Void)? = nil

    private var meta: WatchfaceMeta { WatchfaceStore.metas[min(max(faceIdx, 0), WatchfaceStore.faceCount - 1)] }
    private var pal: WatchfacePalette { WatchfaceStore.palettes[min(max(config.pal, 0), 4)] }

    var body: some View {
        ZStack {
            // 表盘 0 背景层（自定义壁纸 > 动态背景 > 纯黑 OLED）
            if faceIdx == 0 {
                if let img = wallpaper {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                } else if dynBgOn && dynBgStyle > 0 {
                    stageDynBgGradient
                } else {
                    Color.black
                }
            } else {
                Color.black
            }

            // 矢量表盘主绘制层
            Canvas { ctx, sz in
                let scale = sz.width / 466.0
                drawFace(ctx: &ctx, scale: scale)
            }
        }
        .frame(width: size, height: size)
        .overlay {
            if let handler = onTapSlot {
                let s = size / 466.0
                ZStack {
                    ForEach(meta.slots) { slot in
                        Color.clear
                            .frame(width: (slot.w + 22) * s, height: (slot.h + 22) * s)
                            .contentShape(Rectangle())
                            .onTapGesture { handler(slot.id) }
                            .position(x: slot.cx * s, y: slot.cy * s)
                    }
                }
            }
        }
        .clipShape(Circle())
        .contentShape(Circle())
    }

    @ViewBuilder
    private var stageDynBgGradient: some View {
        if dynBgStyle == 6 {
            LinearGradient(colors: [Color(red: 0.03, green: 0.05, blue: 0.14), Color(red: 0.10, green: 0.16, blue: 0.32), Color(red: 0.05, green: 0.06, blue: 0.12)], startPoint: .top, endPoint: .bottom)
        } else if dynBgStyle == 8 {
            LinearGradient(colors: [Color(red: 0.14, green: 0.34, blue: 0.72), Color(red: 0.10, green: 0.48, blue: 0.24)], startPoint: .top, endPoint: .bottom)
        } else {
            RadialGradient(colors: [Color(red: 0.12, green: 0.52, blue: 0.68).opacity(0.65), Color(red: 0.25, green: 0.14, blue: 0.45).opacity(0.45), .black], center: .center, startRadius: 4, endRadius: size * 0.6)
        }
    }

    private func drawFace(ctx: inout GraphicsContext, scale s: CGFloat) {
        let C = CGPoint(x: 233 * s, y: 233 * s)
        let isThumb = size < 90
        let slots = config.slots

        switch faceIdx {
        case 0: // 动效与壁纸
            if (wallpaper != nil || (dynBgOn && dynBgStyle > 0)) && stageVig > 0 {
                let op = [0.0, 0.35, 0.58, 0.80][min(max(stageVig, 0), 3)]
                ctx.fill(Path(CGRect(x: 0, y: 0, width: 466 * s, height: 150 * s)),
                         with: .linearGradient(Gradient(colors: [.black.opacity(op), .clear]),
                                               startPoint: .zero, endPoint: CGPoint(x: 0, y: 150 * s)))
                ctx.fill(Path(CGRect(x: 0, y: 300 * s, width: 466 * s, height: 166 * s)),
                         with: .linearGradient(Gradient(colors: [.clear, .black.opacity(min(0.9, op + 0.14))]),
                                               startPoint: CGPoint(x: 0, y: 300 * s), endPoint: CGPoint(x: 0, y: 466 * s)))
            }
            let big = (config.variant & 1) != 0
            drawText(&ctx, "10:09", at: CGPoint(x: 233 * s, y: (big ? 114 : 94) * s), size: (big ? 78 : 58) * s, weight: .heavy, color: .white)
            if !isThumb {
                drawText(&ctx, "TUE · READY", at: CGPoint(x: 233 * s, y: (big ? 58 : 48) * s), size: 16 * s, weight: .bold, color: pal.pri)
            }
            if stageHero > 0 {
                let heroCol: Color = stageHero == 1 ? Color(red: 0.13, green: 0.83, blue: 0.93) :
                                     stageHero == 2 ? Color(red: 0.96, green: 0.45, blue: 0.71) :
                                     stageHero == 3 ? Color(red: 0.23, green: 0.51, blue: 0.96) : Color.green
                let r = CGRect(x: 152 * s, y: 194 * s, width: 162 * s, height: 84 * s)
                ctx.fill(Path(roundedRect: r, cornerRadius: 20 * s), with: .color(heroCol.opacity(0.24)))
                ctx.stroke(Path(roundedRect: r, cornerRadius: 20 * s), with: .color(heroCol.opacity(0.85)), lineWidth: 2.5 * s)
                if !isThumb {
                    let lb = WatchfaceStore.heroOptions[min(stageHero, 5)].name
                    drawText(&ctx, lb, at: CGPoint(x: 233 * s, y: 236 * s), size: 19 * s, weight: .bold, color: .white)
                }
            }
            drawCompCircle(&ctx, cx: 132 * s, cy: 362 * s, r: 36 * s, compId: slots[0], mono: nil, glass: true, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 378 * s, r: 36 * s, compId: slots[1], mono: nil, glass: true, thumb: isThumb)
            drawCompCircle(&ctx, cx: 334 * s, cy: 362 * s, r: 36 * s, compId: slots[2], mono: nil, glass: true, thumb: isThumb)

        case 1: // Modular Ultra
            let pri = (config.variant & 1) != 0 ? WatchfaceStore.palettes[1].pri : pal.pri
            for i in stride(from: 0, to: 120, by: isThumb ? 4 : 2) {
                let a = Double(i) * 3.0 * .pi / 180.0 - .pi / 2
                let maj = i % 10 == 0
                let r0: CGFloat = (maj ? 214 : 220) * s
                let r1: CGFloat = 228 * s
                let ca = CGFloat(cos(a)), sa = CGFloat(sin(a))
                var p = Path()
                p.move(to: CGPoint(x: C.x + ca * r0, y: C.y + sa * r0))
                p.addLine(to: CGPoint(x: C.x + ca * r1, y: C.y + sa * r1))
                ctx.stroke(p, with: .color(maj ? pri : .white.opacity(0.22)), lineWidth: (maj ? 2.5 : 1.2) * s)
            }
            drawCompCircle(&ctx, cx: 146 * s, cy: 98 * s,  r: 30 * s, compId: slots[0], mono: pri, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 86 * s,  r: 30 * s, compId: slots[1], mono: pri, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 320 * s, cy: 98 * s,  r: 30 * s, compId: slots[2], mono: pri, glass: false, thumb: isThumb)
            drawText(&ctx, "10:09", at: CGPoint(x: 233 * s, y: 168 * s), size: 78 * s, weight: .heavy, color: pri)
            let midRect = CGRect(x: 74 * s, y: 214 * s, width: 318 * s, height: 90 * s)
            ctx.fill(Path(roundedRect: midRect, cornerRadius: 18 * s), with: .color(.white.opacity(0.06)))
            ctx.stroke(Path(roundedRect: midRect, cornerRadius: 18 * s), with: .color(pri.opacity(0.45)), lineWidth: 1.5 * s)
            let midVal = slots[3]
            if midVal == 0 || midVal == 1 {
                let bars: [CGFloat] = midVal == 1 ? [14,24,42,54,48,30,18,12,16,28,36,22] : [26,38,44,58,64,52,48,60,42,36,44,32]
                let col: Color = midVal == 1 ? Color(red: 0.22, green: 0.74, blue: 0.97) : pri
                for (i, h) in bars.enumerated() {
                    let r = CGRect(x: (94 + CGFloat(i) * 24) * s, y: (292 - h) * s, width: 14 * s, height: h * s)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 4 * s), with: .color(col))
                }
            } else if !isThumb {
                let lb = WatchfaceStore.wideMidOptions.first(where: { $0.id == midVal })?.name ?? "趋势图"
                drawText(&ctx, lb, at: CGPoint(x: 233 * s, y: 259 * s), size: 19 * s, weight: .bold, color: .white)
            }
            drawCompCircle(&ctx, cx: 142 * s, cy: 356 * s, r: 34 * s, compId: slots[4], mono: pri, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 372 * s, r: 34 * s, compId: slots[5], mono: pri, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 324 * s, cy: 356 * s, r: 34 * s, compId: slots[6], mono: pri, glass: false, thumb: isThumb)

        case 2: // Infograph
            let mono: Color? = (config.variant & 1) != 0 ? Color(white: 0.90) : nil
            drawCornerArc(&ctx, quad: 0, compId: slots[0], mono: mono, s: s, thumb: isThumb)
            drawCornerArc(&ctx, quad: 1, compId: slots[1], mono: mono, s: s, thumb: isThumb)
            drawCornerArc(&ctx, quad: 2, compId: slots[2], mono: mono, s: s, thumb: isThumb)
            drawCornerArc(&ctx, quad: 3, compId: slots[3], mono: mono, s: s, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 146 * s, r: 34 * s, compId: slots[4], mono: mono, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 146 * s, cy: 233 * s, r: 36 * s, compId: slots[5], mono: mono, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 320 * s, cy: 233 * s, r: 36 * s, compId: slots[6], mono: mono, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 320 * s, r: 34 * s, compId: slots[7], mono: mono, glass: false, thumb: isThumb)
            drawHands(&ctx, c: C, r: 184 * s, secColor: mono ?? Color(red: 1.0, green: 0.27, blue: 0.09), s: s)

        case 3: // Wayfinder
            let comp = (config.variant & 1) != 0
            ctx.stroke(Path(ellipseIn: CGRect(x: 49 * s, y: 49 * s, width: 368 * s, height: 368 * s)),
                       with: .color(comp ? pal.pri : .white.opacity(0.28)), lineWidth: 20 * s)
            drawCornerArc(&ctx, quad: 0, compId: slots[0], mono: pal.pri, s: s, thumb: isThumb)
            drawCornerArc(&ctx, quad: 1, compId: slots[1], mono: pal.pri, s: s, thumb: isThumb)
            drawCompCircle(&ctx, cx: 162 * s, cy: 233 * s, r: 32 * s, compId: slots[2], mono: pal.pri, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 304 * s, cy: 233 * s, r: 32 * s, compId: slots[3], mono: pal.pri, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 300 * s, r: 30 * s, compId: slots[4], mono: pal.pri, glass: false, thumb: isThumb)
            drawHands(&ctx, c: C, r: 164 * s, secColor: pal.pri, s: s)

        case 4: // Hermès
            let hOrg = Color(red: 0.95, green: 0.34, blue: 0.07)
            if (config.variant & 1) != 0 {
                var band = Path()
                band.move(to: CGPoint(x: 0, y: 310 * s))
                band.addLine(to: CGPoint(x: 466 * s, y: 140 * s))
                band.addLine(to: CGPoint(x: 466 * s, y: 260 * s))
                band.addLine(to: CGPoint(x: 0, y: 430 * s))
                band.closeSubpath()
                ctx.fill(band, with: .color(hOrg))
                if !isThumb { drawText(&ctx, "HERMÈS", at: CGPoint(x: 233 * s, y: 146 * s), size: 22 * s, weight: .bold, color: .white) }
            } else {
                var horse = Path()
                horse.move(to: CGPoint(x: 156 * s, y: 420 * s))
                horse.addLine(to: CGPoint(x: 192 * s, y: 232 * s))
                horse.addLine(to: CGPoint(x: 132 * s, y: 268 * s))
                horse.addLine(to: CGPoint(x: 108 * s, y: 224 * s))
                horse.addLine(to: CGPoint(x: 176 * s, y: 152 * s))
                horse.addLine(to: CGPoint(x: 200 * s, y: 112 * s))
                horse.addLine(to: CGPoint(x: 222 * s, y: 148 * s))
                horse.addLine(to: CGPoint(x: 286 * s, y: 166 * s))
                horse.addLine(to: CGPoint(x: 318 * s, y: 420 * s))
                horse.closeSubpath()
                ctx.fill(horse, with: .color(hOrg))
                ctx.fill(Path(ellipseIn: CGRect(x: 171 * s, y: 192 * s, width: 12 * s, height: 12 * s)), with: .color(.black))
                ctx.stroke(Path(ellipseIn: CGRect(x: 196 * s, y: 320 * s, width: 48 * s, height: 48 * s)), with: .color(Color(red: 0.15, green: 0.39, blue: 0.92)), lineWidth: 9 * s)
                ctx.fill(Path(ellipseIn: CGRect(x: 134 * s, y: 330 * s, width: 28 * s, height: 28 * s)), with: .color(Color(red: 0.13, green: 0.77, blue: 0.37)))
            }
            drawCompCircle(&ctx, cx: 112 * s, cy: 112 * s, r: 34 * s, compId: slots[0], mono: nil, glass: true, thumb: isThumb)
            drawCompCircle(&ctx, cx: 354 * s, cy: 112 * s, r: 34 * s, compId: slots[1], mono: nil, glass: true, thumb: isThumb)
            drawHands(&ctx, c: C, r: 172 * s, secColor: hOrg, s: s)

        case 5: // Nike Globe
            if (config.variant & 1) != 0 {
                var sw = Path()
                sw.move(to: CGPoint(x: 88 * s, y: 270 * s))
                sw.addQuadCurve(to: CGPoint(x: 346 * s, y: 174 * s), control: CGPoint(x: 188 * s, y: 310 * s))
                ctx.stroke(sw, with: .color(pal.nike), style: StrokeStyle(lineWidth: 14 * s, lineCap: .round))
                drawText(&ctx, "10", at: CGPoint(x: 304 * s, y: 246 * s), size: 84 * s, weight: .black, color: .white)
                drawText(&ctx, "09", at: CGPoint(x: 292 * s, y: 334 * s), size: 84 * s, weight: .black, color: .white)
            } else {
                ctx.fill(Path(ellipseIn: CGRect(x: 99 * s, y: 99 * s, width: 268 * s, height: 268 * s)),
                         with: .radialGradient(Gradient(colors: [Color(red: 0.11, green: 0.21, blue: 0.33), Color(red: 0.04, green: 0.09, blue: 0.16), .black]),
                                               center: C, startRadius: 8 * s, endRadius: 150 * s))
                ctx.stroke(Path(ellipseIn: CGRect(x: 99 * s, y: 99 * s, width: 268 * s, height: 268 * s)), with: .color(.white.opacity(0.28)), lineWidth: 1.5 * s)
                for w in [64.0, 150.0] {
                    ctx.stroke(Path(ellipseIn: CGRect(x: (233 - w / 2) * s, y: 99 * s, width: w * s, height: 268 * s)), with: .color(.white.opacity(0.18)), lineWidth: 1.2 * s)
                }
                drawText(&ctx, "10", at: CGPoint(x: 233 * s, y: 192 * s), size: 78 * s, weight: .black, color: .white)
                drawText(&ctx, "09", at: CGPoint(x: 233 * s, y: 274 * s), size: 78 * s, weight: .black, color: .white)
            }
            for q in 0..<4 { drawCornerArc(&ctx, quad: q, compId: slots[q], mono: pal.nike, s: s, thumb: isThumb) }

        case 6: // Solar Analog
            let ang = Double(config.variant) * .pi * 0.5 + 0.5
            let sc = CGPoint(x: C.x + CGFloat(cos(ang)) * 76 * s, y: C.y + CGFloat(sin(ang)) * 76 * s)
            ctx.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: 466 * s, height: 466 * s)),
                     with: .radialGradient(Gradient(colors: [Color(red: 0.23, green: 0.51, blue: 0.96), Color(red: 0.06, green: 0.14, blue: 0.29), .black]),
                                           center: sc, startRadius: 8 * s, endRadius: 230 * s))
            drawCompPill(&ctx, cx: 233 * s, cy: 136 * s, w: 118 * s, h: 32 * s, compId: slots[0], color: Color(red: 0.58, green: 0.77, blue: 0.99), s: s, thumb: isThumb)
            drawCompPill(&ctx, cx: 233 * s, cy: 334 * s, w: 118 * s, h: 32 * s, compId: slots[1], color: Color(red: 0.58, green: 0.77, blue: 0.99), s: s, thumb: isThumb)
            drawHands(&ctx, c: C, r: 184 * s, secColor: Color(red: 0.22, green: 0.74, blue: 0.97), s: s)

        case 7: // GMT
            let sprite = (config.variant & 1) != 0
            var topArc = Path()
            topArc.addArc(center: C, radius: 206 * s, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            ctx.stroke(topArc, with: .color(sprite ? Color(red: 0.08, green: 0.33, blue: 0.18) : Color(red: 0.12, green: 0.23, blue: 0.54)), lineWidth: 32 * s)
            var botArc = Path()
            botArc.addArc(center: C, radius: 206 * s, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            ctx.stroke(botArc, with: .color(sprite ? Color(white: 0.08) : Color(red: 0.60, green: 0.11, blue: 0.11)), lineWidth: 32 * s)
            drawCompCircle(&ctx, cx: 148 * s, cy: 233 * s, r: 34 * s, compId: slots[0], mono: nil, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 314 * s, r: 34 * s, compId: slots[1], mono: nil, glass: false, thumb: isThumb)
            drawHands(&ctx, c: C, r: 174 * s, secColor: .red, s: s)

        case 8: // California
            let bgs: [Color] = [Color(red: 0.05, green: 0.14, blue: 0.22), .black, Color(red: 0.07, green: 0.16, blue: 0.12)]
            ctx.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: 466 * s, height: 466 * s)),
                     with: .radialGradient(Gradient(colors: [bgs[config.variant % 3], .black]), center: C, startRadius: 10 * s, endRadius: 233 * s))
            if !isThumb {
                let nums = ["▼","I","II","—","4","5","6","7","8","—","X","XI"]
                for (i, n) in nums.enumerated() {
                    let a = Double(i) * .pi / 6.0 - .pi / 2
                    drawText(&ctx, n, at: CGPoint(x: C.x + CGFloat(cos(a)) * 184 * s, y: C.y + CGFloat(sin(a)) * 184 * s), size: 28 * s, weight: .bold, color: .white)
                }
            }
            drawCompPill(&ctx, cx: 233 * s, cy: 142 * s, w: 118 * s, h: 36 * s, compId: slots[0], color: Color(red: 0.98, green: 0.75, blue: 0.14), s: s, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 312 * s, r: 40 * s, compId: slots[1], mono: nil, glass: false, thumb: isThumb)
            drawHands(&ctx, c: C, r: 180 * s, secColor: Color(red: 0.98, green: 0.75, blue: 0.14), s: s)

        case 9: // Metropolitan
            ctx.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: 466 * s, height: 466 * s)),
                     with: .radialGradient(Gradient(colors: [pal.metro, .black]), center: C, startRadius: 10 * s, endRadius: 230 * s))
            if !isThumb {
                let sz: CGFloat = [26, 32, 40][config.variant % 3] * s
                for i in 1...12 {
                    let a = Double(i) * .pi / 6.0 - .pi / 2
                    drawText(&ctx, "\(i)", at: CGPoint(x: C.x + CGFloat(cos(a)) * 178 * s, y: C.y + CGFloat(sin(a)) * 178 * s), size: sz, weight: .semibold, color: Color(white: 0.92))
                }
            }
            drawCompPill(&ctx, cx: 233 * s, cy: 325 * s, w: 106 * s, h: 34 * s, compId: slots[0], color: Color(red: 0.53, green: 0.94, blue: 0.67), s: s, thumb: isThumb)
            drawHands(&ctx, c: C, r: 184 * s, secColor: .white, s: s)

        case 10: // Flux
            if (config.variant & 1) != 0 {
                drawText(&ctx, "10", at: CGPoint(x: 233 * s, y: 176 * s), size: 126 * s, weight: .black, color: Color(red: 0.99, green: 0.90, blue: 0.54))
                drawText(&ctx, "09", at: CGPoint(x: 233 * s, y: 300 * s), size: 126 * s, weight: .black, color: pal.pri)
            } else {
                ctx.fill(Path(CGRect(x: 0, y: 205 * s, width: 466 * s, height: 261 * s)),
                         with: .linearGradient(Gradient(colors: [pal.pri, Color(red: 0.04, green: 0.05, blue: 0.09)]),
                                               startPoint: CGPoint(x: 0, y: 205 * s), endPoint: CGPoint(x: 0, y: 466 * s)))
                drawText(&ctx, "10", at: CGPoint(x: 233 * s, y: 174 * s), size: 126 * s, weight: .black, color: .white)
                drawText(&ctx, "09", at: CGPoint(x: 233 * s, y: 298 * s), size: 126 * s, weight: .black, color: .white)
            }
            drawCompPill(&ctx, cx: 233 * s, cy: 62 * s,  w: 166 * s, h: 32 * s, compId: slots[0], color: .white, s: s, thumb: isThumb)
            drawCompPill(&ctx, cx: 233 * s, cy: 404 * s, w: 190 * s, h: 36 * s, compId: slots[1], color: .white, s: s, thumb: isThumb)

        case 11: // Activity
            drawText(&ctx, "10:09", at: CGPoint(x: 233 * s, y: 86 * s), size: 56 * s, weight: .heavy, color: .white)
            let cols: [Color] = [Color(red: 0.98, green: 0.07, blue: 0.31), Color(red: 0.57, green: 0.91, blue: 0.16), Color(red: 0.00, green: 0.85, blue: 1.00)]
            let radii: [CGFloat] = [92, 66, 40]
            let fracs: [Double] = [0.84, 0.72, 0.62]
            for i in 0..<3 {
                let rr = radii[i] * s
                let center = CGPoint(x: 233 * s, y: 224 * s)
                ctx.stroke(Path(ellipseIn: CGRect(x: center.x - rr, y: center.y - rr, width: rr * 2, height: rr * 2)),
                           with: .color(.white.opacity(0.12)), lineWidth: 18 * s)
                var arc = Path()
                arc.addArc(center: center, radius: rr, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fracs[i]), clockwise: false)
                ctx.stroke(arc, with: .color(cols[i]), style: StrokeStyle(lineWidth: 18 * s, lineCap: .round))
            }
            drawCompCircle(&ctx, cx: 128 * s, cy: 356 * s, r: 36 * s, compId: slots[0], mono: nil, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 233 * s, cy: 372 * s, r: 36 * s, compId: slots[1], mono: nil, glass: false, thumb: isThumb)
            drawCompCircle(&ctx, cx: 338 * s, cy: 356 * s, r: 36 * s, compId: slots[2], mono: nil, glass: false, thumb: isThumb)

        case 12: // ROAD WIRE 实时所在路网极简待机
            let majLines: [(CGPoint, CGPoint)] = [
                (CGPoint(x: 56 * s, y: 268 * s), CGPoint(x: 410 * s, y: 212 * s)),
                (CGPoint(x: 188 * s, y: 52 * s), CGPoint(x: 262 * s, y: 416 * s)),
                (CGPoint(x: 84 * s, y: 152 * s), CGPoint(x: 392 * s, y: 344 * s))
            ]
            let minLines: [(CGPoint, CGPoint)] = [
                (CGPoint(x: 72 * s, y: 198 * s), CGPoint(x: 388 * s, y: 148 * s)),
                (CGPoint(x: 78 * s, y: 330 * s), CGPoint(x: 396 * s, y: 282 * s)),
                (CGPoint(x: 126 * s, y: 76 * s), CGPoint(x: 196 * s, y: 404 * s)),
                (CGPoint(x: 258 * s, y: 66 * s), CGPoint(x: 326 * s, y: 394 * s))
            ]
            for (a, b) in minLines {
                var p = Path(); p.move(to: a); p.addLine(to: b)
                ctx.stroke(p, with: .color(.white.opacity(0.24)), lineWidth: 2.2 * s)
            }
            for (a, b) in majLines {
                var p = Path(); p.move(to: a); p.addLine(to: b)
                ctx.stroke(p, with: .color(.white.opacity(0.48)), lineWidth: 3.6 * s)
            }
            ctx.stroke(Path(ellipseIn: CGRect(x: 195 * s, y: 212 * s, width: 76 * s, height: 76 * s)),
                       with: .color(.white.opacity(0.22)), lineWidth: 1.4 * s)
            ctx.fill(Path(ellipseIn: CGRect(x: 226 * s, y: 243 * s, width: 14 * s, height: 14 * s)), with: .color(.white))
            if !isThumb {
                drawText(&ctx, "TUE DEC 29", at: CGPoint(x: 233 * s, y: 72 * s), size: 15 * s, weight: .semibold, color: Color(white: 0.72))
            }
            drawText(&ctx, "10:09", at: CGPoint(x: 233 * s, y: 134 * s), size: 84 * s, weight: .heavy, color: .white)
            if (config.variant & 1) != 0 {
                drawCompPill(&ctx, cx: 158 * s, cy: 361 * s, w: 128 * s, h: 34 * s, compId: slots[0], color: .white, s: s, thumb: isThumb)
                drawCompPill(&ctx, cx: 308 * s, cy: 361 * s, w: 128 * s, h: 34 * s, compId: slots[1], color: pal.pri, s: s, thumb: isThumb)
            } else if !isThumb {
                drawText(&ctx, "LIVE ROAD · BAT 88%", at: CGPoint(x: 233 * s, y: 386 * s), size: 14 * s, weight: .semibold, color: Color(white: 0.65))
            }

        default: break
        }

        // 可点击槽位虚线高亮（仅主预览）
        if showSlotHints && !isThumb {
            for slot in meta.slots {
                let p: Path
                if slot.isCircle {
                    let r = slot.w * 0.5 + 4
                    p = Path(ellipseIn: CGRect(x: (slot.cx - r) * s, y: (slot.cy - r) * s, width: r * 2 * s, height: r * 2 * s))
                } else {
                    p = Path(roundedRect: CGRect(x: (slot.cx - slot.w * 0.5 - 3) * s, y: (slot.cy - slot.h * 0.5 - 3) * s,
                                                 width: (slot.w + 6) * s, height: (slot.h + 6) * s), cornerRadius: 14 * s)
                }
                ctx.stroke(p, with: .color(Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.88)),
                           style: StrokeStyle(lineWidth: 3.5 * s, dash: [7 * s, 5 * s]))
            }
        }
    }

    private func drawText(_ ctx: inout GraphicsContext, _ str: String, at pt: CGPoint, size: CGFloat, weight: Font.Weight, color: Color) {
        let txt = Text(str).font(.system(size: max(6, size), weight: weight, design: .rounded)).foregroundColor(color)
        ctx.draw(txt, at: pt, anchor: .center)
    }

    private func drawCompCircle(_ ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat, compId: Int, mono: Color?, glass: Bool, thumb: Bool) {
        guard compId != 12, let opt = WatchfaceStore.complications.first(where: { $0.id == compId }) else { return }
        let col = mono ?? opt.color
        let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
        ctx.fill(Path(ellipseIn: rect), with: .color(Color(white: 0.08).opacity(glass ? 0.75 : 0.95)))
        ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.14)), lineWidth: max(1, r * 0.1))
        if compId == 14 {
            if !thumb {
                drawText(&ctx, "周二", at: CGPoint(x: cx, y: cy - r * 0.34), size: r * 0.32, weight: .bold, color: mono ?? Color(red: 1.0, green: 0.27, blue: 0.23))
                drawText(&ctx, "29", at: CGPoint(x: cx, y: cy + r * 0.20), size: r * 0.56, weight: .heavy, color: .white)
            }
            return
        }
        var arc = Path()
        arc.addArc(center: CGPoint(x: cx, y: cy), radius: r - max(1, r * 0.08),
                   startAngle: .degrees(135), endAngle: .degrees(135 + 270 * opt.frac), clockwise: false)
        ctx.stroke(arc, with: .color(col), style: StrokeStyle(lineWidth: max(1.5, r * 0.11), lineCap: .round))
        if !thumb {
            drawText(&ctx, opt.short, at: CGPoint(x: cx, y: cy - r * 0.34), size: r * 0.28, weight: .bold, color: col)
            drawText(&ctx, opt.sampleVal, at: CGPoint(x: cx, y: cy + r * 0.08), size: r * 0.42, weight: .heavy, color: .white)
        }
    }

    private func drawCornerArc(_ ctx: inout GraphicsContext, quad: Int, compId: Int, mono: Color?, s: CGFloat, thumb: Bool) {
        guard compId != 12, let opt = WatchfaceStore.complications.first(where: { $0.id == compId }) else { return }
        let col = mono ?? opt.color
        let a0s: [Double] = [210, 305, 105, 15]
        let a1s: [Double] = [250, 345, 145, 55]
        let lbDegs: [Double] = [196, 292, 160, 68]
        let C = CGPoint(x: 233 * s, y: 233 * s)
        let rArc: CGFloat = 212.5 * s
        var bar = Path()
        bar.addArc(center: C, radius: rArc, startAngle: .degrees(a0s[quad]), endAngle: .degrees(a1s[quad]), clockwise: false)
        ctx.stroke(bar, with: .color(col), style: StrokeStyle(lineWidth: 20 * s, lineCap: .round))
        if !thumb {
            let midRad = ((a0s[quad] + a1s[quad]) * 0.5) * .pi / 180.0
            let lbRad = lbDegs[quad] * .pi / 180.0
            drawText(&ctx, opt.short, at: CGPoint(x: C.x + CGFloat(cos(lbRad)) * rArc, y: C.y + CGFloat(sin(lbRad)) * rArc),
                     size: 13 * s, weight: .bold, color: col)
            drawText(&ctx, opt.sampleVal, at: CGPoint(x: C.x + CGFloat(cos(midRad)) * rArc, y: C.y + CGFloat(sin(midRad)) * rArc),
                     size: 15 * s, weight: .heavy, color: .black)
        }
    }

    private func drawCompPill(_ ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat, compId: Int, color: Color, s: CGFloat, thumb: Bool) {
        guard compId != 12, let opt = WatchfaceStore.complications.first(where: { $0.id == compId }) else { return }
        let rect = CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)
        ctx.fill(Path(roundedRect: rect, cornerRadius: h * 0.5), with: .color(Color(white: 0.08).opacity(0.84)))
        ctx.stroke(Path(roundedRect: rect, cornerRadius: h * 0.5), with: .color(.white.opacity(0.15)), lineWidth: 1.5 * s)
        if !thumb {
            if compId == 8 {
                let hs: [CGFloat] = [8, 14, 10, 16]
                for (i, bh) in hs.enumerated() {
                    let br = CGRect(x: cx - 38 * s + CGFloat(i) * 6 * s, y: cy + (8 - bh) * s, width: 3.5 * s, height: bh * s)
                    ctx.fill(Path(roundedRect: br, cornerRadius: 1.5 * s), with: .color(color))
                }
                drawText(&ctx, "PLAY", at: CGPoint(x: cx + 16 * s, y: cy), size: 13 * s, weight: .bold, color: .white)
            } else if compId == 14 {
                drawText(&ctx, "周二", at: CGPoint(x: cx - 18 * s, y: cy), size: 13 * s, weight: .bold, color: Color(red: 1.0, green: 0.27, blue: 0.23))
                drawText(&ctx, "29", at: CGPoint(x: cx + 18 * s, y: cy), size: 15 * s, weight: .heavy, color: .white)
            } else {
                drawText(&ctx, "\(opt.short) \(opt.sampleVal)", at: CGPoint(x: cx, y: cy), size: 13 * s, weight: .bold, color: color)
            }
        }
    }

    private func drawHands(_ ctx: inout GraphicsContext, c: CGPoint, r: CGFloat, secColor: Color, s: CGFloat) {
        let hAng = (10.0 + 9.0 / 60.0) * 30.0 * .pi / 180.0 - .pi / 2
        let mAng = 9.0 * 6.0 * .pi / 180.0 - .pi / 2
        let sAng = 22.0 * 6.0 * .pi / 180.0 - .pi / 2
        let ch = CGFloat(cos(hAng)), sh = CGFloat(sin(hAng))
        let cm = CGFloat(cos(mAng)), sm = CGFloat(sin(mAng))
        let cs = CGFloat(cos(sAng)), ss = CGFloat(sin(sAng))
        var hp = Path(); hp.move(to: c); hp.addLine(to: CGPoint(x: c.x + ch * r * 0.56, y: c.y + sh * r * 0.56))
        ctx.stroke(hp, with: .color(.white), style: StrokeStyle(lineWidth: 9 * s, lineCap: .round))
        var mp = Path(); mp.move(to: c); mp.addLine(to: CGPoint(x: c.x + cm * r * 0.84, y: c.y + sm * r * 0.84))
        ctx.stroke(mp, with: .color(.white), style: StrokeStyle(lineWidth: 6 * s, lineCap: .round))
        var sp = Path(); sp.move(to: CGPoint(x: c.x - cs * 24 * s, y: c.y - ss * 24 * s))
        sp.addLine(to: CGPoint(x: c.x + cs * r * 0.94, y: c.y + ss * r * 0.94))
        ctx.stroke(sp, with: .color(secColor), style: StrokeStyle(lineWidth: 3 * s, lineCap: .round))
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7 * s, y: c.y - 7 * s, width: 14 * s, height: 14 * s)), with: .color(secColor))
    }
}

// MARK: - iOS 圆屏设置 Tab 0「表盘工坊」完整交互界面（方案 A）

struct WatchfaceStudioView: View {
    @ObservedObject var store = WatchfaceStore.shared
    @ObservedObject var bg = BackgroundBridge.shared
    @ObservedObject var settings = Settings.shared
    @State private var showSlotHints = true
    @State private var editingSlot: WatchfaceSlotSpec? = nil

    var onJumpWallpaper: () -> Void

    private var meta: WatchfaceMeta { store.currentMeta }
    private var cfg: WatchfaceFaceConfig { store.currentConfig }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. 顶部实时圆屏预览舞台
            VStack(spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(meta.name)
                                .font(.headline)
                                .foregroundColor(AppTheme.text)
                            Text(meta.badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(AppTheme.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AppTheme.accentSoft))
                        }
                        Text("点圆屏上发光槽位或下方列表即改插件")
                            .font(.caption2)
                            .foregroundColor(AppTheme.sub)
                    }
                    Spacer()
                    Button {
                        showSlotHints.toggle()
                    } label: {
                        Text(showSlotHints ? "槽位高亮:开" : "槽位高亮:关")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(AppTheme.text)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(AppTheme.sunken))
                    }
                    .buttonStyle(.plain)
                }

                // 哑光铝壳 1:1 实时预览圆屏
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color(white: 0.72), Color(white: 0.42), Color(white: 0.62)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                        .frame(width: 202, height: 202)
                        .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
                    WatchfaceDialPreview(
                        faceIdx: store.activeFace,
                        config: cfg,
                        stageHero: store.stageHero,
                        stageVig: store.stageVig,
                        wallpaper: bg.previewImage,
                        dynBgOn: settings.dynBgOn,
                        dynBgStyle: settings.dynBgStyle,
                        size: 188,
                        showSlotHints: showSlotHints
                    ) { slotId in
                        if let spec = meta.slots.first(where: { $0.id == slotId }) {
                            editingSlot = spec
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 6) {
                    Circle().fill(AppTheme.green).frame(width: 6, height: 6)
                    Text(store.syncStatus)
                        .font(.caption2)
                        .foregroundColor(AppTheme.sub)
                    Text("·").foregroundColor(AppTheme.sub)
                    Text("圆屏长按 0.5s 也可原地切")
                        .font(.caption2)
                        .foregroundColor(AppTheme.sub)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AppTheme.sunken.opacity(0.55)))

            // 2. 13 款暗色 OLED 表盘横滑条
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("13 款暗色 OLED 表盘")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.text)
                    Spacer()
                    Text("\(store.activeFace + 1) / \(WatchfaceStore.faceCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(AppTheme.sub)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(WatchfaceStore.metas) { item in
                            let selected = item.id == store.activeFace
                            Button {
                                store.activeFace = item.id
                            } label: {
                                VStack(spacing: 5) {
                                    WatchfaceDialPreview(
                                        faceIdx: item.id,
                                        config: store.configs[item.id],
                                        stageHero: store.stageHero,
                                        stageVig: store.stageVig,
                                        wallpaper: bg.previewImage,
                                        dynBgOn: settings.dynBgOn,
                                        dynBgStyle: settings.dynBgStyle,
                                        size: 54
                                    )
                                    .overlay(
                                        Circle().stroke(selected ? AppTheme.accent : AppTheme.stroke.opacity(0.45),
                                                        lineWidth: selected ? 2.5 : 1)
                                    )
                                    Text(item.name)
                                        .font(.caption2.weight(selected ? .semibold : .regular))
                                        .foregroundColor(selected ? AppTheme.accent : AppTheme.text)
                                        .lineLimit(1)
                                        .frame(width: 66)
                                }
                                .padding(.vertical, 5)
                                .padding(.horizontal, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(selected ? AppTheme.accentSoft : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text(meta.note)
                    .font(.caption2)
                    .foregroundColor(AppTheme.sub)
            }

            // 3. 方案 A 专属：表盘 ①「动效与壁纸」底图与中央主角控制卡
            if store.activeFace == 0 {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("底图与中央舞台（表盘 ① 专属）")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.text)
                        Spacer()
                        Button(action: onJumpWallpaper) {
                            Text("管理壁纸 ›")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(AppTheme.accent)
                        }
                        .buttonStyle(.plain)
                    }

                    // 当前底图状态提示
                    HStack(spacing: 8) {
                        Image(systemName: bg.hasImage ? "photo.fill" : (settings.dynBgOn && settings.dynBgStyle > 0 ? "sparkles" : "moon.fill"))
                            .foregroundColor(AppTheme.accent)
                            .font(.subheadline)
                        Text(bg.hasImage
                             ? "当前底图：自定义相册壁纸（已覆盖动态背景）"
                             : (settings.dynBgOn && settings.dynBgStyle > 0
                                ? "当前底图：动态背景 · \(Settings.dynBgNames[min(settings.dynBgStyle, Settings.dynBgNames.count - 1)])"
                                : "当前底图：纯黑 AMOLED（点右侧可上传壁纸或开动态背景）"))
                            .font(.caption)
                            .foregroundColor(AppTheme.text)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.sunken))

                    // 文字可读暗角保护（有壁纸或动态背景时显示）
                    if bg.hasImage || (settings.dynBgOn && settings.dynBgStyle > 0) {
                        HStack {
                            Text("文字可读暗角")
                                .font(.caption.weight(.medium))
                                .foregroundColor(AppTheme.text)
                            Spacer()
                            Picker("文字可读暗角", selection: $store.stageVig) {
                                ForEach(0..<4, id: \.self) { i in
                                    Text(WatchfaceStore.vignetteNames[i]).tag(i)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 184)
                        }
                    }

                    // 中央主体选择（含「纯壁纸无动画」！）
                    Text("中央主体")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(AppTheme.sub)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(WatchfaceStore.heroOptions, id: \.id) { opt in
                            let on = store.stageHero == opt.id
                            Button {
                                store.stageHero = opt.id
                            } label: {
                                Text(opt.name)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(on ? .white : AppTheme.text)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .padding(.horizontal, 4)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(on ? AppTheme.accent : AppTheme.sunken))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if store.stageHero == 4 || store.stageHero == 5 {
                        DeviceCenterSpriteCard(embedded: true)
                            .padding(.top, 2)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.sunken.opacity(0.45)))
            }

            // 3B. 表盘 ⑬「实时路网」当前街区线稿同步状态卡
            if store.activeFace == 12 {
                StandbyRoadStatusCard()
            }

            // 4. 暗夜配色与专属变体
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("暗夜主题色")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.text)
                    Spacer()
                    Text(WatchfaceStore.palettes[min(max(cfg.pal, 0), 4)].name)
                        .font(.caption)
                        .foregroundColor(AppTheme.sub)
                }
                HStack(spacing: 14) {
                    ForEach(WatchfaceStore.palettes) { p in
                        let sel = cfg.pal == p.id
                        Button {
                            store.setPalette(p.id)
                        } label: {
                            Circle()
                                .fill(p.pri)
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle().stroke(AppTheme.card, lineWidth: sel ? 2.5 : 0)
                                )
                                .overlay(
                                    Circle().stroke(sel ? AppTheme.accent : AppTheme.stroke.opacity(0.4), lineWidth: sel ? 2 : 1)
                                        .padding(-3)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }

                if meta.variantCount > 1 {
                    Divider().opacity(0.35)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(meta.specialTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(AppTheme.text)
                            Text(meta.specialDesc)
                                .font(.caption2)
                                .foregroundColor(AppTheme.sub)
                        }
                        Spacer()
                        Button {
                            store.cycleVariant()
                        } label: {
                            Text("切换样式")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.accent))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.sunken.opacity(0.45)))

            // 5. 动态复杂功能槽位列表（只列出当前表盘真实拥有的槽位）
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("复杂功能槽位（\(meta.slots.count) 个）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.text)
                    Spacer()
                    Button("三环: \(store.activitySourceLabel)") {
                        store.pushTodayStats(promptHealthIfNeeded: true)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(Color(red: 0.98, green: 0.24, blue: 0.36))
                    .buttonStyle(.plain)
                    Button(store.calendarAuthorized ? "日程: \(store.calendarSummary)" : "授权同步日历") {
                        store.pushCalendar(promptIfNeeded: true, force: true)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(store.calendarAuthorized ? AppTheme.sub : AppTheme.accent)
                    .lineLimit(1)
                    .frame(maxWidth: 140, alignment: .trailing)
                    .buttonStyle(.plain)
                    Button("恢复默认") {
                        store.resetCurrentFace()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(AppTheme.accent)
                    .buttonStyle(.plain)
                }

                VStack(spacing: 0) {
                    ForEach(Array(meta.slots.enumerated()), id: \.element.id) { idx, spec in
                        Button {
                            editingSlot = spec
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(slotDotColor(spec))
                                    .frame(width: 9, height: 9)
                                Text(spec.label)
                                    .font(.subheadline)
                                    .foregroundColor(AppTheme.text)
                                Spacer()
                                Text(slotDisplayName(spec))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(AppTheme.accent)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(AppTheme.sub)
                            }
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if idx < meta.slots.count - 1 {
                            Divider().opacity(0.35)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.sunken.opacity(0.45)))
            }
        }
        .sheet(item: $editingSlot) { spec in
            slotPickerSheet(for: spec)
        }
    }

    private func slotDisplayName(_ spec: WatchfaceSlotSpec) -> String {
        let val = spec.id < cfg.slots.count ? cfg.slots[spec.id] : 12
        if spec.isWideMid {
            return WatchfaceStore.wideMidOptions.first(where: { $0.id == val })?.name ?? "趋势图"
        }
        return WatchfaceStore.complications.first(where: { $0.id == val })?.name ?? "隐藏留空"
    }

    private func slotDotColor(_ spec: WatchfaceSlotSpec) -> Color {
        let val = spec.id < cfg.slots.count ? cfg.slots[spec.id] : 12
        if spec.isWideMid {
            return WatchfaceStore.wideMidOptions.first(where: { $0.id == val })?.color ?? AppTheme.accent
        }
        return WatchfaceStore.complications.first(where: { $0.id == val })?.color ?? .gray
    }

    private func slotPickerSheet(for spec: WatchfaceSlotSpec) -> some View {
        let curVal = spec.id < cfg.slots.count ? cfg.slots[spec.id] : 12
        return NavigationView {
            List {
                if spec.isWideMid {
                    ForEach(WatchfaceStore.wideMidOptions, id: \.id) { opt in
                        Button {
                            store.setSlot(spec.id, value: opt.id)
                            editingSlot = nil
                        } label: {
                            HStack(spacing: 12) {
                                Circle().fill(opt.color).frame(width: 11, height: 11)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(opt.name).foregroundColor(AppTheme.text).font(.body.weight(.medium))
                                    Text(opt.sub).foregroundColor(AppTheme.sub).font(.caption)
                                }
                                Spacer()
                                if curVal == opt.id {
                                    Image(systemName: "checkmark").foregroundColor(AppTheme.accent).font(.body.weight(.semibold))
                                }
                            }
                        }
                    }
                } else {
                    ForEach(WatchfaceStore.complications) { opt in
                        Button {
                            store.setSlot(spec.id, value: opt.id)
                            editingSlot = nil
                        } label: {
                            HStack(spacing: 12) {
                                Circle().fill(opt.color).frame(width: 11, height: 11)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(opt.name).foregroundColor(AppTheme.text).font(.body.weight(.medium))
                                    Text(opt.id == 12 ? "不显示该槽位" : "\(opt.short) · \(opt.sampleVal) \(opt.sampleSub)")
                                        .foregroundColor(AppTheme.sub).font(.caption)
                                }
                                Spacer()
                                if curVal == opt.id {
                                    Image(systemName: "checkmark").foregroundColor(AppTheme.accent).font(.body.weight(.semibold))
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("自定义 · \(spec.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { editingSlot = nil }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}


// MARK: - 表盘 ⑬「实时所在路网」SWF1 线稿生成器（120×120 2-bit zlib，Bulk Type 1，国内外免 Key 通用）

final class StandbyRoadWireframePusher: ObservableObject {
    static let shared = StandbyRoadWireframePusher()

    @Published var status: String = "切换至「实时路网」表盘后自动同步当前位置街区"
    @Published var busy: Bool = false

    private var lastCoord: CLLocationCoordinate2D?
    private var lastPushAt = Date.distantPast
    private var seq = 1
    private var snapshotter: MKMapSnapshotter?

    private init() {}

    /// 满足条件时自动抓取当前定位周边 960m 路网线稿并推送至圆屏（不干扰导航中底图）
    func pushIfNeeded(force: Bool = false) {
        DispatchQueue.main.async {
            guard WatchfaceStore.shared.activeFace == 12 else { return }
            guard BleLink.shared.isReady else {
                self.status = "等待圆屏连接后同步实时路网"
                return
            }
            guard !NaviBridge.shared.navigating && !WebMotorSession.shared.running else { return }
            guard !self.busy else { return }
            guard let loc = LocationService.shared.location ?? NaviBridge.shared.lastLocation else {
                self.status = "正在获取当前定位…"
                LocationService.shared.start()
                return
            }
            let c = loc.coordinate
            if !force, let prev = self.lastCoord {
                let d = NaviBridge.distM(prev.latitude, prev.longitude, c.latitude, c.longitude)
                if d < 250, Date().timeIntervalSince(self.lastPushAt) < 180 { return }
            }
            self.captureAndSend(coord: c)
        }
    }

    private func captureAndSend(coord: CLLocationCoordinate2D) {
        busy = true
        status = "正在生成周边极简路网线稿…"
        snapshotter?.cancel()

        let opts = MKMapSnapshotter.Options()
        opts.region = MKCoordinateRegion(center: coord, latitudinalMeters: 960, longitudinalMeters: 960)
        opts.size = CGSize(width: 240, height: 240)
        opts.scale = 1.0
        opts.mapType = .mutedStandard
        opts.showsBuildings = false
        opts.pointOfInterestFilter = .excludingAll
        opts.traitCollection = UITraitCollection(userInterfaceStyle: .light)

        let snap = MKMapSnapshotter(options: opts)
        snapshotter = snap
        snap.start(with: DispatchQueue.global(qos: .utility)) { [weak self] result, error in
            guard let self else { return }
            guard let cg = result?.image.cgImage else {
                DispatchQueue.main.async {
                    self.busy = false
                    self.status = "路网抓取失败：\(error?.localizedDescription ?? "请稍后重试")"
                }
                return
            }
            guard let packet = Self.encodeSWF1(cgImage: cg) else {
                DispatchQueue.main.async {
                    self.busy = false
                    self.status = "路网编码失败"
                }
                return
            }
            DispatchQueue.main.async {
                self.busy = false
                guard BleLink.shared.isReady,
                      !NaviBridge.shared.navigating,
                      !WebMotorSession.shared.running else { return }
                let id = self.seq & 0xFF
                self.seq = (self.seq + 1) & 0xFF
                if BleLink.shared.sendBulk(type: 1, id: id, data: packet, prio: 4) {
                    self.lastCoord = coord
                    self.lastPushAt = Date()
                    self.status = "已同步当前街区路网（\(packet.count) B · 120×120）"
                } else {
                    self.status = "圆屏通道忙碌，稍后重试"
                }
            }
        }
    }

    /// 240×240 Apple mutedStandard 快照 → 120×120 2-bit 分级道路线稿 → zlib + 'S''W''F''1' 12B 头
    private static func encodeSWF1(cgImage: CGImage) -> Data? {
        let srcW = 240, srcH = 240
        var rgba = [UInt8](repeating: 0, count: srcW * srcH * 4)
        let ok: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                    data: base, width: srcW, height: srcH, bitsPerComponent: 8,
                    bytesPerRow: srcW * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
            return true
        }
        guard ok else { return nil }

        // 统计众数背景色，鲁棒区分道路与街区（国内/海外通用）
        var lumHist = [Int](repeating: 0, count: 64)
        for i in stride(from: 0, to: srcW * srcH, by: 4) {
            let p = i * 4
            let r = Int(rgba[p]), g = Int(rgba[p + 1]), b = Int(rgba[p + 2])
            let l = (r * 77 + g * 150 + b * 29) >> 10
            lumHist[min(63, max(0, l))] += 1
        }
        let bgBin = lumHist.indices.max(by: { lumHist[$0] < lumHist[$1] }) ?? 58
        let bgLum = bgBin * 4 + 2

        let dstW = 120, dstH = 120
        var grid = [UInt8](repeating: 0, count: dstW * dstH)
        for dy in 0..<dstH {
            for dx in 0..<dstW {
                var bestTier: UInt8 = 0
                for oy in 0..<2 {
                    let sy = dy * 2 + oy
                    for ox in 0..<2 {
                        let sx = dx * 2 + ox
                        let p = (sy * srcW + sx) * 4
                        let r = Int(rgba[p]), g = Int(rgba[p + 1]), b = Int(rgba[p + 2])
                        let lum = (r * 77 + g * 150 + b * 29) >> 8
                        let maxC = max(r, max(g, b)), minC = min(r, min(g, b))
                        let sat = maxC - minC
                        // 排除水系（偏蓝）与绿地（偏绿）
                        if b > r + 10 && b > g + 4 { continue }
                        if g > r + 6 && g > b + 6 { continue }
                        var tier: UInt8 = 0
                        if r >= 232 && g >= 168 && b <= 165 && (r - b) >= 42 {
                            tier = 3 // 高速 / 快速路（暖橙黄）
                        } else if r >= 248 && g >= 248 && b >= 248 {
                            tier = 2 // 城市主次干道（纯白）
                        } else if sat <= 12 && lum >= bgLum + 9 {
                            tier = 1 // 支路 / 街巷（浅亮灰）
                        }
                        if tier > bestTier { bestTier = tier }
                    }
                }
                grid[dy * dstW + dx] = bestTier
            }
        }

        // 打包为 2-bit/px（每字节 4 像素，低位在前，严格对齐固件 wfDrawRoadWireframeFace）
        let packedLen = (dstW * dstH + 3) / 4
        var packed = [UInt8](repeating: 0, count: packedLen)
        for i in 0..<(dstW * dstH) {
            packed[i >> 2] |= (grid[i] & 3) << ((i & 3) * 2)
        }
        let z = BadgePacket.zlibForFirmware(packed)
        var out = Data([
            UInt8(ascii: "S"), UInt8(ascii: "W"), UInt8(ascii: "F"), UInt8(ascii: "1"),
            UInt8(dstW & 0xFF), UInt8((dstW >> 8) & 0xFF),
            UInt8(dstH & 0xFF), UInt8((dstH >> 8) & 0xFF),
            0, 0, // hdg = 0 (North-up)
            1, 0  // flags = 1 (zlib)
        ])
        out.append(z)
        return out
    }
}

private struct StandbyRoadStatusCard: View {
    @ObservedObject private var pusher = StandbyRoadWireframePusher.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "map.fill")
                .font(.subheadline)
                .foregroundColor(AppTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("当前所在街区线稿")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(AppTheme.text)
                Text(pusher.status)
                    .font(.caption2)
                    .foregroundColor(AppTheme.sub)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button {
                pusher.pushIfNeeded(force: true)
            } label: {
                if pusher.busy {
                    ProgressView().scaleEffect(0.8)
                        .frame(width: 64, height: 28)
                } else {
                    Text("立即刷新")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(AppTheme.accent))
                }
            }
            .buttonStyle(.plain)
            .disabled(pusher.busy)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.sunken.opacity(0.45)))
    }
}
