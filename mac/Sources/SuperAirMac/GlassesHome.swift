import SwiftUI
import AirRemote

/// Home as the glasses draw it, made small for the menu-bar desk: the date, the clock and the
/// weather; the row of round tools; the page of round apps and folders, slot for slot; the page
/// dots. Folders open on a card over it, and settings and notifications take the page's place, as
/// on the glasses. Every click is the glasses' own: it is sent to the Flip, and what comes back is
/// drawn.
///
/// The numbers are the glasses' own (`LauncherSheet`), in their dp, times `k`.
struct GlassesHome: View {
    var home: HomeState
    var rounds: [String: CGImage]
    var weatherCode: Int
    var day: Bool
    /// The Mac is on the glasses; anything is on the desk.
    var macShown: Bool
    var deskEmpty: Bool
    var send: (HomeAction) -> Void
    var tool: (Tool) -> Void
    /// Typing into the glasses' search.
    var key: (Key) -> Void

    enum Tool { case desk, mac, macWindows, widgets }
    enum Key { case text(String), delete, enter }

    static let k: CGFloat = 0.43
    private var k: CGFloat { Self.k }
    private static let gold = Color(red: 0xD8 / 255, green: 0xA6 / 255, blue: 0x28 / 255)

    @State private var over: String?
    @State private var typed = ""
    @FocusState private var typing: Bool

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                clock.padding(.top, 34 * k)
                Spacer().frame(height: 36 * k)
                tools
                Spacer().frame(height: (home.searching ? 18 : 44) * k)
                if home.searching { search; Spacer().frame(height: 26 * k) }
                if home.notifications { notifications }
                else if home.settings { settings }
                else {
                    page(home.pages[min(max(home.page, 0), home.pages.count - 1)])
                    Spacer().frame(height: 22 * k)
                    dots
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if let folder = home.openFolder() { folderCard(folder.name, folder.apps) }
        }
        .background(Color.black)
    }

    private func font(_ size: CGFloat, _ weight: Look.Weight = .semibold) -> Font { Look.mont(size * k, weight) }

    // ------------------------------------------------------------------ clock

    private var clock: some View {
        TimelineView(.everyMinute) { context in
            VStack(spacing: 0) {
                Text(format(context.date, "EEE, MMM d"))
                    .font(font(22)).foregroundStyle(.white.opacity(0.78))
                Text(time(context.date)).font(font(104, .light)).foregroundStyle(.white)
                    .frame(height: 112 * k)
                if !home.weather.isEmpty {
                    HStack(spacing: 10 * k) {
                        if let symbol = weatherSymbol {
                            Image(systemName: symbol).font(.system(size: 22 * k, weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        Text(home.weather).font(font(22)).foregroundStyle(.white.opacity(0.78))
                    }
                    .padding(.top, 4 * k)
                }
            }
        }
    }

    /// The glasses' weather icons (Material's), as the nearest SF Symbols.
    private var weatherSymbol: String? {
        switch weatherCode {
        case 0, 1: day ? "sun.max.fill" : "moon.fill"
        case 2: day ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3, 45, 48: "cloud.fill"
        case 51...57: "cloud.drizzle.fill"
        case 61...67, 80...82: "umbrella.fill"
        case 71...77, 85, 86: "snowflake"
        case 95...99: "cloud.bolt.fill"
        case ..<0: nil
        default: "cloud.fill"
        }
    }

    private func time(_ date: Date) -> String { format(date, home.clock24 ? "H:mm" : "h:mm") }

    /// As the glasses write it, whatever this Mac's own clock is set to.
    private func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern
        return f.string(from: date)
    }

    // ------------------------------------------------------------------ tools

    private var tools: some View {
        HStack(alignment: .top, spacing: 22 * k) {
            toolButton("tool:home", "house.fill", "Desk", enabled: !deskEmpty) { tool(.desk) }
            toolButton("tool:mac", "laptopcomputer", macShown ? "Hide the Mac" : "Show the Mac", lit: macShown) { tool(.mac) }
            toolButton("tool:macwindows", "macwindow", "Mac windows") { tool(.macWindows) }
            toolButton("tool:widgets", "widget.small.badge.plus", "Add a widget") { tool(.widgets) }
            toolButton("tool:search", "magnifyingglass", "Search", lit: home.searching) { send(.search) }
            toolButton("tool:sort", sortSymbol, home.sort.title) { send(.sort) }
            battery
            toolButton("tool:settings", "gearshape.fill", "Settings", lit: home.settings) { send(.settings) }
        }
    }

    private var sortSymbol: String {
        switch home.sort {
        case .custom: "square.grid.3x2.fill"
        case .name: "textformat.abc"
        case .recent: "clock.arrow.circlepath"
        case .most: "chart.line.uptrend.xyaxis"
        }
    }

    private func toolButton(_ key: String, _ symbol: String, _ caption: String, lit: Bool = false, enabled: Bool = true,
                            action: @escaping () -> Void) -> some View {
        let hover = over == key
        return VStack(spacing: 0) {
            ZStack {
                Circle().fill(.white.opacity(lit ? 0.92 : hover ? 0.30 : 0.16))
                Image(systemName: symbol).font(.system(size: 25 * k, weight: .medium))
                    .foregroundStyle(lit ? Color.black : enabled ? Color.white : Color.white.opacity(0.35))
            }
            .frame(width: 78 * k, height: 78 * k)
            .scaleEffect(hover && enabled ? 1.08 : 1)
            .contentShape(Circle())
            .onTapGesture { if enabled { action() } }
            hint(hover ? caption : "")
        }
        .onHover { over = $0 ? key : (over == key ? nil : over) }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    private func hint(_ text: String) -> some View {
        Text(text.uppercased()).font(font(13, .black)).tracking(1.5 * k).foregroundStyle(.white.opacity(0.8))
            .lineLimit(1).fixedSize().frame(width: 78 * k, height: 18 * k).padding(.top, 8 * k)
    }

    /// The battery as a tool: its percentage in the circle, gold while charging, a dot for news.
    private var battery: some View {
        let key = "tool:battery"
        let hover = over == key
        let lit = home.notifications
        return VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Circle().fill(.white.opacity(lit ? 0.92 : hover ? 0.30 : 0.16))
                    Text(home.battery >= 0 ? "\(home.battery)%" : "—").font(font(20, .black))
                        .foregroundStyle(lit ? Color.black : home.charging ? Self.gold : Color.white)
                }
                if !home.notes.isEmpty && !lit {
                    Circle().fill(Self.gold).frame(width: 14 * k, height: 14 * k).padding(4 * k)
                }
            }
            .frame(width: 78 * k, height: 78 * k)
            .scaleEffect(hover ? 1.08 : 1)
            .contentShape(Circle())
            .onTapGesture { send(.notifications) }
            hint(hover ? (home.notes.isEmpty ? "Notifications" : "\(home.notes.count) notifications") : "")
        }
        .onHover { over = $0 ? key : (over == key ? nil : over) }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    // ------------------------------------------------------------------ search

    /// What is typed here goes to the glasses' search, as the cover's keyboard does.
    private var search: some View {
        HStack(spacing: 14 * k) {
            Image(systemName: "magnifyingglass").font(.system(size: 24 * k, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            TextField("", text: $typed, prompt: Text("Type here").foregroundStyle(.white.opacity(0.45)))
                .textFieldStyle(.plain).font(font(24)).foregroundStyle(.white)
                .focused($typing)
                .onSubmit { key(.enter) }
        }
        .padding(.horizontal, 26 * k)
        .frame(width: 560 * k, height: 64 * k)
        .background(Capsule().fill(.white.opacity(0.14)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
        .onAppear { typed = home.query; typing = true }
        .onChange(of: typed) { old, new in
            guard new != home.query else { return }
            if new.hasPrefix(old) { key(.text(String(new.dropFirst(old.count)))) }
            else if old.hasPrefix(new) { for _ in 0..<(old.count - new.count) { key(.delete) } }
            else { for _ in 0..<old.count { key(.delete) }; if !new.isEmpty { key(.text(new)) } }
        }
    }

    // ------------------------------------------------------------------ apps

    /// One page, slot for slot: an empty slot stays empty, because where things are is the point.
    private func page(_ slots: [HomeState.Item?]) -> some View {
        VStack(spacing: 10 * k) {
            if slots.allSatisfy({ $0 == nil }) && !home.arranged {
                Text(home.query.isEmpty ? "Nothing here" : "No app called “\(home.query)”")
                    .font(font(22)).foregroundStyle(.white.opacity(0.6))
                    .frame(width: 178 * k * 5, height: 160 * k)
            } else {
                ForEach(0..<(slots.count + HomeState.columns - 1) / HomeState.columns, id: \.self) { r in
                    appRow(Array(slots[(r * HomeState.columns)..<min((r + 1) * HomeState.columns, slots.count)]))
                }
            }
        }
        .frame(height: 186 * k * CGFloat(HomeState.rows), alignment: .top)
    }

    /// Placed by column rather than flowed, so a row of four can sit half a column in.
    private func appRow(_ row: [HomeState.Item?]) -> some View {
        let positions = HomeState.rowPositions(row)
        return ZStack(alignment: .topLeading) {
            ForEach(0..<row.count, id: \.self) { i in
                if let pos = positions[i], let item = row[i] { tile(item).offset(x: 178 * k * CGFloat(pos)) }
            }
        }
        .frame(width: 178 * k * 5 - 10 * k, height: 176 * k, alignment: .topLeading)
    }

    @ViewBuilder
    private func tile(_ item: HomeState.Item) -> some View {
        switch item {
        case let .app(key):
            if let app = home.apps[key] { appTile(key, app) { send(.launch(key)) } }
        case let .folder(id, name, apps):
            tileShell("folder:\(id)", label: name, action: { send(.folder(id)) }) { folderIcon(apps) }
        }
    }

    private func appTile(_ key: String, _ app: HomeState.App, action: @escaping () -> Void) -> some View {
        tileShell("app:\(key)", label: app.label, action: action) { roundIcon(app.pkg, 100 * k) }
    }

    private func tileShell<Icon: View>(_ key: String, label: String, action: @escaping () -> Void,
                                       @ViewBuilder icon: () -> Icon) -> some View {
        let hover = over == key
        return VStack(spacing: 0) {
            ZStack {
                icon()
                if hover { Circle().strokeBorder(.white.opacity(0.7), lineWidth: 3 * k).frame(width: 108 * k, height: 108 * k) }
            }
            .frame(width: 100 * k, height: 100 * k)
            .scaleEffect(hover ? 1.1 : 1)
            .padding(.top, 10 * k)
            if home.labels {
                Text(label).font(font(17)).foregroundStyle(.white.opacity(hover ? 1 : 0.82))
                    .lineLimit(1).truncationMode(.tail).padding(.top, 14 * k).padding(.horizontal, 6 * k)
            }
        }
        .frame(width: 168 * k, height: 176 * k, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { over = $0 ? key : (over == key ? nil : over) }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    @ViewBuilder
    private func roundIcon(_ pkg: String?, _ size: CGFloat) -> some View {
        if let pkg, let image = rounds[pkg] {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: size, height: size).clipShape(Circle())
        } else {
            Circle().fill(.white.opacity(0.2)).frame(width: size, height: size)
        }
    }

    /// A folder: a translucent disc with its first four apps in it.
    private func folderIcon(_ apps: [String]) -> some View {
        let inner = 100 * k * 0.3, gap = 100 * k * 0.05
        let firsts = Array(apps.prefix(4))
        return ZStack {
            Circle().fill(.white.opacity(0.24))
            VStack(spacing: gap) {
                ForEach(0..<(firsts.count + 1) / 2, id: \.self) { r in
                    HStack(spacing: gap) {
                        ForEach(firsts[(r * 2)..<min(r * 2 + 2, firsts.count)], id: \.self) { roundIcon(home.apps[$0]?.pkg, inner) }
                        if firsts.count - r * 2 == 1 { Color.clear.frame(width: inner, height: inner) }
                    }
                }
            }
        }
        .frame(width: 100 * k, height: 100 * k)
    }

    private var dots: some View {
        HStack(spacing: 6 * k) {
            if home.pages.count > 1 {
                ForEach(0..<home.pages.count, id: \.self) { i in
                    let on = i == home.page
                    Circle().fill(.white.opacity(on ? 0.95 : over == "dot:\(i)" ? 0.6 : 0.32))
                        .frame(width: (on ? 12 : 9) * k, height: (on ? 12 : 9) * k)
                        .frame(width: 28 * k, height: 28 * k)
                        .contentShape(Rectangle())
                        .onTapGesture { send(.page(i)) }
                        .onHover { over = $0 ? "dot:\(i)" : (over == "dot:\(i)" ? nil : over) }
                }
            }
        }
        .frame(height: 28 * k)
    }

    /// The glasses' widgets, as the widget+ tool offers them: each onto the desk, in the first free
    /// cells of its shape.
    static let widgets = GlassesWidgets.all

    /// An open folder: its apps on a card over the page. Anywhere else closes it.
    private func folderCard(_ name: String, _ apps: [String]) -> some View {
        ZStack {
            Color.black.opacity(0.55).contentShape(Rectangle()).onTapGesture { send(.folder(nil)) }
            VStack(spacing: 0) {
                Text(name).font(font(28)).foregroundStyle(.white)
                Spacer().frame(height: 18 * k)
                ForEach(0..<(apps.count + HomeState.columns - 1) / HomeState.columns, id: \.self) { r in
                    HStack(spacing: 10 * k) {
                        ForEach(apps[(r * HomeState.columns)..<min((r + 1) * HomeState.columns, apps.count)], id: \.self) { key in
                            if let app = home.apps[key] { appTile(key, app) { send(.launch(key)) } }
                        }
                    }
                }
            }
            .padding(.horizontal, 30 * k).padding(.vertical, 26 * k)
            .background(RoundedRectangle(cornerRadius: 36 * k, style: .continuous).fill(Color(white: 0x1C / 255)))
            .contentShape(Rectangle())
            .onTapGesture {}
        }
    }

    // ------------------------------------------------------------------ settings

    private var settings: some View {
        VStack(spacing: 0) {
            settingRow("Clock", home.clock24 ? "24-HOUR" : "12-HOUR") { send(.clock) }
            settingRow("Temperature", home.fahrenheit ? "°F" : "°C") { send(.units) }
            settingRow("App names", home.labels ? "SHOWN" : "HIDDEN") { send(.labels) }
            settingRow("Order", home.sort.title) { send(.sort) }
            settingRow("Head tracking", home.head ? "ON" : "OFF") { send(.head) }
            settingRow("Default folders", "RESET") { send(.reset) }
            settingRow("SuperAir", "TURN OFF") { send(.turnOff) }
        }
        .padding(.vertical, 10 * k)
        .frame(width: 620 * k)
        .background(RoundedRectangle(cornerRadius: 28 * k, style: .continuous).fill(.white.opacity(0.10)))
    }

    private func settingRow(_ title: String, _ value: String, action: @escaping () -> Void) -> some View {
        let key = "set:\(title)"
        return HStack {
            Text(title).font(font(24)).foregroundStyle(.white)
            Spacer()
            Text(value).font(font(18, .black)).tracking(2 * k).foregroundStyle(Self.gold)
        }
        .padding(.horizontal, 32 * k)
        .frame(height: 76 * k)
        .background(over == key ? Color.white.opacity(0.10) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { over = $0 ? key : (over == key ? nil : over) }
    }

    // ------------------------------------------------------------------ notifications

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("NOTIFICATIONS").font(font(15, .black)).tracking(2 * k).foregroundStyle(.white.opacity(0.6))
                Spacer()
                if home.notes.contains(where: \.clearable) {
                    Text("CLEAR ALL").font(font(15, .black)).tracking(2 * k).foregroundStyle(Self.gold)
                        .onTapGesture { send(.dismissAll) }
                }
            }
            .padding(.horizontal, 32 * k).frame(height: 56 * k)
            if home.notes.isEmpty {
                Text("Nothing new").font(font(22)).foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity).frame(height: 120 * k)
            }
            ScrollView {
                VStack(spacing: 0) { ForEach(home.notes) { note($0) } }
            }
            .frame(maxHeight: 84 * k * 5)
        }
        .padding(.vertical, 10 * k)
        .frame(width: 680 * k)
        .background(RoundedRectangle(cornerRadius: 28 * k, style: .continuous).fill(.white.opacity(0.10)))
    }

    private func note(_ note: HomeState.Note) -> some View {
        let key = "note:\(note.key)"
        return HStack(spacing: 18 * k) {
            roundIcon(note.pkg, 48 * k)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(note.app.uppercased()) · \(ago(note.time))").font(font(12, .black)).tracking(1.2 * k)
                    .foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                if !note.title.isEmpty { Text(note.title).font(font(20)).foregroundStyle(.white).lineLimit(1) }
                if !note.text.isEmpty { Text(note.text).font(font(17, .regular)).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if note.clearable {
                Image(systemName: "xmark").font(.system(size: 20 * k, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                    .frame(width: 40 * k, height: 40 * k).contentShape(Circle())
                    .onTapGesture { send(.dismissNote(note.key)) }
            }
        }
        .padding(.horizontal, 24 * k)
        .frame(height: 84 * k)
        .background(over == key ? Color.white.opacity(0.10) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { send(.openNote(note.key)) }
        .onHover { over = $0 ? key : (over == key ? nil : over) }
    }

    private func ago(_ millis: Int64) -> String {
        let minutes = max(0, Int(Date().timeIntervalSince1970 - Double(millis) / 1000) / 60)
        if minutes < 1 { return "NOW" }
        if minutes < 60 { return "\(minutes)M" }
        if minutes < 24 * 60 { return "\(minutes / 60)H" }
        return "\(minutes / (24 * 60))D"
    }
}
