import SwiftUI

/// Home, on the iPhone, as the cover's APPS tab draws it: the same pages as on the glasses, slot for
/// slot, and the place to arrange them. Tap opens. Swipe turns the page (on the glasses too). Hold
/// an app and drag it: to an empty slot it moves, onto another app it makes a folder, onto a folder
/// it joins it, held at the side it turns the page. Folders open on tap; their name is renamed on
/// tap; hold an app in one to take it out. Every one of these is the cover's own call on the Flip.
public struct AppsScreen: View {
    var home: HomeState
    var rounds: [String: CGImage]
    /// Fixed for the Mac's pictures; nil keeps the clock live.
    var now: Date?
    var send: (HomeAction) -> Void
    /// An app was opened: the cover goes back to the touchpad.
    var opened: () -> Void
    /// The settings' iPhone remote row.
    var remote: () -> Void

    public init(home: HomeState, rounds: [String: CGImage] = [:], now: Date? = nil,
                send: @escaping (HomeAction) -> Void = { _ in }, opened: @escaping () -> Void = {},
                remote: @escaping () -> Void = {}) {
        self.home = home
        self.rounds = rounds
        self.now = now
        self.send = send
        self.opened = opened
        self.remote = remote
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if let now { TopRow(home: home, now: now, send: send) } else {
                    TimelineView(.periodic(from: .now, by: 1)) { TopRow(home: home, now: $0.date, send: send) }
                }
                if home.searching { searchLine }
                if home.notifications {
                    NotesCard(home: home, rounds: rounds, now: now, send: send, opened: opened)
                        .frame(maxHeight: .infinity)
                } else if home.settings {
                    settings.frame(maxHeight: .infinity, alignment: .top)
                } else {
                    HomeGrid(home: home, rounds: rounds, send: send, opened: opened)
                        .frame(maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 10)
            if let folder = home.openFolder() {
                FolderCard(home: home, rounds: rounds, folder: folder, send: send, opened: opened)
            }
        }
        .background(Color.black)
    }

