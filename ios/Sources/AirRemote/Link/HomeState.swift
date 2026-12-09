import Foundation

/// Home on the Flip, as the cover's APPS tab shows it: the pages as shown (slot for slot, with
/// what is open over them), Home's settings, the battery, the weather and the notifications.
public struct HomeState: Equatable, Sendable {
    public static let columns = 5
    public static let rows = 2
    public static let perPage = columns * rows

    public enum Item: Equatable, Sendable {
        case app(String)
        case folder(id: Int64, name: String, apps: [String])
    }

    public enum Sort: String, Sendable {
        case custom = "CUSTOM", name = "NAME", recent = "RECENT", most = "MOST"

        /// As the settings row names it.
        public var title: String {
            switch self {
            case .custom: "CUSTOM"
            case .name: "A–Z"
            case .recent: "RECENT"
            case .most: "MOST USED"
            }
        }
    }

    public struct App: Equatable, Sendable {
        public var label: String
        public var pkg: String
        public init(label: String, pkg: String) {
            self.label = label
            self.pkg = pkg
        }
    }

    public struct Note: Equatable, Sendable, Identifiable {
        public var key: String
        public var pkg: String
        public var app: String
        public var title: String
        public var text: String
        /// Milliseconds since 1970, the Flip's clock.
        public var time: Int64
        public var clearable: Bool
        public var id: String { key }

        public init(key: String, pkg: String, app: String, title: String, text: String, time: Int64,
                    clearable: Bool = true) {
            self.key = key
            self.pkg = pkg
            self.app = app
            self.title = title
            self.text = text
            self.time = time
            self.clearable = clearable
        }
    }

    public var pages: [[Item?]] = [Array(repeating: nil, count: perPage)]
    public var page = 0
    /// The shown pages are the arrangement: slots may be empty, and may be edited.
    public var arranged = true
    public var searching = false
    public var query = ""
    public var sort: Sort = .custom
    public var settings = false
    public var notifications = false
    public var folder: Int64?
    public var renaming: Int64?
    public var clock24 = true
    public var fahrenheit = false
    public var labels = true
    /// Head tracking on the glasses.
    public var head = true
    /// Percent, or below zero when not known.
    public var battery = -1
    public var charging = false
    /// "21°  Clear", or empty.
    public var weather = ""
    /// Every app, by its key (package/activity).
    public var apps: [String: App] = [:]
    public var notes: [Note] = []

    public init() {}

    public init(_ o: [String: Any]) {
        pages = (o["pages"] as? [[Any]] ?? []).map { slots in
            slots.map { slot -> Item? in
                guard let s = slot as? [String: Any] else { return nil }
                if let key = s["a"] as? String { return .app(key) }
                if let id = (s["f"] as? NSNumber)?.int64Value {
                    return .folder(id: id, name: s["n"] as? String ?? "", apps: s["apps"] as? [String] ?? [])
                }
                return nil
            }
        }
        if pages.isEmpty { pages = [Array(repeating: nil, count: Self.perPage)] }
        page = min(max(o["page"] as? Int ?? 0, 0), pages.count - 1)
        arranged = o["arranged"] as? Bool ?? true
        searching = o["searching"] as? Bool ?? false
        query = o["query"] as? String ?? ""
        sort = Sort(rawValue: o["sort"] as? String ?? "") ?? .custom
        settings = o["settings"] as? Bool ?? false
        notifications = o["notifications"] as? Bool ?? false
        let f = (o["folder"] as? NSNumber)?.int64Value ?? -1
        folder = f < 0 ? nil : f
        let r = (o["renaming"] as? NSNumber)?.int64Value ?? -1
        renaming = r < 0 ? nil : r
        clock24 = o["clock24"] as? Bool ?? true
        fahrenheit = o["fahrenheit"] as? Bool ?? false
        labels = o["labels"] as? Bool ?? true
        head = o["head"] as? Bool ?? true
        battery = o["battery"] as? Int ?? -1
        charging = o["charging"] as? Bool ?? false
        weather = o["weather"] as? String ?? ""
        for entry in o["apps"] as? [[Any]] ?? [] {
            guard entry.count >= 3, let key = entry[0] as? String else { continue }
            apps[key] = App(label: entry[1] as? String ?? "", pkg: entry[2] as? String ?? "")
        }
        notes = (o["notes"] as? [[String: Any]] ?? []).map {
            Note(key: $0["key"] as? String ?? "", pkg: $0["pkg"] as? String ?? "", app: $0["app"] as? String ?? "",
                 title: $0["title"] as? String ?? "", text: $0["text"] as? String ?? "",
                 time: ($0["time"] as? NSNumber)?.int64Value ?? 0, clearable: $0["clearable"] as? Bool ?? true)
        }
    }

