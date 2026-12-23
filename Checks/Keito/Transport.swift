// A small Keito that follows its API docs (https://keito.ai/openapi-v2.yaml) as far as the app uses them.
import Foundation

struct Row {
    var id: String, project = "p1", task = "t1", day: String, seconds = 0, notes: String?
    var startedAt: Date?, clock: (String, String)?, billable = true, locked = false
    var reference: [String: String]?, source = "api"
}
final class Keito: @unchecked Sendable {
    let lock = NSLock()
    var rows: [Row] = []
    var calls: [(line: String, query: [String: String], body: [String: Any], headers: [String: String])] = []
    var next = 1
    /// Refuses the next request whose path ends in this.
    var refuse: String?
    var format = "duration", company = true, tracks = true, setsBillable = true, perPage = 100

    static func day(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }
    static func iso(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    private func json(_ row: Row) -> [String: Any] {
        ["id": row.id, "project_id": row.project, "task_id": row.task, "project": ["id": row.project, "name": "Project \(row.project)"],
         "task": ["id": row.task, "name": "Task \(row.task)"], "spent_date": row.day, "hours": Double(row.seconds) / 3600,
         "duration_seconds": row.seconds, "notes": row.notes ?? NSNull(), "is_running": row.startedAt != nil,
         "timer_started_at": row.startedAt.map(Self.iso) ?? NSNull(), "started_time": row.clock?.0 ?? NSNull(),
         "ended_time": row.clock?.1 ?? NSNull(), "billable": row.billable, "is_locked": row.locked, "external_reference": row.reference ?? NSNull(), "source": row.source]
    }
    private func stop(_ index: Int, at end: Date = .now) {
        guard let start = rows[index].startedAt else { return }
        rows[index].seconds += Int(end.timeIntervalSince(start).rounded())
        rows[index].startedAt = nil
        rows[index].clock = (clock(start), clock(end))
    }
    private func clock(_ date: Date) -> String {
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour!, time.minute!)
    }

