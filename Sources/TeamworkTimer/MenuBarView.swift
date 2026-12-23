import SwiftUI

/// What the status item shows for the current timer (Settings › General › Menu Bar).
enum MenuBarStyle: String, CaseIterable, Identifiable {
    case taskAndTime = "Task and time"
    case time = "Time"
    case icon = "Icon only"
    var id: Self { self }
}

/// The running pill, as in Harvest: a brand-purple pause segment beside the text on the header's slate (Icon
/// only: the segment alone); in the quiet look a capsule in its one soft colour. Every style shows it while a timer runs with "Highlight while running" on;
/// otherwise the status item shows its plain symbol and title, which the menu bar tints.
@MainActor enum MenuBarBadge {
    private static let segment: CGFloat = 18
    private static var cached: (text: String, quiet: Bool, image: NSImage)?
    /// Teamwork's or Keito's logo, to tell the two apps apart. Only in builds made on a Mac that has it in `.logos/`
    /// (see bundle.sh), never in a release: neither company licenses its logo. Without it, the symbols stand in.
    static let mark: NSImage? = Bundle.main.url(forResource: "ServiceMark", withExtension: "svg").flatMap(NSImage.init).map {
        $0.size = NSSize(width: 14 * $0.size.width / $0.size.height, height: 14)
        $0.isTemplate = true
        return $0
    }

    /// `glyph` (play or pause) after the logo, for an item without the pill.
    static func marked(_ glyph: NSImage) -> NSImage {
        guard let mark else { return glyph }
        let height = max(mark.size.height, glyph.size.height), gap: CGFloat = 4
        let image = NSImage(size: NSSize(width: mark.size.width + gap + glyph.size.width, height: height), flipped: false) { _ in
            mark.draw(in: NSRect(origin: NSPoint(x: 0, y: (height - mark.size.height) / 2), size: mark.size))
            glyph.draw(in: NSRect(origin: NSPoint(x: mark.size.width + gap, y: (height - glyph.size.height) / 2), size: glyph.size))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The pill showing `text` (empty: the segment alone, a square), or nil while paused or when `highlight`
    /// (the "Highlight while running" setting) is off.
    static func image(running: Bool, highlight: Bool, text: String) -> NSImage? {
        guard running && highlight else { return nil }
        let quiet = Look.quiet
        if let cached, cached.text == text, cached.quiet == quiet { return cached.image }
        let ink = quiet ? Look.pillInk : .white
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: quiet ? .medium : .semibold), .foregroundColor: ink,
        ])
        let glyph = NSImage(systemSymbolName: Product.stopSymbol, accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 8, weight: .black).applying(.init(paletteColors: [ink])))!
        let height: CGFloat = 18, padding: CGFloat = 6
        let segment = quiet && !text.isEmpty ? segment + 1 : segment // the icon clear of the capsule's round end
        let labelSize = label.size()
        let size = NSSize(width: text.isEmpty ? segment : segment + padding + ceil(labelSize.width) + padding, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            let corner = quiet ? height / 2 : 4
            NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).addClip()
            (quiet ? Look.pill : NSColor(Brand.slate)).setFill()
            rect.fill()
            if !quiet {
                NSColor(Brand.purpleFill).setFill()
                NSRect(x: 0, y: 0, width: segment, height: height).fill()
            }
            // The pill itself says "running", so the logo can take the glyph's place.
            let icon = mark ?? glyph, scale = mark == nil ? 1 : 12 / icon.size.height
            let iconSize = NSSize(width: icon.size.width * scale, height: icon.size.height * scale)
            let box = NSRect(origin: NSPoint(x: (segment - iconSize.width) / 2, y: (height - iconSize.height) / 2), size: iconSize)
            let context = NSGraphicsContext.current!.cgContext
            context.beginTransparencyLayer(auxiliaryInfo: nil) // so the ink below covers the icon alone
            icon.draw(in: box)
            ink.setFill()
            box.fill(using: .sourceAtop)
            context.endTransparencyLayer()
            label.draw(at: NSPoint(x: segment + (quiet ? 2 : padding), y: (height - labelSize.height) / 2))
            return true
        }
        cached = (text, quiet, image)
        return image
    }
}

