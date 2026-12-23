import Foundation

struct APIError: LocalizedError {
    let status: Int
    let detail: String

    var errorDescription: String? {
        switch status {
        case 401: "Teamwork rejected the sign-in (401). Sign in again in Settings."
        case 403: "Teamwork denied access (403).\(reason.map { " \($0)" } ?? "")"
        case 429: "Teamwork is still rate-limiting requests (429). Try again in a minute."
        default: "Teamwork returned \(status). \(reason ?? detail)"
        }
    }

    /// Teamwork's own explanation from a v3 error body (`{"errors":[{"title","detail"}]}`), if there is one.
    var reason: String? {
        struct Body: Decodable {
            struct Item: Decodable { let title: String?; let detail: String? }
            let errors: [Item]?
        }
        guard let item = (try? JSONDecoder().decode(Body.self, from: Data(detail.utf8)))?.errors?.first else { return nil }
        return [item.detail, item.title].compactMap { $0 }.first { !$0.isEmpty }
    }
}

/// The only HTTP layer. v3 for timers, projects and tasks; v1 where v3 has no equivalent (me, star).
actor TeamworkClient {
    let credentials: Credentials
    private let decoder = TeamworkClient.makeDecoder()
    /// Told when requests start (true) and stop (false) waiting out a rate limit, for a status line.
    private let onRateLimit: (@MainActor @Sendable (Bool) -> Void)?
    /// After a 429, no request goes out before this.
    private var resumeAt = Date.distantPast
    private var waiting = 0

    /// Retries of one request after 429s (Teamwork allows about 150 requests a minute).
    static let rateLimitRetries = 3
    /// Ephemeral, so nothing Teamwork returns (timers, time, task and project names) is cached on disk. Also used
    /// for the Launchpad sign-in; a `var` only so the checks can route it through their mock transport.
    nonisolated(unsafe) static var session = URLSession(configuration: .ephemeral)

    init(credentials: Credentials, onRateLimit: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        self.credentials = credentials
        self.onRateLimit = onRateLimit
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: .iso8601) { return date }
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unreadable date \(text)"))
        }
        return decoder
    }

    // MARK: Account

    /// The signed-in person; doubles as a credentials check. `dayLength` is their working day and `hours` their
    /// working hours per weekday (see `WorkloadResponse`), in seconds. `web` is the site's own web address, e.g. a
    /// custom domain that the API host only reaches through a Launchpad redirect.
    func me() async throws -> (id: Int, name: String, dayLength: TimeInterval?, hours: [Int: TimeInterval]?, web: URL?) {
        let me = try await get(MeResponse.self, "projects/api/v3/me.json").person
        // Side by side: launch waits for both before it shows a timer.
        let today = Date.now.formatted(.iso8601.year().month().day())
        async let workload = get(WorkloadResponse.self, "projects/api/v3/workload.json", [
            .init(name: "userIds", value: String(me.id)), .init(name: "startDate", value: today), .init(name: "endDate", value: today),
            .init(name: "include", value: "users.workingHours,users.workingHours.workingHoursEntry"),
        ])
        async let account = get(AccountResponse.self, "account.json")
        // Optional: without working hours (or access to them) the target falls back to lengthOfDay.
        let hours = try? await workload.hours
        // Optional too: without it, links open on the API host.
        let web = try? await account.account.URL
        return (me.id, "\(me.firstName) \(me.lastName)".trimmingCharacters(in: .whitespaces),
                me.lengthOfDay.flatMap { $0 > 0 ? $0 * 3600 : nil }, hours, web.flatMap(normalizedSite))
    }

    // MARK: Timers

    func timers() async throws -> TimersResponse {
        try await getPages(TimersResponse.self, "projects/api/v3/me/timers.json",
                      [.init(name: "include", value: "projects,tasks"), .init(name: "pageSize", value: "50")])
    }

    /// Teamwork's new timer, from its answer (`{"timer": …}`); nil if that can't be read, since the timer started all
    /// the same and the next refresh shows it.
    func startTimer(_ item: WorkItem) async throws -> TWTimer? {
        var timer: [String: Any] = [
            "projectId": item.projectId, "description": item.description, "isBillable": item.billable,
            "isRunning": true, "stopRunningTimers": true,
        ]
        if let taskId = item.taskId { timer["taskId"] = taskId }
        let answer = try await send("POST", "projects/api/v3/me/timers.json", body: ["timer": timer])
        return try? decoder.decode(TimerResponse.self, from: answer).timer
    }

    func pause(_ id: Int) async throws { try await send("PUT", "projects/api/v3/me/timers/\(id)/pause.json") }
    func resume(_ id: Int) async throws { try await send("PUT", "projects/api/v3/me/timers/\(id)/resume.json") }
    /// Turns the timer into a time entry and deletes it.
    func complete(_ id: Int) async throws { try await send("PUT", "projects/api/v3/me/timers/\(id)/complete.json") }
    func delete(_ id: Int) async throws {
        do { try await send("DELETE", "projects/api/v3/me/timers/\(id).json") }
        catch let error as APIError where error.status == 404 { return }
    }

    /// Sends the whole timer (not just the changed fields) in case the edit endpoint replaces rather than merges.
    /// `target` moves the timer to another project/task; its tracked time stays unless `seconds` sets it
    /// (Teamwork replaces the timer's runs with one that long). Like Teamwork's web app, a running timer is paused
    /// before its time is set; it's then resumed, so it carries on from there.
    func update(_ timer: TWTimer, target: WorkItem? = nil, description: String, billable: Bool,
                seconds: TimeInterval? = nil) async throws {
        let paused = timer.running && seconds != nil
        if paused { try await pause(timer.id) }
        var body: [String: Any] = ["description": description, "isBillable": billable, "isRunning": timer.running && !paused]
        if let seconds { body["seconds"] = Int(seconds) }
        if let projectId = target?.projectId ?? timer.projectId { body["projectId"] = projectId }
        if let target {
            body["taskId"] = target.taskId.map { $0 as Any } ?? NSNull() // project-only clears the task
        } else if let taskId = timer.taskId {
            body["taskId"] = taskId
        }
        do { try await send("PUT", "projects/api/v3/me/timers/\(timer.id).json", body: ["timer": body]) }
        catch { if paused { try? await resume(timer.id) }; throw error }
        // ponytail: the time is set by now, so a failed resume leaves it paused (as the web app does) rather than
        // failing the edit.
        if paused { try? await resume(timer.id) }
    }

    // MARK: Time entries

    /// Logs time directly (used when the duration was edited or idle time removed). Minutes are truncated.
    func logTime(projectId: Int, taskId: Int?, seconds: TimeInterval, start: Date,
                 description: String, billable: Bool, markTaskComplete: Bool) async throws {
        let path = taskId.map { "projects/api/v3/tasks/\($0)/time.json" } ?? "projects/api/v3/projects/\(projectId)/time.json"
        try await send("POST", path, body: [
            "timelog": Self.timelog(seconds: seconds, start: start, description: description, billable: billable),
            "timelogOptions": ["markTaskComplete": markTaskComplete],
        ])
    }

    /// Edits a logged entry (PATCH merges the given fields); `target` moves it to another project/task.
    func updateEntry(_ id: Int, seconds: TimeInterval, start: Date, description: String, billable: Bool,
                     target: WorkItem? = nil) async throws {
        var timelog = Self.timelog(seconds: seconds, start: start, description: description, billable: billable)
        if let target {
            timelog["projectId"] = target.projectId
            timelog["taskId"] = target.taskId.map { $0 as Any } ?? NSNull() // project-only clears the task
        }
        try await send("PATCH", "projects/api/v3/time/\(id).json", body: ["timelog": timelog])
    }

    func deleteEntry(_ id: Int) async throws { try await send("DELETE", "projects/api/v3/time/\(id).json") }

    /// Timelog body: start as UTC date + time with `isUtc`, duration as whole hours + minutes.
    private static func timelog(seconds: TimeInterval, start: Date, description: String, billable: Bool) -> [String: Any] {
        let minutes = Int(seconds) / 60
        return [
            "date": start.formatted(.iso8601.year().month().day()),
            "time": start.formatted(.iso8601.time(includingFractionalSeconds: false).timeSeparator(.colon)),
            "isUtc": true, "hasStartTime": true,
            "hours": minutes / 60, "minutes": minutes % 60,
            "description": description, "isBillable": billable,
        ]
    }

    /// A single task as a startable item (for pasted or dropped task links).
    func task(_ id: Int) async throws -> WorkItem? {
        let page = try await get(TaskResponse.self, "projects/api/v3/tasks/\(id).json",
                                 [.init(name: "include", value: "projects,tasklists")])
        let listProject = page.task.tasklistId.flatMap { page.included.tasklists[String($0)]?.projectId }
        guard let projectId = page.task.projectId ?? listProject else { return nil }
        return WorkItem(projectId: projectId, projectName: page.included.projects[String(projectId)]?.name ?? "Project \(projectId)",
                        taskId: page.task.id, taskName: page.task.name)
    }

    /// The user's entries between two local calendar days, inclusive.
    func timeEntries(userId: Int, from: Date, to: Date) async throws -> TimeEntriesResponse {
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        return try await getPages(TimeEntriesResponse.self, "projects/api/v3/time.json", [
            .init(name: "startDate", value: from.formatted(day)), .init(name: "endDate", value: to.formatted(day)),
            .init(name: "assignedToUserIds", value: String(userId)), .init(name: "include", value: "projects,tasks"),
            .init(name: "orderBy", value: "date"), .init(name: "orderMode", value: "desc"),
            .init(name: "pageSize", value: "250"),
        ])
    }

    enum TaskFilter: String, CaseIterable, Identifiable, Sendable {
        case today, overdue, upcoming, anytime
        var id: Self { self }
    }

    func myTasks(userId: Int, filter: TaskFilter) async throws -> [AssignedTask] {
        try await tasks([
            .init(name: "responsiblePartyIds", value: String(userId)), .init(name: "taskFilter", value: filter.rawValue),
            .init(name: "orderBy", value: "duedate"),
        ], projectId: nil, projectName: nil).map { AssignedTask(item: $0.item, list: $0.task.tasklistName, due: $0.task.dueDate) }
    }

    // MARK: Projects & tasks

    func starredProjects() async throws -> [Project] {
        try await getPages(ProjectsResponse.self, "projects/api/v3/projects.json", [
            .init(name: "onlyStarredProjects", value: "true"), .init(name: "orderBy", value: "name"),
            .init(name: "pageSize", value: "100"),
        ]).projects
    }

    func projects(matching query: String) async throws -> [Project] {
        try await get(ProjectsResponse.self, "projects/api/v3/projects.json", [
            .init(name: "searchTerm", value: query), .init(name: "orderBy", value: "name"),
            .init(name: "pageSize", value: "10"),
        ]).projects
    }

    /// Tasks as startable work items; `projectId` scopes the search to one project.
    func tasks(matching query: String, projectId: Int?, projectName: String?) async throws -> [WorkItem] {
        var items: [URLQueryItem] = []
        if !query.isEmpty { items.append(.init(name: "searchTerm", value: query)) }
        if let projectId { items.append(.init(name: "projectIds", value: String(projectId))) }
        // Search-as-you-type across every project takes the first page only, like project search: walking all
        // pages could mean dozens of requests per pause in typing. A project's own list stays complete.
        return try await tasks(items, projectId: projectId, projectName: projectName, allPages: projectId != nil || query.isEmpty).map(\.item)
    }

    private func tasks(_ filters: [URLQueryItem], projectId: Int?, projectName: String?,
                       allPages: Bool = true) async throws -> [(task: TWTask, item: WorkItem)] {
        // Pages load one after another, so a whole list asks for 500 at a time, the most Teamwork gives on most v3
        // lists (were it to give fewer here, `hasMore` still walks the rest). One page of a search stays at 50.
        let items = filters + [.init(name: "include", value: "projects,tasklists"),
                               .init(name: "pageSize", value: allPages ? "500" : "50")]
        let page = allPages ? try await getPages(TasksResponse.self, "projects/api/v3/tasks.json", items)
                            : try await get(TasksResponse.self, "projects/api/v3/tasks.json", items)
        return page.tasks.compactMap { task in
            let listProject = task.tasklistId.flatMap { page.included.tasklists[String($0)]?.projectId }
            guard let pid = task.projectId ?? listProject ?? projectId else { return nil }
            let name = page.included.projects[String(pid)]?.name ?? projectName ?? "Project \(pid)"
            return (task, WorkItem(projectId: pid, projectName: name, taskId: task.id, taskName: task.name))
        }
    }

    func setStarred(_ projectId: Int, _ starred: Bool) async throws {
        try await send("PUT", "projects/\(projectId)/\(starred ? "star" : "unstar").json")
    }

    // MARK: Transport

    private func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = []) async throws -> T {
        try decoder.decode(T.self, from: try await send("GET", path, query: query))
    }

    private func getPages<T: PaginatedResponse>(_ type: T.Type, _ path: String, _ query: [URLQueryItem]) async throws -> T {
        var result = try await get(type, path, query + [.init(name: "page", value: "1")])
        var more = result.meta?.page.hasMore ?? false
        var page = 1
        while more {
            page += 1
            let next = try await get(type, path, query + [.init(name: "page", value: String(page))])
            guard next.itemCount > 0 else { break } // hasMore can be set when the previous page was exactly full
            let count = result.itemCount
            result.append(next)
            more = next.meta?.page.hasMore ?? false
            guard !more || result.itemCount > count else { throw SignInError("Teamwork repeated a page before the list was complete.") }
        }
        return result
    }

    @discardableResult
    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> Data {
        try Task.checkCancellation()
        var components = URLComponents(url: credentials.site.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query
            // URLComponents leaves "+" alone, which servers read as a space ("C++" → "C  ").
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        // Never answered from the session's memory cache: a poll must see time changed on the web.
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue(credentials.authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var retries = 0
        while true {
            try await waitOutRateLimit()
            let (data, response) = try await Self.session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            // A 429 is refused before Teamwork processes the request, so even a time entry's POST is safe to send
            // again. Every request waits, so paging through a large list doesn't keep hitting the limit.
            if status == 429, retries < Self.rateLimitRetries {
                retries += 1
                resumeAt = max(resumeAt, .now.addingTimeInterval(Self.retryDelay(http?.value(forHTTPHeaderField: "Retry-After"))))
                continue
            }
            guard (200..<300).contains(status) else {
                throw APIError(status: status, detail: String(decoding: data.prefix(300), as: UTF8.self))
            }
            return data
        }
    }

    private func waitOutRateLimit() async throws {
        guard resumeAt > .now else { return }
        waiting += 1
        if waiting == 1 { await onRateLimit?(true) }
        var failure: (any Error)?
        while failure == nil, case let delay = resumeAt.timeIntervalSinceNow, delay > 0 {
            do { try await Task.sleep(for: .seconds(delay)) } catch { failure = error }
        }
        waiting -= 1
        if waiting == 0 { await onRateLimit?(false) }
        if let failure { throw failure }
    }

    /// Seconds to wait after a 429: `Retry-After` (capped at 5 minutes), else Teamwork's documented 60.
    // ponytail: delay-seconds only; an HTTP-date Retry-After gets the 60 s default.
    static func retryDelay(_ retryAfter: String?) -> TimeInterval {
        guard let seconds = retryAfter.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), seconds >= 0 else { return 60 }
        return TimeInterval(min(seconds, 300))
    }
}