    private var searchLine: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .bold)).foregroundStyle(Look.inkDim)
            Text(home.query.isEmpty ? "Type to search" : home.query)
                .font(Look.mont(13, .semibold)).foregroundStyle(home.query.isEmpty ? Look.inkFaint : Look.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Capsule().fill(Color.white.opacity(0.12)))
        .padding(.bottom, 6)
    }

    // ------------------------------------------------------------------ settings

    /// The card ends where the rows do; on a short screen the list scrolls.
    private var settings: some View {
        ViewThatFits(in: .vertical) {
            settingsCard
            ScrollView(showsIndicators: false) { settingsCard }
        }
    }

    private var settingsCard: some View {
            VStack(spacing: 0) {
                setting("Clock", home.clock24 ? "24-HOUR" : "12-HOUR") { send(.clock) }
                setting("Temperature", home.fahrenheit ? "°F" : "°C") { send(.units) }
                setting("App names", home.labels ? "SHOWN" : "HIDDEN") { send(.labels) }
                setting("Order", home.sort.title) { send(.sort) }
                setting("Head tracking", home.head ? "ON" : "OFF") { send(.head) }
                setting("Default folders", "RESET") { send(.reset) }
                setting("iPhone remote", "CONNECTED") { remote() }
                setting("SuperAir", "TURN OFF") { send(.turnOff) }
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.08)))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.vertical, 6)
    }

    private func setting(_ title: String, _ value: String, action: @escaping () -> Void) -> some View {
        Button { Haptic.tick(); action() } label: {
            HStack {
                Text(title).font(Look.mont(14, .semibold)).foregroundStyle(Look.ink)
                Spacer()
                Text(value).font(Look.mont(11)).tracking(1.5).foregroundStyle(Look.accent)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// ------------------------------------------------------------------ the top

/// The clock, the date and the weather, then Home's round tools: widget+, search, order, battery,
/// settings.
private struct TopRow: View {
    var home: HomeState
    var now: Date
    var send: (HomeAction) -> Void

    /// The time in the pattern exactly: a 12-hour setting on the phone would add AM to "H:mm".
    private static func format(_ pattern: String, _ date: Date, posix: Bool = false) -> String {
        let formatter = DateFormatter()
        if posix { formatter.locale = Locale(identifier: "en_US_POSIX") }
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(Self.format(home.clock24 ? "H:mm" : "h:mm", now, posix: true))
                .font(Look.mont(30, .light)).foregroundStyle(Look.ink).fixedSize()
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.format("EEE, MMM d", now))
                if !home.weather.isEmpty { Text(home.weather) }
            }
            .font(Look.mont(10.5, .semibold)).foregroundStyle(Look.inkDim).lineLimit(1)
            .padding(.leading, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            widgets
            tool("magnifyingglass", lit: home.searching) { send(.search) }
            tool(sortSymbol, lit: false) { send(.sort) }
            battery
            tool("gearshape.fill", lit: home.settings) { send(.settings) }
        }
        .frame(height: 56)
    }

    private var sortSymbol: String {
        switch home.sort {
        case .custom: "square.grid.2x2.fill"
        case .name: "textformat"
        case .recent: "clock.arrow.circlepath"
        case .most: "chart.line.uptrend.xyaxis"
        }
    }

    private func tool(_ symbol: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptic.tick(); action() } label: {
            Circle().fill(lit ? Color.white : Color.white.opacity(0.14))
                .frame(width: 44, height: 44)
                .overlay(Image(systemName: symbol).font(.system(size: 18, weight: .bold))
                    .foregroundStyle(lit ? Color.black : Color.white))
        }
        .buttonStyle(.plain)
        .padding(.leading, 6)
    }

    /// widget+: the widgets in a dropdown, each onto the desk.
    private var widgets: some View {
        Menu {
            Section("Add a widget") {
                ForEach(GlassesWidgets.all, id: \.id) { w in
                    Button { Haptic.tick(); send(.widget(w.id)) } label: { Label(w.title, systemImage: w.symbol) }
                }
            }
        } label: {
            Circle().fill(Color.white.opacity(0.14))
                .frame(width: 44, height: 44)
                .overlay(Image(systemName: "widget.small.badge.plus").font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.white))
        }
        .buttonStyle(.plain)
        .padding(.leading, 6)
        .accessibilityLabel("Add a widget")
    }

    /// The battery's percentage as a tool, gold while charging; it opens the notifications.
    private var battery: some View {
        let lit = home.notifications
        return Button { Haptic.tick(); send(.notifications) } label: {
            Circle().fill(lit ? Color.white : Color.white.opacity(0.14))
                .frame(width: 44, height: 44)
                .overlay(Text(home.battery >= 0 ? "\(home.battery)%" : "—").font(Look.mont(11))
                    .foregroundStyle(lit ? Color.black : home.charging ? Look.accent : Color.white))
                .overlay(alignment: .topTrailing) {
                    if !home.notes.isEmpty && !lit {
                        Circle().fill(Look.accent).frame(width: 8, height: 8).padding(2)
                    }
                }
        }
        .buttonStyle(.plain)
        .padding(.leading, 6)
    }
}

// ------------------------------------------------------------------ icons

/// An app's round icon, as the Flip draws it for Home; a faint disc until it has come.
struct RoundIcon: View {
    var image: CGImage?
    var size: CGFloat

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1).resizable().interpolation(.high)
                .frame(width: size, height: size).clipShape(Circle())
        } else {
            Circle().fill(Color.white.opacity(0.2)).frame(width: size, height: size)
        }
    }
}

/// A folder: a translucent disc with its first four apps in it.
struct FolderIcon: View {
    var apps: [String]
    var home: HomeState
    var rounds: [String: CGImage]
    var size: CGFloat

    var body: some View {
        let inner = size * 0.3
        let gap = size * 0.05
        let first = Array(apps.prefix(4))
        Circle().fill(Color.white.opacity(0.24)).frame(width: size, height: size)
            .overlay {
                VStack(spacing: gap) {
                    ForEach(Array(stride(from: 0, to: first.count, by: 2)), id: \.self) { start in
                        HStack(spacing: gap) {
                            ForEach(first[start..<min(start + 2, first.count)], id: \.self) { key in
                                RoundIcon(image: home.apps[key].flatMap { rounds[$0.pkg] }, size: inner)
                            }
                            if first.count - start == 1 { Color.clear.frame(width: inner, height: inner) }
                        }
                    }
                }
            }
    }
}