/// Search plus Pinned / Recent / Starred Projects; used by the popover and the New Timer sheet.
struct WorkPicker: View {
    @Environment(Store.self) private var store
    var maxHeight: CGFloat?
    let start: (WorkItem) -> Void
    @State private var query = ""
    @State private var scope: Project?
    @State private var results: [WorkItem] = []

    var body: some View {
        VStack(spacing: 0) {
            SearchField(prompt: scope.map { "Search \($0.name)…" } ?? (Product.isKeito ? "Search tasks, projects and clients" : "Search tasks and projects, or paste a link"), text: $query) {
                if let first = results.first { pick(first) }
            }
            ScreenDivider()
            ScrollView { list.padding(.bottom, Space.s) }
                .frame(maxHeight: maxHeight)
                .fixedSize(horizontal: false, vertical: maxHeight != nil)
        }
        .task(id: "\(scope?.id ?? .none)|\(query)") {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            // A pasted task link resolves to that task.
            if taskID(fromLink: query) != nil {
                results = await store.item(fromLink: query).map { [$0] } ?? []
            } else {
                results = await store.search(query, in: scope)
            }
        }
    }

    @ViewBuilder private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let scope {
                Button { self.scope = nil; query = "" } label: {
                    Label(scope.name, systemImage: "chevron.left").fontWeight(.semibold)
                }
                .buttonStyle(RowStyle())
                .accessibilityHint("Back to all projects")
                rows(results, showsProject: false)
            } else if !query.isEmpty {
                rows(results)
                if results.isEmpty { emptyNote("No tasks or projects match “\(query)”.") }
            } else {
                if !store.pins.isEmpty {
                    SectionHeader("Pinned")
                    rows(store.pins, numbered: true)
                }
                let running = store.timers.compactMap(store.workItem(for:))
                let fresh = { (item: WorkItem) in !store.isPinned(item) && !running.contains { $0.sameTarget(as: item) } }
                let due = store.dueToday.filter(fresh)
                if !due.isEmpty {
                    SectionHeader("Due Today")
                    rows(due)
                }
                let recents = store.recents.filter { item in fresh(item) && !due.contains { $0.sameTarget(as: item) } }
                if !recents.isEmpty {
                    SectionHeader("Recent")
                    rows(recents)
                }
                if !store.starred.isEmpty {
                    SectionHeader(Store.Section.starred.rawValue)
                    ForEach(store.starred) { project in
                        ProjectRow(project: project, open: { scope = project }, start: { pick(WorkItem(project: project)) })
                    }
                }
                if store.pins.isEmpty && due.isEmpty && recents.isEmpty && store.starred.isEmpty {
                    emptyNote("\(Product.isKeito ? "Search for a task, project or client." : "Search for a task or project, or paste a Teamwork task link.") Pin what you repeat to start it in one click next time.")
                }
            }
        }
    }

    private func rows(_ items: [WorkItem], numbered: Bool = false, showsProject: Bool = true) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            WorkRow(item: item, shortcut: numbered && index < 9 ? index + 1 : nil, showsProject: showsProject) { pick(item) }
        }
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.note)
            .padding(.horizontal, Space.edge)
            .padding(.vertical, Space.m)
    }

    private func pick(_ item: WorkItem) {
        query = ""
        scope = nil
        start(item)
    }
}

/// A task or project title that opens it in Teamwork with one click. Quiet until hovered:
/// then it underlines, shows ↗ and the link cursor. Semibold, or in the quiet look as heavy as the text it's in.
struct TitleLink: View {
    @Environment(\.openURL) private var openURL
    let title: String
    let url: URL?
    var lineLimit = 2
    @State private var hovering = false
    @State private var lastOpened = Date.distantPast
    private var weight: Font.Weight? { Look.quiet ? nil : .semibold }