// MARK: Responses

struct ResponseMeta: Decodable, Sendable {
    struct Page: Decodable, Sendable { let hasMore: Bool }
    let page: Page
}

private protocol PaginatedResponse: Decodable {
    var meta: ResponseMeta? { get }
    var itemCount: Int { get }
    mutating func append(_ page: Self)
}

private extension Array where Element: Identifiable {
    mutating func appendNew(_ items: [Element]) {
        var seen = Set(map(\.id))
        append(contentsOf: items.filter { seen.insert($0.id).inserted })
    }
}

struct TimersResponse: Decodable, Sendable, PaginatedResponse {
    var timers: [TWTimer]
    var included: Included
    var meta: ResponseMeta?
    var itemCount: Int { timers.count }
    mutating func append(_ page: Self) { timers.appendNew(page.timers); included.merge(page.included); meta = page.meta }

    private enum CodingKeys: String, CodingKey { case timers, included, meta }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timers = try c.decode([TWTimer].self, forKey: .timers)
        meta = try c.decodeIfPresent(ResponseMeta.self, forKey: .meta)
        included = (try? c.decode(Included.self, forKey: .included)) ?? Included()
    }
}

/// A started timer (`POST me/timers.json`); its `included` isn't needed.
struct TimerResponse: Decodable, Sendable { let timer: TWTimer }

