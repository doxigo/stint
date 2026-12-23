// Stint for Keito's store and client against a mocked Keito that follows its API docs: an entry is a timer while it
// runs, stopping saves it, restarting continues the same row. Built with -DKEITO (see check.sh).
import Foundation

var failed = 0
@MainActor func check(_ ok: Bool, _ name: String) { if !ok { print("FAIL", name); failed += 1 } }
let configuration = URLSessionConfiguration.ephemeral
configuration.protocolClasses = [MockProtocol.self]
APIClient.session = URLSession(configuration: configuration)
let server = MockProtocol.server
let suite = "StintKeitoChecks.\(UUID())"
let defaults = UserDefaults(suiteName: suite)!
let directory = URL.temporaryDirectory.appending(path: suite)
defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
let store = Store(defaults: defaults, logDirectory: directory, polls: false)
let today = Calendar.current.startOfDay(for: .now), todayName = Keito.day(.now)

/// What the last request matching `line` sent.
@MainActor func sent(_ line: String) -> [String: Any]? { server.lock.withLock { server.calls.last { $0.line.hasSuffix(line) }?.body } }
@MainActor func change<T>(_ work: (Keito) -> T) -> T { server.lock.withLock { work(server) } }
@MainActor func saved() -> [TimeEntry] { store.weeks.values.flatMap { $0 } }
/// Shifts the running row's start back, as if it had run that long.
@MainActor func run(for seconds: TimeInterval) async {
    change { server in
        let index = server.rows.firstIndex { $0.startedAt != nil }!
        server.rows[index].startedAt = .now.addingTimeInterval(-seconds)
    }
    await store.refresh()
}
/// Today's saved and running time together, what the popover's header adds up.
@MainActor func total() -> Int {
    let interval = Calendar.current.dateInterval(of: .day, for: .now)!
    return saved().filter { $0.timeLogged.map(interval.holds) ?? false }.reduce(0) { $0 + $1.minutes } + Int(store.tracked(in: interval, at: .now) / 60)
}

// Sign-in
for (company, tracks) in [(false, true), (true, false)] {
    change { $0.company = company; $0.tracks = tracks }
    do { try await store.signIn(company: "c1", key: "placeholder"); check(false, "a read-only key is refused") }
    catch { check("\(error.localizedDescription)".contains("can't track time") && !store.isSignedIn, "a read-only key is refused with the reason") }
}
change { $0.company = true; $0.tracks = true }
try await store.signIn(company: " c1 ", key: "placeholder\n")
await store.refresh()
check(store.accountName == "Test User" && store.workspace == "Acme" && store.target(in: Calendar.current.dateInterval(of: .weekOfYear, for: .now)!) == 135_000,
      "the account, its workspace and its weekly capacity load")
check(change { $0.calls.allSatisfy { $0.line.contains(" app.keito.ai/api/v2/") && $0.headers["Keito-Account-Id"] == "c1" && $0.headers["Authorization"] == "Bearer placeholder" } },
      "every request goes to Keito with the key and the Company ID")

// Projects and search
await store.loadStarred()
check(store.starred.map(\.id) == ["p1", "p2"], "active projects from every page, by name")
let byClient = await store.search("globex", in: nil), byCode = await store.search("zed", in: nil)
check(byClient.map(\.taskId) == ["t1", "t2"] && byCode.map(\.taskId) == ["t3"], "search finds tasks by client and project code")
let work = byClient[0], other = byCode[0]

// Start, switch, stop
await store.loadWeek(containing: .now)
await store.start(work)
let started = sent("POST app.keito.ai/api/v2/time_entries")
check(started?["is_running"] as? Bool == true && started?["replace_running"] as? Bool == true && started?["hours"] == nil && started?["billable"] == nil,
      "a timer starts live and leaves billable to the task's default")
check(store.timers.map(\.id) == ["e1"] && store.runningTimer?.billable == true, "and shows as Keito has it")
await run(for: 1800)
await store.start(other)
await store.loadWeek(containing: .now) // as the popover does: the running entry must not come back as a saved one
check(store.timers.map(\.id) == ["e2"] && saved().map(\.id) == ["e1"] && saved().first?.minutes == 30 && total() == 30,
      "starting another saves the first as an entry, its time counted once")