    var body: some View {
        if let url {
            Button {
                // A double-click on the row shouldn't open two tabs.
                guard Date.now.timeIntervalSince(lastOpened) > 1 else { return }
                lastOpened = .now
                openURL(url)
            } label: {
                // The ↗ is always laid out and only shown on hover: appended on hover, it could push the title
                // onto another line and make the row (and the popover) jump. The quiet look goes without it.
                (Look.quiet ? Text(title) : Text("\(title) \(Text(Image(systemName: "arrow.up.right")).foregroundStyle(.primary.opacity(hovering ? 1 : 0)))"))
                    .fontWeight(weight)
                    .lineLimit(lineLimit)
                    .multilineTextAlignment(.leading)
                    .underline(hovering)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hovering = $0 }
            .help((Look.quiet ? "\(title)\n" : "") + Product.openTitle(url)) // a quiet row may cut its title short
            .accessibilityLabel("\(title), \(Product.openTitle(url).replacing("Open", with: "open", maxReplacements: 1))")
            .accessibilityAddTraits(.isLink)
        } else {
            Text(title).fontWeight(weight).lineLimit(lineLimit)
        }
    }
}

/// Group label in small caps (the quiet look: as written), aligned with row text; optional trailing value (e.g. a
/// day total).
struct SectionHeader: View {
    let title: String
    var trailing: String?
    init(_ title: String, trailing: String? = nil) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            if Look.quiet { Text(title) } else { Text(title.uppercased()).tracking(0.6) }
            Spacer()
            if let trailing { Text(trailing).monospacedDigit() }
        }
        .font(Look.quiet ? .callout.weight(.medium) : .caption.weight(.semibold))
        .foregroundStyle(.note)
        .padding(.horizontal, Space.edge)
        .padding(.top, Space.l)
        .padding(.bottom, Look.quiet ? Space.xxs : Space.xs)
        .background(.background) // opaque when pinned over scrolling rows in the window
        .accessibilityAddTraits(.isHeader)
    }
}

/// A starred project that opens its task list; start, pin and unstar from the context menu. `trailing` sits before
/// the chevron (Starred Projects: the week's time on it).
struct ProjectRow<Trailing: View>: View {
    @Environment(Store.self) private var store
    let project: Project
    let open: () -> Void
    let start: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let item = WorkItem(project: project)
        Button(action: open) {
            HStack(spacing: Space.s) {
                Text(project.name).lineLimit(1)
                Spacer(minLength: Space.s)
                trailing
                Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(RowStyle())
        .runningHighlight(store.timer(for: item)?.running == true)
        .accessibilityHint("Shows the project's tasks")
        .contextMenu {
#if !KEITO // time goes on a task there, and nothing is starred
            Button("Start Timer on Project", action: start)
            Button(store.isPinned(item) ? "Unpin Project" : "Pin Project") { store.togglePin(item) }
            Button("Unstar Project") { Task { await store.setStarred(project, false) } }
#endif
        }
    }
}

extension ProjectRow where Trailing == EmptyView {
    init(project: Project, open: @escaping () -> Void, start: @escaping () -> Void) {
        self.init(project: project, open: open, start: start) { EmptyView() }
    }
}

/// A startable project/task. ⌘1–⌘9 start the first nine pins. The title opens it in Teamwork, as on the day rows.
/// In pickers (the popover) the rest of the row starts it; in the window's lists (`startButton`) a Start button
/// does, like the popover's day rows, so a stray click or double-click never starts anything.
/// With `log`, a Log button beside Start logs time without a timer (`startButton` rows only).
struct WorkRow: View {
    @Environment(Store.self) private var store
    let item: WorkItem
    var shortcut: Int?
    /// Off inside the pinned list itself, where every row is pinned.
    var showsPin = true
    /// Off inside a project's own task list.
    var showsProject = true
    /// In place of the project line: My Tasks shows the task list there, its section header names the project.
    var detail: String?
    /// Shown before Start: when it's due, or how late (My Tasks).
    var due: Date?
    var startButton = false
    var log: (() -> Void)?
    let start: () -> Void
    @State private var hovering = false

