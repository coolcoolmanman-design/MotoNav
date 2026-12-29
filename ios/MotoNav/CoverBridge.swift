import Foundation
import UIKit
import MediaPlayer

/// 专辑封面推送到圆屏（bulk type 5，CVR v2 原生 240×240 JPEG）。
/// 0.16.2.254 精确原图优先级：
///   1. Apple Music 实时 nowPlayingItem.artwork（HID/AMS 与 App 模式均直读，100% 与手机锁屏同图）
///   2. 本地资料库按「歌名 + 歌手 + 专辑名」精确匹配
///   3. 线上 iTunes 多区域（CN/US）20 候选严格打分（必须命中歌名 + 专辑名/歌手高权重，绝不瞎套无关封面）
final class CoverBridge {
    static let shared = CoverBridge()
    private let cache = NSCache<NSString, UIImage>()
    private var lastKey = ""
    private var lastCFNKey = ""            // 已发过 #CFN 的曲目，避免重连/补发时重复起滑
    private var lastPushedArt = false
    private var lastWasExactArt = false    // true = 来自系统 Apple Music 原图（不可被低优先级覆盖；若此前为网查图则允许原图晚到后立刻覆盖）
    private var lastPacket: Data?
    private var seq = 0
    private var fetchingKey: String?
    private var fetchGeneration = 0

