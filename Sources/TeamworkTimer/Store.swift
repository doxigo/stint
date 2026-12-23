import AppKit
import Observation
import CryptoKit
import SwiftUI // IndexSet-based `move(fromOffsets:toOffset:)`

/// App state. Teamwork (or Keito, see `Product`) is the source of truth for timers and time entries; pins, recents and time
/// adjustments are local.
@MainActor @Observable
final class Store {
    // ponytail: polling; switch to a push channel if Teamwork exposes one for timers
    static let pollSeconds = 15.0
    static let rateLimitStatus = "\(Product.service) is rate-limiting; retrying…"

    enum Section: String, CaseIterable, Identifiable {
#if KEITO
        // No Timers page: the one that can be running is on Today. No tasks: Keito doesn't assign them to people.
        case today = "Today", week = "This Week", month = "This Month", pinned = "Pinned"
        case starred = "Projects"
#else
        case timers = "Timers", today = "Today", week = "This Week", month = "This Month", pinned = "Pinned"
        case starred = "Starred Projects", tasks = "My Tasks"
#endif
        case settings = "Settings", account = "Account"
        var id: Self { self }
        /// The pages that need a signed-in account; Settings and Account sit in the sidebar's footer.
#if KEITO
        static let library: [Section] = [.today, .week, .month, .pinned, .starred]
#else
        static let library: [Section] = [.timers, .today, .week, .month, .pinned, .starred, .tasks]
#endif
        /// The page the window opens on.
        static let home = library[0]
        var symbol: String {
            switch self {
#if !KEITO
            case .timers: "timer"
            case .tasks: "checklist"
#endif
            case .today: "sun.max"
            case .week: "calendar"
            case .month: "calendar.badge.clock"
            case .pinned: "pin"
            case .starred: Product.isKeito ? "folder" : "star"
            case .settings: "gearshape"
            case .account: "person.crop.circle"
            }
        }
    }

    private(set) var client: APIClient?
    private(set) var site: URL?
    /// Where links open: the account's own address (e.g. a custom domain), else `site`.
    private(set) var webSite: URL?
    private(set) var accountName: String?
    /// The workspace's name, where there is one to show (Keito); else the site stands for it.
    private(set) var workspace: String?
    /// Whether you may say what's billable; Keito can keep that to the project.
    private(set) var canSetBillable = true
    private(set) var userId: RemoteID?
    private(set) var timers: [TWTimer] = []
    /// Whether they have arrived once: until then, none listed doesn't mean none runs.
    private(set) var timersLoaded = false
    private(set) var starred: [Project] = []
    private(set) var pins: [WorkItem] = []
    private(set) var recents: [WorkItem] = []
    /// Seconds taken off a timer's Teamwork time (an edited or idle-trimmed time Teamwork didn't take; negative adds
    /// time), applied when it's logged. Dropped once Teamwork's own time is changed (e.g. on the web).
    // ponytail: only a fallback, since edits and idle removal set Teamwork's time; the web app shows Teamwork's time
    // until it's logged.
    private(set) var adjustments: [RemoteID: Adjustment] = [:]
    /// When a timer's entry starts, for a timer given another day than its own in Edit Timer. Teamwork's timers
    /// carry no date, so it's kept here and applied when the timer is logged. Until then the timer is listed and
    /// counted on that day (`day(of:)`), not today.
    private(set) var logStarts: [RemoteID: Date] = [:]

    struct Adjustment: Codable, Equatable {
        var seconds: TimeInterval
        /// Teamwork's time for the timer when last checked, and when that was.
        var teamwork: TimeInterval
        var checked: Date

        /// Still applies if Teamwork's time only ran on since (at most as long as the clock did, with 5 s for
        /// rounding and clock skew); any other jump means it was changed elsewhere and Teamwork's time wins.
        // ponytail: an increase smaller than the time since the last check (one poll; longer after sleep) goes unseen.
        func rebased(on teamwork: TimeInterval, at now: Date) -> Adjustment? {
            guard teamwork > self.teamwork - 5, teamwork < self.teamwork + now.timeIntervalSince(checked) + 5 else { return nil }
            return Adjustment(seconds: seconds, teamwork: teamwork, checked: now)
        }
    }
    /// Bumped after each successful log so entry lists reload.
    private(set) var logRevision = 0
    /// Logged entries per week (key: the week's start), shared by the popover and the window. A week shows
    /// from here at once while it reloads in the background; the weeks either side load ahead.
    // ponytail: never evicted; a week is a few dozen entries.
    private(set) var weeks: [Date: [TimeEntry]] = [:]
    /// Clock for every timer display (menu bar, rows, totals), which all show h:mm: it moves when the running timer's
    /// minute ticks over (each second while the menu bar shows seconds). Time-based views (`Text(timerInterval:)`,
    /// `TimelineView`) spin at 100 % CPU inside a MenuBarExtra label, so the label renders plain text against this instead.
    private(set) var menuBarNow = Date.now
    @ObservationIgnored private var ticker: Task<Void, Never>?
    var section: Section? = .home { didSet { starredPath = [] } }
    /// The project open under Starred Projects. Kept here so a section change can pop it: a page pushed inside the
    /// split view's detail column outlives the StarredView that pushed it, and stayed on screen over every other page.
    var starredPath: [Project] = []
    var showingNewTimer = false
    var showingLogAll = false
    /// Your working hours per weekday and working day (`lengthOfDay`) from Teamwork, in seconds; nil if not set.
    private(set) var teamworkHours: [Int: TimeInterval]?
    private(set) var teamworkDayLength: TimeInterval?
    /// Your own working day from Settings, replacing Teamwork's on each working day; nil uses Teamwork's.
    var customDayLength: TimeInterval? {
        didSet { defaults.set(customDayLength, forKey: "customDayLength") }
    }
    /// Tasks assigned to you and due today, for the popover.
    private(set) var dueToday: [WorkItem] = []
    /// Opens the main window from places without a SwiftUI environment (notification actions).
    @ObservationIgnored var openMainWindow: (() -> Void)?
    var errorMessage: String?
    /// Requests are waiting out Teamwork's rate limit (HTTP 429) before retrying; a status, not an error.
    private(set) var rateLimited = false
    /// A short confirmation after a successful write (`ToastOverlay` shows it). Failures go to `errorMessage`.
    private(set) var toast: Toast?
    @ObservationIgnored private var toastExpiry: Task<Void, Never>?

    struct Toast: Equatable {
        let id = UUID()
        let message: String
        let symbol: String
    }