    var body: some View {
        let pinned = store.isPinned(item)
        let url = store.webURL(projectId: item.projectId, taskId: item.taskId, ticket: item.ticket)
        let running = store.timer(for: item)?.running == true
        Group {
            if Look.quiet {
                quiet(pinned: pinned, running: running, url: url)
            } else if startButton {
                HStack(spacing: Space.s) {
                    labels(pinned: pinned, running: running, url: url)
                    startControl
                    // Last, so it lines up down the list whatever Start / Resume / Running takes.
                    if let log {
                        Button(action: log) { Label("Log", systemImage: "clock.badge.checkmark") }
                            .buttonStyle(RowIconStyle()) // the timer rows' Log chip
                            .help("Log time without starting a timer")
                            .accessibilityLabel("Log time to \(item.title)")
                    }
                }
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
                .accessibilityElement(children: .contain)
            } else {
                HStack(spacing: Space.s) {
                    labels(pinned: pinned, running: running, url: url)
                    // Quiet lists: the start affordance appears on hover.
                    Image(systemName: "play.fill")
                        .foregroundStyle(.tint)
                        .opacity(hovering ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: hovering)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .startsOnClick(shortcut, start)
                // On the row, not the start button behind it, so it stays on while the pointer is over the title.
                .onHover { hovering = $0 }
                .modifier(SpokenStart(url: url, start: start))
            }
        }
        .runningHighlight(running)
        .contextMenu {
            Button("Start Timer", action: start)
            if let log { Button("Log Time…", action: log) }
            Button(pinned ? "Unpin" : "Pin") { store.togglePin(item) }
            if let url { Link(Product.openTitle(url), destination: url) }
        }
        .accessibilityLabel([item.title, detail ?? item.subtitle, due.map { Self.due($0).spoken }, pinned ? "pinned" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAction(named: pinned ? "Unpin" : "Pin") { store.togglePin(item) }
    }

    /// One line. A list to act on (`startButton`) has Start on the row and Log in the margin; in a picker the row starts it.
    @ViewBuilder private func quiet(pinned: Bool, running: Bool, url: URL?) -> some View {
        let name = item.name
        let row = QuietRow(title: name.title, detail: detail ?? name.place.first { showsProject || $0 != item.projectName }, url: url) {
            if running {
                LiveDot()
            } else if !startButton {
                Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(Look.softLabel).opacity(hovering ? 1 : 0).allowsHitTesting(false)
            }
        } value: {
            HStack(spacing: Space.s) {
                if running || shortcut != nil || pinned && showsPin || due != nil {
                    HStack(spacing: Space.xs) {
                        if running { Text("Running").foregroundStyle(.note) }
                        marks(pinned: pinned, running: false)
                    }
                    .allowsHitTesting(false)
                }
                if startButton && !running { RowButton(label: "Start \(name.title)", help: "Start", action: start) }
            }
        } trail: {
            if let log, startButton {
                MarginButton("Log time to \(name.title)", "clock.badge.checkmark", help: "Log time without starting a timer", shown: hovering, action: log)
            }
        }
        if startButton {
            row.rowWash(hovering).onHover { hovering = $0 }.accessibilityElement(children: .contain)
        } else {
            row.startsOnClick(shortcut, start).onHover { hovering = $0 }.modifier(SpokenStart(url: url, start: start))
        }
    }

    @ViewBuilder private func labels(pinned: Bool, running: Bool, url: URL?) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs / 2) {
            TitleLink(title: item.title, url: url).allowsHitTesting(url != nil)
            if let subtitle = detail ?? (showsProject ? item.subtitle : nil) {
                Text(subtitle).font(.callout).foregroundStyle(.rowSecondary(running)).lineLimit(1).allowsHitTesting(false)
            }
        }
        Spacer(minLength: Space.s)
        marks(pinned: pinned, running: running).allowsHitTesting(false)
    }

    /// Its ⌘ number or a pin, and when it's due.
    private func marks(pinned: Bool, running: Bool) -> some View {
        Group {
            if let shortcut {
                Text("⌘\(shortcut)").font(.callout).monospacedDigit().foregroundStyle(.rowSecondary(running))
            } else if pinned && showsPin {
                Image(systemName: "pin.fill").font(.caption).foregroundStyle(.note)
            }
            if let due {
                let label = Self.due(due)
                Text(label.text)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(label.late ? AnyShapeStyle(.red) : label.today ? AnyShapeStyle(Brand.purple)
                                     : AnyShapeStyle(.rowSecondary(running)))
                    .help(due.formatted(date: .complete, time: .omitted))
            }
        }
    }

    /// "Today", "Tomorrow", a weekday this week, else the date; past it, how many days late. In words too, so
    /// lateness isn't colour alone.
    static func due(_ due: Date, now: Date = .now) -> (text: String, spoken: String, late: Bool, today: Bool) {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: due)).day ?? 0
        switch days {
        case ..<(-1): return ("\(-days) days late", "\(-days) days overdue", true, false)
        case -1: return ("Yesterday", "due yesterday", true, false)
        case 0: return ("Today", "due today", false, true)
        case 1: return ("Tomorrow", "due tomorrow", false, false)
        case 2...6:
            let day = due.formatted(.dateTime.weekday(.wide))
            return (day, "due \(day)", false, false)
        default:
            let sameYear = calendar.isDate(due, equalTo: now, toGranularity: .year)
            let date = sameYear ? due.formatted(.dateTime.day().month(.abbreviated)) : due.formatted(.dateTime.day().month(.abbreviated).year())
            return (date, "due \(date)", false, false)
        }
    }

