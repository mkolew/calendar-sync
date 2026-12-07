import AppKit
import EventKit
import ServiceManagement

let internetAccounts = URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!
let calendarPrivacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!

/// An accessibility attribute of an element in another app's window.
func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

/// The first element, searching downwards, whose title, description or value starts with `text`.
func find(_ text: String, in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
    let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attribute(element, $0) as? String }
    if labels.contains(where: { $0.hasPrefix(text) }) { return element }
    guard depth < 30 else { return nil }
    for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        if let hit = find(text, in: child, depth: depth + 1) { return hit }
    }
    return nil
}

/// Presses an element, or the nearest thing around it that can be pressed: a label sits inside its row or button.
func press(_ element: AXUIElement) -> Bool {
    var target = element
    for _ in 0..<4 {
        if AXUIElementPerformAction(target, kAXPressAction as CFString) == .success { return true }
        guard let parent = attribute(target, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
        target = parent as! AXUIElement
    }
    return false
}

/// Presses, one after another, the controls in System Settings that start with the given texts.
/// - Parameters:
///   - steps: the texts, in the order to press them.
///   - attempt: how often the first step was tried; the pane needs a moment to load.
///   - failed: called when a control doesn't turn up, so the user can be told to click it.
// shortcut: matches English labels only, upgrade to localised labels when the app gets non-English users.
func pressInSettings(_ steps: [String], attempt: Int = 0, failed: @escaping () -> Void) {
    guard let step = steps.first else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        let settings = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
        if let settings, let control = find(step, in: AXUIElementCreateApplication(settings.processIdentifier)), press(control) {
            pressInSettings(Array(steps.dropFirst()), failed: failed)
        } else if attempt < 12 {
            pressInSettings(steps, attempt: attempt + 1, failed: failed)
        } else {
            failed()
        }
    }
}

/// An account and one value for it, carried by a menu item.
final class Pick: NSObject {
    let account: String
    let value: String
    init(_ account: String, _ value: String = "") {
        self.account = account
        self.value = value
    }
}

