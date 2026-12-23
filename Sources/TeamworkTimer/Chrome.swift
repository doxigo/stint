import SwiftUI

// Shared building blocks for every popover screen (and the main window's sheets), so all of them read
// as one design: slate header band, full-width rows with inset dividers, small-caps group labels,
// field rows, and the bottom action bar.

/// Slate header band: centred title with the brand's pink full stop, optional Back, optional trailing view. In the
/// quiet look, the title alone, on the line of the text below it, with Back in the margin.
struct ScreenHeader<Trailing: View>: View {
    let title: String
    var back: (() -> Void)?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        if Look.quiet {
            HStack(spacing: 0) {
                ZStack { backButton }.foregroundStyle(Look.softLabel).frame(width: Look.margin)
                Text(title).font(.title3.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.m)
                trailing.padding(.trailing, -Space.xs) // its symbol, not its frame, ends on the text's line
            }
            .padding(.leading, Look.inset)
            .padding(.trailing, Space.edge)
            .padding(.top, Space.xl)
            .padding(.bottom, Space.xs)
        } else {
            band
        }
    }

    @ViewBuilder private var backButton: some View {
        if let back {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .keyboardShortcut(.cancelAction)
            .help("Back")
            .accessibilityLabel("Back")
        }
    }

    private var band: some View {
        ZStack {
            Text("\(title)\(Text(".").foregroundStyle(Brand.pink))")
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 72) // clear of Back and the trailing view
            HStack {
                backButton
                Spacer()
                trailing
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.l)
        .frame(maxWidth: .infinity)
        .background(Brand.slate)
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(_ title: String, back: (() -> Void)? = nil) {
        self.init(title: title, back: back) { EmptyView() }
    }
}

/// Spotlight-style search under a header: a magnifying glass reads as "search to start", like menu bar search
/// fields. Takes the typing as soon as it appears; `submit` is Return.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(submit)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .help("Clear")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, Space.s)
        .padding(.vertical, Space.xs + 2)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 9))
        .padding(.horizontal, Space.l) // in the quiet look too: the glass then stands on the text's line
        .padding(.vertical, Look.quiet ? Space.xs : Space.m)
        .onAppear { focused = true }
    }
}

/// Divider between rows, inset to the text edge. The quiet look hides it (space alone sets things apart there) rather
/// than leave it out: an `if` here changes which lines SwiftUI draws in Stint's day and week lists (DESIGN.md, 3.6).
struct RowDivider: View {
    var body: some View {
        Divider().padding(.leading, Space.l).frame(height: Look.quiet ? 0 : nil).opacity(Look.quiet ? 0 : 1)
    }
}

/// Divider between a screen's parts, from side to side.
struct ScreenDivider: View {
    var body: some View { if !Look.quiet { Divider() } }
}

/// Bottom bar: the same large bordered controls as the day screen. Put the primary action last.
struct ActionBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            ErrorBanner()
            ScreenDivider()
            HStack(spacing: Space.s) { content }
                .secondaryAction()
                .controlSize(.large)
                .padding(.horizontal, Space.edge)
                .padding(.top, Space.m)
                .padding(.bottom, Look.quiet ? Space.xl : Space.m)
        }
    }
}

/// The last error, and a calm status line while Teamwork's rate limit holds requests back.
struct ErrorBanner: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            if store.rateLimited {
                Label(Store.rateLimitStatus, systemImage: "hourglass")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.note)
                    .padding(.horizontal, Space.edge)
                    .padding(.vertical, Space.s)
            }
            error
        }
    }

    @ViewBuilder private var error: some View {
        if let error = store.errorMessage {
            HStack(alignment: .top) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { store.errorMessage = nil } label: {
                    Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .padding(.vertical, Look.quiet ? -3 : 0) // level with the first line
                .padding(.trailing, Look.quiet ? -Space.xxs : 0)
                .accessibilityLabel("Dismiss error")
            }
            .foregroundStyle(Look.red)
            .padding(.horizontal, Space.edge)
            .padding(.vertical, Space.s)
        }
    }
}