// ------------------------------------------------------------------ the page

private struct HomeGrid: View {
    var home: HomeState
    var rounds: [String: CGImage]
    var send: (HomeAction) -> Void
    var opened: () -> Void

    private enum Mode { case undecided, swipe, lift, dead }

    private struct Press {
        var start: Date
        var down: CGPoint
        var at: CGPoint
        var page: Int
        var slot: Int?
        var mode: Mode = .undecided
        var edgeSince: Date?
    }

    /// The page turned to here, before the Flip says so.
    @State private var turned: Int?
    @State private var press: Press?
    @State private var swipeX: CGFloat = 0
    @State private var note: String?

    static let holdTime: TimeInterval = 0.42
    static let edge: CGFloat = 26
    static let swipe: CGFloat = 56

    private var page: Int { min(max(turned ?? home.page, 0), home.pages.count - 1) }

    private struct Metrics {
        var size: CGSize
        var cellW: CGFloat
        var cellH: CGFloat
        var icon: CGFloat
        /// Where the grid's top is: right under the tools, as on the cover.
        var top: CGFloat = 0

        init(_ size: CGSize) {
            self.size = size
            cellW = size.width / CGFloat(HomeState.columns)
            // The cover's cells, about half as tall again as they are wide; the iPhone's extra
            // height stays below the dots rather than pulling the rows apart.
            cellH = min((size.height - 26) / CGFloat(HomeState.rows), cellW * 1.56)
            icon = min(cellW * 0.72, cellH * 0.58)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let m = Metrics(geo.size)
            ZStack(alignment: .topLeading) {
                slots(m)
                    .id(page)
                    .transition(.opacity)
                    .offset(x: swipeX)
                    .opacity(1 - min(abs(swipeX) / max(m.size.width, 1), 1) * 0.7)
                    .animation(.easeOut(duration: 0.22), value: page)
                if let press, press.mode == .lift, let item = slotsOf(press.page)[safe: press.slot] ?? nil {
                    icon(item, m.icon)
                        .scaleEffect(1.15)
                        .position(press.at)
                }
                dots.frame(width: m.size.width, height: 26)
                    .offset(y: m.top + m.cellH * CGFloat(HomeState.rows))
                if let note {
                    Text(note).font(Look.mont(11)).tracking(1.5).foregroundStyle(Look.accent)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.9)))
                        .frame(width: m.size.width, height: m.size.height)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { changed($0, m) }
                .onEnded { ended($0, m) })
        }
        .onChange(of: home) { _, _ in turned = nil }
    }

    private func slotsOf(_ page: Int) -> [HomeState.Item?] {
        home.pages[safe: page] ?? home.pages.last ?? []
    }

    private func label(_ item: HomeState.Item) -> String {
        switch item {
        case let .app(key): home.apps[key]?.label ?? ""
        case let .folder(_, name, _): name
        }
    }

    @ViewBuilder private func icon(_ item: HomeState.Item, _ size: CGFloat) -> some View {
        switch item {
        case let .app(key): RoundIcon(image: home.apps[key].flatMap { rounds[$0.pkg] }, size: size)
        case let .folder(_, _, apps): FolderIcon(apps: apps, home: home, rounds: rounds, size: size)
        }
    }

    private func drawn(_ slots: [HomeState.Item?]) -> [Double?] {
        stride(from: 0, to: slots.count, by: HomeState.columns).flatMap {
            HomeState.rowPositions(Array(slots[$0..<min($0 + HomeState.columns, slots.count)]))
        }
    }

    private func slots(_ m: Metrics) -> some View {
        let slots = slotsOf(page)
        let positions = drawn(slots)
        let lifting = press?.mode == .lift
        let target = press.flatMap { $0.mode == .lift ? slotAt($0.at, m, strict: false) : nil }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(slots.enumerated()), id: \.offset) { i, item in
                // A row of four's empty slot is not drawn at all; its icons sit half a column in.
                if let pos = positions[safe: i] ?? nil {
                    let isLifted = lifting && press?.page == page && press?.slot == i
                    let isTarget = target == i && !isLifted
                    VStack(spacing: 0) {
                        ZStack {
                            if let item {
                                icon(item, m.icon)
                            } else if lifting {
                                Circle().strokeBorder(Look.edge, lineWidth: 1).frame(width: m.icon, height: m.icon)
                            }
                            if isTarget { Circle().strokeBorder(Look.accent, lineWidth: 2) }
                        }
                        .frame(width: m.icon + 6, height: m.icon + 6)
                        .padding(.top, 6)
                        if home.labels, let item {
                            Text(label(item)).font(Look.mont(9.5, .semibold)).foregroundStyle(Look.ink)
                                .lineLimit(1).truncationMode(.tail).multilineTextAlignment(.center)
                                .padding(.top, 4).padding(.horizontal, 2)
                        }
                    }
                    .frame(width: m.cellW, height: m.cellH, alignment: .top)
                    .opacity(isLifted ? 0.25 : 1)
                    .offset(x: CGFloat(pos) * m.cellW, y: m.top + CGFloat(i / HomeState.columns) * m.cellH)
                }
            }
        }
        .frame(width: m.size.width, height: m.size.height, alignment: .topLeading)
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(0..<home.pages.count, id: \.self) { i in
                Button { Haptic.tick(); turned = i; send(.page(i)) } label: {
                    Circle().fill(Color.white.opacity(i == page ? 0.95 : 0.32))
                        .frame(width: i == page ? 8 : 6, height: i == page ? 8 : 6)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if home.arranged {
                Button { Haptic.tick(); send(.addPage) } label: {
                    Image(systemName: "plus").font(.system(size: 12, weight: .bold)).foregroundStyle(Look.inkFaint)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // ------------------------------------------------------------------ where a finger is

    /// The slot under a point, going by where things are drawn, not by plain columns. Strict: only
    /// on the grid itself; otherwise held to its nearest row, for a drag that wanders off it.
    private func slotAt(_ p: CGPoint, _ m: Metrics, strict: Bool) -> Int? {
        let y = p.y - m.top
        if strict, y < 0 || y >= m.cellH * CGFloat(HomeState.rows) { return nil }
        let r = min(max(Int(y / m.cellH), 0), HomeState.rows - 1)
        let slots = slotsOf(page)
        let start = r * HomeState.columns
        guard start + HomeState.columns <= slots.count else {
            return start + min(max(Int(p.x / m.cellW), 0), HomeState.columns - 1)
        }
        let positions = HomeState.rowPositions(Array(slots[start..<start + HomeState.columns]))
        let column = Double(p.x / m.cellW)
        if let hit = positions.indices.first(where: { positions[$0].map { column >= $0 && column < $0 + 1 } ?? false }) {
            return start + hit
        }
        // The half column at either end of a row of four: that row's empty slot.
        if let empty = positions.firstIndex(where: { $0 == nil }) { return start + empty }
        return start + min(max(Int(column), 0), HomeState.columns - 1)
    }

    /// Whether a point is on the icon of its slot (a drop there goes into it) rather than beside it.
    private func onIcon(_ p: CGPoint, _ m: Metrics) -> Bool {
        guard let slot = slotAt(p, m, strict: false) else { return false }
        let r = slot / HomeState.columns
        let start = r * HomeState.columns
        let slots = slotsOf(page)
        guard start + HomeState.columns <= slots.count,
              let pos = HomeState.rowPositions(Array(slots[start..<start + HomeState.columns]))[slot % HomeState.columns]
        else { return false }
        let cx = (CGFloat(pos) + 0.5) * m.cellW
        let cy = m.top + CGFloat(r) * m.cellH + m.icon / 2 + 6
        return hypot(p.x - cx, p.y - cy) < m.icon * 0.42
    }

    // ------------------------------------------------------------------ the gestures

    private func changed(_ value: DragGesture.Value, _ m: Metrics) {
        guard var p = press else {
            let started = Date()
            press = Press(start: started, down: value.startLocation, at: value.location, page: page,
                          slot: slotAt(value.startLocation, m, strict: true))
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.holdTime))
                held(started, m)
            }
            return
        }
        p.at = value.location
        let dx = value.location.x - p.down.x
        let dy = value.location.y - p.down.y
        if p.mode == .undecided, abs(dx) + abs(dy) > 8 { p.mode = .swipe }
        if p.mode == .swipe {
            // Past the first or last page it still moves, but grudgingly.
            let edgeOfBook = (dx > 0 && p.page == 0) || (dx < 0 && p.page == home.pages.count - 1)
            swipeX = edgeOfBook ? dx * 0.25 : dx
        }
        press = p
    }

    /// Held still: an app lifts to be carried, if the pages are the arrangement.
    private func held(_ started: Date, _ m: Metrics) {
        guard var p = press, p.start == started, p.mode == .undecided else { return }
        guard slotsOf(p.page)[safe: p.slot] ?? nil != nil else { p.mode = .dead; press = p; return }
        guard home.arranged else {
            p.mode = .dead
            press = p
            show("SET ORDER TO CUSTOM TO ARRANGE")
            return
        }
        Haptic.thud()
        p.mode = .lift
        press = p
        edges(started, m)
    }

    /// Held at a side while carrying, the page turns; past the last page there is a new one.
    private func edges(_ started: Date, _ m: Metrics) {
        Task { @MainActor in
            while let p = press, p.start == started, p.mode == .lift {
                try? await Task.sleep(for: .milliseconds(100))
                guard var p = press, p.start == started, p.mode == .lift else { return }
                let side = p.at.x < Self.edge ? -1 : p.at.x > m.size.width - Self.edge ? 1 : 0
                if side == 0 {
                    p.edgeSince = nil
                } else if let since = p.edgeSince {
                    if Date().timeIntervalSince(since) > 0.65 {
                        p.edgeSince = Date()
                        let next = page + side
                        if next >= 0 {
                            if next >= home.pages.count { send(.addPage) } else { send(.page(next)) }
                            turned = next
                            Haptic.tick()
                        }
                    }
                } else {
                    p.edgeSince = Date()
                }
                press = p
            }
        }
    }

    private func ended(_ value: DragGesture.Value, _ m: Metrics) {
        guard let p = press else { return }
        press = nil
        switch p.mode {
        case .undecided:
            guard let item = slotsOf(p.page)[safe: p.slot] ?? nil else { return }
            Haptic.tick()
            switch item {
            case let .app(key): send(.launch(key)); opened()
            case let .folder(id, _, _): send(.folder(id))
            }
        case .swipe:
            let dx = value.location.x - p.down.x
            if dx < -Self.swipe, p.page < home.pages.count - 1 { turned = p.page + 1; send(.page(p.page + 1)) }
            if dx > Self.swipe, p.page > 0 { turned = p.page - 1; send(.page(p.page - 1)) }
            withAnimation(.easeOut(duration: 0.22)) { swipeX = 0 }
        case .lift:
            guard let from = p.slot, let to = slotAt(p.at, m, strict: false) else { return }
            Haptic.tick()
            send(.drop(fromPage: p.page, fromSlot: from, toPage: page, toSlot: to, into: onIcon(p.at, m)))
        case .dead:
            break
        }
    }

    private func show(_ text: String) {
        note = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if note == text { note = nil }
        }
    }
}