await run(for: 600)
await store.toggle(store.runningTimer!)
check(store.timers.isEmpty && Set(saved().map(\.id)) == ["e1", "e2"] && total() == 40, "stopping saves the time")
check(store.toast.map { "\($0)".contains("Logged 0:10") } == true, "and says how much")

// Carry on with today's entry
let first = saved().first { $0.id == "e1" }!
check(store.canResume(first), "today's entry can carry on")
await store.resume(first)
check(store.timers.map(\.id) == ["e1"] && saved().map(\.id) == ["e2"] && total() == 40 && change { $0.rows.count } == 2,
      "it's the same entry, with the time it held, counted once")
await store.pauseOrResume()
await store.pauseOrResume()
check(store.timers.map(\.id) == ["e1"] && change { $0.rows.count } == 2, "the shortcut stops and carries on with one entry")
await store.start(work)
check(change { $0.rows.count } == 2, "starting the running task again changes nothing")
await store.toggle(store.runningTimer!)
change { $0.refuse = "/restart" }
await store.resume(saved().first { $0.id == "e1" }!)
check(store.timers.isEmpty && Set(saved().map(\.id)) == ["e1", "e2"] && total() == 40 && store.errorMessage?.contains("Not allowed here.") == true,
      "a refused resume puts the entry back and says why")
store.errorMessage = nil
change { $0.rows[0].startedAt = .now }
await store.refresh()
check(store.timers.map(\.id) == ["e1"] && saved().map(\.id) == ["e2"] && total() == 40, "an entry resumed on the web isn't counted twice")

// Edit, discard, idle
check(await store.edit(store.runningTimer!, target: nil, description: "notes", billable: true, seconds: 5400)
      && abs(store.elapsed(store.runningTimer!) - 5400) < 5 && store.runningTimer?.description == "notes" && store.errorMessage == nil,
      "a running timer takes a new time and notes and keeps running")
check(await store.edit(store.runningTimer!, target: other, description: "notes", billable: true) && store.runningTimer?.taskId == "t3"
      && sent("PATCH app.keito.ai/api/v2/time_entries/e1")?.keys.sorted() == ["project_id", "task_id"], "moving it sends the task alone")
await run(for: 1200)
await store.discard(store.runningTimer!)
check(store.timers.isEmpty && saved().first { $0.id == "e1" }?.minutes == 90, "discarding keeps the time the entry held before")
check(saved().first { $0.id == "e1" }?.timed == false, "an entry without clock times says so")
await store.start(work)
await run(for: 3600)
let idle = store.runningTimer!, left = Date.now.addingTimeInterval(-1200)
await store.removeIdle(from: left, to: .now, timer: idle, session: store.sessionID, stop: false)
let adjusted = change { $0.calls.last { $0.line.hasSuffix("adjust_running_timer") }! }
check((8...255).contains(adjusted.headers["Idempotency-Key"]?.count ?? 0) && store.errorMessage == nil
      && saved().first { $0.id == idle.id }?.minutes == 40 && store.runningTimer.map { $0.id != idle.id && store.elapsed($0) < 5 } == true,
      "idle time comes off: the entry ends when you left and a new one runs from your return")
await run(for: 900)
await store.removeIdle(from: .now.addingTimeInterval(-300), to: .now, timer: store.runningTimer!, session: store.sessionID, stop: true)
check(store.timers.isEmpty && saved().contains { $0.minutes == 10 }, "or the timer stops when you left")

// Entries
let entry = saved().first { $0.id == idle.id }!
check(await store.updateEntry(entry, seconds: TimeInterval(entry.minutes * 60), start: entry.timeLogged!, description: "typed", billable: entry.billable)
      && sent("PATCH app.keito.ai/api/v2/time_entries/\(entry.id)")?.keys.sorted() == ["notes"], "new notes leave an entry's time alone")
let noon = Calendar.current.date(bySettingHour: 12, minute: 5, second: 0, of: .now)!
_ = await store.updateEntry(entry, seconds: 4500, start: noon, description: entry.description, billable: entry.billable)
let resized = sent("PATCH app.keito.ai/api/v2/time_entries/\(entry.id)")
check(resized?["hours"] as? Double == 1.25 && resized?["started_time"] as? String == "12:05" && resized?["ended_time"] as? String == "13:20"
      && resized?["spent_date"] == nil, "a new start and length are sent together")
