#if KEITO
import Foundation

/// Keito's API v2 (https://keito.ai/openapi-v2.yaml), with the calls the store makes of `TeamworkClient.swift`.
///
/// Keito has no timers apart from entries: a running timer is an entry with `is_running`, stopping it saves it, and
/// restarting it continues the same entry. So `timers()` is the running entry, if any, and `timeEntries` leaves it out.
extension APIClient {
    // MARK: Account

    func me() async throws -> Account {
        let user = try await user()
        // Read-only keys sign in fine and then fail at the first timer: personal ones get no company, workspace ones
        // no write capabilities.
        guard user.company != nil, user.capabilities?.canTrackTime != false else {
            throw SignInError("This API key can't track time. In Keito, create a personal key with All permitted operations.")
        }
        let name = [user.firstName, user.lastName].compactMap { $0 }.joined(separator: " ")
        // ponytail: the weekly capacity spread over Monday to Friday; a custom working day in Settings replaces it.
        let day = user.weeklyCapacity.flatMap { $0 > 0 ? $0 / 5 : nil }
        return Account(id: user.id, name: name.isEmpty ? user.email ?? "Account" : name, dayLength: day,
                       workspace: user.company?.name, canSetBillable: user.canSetBillable)
    }

    /// The signed-in person and their workspace's rules, asked for once: at launch the timers and the account both need it.
    // ponytail: kept until the next sign-in or launch, so a rule changed in Keito meanwhile shows up as a refusal.
    private func user() async throws -> KeitoUser {
        if let asked = keito.user { return try await asked.value }
        let task = Task { try await get(KeitoUser.self, "api/v2/users/me") }
        keito.user = task
        do { return try await task.value } catch { keito.user = nil; throw error }
    }

    // MARK: Timers

    /// Your running timer. Filtered to you: an administrator's list otherwise holds everyone's.
    func timers() async throws -> TimersResponse {
        let running = try await entries([.init(name: "user_id", value: try await user().id), .init(name: "is_running", value: "true")])
        return TimersResponse(timers: running.filter { $0.isRunning == true }.map(TWTimer.init), included: Included(running))
    }

    /// Starts a timer now, in place of any running one. Billable is left to Keito, which knows the task's default.
    func startTimer(_ item: WorkItem) async throws -> TWTimer? {
        guard let taskId = item.taskId else { throw SignInError("Keito tracks time on tasks. Open the project and choose one.") }
        var body: [String: Any] = ["project_id": item.projectId, "task_id": taskId, "spent_date": Self.day(.now),
                                   "is_running": true, "replace_running": true]
        if !item.description.isEmpty { body["notes"] = item.description }
        if let ticket = item.ticket { body["external_reference"] = ticket.fields }
        let answer = try await send("POST", "api/v2/time_entries", body: body)
        return (try? decoder.decode(KeitoEntry.self, from: answer)).map(TWTimer.init)
    }

    /// Stops the timer, which saves its time.
    func pause(_ id: String) async throws { try await send("PATCH", "api/v2/time_entries/\(id)/stop") }

    /// Continues the same entry, in place of any running timer.
    func resume(_ id: String) async throws {
        try await send("PATCH", "api/v2/time_entries/\(id)/restart", body: ["replace_running": true])
    }

    /// Discards the running timer. Time the entry already held from earlier stays, as an entry.
    func delete(_ id: String) async throws {
        do {
            try await send("DELETE", "api/v2/time_entries/\(id)", headers: ["X-Keito-Time-Entry-Delete-Intent": "discard-running"])
        } catch let error as APIError where error.status == 404 { return }
    }

    /// Moves the running timer, or changes its notes or billable. `seconds` sets its tracked time: it's stopped, given
    /// that time and started again, since Keito has no call for it that every workspace allows.
    func update(_ timer: TWTimer, target: WorkItem? = nil, description: String, billable: Bool,
                seconds: TimeInterval? = nil) async throws {
        var body = try Self.changes(from: (timer.description, timer.billable, timer.ticket), to: (description, billable), target: target)
        if let seconds {
            let needsTimes = try await user().needsTimes
            try await pause(timer.id)
            body["hours"] = seconds / 3600
            if needsTimes {
                let start = max(Calendar.current.startOfDay(for: .now), .now.addingTimeInterval(-seconds))
                body.merge(Self.times(start: start, seconds: seconds)) { $1 }
            }
        }
        if !body.isEmpty {
            do { try await send("PATCH", "api/v2/time_entries/\(timer.id)", body: body) }
            catch { if seconds != nil { try? await resume(timer.id) }; throw error }
        }
        guard seconds != nil else { return }
        do { try await resume(timer.id) } catch {
            throw SignInError("The new time is saved, but the timer stopped. Resume it from the day's entries. \(error.localizedDescription)")
        }
    }

