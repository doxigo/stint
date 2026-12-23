import Foundation

/// Which app this build is: Stint (Teamwork), or Stint for Keito, compiled with `-DKEITO` (`KEITO=1 ./bundle.sh`).
/// Two apps from one source, each with its own ID, so sign-in, settings, pins and menu bar item never mix.
enum Product {
#if KEITO
    static let isKeito = true
    static let name = "Stint for Keito"
    static let service = "Keito"
    /// Stopping a Keito timer saves its time as an entry: nothing stays paused, and there's nothing left to log.
    static let stop = "Stop"
    static let stopSymbol = "stop.fill"
    static let idleSymbol = "stopwatch"
#else
    static let isKeito = false
    static let name = "Stint"
    static let service = "Teamwork"
    static let stop = "Pause"
    static let stopSymbol = "pause.fill"
    static let idleSymbol = "timer"
#endif

    /// "Open in Teamwork". Stint for Keito's links are its tickets', so they name that site: "Open in Jira".
    static func openTitle(_ url: URL) -> String {
        guard isKeito, let host = url.host() else { return "Open in \(service)" }
        return "Open in \(host.hasSuffix(".atlassian.net") ? "Jira" : host)"
    }
}

/// The ticket an entry is tracked for, such as a Jira issue: Keito's `external_reference`, held whole so it goes back
/// as it came. Never set in Stint. The entry's task then only says what kind of work it was ("Development"), so the
/// ticket is what rows show.
struct Ticket: Codable, Hashable, Sendable {
    let id: String
    var groupId, accountId, permalink, service, serviceName, displayName, groupName, parentId: String?
    /// Read from the notes of an entry Keito's Jira panel made (`init(jiraNotes:)`), so Keito's own link to Jira can't
    /// be changed from here. Never sent.
    var fromJira: Bool?

    var label: String { displayName ?? id }

    /// A web address only: it comes from whatever made the entry.
    var url: URL? { permalink.flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil } }

    /// The notes, which name the ticket when the timer starts in Jira ("ABC-12 Fix the import"), else its key and them.
    func title(notes: String) -> String {
        if notes.isEmpty { return label }
        return key(in: notes) == nil ? "\(label) \(notes)" : notes
    }

    /// `title(notes:)` without the key it starts with ("Fix the import"), unless there's nothing else.
    func heading(notes: String) -> String {
        let title = title(notes: notes)
        guard let key = key(in: title), key.lowerBound == title.startIndex else { return title }
        let heading = title[key.upperBound...].drop { $0.isWhitespace || "-–—:|".contains($0) }
        return heading.isEmpty ? title : String(heading)
    }

    /// Where the text names this ticket, by its whole key: ABC-12 isn't ABC-1.
    func key(in text: String) -> Range<String.Index>? {
        [label, id, url?.lastPathComponent].compactMap(\.self).lazy.compactMap { key in
            text.ranges(of: key).first { range in
                ![text[..<range.lowerBound].last, text[range.upperBound...].first].contains { $0.map { $0.isLetter || $0.isNumber } == true }
            }
        }.first
    }

    /// As Keito's requests take it.
    var fields: [String: String] {
        ["id": id, "group_id": groupId, "account_id": accountId, "permalink": permalink, "service": service,
         "service_name": serviceName, "display_name": displayName, "group_name": groupName, "parent_id": parentId].compactMapValues { $0 }
    }
}