// ------------------------------------------------------------------ a folder

private struct FolderCard: View {
    var home: HomeState
    var rounds: [String: CGImage]
    var folder: (id: Int64, name: String, apps: [String])
    var send: (HomeAction) -> Void
    var opened: () -> Void

    var body: some View {
        let renaming = home.renaming == folder.id
        ZStack {
            Color.black.opacity(0.78)
                .contentShape(Rectangle())
                .onTapGesture { send(.folder(nil)) }
            VStack(spacing: 0) {
                Button { Haptic.tick(); send(.rename(renaming ? nil : folder.id)) } label: {
                    Text(folder.name + (renaming ? "|" : ""))
                        .font(Look.mont(16, .semibold)).foregroundStyle(renaming ? Look.accent : Look.ink)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text(renaming ? "Type the name · return when done" : "Tap the name to rename · hold an app to take it out")
                    .font(Look.mont(9, .semibold)).foregroundStyle(Look.inkFaint)
                    .padding(.bottom, 10)
                ForEach(Array(stride(from: 0, to: folder.apps.count, by: HomeState.columns)), id: \.self) { start in
                    HStack(spacing: 0) {
                        ForEach(folder.apps[start..<min(start + HomeState.columns, folder.apps.count)], id: \.self) { key in
                            if let app = home.apps[key] { member(key, app) }
                        }
                    }
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1C / 255)))
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .onTapGesture {}
            .padding(14)
        }
    }