    /// Start, or Resume / Running when this work already has a timer (Teamwork allows one per task).
    @ViewBuilder private var startControl: some View {
        let timer = store.timer(for: item)
        if timer?.running == true {
            HStack(spacing: Space.xs) {
                LiveDot()
                Text("Running").foregroundStyle(.rowSecondary(true))
            }
            .accessibilityElement(children: .combine)
        } else {
            Button(action: start) { Label(timer == nil ? "Start" : "Resume", systemImage: "clock") }
                .buttonStyle(StartPauseStyle()) // grey until hovered, as on timer and day rows: a list of purple Starts was all noise
                .accessibilityLabel("\(timer == nil ? "Start" : "Resume") \(item.title)")
        }
    }
}

private extension View {
    /// A click on the row starts it. The start button sits behind the row rather than around it, so the title link
    /// isn't nested in a button. Everything but the link lets clicks through to it.
    func startsOnClick(_ shortcut: Int?, _ start: @escaping () -> Void) -> some View {
        background {
            Button(action: start) { Color.clear }
                .buttonStyle(RowStyle())
                .keyboardShortcut(shortcut.map { KeyboardShortcut(KeyEquivalent(Character(String($0))), modifiers: .command) })
        }
    }
}

/// Such a row to VoiceOver: one button, with its link as an action.
private struct SpokenStart: ViewModifier {
    @Environment(\.openURL) private var openURL
    let url: URL?
    let start: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Starts a timer")
            .accessibilityAction { start() }
            .accessibilityActions {
                if let url { Button(Product.openTitle(url)) { openURL(url) } }
            }
    }
}

/// Harvest-style timer row: task (up to two lines), project and notes; time and one Start/Pause button.
/// Edit and Log icons appear beside the time on hover; every action is also in the context menu and VoiceOver actions.
struct TimerRow: View {
    @Environment(Store.self) private var store
    let timer: TWTimer
    /// Nil in Stint for Keito, where stopping a timer logs it.
    var onLog: (() -> Void)?
    var onEdit: (() -> Void)?
    /// Names the day set in Edit Timer, where the list around the row doesn't already (Timers, a week, a month).
    var showsDay = false
    @State private var hovering = false

    var body: some View {
        Group { if Look.quiet { quiet } else { classic } }
            .modifier(TimerMenu(timer: timer, onLog: onLog, onEdit: onEdit))
    }