extension Ticket {
    /// The Jira issue an entry's notes start with ("ABC-12 Fix the import"). Keito's Jira panel writes them so, and
    /// links the entry in fields its API leaves out. `site` (Settings › Account) gives the link.
    // ponytail: notes edited to start otherwise lose the ticket here, though not in Keito.
    init?(jiraNotes notes: String, site: URL?) {
        guard let key = notes.prefixMatch(of: ##/\s*([A-Z][A-Z0-9_]+-\d+)\b/##)?.1 else { return nil }
        self.init(id: String(key), permalink: site?.appending(path: "browse/\(key)").absoluteString, service: site?.host(),
                  serviceName: "Jira", fromJira: true)
    }
}

#if KEITO
typealias RemoteID = String
extension String {
    /// An ID no record has, for a row shown before the server's answer.
    static var placeholder: String { "new-\(UUID())" }
    static var none: String { "" }
}
#else
typealias RemoteID = Int
extension Int {
    /// An ID no record has, for a row shown before the server's answer.
    static var placeholder: Int { .random(in: .min ..< 0) }
    static var none: Int { 0 }
}
#endif

/// The signed-in person. `dayLength` is their working day and `hours` their working hours per weekday, in seconds;
/// `web` the site's own address, `workspace` its name (Keito).
struct Account: Sendable {
    var id: RemoteID
    var name: String
    var dayLength: TimeInterval?
    var hours: [Int: TimeInterval]?
    var web: URL?
    var workspace: String?
    var canSetBillable = true
}

/// A Teamwork v3 timer (`/projects/api/v3/me/timers`).
struct TWTimer: Decodable, Identifiable, Equatable, Sendable {
    /// One run of the timer; `to` is nil (or unreliable) for the run in progress.
    struct Interval: Decodable, Equatable, Sendable {
        let from: Date
        var to: Date?
    }

    let id: RemoteID
    var description: String
    var running: Bool
    var billable: Bool
    /// Teamwork's time for the finished runs, in seconds; the run in progress counts from `lastStartedAt`.
    var duration: Int
    var lastStartedAt: Date?
    var intervals: [Interval]
    var projectId: RemoteID?
    var taskId: RemoteID?
    var ticket: Ticket?

    init(id: RemoteID, description: String = "", running: Bool, billable: Bool = false, duration: Int,
         lastStartedAt: Date?, intervals: [Interval] = [], projectId: RemoteID? = nil, taskId: RemoteID? = nil, ticket: Ticket? = nil) {
        self.id = id
        self.description = description
        self.running = running
        self.billable = billable
        self.duration = duration
        self.lastStartedAt = lastStartedAt
        self.intervals = intervals
        self.projectId = projectId
        self.taskId = taskId
        self.ticket = ticket
    }

    private enum CodingKeys: String, CodingKey {
        case id, description, running, billable, duration, lastStartedAt, intervals, projectId, taskId, project, task
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(RemoteID.self, forKey: .id)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        running = try c.decodeIfPresent(Bool.self, forKey: .running) ?? false
        billable = try c.decodeIfPresent(Bool.self, forKey: .billable) ?? false
        duration = try c.decodeIfPresent(Int.self, forKey: .duration) ?? 0
        lastStartedAt = try c.decodeIfPresent(Date.self, forKey: .lastStartedAt)
        intervals = (try? c.decodeIfPresent([Interval].self, forKey: .intervals)) ?? []
        projectId = try c.decodeIfPresent(RemoteID.self, forKey: .projectId) ?? c.decodeIfPresent(Ref.self, forKey: .project)?.id
        taskId = try c.decodeIfPresent(RemoteID.self, forKey: .taskId) ?? c.decodeIfPresent(Ref.self, forKey: .task)?.id
    }

    /// Teamwork's time, worked out the way its web app does: `duration` plus the run in progress. Not the sum of
    /// `intervals`: editing the time (`seconds`, as the web app does) replaces them with one "normalized" run whose
    /// span needn't match the new time.
    func elapsed(at now: Date = .now) -> TimeInterval {
        TimeInterval(duration) + (running ? lastStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0 : 0)
    }

    func trackedTime(from start: Date, to end: Date) -> TimeInterval {
        guard end > start else { return 0 }
        let current = running ? lastStartedAt : nil
        let finished = intervals.reduce(0.0) { sum, run in
            guard let to = run.to, current.map({ run.from < $0.addingTimeInterval(-1) }) ?? true else { return sum }
            return sum + max(0, min(to, end).timeIntervalSince(max(run.from, start)))
        }
        let active = current.map { max(0, end.timeIntervalSince(max($0, start))) } ?? 0
        return min(elapsed(at: end), finished + active)
    }