    /// Takes an idle stretch off the running timer: it ends where you left (`since`) and, unless `stop`, a new one
    /// carries on from your return (`end`).
    func removeIdle(_ timer: TWTimer, from since: Date, to end: Date, stop: Bool) async throws {
        // Read again for its exact start, which Keito compares to be sure the timer hasn't changed.
        let entry = try await get(KeitoEntry.self, "api/v2/time_entries/\(timer.id)")
        guard entry.isRunning == true, let started = entry.timerStartedAt, let start = Self.date(started) else {
            throw SignInError("The timer has already stopped. Edit its entry to take the idle time off.")
        }
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var body: [String: Any] = ["action": stop ? "stop_and_remove" : "continue_and_remove",
                                   "inactive_started_at": max(since, start).formatted(iso), "expected_timer_started_at": started]
        if !stop { body["resumed_at"] = max(end, start).formatted(iso) }
        let answer = try await send("PATCH", "api/v2/time_entries/\(timer.id)/adjust_running_timer", body: body,
                                    headers: ["Idempotency-Key": UUID().uuidString])
        // The one that carries on is a new entry, and Keito doesn't say it keeps the ticket. The idle time is off
        // by now, so a refusal here isn't one of that.
        struct Adjusted: Decodable { let runningTimeEntry: KeitoEntry? }
        if let ticket = entry.ticket, let next = try? decoder.decode(Adjusted.self, from: answer).runningTimeEntry,
           next.ticket == nil {
            _ = try? await send("PATCH", "api/v2/time_entries/\(next.id)", body: ["external_reference": ticket.fields])
        }
    }

    // MARK: Time entries

    /// Logs time without a timer. Whole minutes, as the forms take them.
    func logTime(projectId: String, taskId: String?, seconds: TimeInterval, start: Date,
                 description: String, billable: Bool, markTaskComplete: Bool, ticket: Ticket? = nil) async throws {
        guard let taskId else { throw SignInError("Keito tracks time on tasks. Open the project and choose one.") }
        let user = try await user()
        var body: [String: Any] = ["project_id": projectId, "task_id": taskId, "spent_date": Self.day(start),
                                   "hours": Double(Int(seconds) / 60) / 60]
        if !description.isEmpty { body["notes"] = description }
        if let ticket { body["external_reference"] = ticket.fields }
        if user.canSetBillable { body["billable"] = billable }
        if user.needsTimes { body.merge(Self.times(start: start, seconds: seconds)) { $1 } }
        try await send("POST", "api/v2/time_entries", body: body)
    }

    /// Sends only what changed, so saving new notes can't touch the entry's seconds or its clock times.
    func updateEntry(_ entry: TimeEntry, seconds: TimeInterval, start: Date, description: String, billable: Bool,
                     target: WorkItem? = nil) async throws {
        var body = try Self.changes(from: (entry.description, entry.billable, entry.ticket), to: (description, billable), target: target)
        let old = entry.timeLogged ?? start
        if Self.day(start) != Self.day(old) { body["spent_date"] = Self.day(start) }
        let resized = Int(seconds) / 60 != entry.minutes
        if resized { body["hours"] = Double(Int(seconds) / 60) / 60 }
        // A new length also moves the end, unless that's past midnight: an entry that was resumed holds more time than
        // its clock times span.
        let endsSameDay = Calendar.current.isDate(start.addingTimeInterval(seconds - 1), inSameDayAs: start)
        if entry.timed, Self.clock(start) != Self.clock(old) || (resized && endsSameDay) {
            body.merge(Self.times(start: start, seconds: seconds)) { $1 }
        }
        if !body.isEmpty { try await send("PATCH", "api/v2/time_entries/\(entry.id)", body: body) }
    }

    func deleteEntry(_ id: String) async throws {
        try await send("DELETE", "api/v2/time_entries/\(id)", headers: ["X-Keito-Time-Entry-Delete-Intent": "saved-entry"])
    }

    /// Your saved entries between two local calendar days, inclusive. Not the running one, which is a timer here:
    /// its time would count twice.
    func timeEntries(userId: String, from: Date, to: Date) async throws -> TimeEntriesResponse {
        let saved = try await entries([.init(name: "user_id", value: userId), .init(name: "from", value: Self.day(from)),
                                       .init(name: "to", value: Self.day(to))]).filter { $0.isRunning != true }
        return TimeEntriesResponse(timelogs: saved.map(TimeEntry.init), included: Included(saved))
    }

    private func entries(_ query: [URLQueryItem]) async throws -> [KeitoEntry] {
        try await pages(KeitoEntries.self, "api/v2/time_entries", query)
    }

    // MARK: Projects & tasks