    /// 归一化字符串：小写 + 去首尾空白 + 全角转半角，便于歌名/歌手/专辑精确比对
    static func norm(_ s: String) -> String {
        let folded = s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s
        return folded.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 去掉括号尾注（如 "(Live)" / "（feat. xxx）" / " - Single"）用于基础歌名比对
    private static func stripSuffix(_ s: String) -> String {
        var out = norm(s)
        for sep in [" (", "（", " [", "【", " - "] {
            if let r = out.range(of: sep) {
                let prefix = String(out[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty { out = prefix }
            }
        }
        return out
    }

    /// 每次歌曲文本变化时调用；title 为空表示没有播放会话，清掉封面。
    /// `title` / `artist` / `album` 必须是干净原文（不要带 AMS 截断的 "…" 显示后缀）。
    func update(title: String, artist: String, album: String = "", item: MPMediaItem?) {
        guard !title.isEmpty else {
            clearOnScreen()
            return
        }
        let key = title + "|" + artist + "|" + album
        // 封面流样式（样式 2）切歌触发滑动前导
        if key != lastCFNKey, Settings.shared.musicStyle == 2, BleLink.shared.isReady {
            BleLink.shared.send("#CFN")
            lastCFNKey = key
        }

        // 1) 最高优先级：Apple Music 当前播放项直接原图（100% 与手机一致，含流媒体在线曲目）
        if let exact = item?.artwork?.image(at: CGSize(width: 360, height: 360)) {
            cache.setObject(exact, forKey: key as NSString)
            let dedupe = key + "|exact"
            CoverQueueBridge.shared.accept(image: exact, key: key)
            if dedupe == lastKey, lastPushedArt, lastWasExactArt { return }
            lastKey = dedupe
            lastWasExactArt = true
            fetchingKey = nil
            fetchGeneration += 1
            push(exact, trackKey: key, exact: true)
            return
        }

        // 2) 本地资料库匹配（按 歌名+歌手+专辑 精准匹配）或内存缓存
        let local = cachedOrLocal(key: key, title: title, artist: artist, album: album)
        let dedupe = key + "|" + (local != nil ? "local" : "net")
        if let img = local {
            CoverQueueBridge.shared.accept(image: img, key: key)
            if dedupe == lastKey, lastPushedArt { return }
            lastKey = dedupe
            fetchingKey = nil
            fetchGeneration += 1
            push(img, trackKey: key, exact: false)
            return
        }

        // 3) 线上反查：每首歌只查一次，避免 AMS 定时心跳重复请求
        if dedupe == lastKey || fetchingKey == key { return }
        lastKey = dedupe
        lastWasExactArt = false
        startItunesFetch(title: title, artist: artist, album: album, key: key)
    }

    /// BLE 重连后重发上一张已编码封面（圆屏可能丢过 type 5）。
    func resendLast() {
        guard let packet = lastPacket, BleLink.shared.isReady else { return }
        send(packet)
    }

    func reset() {
        lastKey = ""; lastCFNKey = ""; lastPushedArt = false; lastWasExactArt = false; lastPacket = nil
        fetchingKey = nil; fetchGeneration += 1
    }

    private func clearOnScreen() {
        if lastKey == "clear", !lastPushedArt { return }
        lastKey = "clear"; lastCFNKey = ""; lastPushedArt = false; lastWasExactArt = false; lastPacket = nil
        fetchingKey = nil; fetchGeneration += 1
        send(CoverPacket.clear())
    }

    private func cachedOrLocal(key: String, title: String, artist: String, album: String) -> UIImage? {
        if let img = cache.object(forKey: key as NSString) { return img }
        return libraryArtwork(title: title, artist: artist, album: album)
    }

    /// 本地曲库匹配：优先「歌名 + 歌手 + 专辑」全中，避免同一首歌的精选集/Live 封面张冠李戴
    private func libraryArtwork(title: String, artist: String, album: String) -> UIImage? {
        guard MPMediaLibrary.authorizationStatus() == .authorized, !title.isEmpty else { return nil }
        let size = CGSize(width: 360, height: 360)
        func query(artist a: String?, album al: String?) -> UIImage? {
            let q = MPMediaQuery()
            q.addFilterPredicate(MPMediaPropertyPredicate(value: title, forProperty: MPMediaItemPropertyTitle))
            if let a, !a.isEmpty {
                q.addFilterPredicate(MPMediaPropertyPredicate(value: a, forProperty: MPMediaItemPropertyArtist))
            }
            if let al, !al.isEmpty {
                q.addFilterPredicate(MPMediaPropertyPredicate(value: al, forProperty: MPMediaItemPropertyAlbumTitle))
            }
            return q.items?.first(where: { $0.artwork != nil })?.artwork?.image(at: size)
        }
        if !artist.isEmpty, !album.isEmpty, let im = query(artist: artist, album: album) { return im }
        if !album.isEmpty, let im = query(artist: nil, album: album) { return im }
        if !artist.isEmpty, let im = query(artist: artist, album: nil) { return im }
        if album.isEmpty && artist.isEmpty { return query(artist: nil, album: nil) }
        return nil
    }

    private func startItunesFetch(title: String, artist: String, album: String, key: String) {
        fetchingKey = key
        fetchGeneration += 1
        let gen = fetchGeneration
        fetchArtwork(title: title, artist: artist, album: album) { [weak self] img in
            DispatchQueue.main.async {
                guard let self = self, self.fetchGeneration == gen, self.fetchingKey == key else { return }
                self.fetchingKey = nil
                if let img = img {
                    self.cache.setObject(img, forKey: key as NSString)
                    self.push(img, trackKey: key, exact: false)
                } else {
                    // 未找到可信匹配：清掉旧封面（不误套无关歌曲封面），后续原图到达仍可补发
                    self.lastPushedArt = false
                    self.lastPacket = nil
                    self.send(CoverPacket.clear())
                }
            }
        }
    }

    /// iTunes 多区严格打分搜索：优先国区（含中文/中国区设备）→ 美区兜底；强制校验歌名 + 专辑名高权重
    private func fetchArtwork(title: String, artist: String, album: String, done: @escaping (UIImage?) -> Void) {
        let hasCJK = (title + artist + album).unicodeScalars.contains {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }
        let isCNRegion = Locale.current.regionCode?.uppercased() == "CN"
        let countries = (hasCJK || isCNRegion) ? ["cn", "us"] : ["us", "cn"]

        let term1 = artist.isEmpty ? title : "\(title) \(artist)"
        let term2 = (!album.isEmpty && Self.norm(album) != Self.norm(title)) ? "\(title) \(album)" : nil

        searchStore(term: term1, country: countries[0], limit: 20) { [weak self] r1 in
            guard let self else { done(nil); return }
            let best1 = self.bestMatch(in: r1, title: title, artist: artist, album: album)
            // 若已命中专辑级高置信匹配（≥170）直接下载
            if let b1 = best1, b1.score >= 170 {
                self.downloadArt(urlStr: b1.artUrl, done: done)
                return
            }
            // 若有专辑名且首次未命中精确专辑，追加「歌名+专辑名」查询
            let nextStep: ((artUrl: String, score: Int)?) -> Void = { bestA in
                if let bA = bestA, bA.score >= 160 {
                    self.downloadArt(urlStr: bA.artUrl, done: done)
                    return
                }
                // 次选商店兜底（CN ↔ US）
                self.searchStore(term: term1, country: countries[1], limit: 15) { r2 in
                    let best2 = self.bestMatch(in: r2, title: title, artist: artist, album: album)
                    let winner = [bestA, best2].compactMap { $0 }.max(by: { $0.score < $1.score })
                    if let w = winner, w.score >= 80 {
                        self.downloadArt(urlStr: w.artUrl, done: done)
                    } else {
                        done(nil)
                    }
                }
            }
            if let t2 = term2 {
                self.searchStore(term: t2, country: countries[0], limit: 12) { rAlbum in
                    let bestAlbum = self.bestMatch(in: rAlbum, title: title, artist: artist, album: album)
                    let merged = [best1, bestAlbum].compactMap { $0 }.max(by: { $0.score < $1.score })
                    nextStep(merged)
                }
            } else {
                nextStep(best1)
            }
        }
    }

    private func searchStore(term: String, country: String, limit: Int, done: @escaping ([[String: Any]]) -> Void) {
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = comps.url else { done([]); return }
        download(url) { data in
            guard let data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let results = obj["results"] as? [[String: Any]] else { done([]); return }
            done(results)
        }
    }

    private func bestMatch(in results: [[String: Any]], title: String, artist: String, album: String) -> (artUrl: String, score: Int)? {
        let wantT = Self.norm(title), wantBaseT = Self.stripSuffix(title)
        let wantA = Self.norm(artist)
        let wantAl = Self.norm(album), wantBaseAl = Self.stripSuffix(album)
        let wantIsLive = wantT.contains("live") || wantT.contains("现场")
        let wantIsRemix = wantT.contains("remix") || wantT.contains("dj")

        var best: (artUrl: String, score: Int)?
        for r in results {
            guard let artUrl = r["artworkUrl100"] as? String, !artUrl.isEmpty else { continue }
            let t = Self.norm(r["trackName"] as? String ?? "")
            let baseT = Self.stripSuffix(r["trackName"] as? String ?? "")
            let a = Self.norm(r["artistName"] as? String ?? "")
            let al = Self.norm(r["collectionName"] as? String ?? "")
            let baseAl = Self.stripSuffix(r["collectionName"] as? String ?? "")
            if t.isEmpty { continue }

            // 歌名必须匹配（拒绝仅同歌手但完全不同歌曲的错图）
            var score = 0
            if t == wantT { score += 110 }
            else if baseT == wantBaseT { score += 85 }
            else if t.hasPrefix(wantT) || wantT.hasPrefix(t) { score += 75 }
            else if t.contains(wantBaseT) || wantBaseT.contains(baseT) { score += 55 }
            else { continue }

            // 版本污染降权：原曲不要错配 Live/Remix/Karaoke/伴奏
            if !wantIsLive && (t.contains("live") || t.contains("现场") || al.contains("live")) { score -= 25 }
            if !wantIsRemix && (t.contains("remix") || t.contains("karaoke") || t.contains("伴奏") || t.contains("instrumental")) { score -= 35 }

            // 歌手匹配
            if !wantA.isEmpty {
                if a == wantA { score += 60 }
                else if a.contains(wantA) || wantA.contains(a) { score += 40 }
                else { score -= 60 }
            }

            // 专辑名匹配（核心：避免同一首歌命中精选集/单曲/合集错版封面）
            if !wantAl.isEmpty {
                if al == wantAl { score += 95 }
                else if baseAl == wantBaseAl && !wantBaseAl.isEmpty { score += 80 }
                else if al.contains(wantAl) || wantAl.contains(al) || al.hasPrefix(wantAl) { score += 60 }
                else { score -= 18 }
            }

            if best == nil || score > best!.score {
                best = (artUrl, score)
            }
        }
        return best
    }

    private func downloadArt(urlStr: String, done: @escaping (UIImage?) -> Void) {
        guard let big = URL(string: urlStr.replacingOccurrences(of: "100x100bb", with: "600x600bb")) else {
            done(nil); return
        }
        download(big) { imgData in done(imgData.flatMap(UIImage.init(data:))) }
    }

    private func download(_ url: URL, done: @escaping (Data?) -> Void) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            done(ok ? data : nil)
        }.resume()
    }

    /// 0.16.2.251 / musicA.237：居中裁方 → 原生 240×240 高清 JPEG → CVR v2（~11 KB，3.5× 像素且传输快 2.5 倍）
    private func push(_ image: UIImage, trackKey: String, exact: Bool) {
        let side = CoverPacket.hdPx
        guard let sqImg = Self.squareImage(image, side: side) else {
            lastPushedArt = false; send(CoverPacket.clear()); return
        }
        var jpeg = sqImg.jpegData(compressionQuality: 0.82)
        if let d = jpeg, d.count > 28_000 {
            jpeg = sqImg.jpegData(compressionQuality: 0.70)
        }
        guard let jpgData = jpeg, let packet = CoverPacket.encodeJPEG(w: side, h: side, jpeg: jpgData) else {
            lastPushedArt = false; send(CoverPacket.clear()); return
        }
        lastKey = trackKey + (exact ? "|exact" : "|local")
        lastPushedArt = true
        lastWasExactArt = exact
        lastPacket = packet
        send(packet)
        // 封面流 3 张真封面队列（bulk type 12），切歌即增量刷新
        CoverQueueBridge.shared.accept(image: image, key: trackKey)
    }

    private func send(_ data: Data) {
        BleLink.shared.sendBulk(type: CoverPacket.bulkType, id: seq & 0xFF, data: data)
        seq = (seq + 1) & 0xFF
    }

    /// 居中裁方 + 高质量缩放到 side×side（无 Alpha 通道，供 JPEG 编码）
    static func squareImage(_ image: UIImage, side: Int) -> UIImage? {
        let s = min(image.size.width, image.size.height)
        guard s > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let target = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            let scale = CGFloat(side) / s
            let drawW = image.size.width * scale
            let drawH = image.size.height * scale
            let dx = (CGFloat(side) - drawW) * 0.5
            let dy = (CGFloat(side) - drawH) * 0.5
            image.draw(in: CGRect(x: dx, y: dy, width: drawW, height: drawH))
        }
    }
}