    /// Starts or pauses it locally, as Teamwork will: a pause banks the run in progress.
    mutating func setRunning(_ on: Bool, at now: Date) {
        guard on != running else { return }
        if on {
            lastStartedAt = now
        } else {
            duration = Int(elapsed(at: now))
            if let start = lastStartedAt { intervals.append(Interval(from: start, to: now)) }
        }
        running = on
    }

    /// When the timer first started; this is the start time a time entry should carry.
    var startedAt: Date? { intervals.map(\.from).min() ?? lastStartedAt }

    /// Last time the timer ran, for "most recently used" ordering.
    var lastActive: Date {
        ([lastStartedAt].compactMap { $0 } + intervals.flatMap { [$0.from, $0.to].compactMap { $0 } }).max() ?? .distantPast
    }
}

/// v3 relationship stub, e.g. `{"id": 1, "type": "projects"}`.
private struct Ref: Decodable { let id: RemoteID }

struct Project: Decodable, Identifiable, Hashable, Sendable {
    let id: RemoteID
    let name: String
}

/// A logged time entry (v3 `timelogs`).
struct TimeEntry: Decodable, Identifiable, Hashable, Sendable {
    let id: RemoteID
    var minutes: Int
    var description: String
    var timeLogged: Date?
    var billable: Bool
    var locked: Bool
    /// Whether it says when it started. Keito's can hold a duration alone.
    var timed = true
    var projectId: RemoteID?
    var taskId: RemoteID?
    var ticket: Ticket?

    private enum CodingKeys: String, CodingKey {
        case id, minutes, description, timeLogged, isBillable, billable, isLocked, projectId, taskId, project, task
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(RemoteID.self, forKey: .id)
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 0
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        timeLogged = try? c.decodeIfPresent(Date.self, forKey: .timeLogged)
        billable = try c.decodeIfPresent(Bool.self, forKey: .isBillable) ?? c.decodeIfPresent(Bool.self, forKey: .billable) ?? false
        locked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        projectId = try c.decodeIfPresent(RemoteID.self, forKey: .projectId) ?? c.decodeIfPresent(Ref.self, forKey: .project)?.id
        taskId = try c.decodeIfPresent(RemoteID.self, forKey: .taskId) ?? c.decodeIfPresent(Ref.self, forKey: .task)?.id
    }
}

struct TWTask: Decodable, Identifiable, Hashable, Sendable {
    let id: RemoteID
    let name: String
    var projectId: RemoteID?
    var tasklistId: RemoteID?
    var tasklistName: String?
    /// The start of the local day it's due; Teamwork sends a bare date ("2026-11-06").
    var dueDate: Date?

    private enum CodingKeys: String, CodingKey { case id, name, projectId, tasklistId, tasklist, dueDate }

    /// Tasklist link; its `meta` names the project and the list without a sideload.
    private struct ListRef: Decodable {
        struct Meta: Decodable { var projectId: RemoteID?; var name: String? }
        let id: RemoteID
        var meta: Meta?
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(RemoteID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        let list = try? c.decodeIfPresent(ListRef.self, forKey: .tasklist)
        projectId = try c.decodeIfPresent(RemoteID.self, forKey: .projectId) ?? list?.meta?.projectId
        tasklistId = try c.decodeIfPresent(RemoteID.self, forKey: .tasklistId) ?? list?.id
        tasklistName = list?.meta?.name
        // The first ten characters, so a full timestamp reads as its date too.
        dueDate = (try? c.decodeIfPresent(String.self, forKey: .dueDate)).flatMap {
            $0.flatMap { try? Date(String($0.prefix(10)), strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }
        }
    }
}

/// A task assigned to you, as My Tasks lists it.
struct AssignedTask: Identifiable, Hashable, Sendable {
    var item: WorkItem
    var list: String?
    var due: Date?
    var id: String { item.id }
}

struct Tasklist: Decodable, Identifiable, Sendable {
    let id: RemoteID
    var projectId: RemoteID?

