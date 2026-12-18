import AppKit

struct OnlineWallpaper: Identifiable, Hashable {
    enum Source: String { case wallhaven, wikimedia, nasa, picsum, bing }
    let id: String
    let source: Source
    let thumb: URL
    let full: URL
    let title: String
    let credit: String
    let page: URL?
    var fallback: URL? = nil

    var fileName: String {
        let ext = full.pathExtension.isEmpty ? "jpg" : full.pathExtension
        return "\(source.rawValue)-\(id).\(ext)"
    }
}

enum OnlineError: LocalizedError {
    case rateLimited, status(Int)
    var errorDescription: String? {
        switch self {
        case .rateLimited: L("Çok fazla istek gönderildi. Bir dakika sonra tekrar deneyin.")
        case .status(let c): L("Sunucu hatası (\(c)).")
        }
    }
}

// ağ
enum Net {
    static func get(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("Tan/1.5 (macOS wallpaper app)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 { throw OnlineError.rateLimited }
        guard (200..<300).contains(code) else { throw OnlineError.status(code) }
        return data
    }

    static func download(_ w: OnlineWallpaper) async throws -> URL {
        let dest = Storage.downloads.appendingPathComponent(w.fileName)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        let data: Data
        do { data = try await get(w.full) } catch {
            guard let f = w.fallback else { throw error }
            data = try await get(f)
        }
        try data.write(to: dest, options: .atomic)
        return dest
    }
}

// kategori: başlık + kaynağa özel sorgu
struct OnlineCategory: Identifiable, Hashable {
    let title: String
    let query: String
    var id: String { query }
}

// ekran piksel boyu (taban 2560x1440, tavan 3840x2400)
enum ScreenSize {
    static var pixels: (w: Int, h: Int) {
        let px = NSScreen.screens.map { ($0.frame.width * $0.backingScaleFactor, $0.frame.height * $0.backingScaleFactor) }
        return (min(max(Int(px.map(\.0).max() ?? 0), 2560), 3840), min(max(Int(px.map(\.1).max() ?? 0), 1440), 2400))
    }
}

// Wallhaven (anahtarsız, yalnızca SFW)
enum WallhavenSort: String, CaseIterable, Identifiable {
    case toplist, favorites, date_added, random
    var id: String { rawValue }
    var title: String {
        switch self {
        case .toplist: L("Popüler")
        case .favorites: L("En çok beğenilen")
        case .date_added: L("En yeni")
        case .random: L("Rastgele")
        }
    }
}

enum Wallhaven {
    static var minResolution: String { let p = ScreenSize.pixels; return "\(p.w)x\(p.h)" }

    static let categories: [OnlineCategory] = [
        .init(title: L("Tümü"), query: ""), .init(title: L("Doğa"), query: "nature"),
        .init(title: L("Manzara"), query: "landscape"), .init(title: L("Dağlar"), query: "mountains"),
        .init(title: L("Şehir"), query: "city"), .init(title: L("Uzay"), query: "space"),
        .init(title: L("Minimal"), query: "minimalism"), .init(title: L("Soyut"), query: "abstract"),
        .init(title: L("Hayvanlar"), query: "animals"), .init(title: L("Arabalar"), query: "car"),
        .init(title: L("Dijital sanat"), query: "digital art"), .init(title: L("Oyunlar"), query: "video games"),
    ]

    private struct Response: Decodable { let data: [Item]; let meta: Meta }
    private struct Meta: Decodable { let last_page: Int }
    private struct Item: Decodable { let id: String; let url: String; let path: String; let resolution: String; let thumbs: Thumbs }
    private struct Thumbs: Decodable { let large: String }

    static func search(query: String, sort: WallhavenSort, page: Int, anime: Bool) async throws -> (items: [OnlineWallpaper], lastPage: Int) {
        var c = URLComponents(string: "https://wallhaven.cc/api/v1/search")!
        var q = [
            URLQueryItem(name: "categories", value: anime ? "110" : "100"),
            URLQueryItem(name: "purity", value: "100"),
            URLQueryItem(name: "sorting", value: sort.rawValue),
            URLQueryItem(name: "atleast", value: minResolution),
            URLQueryItem(name: "ratios", value: "16x9,16x10"),
            URLQueryItem(name: "page", value: String(page)),
        ]
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { q.append(URLQueryItem(name: "q", value: trimmed)) }
        if sort == .toplist { q.append(URLQueryItem(name: "topRange", value: "1y")) }
        c.queryItems = q

        let r = try JSONDecoder().decode(Response.self, from: try await Net.get(c.url!))
        let items = r.data.compactMap { i -> OnlineWallpaper? in
            guard let t = URL(string: i.thumbs.large), let f = URL(string: i.path) else { return nil }
            return OnlineWallpaper(id: i.id, source: .wallhaven, thumb: t, full: f, title: i.resolution,
                                   credit: "Wallhaven", page: URL(string: i.url))
        }
        return (items, r.meta.last_page)
    }
}

// Bing günün görseli
enum Bing {
    private struct Response: Decodable { let images: [Img] }
    private struct Img: Decodable { let startdate: String; let urlbase: String; let copyright: String; let copyrightlink: String?; let title: String? }