    private var projectNames: [RemoteID: String] = [:]
    private var taskNames: [RemoteID: String] = [:]
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// Opts out of App Nap, which can stretch an idle menu bar app's 15 s poll well past that (a timer started on
    /// the web showed 30 s+ late). Idle system sleep still happens.
    @ObservationIgnored private let awake = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "Syncing \(Product.service) timers")
    @ObservationIgnored let reminders = Reminders()
    private(set) var sessionID = UUID()
    enum LogStatus: String, Codable { case uncertain, posted }
    private(set) var logAttempts: [RemoteID: LogStatus] = [:]
    private var accountReady = false
    private var loggingTimers: Set<RemoteID> = []
    @ObservationIgnored private var completedTimers: Set<RemoteID> = []
    /// Starts, pauses and resumes in flight, and finished. A timers page read meanwhile may predate one, so it's dropped.
    @ObservationIgnored private var toggling = 0
    @ObservationIgnored private var toggled = 0
    @ObservationIgnored private var pollError: String?
    /// Every display is asleep (the Mac itself may be awake): see `pollDelay`.
    @ObservationIgnored private var displaysAsleep = false
    @ObservationIgnored private var starting: Set<String> = []
    @ObservationIgnored private var loggingItems: Set<String> = []
    @ObservationIgnored private var requests: [UUID: () -> Void] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let logDirectory: URL
    @ObservationIgnored private let polls: Bool
    private var accountKey: String? {
        guard let site, let userId else { return nil }
#if KEITO
        return "account.\(site.absoluteString).\(client?.credentials.account ?? "").\(userId)"
#else
        return "account.\(site.absoluteString).\(userId)"
#endif
    }
    private var logFile: URL? {
        accountKey.map { logDirectory.appending(path: SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() + ".json") }
    }
    @ObservationIgnored private var idle: IdleMonitor?

    var isSignedIn: Bool { client != nil }
    var activeTimer: TWTimer? { timers.first(where: \.running) ?? timers.first }
    var runningTimer: TWTimer? { timers.first(where: \.running) }

    /// Seconds to work in an interval (a day, a week); nil when it has no working days.
    func target(in interval: DateInterval) -> TimeInterval? {
        workTarget(in: interval, days: workingDays(teamwork: teamworkHours, lengthOfDay: teamworkDayLength, custom: customDayLength))
    }

    /// `polls: false` leaves out the background poller (checks drive refreshes themselves, so nothing races them).
    init(defaults: UserDefaults = .standard,
         logDirectory: URL = URL.applicationSupportDirectory
            .appending(path: "\(Bundle.main.bundleIdentifier ?? "com.doxigo.TeamworkTimer")/LogAttempts"),
         polls: Bool = true) {
        self.defaults = defaults
        self.logDirectory = logDirectory
        self.polls = polls
        customDayLength = defaults.object(forKey: "customDayLength") as? TimeInterval
        reminders.store = self
        idle = IdleMonitor(store: self)
        do {
            if let data = try Keychain.get("credentials") {
                activate(try JSONDecoder().decode(Credentials.self, from: data))
                Task { await loadStarred() }
                // Not only at sign-in: macOS can forget the permission between builds (see bundle.sh), and a
                // notification posted without it is dropped silently. Asks nothing once it's been answered.
                if Reminders.wanted { Task { await Reminders.requestPermission() } }
            }
        } catch { errorMessage = error.localizedDescription }
        let workspace = NSWorkspace.shared.notificationCenter
        Task {
            for await _ in workspace.notifications(named: NSWorkspace.didWakeNotification) {
                await refresh()
            }
        }
        // With the displays asleep nobody reads the clock: it stops, and the poll slows (`pollDelay`).
        Task {
            for await _ in workspace.notifications(named: NSWorkspace.screensDidSleepNotification) {
                displaysAsleep = true
                updateTicker()
            }
        }
        Task {
            for await _ in workspace.notifications(named: NSWorkspace.screensDidWakeNotification) {
                displaysAsleep = false
                menuBarNow = .now
                updateTicker()
                if client != nil { startPolling() } // now, not when the slow poll next comes round
            }
        }
    }

    // MARK: Session

#if KEITO
    func signIn(company: String, key: String) async throws {
        let company = company.trimmingCharacters(in: .whitespacesAndNewlines), key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !company.isEmpty, !key.isEmpty else { throw SignInError("Enter your Company ID and API key.") }
        try await connect(Credentials(kind: .apiToken, site: keitoSite, secret: key, account: company))
    }
#else
    func signIn(site input: String, token: String) async throws {
        guard let site = normalizedSite(input) else { throw SignInError("Enter your Teamwork site, e.g. acme.teamwork.com") }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        try await connect(Credentials(kind: .apiToken, site: site, secret: token))
    }

    /// "Sign in with Teamwork": Stint's built-in app, redirecting to its build-time redirect (`builtInRedirect`).
    func signInWithTeamwork() async throws {
        guard let app = Launchpad.builtIn else { throw SignInError("This build of Stint has no built-in Teamwork app.") }
        try await connect(authorize(clientID: app.id, clientSecret: app.secret, redirect: app.redirect))
    }

    /// "Use your own app": a client the user registered in their Developer Portal.
    func signInWithOAuth(clientID: String, clientSecret: String, redirect: String) async throws {
        guard let redirect = oauthRedirect(redirect) else {
            throw SignInError("Use \(appRedirect.absoluteString), or an HTTP loopback redirect with a port from 1 to 65535, e.g. http://localhost:8123")
        }
        let credentials = try await authorize(clientID: clientID, clientSecret: clientSecret, redirect: redirect)
        try? Keychain.set(Data(clientSecret.utf8), for: "oauthClientSecret") // convenience only; the code is already spent
        try await connect(credentials)
    }

    /// Opens Teamwork's sign-in page (in Stint's window for `teamworkRedirect`, else the browser) and exchanges
    /// the code it redirects back with.
    private func authorize(clientID: String, clientSecret: String?, redirect: URL) async throws -> Credentials {
        let state = try Launchpad.makeState()
        let login = Launchpad.loginURL(clientID: clientID, redirect: redirect, state: state)
        let code: String
        if redirect == teamworkRedirect {
            code = try await WebSignIn.waitForCode(login: login, redirect: redirect, state: state)
        } else if redirect == appRedirect {
            code = try await AppRedirect.waitForCode(login: login, state: state)
        } else {
            async let browserCode = LoopbackServer.waitForCode(on: redirect, state: state)
            guard NSWorkspace.shared.open(login) else { throw SignInError("The sign-in page could not be opened.") }
            code = try await browserCode
        }
        let credentials = try await Launchpad.exchange(code: code, clientID: clientID, clientSecret: clientSecret, redirect: redirect)
        try Task.checkCancellation()
        NSApp.activate()
        return credentials
    }

    static func savedOAuthSecret() throws -> String? {
        try Keychain.get("oauthClientSecret").map { String(decoding: $0, as: UTF8.self) }
    }