/// `Store.toast` as a purple pill, laid over a view so it never moves the layout. It eases a few points in
/// from `edge` (a plain fade under Reduce Motion) and leaves after 2 s, on a click, or for a newer toast.
/// In the quiet look it's the colour of the screen, and only in the window: the popover has `ToastNote`.
/// ponytail: one-shot transitions only; anything repeating would redraw the popover nonstop (see LiveDot).
struct ToastOverlay: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var edge: VerticalEdge = .top

    var body: some View {
        ZStack {
            if let toast = store.toast {
                Button(action: store.dismissToast) {
                    Label(toast.message, systemImage: toast.symbol)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(Look.quiet ? Color.primary : .white)
                        .padding(.horizontal, Space.m)
                        .padding(.vertical, Space.xs)
                        // Fixed brand purple in both appearances (white stays at 6.9:1); the hairline
                        // separates it from dark surfaces, the shadow from light ones.
                        .background(Look.quiet ? AnyShapeStyle(.background) : AnyShapeStyle(Brand.purpleFill), in: .capsule)
                        .overlay { Capsule().strokeBorder(Look.quiet ? Color.primary.opacity(0.12) : .white.opacity(0.2)) }
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityHint("Dismisses this message")
                .id(toast.id)
                // In from its edge and a touch small (never from nothing); out as a quicker plain fade.
                .transition(.asymmetric(
                    insertion: reduceMotion ? .opacity
                        : .opacity.combined(with: .offset(y: edge == .top ? -Space.xs : Space.xs))
                            .combined(with: .scale(scale: 0.96, anchor: edge == .top ? .top : .bottom)),
                    removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .top ? .top : .bottom)
        .padding(Space.s)
        .animation(.snappy(duration: 0.22), value: store.toast?.id)
    }
}

/// For plain, borderless controls (header Back, week-strip days): dims and gives a little under
/// the pointer, so a click visibly lands. Native bordered buttons draw their own pressed state.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Pressed(configuration: configuration) }

    private struct Pressed: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let configuration: Configuration

        var body: some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.6 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// A button that opens a chooser (a form's task, its day), drawn as a filled field (`filledField`) so it reads as
/// a value you can change. Washes brand purple under the pointer, and stays washed while its chooser is `open`.
struct FieldButtonStyle: ButtonStyle {
    var open = false

    func makeBody(configuration: Configuration) -> some View { Field(configuration: configuration, open: open) }

    private struct Field: View {
        let configuration: Configuration
        let open: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, Space.s)
                .padding(.vertical, Space.xs)
                .background(fill, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
                .onHover { hovering = $0 }
                .animation(hovering ? nil : .easeOut(duration: 0.15), value: hovering)
        }

        private var fill: AnyShapeStyle {
            if configuration.isPressed || open { return AnyShapeStyle(Brand.purple.opacity(0.16)) }
            return hovering ? AnyShapeStyle(Brand.purple.opacity(0.1)) : AnyShapeStyle(.quaternary.opacity(0.6))
        }
    }
}

extension View {
    /// Rows fade in and out and glide into place when `ids` (in order) change: a timer logged or started (running
    /// timers sort first), a pin dropped in a new slot. Instant under Reduce Motion, where the glide is the motion.
    /// ponytail: main-window pages only. The popover resizes in one frame (StatusItem), which would clip a glide.
    func glidingRows(_ ids: some Equatable) -> some View { modifier(GlidingRows(ids: ids)) }
}

private struct GlidingRows<IDs: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ids: IDs

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .snappy(duration: 0.25), value: ids)
    }
}

extension View {
    /// For what a control opens beside itself (a day field's calendar, a bar's tooltip): it grows out of that
    /// control, a touch small and faded, rather than from its own middle. `anchor` is the corner nearest the
    /// control. A plain fade under Reduce Motion.
    /// ponytail: entrance only. The popover resizes in one frame (StatusItem), so an exit would play over the
    /// rows that already moved up; add one if these ever open in a surface that resizes with them.
    func popIn(from anchor: UnitPoint) -> some View { modifier(PopIn(anchor: anchor)) }
}