    /// One line, like the entries around it; `TimerPlayer` is the quiet look's big one.
    private var quiet: some View {
        let name = store.name(of: timer), action = timer.running ? Product.stop : "Start"
        return QuietRow(title: name.title, detail: name.place.first,
                        url: store.webURL(projectId: timer.projectId, taskId: timer.taskId, ticket: timer.ticket)) {
        } value: {
            HStack(spacing: Space.s) {
                ElapsedText(timer: timer).foregroundStyle(timer.running ? AnyShapeStyle(Look.softLabel) : .note)
                RowButton(label: "\(action) \(name.title)", symbol: timer.running ? Product.stopSymbol : "play.fill", help: action) {
                    Task { await store.toggle(timer) }
                }
            }
        } trail: {
            if let onEdit { MarginButton("Edit \(name.title)", "pencil", help: "Edit task or notes", shown: hovering, action: onEdit) }
        }
        .rowWash(hovering)
        .onHover { hovering = $0 }
    }

    private var classic: some View {
        let title = store.title(of: timer)
        let project = store.subtitle(of: timer)
        let notes = timer.description.isEmpty || timer.description == title || timer.ticket != nil ? nil : timer.description
        let day = showsDay ? store.logStarts[timer.id].map(\.dayName) : nil
        return HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                // Edit and Log share the title's line, beside the time: under Start/Pause they held an empty band
                // below two-line rows (purple on the running one). Width kept while hidden, so the title doesn't
                // rewrap; project and notes keep the full width. Hidden also means out of the click and Tab order;
                // VoiceOver reaches both through the row's actions.
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    TitleLink(title: title, url: store.webURL(projectId: timer.projectId, taskId: timer.taskId, ticket: timer.ticket))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Space.xxs) {
                        if let onEdit {
                            Button(action: onEdit) { Label("Edit", systemImage: "square.and.pencil") }
                                .help("Edit task or notes")
                                .accessibilityLabel("Edit \(title)")
                        }
                        if let onLog {
                            Button(action: onLog) { Label("Log", systemImage: "clock.badge.checkmark") }
                                .help("Stop and log time")
                                .accessibilityLabel("Log \(title)")
                        }
                    }
                    .buttonStyle(RowIconStyle())
                    .opacity(hovering ? 1 : 0)
                    .disabled(!hovering)
                    .accessibilityHidden(!hovering)
                    .animation(.easeOut(duration: 0.15), value: hovering)
                    .frame(height: 0) // overhang the title's line rather than push the project down
                }
                if project != nil || day != nil {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        if let project { Text(project).lineLimit(1) }
                        if let day {
                            // The form's own calendar glyph: the day was chosen there. Not a Label: its gap
                            // between glyph and text is as wide as the one to the project.
                            HStack(alignment: .firstTextBaseline, spacing: Space.xxs) {
                                Image(systemName: "calendar").imageScale(.small)
                                Text(day)
                            }
                                .font(.callout)
                                .fixedSize()
                                .accessibilityElement(children: .combine)
                                .help("Logs on this day. Change it in Edit.")
                                .accessibilityLabel("Logs \(day)")
                        }
                    }
                    .foregroundStyle(.rowSecondary(timer.running))
                }
                if let notes { Text(notes).font(.callout).foregroundStyle(.rowSecondary(timer.running)).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                ElapsedText(timer: timer)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(timer.running ? .primary : .secondary)
                    // Drawn in the gap before the time, centred: as a sibling it took width from the title, which
                    // rewrapped on every Start and Pause.
                    .overlay(alignment: .leading) {
                        if timer.running { LiveDot().offset(x: -(Space.m + 7) / 2) }
                    }
                startPause(title)
            }
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .runningHighlight(timer.running)
        // Start/Pause settles in (wash, button, live dot) rather than flashing; the row's height doesn't change.
        .animation(.easeOut(duration: 0.2), value: timer.running)
        .contentShape(.rect)
        .onHover { hovering = $0 }
    }

    /// The row's one primary control. Text plus a filled/bordered style, so state isn't colour alone.
    @ViewBuilder private func startPause(_ title: String) -> some View {
        if timer.running {
            Button { Task { await store.toggle(timer) } } label: { Label(Product.stop, systemImage: Product.stopSymbol) }
                .buttonStyle(StartPauseStyle(filled: true))
                .accessibilityLabel("\(Product.stop) \(title)")
        } else {
            Button { Task { await store.toggle(timer) } } label: { Label("Start", systemImage: "clock") }
                .buttonStyle(StartPauseStyle())
                .accessibilityLabel("Start \(title)")
        }
    }
}