    private enum CodingKeys: String, CodingKey { case id, projectId, project }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(RemoteID.self, forKey: .id)
        projectId = try c.decodeIfPresent(RemoteID.self, forKey: .projectId) ?? c.decodeIfPresent(Ref.self, forKey: .project)?.id
    }
}

/// Sideloaded records. v3 keys them by ID string; arrays are accepted too.
struct Included: Decodable, Sendable {
    var projects: [String: Project] = [:]
    var tasks: [String: TWTask] = [:]
    var tasklists: [String: Tasklist] = [:]

    init() {}

    mutating func merge(_ other: Included) {
        projects.merge(other.projects) { _, new in new }
        tasks.merge(other.tasks) { _, new in new }
        tasklists.merge(other.tasklists) { _, new in new }
    }

    private enum CodingKeys: String, CodingKey { case projects, tasks, tasklists }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projects = Self.records(c, .projects)
        tasks = Self.records(c, .tasks)
        tasklists = Self.records(c, .tasklists)
    }

    private static func records<T: Decodable & Identifiable>(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [String: T] where T.ID == RemoteID {
        if let map = try? c.decodeIfPresent([String: T].self, forKey: key) { return map }
        let list = (try? c.decodeIfPresent([T].self, forKey: key)) ?? []
        return Dictionary(list.map { (String($0.id), $0) }, uniquingKeysWith: { a, _ in a })
    }
}

/// Work as the quiet look names it: what it is, then where it belongs. A row has room for one place, so what tells the
/// client comes first: the ticket, else the project (task names like "Meetings" repeat across projects).
struct WorkName: Equatable, Sendable {
    let title: String
    var place: [String] = []
}

/// Something a timer can run on: a project, optionally narrowed to a task. Pins and recents are these.
struct WorkItem: Codable, Hashable, Identifiable, Sendable {
    var projectId: RemoteID
    var projectName: String
    var taskId: RemoteID?
    var taskName: String?
    var description = ""
    var billable = false
    var ticket: Ticket?

    var id: String { "\(targetID)-\(description)" }
    var targetID: String { "\(projectId)-\(taskId.map { "\($0)" } ?? "0")" + (ticket.map { "-\($0.id)" } ?? "") }
    var title: String { ticket?.title(notes: description) ?? taskName ?? projectName }
    var subtitle: String? { taskName.map { ticket == nil ? projectName : "\(projectName) · \($0)" } }

    /// The ticket or the notes lead, as in Keito many of them share one task ("Development").
    var name: WorkName {
        if let ticket {
            let title = ticket.heading(notes: description)
            return WorkName(title: title, place: (ticket.key(in: title) == nil ? [ticket.label] : []) + [projectName])
        }
        let path = [projectName] + [taskName].compactMap(\.self)
        return description.isEmpty ? WorkName(title: path.last!, place: path.dropLast()) : WorkName(title: description, place: path)
    }

    /// The same project and task and, as many tickets share one task, the same ticket.
    func sameTarget(as other: WorkItem) -> Bool {
        projectId == other.projectId && taskId == other.taskId && ticket?.id == other.ticket?.id
    }
}

extension WorkItem {
    init(project: Project) { self.init(projectId: project.id, projectName: project.name) }

    /// What a typed filter searches (`matchesFilter`): task, project and notes.
    var filterFields: [String] { [taskName, projectName, description, ticket?.label].compactMap { $0 } }
}

struct Credentials: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case apiToken, oauth }
    var kind: Kind
    var site: URL
    var secret: String
    /// Keito's Company ID; nil for Teamwork.
    var account: String?

    var headers: [String: String] {
#if KEITO
        ["Authorization": "Bearer \(secret)", "Keito-Account-Id": account ?? ""]
#else
        ["Authorization": authorization]
#endif
    }

    var authorization: String {
        switch kind {
        case .apiToken: "Basic " + Data("\(secret):x".utf8).base64EncodedString()
        case .oauth: "Bearer \(secret)"
        }
    }
}

/// The settings that don't start at off or zero, stated once. Run before anything reads a setting (the app's
/// `init`): every reader then gets these until the user changes one, `@AppStorage` included, whose own default
/// is never used after this.
func registerSettingDefaults() {
    UserDefaults.standard.register(defaults: [
        "idleEnabled": true, "idleMinutes": 10, "menuBarHighlight": true,
        "longTimerAlert": true, "endOfDayNudge": !Product.isKeito, "autoUpdate": !Product.isKeito, "roundingStep": 15,
        "quietLook": Product.isKeito,
    ])
}