private struct PopIn: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let anchor: UnitPoint
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown || reduceMotion ? 1 : 0.94, anchor: anchor)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(.easeOut(duration: 0.15)) { shown = true } }
    }
}

/// Confirms an action in place of the row it affects. Inline rather than a dialog: dialogs
/// attached to the menu-bar window can close it and lose the action. The row's title stays visible.
struct ConfirmRow: View {
    let question: String
    let detail: String
    let action: String
    /// Red trash by default; a clock in brand purple otherwise.
    var destructive = true
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        let tint = destructive ? Color.red : Brand.purple
        HStack(spacing: Look.quiet ? Space.xs : Space.m) {
            if !Look.quiet {
                Image(systemName: destructive ? "trash" : "clock")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.12), in: .circle)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Look.quiet ? 2 : Space.xxs) {
                Text(question).fontWeight(Look.quiet ? .medium : .semibold)
                Text(detail).foregroundStyle(.note).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel", action: cancel)
                .secondaryAction()
                .keyboardShortcut(.cancelAction)
            Button(action, role: destructive ? .destructive : nil, action: confirm)
                .filledAction(destructive: destructive)
        }
        .padding(.horizontal, Space.edge)
        .padding(.vertical, Look.quiet ? Space.s : Space.m)
        .background(Look.quiet ? .clear : tint.opacity(0.05))
        .rowWash(Look.quiet)
        .accessibilityElement(children: .contain)
    }
}

/// The task a form is about: link title (opens in Teamwork) and project.
struct TaskSummary<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let url: URL?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: Look.quiet ? .firstTextBaseline : .top, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                TitleLink(title: title, url: url).fontWeight(Look.quiet ? .medium : nil)
                if let subtitle { Text(subtitle).foregroundStyle(.note).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, Space.edge)
        .padding(.vertical, Space.m)
    }
}

extension TaskSummary where Trailing == EmptyView {
    init(title: String, subtitle: String?, url: URL?) {
        self.init(title: title, subtitle: subtitle, url: url) { EmptyView() }
    }
}

/// A form row: label on the left, control on the right, optional note underneath.
struct FieldRow<Control: View>: View {
    let label: String
    var note: String?
    var noteIsError = false
    @ViewBuilder var control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(spacing: Space.m) {
                Text(label)
                Spacer(minLength: Space.m)
                control
            }
            if let note {
                Label(note, systemImage: noteIsError ? "exclamationmark.circle" : "info.circle")
                    .labelStyle(.titleOnly)
                    .font(.callout)
                    .foregroundStyle(noteIsError ? AnyShapeStyle(Look.red) : .note)
            }
        }
        .padding(.horizontal, Space.edge)
        .padding(.vertical, Space.s)
        .frame(minHeight: 44)
    }
}

/// Free-text notes as a full-width row.
struct NotesRow: View {
    @Binding var text: String

    var body: some View {
        TextField("Description", text: $text, prompt: Text("Add a description"), axis: .vertical)
            .lineLimit(2...5)
            .filledField()
            .padding(.horizontal, Space.edge)
            .padding(.vertical, Space.s)
    }
}

extension View {
    /// The quiet filled text-field look used by the search field and every form field.
    func filledField() -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, Space.s)
            .padding(.vertical, Space.xs)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
    }

    /// The one filled action on a screen: brand purple, Return.
    func primaryAction() -> some View { filledAction().keyboardShortcut(.defaultAction) }

    @ViewBuilder func filledAction(destructive: Bool = false) -> some View {
        if Look.quiet {
            buttonStyle(QuietStyle(destructive ? .red : .soft))
        } else {
            buttonStyle(.borderedProminent)
                .tint(destructive ? .red : Brand.purpleFill) // fixed purple keeps white text readable in Dark Mode
        }
    }

    /// The other buttons beside it.
    @ViewBuilder func secondaryAction() -> some View {
        if Look.quiet { buttonStyle(QuietStyle()) } else { buttonStyle(.bordered) }
    }
}