#endif

    func signOut() throws {
        try Keychain.set(nil, for: "credentials")
        clearSession()
    }

    private func clearSession() {
        poller?.cancel()
        for cancel in requests.values { cancel() }
        requests = [:]
        sessionID = UUID()
        client = nil
        site = nil
        webSite = nil
        accountName = nil
        workspace = nil
        canSetBillable = true
        userId = nil
        teamworkHours = nil
        teamworkDayLength = nil
        timers = []
        timersLoaded = false
        starred = []
        pins = []
        recents = []
        dueToday = []
        adjustments = [:]
        logStarts = [:]
        projectNames = [:]
        taskNames = [:]
        weeks = [:]
        logAttempts = [:]
        accountReady = false
        loggingTimers = []
        completedTimers = []
        logRevision = 0
        showingNewTimer = false
        showingLogAll = false
        errorMessage = nil
        rateLimited = false
        toast = nil
        idle?.reset()
        reminders.reset()
        updateTicker()
    }

    /// Starts the menu bar clock while a timer runs with a display awake; stops it otherwise.
    func updateTicker() {
        guard runningTimer != nil, !displaysAsleep else {
            ticker?.cancel()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(200))
                guard let self else { return }
                guard let timer = runningTimer else { continue }
                // Moved every second, it redrew the menu bar item each second: ~1.5 % CPU with nothing open.
                // ponytail: still wakes each second to look; sleep to the next minute if those wakeups ever matter.
                let now = Date.now
                if defaults.bool(forKey: "menuBarSeconds") || Int(elapsed(timer, at: now)) / 60 != Int(elapsed(timer, at: menuBarNow)) / 60 {
                    menuBarNow = now
                }
            }
        }
    }

    private func connect(_ credentials: Credentials) async throws {
        let session = sessionID
        let me = try await APIClient(credentials: credentials).me()
        try Task.checkCancellation()
        guard sessionID == session else { throw CancellationError() }
        try Keychain.set(try JSONEncoder().encode(credentials), for: "credentials")
        activate(credentials)
        identify(me)
        await loadStarred()
        if Reminders.wanted { await Reminders.requestPermission() }
    }

    private func identify(_ me: Account) {
        accountReady = false
        (userId, accountName, teamworkDayLength, teamworkHours) = (me.id, me.name, me.dayLength, me.hours)
        webSite = me.web ?? site
        (workspace, canSetBillable) = (me.workspace, me.canSetBillable)
        pins = load("pins") ?? adoptLegacy("pins") ?? []
        recents = load("recents") ?? adoptLegacy("recents") ?? []
        adjustments = load("adjustments") ?? adoptLegacy("adjustments") ?? [:]
        logStarts = load("logStarts") ?? [:]
        if let logFile, FileManager.default.fileExists(atPath: logFile.path) {
            do {
                logAttempts = try JSONDecoder().decode([RemoteID: LogStatus].self, from: Data(contentsOf: logFile))
            } catch {
                // An unreadable receipt file mustn't lock the account out of polling and logging: set it aside and warn.
                let aside = logFile.appendingPathExtension("unreadable")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: logFile, to: aside)
                errorMessage = "Earlier log receipts couldn't be read. If a log was interrupted, check Teamwork for a duplicate entry."
            }
        }
        accountReady = true
    }

    private func activate(_ credentials: Credentials) {
        clearSession()
        let session = sessionID
        client = APIClient(credentials: credentials) { [weak self] waiting in
            guard let self, sessionID == session else { return }
            rateLimited = waiting
            if waiting { AccessibilityNotification.Announcement(Self.rateLimitStatus).post() }
        }
        site = credentials.site
        webSite = credentials.site
        startPolling()
    }

    /// Polls from now on, in place of any poll already going.
    private func startPolling() {
        guard polls else { return }
        poller?.cancel()
        poller = Task { [weak self] in
            var delay = Self.pollSeconds
            while !Task.isCancelled {
                await self?.refresh()
                // This week is ready before the popover first opens (retried until it loads).
                if self?.weeks.isEmpty == true { await self?.loadWeek(containing: .now) }
                guard !Task.isCancelled else { return }
                self?.reminders.check()
                delay = Self.pollDelay(after: delay, failed: self?.pollError != nil, asleep: self?.displaysAsleep == true)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    /// Seconds until the next poll: 15, or twice the last wait, up to a minute, after a poll that failed (offline, a
    /// sign-in Teamwork rejects), so a dead connection isn't asked four times a minute. With the displays asleep,
    /// 5 minutes, enough for the reminders; waking a display polls at once (`screensDidWakeNotification`).
    // ponytail: a rejected sign-in (401) is still asked once a minute; stop for good if Teamwork ever minds.
    static func pollDelay(after last: TimeInterval, failed: Bool, asleep: Bool) -> TimeInterval {
        if asleep { return 300 }
        return failed ? min(max(last, pollSeconds) * 2, 60) : pollSeconds
    }

    // MARK: Sync

    /// False when the timers couldn't be fetched, or a start, pause or resume overtook them.
    @discardableResult
    func refresh() async -> Bool {
        let toggledBefore = toggled
        // Asked for alongside the account (at launch), not after it, so the first timer shows sooner.
        async let answer = poll({ try await $0.timers() })
        if !accountReady {
            guard let me = await poll({ try await $0.me() }) else { return false }
            identify(me)
        }
        guard let page = await answer else { return false }
        // A failed poll's banner (e.g. offline right after wake) clears once polling works; failed writes stay.
        if let pollError, errorMessage == pollError { errorMessage = nil }
        pollError = nil
        merge(page.included)
#if KEITO
        // A timer that's gone was stopped, here or on the web, and is an entry now. Those load first, so its time
        // moves from one list to the other in one go.
        let stopped = toggling == 0 && timers.contains { old in !page.timers.contains { $0.id == old.id } }
        if stopped { await fetchWeek(containing: .now) }
#endif
        // A start, pause or resume since this page was asked for: it may predate it, and `start` and `toggle` refresh after.
        guard toggling == 0, toggled == toggledBefore else { return false }
        timers = ordered(page.timers)
        if !timersLoaded { timersLoaded = true }
#if KEITO
        for timer in timers { dropEntry(timer.id) } // resumed on the web: an entry no longer, or its time counts twice
        if stopped { logRevision += 1 }
#endif
        updateTicker()
        if let running = runningTimer, let item = workItem(for: running) { remember(item) }
        // Time already logged but the timer's removal failed: remove it now, so it can't keep running and have
        // its extra time dropped by a later remove-only log.
        for timer in timers where logAttempts[timer.id] == .posted && !loggingTimers.contains(timer.id) {
            if await perform({ try await $0.delete(timer.id) }) != nil {
                completedTimers.insert(timer.id)
                timers.removeAll { $0.id == timer.id }
            }
        }
        // Logged or deleted timers drop their adjustment; so do timers whose time was changed elsewhere.
        if !adjustments.isEmpty {
            let now = Date.now
            for (id, adjustment) in adjustments {
                adjustments[id] = timers.first { $0.id == id }.flatMap { adjustment.rebased(on: $0.elapsed(at: now), at: now) }
            }
            save(adjustments, "adjustments")
        }
        if logStarts.contains(where: { id, _ in !timers.contains { $0.id == id } }) {
            logStarts = logStarts.filter { id, _ in timers.contains { $0.id == id } }
            save(logStarts, "logStarts")
        }
        return true
    }

    /// The Refresh command (⌘R): the timers, then every entry list (Today, This Week, This Month, Starred Projects,
    /// the popover's day), which reload when `logRevision` moves. Not for the poller: that would reload them all
    /// every 15 seconds.
    func refreshAll() async {
        await refresh()
        if Product.isKeito { await loadStarred() } // your assignments, which search goes through
        logRevision += 1
    }

    func loadStarred() async {
        if let projects = await perform({ try await $0.starredProjects() }) { starred = projects }
    }

    /// Whether today's logged time plus the timers' (the popover header's total) reaches today's target.
    /// Fetches today's entries first, so a day filled on the web counts; false without a target or a fetch.
    func filledToday(at now: Date = .now) async -> Bool {
        guard let target = target(in: Calendar.current.dateInterval(of: .day, for: now)!),
              let entries = await timeEntries(from: now, to: now) else { return false }
        let logged = TimeInterval(entries.reduce(0) { $0 + $1.minutes } * 60)
        return logged + tracked(in: Calendar.current.dateInterval(of: .day, for: now)!, at: now) >= target
    }

    /// Reloads the week containing `date`, then fetches the weeks either side that aren't cached yet
    /// (never future ones), so stepping through days and weeks shows totals without waiting.
    func loadWeek(containing date: Date) async {
        let calendar = Calendar.current
        guard let week = calendar.dateInterval(of: .weekOfYear, for: date) else { return }
        await fetchWeek(week)
        for offset in [-1, 1] {
            guard let start = calendar.date(byAdding: .weekOfYear, value: offset, to: week.start),
                  start <= .now, weeks[start] == nil,
                  let neighbour = calendar.dateInterval(of: .weekOfYear, for: start) else { continue }
            await fetchWeek(neighbour)
        }
    }

    /// Reloads every week a month touches, side by side, so This Month fills from the same cache.
    func loadWeeks(covering interval: DateInterval) async {
        await withTaskGroup(of: Void.self) { group in
            for week in weekIntervals(covering: interval) { group.addTask { await self.fetchWeek(week) } }
        }
    }

    /// Whether the week a day is in has loaded once.
    func hasWeek(of day: Date) -> Bool { weeks[Calendar.current.dateInterval(of: .weekOfYear, for: day)!.start] != nil }

    private func fetchWeek(_ week: DateInterval) async {
        // Only a changed week: the reload on every popover open redrew the whole day list.
        if let entries = await timeEntries(from: week.start, to: week.end.addingTimeInterval(-1)), weeks[week.start] != entries {
            weeks[week.start] = entries
        }
    }

    /// nil when Teamwork couldn't be reached, so callers keep what they had.
    func timeEntries(from: Date, to: Date) async -> [TimeEntry]? {
        guard let userId, let page = await perform({ try await $0.timeEntries(userId: userId, from: from, to: to) }) else { return nil }
        merge(page.included)
        return page.timelogs
    }

#if !KEITO
    func myTasks(_ filter: APIClient.TaskFilter) async -> [AssignedTask]? {
        guard let userId else { return nil }
        return await perform { try await $0.myTasks(userId: userId, filter: filter) }
    }
#endif

    // MARK: Timer actions

    /// The timer already tracking this work, if any. Teamwork allows one timer per task.
    func timer(for item: WorkItem) -> TWTimer? {
        timers.first { $0.projectId == item.projectId && $0.taskId == item.taskId && $0.ticket?.id == item.ticket?.id }
    }

    func start(_ item: WorkItem) async {
        // A double click sends one request.
        let key = item.targetID
        guard starting.insert(key).inserted else { return }
        defer { starting.remove(key) }
        // Teamwork refuses a second timer on the same task (403): resume or keep the existing one instead.
        // Keito takes several, so there other notes are other work, unless they're one ticket's; without any, it's
        // the timer that's running.
        if let existing = timer(for: item),
           !Product.isKeito || item.ticket != nil || item.description.isEmpty || item.description == existing.description {
            if !existing.running { await toggle(existing) }
            remember(item)
            return
        }
        // ponytail: until the answer (a round trip) the row's ID is made up, so acting on it reaches no timer at
        // Teamwork (404); disable rows with a placeholder ID if that's ever hit.
        let row = TWTimer(id: .placeholder, description: item.description, running: true, billable: item.billable,
                          duration: 0, lastStartedAt: .now, projectId: item.projectId, taskId: item.taskId, ticket: item.ticket)
        await begin(item, as: row) { try await $0.startTimer(item) }
    }

    /// Shows `placeholder` running while `send` starts it.
    private func begin(_ item: WorkItem, as placeholder: TWTimer,
                       send: @escaping @MainActor (APIClient) async throws -> TWTimer?) async {
        let session = sessionID
        let originals = timers.filter(\.running)
        // Shown at once, running alone (`stopRunningTimers`), not after Teamwork's answer and a refresh (about a
        // second). Teamwork's timer from its answer replaces this placeholder, which goes if Teamwork refuses.
        if projectNames[item.projectId] == nil { projectNames[item.projectId] = item.projectName }
        if let id = item.taskId, let name = item.taskName, taskNames[id] == nil { taskNames[id] = name }
        var shown = timers
        for index in shown.indices where shown[index].running { shown[index].setRunning(false, at: .now) }
        timers = ordered(shown + [placeholder])
        updateTicker()
        toggling += 1
        let sent = await perform(send)
        toggling -= 1
        toggled += 1
        guard sessionID == session else { return }
        if let sent {
            remember(item)
            if let created = sent { timers = ordered(timers.map { $0.id == placeholder.id ? created : $0 }) }
        } else {
            timers = ordered(timers.filter { $0.id != placeholder.id }.map { row in originals.first { $0.id == row.id } ?? row })
            updateTicker()
        }
        await refresh()
    }

#if KEITO
    /// Continues an entry of today's as the running timer: the same entry in Keito, adding to the time it holds. Its
    /// row moves to the timers at once, and back if Keito refuses.
    func resume(_ entry: TimeEntry) async {
        guard let item = workItem(for: entry), starting.insert(entry.id).inserted else { return }
        defer { starting.remove(entry.id) }
        let session = sessionID
        let week = dropEntry(entry.id)
        let row = TWTimer(id: entry.id, description: entry.description, running: true, billable: entry.billable,
                          duration: entry.minutes * 60, lastStartedAt: .now, projectId: entry.projectId, taskId: entry.taskId,
                          ticket: entry.ticket)
        await begin(item, as: row) { try await $0.resume(entry.id); return nil }
        guard sessionID == session, let week, !timers.contains(where: { $0.id == entry.id }) else { return }
        if weeks[week]?.contains(where: { $0.id == entry.id }) == false { weeks[week]?.append(entry) }
        await fetchWeek(containing: week)
    }

    /// Takes an entry out of the loaded weeks; returns the week it was in.
    @discardableResult
    private func dropEntry(_ id: RemoteID) -> Date? {
        guard let week = weeks.first(where: { $0.value.contains { $0.id == id } })?.key else { return nil }
        weeks[week]?.removeAll { $0.id == id }
        return week
    }

    private func fetchWeek(containing date: Date) async {
        if let week = Calendar.current.dateInterval(of: .weekOfYear, for: date) { await fetchWeek(week) }
    }

    /// Whether an entry can carry on as a timer: today's, and still open. An older day's entry would grow on its own day.
    func canResume(_ entry: TimeEntry) -> Bool {
        !entry.locked && entry.taskId != nil && entry.timeLogged.map(Calendar.current.isDateInToday) == true
    }
#endif

    func workItem(for entry: TimeEntry) -> WorkItem? {
        entry.projectId.map {
            WorkItem(projectId: $0, projectName: projectName($0), taskId: entry.taskId, taskName: entry.taskId.flatMap(taskName),
                     description: entry.description, billable: entry.billable, ticket: entry.ticket)
        }
    }

    /// Pauses the running timer, else resumes the last one. Menu command and global shortcut.
    func pauseOrResume() async {
        if let runningTimer { await toggle(runningTimer) } else { await resumeLast() }
    }

    func resumeLast() async {
        if let paused = timers.first(where: { !$0.running }) { await toggle(paused) }
        else if let last = recents.first {
#if KEITO
            // Today's entry for it carries on, if there is one, so stopping and resuming keeps to one entry.
            if !hasWeek(of: .now) { await fetchWeek(containing: .now) } // the shortcut, before the popover was ever opened
            if let today = todaysEntry(for: last) { return await resume(today) }
#endif
            await start(last)
        }
    }

    /// What `resumeLast` would carry on with, and the time it already holds: nil while that's still loading.
    var upNext: (item: WorkItem, time: TimeInterval?)? {
        if let paused = timers.first(where: { !$0.running }), let item = workItem(for: paused) { return (item, elapsed(paused)) }
        guard let last = recents.first else { return nil }
#if KEITO
        guard timersLoaded, hasWeek(of: .now) else { return (last, nil) }
        return (last, todaysEntry(for: last).map { TimeInterval($0.minutes * 60) } ?? 0)
#else
        return (last, 0)
#endif
    }

#if KEITO
    /// The latest of today's entries for this work that can still carry on.
    private func todaysEntry(for item: WorkItem) -> TimeEntry? {
        weeks.values.joined().filter { entry in
            canResume(entry) && (item.ticket != nil || entry.description == item.description)
                && workItem(for: entry)?.sameTarget(as: item) == true
        }.max { ($0.timeLogged ?? .distantPast) < ($1.timeLogged ?? .distantPast) }
    }
#endif

    func toggle(_ timer: TWTimer) async {
        let session = sessionID
        let tracked = elapsed(timer)
        let other = timers.first { $0.running && $0.id != timer.id }
        let originals = timers.filter { $0.id == timer.id || $0.id == other?.id }
        // Shown at once, not after Teamwork's answer and a refresh (about a second); put back if Teamwork refuses.
        var shown = timers
        for index in shown.indices where shown[index].id == timer.id || shown[index].id == other?.id {
            shown[index].setRunning(shown[index].id == timer.id && !timer.running, at: .now)
        }
        timers = ordered(shown)
        updateTicker()
        toggling += 1
        let sent: Void? = await perform { client in
            if timer.running {
                try await client.pause(timer.id)
            } else {
                // One running timer at a time; don't rely on the server pausing the other one.
                if let other { try await client.pause(other.id) }
                try await client.resume(timer.id)
            }
        }
        toggling -= 1
        toggled += 1
        guard sessionID == session else { return }
        if sent == nil {
            timers = ordered(timers.map { item in originals.first { $0.id == item.id } ?? item })
            updateTicker()
        }
        await refresh()
        if Product.isKeito, sent != nil, timer.running { showToast("Logged \(tracked.hoursMinutes) to \(title(of: timer))") }
    }

    /// Running first, then the most recently used.
    private func ordered(_ timers: [TWTimer]) -> [TWTimer] {
        timers.sorted { ($0.running ? 1 : 0, $0.lastActive) > ($1.running ? 1 : 0, $1.lastActive) }
    }

    /// Time shown and logged for a timer: Teamwork's time with the local adjustment applied.
    func elapsed(_ timer: TWTimer, at now: Date = .now) -> TimeInterval {
        max(0, timer.elapsed(at: now) - (adjustments[timer.id]?.seconds ?? 0))
    }

    /// The day a timer is listed and counted on: the one set in Edit Timer, else today (a timer has no date of
    /// its own until it's logged).
    func day(of timer: TWTimer, at now: Date = .now) -> Date {
        Calendar.current.startOfDay(for: logStarts[timer.id] ?? now)
    }

    /// The timers of a day, week or month: those whose day falls in it.
    func timers(in interval: DateInterval, at now: Date = .now) -> [TWTimer] {
        timers.filter { interval.holds(day(of: $0, at: now)) }
    }

    /// Their time. Without `now`, on the menu bar's clock while one of them runs, so only a view that shows a
    /// running timer follows the clock.
    func tracked(in interval: DateInterval, at now: Date? = nil) -> TimeInterval {
        let mine = timers(in: interval, at: now ?? .now)
        let now = now ?? (mine.contains(where: \.running) ? menuBarNow : .now)
        return mine.reduce(0) { $0 + elapsed($1, at: now) }
    }

    func name(of timer: TWTimer) -> WorkName { workItem(for: timer)?.name ?? WorkName(title: title(of: timer)) }

#if !KEITO
    /// Logs the timer. Teamwork's own "complete" is used when nothing was changed; an edited duration,
    /// removed idle time or "mark task complete" logs the entry directly and then deletes the timer.
    /// `start` moves the entry to another day (and so logs it directly). Returns false if Teamwork refused.
    func log(_ timer: TWTimer, seconds: TimeInterval, durationEdited: Bool, start: Date? = nil, description: String,
             billable: Bool, markTaskComplete: Bool) async -> Bool {
        let session = sessionID
        // A receipt means this time was logged earlier and only the leftover timer goes now: no "Logged" toast.
        let fresh = logAttempts[timer.id] == nil
        let logged = await logTimer(timer, seconds: seconds, durationEdited: durationEdited, start: start,
                                    description: description, billable: billable, markTaskComplete: markTaskComplete)
        guard sessionID == session else { return false }
        if logged { logRevision += 1 }
        await refresh()
        if logged && fresh { showToast("Logged \(seconds.hoursMinutes) to \(title(of: timer))") }
        return logged
    }
#endif

    /// Logs time straight to a task or project on `day`, with no timer created or touched.
    /// Returns false if Teamwork refused.
    func log(_ item: WorkItem, seconds: TimeInterval, on day: Date, description: String, billable: Bool,
             markTaskComplete: Bool) async -> Bool {
        guard seconds.isFinite, seconds >= 60, seconds <= 86400 else {
            errorMessage = "Enter a duration between one minute and 24 hours."
            return false
        }
        // A double click posts once.
        let key = item.targetID
        guard loggingItems.insert(key).inserted else { return false }
        defer { loggingItems.remove(key) }
        let session = sessionID
        // Ends at this time of day (now, for today), but never before the day starts, so it stays on that day.
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: day)
        let end = dayStart.addingTimeInterval(Date.now.timeIntervalSince(calendar.startOfDay(for: .now)))
        let start = max(dayStart, end.addingTimeInterval(-seconds))
        // ponytail: no receipt as timers keep, so nothing stops a second post. An answer that never came (timeout,
        // dropped connection, 5xx) is told apart from a refusal, and the form says the time may be logged already.
        // The outer nil: refused or failed outright (`perform` showed why). A message inside: sent, unconfirmed.
        let unconfirmed: String?? = await perform { client -> String? in
            do {
#if KEITO
                try await client.logTime(projectId: item.projectId, taskId: item.taskId, seconds: seconds, start: start,
                                         description: description, billable: billable, markTaskComplete: false, ticket: item.ticket)
#else
                try await client.logTime(projectId: item.projectId, taskId: item.taskId, seconds: seconds, start: start,
                                         description: description, billable: billable, markTaskComplete: markTaskComplete)
#endif
                return nil
            } catch where Self.mayHaveLanded(error) {
                return error.localizedDescription
            }
        }
        guard sessionID == session, let unconfirmed else { return false }
        if let unconfirmed {
            errorMessage = "\(unconfirmed) The time may have been logged all the same: check \(Product.service) before trying again."
            return false
        }
        logRevision += 1
        remember(item)
        showToast("Logged \(seconds.hoursMinutes) to \(item.title)")
        return true
    }

#if !KEITO // Its timers are saved as they stop: nothing to log, and no leftover timer to recover.
    func isLogging(_ id: RemoteID) -> Bool { loggingTimers.contains(id) }

    private func logTimer(_ timer: TWTimer, seconds: TimeInterval, durationEdited: Bool, start: Date? = nil,
                          description: String, billable: Bool, markTaskComplete: Bool) async -> Bool {
        if completedTimers.contains(timer.id) { return true }
        guard accountReady else { errorMessage = "Account recovery must finish before logging."; return false }
        guard loggingTimers.insert(timer.id).inserted else { return false }
        let session = sessionID
        defer { if sessionID == session { loggingTimers.remove(timer.id) } }
        guard timers.contains(where: { $0.id == timer.id }) else {
            errorMessage = "This timer no longer exists. Refresh before logging."
            return false
        }
        if logAttempts[timer.id] == .uncertain {
            errorMessage = "The previous log may have succeeded. Check Teamwork before retrying."
            return false
        }
        let start = start ?? logStarts[timer.id]
        let direct = durationEdited || markTaskComplete || adjustments[timer.id] != nil || start != nil
        if logAttempts[timer.id] != .posted {
            guard seconds.isFinite, seconds >= 60, !direct || seconds <= 86400 else {
                errorMessage = "Enter a duration between one minute and 24 hours."
                return false
            }
            if !direct, description != timer.description || billable != timer.billable {
                guard await perform({ try await $0.update(timer, description: description, billable: billable) }) != nil else { return false }
            }
            guard !direct || timer.projectId != nil else { errorMessage = "This timer has no project to log against."; return false }
            do { try setLogStatus(.uncertain, for: timer.id) } catch { errorMessage = error.localizedDescription; return false }
            let posted: Void? = await perform { client in
                do {
                    if direct {
                        try await client.logTime(projectId: timer.projectId!, taskId: timer.taskId, seconds: seconds,
                                                 start: start ?? timer.startedAt ?? .now.addingTimeInterval(-seconds),
                                                 description: description, billable: billable, markTaskComplete: markTaskComplete)
                    } else { try await client.complete(timer.id) }
                } catch {
                    if self.sessionID == session, let api = error as? APIError, (400..<500).contains(api.status), api.status != 408 {
                        try self.setLogStatus(nil, for: timer.id)
                    }
                    throw error
                }
            }
            guard sessionID == session else { return false }
            guard posted != nil else { return false }
            do { try setLogStatus(.posted, for: timer.id) } catch { errorMessage = "Time was logged, but its receipt could not be saved. Check Teamwork before retrying. \(error.localizedDescription)"; return false }
            if !direct {
                completedTimers.insert(timer.id)
                timers.removeAll { $0.id == timer.id }
                return true
            }
        }
        if await perform({ try await $0.delete(timer.id) }) != nil {
            completedTimers.insert(timer.id)
            timers.removeAll { $0.id == timer.id }
        } else if sessionID == session {
            errorMessage = "Time is already logged. The timer could not be removed; retrying will only remove it."
        }
        return sessionID == session
    }

    private func setLogStatus(_ status: LogStatus?, for id: RemoteID) throws {
        guard let logFile else { throw SignInError("The account is not ready for logging.") }
        var attempts = logAttempts
        attempts[id] = status
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(attempts).write(to: logFile, options: .atomic)
        logAttempts = attempts
    }

    func resolveLog(_ timer: TWTimer, entryExists: Bool) async {
        guard let status = logAttempts[timer.id], status == .uncertain || entryExists,
              !loggingTimers.contains(timer.id) else { return }
        if status == .uncertain {
            do { try setLogStatus(entryExists ? .posted : nil, for: timer.id) }
            catch { errorMessage = error.localizedDescription; return }
        }
        errorMessage = nil
        if entryExists, timers.contains(where: { $0.id == timer.id }) {
            _ = await log(timer, seconds: max(60, elapsed(timer)), durationEdited: true,
                          description: timer.description, billable: timer.billable, markTaskComplete: false)
        }
    }

    func logAll(_ drafts: [(timer: TWTimer, seconds: TimeInterval, durationEdited: Bool, billable: Bool)]) async -> Set<RemoteID> {
        let session = sessionID
        var logged: Set<RemoteID> = []
        for draft in drafts {
            guard sessionID == session, !Task.isCancelled else { break }
            if await logTimer(draft.timer, seconds: draft.seconds, durationEdited: draft.durationEdited,
                              description: draft.timer.description, billable: draft.billable, markTaskComplete: false) {
                logged.insert(draft.timer.id)
            }
        }
        guard sessionID == session else { return [] }
        if !logged.isEmpty { logRevision += 1 }
        await refresh()
        // Only when all went through: after a partial batch the form stays open with the error.
        if !drafts.isEmpty && logged.count == drafts.count {
            let total = drafts.reduce(0) { $0 + $1.seconds }.hoursMinutes
            showToast(drafts.count == 1 ? "Logged \(total) to \(title(of: drafts[0].timer))" : "Logged \(drafts.count) timers · \(total)")
        }
        return logged
    }

    /// Opens the main window with the Log All sheet (end-of-day notification).
    func showLogAll() {
        NSApp.activate()
        openMainWindow?()
        section = .timers
        showingLogAll = true
    }
#endif

    /// Moves a timer to another project/task and/or edits its notes; `seconds` sets its tracked time from now on.
    func edit(_ timer: TWTimer, target: WorkItem?, description: String, billable: Bool,
              seconds: TimeInterval? = nil) async -> Bool {
        // The form holds the timer as it was when it opened. Whether it runs *now* decides how its time is set
        // (pause, set, resume), so a timer paused meanwhile isn't started again by saving.
        let timer = timers.first { $0.id == timer.id } ?? timer
        let sent = Date.now
        // Keito's new time takes a stop and a start: a poll in between would see no timer.
        if Product.isKeito { toggling += 1 }
        let ok: Void? = await perform {
            try await $0.update(timer, target: target, description: description, billable: billable, seconds: seconds)
        }
        if Product.isKeito { toggling -= 1; toggled += 1 }
        if ok != nil, let target { remember(target) }
        let fresh = await refresh()
        if ok != nil, let seconds {
            // Teamwork holds the new time, so the local adjustment goes. If the timer still reads otherwise (Teamwork
            // ignored `seconds`), the difference is kept locally until it's logged, like removed idle time.
            adjustments[timer.id] = nil
            if fresh, let current = timers.first(where: { $0.id == timer.id }) {
                let now = Date.now, roundTrip = now.timeIntervalSince(sent)
                let drift = current.elapsed(at: now) - seconds - (current.running ? roundTrip : 0)
                // A running timer reads up to a round trip short, give or take clock skew.
                if Product.isKeito {
                    // A minute's slack: Keito may round a time to hundredths of an hour.
                    if abs(drift) > roundTrip + 60 { errorMessage = "Keito kept this timer at \(current.elapsed(at: now).hoursMinutes)." }
                } else if abs(drift) > roundTrip + 5 {
                    adjustments[timer.id] = Adjustment(seconds: drift, teamwork: current.elapsed(at: now), checked: now)
                }
            }
            save(adjustments, "adjustments")
        }
        if ok != nil { showToast(target.map { "Timer moved to \($0.title)" } ?? "Timer updated") }
        return ok != nil
    }

    /// Sets the day (and start time) the timer's entry lands on when it's logged; nil goes back to the timer's own.
    func setLogStart(_ start: Date?, for timer: TWTimer) {
        let moved = start.map { !Calendar.current.isDate($0, inSameDayAs: day(of: timer)) } ?? false
        logStarts[timer.id] = start
        save(logStarts, "logStarts")
        // It leaves the day it was listed on: say where it went.
        if moved, let start { showToast("Timer set for \(start.dayName)", symbol: "calendar") }
    }

    func updateEntry(_ entry: TimeEntry, target: WorkItem? = nil, seconds: TimeInterval, start: Date, description: String,
                     billable: Bool) async -> Bool {
        let ok: Void? = await perform {
#if KEITO
            try await $0.updateEntry(entry, seconds: seconds, start: start, description: description, billable: billable, target: target)
#else
            try await $0.updateEntry(entry.id, seconds: seconds, start: start, description: description, billable: billable, target: target)
#endif
        }
        if ok != nil { logRevision += 1 }
        if ok != nil { showToast(target.map { "Entry moved to \($0.title)" } ?? "Entry updated") }
        return ok != nil
    }

    func deleteEntry(_ entry: TimeEntry) async {
        let ok: Void? = await perform { try await $0.deleteEntry(entry.id) }
        if ok != nil { logRevision += 1 }
        if ok != nil { showToast("Entry deleted", symbol: "trash") }
    }

    /// The task a pasted or dropped Teamwork link points to.
    func item(fromLink text: String) async -> WorkItem? {
#if KEITO
        return nil // see `taskID(fromLink:)`
#else
        guard let id = taskID(fromLink: text) else { return nil }
        // A full link to another site names that site's task: here its number is no task, or a different one.
        if let host = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))?.host()?.lowercased(),
           ![site, webSite].contains(where: { $0?.host()?.lowercased() == host }) {
            errorMessage = "That link is to \(host), not your Teamwork site."
            return nil
        }
        return await perform { try await $0.task(id) } ?? nil
#endif
    }

    func refreshDueToday() async {
#if !KEITO // no due dates there
        if let tasks = await myTasks(.today) { dueToday = tasks.map(\.item) }
#endif
    }

    func discard(_ timer: TWTimer) async {
        let ok: Void? = await perform { try await $0.delete(timer.id) }
        await refresh()
        if ok != nil { showToast("Timer discarded", symbol: "trash") }
    }

    /// Idle prompt outcome: sets the timer's time on Teamwork without the idle stretch, optionally pausing it.
    func removeIdle(from since: Date, to end: Date, timer: TWTimer, session: UUID, stop: Bool) async {
        guard sessionID == session, let current = timers.first(where: { $0.id == timer.id }) else { return }
#if KEITO
        toggling += 1
        let ok: Void? = await perform { try await $0.removeIdle(current, from: since, to: end, stop: stop) }
        toggling -= 1
        toggled += 1
        guard sessionID == session else { return }
        await refresh()
        if ok != nil { showToast(stop ? "Idle time removed, timer stopped" : "Idle time removed") }
#else
        let shown = elapsed(current, at: end)
        let idle = min(current.trackedTime(from: since, to: end), shown)
        // A running timer kept counting while the prompt was up.
        let seconds = shown - idle + (current.running ? max(0, Date.now.timeIntervalSince(end)) : 0)
        let set = await edit(current, target: nil, description: current.description, billable: current.billable, seconds: seconds)
        guard sessionID == session else { return }
        if !set, let latest = timers.first(where: { $0.id == timer.id }) {
            // The request failed (offline or refused): keep it locally until it's logged, so the removal isn't lost.
            // If Teamwork applied it after all (a timeout), its time drops at a later refresh and this gives way.
            // ponytail: unless that refresh was edit()'s own; then the idle time comes off twice.
            let now = Date.now
            adjustments[timer.id] = Adjustment(seconds: (adjustments[timer.id]?.seconds ?? 0) + idle,
                                               teamwork: latest.elapsed(at: now), checked: now)
            save(adjustments, "adjustments")
        }
        if stop, let current = timers.first(where: { $0.id == timer.id }), current.running { await toggle(current) }
#endif
    }

    // MARK: Projects, tasks, pins

    func search(_ query: String, in project: Project?) async -> [WorkItem] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return await perform { client in
#if KEITO
            // Tasks only: Keito takes no time on a project alone.
            guard project != nil || !query.isEmpty else { return [] }
            return try await client.tasks(matching: query, projectId: project?.id)
#else
            if let project {
                let tasks = try await client.tasks(matching: query, projectId: project.id, projectName: project.name)
                return query.isEmpty ? [WorkItem(project: project)] + tasks : tasks
            }
            guard !query.isEmpty else { return [] }
            async let projects = client.projects(matching: query)
            async let tasks = client.tasks(matching: query, projectId: nil, projectName: nil)
            return try await projects.map(WorkItem.init(project:)) + tasks
#endif
        } ?? []
    }