let past = Calendar.current.date(byAdding: .day, value: -3, to: today)!
check(await store.log(work, seconds: 1200, on: past, description: "", billable: false, markTaskComplete: false), "past time logs")
let logged = sent("POST app.keito.ai/api/v2/time_entries")
check(logged?["spent_date"] as? String == Keito.day(past) && logged?["started_time"] == nil && logged?["billable"] as? Bool == false,
      "on its day, as a duration where the workspace keeps durations")
try await store.client!.logTime(projectId: "p1", taskId: "t1", seconds: 60, start: past, description: "", billable: true, markTaskComplete: false)
check(sent("POST app.keito.ai/api/v2/time_entries")?["spent_date"] as? String == Keito.day(past), "a day's first minute is on that day, not UTC's")
await store.loadWeek(containing: past)
check(saved().first { $0.minutes == 20 }.map { Calendar.current.isDate($0.timeLogged!, inSameDayAs: past) && !store.canResume($0) } == true,
      "it reads back on the same day, and an older day's entry doesn't carry on")
change { $0.rows[1].locked = true; $0.perPage = 1 }
await store.loadWeek(containing: .now)
check(saved().first { $0.id == "e2" }.map { $0.locked && !store.canResume($0) } == true, "an approved entry is locked")
check(change { server in server.calls.filter { $0.line.hasSuffix("GET app.keito.ai/api/v2/time_entries") }.allSatisfy { $0.query["user_id"] == "me" } },
      "lists always ask for your own time")
let last = saved().first { $0.minutes == 10 }!
await store.deleteEntry(last)
check(store.errorMessage == nil && change { server in !server.rows.contains { $0.id == last.id } }, "an entry is deleted")

// Tickets: started in Jira, on a task they all share. As a real workspace has them (2026-12-23): Keito's Jira panel
// leaves the documented external_reference empty and starts the notes with the key.
UserDefaults.standard.register(defaults: ["jiraSite": "acme.atlassian.net"])
let jira = { (key: String) in ["id": key, "service": "acme.atlassian.net", "service_name": "Jira", "permalink": "https://acme.atlassian.net/browse/\(key)"] }
change { server in
    server.perPage = 100
    server.rows = [Row(id: "j1", day: todayName, seconds: 600, notes: "ABC-1 Fix the import", clock: ("08:00", "08:10"), source: "integration"),
                   Row(id: "j2", day: todayName, notes: "ABC-2 Add search", startedAt: .now, source: "integration"),
                   Row(id: "j3", day: todayName, seconds: 60, notes: "UTF-8 fixes")]
}
await store.refresh()
await store.loadWeek(containing: .now)
let ticketed = store.runningTimer!, item2 = store.workItem(for: ticketed)!, item1 = store.workItem(for: saved().first { $0.id == "j1" }!)!
check(store.title(of: ticketed) == "ABC-2 Add search" && store.subtitle(of: ticketed) == "Project p1 · Task t1" && item2.title == "ABC-2 Add search",
      "a timer shows its ticket, then the project and task")
let link = store.webURL(projectId: ticketed.projectId, taskId: ticketed.taskId, ticket: ticketed.ticket)
check(link?.absoluteString == "https://acme.atlassian.net/browse/ABC-2" && link.map(Product.openTitle) == "Open in Jira", "and opens it in Jira")
check(saved().contains { $0.id == "j3" && $0.ticket == nil }, "notes typed elsewhere that look like a key aren't a ticket")
// The quiet look's words, its day's total and what its play button carries on with
check(item2.name == WorkName(title: "Add search", place: ["ABC-2", "Project p1"])
      && store.workItem(for: saved().first { $0.id == "j3" }!)!.name == WorkName(title: "UTF-8 fixes", place: ["Project p1", "Task t1"])
      && work.name == WorkName(title: work.taskName!, place: [work.projectName]), "a ticket's summary leads, else the notes, else the task")
check(item1.ticket?.heading(notes: "ABC-12 again") == "ABC-12 again" && item1.ticket?.title(notes: "ABC-12 again") == "ABC-1 ABC-12 again" && item1.ticket?.heading(notes: "ABC-1: Import") == "Import"
      && item1.ticket?.heading(notes: "See ABC-1") == "See ABC-1" && item1.ticket?.heading(notes: "") == "ABC-1", "only the ticket's own key is left out")
let moment = Date.now, thisDay = Calendar.current.dateInterval(of: .day, for: moment)!, before = Calendar.current.dateInterval(of: .day, for: thisDay.start - 1)!
check(store.timers.count == 1 && store.tracked(in: thisDay, at: moment) == store.elapsed(store.timers[0], at: moment) && store.tracked(in: before, at: moment) == 0,
      "what's running adds to today's total and bar, and to no other day's")