/// The menu bar item, its menu, and the triggers that start a sync.
final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var status = "Not synced yet"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Starting at login is on by default: turned on once, on the first launch, and then left to the setting.
        if !UserDefaults.standard.bool(forKey: "didSetUpLoginItem") {
            UserDefaults.standard.set(true, forKey: "didSetUpLoginItem")
            try? SMAppService.mainApp.register()
        }
        item.button?.image = NSImage(systemSymbolName: "calendar.badge.clock", accessibilityDescription: "Calendar Sync")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        store.requestFullAccessToEvents { _, _ in DispatchQueue.main.async { self.autoSync() } }
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleSync), name: .EKEventStoreChanged, object: store)
        // The safety net for a change that arrived without a notification.
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in self.autoSync() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let config = loadConfig()
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "")
        if EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            add("Allow calendar access…", #selector(openPrivacy(_:)), "", to: menu)
        }
        menu.addItem(.sectionHeader(title: "Accounts"))
        for source in accountSources() {
            let id = source.sourceIdentifier
            let settings = config.accounts[id] ?? AccountConfig()
            let submenu = NSMenu()
            add("Include in sync", #selector(toggleInclude(_:)), Pick(id), to: submenu).state = settings.included ? .on : .off
            // The subscribed calendars are a mix of feeds, not one account: no role, and nothing to delete in System Settings.
            let isAccount = source.sourceType != .subscribed
            if isAccount {
                let roleMenu = NSMenu()
                for role in roles {
                    add(role.capitalized, #selector(setRole(_:)), Pick(id, role), to: roleMenu).state = role == settings.role ? .on : .off
                }
                add("None", #selector(setRole(_:)), Pick(id, ""), to: roleMenu).state = settings.role.isEmpty ? .on : .off
                submenu.addItem(withTitle: "Role", action: nil, keyEquivalent: "").submenu = roleMenu
            }
            add("Name…", #selector(editName(_:)), Pick(id, name(of: source)), to: submenu)
            let calendarMenu = NSMenu()
            let main = mainCalendar(of: source, settings: settings)
            // Every ticked calendar is read; with more than one ticked, the menu says which one gets the blocks.
            let ticked = source.calendars(for: .event).filter { $0 == main || settings.alsoRead.contains($0.calendarIdentifier) }
            for calendar in source.calendars(for: .event).sorted(by: { $0.title < $1.title }) where main != nil {
                let marked = calendar == main && settings.receivesBlocks && ticked.count > 1
                add(calendar.title + (marked ? " · gets the blocks" : ""), #selector(toggleCalendar(_:)),
                    Pick(id, calendar.calendarIdentifier), to: calendarMenu).state = ticked.contains(calendar) ? .on : .off
            }
            if main == nil {
                calendarMenu.addItem(withTitle: "Read only: it blocks the others, but gets no blocks", action: nil, keyEquivalent: "")
            }
            if isAccount { submenu.addItem(withTitle: "Calendars", action: nil, keyEquivalent: "").submenu = calendarMenu }
            if main != nil {
                add("Receive Busy blocks", #selector(toggleReceive(_:)), Pick(id), to: submenu).state = settings.receivesBlocks ? .on : .off
                add("Show source in blocks here", #selector(toggleLabels(_:)), Pick(id), to: submenu).state = settings.showsLabels ? .on : .off
            }
            add("Edit emails…", #selector(editEmails(_:)), Pick(id, name(of: source)), to: submenu)
            if isAccount {
                submenu.addItem(.separator())
                add("Delete account…", #selector(deleteAccount(_:)), Pick(id, name(of: source)), to: submenu)
            }
            let details = [settings.name, isAccount ? settings.role.capitalized : ""].filter { !$0.isEmpty }
            let title = (["\(settings.included ? "●" : "○") \(name(of: source))"] + details).joined(separator: " · ")
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
        }
        add("Add account…", #selector(addAccount(_:)), "", to: menu)
        menu.addItem(.separator())
        add("Sync now", #selector(syncNow(_:)), "", to: menu)
        add("Preview…", #selector(preview(_:)), "", to: menu)
        add("Pause automatic sync", #selector(togglePause(_:)), "", to: menu).state = config.paused ? .on : .off
        let ahead = NSMenu()
        for (days, title) in horizons {
            add(title, #selector(setDays(_:)), days, to: ahead).state = days == config.days ? .on : .off
        }
        menu.addItem(withTitle: "Sync period", action: nil, keyEquivalent: "").submenu = ahead
        add("Remove all blocks…", #selector(removeBlocks(_:)), "", to: menu)
        add("Start at login", #selector(toggleLogin(_:)), "", to: menu).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Calendar Sync", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    /// Adds a menu item that calls `action` on this controller with `payload` as its represented object.
    @discardableResult
    private func add(_ title: String, _ action: Selector, _ payload: Any, to menu: NSMenu) -> NSMenuItem {
        let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        entry.target = self
        entry.representedObject = payload
        return entry
    }

    /// Changes the settings, saves them, and syncs with the new ones.
    private func change(_ edit: (inout Config) -> Void) {
        var config = loadConfig()
        edit(&config)
        save(config, as: "config.json")
        scheduleSync()
    }

    /// Changes one account's settings.
    private func change(_ account: String, _ edit: (inout AccountConfig) -> Void) {
        change { edit(&$0.accounts[account, default: AccountConfig()]) }
    }

    /// Runs a sync and shows its outcome in the menu.
    private func run() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            status = "No calendar access"
            return
        }
        let result = sync(dryRun: false)
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
        status = result.problem ?? "Synced \(time): \(result.created) added, \(result.deleted) removed, \(result.renamed) renamed"
    }

    /// The automatic sync: skipped while paused.
    @objc private func autoSync() {
        if loadConfig().paused {
            status = "Paused: look at Preview, then unpause"
        } else {
            run()
        }
    }

    /// Syncs a few seconds from now; changes that arrive in a burst give one sync.
    @objc private func scheduleSync() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(autoSync), object: nil)
        perform(#selector(autoSync), with: nil, afterDelay: 3)
    }

    @objc private func syncNow(_ sender: NSMenuItem) {
        // Asks the servers for fresh data first; the change notification that follows syncs again.
        store.refreshSourcesIfNecessary()
        run()
    }

    @objc private func preview(_ sender: NSMenuItem) {
        let result = sync(dryRun: true)
        let alert = NSAlert()
        alert.messageText = "\(result.created) blocks to add, \(result.deleted) to remove, \(result.renamed) to rename"
        let shown = result.lines.prefix(30)
        alert.informativeText = ([result.problem].compactMap { $0 } + shown
            + (result.lines.count > shown.count ? ["and \(result.lines.count - shown.count) more"] : [])).joined(separator: "\n")
        NSApp.activate()
        alert.runModal()
    }

    @objc private func togglePause(_ sender: NSMenuItem) {
        change { $0.paused.toggle() }
    }

    @objc private func setDays(_ sender: NSMenuItem) {
        guard let days = sender.representedObject as? Int else { return }
        change { $0.days = days }
    }

    @objc private func toggleInclude(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        change(pick.account) { $0.included.toggle() }
    }

    @objc private func toggleLabels(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        change(pick.account) { $0.showsLabels.toggle() }
    }

    @objc private func toggleReceive(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        change(pick.account) { $0.receivesBlocks.toggle() }
    }

    @objc private func setRole(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        change(pick.account) { $0.role = pick.value }
    }

    /// Ticks or unticks one calendar of an account; at least one calendar that takes blocks stays ticked.
    @objc private func toggleCalendar(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick,
              let source = accountSources().first(where: { $0.sourceIdentifier == pick.account }) else { return }
        change(pick.account) { settings in
            if settings.alsoRead.contains(pick.value) {
                settings.alsoRead.removeAll { $0 == pick.value }
            } else if mainCalendar(of: source, settings: settings)?.calendarIdentifier != pick.value {
                settings.alsoRead.append(pick.value)
            } else if let next = writableCalendars(of: source).first(where: { settings.alsoRead.contains($0.calendarIdentifier) }) {
                // Unticking the calendar that gets the blocks hands that job to another ticked one.
                settings.calendar = next.calendarIdentifier
                settings.alsoRead.removeAll { $0 == next.calendarIdentifier }
            }
        }
    }

    @objc private func editName(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = loadConfig().accounts[pick.account]?.name ?? ""
        let alert = NSAlert()
        alert.messageText = "Name for \(pick.value)"
        alert.informativeText = "For example the company's name. Accounts with \"Show source in blocks here\" ticked get blocks titled with it, like \"(CORP) Busy\". Leave it empty to use the role."
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        change(pick.account) { $0.name = field.stringValue.trimmingCharacters(in: .whitespaces) }
    }

    @objc private func removeBlocks(_ sender: NSMenuItem) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove all blocks?"
        alert.informativeText = "Every block this app added is deleted from all your accounts, and automatic sync is paused. Your own events are not touched. A later sync adds the blocks again."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // Paused first, so the change notifications from the deletions don't add the blocks straight back.
        var config = loadConfig()
        config.paused = true
        save(config, as: "config.json")
        let result = removeAllBlocks()
        status = result.problem ?? "Removed \(result.count) blocks. Paused."
    }

    @objc private func editEmails(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = (loadConfig().accounts[pick.account]?.emails ?? []).joined(separator: ", ")
        let alert = NSAlert()
        alert.messageText = "Your addresses in \(pick.value)"
        alert.informativeText = "The app finds your address in the meetings it reads. Add other addresses you are invited on here, separated by commas. A meeting that invites one of them gets no block in this account."
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let emails = field.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        change(pick.account) { $0.emails = emails.filter { !$0.isEmpty } }
    }

    @objc private func addAccount(_ sender: NSMenuItem) {
        openInternetAccounts(pressing: ["Add Account"], hint: "In System Settings, click Add Account…")
    }

    @objc private func deleteAccount(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        let hint = "In System Settings, select \(pick.value), then click Delete Account…"
        // Two accounts with one name can't be told apart there, and the wrong one must not get the delete dialog.
        let isUnique = accountSources().filter { name(of: $0) == pick.value }.count == 1
        openInternetAccounts(pressing: isUnique ? [pick.value, "Delete Account"] : [], hint: hint)
    }

    /// Opens Internet Accounts in System Settings and presses the given controls there; macOS asks to confirm a delete.
    /// - Parameters:
    ///   - steps: the texts of the controls to press, in order.
    ///   - hint: shown in the menu when the controls can't be pressed for the user.
    private func openInternetAccounts(pressing steps: [String], hint: String) {
        NSWorkspace.shared.open(internetAccounts)
        // Pressing a control in another app needs the Accessibility permission; this asks for it once.
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard !steps.isEmpty, AXIsProcessTrustedWithOptions(prompt) else {
            status = hint
            return
        }
        pressInSettings(steps) { self.status = hint }
    }

    @objc private func openPrivacy(_ sender: NSMenuItem) {
        NSWorkspace.shared.open(calendarPrivacy)
    }

    @objc private func toggleLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            status = "Couldn't change the login setting. \(error.localizedDescription)"
        }
    }
}

/// Asks for calendar access and waits for the answer, for the terminal flags.
func waitForAccess() -> Bool {
    let answered = DispatchSemaphore(value: 0)
    var allowed = false
    store.requestFullAccessToEvents { granted, _ in
        allowed = granted
        answered.signal()
    }
    answered.wait()
    return allowed
}

// Flags for checking the app from a terminal, without the menu.
switch CommandLine.arguments.dropFirst().first {
case "--self-test":
    selfTest()
case "--list":
    guard waitForAccess() else { print("no calendar access"); break }
    let config = loadConfig()
    for source in accountSources() {
        let settings = config.accounts[source.sourceIdentifier] ?? AccountConfig()
        let calendar = mainCalendar(of: source, settings: settings)?.title ?? "read only"
        print("\(settings.included ? "included" : "excluded")\t\(settings.role)\t\(name(of: source))\t\(calendar)")
    }
case "--dry-run":
    guard waitForAccess() else { print("no calendar access"); break }
    let result = sync(dryRun: true)
    print((result.lines + [result.problem ?? "\(result.created) to add, \(result.deleted) to remove"]).joined(separator: "\n"))
default:
    let controller = Controller()
    NSApplication.shared.delegate = controller
    // An accessory app has a menu bar item but no Dock icon.
    NSApp.setActivationPolicy(.accessory)
    NSApp.run()
}