#if !KEITO
    func setStarred(_ project: Project, _ isStarred: Bool) async {
        await perform { try await $0.setStarred(project.id, isStarred) }
        await loadStarred()
    }
#endif

    func isPinned(_ item: WorkItem) -> Bool { pins.contains { $0.sameTarget(as: item) } }

    func togglePin(_ item: WorkItem) {
        if isPinned(item) { pins.removeAll { $0.sameTarget(as: item) } } else { pins.append(item) }
        save(pins, "pins")
    }

    /// Puts the pin at place `from` in the place `to`; the pins between them move up or down one.
    func movePin(from: Int, to: Int) {
        guard from != to, pins.indices.contains(from), pins.indices.contains(to) else { return }
        pins.insert(pins.remove(at: from), at: to)
        save(pins, "pins")
    }

    func workItem(for timer: TWTimer) -> WorkItem? {
        guard let projectId = timer.projectId else { return nil }
        return WorkItem(projectId: projectId, projectName: projectName(projectId),
                        taskId: timer.taskId, taskName: timer.taskId.flatMap { taskNames[$0] },
                        description: timer.description, billable: timer.billable, ticket: timer.ticket)
    }

    func projectName(_ id: RemoteID) -> String { projectNames[id] ?? "Project \(id)" }
    func taskName(_ id: RemoteID) -> String? { taskNames[id] }

    func title(of timer: TWTimer) -> String {
        timer.ticket?.title(notes: timer.description) ?? timer.taskId.flatMap { taskNames[$0] } ?? timer.projectId.map(projectName)
            ?? (timer.description.isEmpty ? "Timer" : timer.description)
    }

    func subtitle(of timer: TWTimer) -> String? {
        if timer.ticket != nil { return workItem(for: timer)?.subtitle }
        return timer.taskId == nil ? nil : timer.projectId.map(projectName)
    }

    /// Web link for a task, else its project. In Stint for Keito the ticket's: Keito documents no addresses for tasks.
    func webURL(projectId: RemoteID?, taskId: RemoteID?, ticket: Ticket? = nil) -> URL? {
        guard !Product.isKeito else { return ticket?.url }
        guard let site = webSite else { return nil }
        if let taskId { return site.appending(path: "app/tasks/\(taskId)") }
        return projectId.map { site.appending(path: "app/projects/\($0)") }
    }

    private func remember(_ item: WorkItem) {
        if recents.first == item { return } // polling sees the same running timer every 15 s
        recents.removeAll { $0.sameTarget(as: item) }
        recents.insert(item, at: 0)
        recents = Array(recents.prefix(5))
        save(recents, "recents")
    }

    /// Writes only what changed: a dictionary write notifies observers even with the same value, so every poll
    /// redrew each row showing a name.
    private func merge(_ included: Included) {
        for project in included.projects.values where projectNames[project.id] != project.name { projectNames[project.id] = project.name }
        for task in included.tasks.values where taskNames[task.id] != task.name { taskNames[task.id] = task.name }
    }

    // MARK: Helpers

    /// Shows a confirmation for 2 s (after the list has refreshed, so it lands with the change), replacing
    /// any earlier one, and reads it to VoiceOver.
    private func showToast(_ message: String, symbol: String = "checkmark.circle.fill") {
        toast = Toast(message: message, symbol: symbol)
        AccessibilityNotification.Announcement(message).post()
        toastExpiry?.cancel()
        toastExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    func dismissToast() {
        toastExpiry?.cancel()
        toast = nil
    }

    @discardableResult
    private func perform<T: Sendable>(_ work: @escaping @MainActor (APIClient) async throws -> T) async -> T? {
        guard let client, !Task.isCancelled else { return nil }
        let id = UUID()
        let task = Task { try Task.checkCancellation(); return try await work(client) }
        requests[id] = { task.cancel() }
        defer { requests[id] = nil }
        do {
            let value = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard self.client === client, !Task.isCancelled else { return nil }
            return value
        } catch {
            if self.client === client, !Self.isCancellation(error), !Task.isCancelled { errorMessage = error.localizedDescription }
            return nil
        }
    }

    /// Whether a failed write may still have reached Teamwork: its answer timed out or was cut off, or the server
    /// erred (5xx). Not a refusal (4xx), a request cancelled, or one that never left (offline).
    private static func mayHaveLanded(_ error: any Error) -> Bool {
        if let api = error as? APIError { return !(400..<500).contains(api.status) || api.status == 408 }
        if let url = error as? URLError { return url.code == .timedOut || url.code == .networkConnectionLost }
        return false
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Runs a poll request; its failure message is remembered so the next successful poll can clear it.
    private func poll<T: Sendable>(_ work: @escaping @MainActor (APIClient) async throws -> T) async -> T? {
        let before = errorMessage
        let result = await perform(work)
        if result == nil, errorMessage != before { pollError = errorMessage }
        return result
    }

    /// Values saved before keys were scoped per account: the first account to sign in adopts them, once.
    private func adoptLegacy<T: Codable>(_ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        defaults.removeObject(forKey: key)
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { return nil }
        save(value, key)
        return value
    }

    private func load<T: Decodable>(_ key: String) -> T? {
        guard let accountKey else { return nil }
        return defaults.data(forKey: "\(accountKey).\(key)").flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save(_ value: some Encodable, _ key: String) {
        guard let accountKey else { return }
        defaults.set(try? JSONEncoder().encode(value), forKey: "\(accountKey).\(key)")
    }
}