/// What a running or paused timer offers besides its button: the context menu, the same to VoiceOver, and Discard's
/// question in the row's place. Without a timer the row stays as it is.
struct TimerMenu: ViewModifier {
    @Environment(Store.self) private var store
    let timer: TWTimer?
    var onLog: (() -> Void)?
    var onEdit: (() -> Void)?
    /// The timer the question is about: the quiet look's player can move on to another one under it.
    @State private var discarding: RemoteID?

    func body(content: Content) -> some View {
        if let timer, discarding == timer.id {
            // A Keito entry that carried on keeps the time it held before.
            let kept = Product.isKeito ? TimeInterval(timer.duration) : 0
            ConfirmRow(question: "Discard this timer?",
                       detail: "\(Look.quiet ? store.name(of: timer).title : store.title(of: timer)) · \((store.elapsed(timer) - kept).hoursMinutes) won't be logged",
                       action: "Discard", cancel: { discarding = nil }) {
                discarding = nil
                Task { await store.discard(timer) }
            }
        } else {
            content
                .contextMenu {
                    if let timer {
                        Button(timer.running ? Product.stop : "Start") { Task { await store.toggle(timer) } }
                        if let onLog { Button("Log…", action: onLog) }
                        items(timer)
                    }
                }
                .accessibilityElement(children: .contain)
                // The context menu alone isn't reliably reachable with VoiceOver.
                .accessibilityActions {
                    if let timer {
                        if let onLog { Button("Log", action: onLog) }
                        if let onEdit { Button("Edit Task or Notes", action: onEdit) }
                        if let item = store.workItem(for: timer) {
                            Button(store.isPinned(item) ? "Unpin" : "Pin") { store.togglePin(item) }
                        }
                        Button("Discard Timer") { discarding = timer.id }
                    }
                }
        }
    }

    @ViewBuilder private func items(_ timer: TWTimer) -> some View {
        if let onEdit { Button("Edit Task or Notes…", action: onEdit) }
        if let item = store.workItem(for: timer) {
            Button(store.isPinned(item) ? "Unpin" : "Pin") { store.togglePin(item) }
        }
        if let url = store.webURL(projectId: timer.projectId, taskId: timer.taskId, ticket: timer.ticket) {
            Link(Product.openTitle(url), destination: url)
        }
        Divider()
        Button("Discard Timer…", role: .destructive) { discarding = timer.id }
    }
}

extension View {
    /// The running timer's row, wherever it's listed: a full-width brand-purple wash with a bar down its leading
    /// edge, like Harvest's grey running row, so it's found at a glance. Paused rows stay plain. Static: it only
    /// changes when the timer starts or pauses. Its grey text uses `rowSecondary`. The quiet look has a dot in the
    /// row's margin instead.
    func runningHighlight(_ running: Bool) -> some View {
        background(running && !Look.quiet ? Brand.purple.opacity(0.12) : .clear)
            .overlay(alignment: .leading) {
                if running && !Look.quiet { Brand.purple.frame(width: 3).accessibilityHidden(true) }
            }
    }
}

extension ShapeStyle where Self == AnyShapeStyle {
    /// Grey text. In the quiet look dark enough for a row's wash as well: 5.1:1 there, where the system's grey is 3.9:1.
    static var note: AnyShapeStyle { Look.quiet ? AnyShapeStyle(.primary.opacity(0.68)) : AnyShapeStyle(.secondary) }

    /// Grey text on a row, a step darker on the running wash: the system grey is 3.8:1 there (4.5:1 needed).
    static func rowSecondary(_ running: Bool) -> AnyShapeStyle {
        running ? AnyShapeStyle(.primary.opacity(0.7)) : .note
    }
}

