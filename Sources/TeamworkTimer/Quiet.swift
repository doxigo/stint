import SwiftUI

// Stint for Keito's own look, beside the classic one: simple, in one soft teal. What's on the clock sits on a card, the
// week is seven short bars, an entry is one line with its play button. Only what this look draws itself is here. The views it dresses are the shared ones
// (`if Look.quiet`), with their actions, menus, shortcuts and VoiceOver, so a fix made once is in both looks and in
// both apps.

enum Look {
    /// On in Stint for Keito until Settings › General says Classic; never in Stint. Read as views draw, so the window
    /// and the popover start over when it changes (`.id`).
    static var quiet: Bool { Product.isKeito && UserDefaults.standard.bool(forKey: "quietLook") }

    /// The one colour, light rather than deep: the running time, switches, focus rings and, as a wash, buttons.
    static let soft = color("softTeal", light: 0x2AA08F, dark: 0x3DB3A2)
    /// Words and symbols in it, on the card and on that wash: 4.8:1 or better.
    static let softLabel = color("softTealLabel", light: 0x0F6B5F, dark: 0x8FE3D5)
    /// The big time on the card.
    static let ink = color("ink", light: 0x0D4A42, dark: 0xD9F7F1)
    /// Filled, under a white symbol (3.5:1), and under the pointer. The same in both appearances.
    static let fill = Color(nsColor: rgb(0x26998A)), press = Color(nsColor: rgb(0x1F8477))
    /// Time as a bar: finished, and a step stronger for billable time. Never on their own: the figure is always in
    /// words beside them.
    static let done = color("done", light: 0xA9DCD2, dark: 0x2F6A61)
    static let strong = color("strong", light: 0x5FBFB0, dark: 0x4A9D90)
    /// Under what's on the clock, a shade lighter from corner to corner.
    static let card = LinearGradient(colors: [color("cardFrom", light: 0xD0EFE8, dark: 0x1F463F), color("cardTo", light: 0xE9F8F5, dark: 0x16302C)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Errors and deleting. The system's red is 3.6:1 as text on white.
    static var red: Color { quiet ? deepRed : .red }
    private static let deepRed = color("deepRed", light: 0xB3261E, dark: 0xFF8A80)

    /// The menu bar's pill: the same in both appearances, as the bar goes light or dark with the wallpaper.
    static let pill = rgb(0x7FD1C3), pillInk = rgb(0x0B3B34)

    static let row: CGFloat = 38
    /// From a screen's side to a row's wash, then the margin where a row's controls wait: `Space.edge` together.
    static let inset: CGFloat = 8, margin: CGFloat = 24

    private static func color(_ name: String, light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: name) { rgb($0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light) })
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

extension WorkItem {
    /// How a form names it, in the look's own words.
    var summary: (title: String, place: String?) { Look.quiet ? (name.title, name.placeLine) : (title, subtitle) }
}

private extension WorkName {
    var placeLine: String? { place.isEmpty ? nil : place.joined(separator: "  ·  ") }
}

extension View {
    /// The row under the pointer: a faint rounded wash, inset from the screen's sides.
    func rowWash(_ on: Bool, pressed: Bool = false) -> some View {
        background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Look.soft.opacity(on ? pressed ? 0.18 : 0.1 : 0))
                .padding(.horizontal, Look.inset)
        }
    }
}

/// The running timer with its menu, else the last work to carry on with. One view for both, so its button can turn
/// from one into the other. Nothing before the first timer ever. Right after launch the last work is known before the
/// timers are: it waits for them, rather than offer to start what may be running already.
struct TimerPlayer: View {
    @Environment(Store.self) private var store
    let edit: (TWTimer) -> Void

    var body: some View {
        let timer = store.timers.first, next = timer == nil ? store.upNext : nil
        if let name = timer.map(store.name(of:)) ?? next?.item.name {
            let item = timer.flatMap(store.workItem(for:)) ?? next?.item
            let edit = timer.map { timer in { self.edit(timer) } }
            Player(name: name, url: item.flatMap { store.webURL(projectId: $0.projectId, taskId: $0.taskId, ticket: $0.ticket) },
                   running: timer?.running == true, ready: timer != nil || store.timersLoaded, toggle: { Task { await store.pauseOrResume() } }, edit: edit) {
                if let timer { ElapsedText(timer: timer) } else if let next { Text(next.time?.hoursMinutes ?? "–") }
            }
            .modifier(TimerMenu(timer: timer, onEdit: edit))
        }
    }
}