await store.pauseOrResume()
await store.loadWeek(containing: .now)
check(store.timers.isEmpty && store.upNext?.item.ticket?.id == "ABC-2", "stopped, the last work is up next")
await store.pauseOrResume()
check(store.runningTimer?.id == "j2", "and carries on with its entry of today")
check(!(await store.edit(ticketed, target: item1, description: item1.description, billable: true)) && store.errorMessage?.contains("linked to ABC-2") == true,
      "time Keito holds for one Jira issue isn't renamed to another")
store.errorMessage = nil
check(store.timer(for: item1) == nil && store.timer(for: work) == nil && store.timer(for: item2)?.id == "j2", "another ticket on the same task isn't the one running")
store.togglePin(item1)
store.togglePin(item2)
check(store.pins.count == 2 && store.isPinned(item1) && !store.isPinned(work), "tickets on one task pin apart")
await store.start(item1)
check(sent("POST app.keito.ai/api/v2/time_entries")?["external_reference"] as? [String: String] == jira("ABC-1") && store.runningTimer?.ticket?.fields == jira("ABC-1"),
      "starting a ticket again sends its link back whole")
check(store.recents.prefix(2).map(\.title) == ["ABC-1 Fix the import", "ABC-2 Add search"], "recents keep both")
await run(for: 3600)
await store.removeIdle(from: .now.addingTimeInterval(-600), to: .now, timer: store.runningTimer!, session: store.sessionID, stop: false)
await store.refresh()
check(store.runningTimer?.ticket?.id == "ABC-1" && store.errorMessage == nil, "the timer that carries on after idle time keeps the ticket")
check(await store.edit(store.runningTimer!, target: other, description: "ABC-1 Fix the import", billable: true) && store.runningTimer?.ticket?.id == "ABC-1",
      "another task keeps the ticket")
check(await store.edit(store.runningTimer!, target: item2, description: item2.description, billable: true) && store.runningTimer?.ticket?.fields == jira("ABC-2")
      && store.title(of: store.runningTimer!) == "ABC-2 Add search", "another ticket replaces it")
check(await store.log(item1, seconds: 600, on: past, description: "Reviewed", billable: true, markTaskComplete: false)
      && sent("POST app.keito.ai/api/v2/time_entries")?["external_reference"] as? [String: String] == jira("ABC-1"), "time logged to a ticket is linked")
check(item1.ticket?.title(notes: "Reviewed") == "ABC-1 Reviewed" && item1.ticket?.title(notes: "") == "ABC-1", "notes without the key get it in front")
let unsafe = try JSONDecoder().decode(Ticket.self, from: Data(#"{"id":"1","permalink":"file:///etc/hosts"}"#.utf8))
check(unsafe.url == nil, "only web links open")
let kept = try JSONDecoder().decode(WorkItem.self, from: Data(#"{"projectId":"p1","projectName":"P","taskId":"t1","taskName":"T","description":"","billable":true}"#.utf8))
check(kept.ticket == nil && kept.title == "T", "pins saved before tickets still load")

// A workspace that takes start and end times, and keeps billable to itself
try store.signOut()
change { $0.format = "start_end"; $0.setsBillable = false }
try await store.signIn(company: "c1", key: "placeholder")
check(!store.timersLoaded && store.upNext != nil && store.upNext?.time == nil, "right after launch the last work waits for the timers")
await store.refresh()
check(store.timersLoaded && store.upNext?.time == nil, "and its time for the week's entries")
check(!store.canSetBillable && store.weeks.isEmpty, "signing out clears the entries; the workspace decides who sets billable")
_ = await store.log(work, seconds: 60, on: past, description: "", billable: false, markTaskComplete: false)
let timed = sent("POST app.keito.ai/api/v2/time_entries")
check(timed?["started_time"] is String && timed?["ended_time"] is String && timed?["billable"] == nil, "it gets times, and no billable")
await store.loadWeek(containing: .now)
check(store.upNext?.time != nil, "with both there, its time shows")
print(failed == 0 ? "All Keito checks passed (\(TimeZone.current.identifier))." : "\(failed) Keito check(s) failed (\(TimeZone.current.identifier)).")
exit(failed == 0 ? 0 : 1)