    /// The projects you're assigned to, where Teamwork has your starred ones.
    func starredProjects() async throws -> [Project] {
        keito.assignments = nil
        return try await assignments().map { Project(id: $0.project.id, name: $0.project.name) }
    }

    /// Your tasks as startable work items, matched here by task, project, project code or client: Keito lists your
    /// assignments but has no search over them.
    func tasks(matching query: String, projectId: String?) async throws -> [WorkItem] {
        let items = try await assignments().filter { projectId == nil || $0.project.id == projectId }.flatMap { mine in
            mine.taskAssignments
                .filter { matchesFilter(query, fields: [$0.task.name, mine.project.name, mine.project.code, mine.client?.name].compactMap { $0 }) }
                .sorted { $0.task.name.localizedStandardCompare($1.task.name) == .orderedAscending }
                .map { WorkItem(projectId: mine.project.id, projectName: mine.project.name, taskId: $0.task.id, taskName: $0.task.name,
                                billable: $0.billable ?? true) }
        }
        return projectId == nil ? Array(items.prefix(50)) : items
    }

    /// Projects you may track time on, by name, with their tasks. Kept 10 minutes: search asks on every pause in typing.
    private func assignments() async throws -> [KeitoAssignment] {
        if let (kept, at) = keito.assignments, Date.now.timeIntervalSince(at) < 600 { return kept }
        let mine = try await pages(KeitoAssignments.self, "api/v2/users/me/project_assignments", [])
            .filter { $0.isActive != false && $0.canTrackTime != false }
            .sorted { $0.project.name.localizedStandardCompare($1.project.name) == .orderedAscending }
        keito.assignments = (mine, .now)
        return mine
    }

    private func pages<P: KeitoPage>(_ type: P.Type, _ path: String, _ query: [URLQueryItem]) async throws -> [P.Row] {
        var rows: [P.Row] = [], page = 1, more = true
        while more {
            let next = try await get(type, path, query + [.init(name: "per_page", value: "500"), .init(name: "page", value: String(page))])
            rows += next.rows
            more = !next.rows.isEmpty && page < next.totalPages ?? 1
            page += 1
        }
        return rows
    }

    // MARK: Fields

    // An entry's day and HH:mm are read and written as they stand, so it stays on the day Keito shows it on.
    // ponytail: the times are the workspace's clock. On a Mac in another timezone, "now" in a logged entry's start is
    // the Mac's; convert with the workspace's timezone (users/me) if that's ever a need. Durations aren't affected.
    private static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    private static func clock(_ date: Date) -> String {
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }

    private static func times(start: Date, seconds: TimeInterval) -> [String: Any] {
        ["started_time": clock(start), "ended_time": clock(start.addingTimeInterval(TimeInterval(Int(seconds) / 60 * 60)))]
    }

    private static func changes(from old: (notes: String, billable: Bool, ticket: Ticket?), to new: (notes: String, billable: Bool),
                                target: WorkItem?) throws -> [String: Any] {
        var body: [String: Any] = [:]
        if new.notes != old.notes { body["notes"] = new.notes.isEmpty ? NSNull() : new.notes }
        if new.billable != old.billable { body["billable"] = new.billable }
        if let target {
            guard let taskId = target.taskId else { throw SignInError("Keito tracks time on tasks. Open the project and choose one.") }
            body["project_id"] = target.projectId
            body["task_id"] = taskId
            // A task alone leaves the ticket: its time moves from development to review, say.
            if let ticket = target.ticket, ticket.id != old.ticket?.id {
                // Its time would go on to the first ticket's worklog, under the second one's name.
                if let old = old.ticket, old.fromJira == true {
                    throw SignInError("Keito keeps this time linked to \(old.label) in Jira. Start a timer on \(ticket.label) instead.")
                }
                body["external_reference"] = ticket.fields
            }
        }
        return body
    }
}

/// Where Keito's API lives, for every workspace.
let keitoSite = URL(string: "https://app.keito.ai/")!

/// What the client keeps between requests.
struct KeitoState {
    var user: Task<KeitoUser, any Error>?
    var assignments: (list: [KeitoAssignment], at: Date)?
}

// MARK: Responses

struct TimersResponse: Sendable {
    var timers: [TWTimer]
    var included: Included
}

struct TimeEntriesResponse: Sendable {
    var timelogs: [TimeEntry]
    var included: Included
}

protocol KeitoPage: Decodable, Sendable {
    associatedtype Row: Sendable
    var rows: [Row] { get }
    var totalPages: Int? { get }
}

struct KeitoEntries: KeitoPage {
    let timeEntries: [KeitoEntry]
    var totalPages: Int?
    var rows: [KeitoEntry] { timeEntries }
}