struct ProjectsResponse: Decodable, Sendable, PaginatedResponse {
    var projects: [Project]
    var meta: ResponseMeta?
    var itemCount: Int { projects.count }
    mutating func append(_ page: Self) { projects.appendNew(page.projects); meta = page.meta }
}

struct TasksResponse: Decodable, Sendable, PaginatedResponse {
    var tasks: [TWTask]
    var included: Included
    var meta: ResponseMeta?
    var itemCount: Int { tasks.count }
    mutating func append(_ page: Self) { tasks.appendNew(page.tasks); included.merge(page.included); meta = page.meta }

    private enum CodingKeys: String, CodingKey { case tasks, included, meta }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasks = try c.decode([TWTask].self, forKey: .tasks)
        meta = try c.decodeIfPresent(ResponseMeta.self, forKey: .meta)
        included = (try? c.decode(Included.self, forKey: .included)) ?? Included()
    }
}

struct TimeEntriesResponse: Decodable, Sendable, PaginatedResponse {
    var timelogs: [TimeEntry]
    var included: Included
    var meta: ResponseMeta?
    var itemCount: Int { timelogs.count }
    mutating func append(_ page: Self) { timelogs.appendNew(page.timelogs); included.merge(page.included); meta = page.meta }

    private enum CodingKeys: String, CodingKey { case timelogs, included, meta }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timelogs = try c.decode([TimeEntry].self, forKey: .timelogs)
        meta = try c.decodeIfPresent(ResponseMeta.self, forKey: .meta)
        included = (try? c.decode(Included.self, forKey: .included)) ?? Included()
    }
}