    private func member(_ key: String, _ app: HomeState.App) -> some View {
        VStack(spacing: 0) {
            RoundIcon(image: rounds[app.pkg], size: 44)
            Text(app.label).font(Look.mont(9, .semibold)).foregroundStyle(Look.ink).lineLimit(1)
                .padding(.top, 4)
        }
        .frame(width: 62)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { Haptic.tick(); send(.launch(key)); opened() }
        .onLongPressGesture(minimumDuration: 0.42) { Haptic.thud(); send(.takeOut(folder: folder.id, key: key)) }
    }
}

// ------------------------------------------------------------------ notifications

private struct NotesCard: View {
    var home: HomeState
    var rounds: [String: CGImage]
    var now: Date?
    var send: (HomeAction) -> Void
    var opened: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("NOTIFICATIONS").font(Look.mont(10)).tracking(2).foregroundStyle(Look.inkDim)
                Spacer()
                if home.notes.contains(where: \.clearable) {
                    Button { Haptic.tick(); send(.dismissAll) } label: {
                        Text("CLEAR ALL").font(Look.mont(10)).tracking(2).foregroundStyle(Look.accent)
                            .padding(.vertical, 10).padding(.horizontal, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            if home.notes.isEmpty {
                Text("Nothing new").font(Look.mont(13, .semibold)).foregroundStyle(Look.inkDim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollView(showsIndicators: false) { rows }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.08)))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.top, 6).padding(.bottom, 8)
    }