/// Full-width list rows, padded like the day list, with a faint brand-purple hover wash. `dense`: one-line
/// summary rows (This Month's weeks).
struct RowStyle: ButtonStyle {
    var dense = false

    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, dense: dense) }

    private struct Row: View {
        let configuration: Configuration
        let dense: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, Space.edge)
                .padding(.vertical, dense ? Space.xxs + 2 : Look.quiet ? 0 : Space.s)
                .frame(maxWidth: .infinity, minHeight: dense ? 0 : Look.quiet ? Look.row : 44, alignment: .leading)
                .contentShape(.rect)
                .background(Brand.purple.opacity(!isEnabled || Look.quiet ? 0 : configuration.isPressed ? 0.12 : hovering ? 0.06 : 0))
                .rowWash(Look.quiet && isEnabled && (hovering || configuration.isPressed), pressed: configuration.isPressed)
                // Lights up at once under the pointer, fades as it leaves: sweeping a list leaves a short trail.
                .animation(hovering ? nil : .easeOut(duration: 0.15), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// A row's Start (grey) and Pause (`filled`, brand purple), drawn like the Edit and Log chips beside them. Always as
/// wide as the wider of the two, so a timer keeps its width when it toggles and every row's Start lines up, Timers
/// and Logged alike. Under the pointer Start washes brand purple and Pause deepens to the press purple, easing in
/// and out (the native bezel can't animate a hover); a press gives a little, except under Reduce Motion.
struct StartPauseStyle: ButtonStyle {
    var filled = false

    func makeBody(configuration: Configuration) -> some View { Control(configuration: configuration, filled: filled) }

    private struct Control: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let configuration: Configuration
        let filled: Bool
        @State private var hovering = false

        var body: some View {
            let active = hovering || configuration.isPressed
            ZStack {
                Label("Start", systemImage: "clock").hidden()
                Label(Product.stop, systemImage: Product.stopSymbol).hidden()
                if Product.isKeito { Label("Resume", systemImage: "clock").hidden() } // today's entries
                configuration.label
            }
            .foregroundStyle(filled ? AnyShapeStyle(.white) : active ? AnyShapeStyle(Brand.purple) : AnyShapeStyle(.primary))
            .padding(.horizontal, Space.s)
            .frame(minHeight: 24) // a regular native button's height, so rows keep theirs
            .background(fill(active), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }

        private func fill(_ active: Bool) -> AnyShapeStyle {
            if filled { return AnyShapeStyle(active ? Brand.purplePress : Brand.purpleFill) }
            return active ? AnyShapeStyle(Brand.purple.opacity(configuration.isPressed ? 0.2 : 0.12))
                          : AnyShapeStyle(.quaternary.opacity(0.6))
        }
    }
}

/// A row's secondary icons (Edit, Log): quiet grey at rest, brand purple under the pointer, deeper when pressed.
struct RowIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Icon(configuration: configuration) }

    private struct Icon: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            let active = hovering || configuration.isPressed
            configuration.label
                .labelStyle(.iconOnly)
                .font(.body.weight(.medium))
                .foregroundStyle(active ? AnyShapeStyle(Brand.purple) : AnyShapeStyle(.secondary))
                .frame(minWidth: 30, minHeight: 22)
                .background(active ? AnyShapeStyle(Brand.purple.opacity(configuration.isPressed ? 0.2 : 0.12))
                                   : AnyShapeStyle(.quaternary.opacity(0.6)),
                            in: .rect(cornerRadius: 7, style: .continuous))
                .contentShape(.rect)
                .onHover { hovering = $0 }
                .animation(hovering ? nil : .easeOut(duration: 0.15), value: hovering)
        }
    }
}

/// A timer's h:mm on the store's clock. A leaf, so each second re-renders this text rather than its row.
struct ElapsedText: View {
    @Environment(Store.self) private var store
    let timer: TWTimer

    var body: some View {
        let elapsed = store.elapsed(timer, at: store.menuBarNow)
        // ponytail: no rolling digits (numericText) here or in totals: rolling held the main thread ~0.75 s each minute.
        Text(elapsed.hoursMinutes)
            .accessibilityLabel("\(timer.running ? "Running" : "Paused"), \(elapsed.spoken)")
    }
}