struct KeitoAssignments: KeitoPage {
    let projectAssignments: [KeitoAssignment]
    var totalPages: Int?
    var rows: [KeitoAssignment] { projectAssignments }
}

struct KeitoEntry: Decodable, Sendable {
    struct Named: Decodable, Sendable { let id: String?; let name: String? }
    let id: String
    let projectId: String?
    let taskId: String?
    let project: Named?
    let task: Named?
    let spentDate: String?
    let hours: Double?
    let durationSeconds: Int?
    let notes: String?
    let isRunning: Bool?
    /// As sent: Keito compares it exactly (`removeIdle`).
    let timerStartedAt: String?
    let startedTime: String?
    let isLocked: Bool?
    let isClosed: Bool?
    let isBilled: Bool?
    let billable: Bool?
    let source: String?
    let externalReference: Ticket?

    /// Keito's Jira panel leaves `external_reference` empty and starts the notes with the issue's key.
    var ticket: Ticket? {
        externalReference ?? (source?.lowercased() == "integration"
            ? Ticket(jiraNotes: notes ?? "", site: normalizedSite(UserDefaults.standard.string(forKey: "jiraSite") ?? "")) : nil)
    }

    /// Saved time. On a running entry that's what it held before this run, which counts from `timerStartedAt`.
    var seconds: Int { durationSeconds ?? Int(((hours ?? 0) * 3600).rounded()) }
}

struct KeitoAssignment: Decodable, Sendable {
    struct Project: Decodable, Sendable { let id: String; let name: String; let code: String? }
    struct Client: Decodable, Sendable { let name: String? }
    struct Task: Decodable, Sendable {
        struct Named: Decodable, Sendable { let id: String; let name: String }
        let task: Named
        /// The task's default; left out for people who can't see the project's finances.
        let billable: Bool?
    }
    let project: Project
    let client: Client?
    let isActive: Bool?
    let canTrackTime: Bool?
    let taskAssignments: [Task]
}

struct KeitoUser: Decodable, Sendable {
    struct Company: Decodable, Sendable {
        let name: String?
        let manualEntryFormat: String?
        let requireManualEntryTimes: Bool?
        let timeBillabilityOverridesEnabled: Bool?
    }
    struct Capabilities: Decodable, Sendable { let canTrackTime: Bool?; let canEditTimeBillability: Bool? }
    let id: String
    let firstName: String?
    let lastName: String?
    let email: String?
    /// Seconds a week.
    let weeklyCapacity: Double?
    let company: Company?
    let capabilities: Capabilities?

    var canSetBillable: Bool {
        company?.timeBillabilityOverridesEnabled != false && capabilities?.canEditTimeBillability != false
    }
    /// The workspace takes start and end times rather than a duration alone.
    var needsTimes: Bool { company?.requireManualEntryTimes == true || company?.manualEntryFormat == "start_end" }
}

extension TWTimer {
    init(_ entry: KeitoEntry) {
        self.init(id: entry.id, description: entry.notes ?? "", running: true, billable: entry.billable ?? false,
                  duration: entry.seconds, lastStartedAt: entry.timerStartedAt.flatMap(APIClient.date),
                  projectId: entry.projectId ?? entry.project?.id, taskId: entry.taskId ?? entry.task?.id,
                  ticket: entry.ticket)
    }
}

extension TimeEntry {
    init(_ entry: KeitoEntry) {
        id = entry.id
        // To the nearest minute: `hours` may carry two decimals, which puts 1:20 at 1:19:48.
        minutes = Int((Double(entry.seconds) / 60).rounded())
        description = entry.notes ?? ""
        let day = entry.spentDate.flatMap {
            try? Date(String($0.prefix(10)), strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        }
        let time = (entry.startedTime ?? "").split(separator: ":").compactMap { Int($0) }
        timeLogged = day.map { time.count >= 2 ? Calendar.current.date(bySettingHour: time[0], minute: time[1], second: 0, of: $0) ?? $0 : $0 }
        timed = time.count >= 2
        billable = entry.billable ?? false
        locked = entry.isLocked == true || entry.isClosed == true || entry.isBilled == true
        projectId = entry.projectId ?? entry.project?.id
        taskId = entry.taskId ?? entry.task?.id
        ticket = entry.ticket
    }
}

private extension Included {
    /// The names entries carry with them.
    init(_ entries: [KeitoEntry]) {
        self.init()
        for entry in entries {
            if let id = entry.projectId ?? entry.project?.id, let name = entry.project?.name { projects[id] = Project(id: id, name: name) }
            if let id = entry.taskId ?? entry.task?.id, let name = entry.task?.name { tasks[id] = TWTask(id: id, name: name) }
        }
    }
}

private extension TWTask {
    init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}
#endif