    // son 15 gün (API en fazla 8'er döner, idx 7'ye kadar)
    static func archive() async throws -> [OnlineWallpaper] {
        var seen = Set<String>()
        let all = try await latest(count: 8) + ((try? await latest(count: 8, from: 7)) ?? [])
        return all.filter { seen.insert($0.id).inserted }
    }

    static func latest(count: Int = 8, from idx: Int = 0) async throws -> [OnlineWallpaper] {
        let url = URL(string: "https://www.bing.com/HPImageArchive.aspx?format=js&idx=\(idx)&n=\(count)&mkt=\(AppLanguage.isEnglish ? "en-US" : "tr-TR")")!
        let r = try JSONDecoder().decode(Response.self, from: try await Net.get(url))
        return r.images.compactMap { i in
            let base = "https://www.bing.com" + i.urlbase
            guard let thumb = URL(string: base + "_800x480.jpg"), let full = URL(string: base + "_UHD.jpg") else { return nil }
            let raw = i.urlbase.components(separatedBy: "id=").last ?? i.startdate
            let id = raw.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "", options: .regularExpression)
            let page = i.copyrightlink.flatMap(URL.init(string:)).flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
            return OnlineWallpaper(id: id, source: .bing, thumb: thumb, full: full, title: i.title ?? i.copyright,
                                   credit: i.copyright, page: page)
        }
    }
}

// Wikimedia Commons seçkin fotoğrafları (anahtarsız, özgür lisans)
enum Wikimedia {
    static let categories: [OnlineCategory] = [
        .init(title: L("Manzara"), query: "Featured pictures of landscapes"),
        .init(title: L("Dağlar"), query: "Featured pictures of mountains"),
        .init(title: L("Şehir"), query: "Featured pictures of cityscapes"),
        .init(title: L("Gece"), query: "Featured night photography"),
        .init(title: L("Su"), query: "Featured pictures of bodies of water"),
        .init(title: L("Ormanlar"), query: "Featured pictures of forests"),
        .init(title: L("Sahiller"), query: "Featured pictures of coasts"),
        .init(title: L("Volkanlar"), query: "Featured pictures of volcanoes"),
        .init(title: L("Adalar"), query: "Featured pictures of islands"),
        .init(title: L("Tarım"), query: "Featured pictures of agriculture"),
        .init(title: L("Mimari"), query: "Featured pictures of architecture"),
        .init(title: L("Galaksiler"), query: "Featured pictures of galaxies"),
        .init(title: L("Kutup ışıkları"), query: "Featured pictures of aurora"),
        .init(title: L("Uydudan"), query: "Featured pictures taken from satellites"),
    ]

    private struct Response: Decodable {
        struct Cont: Decodable { let gcmcontinue: String? }
        struct Query: Decodable { let pages: [String: Page] }
        let query: Query?
        let `continue`: Cont?
    }
    private struct Page: Decodable { let pageid: Int; let title: String; let imageinfo: [Info]? }
    private struct Info: Decodable {
        let url: String; let descriptionurl: String; let thumburl: String?; let width: Int; let height: Int; let mime: String
        let extmetadata: [String: Meta]?
    }
    private struct Meta: Decodable { let value: String? }

