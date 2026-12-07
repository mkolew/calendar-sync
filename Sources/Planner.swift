import CryptoKit
import Foundation

/// The word every block's title ends in.
let blockTitle = "Busy"

/// The title of a block for a meeting in an account with this label: "(CORP) Busy", or "Busy" without a label.
func blockTitle(for label: String) -> String {
    label.isEmpty ? blockTitle : "(\(label)) \(blockTitle)"
}

/// True for a title this app gives its blocks. Events titled like this are never mirrored, so a block can't echo.
func isBlockTitle(_ title: String) -> Bool {
    title == blockTitle || (title.hasPrefix("(") && title.hasSuffix(") \(blockTitle)"))
}

/// One of the user's calendar accounts, with every address that means "me" in it.
struct Account {
    let id: String
    var emails: Set<String> = []
    /// The account's name, or else its role; it goes into the title of the blocks for its meetings.
    var label = ""
    /// True when the blocks written into this account say which account the meeting is in.
    var showsLabels = false
    /// False when the account gets no blocks; its own meetings still block the others.
    var receivesBlocks = true
}

/// One event occurrence, reduced to what the sync rules need.
struct Event {
    var id: String
    var account: String
    /// The invite's UID, the same in every account that holds the meeting; empty when unknown.
    var uid = ""
    var title: String
    var start: Date
    var end: Date
    /// Lowercased addresses of the organiser and the attendees.
    var people: Set<String> = []
    /// Declined, cancelled, marked free or all-day: never mirrored.
    var skip = false
    /// Set when the event is a block this app wrote.
    var blockKey: String? = nil
}

/// One change to make in a calendar.
enum Action: Equatable {
    case create(account: String, key: String, title: String, start: Date, end: Date)
    case rename(id: String, title: String)
    case delete(id: String)
}