    func answer(_ request: URLRequest) -> (Int, Any) {
        lock.withLock {
            let url = request.url!, verb = request.httpMethod ?? "GET"
            let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            let body = Self.body(request)
            calls.append(("\(verb) \(url.host!)\(url.path)", query, body, request.allHTTPHeaderFields ?? [:]))
            let parts = url.path.split(separator: "/").map(String.init) // api, v2, …
            if let refuse, url.path.hasSuffix(refuse) { self.refuse = nil; return (403, ["error": "forbidden", "message": "Not allowed here."]) }
            if url.path == "/api/v2/users/me" {
                var user: [String: Any] = ["id": "me", "first_name": "Test", "last_name": "User", "email": "x@example.com", "weekly_capacity": 135_000,
                                           "capabilities": ["can_track_time": tracks, "can_edit_time_billability": setsBillable]]
                if company { user["company"] = ["id": "c1", "name": "Acme", "manual_entry_format": format, "require_manual_entry_times": false,
                                                "time_billability_overrides_enabled": true] }
                return (200, user)
            }
            if parts.last == "project_assignments" {
                let tasks = { (ids: [String]) in ids.map { ["id": "a\($0)", "task": ["id": $0, "name": "Task \($0)"], "is_active": true, "billable": true] as [String: Any] } }
                let all: [[String: Any]] = [
                    ["project": ["id": "p2", "name": "Project p2", "code": "ZED"], "client": NSNull(), "is_active": true, "can_track_time": true, "task_assignments": tasks(["t3"])],
                    ["project": ["id": "p1", "name": "Project p1", "code": NSNull()], "client": ["id": "k", "name": "Globex"], "is_active": true, "can_track_time": true, "task_assignments": tasks(["t1", "t2"])],
                    ["project": ["id": "p9", "name": "Old"], "client": NSNull(), "is_active": false, "can_track_time": true, "task_assignments": tasks(["t9"])],
                ]
                let page = Int(query["page"]!)!
                return (200, ["project_assignments": [all[page - 1]], "total_pages": all.count])
            }
            guard parts.count > 2, parts[2] == "time_entries" else { return (404, ["message": "No such page"]) }
            if parts.count == 3, verb == "GET" {
                let found = rows.filter { row in
                    (query["is_running"] == nil || row.startedAt != nil) && (query["from"] ?? "") <= row.day && row.day <= (query["to"] ?? "9")
                }
                let page = Int(query["page"]!)!, slice = found.dropFirst((page - 1) * perPage).prefix(perPage)
                return (200, ["time_entries": slice.map(json), "total_pages": max(1, (found.count + perPage - 1) / perPage)])
            }
            let running = rows.firstIndex { $0.startedAt != nil }
            if parts.count == 3 { // POST
                var row = Row(id: "e\(next)", project: body["project_id"] as! String, task: body["task_id"] as! String,
                              day: body["spent_date"] as! String, notes: body["notes"] as? String, reference: body["external_reference"] as? [String: String])
                next += 1
                if body["is_running"] as? Bool == true {
                    if let running { guard body["replace_running"] as? Bool == true else { return (409, ["error": "running_timer_conflict"]) }; stop(running) }
                    row.startedAt = .now
                    row.day = Self.day(.now)
                } else {
                    row.seconds = Int(((body["hours"] as! Double) * 3600).rounded())
                    if let start = body["started_time"] as? String { row.clock = (start, body["ended_time"] as! String) }
                }
                rows.append(row)
                return (200, json(row))
            }
            guard let index = rows.firstIndex(where: { $0.id == parts[3] }) else { return (404, ["message": "Time entry not found"]) }
            switch (verb, parts.count > 4 ? parts[4] : "") {
            case ("GET", _): return (200, json(rows[index]))
            case (_, "stop"): stop(index)
            case (_, "restart"):
                if let running { guard body["replace_running"] as? Bool == true else { return (409, ["error": "running_timer_conflict"]) }; stop(running) }
                rows[index].startedAt = .now
            case (_, "adjust_running_timer"):
                guard body["expected_timer_started_at"] as? String == rows[index].startedAt.map(Self.iso),
                      let away = (body["inactive_started_at"] as? String).flatMap(APIClient.date) else { return (409, ["message": "The timer changed."]) }
                stop(index, at: away)
                var next: Any = NSNull()
                if let back = (body["resumed_at"] as? String).flatMap(APIClient.date) {
                    var row = rows[index]
                    (row.id, row.seconds, row.startedAt, row.clock, row.reference) = ("e\(self.next)", 0, back, nil, nil)
                    self.next += 1
                    rows.append(row)
                    next = json(row)
                }
                return (200, ["time_entry": json(rows[index]), "running_time_entry": next])
            case ("DELETE", _):
                let discards = request.value(forHTTPHeaderField: "X-Keito-Time-Entry-Delete-Intent") == "discard-running"
                guard discards == (rows[index].startedAt != nil) else { return (409, ["message": "The timer changed."]) }
                if discards, rows[index].seconds > 0 { (rows[index].startedAt, rows[index].clock) = (nil, nil) } else { rows.remove(at: index) }
                return (204, [:])
            default: // PATCH
                if let hours = body["hours"] as? Double {
                    guard rows[index].startedAt == nil else { return (400, ["message": "Stop the timer first."]) }
                    rows[index].seconds = Int((hours * 3600).rounded())
                }
                if let reference = body["external_reference"] { rows[index].reference = reference as? [String: String] }
                if let notes = body["notes"] { rows[index].notes = notes as? String }
                if let project = body["project_id"] as? String { rows[index].project = project }
                if let task = body["task_id"] as? String { rows[index].task = task }
                if let day = body["spent_date"] as? String { rows[index].day = day }
                if let start = body["started_time"] as? String { rows[index].clock = (start, body["ended_time"] as! String) }
            }
            return (200, json(rows[index]))
        }
    }

    /// URLSession hands protocols the body as a stream.
    private static func body(_ request: URLRequest) -> [String: Any] {
        guard let stream = request.httpBodyStream else { return [:] }
        stream.open()
        defer { stream.close() }
        return (try? JSONSerialization.jsonObject(with: stream) as? [String: Any]) ?? [:]
    }
}
final class MockProtocol: URLProtocol, @unchecked Sendable {
    static let server = Keito()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.server.answer(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: status == 204 ? Data() : try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