/// "acme.teamwork.com" or a pasted page URL → `https://acme.teamwork.com/`.
func normalizedSite(_ input: String) -> URL? {
    var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.contains("://") { text = "https://" + text }
    guard let host = URLComponents(string: text)?.host, host.contains(".") else { return nil }
    return URL(string: "https://\(host)/")
}

/// Task ID from a pasted or dropped Teamwork link: ".../app/tasks/123", "...#/tasks/123", "/tasks/123.json".
/// Never one in Stint for Keito: Keito documents no web links to tasks.
func taskID(fromLink text: String) -> Int? {
#if KEITO
    return nil
#else
    guard let match = text.firstMatch(of: ##/(?:^|[/#])tasks/(\d+)(?:[/?#.]|$)/##) else { return nil }
    return Int(match.1)
#endif
}

/// Seconds to work per weekday (`Calendar` weekday, 1 = Sunday): Teamwork's working hours, else its `lengthOfDay`
/// Monday to Friday. `custom` (Settings) replaces the length of each working day.
func workingDays(teamwork: [Int: TimeInterval]?, lengthOfDay: TimeInterval?, custom: TimeInterval?) -> [Int: TimeInterval] {
    var days = teamwork?.filter { $0.value > 0 } ?? [:]
    if days.isEmpty, let length = lengthOfDay ?? custom { for weekday in 2...6 { days[weekday] = length } }
    if let custom { days = days.mapValues { _ in custom } }
    return days
}

extension Date {
    /// The day in words: "Today", "Yesterday", "Tomorrow", else "Mon 19 Oct" (with the year in another one).
    var dayName: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return "Today" }
        if calendar.isDateInYesterday(self) { return "Yesterday" }
        if calendar.isDateInTomorrow(self) { return "Tomorrow" }
        return calendar.isDate(self, equalTo: .now, toGranularity: .year)
            ? formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            : formatted(.dateTime.day().month(.abbreviated).year())
    }
}

extension DateInterval {
    /// Whether `date` is in the interval, counting its start but not its end: midnight belongs to the day it
    /// starts. `contains` counts both ends, which put an entry logged at 0:00 on two days, weeks and months.
    func holds(_ date: Date) -> Bool { start <= date && date < end }
}

/// The weeks an interval touches: one for a day or a week, four to six for a month.
func weekIntervals(covering interval: DateInterval, calendar: Calendar = .current) -> [DateInterval] {
    var weeks: [DateInterval] = []
    var day = interval.start
    while day < interval.end, let week = calendar.dateInterval(of: .weekOfYear, for: day) {
        weeks.append(week)
        day = week.end
    }
    return weeks
}

/// Seconds to work in an interval, for daily and weekly targets; nil when it has no working days.
func workTarget(in interval: DateInterval, days: [Int: TimeInterval], calendar: Calendar = .current) -> TimeInterval? {
    var total: TimeInterval = 0
    var day = calendar.startOfDay(for: interval.start)
    while day < interval.end {
        total += days[calendar.component(.weekday, from: day)] ?? 0
        day = calendar.date(byAdding: .day, value: 1, to: day)!
    }
    return total > 0 ? total : nil
}

/// The sign-in redirect the app takes itself: a private-use scheme registered in Info.plist (CFBundleURLTypes).
let appRedirect = URL(string: "stint://oauth/callback")!

/// Teamwork's suggested redirect for its App Login Flow. The page never loads: Stint's sign-in window
/// (`WebSignIn`) stops the navigation to it and takes the code.
let teamworkRedirect = URL(string: "https://www.teamwork.com/callback")!

/// The built-in app's redirect, chosen at build time (TEAMWORK_REDIRECT in bundle.sh): `teamworkRedirect` signs in
/// in Stint's own window; anything else (the default) is `appRedirect`, through a browser sheet.
func builtInRedirect(_ value: String?) -> URL { value == teamworkRedirect.absoluteString ? teamworkRedirect : appRedirect }