/// The key of the block that mirrors one meeting into one account.
/// - Parameters:
///   - meeting: the meeting's stable identity.
///   - account: the account the block goes to.
/// - Returns: 16 hex characters. Hashed because the key is written into other organisations' calendars.
func blockKey(meeting: String, account: String) -> String {
    SHA256.hash(data: Data("\(meeting)|\(account)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
}

/// Works out which blocks to create, rename and delete. Pure: it reads and writes no calendar.
/// - Parameters:
///   - events: every event in the fetched range, from all included accounts, blocks included.
///   - accounts: the included accounts.
///   - until: meetings starting at or after this moment get no block.
/// - Returns: deletions and renames first, then creations, in a stable order.
func plan(events: [Event], accounts: [Account], until: Date) -> [Action] {
    let sources = events.filter { $0.blockKey == nil && !isBlockTitle($0.title) && !$0.skip && $0.start < until }
    let labels = Dictionary(accounts.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })

    /// The identity of an occurrence: its UID when there is one, else its time and title.
    func identity(_ event: Event) -> [String] {
        let start = event.start.timeIntervalSince1970
        let byTime = "t|\(start)|\(event.end.timeIntervalSince1970)|\(event.title)"
        // The start is part of the UID key because every occurrence of a recurring meeting shares one UID.
        return event.uid.isEmpty ? [byTime] : ["u|\(event.uid)|\(start)", byTime]
    }

    // Copies of one meeting in several accounts become one group.
    var groups: [[Event]] = []
    var groupOf: [String: Int] = [:]
    for event in sources {
        let keys = identity(event)
        let found = Set(keys.compactMap { groupOf[$0] })
        let target = found.min() ?? groups.count
        if found.isEmpty { groups.append([]) }
        // An event that matches two groups proves they are one meeting.
        for other in found where other != target {
            groups[target] += groups[other]
            groups[other] = []
            for (key, group) in groupOf where group == other { groupOf[key] = target }
        }
        groups[target].append(event)
        for key in keys { groupOf[key] = target }
    }

    /// The place of a block: its account and its time. Blocks are matched by it, because a server can change a meeting's UID.
    func slot(_ account: String, _ start: Date, _ end: Date) -> String {
        "\(account)|\(start.timeIntervalSince1970)|\(end.timeIntervalSince1970)"
    }

    var wanted: [String: (account: String, key: String, title: String, start: Date, end: Date)] = [:]
    for group in groups where !group.isEmpty {
        let lead = group.min { identity($0)[0] < identity($1)[0] }!
        let people = group.reduce(into: Set<String>()) { $0.formUnion($1.people) }
        let holders = Set(group.map(\.account))
        for account in accounts where account.receivesBlocks && !holders.contains(account.id) && account.emails.isDisjoint(with: people) {
            let title = account.showsLabels ? blockTitle(for: labels[lead.account] ?? "") : blockTitle
            let place = slot(account.id, lead.start, lead.end)
            // Two meetings in one slot share one block; the smaller title wins, so the choice never flips.
            if let taken = wanted[place], taken.title <= title { continue }
            wanted[place] = (account.id, blockKey(meeting: identity(lead)[0], account: account.id), title, lead.start, lead.end)
        }
    }

    var actions: [Action] = []
    var present = Set<String>()
    for block in events.filter({ $0.blockKey != nil }).sorted(by: { $0.id < $1.id }) {
        // Deleted when its meeting is gone, moved, or now held by the account, and when it is a duplicate.
        let place = slot(block.account, block.start, block.end)
        guard let want = wanted[place], present.insert(place).inserted else {
            actions.append(.delete(id: block.id))
            continue
        }
        // A changed account name or role renames the block in place.
        if block.title != want.title { actions.append(.rename(id: block.id, title: want.title)) }
    }
    for (place, block) in wanted.sorted(by: { $0.key < $1.key }) where !present.contains(place) {
        // A block that lost its marker still occupies the slot: a second one would only pile up.
        let orphan = events.contains {
            $0.blockKey == nil && $0.account == block.account && isBlockTitle($0.title)
                && $0.start == block.start && $0.end == block.end
        }
        if !orphan {
            actions.append(.create(account: block.account, key: block.key, title: block.title, start: block.start, end: block.end))
        }
    }
    return actions
}

/// Checks the sync rules; a failed check stops the program.
func selfTest() {
    let accounts = [Account(id: "A", emails: ["a@one.test"]), Account(id: "B", emails: ["b@two.test"]), Account(id: "C")]
    let until = Date(timeIntervalSince1970: 1_000_000)

    /// An event of one hour; `hour` sets its start.
    func event(_ id: String, _ account: String, hour: Double = 1, uid: String = "", title: String = "Standup",
               people: Set<String> = [], skip: Bool = false, block: String? = nil) -> Event {
        Event(id: id, account: account, uid: uid, title: title, start: Date(timeIntervalSince1970: hour * 3600),
              end: Date(timeIntervalSince1970: (hour + 1) * 3600), people: people, skip: skip, blockKey: block)
    }
    /// The accounts a plan creates blocks in, sorted.
    func targets(_ events: [Event]) -> [String] {
        plan(events: events, accounts: accounts, until: until).compactMap {
            if case let .create(account, _, _, _, _) = $0 { return account } else { return nil }
        }.sorted()
    }
    /// The events plus the blocks a plan creates for them, as they would look after a sync.
    func synced(_ events: [Event]) -> [Event] {
        events + plan(events: events, accounts: accounts, until: until).enumerated().compactMap { index, action in
            guard case let .create(account, key, title, start, end) = action else { return nil }
            return Event(id: "block\(index)", account: account, title: title, start: start, end: end, blockKey: key)
        }
    }

    // A meeting in one account blocks every other account.
    precondition(targets([event("1", "A")]) == ["B", "C"])
    // Two of the user's accounts invited: neither gets a block, the third gets exactly one.
    precondition(targets([event("1", "A", uid: "x"), event("2", "B", uid: "x")]) == ["C"])
    // A forwarded copy whose UID differs still counts, by its time and title.
    precondition(targets([event("1", "A", uid: "x"), event("2", "B", uid: "y")]) == ["C"])
    // An account whose address is on the attendee list already has the meeting.
    precondition(targets([event("1", "A", people: ["b@two.test"])]) == ["C"])
    // A meeting every account holds needs no block.
    precondition(targets([event("1", "A", uid: "x"), event("2", "B", uid: "x"), event("3", "C", uid: "x")]).isEmpty)
    // Declined, cancelled, free and all-day events are skipped.
    precondition(targets([event("1", "A", skip: true)]).isEmpty)
    // An event titled like a block is never mirrored.
    precondition(targets([event("1", "A", title: blockTitle)]).isEmpty && targets([event("1", "A", title: "(CORP) Busy")]).isEmpty)
    // A meeting beyond the window gets no block.
    precondition(targets([event("1", "A", hour: 400)]).isEmpty)
    // Each occurrence of a recurring meeting gets its own block.
    precondition(targets([event("1", "A", hour: 1, uid: "x"), event("1", "A", hour: 25, uid: "x")]) == ["B", "B", "C", "C"])
    // Three events that chain together by UID and by time are one meeting.
    precondition(targets([event("1", "A", uid: "x", title: "One"), event("2", "B", uid: "y", title: "Two"),
                          event("3", "C", uid: "x", title: "Two")]).isEmpty)

    // A second sync right after the first changes nothing.
    let after = synced([event("1", "A")])
    precondition(after.count == 3 && plan(events: after, accounts: accounts, until: until).isEmpty)
    // A meeting whose UID the server changed keeps its blocks.
    precondition(plan(events: [event("1", "A", uid: "x/RID=1")] + synced([event("1", "A", uid: "x")]).dropFirst(), accounts: accounts, until: until).isEmpty)
    // A meeting that is gone takes its blocks with it.
    precondition(plan(events: Array(after.dropFirst()), accounts: accounts, until: until).count == 2)
    // A moved meeting loses its old blocks and gets new ones.
    let moved = plan(events: [event("1", "A", hour: 5)] + after.dropFirst(), accounts: accounts, until: until)
    precondition(moved.filter { if case .delete = $0 { return true } else { return false } }.count == 2 && moved.count == 4)
    // A block beyond a shortened window is deleted.
    precondition(plan(events: after, accounts: accounts, until: Date(timeIntervalSince1970: 0)).count == 2)
    // A duplicate block is deleted, the original stays.
    let twin = after + [Event(id: "zz", account: after[1].account, title: blockTitle, start: after[1].start,
                              end: after[1].end, blockKey: after[1].blockKey)]
    precondition(plan(events: twin, accounts: accounts, until: until) == [.delete(id: "zz")])
    // A block that lost its marker is not created a second time.
    let unmarked = after.map { block -> Event in var copy = block; copy.blockKey = nil; return copy }
    precondition(plan(events: unmarked, accounts: accounts, until: until).isEmpty)
    // A block is titled after the account its meeting is in, and renamed in place when that label changes.
    let named = [Account(id: "A", label: "CORP"), Account(id: "B", showsLabels: true), Account(id: "C")]
    let labelled = plan(events: [event("1", "A")], accounts: named, until: until)
    /// The block a plan creates in one account.
    func block(in account: String) -> (key: String, title: String, start: Date, end: Date) {
        for case let .create(target, key, title, start, end) in labelled where target == account { return (key, title, start, end) }
        preconditionFailure()
    }
    // Only an account that shows labels gets them: the other one learns nothing about the source.
    precondition(block(in: "B").title == "(CORP) Busy" && block(in: "C").title == blockTitle)
    let stale = Event(id: "b", account: "B", title: blockTitle, start: block(in: "B").start, end: block(in: "B").end, blockKey: block(in: "B").key)
    let kept = Event(id: "c", account: "C", title: blockTitle, start: block(in: "C").start, end: block(in: "C").end, blockKey: block(in: "C").key)
    precondition(plan(events: [event("1", "A"), stale, kept], accounts: named, until: until) == [.rename(id: "b", title: "(CORP) Busy")])
    // An account that receives no blocks still blocks the others, and loses the blocks it has.
    let oneWay = [Account(id: "A"), Account(id: "B", receivesBlocks: false)]
    precondition(plan(events: [event("1", "B")], accounts: oneWay, until: until).count == 1)
    precondition(plan(events: [event("1", "A"), Event(id: "old", account: "B", title: blockTitle, start: event("1", "A").start,
                                                      end: event("1", "A").end, blockKey: "k")],
                      accounts: oneWay, until: until) == [.delete(id: "old")])
    // The key shows nothing of the meeting.
    precondition(blockKey(meeting: "Secret", account: "A").count == 16)
    print("self-test passed")
}