/// What's on the clock, like a player: the time, the work and one round button on a card, paler while nothing runs.
private struct Player<Time: View>: View {
    let name: WorkName
    let url: URL?
    let running: Bool
    let ready: Bool
    let toggle: () -> Void
    var edit: (() -> Void)?
    @ViewBuilder let time: Time
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.xs) {
                time
                    .font(.system(size: 48, weight: .medium, design: .rounded))
                    .tracking(-0.8)
                    .foregroundStyle(Look.ink.opacity(running ? 1 : 0.78))
                    .offset(x: -2) // the digits' side bearing: they line up with the title
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let edit { MarginButton("Edit \(name.title)", "pencil", size: 13, help: "Edit task or notes", shown: hovering, action: edit) }
                Button(action: toggle) {
                    Image(systemName: running ? Product.stopSymbol : "play.fill")
                        .font(.system(size: 18))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(QuietStyle(.filled, round: 52))
                .disabled(!ready)
                .help(running ? Product.stop : "Carry on with this")
                .accessibilityLabel("\(running ? Product.stop : "Start") \(name.title)")
            }
            .frame(height: 52)
            TitleLink(title: name.title, url: url)
                .font(.title3.weight(.medium))
                .padding(.top, Space.xs)
            if let place = name.placeLine { Text(place).foregroundStyle(Look.softLabel).lineLimit(1).padding(.top, 3) }
        }
        .padding(Space.edge - Space.s) // its text on the line of the text below
        .background(Look.card.opacity(running ? 1 : 0.75), in: .rect(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, Space.s)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        // The look's one motion: play turns into stop as the card's colour comes up, and back.
        .animation(.easeOut(duration: 0.25), value: running)
    }
}

/// A day's name (`title`) and its time of the target. Follows the store's clock while a timer runs that day; a leaf, so
/// each second draws this and not the screen around it.
struct DayHeading<Title: View>: View {
    @Environment(Store.self) private var store
    let day: DateInterval
    let logged: TimeInterval
    @ViewBuilder let title: Title

    var body: some View {
        let total = logged + store.tracked(in: day), target = store.target(in: day)
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            title
            Spacer(minLength: Space.s)
            if store.hasWeek(of: day.start) {
                quietFigure(total, of: target)
                    .accessibilityLabel(target.map { "\(total.spoken) of \($0.spoken)" } ?? total.spoken)
            } else {
                Text("–").foregroundStyle(.note).accessibilityLabel("Loading") // not a day of 0:00
            }
        }
        .padding(.horizontal, Space.edge)
    }
}

/// "3:27 of 7:30": the time stands out from what it's measured against.
func quietFigure(_ total: TimeInterval, of target: TimeInterval?) -> Text {
    guard let target else { return Text(total.hoursMinutes).monospacedDigit() }
    return Text("\(total.hoursMinutes) \(Text("of \(target.hoursMinutes)").foregroundStyle(.note))").monospacedDigit()
}

extension View {
    /// Lets a list that goes on below its edge fade out there, as the quiet look has no line under it.
    @ViewBuilder func fadingEnd() -> some View { if Look.quiet { modifier(FadingEnd()) } else { self } }
}

private struct FadingEnd: ViewModifier {
    /// How much is cut off, from 0 at the list's end to 1 a row or more before it.
    @State private var cut = 0.0

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Double.self) { min(1, max(0, ($0.contentSize.height - $0.visibleRect.maxY) / Look.row)) } action: { cut = $1 }
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(1 - cut)], startPoint: .top, endPoint: .bottom).frame(height: Look.row)
                }
            }
    }
}

/// In place of a day's entries when it has none.
struct EmptyDay: View {
    let isToday: Bool
    var body: some View {
        Text(isToday ? "Nothing tracked yet today" : "Nothing logged on this day")
            .foregroundStyle(.note)
            .frame(maxWidth: .infinity, minHeight: Look.row, alignment: .leading)
            .padding(.horizontal, Space.edge)
    }
}

/// `Store.toast` on the popover's bottom line, where it covers nothing.
struct ToastNote: View {
    @Environment(Store.self) private var store