/// Whether `url` goes to `redirect`: the same scheme, host, port and path, with any query.
func isRedirect(_ url: URL, to redirect: URL) -> Bool {
    url.scheme?.lowercased() == redirect.scheme && url.host()?.lowercased() == redirect.host() && url.path() == redirect.path()
        && url.port == redirect.port && url.user() == nil
}

/// A redirect sign-in can use: `appRedirect`, or an HTTP loopback address with a port.
func oauthRedirect(_ input: String) -> URL? {
    if input == appRedirect.absoluteString { return appRedirect }
    guard let url = URL(string: input), url.scheme == "http",
          ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? ""),
          let port = url.port, (1...65535).contains(port),
          url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
    return url
}

/// Query items of the browser's loopback request, e.g. "GET /?code=abc HTTP/1.1" → ["code": "abc"].
func callbackQuery(fromRequest request: String, redirect: URL, state: String) -> [String: String] {
    guard request.contains("\r\n\r\n") else { return [:] }
    let requestLine = request.components(separatedBy: "\r\n").first ?? ""
    let parts = requestLine.split(separator: " ")
    guard parts.count == 3, parts[0] == "GET", parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0",
          parts[1].hasPrefix("/"), !parts[1].hasPrefix("//"),
          let url = URLComponents(string: "http://localhost" + parts[1]),
          url.path == (redirect.path(percentEncoded: false).isEmpty ? "/" : redirect.path(percentEncoded: false)) else { return [:] }
    return verifiedCallback(url.queryItems, state: state)
}

/// Query items of a redirect to the app itself (`appRedirect`) or caught in its window (`teamworkRedirect`), checked the same way.
func callbackQuery(fromURL url: URL, redirect: URL, state: String) -> [String: String] {
    guard isRedirect(url, to: redirect) else { return [:] }
    return verifiedCallback(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, state: state)
}

/// The callback's query when it answers this sign-in: the expected `state` and exactly one of `code` or `error`,
/// with no name repeated.
private func verifiedCallback(_ items: [URLQueryItem]?, state: String) -> [String: String] {
    let items = items ?? []
    guard Set(items.map(\.name)).count == items.count else { return [:] }
    let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    guard query["state"] == state,
          (query["code"]?.isEmpty == false) != (query["error"]?.isEmpty == false) else { return [:] }
    return query
}

/// Whether something answers a typed filter: every word of `query` appears in at least one of `fields` (an entry's
/// task, project and notes), in any order, ignoring case and accents. An empty query matches everything.
func matchesFilter(_ query: String, fields: [String]) -> Bool {
    query.split(whereSeparator: \.isWhitespace).allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
}

/// Automatic rounding of logged time (Settings › General › Time Logs).
enum Rounding: String, CaseIterable, Identifiable, Sendable {
    case off = "Off"
    case up = "Round up"
    case down = "Round down"
    case nearest = "Round to nearest"
    var id: Self { self }

    static let steps = [5, 6, 10, 15, 30, 60]

    /// Rounds the whole minutes in `seconds` to multiples of `step` minutes (Teamwork logs whole minutes,
    /// so 1:15:20 rounds up to 1:15, not 1:30). Never rounds to zero: the exact time is kept instead.
    func apply(_ seconds: TimeInterval, step: Int) -> TimeInterval {
        guard self != .off, step > 0 else { return seconds }
        let steps = Double(Int(seconds) / 60) / Double(step)
        let rounded = switch self {
        case .up: steps.rounded(.up)
        case .down: steps.rounded(.down)
        case .nearest, .off: steps.rounded(.toNearestOrAwayFromZero)
        }
        let minutes = Int(rounded) * step
        return minutes > 0 ? TimeInterval(minutes * 60) : seconds
    }
}