    public func openFolder() -> (id: Int64, name: String, apps: [String])? {
        guard let folder else { return nil }
        for page in pages {
            for case let .folder(id, name, apps)? in page where id == folder { return (id, name, apps) }
        }
        return nil
    }

    /// Every package Home draws: what the icons are asked for by.
    public var packages: Set<String> {
        var all = Set<String>()
        for page in pages {
            for item in page {
                switch item {
                case let .app(key)?: if let pkg = apps[key]?.pkg { all.insert(pkg) }
                case let .folder(_, _, keys)?: for key in keys { if let pkg = apps[key]?.pkg { all.insert(pkg) } }
                case nil: break
                }
            }
        }
        for note in notes { all.insert(note.pkg) }
        return all
    }

    /// Where each slot of a row is drawn, in columns from the left: a row of exactly four sits
    /// half a column in, and its empty slot is not drawn (nil). As `Home.rowPositions` on the Flip.
    public static func rowPositions(_ row: [Item?]) -> [Double?] {
        guard row.compactMap({ $0 }).count == columns - 1 else { return row.indices.map { Double($0) } }
        var n = 0
        return row.map { item in
            guard item != nil else { return nil }
            defer { n += 1 }
            return 0.5 + Double(n)
        }
    }
}

/// What the APPS tab does on the Flip: each one the call the cover makes for the same tap.
public enum HomeAction: Equatable, Sendable {
    case launch(String)
    case folder(Int64?)
    case page(Int)
    case search, sort, settings, notifications
    case clock, units, labels, head, reset, turnOff
    case rename(Int64?)
    case drop(fromPage: Int, fromSlot: Int, toPage: Int, toSlot: Int, into: Bool)
    case takeOut(folder: Int64, key: String)
    case addPage
    case openNote(String), dismissNote(String), dismissAll
    /// A widget onto the desk, in the first free cells of its shape: one of `GlassesWidgets.all`.
    case widget(String)
}

/// The glasses' widgets, as widget+ offers them on the cover, the iPhone and the Mac.
public enum GlassesWidgets {
    public static let all: [(id: String, title: String, symbol: String)] = [
        ("clock", "Clock", "clock"), ("weather", "Weather", "cloud.sun.fill"), ("map", "Map", "mappin"),
        ("calendar", "Calendar", "calendar"), ("music", "Music", "music.note"),
        ("activity", "Activity", "figure.walk"), ("sky", "Sky", "moon.stars.fill"),
        ("note", "Note", "note.text"), ("captions", "Captions", "captions.bubble.fill"),
    ]
}

extension RemoteWire {
    public static func home(_ action: HomeAction) -> [String: Any] {
        if case let .widget(kind) = action { return ["t": "widget", "kind": kind] }
        var o: [String: Any] = ["t": "home"]
        switch action {
        case let .launch(key): o["a"] = "launch"; o["key"] = key
        case let .folder(id): o["a"] = "folder"; o["id"] = (id ?? -1) as Int64
        case let .page(n): o["a"] = "page"; o["n"] = n
        case .search: o["a"] = "search"
        case .sort: o["a"] = "sort"
        case .settings: o["a"] = "settings"
        case .notifications: o["a"] = "notifications"
        case .clock: o["a"] = "clock"
        case .units: o["a"] = "units"
        case .labels: o["a"] = "labels"
        case .head: o["a"] = "head"
        case .reset: o["a"] = "reset"
        case .turnOff: o["a"] = "off"
        case let .rename(id): o["a"] = "rename"; o["id"] = (id ?? -1) as Int64
        case let .drop(fp, fs, tp, ts, into):
            o["a"] = "drop"; o["fp"] = fp; o["fs"] = fs; o["tp"] = tp; o["ts"] = ts; o["into"] = into
        case let .takeOut(folder, key): o["a"] = "takeOut"; o["id"] = folder; o["key"] = key
        case .addPage: o["a"] = "addPage"
        case .widget: break
        case let .openNote(key): o["a"] = "note"; o["key"] = key
        case let .dismissNote(key): o["a"] = "dismiss"; o["key"] = key
        case .dismissAll: o["a"] = "dismissAll"
        }
        return o
    }

    /// Home's round icons for these packages, each answered by a `round` line.
    public static func icons(_ pkgs: [String]) -> [String: Any] { ["t": "icons", "pkgs": pkgs] }
}