struct TaskResponse: Decodable, Sendable {
    let task: TWTask
    let included: Included

    private enum CodingKeys: String, CodingKey { case task, included }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        task = try c.decode(TWTask.self, forKey: .task)
        included = (try? c.decode(Included.self, forKey: .included)) ?? Included()
    }
}

struct MeResponse: Decodable, Sendable {
    struct Person: Decodable, Sendable {
        let id: Int
        let firstName: String
        let lastName: String
        /// Working day in hours (e.g. 8).
        var lengthOfDay: Double?
    }
    let person: Person
}

/// v1 `account.json`: only the site's web address.
struct AccountResponse: Decodable, Sendable {
    struct Account: Decodable, Sendable { let URL: String }
    let account: Account
}

/// Only the working hours (Edit My Details › Working Hours) of a workload; v3 has no other way to read them.
struct WorkloadResponse: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let weekday: String
        let taskHours: Double?
    }
    struct Included: Decodable, Sendable { var workingHourEntries: [String: Entry]? }
    let included: Included

    /// Seconds per `Calendar` weekday (1 = Sunday); nil if none are set.
    var hours: [Int: TimeInterval]? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let hours = Dictionary((included.workingHourEntries ?? [:]).values.compactMap { entry in
            names.firstIndex(of: entry.weekday).map { ($0 + 1, (entry.taskHours ?? 0) * 3600) }
        }, uniquingKeysWith: max)
        return hours.isEmpty ? nil : hours
    }
}
