import EventKit

let store = EKEventStore()
let roles = ["personal", "company", "client", "other"]
/// The choices for the sync period, in days counted from the start of this week, with their names in the menu.
let horizons = [(7, "This week"), (14, "2 weeks"), (30, "1 month"), (60, "2 months"), (90, "3 months")]

/// What the user chose for one account.
struct AccountConfig: Codable {
    var included = false
    /// One of `roles`, or empty for none.
    var role = ""
    /// The user's own name for the account, such as the company's; empty for none.
    var name = ""
    /// True when the blocks written into this account say which account the meeting is in.
    var showsLabels = false
    /// False keeps the app's blocks out of this account; its own meetings still block the others.
    var receivesBlocks = true
    /// The calendar that is read and that receives the blocks; nil picks the account's main one.
    var calendar: String? = nil
    /// More calendars of the account whose events are read; no blocks go to them.
    var alsoRead: [String] = []
    /// Extra addresses of the user in this account, beyond the ones the events show.
    var emails: [String] = []

    /// The account's name, or else its role, for the title of the blocks that its meetings create.
    var label: String { name.isEmpty ? role.capitalized : name }

    init() {}

    /// Reads the settings; a key that an older version didn't write keeps its default.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        included = try values.decodeIfPresent(Bool.self, forKey: .included) ?? included
        role = try values.decodeIfPresent(String.self, forKey: .role) ?? role
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? name
        showsLabels = try values.decodeIfPresent(Bool.self, forKey: .showsLabels) ?? showsLabels
        receivesBlocks = try values.decodeIfPresent(Bool.self, forKey: .receivesBlocks) ?? receivesBlocks
        calendar = try values.decodeIfPresent(String.self, forKey: .calendar)
        alsoRead = try values.decodeIfPresent([String].self, forKey: .alsoRead) ?? alsoRead
        emails = try values.decodeIfPresent([String].self, forKey: .emails) ?? emails
    }
}

/// The app's settings, kept in config.json.
struct Config: Codable {
    /// Keyed by the account's EventKit source identifier.
    var accounts: [String: AccountConfig] = [:]
    /// The length of the sync period, counted from the start of this week.
    var days = 30
    /// Starts paused, so nothing is written before the user has looked at a preview.
    var paused = true
}

/// The outcome of one sync.
struct SyncResult {
    var created = 0
    var deleted = 0
    var renamed = 0
    /// One line per planned change, for the preview.
    var lines: [String] = []
    var problem: String? = nil
}

let dataFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("calendar-sync")

/// Reads a JSON file from the app's data folder; a missing or unreadable file gives `fallback`.
func load<T: Decodable>(_ name: String, fallback: T) -> T {
    guard let data = try? Data(contentsOf: dataFolder.appendingPathComponent(name)) else { return fallback }
    return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
}

/// Writes a JSON file to the app's data folder.
func save<T: Encodable>(_ value: T, as name: String) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
    try? encoder.encode(value).write(to: dataFolder.appendingPathComponent(name), options: .atomic)
}

func loadConfig() -> Config { load("config.json", fallback: Config()) }

/// The calendar accounts macOS holds, by name.
func accountSources() -> [EKSource] {
    store.sources.filter { $0.sourceType != .birthdays && !$0.calendars(for: .event).isEmpty }
        .sorted { ($0.title, $0.sourceIdentifier) < ($1.title, $1.sourceIdentifier) }
}

/// An account's name as System Settings shows it.
func name(of source: EKSource) -> String {
    source.title.isEmpty ? "On My Mac" : source.title
}

/// The calendars of an account that accept new events, by name.
func writableCalendars(of source: EKSource) -> [EKCalendar] {
    source.calendars(for: .event).filter(\.allowsContentModifications).sorted { $0.title < $1.title }
}

/// The calendar an account's blocks go to; nil when the account is read only.
func mainCalendar(of source: EKSource, settings: AccountConfig) -> EKCalendar? {
    let writable = writableCalendars(of: source)
    if let chosen = writable.first(where: { $0.calendarIdentifier == settings.calendar }) { return chosen }
    // Free/busy reads only the main calendar: Google names it after the address, Exchange calls it "Calendar".
    return writable.first { $0.title.contains("@") } ?? writable.first { $0.title == "Calendar" } ?? writable.first
}

/// The note that marks an event as a block of this app.
func marker(_ key: String) -> String { "[calendar-sync:\(key)]" }

/// The key inside a block's marker, or nil when the notes carry none.
func markerKey(in notes: String?) -> String? {
    guard let notes, let open = notes.range(of: "[calendar-sync:"),
          let close = notes[open.upperBound...].firstIndex(of: "]") else { return nil }
    return String(notes[open.upperBound..<close])
}

/// A participant's address, lowercased.
func email(of person: EKParticipant) -> String {
    // Through key-value coding: the `url` property crashes on the participants that have no URL.
    let url = (person.value(forKey: "URL") as? URL)?.absoluteString ?? ""
    return url.lowercased().replacingOccurrences(of: "mailto:", with: "")
}

