import SwiftUI

/// The menu bar popover, modelled on Harvest's: day header, week strip with daily totals,
/// the day's timers and logged entries with one Start button each, and a bottom bar.
struct MenuBarView: View {
    @Environment(Store.self) private var store

    enum Screen: Equatable {
        case day, newTimer, pinned, logAll, summary
        case log(TWTimer), edit(TWTimer), editEntry(TimeEntry), logWork(WorkItem)
    }

    @State private var screen = Screen.day
    @State private var day = Calendar.current.startOfDay(for: .now)
    /// Bumped on each open of the (reused) popover, to reload.
    @State private var opens = 0

    private var calendar: Calendar { .current }
    private var week: DateInterval { calendar.dateInterval(of: .weekOfYear, for: day)! }
    private var isToday: Bool { calendar.isDateInToday(day) }
    /// nil until the week has loaded once (then cached in the store).
    private var weekEntries: [TimeEntry]? { store.weeks[week.start] }

    var body: some View {
        Group {
            if !store.isSignedIn {
                signedOut
            } else {
                switch screen {
                case .day: dayScreen
                case .newTimer:
                    VStack(spacing: 0) {
                        ScreenHeader("New Timer") { screen = .day }
                        WorkPicker(maxHeight: 420) { item in start(item) }
                    }
                case .summary:
                    TimeSummary(back: { screen = .day }, openWeek: { show(.week) })
                case .pinned:
                    VStack(spacing: 0) {
                        ScreenHeader("Pinned") { screen = .day }
                        PinnedList(log: { screen = .logWork($0) }) { item in start(item) }
                    }
                case .logAll: LogAllView { screen = .day }
                case .log(let timer): LogView(timer: timer) { screen = .day }
                case .edit(let timer): EditTimerView(timer: timer) { screen = .day }
                case .editEntry(let entry): EditEntryView(entry: entry) { screen = .day }
                case .logWork(let item): LogWorkView(item: item) { screen = .day }
                }
            }
        }
        .frame(width: 500)
        // Every screen at its full height: the menu-bar window otherwise squeezed rows that may shrink
        // (a Log form's duration note ended up drawn over the next row).
        .fixedSize(horizontal: false, vertical: true)
        // Opaque like Harvest: reads cleanly over busy windows, unlike glass behind dense text.
        .background(.background)
        .tint(Brand.purple)
        .dropDestination(for: URL.self) { urls, _ in
            return startTask(from: urls)
        }
        // The popover keeps its content between opens: each open starts on today and reloads.
        .onReceive(NotificationCenter.default.publisher(for: StatusItem.willOpen)) { _ in
            screen = .day
            day = calendar.startOfDay(for: .now)
            opens += 1
        }
        .task(id: opens) {
            await store.refresh()
            await store.loadStarred()
            await store.refreshDueToday()
        }
        // Revalidates the (cached) week on every open (entries edited on the web), on week change, after anything
        // is logged, and once the user ID arrives (it can still be loading when the popover first opens after launch).
        .task(id: "\(opens)|\(week.start.timeIntervalSince1970)|\(store.logRevision)|\(store.userId ?? 0)") {
            await store.loadWeek(containing: day)
        }
    }

    // MARK: Day screen

    private var dayScreen: some View {
        VStack(spacing: 0) {
            header
            WeekStrip(week: week, selected: $day, totals: loggedTotals)
            Divider()
            // Just below the week strip, over the list: every confirmed write lands back on this screen.
            dayList.overlay { ToastOverlay() }
            bottomBar
        }
        // Day navigation from the keyboard, as in Harvest.
        .background {
            Button("Previous Day") { shiftDay(-1) }.keyboardShortcut(.leftArrow, modifiers: []).hidden()
            Button("Next Day") { shiftDay(1) }.keyboardShortcut(.rightArrow, modifiers: []).hidden()
        }
    }