    static func list(category: String, cursor: String?) async throws -> (items: [OnlineWallpaper], next: String?) {
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        var q = [
            ("action", "query"), ("format", "json"), ("generator", "categorymembers"),
            ("gcmtitle", "Category:" + category), ("gcmtype", "file"), ("gcmlimit", "50"),
            ("gcmsort", "timestamp"), ("gcmdir", "desc"), ("prop", "imageinfo"),
            ("iiprop", "url|size|mime|extmetadata"), ("iiextmetadatafilter", "Artist|ObjectName"), ("iiurlwidth", "640"),
        ].map { URLQueryItem(name: $0.0, value: $0.1) }
        if let cursor { q.append(URLQueryItem(name: "gcmcontinue", value: cursor)) }
        c.queryItems = q
        let r = try JSONDecoder().decode(Response.self, from: try await Net.get(c.url!))
        let min = ScreenSize.pixels
        let items = (r.query?.pages.values.sorted { $0.pageid > $1.pageid } ?? []).compactMap { p -> OnlineWallpaper? in
            guard let i = p.imageinfo?.first, i.mime == "image/jpeg", i.width >= min.w, i.height >= 1200,
                  Double(i.width) / Double(i.height) >= 1.3, Double(i.width) / Double(i.height) <= 2.4,
                  let orig = URL(string: i.url), let thumbStr = i.thumburl, let thumb = URL(string: thumbStr) else { return nil }
            // 3840 standart küçük boy; daha küçükse orijinal
            var full = orig
            if i.width > 3840, let r = thumbStr.range(of: #"/\d+px-"#, options: .regularExpression),
               let u = URL(string: thumbStr.replacingCharacters(in: r, with: "/3840px-").components(separatedBy: "?")[0]) { full = u }
            let name = i.extmetadata?["ObjectName"]?.value ?? p.title.replacingOccurrences(of: "File:", with: "")
            let artist = (i.extmetadata?["Artist"]?.value ?? "Wikimedia")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return OnlineWallpaper(id: String(p.pageid), source: .wikimedia, thumb: thumb, full: full, title: name,
                                   credit: artist.isEmpty ? "Wikimedia" : String(artist.prefix(60)),
                                   page: URL(string: i.descriptionurl), fallback: full == orig ? nil : orig)
        }
        return (items, r.continue?.gcmcontinue)
    }
}

// NASA görsel arşivi (anahtarsız, kamu malı)
enum NASA {
    static let categories: [OnlineCategory] = [
        .init(title: L("Galaksiler"), query: "hubble galaxy"),
        .init(title: L("Bulutsular"), query: "nebula"),
        .init(title: L("James Webb"), query: "james webb telescope image"),
        .init(title: L("Dünya"), query: "earth from space station"),
        .init(title: L("Gezegenler"), query: "planet"),
        .init(title: L("Mars"), query: "mars surface panorama"),
        .init(title: L("Kutup ışıkları"), query: "aurora"),
        .init(title: L("Roketler"), query: "rocket launch"),
    ]

    private struct Response: Decodable { let collection: Coll }
    private struct Coll: Decodable { let items: [Item]; let metadata: Meta? }
    private struct Meta: Decodable { let total_hits: Int }
    private struct Item: Decodable { let data: [D]; let links: [Lnk]? }
    private struct D: Decodable { let nasa_id: String; let title: String; let center: String? }
    private struct Lnk: Decodable { let href: String }

    static func search(query: String, page: Int) async throws -> (items: [OnlineWallpaper], next: String?) {
        var c = URLComponents(string: "https://images-api.nasa.gov/search")!
        c.queryItems = [.init(name: "q", value: query), .init(name: "media_type", value: "image"),
                        .init(name: "page_size", value: "30"), .init(name: "page", value: String(page))]
        let r = try JSONDecoder().decode(Response.self, from: try await Net.get(c.url!))
        let items = r.collection.items.compactMap { i -> OnlineWallpaper? in
            guard let d = i.data.first else { return nil }
            let id = d.nasa_id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? d.nasa_id
            let base = "https://images-assets.nasa.gov/image/\(id)/\(id)"
            guard let thumb = URL(string: base + "~medium.jpg"), let full = URL(string: base + "~orig.jpg") else { return nil }
            return OnlineWallpaper(id: d.nasa_id.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "", options: .regularExpression),
                                   source: .nasa, thumb: thumb, full: full, title: d.title,
                                   credit: "NASA" + (d.center.map { " · \($0)" } ?? ""),
                                   page: URL(string: "https://images.nasa.gov/details/\(id)"),
                                   fallback: URL(string: base + "~large.jpg"))
        }
        let total = r.collection.metadata?.total_hits ?? 0
        return (items, page * 30 < min(total, 3000) ? String(page + 1) : nil)
    }
}

// Picsum (Unsplash fotoğrafları, anahtarsız; ekran boyuna kırpılır)
enum Picsum {
    private struct Item: Decodable { let id: String; let author: String; let width: Int; let height: Int; let url: String }

    static func list(page: Int) async throws -> (items: [OnlineWallpaper], next: String?) {
        let url = URL(string: "https://picsum.photos/v2/list?page=\(page)&limit=60")!
        let r = try JSONDecoder().decode([Item].self, from: try await Net.get(url))
        let s = ScreenSize.pixels
        let items = r.filter { $0.width >= s.w && Double($0.width) / Double($0.height) >= 1.3 }.compactMap { i -> OnlineWallpaper? in
            guard let thumb = URL(string: "https://picsum.photos/id/\(i.id)/640/400"),
                  let full = URL(string: "https://picsum.photos/id/\(i.id)/\(s.w)/\(s.h)") else { return nil }
            return OnlineWallpaper(id: "\(i.id)-\(s.w)x\(s.h)", source: .picsum, thumb: thumb, full: full,
                                   title: i.author, credit: "Unsplash", page: URL(string: i.url))
        }
        return (items, r.count < 60 ? nil : String(page + 1))
    }
}