/// Typed durations: "1:30", "130" or "0130" (h:mm without the colon), ":45", "1.5", "1,5" (hours), "90m",
/// "1h30", "1h 30m", "2h". A bare number of one or two digits means hours, as in Harvest.
/// Returns nil for empty, zero (unless `allowZero`) or over-24h input.
/// `limit` is the longest it accepts: 24 hours, all a Teamwork time entry holds.
func parseDuration(_ input: String, allowZero: Bool = false, limit: TimeInterval = 24 * 3600) -> TimeInterval? {
    let text = input.lowercased().replacingOccurrences(of: ",", with: ".").filter { !$0.isWhitespace }
    // Digits, separators and unit letters only: rules out "-0:30", "1:-5", hex like "0x2", "1e3".
    guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isNumber || ".:hrsouminte".contains($0)) }) else { return nil }
    var hours = 0.0

    if text.contains(":") {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let m = Double(parts[1]), m < 60, parts[1].count == 2 || parts[1].count == 1 else { return nil }
        let h = parts[0].isEmpty ? 0 : Double(parts[0])
        guard let h else { return nil }
        hours = h + m / 60
    } else if text.wholeMatch(of: #/\d{3,4}/#) != nil, let h = Double(text.dropLast(2)), let m = Double(text.suffix(2)) {
        // "530" → 5:30, "1230" → 12:30: the colon left out.
        guard m < 60 else { return nil }
        hours = h + m / 60
    } else if text.wholeMatch(of: #/\d+(\.\d+)?|\.\d+/#) != nil, let plain = Double(text) {
        hours = plain
    } else {
        // "1.5h", "90m", "1h30", "1h30m"; minutes without a unit only after hours.
        let units = #/^(?:(\d+(?:\.\d+)?)(?:h|hr|hrs|hour|hours))?(?:(\d+(?:\.\d+)?)(?:m|min|mins|minute|minutes)?)?$/#
        guard let match = text.wholeMatch(of: units), match.1 != nil || match.2 != nil else { return nil }
        hours = (match.1.flatMap { Double($0) } ?? 0) + (match.2.flatMap { Double($0) } ?? 0) / 60
    }

    let seconds = (hours * 3600).rounded()
    return (seconds > 0 || allowZero) && seconds <= limit ? seconds : nil
}

/// Whether `text` is a duration, only longer than the 24 hours a time entry holds. The forms then say that
/// instead of faulting how it was typed.
func isOverADay(_ text: String) -> Bool {
    parseDuration(text) == nil && parseDuration(text, limit: .infinity) != nil
}

/// What a log form submits for a timer: the typed duration, or, left exactly as the form opened it on a timer
/// that ran past 24 hours, the tracked time itself. Untouched, the timer goes through Teamwork's own "complete",
/// which isn't held to an entry's 24 hours; anything typed is.
func loggedSeconds(typed: String, opened: String, tracked: TimeInterval) -> TimeInterval? {
    parseDuration(typed) ?? (typed == opened && tracked > 24 * 3600 ? tracked : nil)
}

/// The duration field's formatting as you type: three or four digits get their colon ("530" → "5:30",
/// "1230" → "12:30", and deleting from "12:30" gives "1:23"). Anything else stays as typed (":45", "1.5h");
/// a fifth digit is refused, keeping `previous`.
func durationWithColon(_ typed: String, previous: String) -> String {
    guard typed.wholeMatch(of: #/\d*:?\d*/#) != nil else { return typed }
    let digits = typed.filter(\.isNumber)
    switch digits.count {
    case 3...4: return "\(digits.dropLast(2)):\(digits.suffix(2))"
    case 5...: return previous
    default: return typed
    }
}

extension TimeInterval {
    /// "1:23" — truncated, never rounded up (the old app showed "0h 60m").
    var hoursMinutes: String {
        Duration.seconds(self).formatted(.time(pattern: .hourMinute(padHourToLength: 1, roundSeconds: .down)))
    }
    /// "1:23:04"
    var clock: String { Duration.seconds(self).formatted(.time(pattern: .hourMinuteSecond)) }
    /// "1h 23m" for spoken and log labels.
    var spoken: String {
        Duration.seconds(self).formatted(.units(allowed: [.hours, .minutes], width: .wide, zeroValueUnits: .hide,
                                                fractionalPart: .hide(rounded: .down)))
    }
}