    private var header: some View {
        let title = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        return ScreenHeader(title: isToday ? "Today: \(title)" : title) {
            if !isToday {
                Button("Today") { day = calendar.startOfDay(for: .now) }
                    .buttonStyle(PressStyle())
                    .font(.callout.weight(.medium))
                    .keyboardShortcut("t")
            } else if let target = store.target(in: calendar.dateInterval(of: .day, for: day)!) {
                TodayTotal(logged: loggedTotals[day] ?? 0, target: target)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
    }

    /// Logged minutes per day. Each day's timers are added by the views that show them
    /// (`TodayTotal`, the strip's cells): reading the clock here re-rendered the whole popover every second.
    private var loggedTotals: [Date: TimeInterval] {
        var totals: [Date: TimeInterval] = [:]
        for entry in weekEntries ?? [] {
            guard let logged = entry.timeLogged else { continue }
            totals[calendar.startOfDay(for: logged), default: 0] += TimeInterval(entry.minutes * 60)
        }
        return totals
    }

    private var entriesForDay: [TimeEntry] {
        (weekEntries ?? [])
            .filter { $0.timeLogged.map { calendar.isDate($0, inSameDayAs: day) } ?? false }
            .sorted { ($0.timeLogged ?? .distantPast) < ($1.timeLogged ?? .distantPast) }
    }

    private var dayList: some View {
        let entries = entriesForDay
        // Today's, or the ones given this day in Edit Timer.
        let timers = store.timers(in: calendar.dateInterval(of: .day, for: day)!)
        return ScrollView {
            VStack(spacing: 0) {
                // Labelled as in the window's Today page: a paused timer and a logged entry otherwise look alike.
                if !timers.isEmpty { SectionHeader("Timers") }
                ForEach(timers) { timer in
                    TimerRow(timer: timer, onLog: { screen = .log(timer) }, onEdit: { screen = .edit(timer) })
                    RowDivider()
                }
                if !entries.isEmpty {
                    SectionHeader("Logged", trailing: TimeInterval(entries.reduce(0) { $0 + $1.minutes } * 60).hoursMinutes)
                }
                ForEach(entries) { entry in
                    DayEntryRow(entry: entry, onStart: start) { screen = .editEntry(entry) }
                    RowDivider()
                }
                if timers.isEmpty && entries.isEmpty && weekEntries == nil {
                    ProgressView().controlSize(.small).padding(.vertical, Space.xxl + Space.m)
                } else if timers.isEmpty && entries.isEmpty {
                    VStack(spacing: Space.s) {
                        Text(isToday ? "Nothing tracked yet today" : "Nothing logged on this day")
                            .foregroundStyle(.secondary)
                        Button("Start a Timer") { screen = .newTimer }
                            .buttonStyle(.borderedProminent)
                            .tint(Brand.purpleFill)
                    }
                    .padding(.vertical, Space.xxl + Space.m)
                }
            }
        }
        .frame(maxHeight: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var bottomBar: some View {
        ActionBar {
            Button { screen = .newTimer } label: { Image(systemName: "plus").frame(width: 22, height: 20) }
                .buttonStyle(.borderedProminent)
                .tint(Brand.purpleFill)
                .keyboardShortcut("n")
                .help("New Timer (⌘N)")
                .accessibilityLabel("New Timer")
            Button { screen = .pinned } label: { Image(systemName: "pin").frame(width: 22, height: 20) }
                .help("Pinned")
                .accessibilityLabel("Pinned")
            Button { screen = .summary } label: { Image(systemName: "chart.bar").frame(width: 22, height: 20) }
                .help("Time Summary")
                .accessibilityLabel("Time Summary")
            if !store.timers.isEmpty {
                Button { screen = .logAll } label: {
                    Label(store.timers.count == 1 ? "Log Timer" : "Log All", systemImage: "checkmark")
                }
                .fixedSize() // never "Lo…" next to Open Window
                .help("Log timers to Teamwork")
            }
            Spacer()
            // Split button: click opens the main window; its arrow holds what the gear menu used to.
            Menu {
                if let site = store.webSite { Link("Open Teamwork in Browser", destination: site) }
                Button("Settings…", action: showSettings)
                Divider()
                Button("Quit Stint") { NSApp.terminate(nil) }
            } label: {
                Label("Open Window", systemImage: "macwindow")
            } primaryAction: {
                showWindow()
            }
            .menuStyle(.button)
            .fixedSize()
            .help("Open the Stint window (⌘0)")
        }
        .background {
            // ⌘, ⌘0 ⌘Q and ⌘1–⌘9 (pinned) keep working without visible buttons.
            Button("Settings…", action: showSettings).keyboardShortcut(",").hidden()
            Button("Open Window", action: showWindow).keyboardShortcut("0").hidden()
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q").hidden()
            ForEach(Array(store.pins.prefix(9).enumerated()), id: \.element.id) { index, item in
                Button(item.title) { Task { await store.start(item) } }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .hidden()
            }
        }
    }

    // MARK: Other screens

    private var signedOut: some View {
        VStack(spacing: 0) {
            ScreenHeader("Stint")
            VStack(spacing: Space.s) {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("Not signed in").font(.headline)
                Text("Connect your Teamwork site to start tracking.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.xxl)
            ActionBar {
                Button("Quit") { NSApp.terminate(nil) }
                Spacer()
                Button("Sign In…") { show(.account) }.primaryAction()
            }
        }
    }

    // MARK: Actions

    private func start(_ item: WorkItem) {
        screen = .day
        day = calendar.startOfDay(for: .now)
        Task { await store.start(item) }
    }

    private func shiftDay(_ days: Int) {
        day = calendar.date(byAdding: .day, value: days, to: day) ?? day
    }

    private func showSettings() { show(.settings) }

    /// Opens the main window on a page (Settings and Account live there too).
    private func show(_ section: Store.Section) {
        store.section = section
        showWindow()
    }

    private func showWindow() {
        NSApp.activate()
        // The popover lives outside SwiftUI's scenes, so it opens the window through the store.
        store.openMainWindow?()
    }

    /// A Teamwork task link dropped on the popover starts a timer on that task, as in the old app.
    private func startTask(from urls: [URL]) -> Bool {
        guard let link = urls.first(where: { taskID(fromLink: $0.absoluteString) != nil }) else { return false }
        Task { if let item = await store.item(fromLink: link.absoluteString) { await store.start(item) } }
        return true
    }
}

/// Mon–Sun with each day's total (logged time plus that day's timers) and a pink dot on the day whose timer is
/// running; click a day to show it, arrows change week.
struct WeekStrip: View {
    let week: DateInterval
    @Binding var selected: Date
    /// Logged time per day; each cell adds its own timers.
    let totals: [Date: TimeInterval]

    var body: some View {
        let calendar = Calendar.current
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week.start) }
        HStack(spacing: 0) {
            // One day at a time (as ← → do); stepping past Monday or Sunday moves the strip to that week.
            // The whole 28×48 column takes the click, not just the glyph.
            Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 28, height: 48).contentShape(.rect) }
                .help("Previous day")
                .accessibilityLabel("Previous day")
            ForEach(days, id: \.self) { day in
                DayCell(day: day, selected: $selected, logged: totals[calendar.startOfDay(for: day)] ?? 0)
            }
            Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 28, height: 48).contentShape(.rect) }
                .help("Next day")
                .accessibilityLabel("Next day")
        }
        .buttonStyle(PressStyle())
        .padding(.horizontal, Space.s)
        .padding(.vertical, Space.m)
    }