    private var rows: some View {
        VStack(spacing: 0) { ForEach(home.notes) { row($0) } }
    }

    private func ago(_ time: Int64) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        let then = Date(timeIntervalSince1970: TimeInterval(time) / 1000)
        let reference = now ?? Date()
        if reference.timeIntervalSince(then) < 60 { return "now" }
        return formatter.localizedString(for: then, relativeTo: reference)
    }

    private func row(_ note: HomeState.Note) -> some View {
        HStack(spacing: 0) {
            RoundIcon(image: rounds[note.pkg], size: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(note.app.uppercased()) · \(ago(note.time))").font(Look.mont(8.5)).tracking(1)
                    .foregroundStyle(Look.inkFaint)
                if !note.title.isEmpty {
                    Text(note.title).font(Look.mont(12.5, .semibold)).foregroundStyle(Look.ink)
                }
                if !note.text.isEmpty {
                    Text(note.text).font(Look.mont(11, .regular)).foregroundStyle(Look.inkDim)
                }
            }
            .lineLimit(1)
            .padding(.leading, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            if note.clearable {
                Button { Haptic.tick(); send(.dismissNote(note.key)) } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Look.inkDim)
                        .frame(width: 40, height: 40).contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .frame(height: 58)
        .contentShape(Rectangle())
        .onTapGesture {
            Haptic.tick()
            let launchable = home.apps.values.contains { $0.pkg == note.pkg }
            send(.openNote(note.key))
            if launchable { opened() }
        }
    }
}

extension Array {
    subscript(safe index: Int?) -> Element? {
        guard let index, indices.contains(index) else { return nil }
        return self[index]
    }
}
