import SwiftUI

// çevrimiçi galeri (Wallhaven, Wikimedia, NASA, Picsum, Bing)
struct GalleryView: View {
    enum Src: String, CaseIterable {
        case wallhaven = "Wallhaven", wikimedia = "Wikimedia", nasa = "NASA", picsum = "Picsum", bing = "Bing"
        var categories: [OnlineCategory] {
            switch self {
            case .wallhaven: Wallhaven.categories
            case .wikimedia: Wikimedia.categories
            case .nasa: NASA.categories
            case .picsum, .bing: []
            }
        }
        var note: LocalizedStringKey {
            switch self {
            case .wallhaven: "Topluluk duvar kâğıtları"
            case .wikimedia: "Wikimedia Commons seçkin fotoğrafları (özgür lisans)"
            case .nasa: "NASA görsel arşivi (kamu malı)"
            case .picsum: "Unsplash fotoğrafları, ekran boyuna kırpılır"
            case .bing: "Bing'in son 15 günün görseli"
            }
        }
    }

    @State private var src: Src = .wallhaven
    @State private var category: [Src: String] = [:]
    @State private var query = ""
    @State private var sort: WallhavenSort = .toplist
    @State private var items: [OnlineWallpaper] = []
    @State private var next: String?
    @State private var loading = false
    @State private var error: String?
    @State private var busyID: String?
    @State private var doneID: String?
    @State private var loadID = 0

    private var selected: String { category[src] ?? src.categories.first?.query ?? "" }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Picker("", selection: $src) { ForEach(Src.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 380)
                Spacer()
                if src == .wallhaven {
                    TextField("Ara (ör. mountain, city, minimal)", text: $query)
                        .textFieldStyle(.roundedBorder).frame(width: 200)
                        .onSubmit { category[.wallhaven] = query; Task { await load(reset: true) } }
                    Picker("", selection: $sort) { ForEach(WallhavenSort.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().frame(width: 140)
                }
            }
            if !src.categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(src.categories) { c in
                            let on = selected == c.query
                            Button { pick(c) } label: {
                                Text(c.title).font(.callout).padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Capsule())
                                    .foregroundStyle(on ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            HStack { Text(src.note).font(.caption).foregroundStyle(.secondary); Spacer() }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                    ForEach(items) { w in
                        OnlineCell(w: w, busy: busyID == w.id, done: doneID == w.id) { modes in set(w, modes) }
                    }
                }
                if loading {
                    ProgressView().padding()
                } else if next != nil {
                    Button("Daha Fazla") { Task { await load(reset: false) } }.padding()
                } else if items.isEmpty && error == nil {
                    Text("Sonuç bulunamadı.").foregroundStyle(.secondary).padding()
                }
            }
            Text("Üzerine gelince: ☀︎ açık mod · ☾ koyu mod · ◐ ikisi. Görseller kişisel kullanım içindir.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .task(id: src) { await load(reset: true) }
        .onChange(of: sort) { Task { await load(reset: true) } }
    }

    private func pick(_ c: OnlineCategory) {
        category[src] = c.query
        if src == .wallhaven { query = c.query }
        Task { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        if reset { items = []; next = nil }
        loadID += 1
        let id = loadID, src = src, cat = selected, cursor = reset ? nil : next
        loading = true
        error = nil
        defer { if id == loadID { loading = false } }
        do {
            var r: (items: [OnlineWallpaper], next: String?)
            switch src {
            case .wallhaven:
                let page = Int(cursor ?? "1") ?? 1
                let w = try await Wallhaven.search(query: query, sort: sort, page: page, anime: Preferences.shared.includeAnime)
                r = (w.items, page < w.lastPage ? String(page + 1) : nil)
            case .wikimedia:
                r = try await Wikimedia.list(category: cat, cursor: cursor)
                // filtre sonrası az kaldıysa bir sayfa daha
                if r.items.count < 12, let n = r.next {
                    let more = try await Wikimedia.list(category: cat, cursor: n)
                    r = (r.items + more.items, more.next)
                }
            case .nasa:
                r = try await NASA.search(query: cat, page: Int(cursor ?? "1") ?? 1)
            case .picsum:
                r = try await Picsum.list(page: Int(cursor ?? "1") ?? 1)
            case .bing:
                r = (try await Bing.archive(), nil)
            }
            guard id == loadID else { return }
            let have = Set(items.map(\.id))
            items += r.items.filter { !have.contains($0.id) }
            next = r.next
        } catch {
            if id == loadID { self.error = error.localizedDescription }
        }
    }

    private func set(_ w: OnlineWallpaper, _ modes: [Mode]) {
        busyID = w.id
        Task {
            do {
                try await AppController.shared.setOnline(w, for: modes)
                doneID = w.id
            } catch {
                self.error = error.localizedDescription
            }
            busyID = nil
        }
    }
}

struct OnlineCell: View {
    let w: OnlineWallpaper
    let busy: Bool
    let done: Bool
    let onSet: ([Mode]) -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(.quaternary)
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    AsyncImage(url: w.thumb) { $0.resizable().scaledToFill() } placeholder: { ProgressView().controlSize(.small) }
                }
                .overlay(alignment: .bottom) {
                    if busy || hover {
                        HStack(spacing: 4) {
                            if busy {
                                ProgressView().controlSize(.small).padding(.horizontal, 20)
                            } else {
                                btn("sun.max.fill", [.light], "Açık mod için ayarla")
                                btn("moon.fill", [.dark], "Koyu mod için ayarla")
                                btn("circle.lefthalf.filled", [.light, .dark], "İkisi için ayarla")
                            }
                        }
                        .padding(6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).padding(6) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onHover { hover = $0 }
            HStack {
                Text(w.source == .bing ? w.title : "\(w.title) · \(w.credit)").font(.caption).lineLimit(1)
                Spacer()
                if let p = w.page {
                    Link(destination: p) { Image(systemName: "arrow.up.right.square") }.font(.caption).help("Kaynağı aç")
                }
            }
        }
    }

    private func btn(_ icon: String, _ modes: [Mode], _ help: LocalizedStringKey) -> some View {
        Button { onSet(modes) } label: { Image(systemName: icon).frame(width: 28, height: 22) }
            .buttonStyle(.borderless)
            .help(help)
    }
}