    var body: some View {
        ZStack {
            if let toast = store.toast {
                Text(toast.message)
                    .fontWeight(.regular)
                    .foregroundStyle(.note)
                    .lineLimit(1)
                    .help(toast.message)
                    .id(toast.id)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .animation(.easeOut(duration: 0.2), value: store.toast?.id)
    }
}

/// A time's share of its target as a short bar. Never on its own: the figure is in words beside it.
struct ShareBar: View {
    let share: Double
    var tint = Look.strong

    var body: some View {
        Capsule().fill(Look.soft.opacity(0.14))
            .overlay {
                GeometryReader { proxy in
                    // At least a dot: a few minutes aren't an empty day.
                    if share > 0 { Capsule().fill(tint).frame(width: max(proxy.size.width * min(share, 1), 6)) }
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
    }
}

/// A row as one line: what, where, how long, and in `value` its `RowButton`. `lead` and `trail` (edit, a lock) sit in the
/// margins, so nothing moves when they show. Without a `value` the place ends the line.
struct QuietRow<Lead: View, Value: View, Trail: View>: View {
    let title: String
    let detail: String?
    let url: URL?
    @ViewBuilder let lead: Lead
    @ViewBuilder let value: Value
    @ViewBuilder let trail: Trail

    var body: some View {
        HStack(spacing: 0) {
            ZStack { lead }.frame(width: Look.margin) // a stack, so the margin is there without a control in it
            TitleLink(title: title, url: url, lineLimit: 1)
                .allowsHitTesting(url != nil)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let detail {
                // At most a third of the row, so a long project name leaves the title its room.
                Text(detail).font(.callout).foregroundStyle(.note).lineLimit(1)
                    .frame(maxWidth: 140, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, Space.m)
                    .allowsHitTesting(false)
            }
            value
                .monospacedDigit()
                .frame(minWidth: 32, alignment: .trailing)
                .padding(.leading, Space.m)
            ZStack { trail }.frame(width: Look.margin)
        }
        .padding(.horizontal, Look.inset)
        .frame(height: Look.row)
        .contentShape(.rect)
    }
}

/// A row's play or stop button, in the column under the card's big one.
struct RowButton: View {
    let label: String
    var symbol = "play.fill"
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 10)) }
            .buttonStyle(QuietStyle(.soft, round: 26))
            .help(help)
            .accessibilityLabel(label)
    }
}

/// A row's control in its margin: there under the pointer or with the keyboard's focus. `label` names it to VoiceOver,
/// which also reaches it through the row's actions.
struct MarginButton: View {
    let label: String
    let symbol: String
    let size: CGFloat
    let help: String
    let shown: Bool
    let action: () -> Void
    @FocusState private var focused: Bool

    init(_ label: String, _ symbol: String, size: CGFloat = 11, help: String, shown: Bool, action: @escaping () -> Void) {
        (self.label, self.symbol, self.size, self.help, self.shown, self.action) = (label, symbol, size, help, shown, action)
    }

    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: size, weight: .medium)) }
            .buttonStyle(QuietStyle(.bare, round: 24))
            .help(help)
            .accessibilityLabel(label)
            .focused($focused)
            .opacity(shown || focused ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: shown)
    }
}

/// The look's buttons: `filled` for the one on the clock, `soft` for the action a screen or a row is about, `grey` for the others, `red` for what can't be undone,
/// `bare` for nothing but the label, darker under the pointer.
struct QuietStyle: ButtonStyle {
    enum Fill { case bare, grey, soft, filled, red }
    var fill: Fill
    /// A circle this wide around a symbol, in place of a capsule.
    var round: CGFloat?

    init(_ fill: Fill = .grey, round: CGFloat? = nil) { (self.fill, self.round) = (fill, round) }

    func makeBody(configuration: Configuration) -> some View { Quiet(configuration: configuration, fill: fill, round: round) }

    private struct Quiet: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration
        let fill: Fill
        let round: CGFloat?
        @State private var hovering = false

        var body: some View {
            let active = isEnabled && (hovering || configuration.isPressed)
            configuration.label
                .labelStyle(TightLabel())
                .lineLimit(1)
                .foregroundStyle(ink(active))
                .padding(.horizontal, round == nil && fill != .bare ? Space.m : 0)
                .frame(width: round)
                .frame(height: round ?? 30)
                // A true circle: a square capsule comes out with flat sides.
                .background(surface(active), in: round == nil ? AnyShape(.capsule) : AnyShape(.circle))
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .contentShape(.capsule)
                .onHover { hovering = $0 }
                .animation(hovering ? nil : .easeOut(duration: 0.15), value: hovering)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }

        private func ink(_ active: Bool) -> Color {
            switch fill {
            case .bare: .primary.opacity(active ? 1 : 0.68)
            case .grey: .primary.opacity(0.9)
            case .soft: Look.softLabel
            case .filled: .white
            case .red: Look.red
            }
        }

        private func surface(_ active: Bool) -> Color {
            switch fill {
            case .bare: .clear
            case .grey: .primary.opacity(active ? 0.11 : 0.06)
            case .soft: Look.soft.opacity(active ? 0.26 : 0.15)
            case .filled: active ? Look.press : Look.fill
            case .red: Look.red.opacity(active ? 0.18 : 0.1)
            }
        }
    }
}

/// A symbol close to its title.
private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}