    private func move(_ days: Int) {
        selected = Calendar.current.date(byAdding: .day, value: days, to: selected) ?? selected
    }
}

/// One day of the strip. Only the cell whose timer is running reads the store's clock (`Store.tracked`), so the
/// clock re-renders it alone.
private struct DayCell: View {
    @Environment(Store.self) private var store
    let day: Date
    @Binding var selected: Date
    let logged: TimeInterval
    @State private var hovering = false

    var body: some View {
        let calendar = Calendar.current
        let isSelected = calendar.isDate(day, inSameDayAs: selected)
        let isToday = calendar.isDateInToday(day)
        let span = calendar.dateInterval(of: .day, for: day)!
        let timers = store.timers(in: span)
        let running = timers.contains(where: \.running)
        let total = logged + store.tracked(in: span)
        // A day still to come says nothing until it holds a timer or time logged ahead.
        let future = logged == 0 && timers.isEmpty && calendar.compare(day, to: .now, toGranularity: .day) == .orderedDescending
        Button { selected = calendar.startOfDay(for: day) } label: {
            VStack(spacing: Space.xs) {
                Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(day.formatted(.dateTime.day()))
                    .font(.body.weight(isSelected || isToday ? .semibold : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white) : isToday ? AnyShapeStyle(Brand.purple) : AnyShapeStyle(.primary))
                    .frame(width: 34, height: 34)
                    // A faint circle under the pointer says the day is clickable; selection itself moves instantly
                    // (← → step through days many times a day).
                    .background(isSelected ? Brand.purpleFill : Brand.purple.opacity(hovering ? 0.1 : 0), in: .circle)
                    .animation(hovering ? nil : .easeOut(duration: 0.15), value: hovering)
                Text(total.hoursMinutes)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(isSelected || isToday ? AnyShapeStyle(Brand.purple) : AnyShapeStyle(.secondary))
                    .opacity(future ? 0 : 1) // nothing to total yet; still laid out, so the strip keeps its height
                    // The timer row's own mark, on the day that timer counts on. In the gap before the time, as
                    // there: beside it, the total would step off the day's centre line.
                    .overlay(alignment: .leading) {
                        if running { LiveDot().offset(x: -(7 + Space.xxs)) }
                    }
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .onHover { hovering = $0 }
        .accessibilityLabel(future ? day.formatted(date: .complete, time: .omitted)
                                   : "\(day.formatted(date: .complete, time: .omitted)), \(total.spoken)\(running ? ", timer running" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Today's logged time plus running timers against the day target, on the store's clock.
/// A leaf, so each second re-renders this text rather than the popover around it.
struct TodayTotal: View {
    @Environment(Store.self) private var store
    let logged: TimeInterval
    let target: TimeInterval

    var body: some View {
        let total = logged + store.tracked(in: Calendar.current.dateInterval(of: .day, for: .now)!)
        Text("\(total.hoursMinutes) / \(target.hoursMinutes)")
            .accessibilityLabel("Today, \(total.spoken) of \(target.spoken)")
    }
}

/// Pinned work (⌘1–⌘9) and today's due tasks: the quick "repeat what I always do" list. Typing narrows both, and
/// Return starts the first match. A pin drags to another place, and takes that place's ⌘ number.
struct PinnedList: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let log: (WorkItem) -> Void
    let start: (WorkItem) -> Void
    @State private var query = ""
    /// The pin under the pointer and how far it has been dragged.
    @State private var drag: (id: String, offset: CGFloat)?
    /// The row it would land on. Apart from `drag`, so the rows between glide while the dragged one keeps to the pointer.
    @State private var landing: Int?

    /// A pin with its place among all of them, so ⌘ numbers and drops stay right while filtered.
    private typealias Pin = EnumeratedSequence<[WorkItem]>.Element

    private var filter: String { query.trimmingCharacters(in: .whitespaces) }
    private var pins: [Pin] { store.pins.enumerated().filter { matchesFilter(filter, fields: $0.element.filterFields) } }
    private var due: [WorkItem] {
        store.dueToday.filter { !store.isPinned($0) && matchesFilter(filter, fields: $0.filterFields) }
    }
    /// What Return starts: the first match of a search, nothing without one.
    private var first: WorkItem? { filter.isEmpty ? nil : pins.first?.element ?? due.first }

    var body: some View {
        let pins = pins, due = due, first = first
        VStack(spacing: 0) {
            if !store.pins.isEmpty {
                // Looked up on Return, not captured: the field kept the first match from before a reorder (measured).
                SearchField(prompt: "Search pinned tasks and projects", text: $query) { if let first = self.first { start(first) } }
                Divider()
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if store.pins.isEmpty { noPins }
                        rows(pins, first: first)
                        if !due.isEmpty {
                            SectionHeader("Due Today")
                            ForEach(due) { item in
                                PinnedRow(item: item, isFirstMatch: item == first, log: { log(item) }) { start(item) }
                            }
                        }
                        if first == nil && !filter.isEmpty {
                            Text("Nothing pinned or due today matches “\(filter)”.")
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, Space.l)
                                .padding(.vertical, Space.s)
                        }
                    }
                    .padding(.vertical, Space.xs)
                    .coordinateSpace(.named(Self.list))
                }
                // Nine rows, one per ⌘ number, and half of the tenth to say there are more.
                .frame(maxHeight: Space.xs + PinnedRow.height * 9.5)
                .fixedSize(horizontal: false, vertical: true)
                // Dragging towards an edge brings the next row into view.
                // ponytail: one row per crossing, so a long list takes a moving pointer; a timer if that's ever slow.
                .onChange(of: landing) { old, new in
                    guard let old, let new else { return }
                    let next = min(max(new + (new > old ? 1 : -1), 0), pins.count - 1)
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { scroll.scrollTo(pins[next].element.id) }
                }
            }
        }
    }

    private static let list = "pins"

    private func rows(_ pins: [Pin], first: WorkItem?) -> some View {
        ForEach(Array(pins.enumerated()), id: \.element.element.id) { row, pin in
            let item = pin.element
            let lifted = drag?.id == item.id
            let aside = step(at: row, in: pins)
            // The place it would have if dropped now, so the ⌘ numbers follow the drag.
            let slot = lifted ? pins[landing ?? row].offset : pin.offset + aside
            PinnedRow(item: item, shortcut: slot < 9 ? slot + 1 : nil, isFirstMatch: item == first,
                      moveUp: row > 0 ? { move(pins, from: row, to: row - 1) } : nil,
                      moveDown: row < pins.count - 1 ? { move(pins, from: row, to: row + 1) } : nil,
                      log: { log(item) }) { start(item) }
                .background {
                    // Opaque only while lifted, over the rows it passes.
                    Rectangle().fill(.background).shadow(color: .black.opacity(0.22), radius: 8, y: 3).opacity(lifted ? 1 : 0)
                }
                .offset(y: lifted ? drag?.offset ?? 0 : CGFloat(aside) * PinnedRow.height)
                .zIndex(lifted ? 1 : 0)
                // Ahead of the row's start button and title link; a click that doesn't travel still reaches them.
                .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.list))
                    .onChanged { value in
                        // Kept between the first row and the last.
                        drag = (item.id, min(max(value.translation.height, -CGFloat(row) * PinnedRow.height),
                                             CGFloat(pins.count - 1 - row) * PinnedRow.height))
                        let place = place(from: row, moved: value.translation.height, of: pins.count)
                        if landing == nil { landing = row }
                        if landing != place { withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { landing = place } }
                    }
                    .onEnded { value in
                        move(pins, from: row, to: place(from: row, moved: value.translation.height, of: pins.count))
                    }, including: pins.count > 1 ? .all : .subviews)
        }
    }

    /// Rows a pin steps aside for the dragged one: one up or down if it lies between that one's old and new place.
    private func step(at row: Int, in pins: [Pin]) -> Int {
        guard let landing, let from = pins.firstIndex(where: { $0.element.id == drag?.id }) else { return 0 }
        if row > from && row <= landing { return -1 }
        if row < from && row >= landing { return 1 }
        return 0
    }

    private func place(from row: Int, moved distance: CGFloat, of count: Int) -> Int {
        min(max(row + Int((distance / PinnedRow.height).rounded()), 0), count - 1)
    }

    /// The gaps close and the order changes together, so the rows that stepped aside stay put and the dropped one
    /// glides in.
    private func move(_ pins: [Pin], from: Int, to: Int) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
            store.movePin(from: pins[from].offset, to: pins[to].offset)
            drag = nil
            landing = nil
        }
    }

    private var noPins: some View {
        VStack(spacing: Space.s) {
            Image(systemName: "pin")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No pins yet").font(.headline)
            Text("Right-click any task, project or timer and choose Pin to start it here in one click.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.xl)
    }
}

/// A row of the Pinned page. Its key leads, like the track number in a music player: the shortcut at rest, a play
/// button under the pointer, the live dot while its timer runs. A click anywhere but the title (which opens it in
/// Teamwork) or Log starts it. Every row is as tall as the next, so a drag can count in rows.
private struct PinnedRow: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    static let height: CGFloat = 48
    let item: WorkItem
    var shortcut: Int?
    /// Return starts it: the first match of a search.
    var isFirstMatch = false
    /// One place up or down, for the menu and VoiceOver, where dragging isn't an option. Nil at either end.
    var moveUp: (() -> Void)?
    var moveDown: (() -> Void)?
    let log: () -> Void
    let start: () -> Void
    @State private var hovering = false

    var body: some View {
        let url = store.webURL(projectId: item.projectId, taskId: item.taskId)
        let running = store.timer(for: item)?.running == true
        let pinned = store.isPinned(item)
        HStack(spacing: Space.s) {
            key(running: running)
            VStack(alignment: .leading, spacing: Space.xxs / 2) {
                TitleLink(title: item.title, url: url, lineLimit: 1).allowsHitTesting(url != nil)
                if let subtitle = item.subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.rowSecondary(running)).lineLimit(1).allowsHitTesting(false)
                }
            }
            Spacer(minLength: Space.s)
            // Hidden also means out of the click order; VoiceOver reaches both through the row's actions.
            HStack(spacing: Space.xs) {
                Button(action: log) { Label("Log", systemImage: "clock.badge.checkmark") }
                    .buttonStyle(RowIconStyle())
                    .help("Log time without starting a timer")
                if moveUp != nil || moveDown != nil {
                    Image(systemName: "line.3.horizontal")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                        .onTapGesture {} // a click on the grip isn't a click on the row
                        .pointerStyle(.grabIdle)
                        .help("Drag to reorder")
                }
            }
            .opacity(hovering ? 1 : 0)
            .disabled(!hovering)
            .animation(.easeOut(duration: 0.15), value: hovering)
        }
        .padding(.horizontal, Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        // Behind the row rather than around it, as in `WorkRow`, so the title link isn't nested in a button.
        .background {
            Button(action: start) { Color.clear }
                .buttonStyle(RowStyle())
                .keyboardShortcut(shortcut.map { KeyboardShortcut(KeyEquivalent(Character(String($0))), modifiers: .command) })
        }
        .onHover { hovering = $0 }
        .runningHighlight(running)
        .contextMenu {
            Button("Start Timer", action: start)
            Button("Log Time…", action: log)
            Button(pinned ? "Unpin" : "Pin") { store.togglePin(item) }
            if let url { Link("Open in Teamwork", destination: url) }
            if moveUp != nil || moveDown != nil {
                Divider()
                Button("Move Up") { moveUp?() }.disabled(moveUp == nil)
                Button("Move Down") { moveDown?() }.disabled(moveDown == nil)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.title, item.subtitle, running ? "timer running" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Starts a timer")
        .accessibilityAction { start() }
        .accessibilityActions {
            Button("Log time to \(item.title)", action: log)
            if let url { Button("Open in Teamwork") { openURL(url) } }
            Button(pinned ? "Unpin" : "Pin") { store.togglePin(item) }
            if let moveUp { Button("Move Up", action: moveUp) }
            if let moveDown { Button("Move Down", action: moveDown) }
        }
    }

    private func key(running: Bool) -> some View {
        let play = hovering && !running
        return Group {
            if running {
                LiveDot()
            } else if hovering {
                Image(systemName: "play.fill")
            } else if isFirstMatch {
                Image(systemName: "return")
            } else if let shortcut {
                Text("⌘\(shortcut)").monospacedDigit()
            } else {
                Image(systemName: "play.fill")
            }
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(play ? AnyShapeStyle(.white) : isFirstMatch ? AnyShapeStyle(Brand.purple) : AnyShapeStyle(.primary.opacity(0.7)))
        .frame(width: 34, height: 26)
        .background(play ? AnyShapeStyle(Brand.purpleFill)
                         : isFirstMatch ? AnyShapeStyle(Brand.purple.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.6)),
                    in: .rect(cornerRadius: 7, style: .continuous))
        .animation(hovering ? nil : .easeOut(duration: 0.15), value: hovering)
        .allowsHitTesting(false)
    }
}

/// A logged entry in the popover's day list: bold task, project and notes; duration and Start (restart).
/// An Edit icon appears beside the time on hover, as on timer rows; double-click, the context menu and VoiceOver also edit.
struct DayEntryRow: View {
    @Environment(Store.self) private var store
    let entry: TimeEntry
    /// Starts a timer now and shows today, where it runs.
    let onStart: (WorkItem) -> Void
    let onEdit: () -> Void
    @State private var confirmingDelete = false
    @State private var confirmingStart: WorkItem?
    @State private var hovering = false

    var body: some View {
        let title = entry.taskId.flatMap(store.taskName) ?? entry.projectId.map(store.projectName) ?? "Time entry"
        if confirmingDelete {
            ConfirmRow(question: "Delete this entry from Teamwork?",
                       detail: "\(title) · \(TimeInterval(entry.minutes * 60).hoursMinutes)",
                       action: "Delete", cancel: { confirmingDelete = false }) {
                confirmingDelete = false
                Task { await store.deleteEntry(entry) }
            }
        } else if let item = confirmingStart {
            ConfirmRow(question: "Start a timer for today?", detail: title, action: "Start Today",
                       destructive: false, cancel: { confirmingStart = nil }) {
                confirmingStart = nil
                onStart(item)
            }
        } else {
            row
        }
    }

    /// Timers always run now, so starting from another day's entry asks first.
    private func start(_ item: WorkItem) {
        if Calendar.current.isDateInToday(entry.timeLogged ?? .now) { onStart(item) } else { confirmingStart = item }
    }

    private var row: some View {
        let task = entry.taskId.flatMap(store.taskName)
        let project = entry.projectId.map(store.projectName) ?? "No project"
        let item = entry.projectId.map {
            WorkItem(projectId: $0, projectName: project, taskId: entry.taskId, taskName: task,
                     description: entry.description, billable: entry.billable)
        }
        let title = task ?? project
        return HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                // Edit shares the title's line, beside the time, as on timer rows. Width kept while hidden, so the
                // title doesn't rewrap; VoiceOver edits through the row's actions.
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    TitleLink(title: title, url: store.webURL(projectId: entry.projectId, taskId: entry.taskId))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !entry.locked {
                        Button(action: onEdit) { Label("Edit", systemImage: "square.and.pencil") }
                            .buttonStyle(RowIconStyle())
                            .help("Edit time, date or notes")
                            .accessibilityLabel("Edit \(title) entry")
                            .opacity(hovering ? 1 : 0)
                            .disabled(!hovering)
                            .accessibilityHidden(!hovering)
                            .animation(.easeOut(duration: 0.15), value: hovering)
                            .frame(height: 0) // overhangs the title's line rather than push the project down
                    }
                }
                if task != nil { Text(project).foregroundStyle(.secondary).lineLimit(1) }
                if !entry.description.isEmpty {
                    Text(entry.description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                if entry.locked {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel("Locked")
                }
                Text(TimeInterval(entry.minutes * 60).hoursMinutes)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                if let item {
                    Button { start(item) } label: { Label("Start", systemImage: "clock") }
                        .buttonStyle(StartPauseStyle())
                        .help("Start a new timer on this task")
                }
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { if !entry.locked { onEdit() } }
        .contextMenu {
            if let item { Button("Start Timer Again") { start(item) } }
            Button("Edit…", action: onEdit).disabled(entry.locked)
            if let item { Button(store.isPinned(item) ? "Unpin" : "Pin") { store.togglePin(item) } }
            if let url = store.webURL(projectId: entry.projectId, taskId: entry.taskId) {
                Link("Open in Teamwork", destination: url)
            }
            Divider()
            Button("Delete…", role: .destructive) { confirmingDelete = true }.disabled(entry.locked)
        }
        .accessibilityElement(children: .contain)
        // The context menu alone isn't reliably reachable with VoiceOver.
        .accessibilityActions {
            if !entry.locked {
                Button("Edit \(title) entry", action: onEdit)
                Button("Delete Entry") { confirmingDelete = true }
            }
        }
    }
}

/// Time Summary (from Harvest): today, yesterday, this week and this month, logged time plus running
/// timers, with progress toward the working-day target. A full popover screen, opaque like the rest.
struct TimeSummary: View {
    @Environment(Store.self) private var store
    let back: () -> Void
    let openWeek: () -> Void
    @State private var entries: [TimeEntry]?

    var body: some View {
        let calendar = Calendar.current
        let now = Date.now
        let today = calendar.dateInterval(of: .day, for: now)!
        // By the calendar, not 24 hours back: the day after a daylight-saving change is 23 or 25 hours long.
        let yesterday = DateInterval(start: calendar.date(byAdding: .day, value: -1, to: today.start)!, end: today.start)
        let week = calendar.dateInterval(of: .weekOfYear, for: now)!
        let month = calendar.dateInterval(of: .month, for: now)!
        VStack(spacing: 0) {
            ScreenHeader("Time Summary", back: back)
            HStack(alignment: .top, spacing: 0) {
                tile("Today", logged(in: today).map { $0 + store.tracked(in: today) }, target: store.target(in: today))
                Divider()
                tile("Yesterday", logged(in: yesterday), target: store.target(in: yesterday), past: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                tile("This week", logged(in: week).map { $0 + store.tracked(in: week) }, target: store.target(in: week))
                Divider()
                tile("This month", logged(in: month).map { $0 + store.tracked(in: month) }, target: nil,
                     note: daysLogged(in: month).map { "Logged on \($0) day\($0 == 1 ? "" : "s")" })
            }
            .fixedSize(horizontal: false, vertical: true)
            ActionBar {
                Spacer()
                Button("Open This Week", action: openWeek)
                    .help("Show this week's entries in the main window")
            }
        }
        // Waits for the user ID (it can still be loading right after launch or sign-in).
        .task(id: store.userId) {
            let start = min(month.start, week.start, yesterday.start)
            entries = await store.timeEntries(from: start, to: today.end.addingTimeInterval(-1))
        }
    }

    /// One figure: small-caps label, large total, then progress toward the target or a note.
    /// `past`: the period is over, so a shortfall reads "under", not "left".
    private func tile(_ label: String, _ value: TimeInterval?, target: TimeInterval?, note: String? = nil,
                      past: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(label.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            Text(value?.hoursMinutes ?? "–")
                .font(.system(size: 30, weight: .semibold))
                .monospacedDigit()
            if let target, let value {
                ProgressView(value: min(value / target, 1))
                    .progressViewStyle(.linear)
                    .tint(Brand.purpleFill)
                Text(value >= target ? "Target met"
                     : "\((target - value).hoursMinutes) \(past ? "under" : "left of") \(target.hoursMinutes)")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(value >= target ? AnyShapeStyle(Brand.purple) : AnyShapeStyle(.secondary))
            } else if let note {
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(Space.l)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(label, value, target))
    }

    private func accessibilityText(_ label: String, _ value: TimeInterval?, _ target: TimeInterval?) -> String {
        guard let value else { return "\(label), loading" }
        guard let target else { return "\(label), \(value.spoken)" }
        return "\(label), \(value.spoken) of \(target.spoken)"
    }

    /// Logged seconds in an interval; nil until loaded.
    private func logged(in interval: DateInterval) -> TimeInterval? {
        entries.map { list in
            TimeInterval(list.filter { $0.timeLogged.map(interval.holds) ?? false }.reduce(0) { $0 + $1.minutes } * 60)
        }
    }

    private func daysLogged(in interval: DateInterval) -> Int? {
        entries.map { list in
            Set(list.compactMap { $0.timeLogged }.filter(interval.holds).map { Calendar.current.startOfDay(for: $0) }).count
        }
    }
}