/// Mirrors the meetings of every included account into the other accounts as blocks.
/// - Parameter dryRun: true only lists the changes, without writing any.
/// - Returns: what was changed, or what would be.
func sync(dryRun: Bool) -> SyncResult {
    let config = loadConfig()
    /// Block event id to block key: finds the app's blocks again if a server drops the marker.
    var known: [String: String] = load("state.json", fallback: [:])
    var result = SyncResult()
    let now = Date()
    // The period starts with this week, the days already past included, so "This week" is the whole week.
    let from = Calendar.current.dateInterval(of: .weekOfYear, for: now)!.start
    let until = Calendar.current.date(byAdding: .day, value: config.days, to: from)!
    // Read past the window, so blocks beyond a shortened window are seen and removed.
    let fetchEnd = Calendar.current.date(byAdding: .day, value: horizons.map(\.0).max()! + 7, to: now)!

    var events: [Event] = []
    var accounts: [Account] = []
    var blocks: [String: EKEvent] = [:]
    var targets: [String: EKCalendar] = [:]
    var names: [String: String] = [:]
    for source in accountSources() {
        let id = source.sourceIdentifier
        guard let settings = config.accounts[id], settings.included else { continue }
        let main = mainCalendar(of: source, settings: settings)
        targets[id] = main
        names[id] = name(of: source)
        // Only the main calendar is read, plus the ones the user added: the others hold holidays and other people's events.
        let calendars = main.map { main in [main] + source.calendars(for: .event).filter {
            $0 != main && settings.alsoRead.contains($0.calendarIdentifier)
        } } ?? Array(source.calendars(for: .event))
        var emails = Set(settings.emails.map { $0.lowercased() })
        let range = store.predicateForEvents(withStart: from, end: fetchEnd, calendars: calendars)
        for item in store.events(matching: range) {
            let people = (item.attendees ?? []) + [item.organizer].compactMap { $0 }
            let me = people.filter(\.isCurrentUser)
            emails.formUnion(me.map(email(of:)))
            let key = markerKey(in: item.notes) ?? known[item.eventIdentifier]
            if key != nil { blocks[item.eventIdentifier] = item }
            events.append(Event(
                id: item.eventIdentifier, account: id, uid: item.calendarItemExternalIdentifier ?? "",
                title: item.title ?? "", start: item.startDate, end: item.endDate,
                people: Set(people.map(email(of:))).subtracting([""]),
                skip: item.isAllDay || item.status == .canceled || item.availability == .free
                    || me.contains { $0.participantStatus == .declined },
                blockKey: key))
        }
        accounts.append(Account(id: id, emails: emails.subtracting([""]), label: settings.label, showsLabels: settings.showsLabels,
                                receivesBlocks: settings.receivesBlocks))
    }
    if accounts.count < 2 { result.problem = "Include at least two accounts" }

    let time = DateFormatter()
    time.dateFormat = "EEE d MMM HH:mm"
    for action in plan(events: events, accounts: accounts, until: until) {
        do {
            switch action {
            case let .create(account, key, title, start, end):
                // A read-only account gets no blocks.
                guard let calendar = targets[account] else { continue }
                result.lines.append("+ \(names[account] ?? account): \(time.string(from: start)) \(title)")
                result.created += 1
                if dryRun { continue }
                let block = EKEvent(eventStore: store)
                block.calendar = calendar
                block.title = title
                block.startDate = start
                block.endDate = end
                block.notes = marker(key)
                if calendar.supportedEventAvailabilities.contains(.busy) { block.availability = .busy }
                try store.save(block, span: .thisEvent)
                known[block.eventIdentifier] = key
                blocks[block.eventIdentifier] = block
            case let .rename(id, title):
                guard let block = blocks[id] else { continue }
                result.lines.append("~ \(names[block.calendar.source.sourceIdentifier] ?? ""): \(time.string(from: block.startDate)) \(title)")
                result.renamed += 1
                if dryRun { continue }
                block.title = title
                try store.save(block, span: .thisEvent)
            case let .delete(id):
                // Only events the app wrote are ever in `blocks`.
                guard let block = blocks[id] else { continue }
                result.lines.append("- \(names[block.calendar.source.sourceIdentifier] ?? ""): \(time.string(from: block.startDate))")
                result.deleted += 1
                if dryRun { continue }
                try store.remove(block, span: .thisEvent)
                blocks[id] = nil
            }
        } catch {
            result.problem = error.localizedDescription
        }
    }
    if !dryRun {
        // Blocks that are deleted or behind the window drop out of the record.
        save(known.filter { blocks[$0.key] != nil }, as: "state.json")
    }
    return result
}

/// Deletes every block the app wrote, in every account, a year back and a year ahead; the way out when a sync went wrong.
/// - Returns: how many blocks were deleted, and what went wrong if anything did.
func removeAllBlocks() -> (count: Int, problem: String?) {
    let known: [String: String] = load("state.json", fallback: [:])
    let now = Date()
    let range = store.predicateForEvents(
        withStart: Calendar.current.date(byAdding: .year, value: -1, to: now)!,
        end: Calendar.current.date(byAdding: .year, value: 1, to: now)!,
        calendars: store.sources.flatMap(writableCalendars(of:)))
    var count = 0
    var problem: String? = nil
    // Only events that carry the marker or are on record: nothing the user made is touched.
    for block in store.events(matching: range) where markerKey(in: block.notes) != nil || known[block.eventIdentifier] != nil {
        do {
            try store.remove(block, span: .thisEvent)
            count += 1
        } catch {
            problem = error.localizedDescription
        }
    }
    if problem == nil { save([String: String](), as: "state.json") }
    return (count, problem)
}
