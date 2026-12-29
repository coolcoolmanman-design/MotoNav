import Foundation
import UIKit
import MediaPlayer

/// 0.16.2.251 / musicA.237：音乐主题 2「封面流 Cover Flow」的 3 张高清真封面预下发。
/// 升级为 CFQ v2：每张 128×128 JPEG（约 3~5 KB/张，整包 ~12 KB，比旧版 64² RGB565 清晰 4 倍且更小更快）。
///
///   slot 0 = 上一首 / 历史        slot 1 = 当前封        slot 2 = 下一首候选 / 其它专辑
/// bulk type 12：'C''F''Q' ver=2 count + count×{ slot(u8), len(u16 LE), jpeg(128×128) }
/// 只在切歌 / 首次进入音乐页 / 重连时发，不在滑动时实时取。
final class CoverQueueBridge {
    static let shared = CoverQueueBridge()
    static let px = 128
    static let bulkType = 12

    private struct Entry {
        let key: String
        let jpeg: Data
        let square: UIImage
    }
    private var history: [Entry] = []
    private var cachedLibrary: [UIImage]?
    private var lastPacket: Data?
    private var seq = 0
    private let maxHistory = 4

    /// 每次拿到当前封面都调用（含去重早退路径）：内部按 key 去重，不反复发包。
    func accept(image: UIImage, key: String) {
        guard let sq = CoverBridge.squareImage(image, side: Self.px),
              let jpg = Self.encodeJpeg(sq) else { return }
        if history.last?.key == key {
            history[history.count - 1] = Entry(key: key, jpeg: jpg, square: sq)
            if lastPacket != nil { return }           // 同一首且已发过：只更新像素
        } else {
            if let i = history.firstIndex(where: { $0.key == key }) { history.remove(at: i) }
            history.append(Entry(key: key, jpeg: jpg, square: sq))
            if history.count > maxHistory { history.removeFirst() }
        }
        send()
    }

    /// BLE 重连 / 用户切到主题 2（封面流）时补发；没有缓存包但有历史就现编一份。
    func resend() {
        guard BleLink.shared.isReady else { return }
        if let pkt = lastPacket { sendPacket(pkt) }
        else { send() }
    }

    private func send() {
        guard let cur = history.last else { return }
        let prev = history.count >= 2 ? history[history.count - 2] : nil
        let older = history.count >= 3 ? history[history.count - 3] : nil
        let libs = libraryArts()
        func pick(_ entry: Entry?, _ libIndex: Int, _ seed: Int) -> Data {
            if let e = entry { return e.jpeg }
            if libIndex < libs.count,
               let sq = CoverBridge.squareImage(libs[libIndex], side: Self.px),
               let j = Self.encodeJpeg(sq) {
                return j
            }
            // 一首歌都没播过 / 本地曲库没封面：两个明显不同的变体，别让三张卡同图
            return Self.variantJpeg(cur.square, seed: seed) ?? cur.jpeg
        }
        let entries: [(Int, Data)] = [
            (0, pick(prev, 0, 0)),
            (1, cur.jpeg),
            (2, pick(older, 1, 2))
        ]
        var d = Data([UInt8(ascii: "C"), UInt8(ascii: "F"), UInt8(ascii: "Q"), 2,
                      UInt8(entries.count)])
        for (slot, jpg) in entries {
            guard jpg.count <= Int(UInt16.max) else { continue }
            let n = UInt16(jpg.count)
            d.append(UInt8(slot))
            d.append(UInt8(n & 0xFF))
            d.append(UInt8(n >> 8))
            d.append(jpg)
        }
        lastPacket = d                       // 先缓存，连接没就绪也能靠 resend 补发
        guard BleLink.shared.isReady else { return }
        sendPacket(d)
    }

    private func sendPacket(_ data: Data) {
        BleLink.shared.sendBulk(type: Self.bulkType, id: seq & 0xFF, data: data)
        seq = (seq + 1) & 0xFF
    }

    private static func encodeJpeg(_ img: UIImage) -> Data? {
        if let d = img.jpegData(compressionQuality: 0.78), d.count <= 9_500 { return d }
        return img.jpegData(compressionQuality: 0.64)
    }

    /// 本地资料库取两张不同专辑的真封面（离线、只查一次并缓存）。
    private func libraryArts() -> [UIImage] {
        if let c = cachedLibrary { return c }
        var out: [UIImage] = []
        if MPMediaLibrary.authorizationStatus() == .authorized {
            let size = CGSize(width: 240, height: 240)
            var seen = Set<String>()
            for coll in (MPMediaQuery.albums().collections ?? []).prefix(80) {
                let album = coll.representativeItem?.albumTitle ?? "\(coll.persistentID)"
                if seen.contains(album) { continue }
                if let im = coll.representativeItem?.artwork?.image(at: size) {
                    seen.insert(album)
                    out.append(im)
                    if out.count >= 2 { break }
                }
            }
            if out.count < 2 {
                for item in (MPMediaQuery.songs().items ?? []).prefix(240) {
                    let album = item.albumTitle ?? "\(item.albumPersistentID)"
                    if seen.contains(album) { continue }
                    if let im = item.artwork?.image(at: size) {
                        seen.insert(album)
                        out.append(im)
                        if out.count >= 2 { break }
                    }
                }
            }
        }
        cachedLibrary = out
        return out
    }

    /// 两个明显不同的变体（镜像方向 + 冷青 / 暖紫叠加），避免三张卡同图。
    private static func variantJpeg(_ square: UIImage, seed: Int) -> Data? {
        let side = CGFloat(px)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            let cg = ctx.cgContext
            cg.saveGState()
            if seed == 0 {
                cg.translateBy(x: side, y: 0)
                cg.scaleBy(x: -1, y: 1)
            } else {
                cg.translateBy(x: 0, y: side)
                cg.scaleBy(x: 1, y: -1)
            }
            square.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            cg.restoreGState()
            let tint = seed == 0
                ? UIColor(red: 0.08, green: 0.62, blue: 0.84, alpha: 0.36)
                : UIColor(red: 0.72, green: 0.24, blue: 0.68, alpha: 0.36)
            tint.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        return encodeJpeg(img)
    }
}
