import AppKit
import BabyControl
import BabyUpdate
import SwiftUI
import os

/// Owns the menu bar item, the leases that keep the Mac awake, and the
/// power assertions held while any lease is.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let statusItem = NSStatusBar.system.statusItem(
    withLength: NSStatusItem.squareLength)
  private let menu = NSMenu()
  private let durations = NSMenu()
  private let updateItem = NSMenuItem(
    title: "Check for Updates…", action: #selector(performUpdateAction), keyEquivalent: "")
  private let updater = Updater()
  private let presets = ActivationPresets()
  private let integrations = AgentIntegrationPreferences()
  private let log = Logger(subsystem: "com.rselbach.baby", category: "control")
  private var leases = LeaseSet()
  private var leaseItems: [NSMenuItem] = []
  private let assertions = PowerAssertionHolder(name: "Baby is keeping the Mac awake")
  private var expiryTimer: Timer?
  private var processWatchers: [Int32: any DispatchSourceProcess] = [:]
  private var server: ControlServer?
  private var settingsWindow: NSWindow?
  private var menuIsOpen = false
  private var willRelaunchForUpdate = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard startServer() else {
      NSApp.terminate(nil)
      return
    }
    durations.autoenablesItems = false
    let activateItem = NSMenuItem(title: "Activate for", action: nil, keyEquivalent: "")
    activateItem.submenu = durations
    menu.addItem(activateItem)
    menu.addItem(.separator())
    let settingsItem = NSMenuItem(
      title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
    settingsItem.target = self
    menu.addItem(settingsItem)
    if updater != nil {
      updateItem.target = self
      menu.addItem(updateItem)
    }
    menu.addItem(.separator())
    menu.addItem(
      NSMenuItem(
        title: "Quit Baby", action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q"))
    // Accessory apps show no main menu, but its key equivalents still work
    // in the settings window.
    let appMenu = NSMenu()
    let mainSettingsItem = NSMenuItem(
      title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
    mainSettingsItem.target = self
    appMenu.addItem(mainSettingsItem)
    appMenu.addItem(
      withTitle: "Quit Baby", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    let appMenuItem = NSMenuItem()
    appMenuItem.submenu = appMenu

    let editMenu = NSMenu(title: "Edit")
    for (title, action, key) in [
      ("Cut", #selector(NSText.cut(_:)), "x"),
      ("Copy", #selector(NSText.copy(_:)), "c"),
      ("Paste", #selector(NSText.paste(_:)), "v"),
      ("Select All", #selector(NSText.selectAll(_:)), "a"),
    ] {
      editMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
    }
    let editMenuItem = NSMenuItem()
    editMenuItem.submenu = editMenu

    let windowMenu = NSMenu()
    windowMenu.addItem(
      withTitle: "Close", action: #selector(NSWindow.performClose(_:)),
      keyEquivalent: "w")
    let windowMenuItem = NSMenuItem()
    windowMenuItem.submenu = windowMenu

    let mainMenu = NSMenu()
    mainMenu.addItem(appMenuItem)
    mainMenu.addItem(editMenuItem)
    mainMenu.addItem(windowMenuItem)
    NSApp.mainMenu = mainMenu
    menu.autoenablesItems = false
    menu.delegate = self
    statusItem.button?.target = self
    statusItem.button?.action = #selector(statusItemClicked)
    statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    statusItem.button?.setAccessibilityCustomActions([
      NSAccessibilityCustomAction(name: "Show Menu") { [weak self] in
        self?.showStatusMenu()
        return true
      }
    ])
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    update()
    restoreLaunchState()
    integrations.reconcileOnLaunch(helper: CommandLineTool.helper)
    updater?.start()
  }

  private func restoreLaunchState() {
    let handoff: [Lease]?
    switch RelaunchHandoff.consume() {
    case .leases(let restored):
      handoff = restored
    case .absent:
      handoff = nil
    case .stale:
      log.notice("discarded stale relaunch handoff")
      handoff = nil
    case .corrupt(let reason):
      log.error("could not read relaunch handoff: \(reason, privacy: .public)")
      handoff = nil
    }
    let state = LaunchState(
      arguments: CommandLine.arguments,
      activateOnLaunch: UserDefaults.standard.bool(forKey: SettingsKey.activateOnLaunch),
      handoff: handoff)
    switch state {
    case .handoff(let restored):
      restore(restored)
    case .leases(let data):
      do {
        restore(try ControlCoding.decoder().decode([Lease].self, from: data))
      } catch {
        log.error("could not restore leases: \(error.localizedDescription, privacy: .public)")
        presentFailure(apply())
      }
    case .awake(let deadline):
      holdForUser(until: deadline)
    case .asleep:
      break
    }
  }

  private func restore(_ restored: [Lease]) {
    var rejected: [String] = []
    leases = LeaseSet(restoring: restored, rejected: &rejected)
    for reason in rejected {
      log.error("skipped a lease while restoring: \(reason, privacy: .public)")
    }
    presentFailure(apply())
  }

  private func startServer() -> Bool {
    do {
      server = try ControlServer(url: ControlSocket.defaultURL) { [weak self] request in
        self?.handle(request) ?? ControlResponse(error: "Baby is quitting.")
      }
      return true
    } catch ControlError.alreadyRunning {
      return false
    } catch {
      log.error("control socket unavailable: \(error.localizedDescription, privacy: .public)")
      presentFailure(error)
      return false
    }
  }

  // handle answers a request from the control socket.
  private func handle(_ request: ControlRequest) -> ControlResponse {
    switch request.command {
    case .hold:
      let lease: Lease
      do {
        let now = Date()
        leases.removeFinished(now: now, isRunning: processIsRunning)
        lease = try leases.hold(request, now: now, isRunning: processIsRunning)
      } catch {
        return ControlResponse(error: error.message)
      }
      if let error = apply() {
        return ControlResponse(error: error.localizedDescription)
      }
      return ControlResponse(lease: lease)
    case .release:
      guard let id = request.id else {
        return ControlResponse(error: "Name the lease to release.")
      }
      guard id != LeaseSet.userID else {
        return ControlResponse(error: "The lease ID \"user\" is reserved for Baby's menu.")
      }
      // releasing a lease that already ended succeeds, so retries are safe
      leases.removeAll { $0.id == id }
      apply()
      return ControlResponse()
    case .status:
      apply()
      return ControlResponse(leases: leases.leases)
    }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    refreshLeaseItems()
    durations.removeAllItems()
    for minutes in [0] + presets.minutes {
      let title = minutes == 0 ? "Permanent (default)" : ActivationPresets.title(for: minutes)
      let item = NSMenuItem(
        title: title, action: #selector(activateFor(_:)), keyEquivalent: "")
      item.target = self
      item.tag = minutes * 60
      durations.addItem(item)
    }
    guard let updater else { return }
    updateItem.title = updater.state.actionTitle
    updateItem.isEnabled = updater.state.actionEnabled
  }

  func menuWillOpen(_ menu: NSMenu) {
    menuIsOpen = true
  }

  func menuDidClose(_ menu: NSMenu) {
    menuIsOpen = false
  }

  // refreshLeaseItems rebuilds the menu's lease section from the leases. It
  // runs as the menu opens and whenever the leases change while it is open.
  private func refreshLeaseItems() {
    for item in leaseItems {
      menu.removeItem(item)
    }
    leaseItems = []
    if !leases.isEmpty {
      leaseItems.append(.sectionHeader(title: "Keeping Awake For"))
      leaseItems.append(contentsOf: leases.leases.map(leaseMenuItem))
      let releaseAll = NSMenuItem(
        title: "Release All", action: #selector(releaseAllLeases), keyEquivalent: "")
      releaseAll.target = self
      leaseItems.append(releaseAll)
      leaseItems.append(.separator())
    }
    for (index, item) in leaseItems.enumerated() {
      menu.insertItem(item, at: index)
    }
  }

  // A staged update is installed on the way out, so the next launch runs it.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let updater, updater.state.needsInstallationBeforeQuit else { return .terminateNow }
    Task {
      await updater.installBeforeQuit()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  func applicationWillTerminate(_ notification: Notification) {
    if willRelaunchForUpdate {
      if updater?.state == .installed {
        do {
          try RelaunchHandoff.write(leases.leases)
        } catch {
          log.error(
            "could not write relaunch handoff: \(error.localizedDescription, privacy: .public)")
        }
      } else {
        RelaunchHandoff.remove()
      }
    }
    server?.stop()
  }

  // statusItemClicked toggles the user's lease on left click and shows the
  // menu on right, control, or option click.
  @objc private func statusItemClicked() {
    let event = NSApp.currentEvent
    let wantsMenu =
      event?.type == .rightMouseUp
      || event?.modifierFlags.intersection([.control, .option]).isEmpty == false
    guard !wantsMenu else {
      showStatusMenu()
      return
    }
    // a click never ends an agent's lease, and the user can always add
    // their own so the Mac stays awake after the agents finish
    guard leases.holdsUserLease else {
      holdForUser(until: nil)
      return
    }
    leases.removeAll { $0.id == LeaseSet.userID }
    apply()
  }

  // Attaching the menu only for this click keeps left clicks as toggles.
  private func showStatusMenu() {
    statusItem.menu = menu
    statusItem.button?.performClick(nil)
    statusItem.menu = nil
  }

  @objc private func showSettings() {
    if settingsWindow == nil {
      let window = NSWindow(
        contentViewController: NSHostingController(
          rootView: SettingsView(
            presets: presets,
            integrations: integrations,
            updater: updater,
            updateAction: { [weak self] in self?.performUpdateAction() })))
      window.title = "Baby Settings"
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.center()
      settingsWindow = window
    }
    NSApp.activate()
    settingsWindow?.makeKeyAndOrderFront(nil)
  }

  // performUpdateAction does what the update item offers: restart into a
  // staged update, open a release that can't be installed in place, or check.
  @objc private func performUpdateAction() {
    guard let updater else { return }
    switch updater.state {
    case .ready:
      Task {
        if await updater.restartToUpdate(launchArguments: {
          self.willRelaunchForUpdate = true
          do {
            try RelaunchHandoff.write(self.leases.leases)
            return ["--asleep"]
          } catch {
            self.log.error(
              "could not write relaunch handoff: \(error.localizedDescription, privacy: .public)")
            return LaunchState.relaunchArguments(for: self.leases.leases)
          }
        }) {
          NSApp.terminate(nil)
        } else {
          if willRelaunchForUpdate {
            willRelaunchForUpdate = false
            RelaunchHandoff.remove()
          }
          presentUpdateResult()
        }
      }
    case .available(_, let page):
      NSWorkspace.shared.open(page)
    default:
      Task {
        await updater.check()
        presentUpdateResult()
      }
    }
  }

  private func presentUpdateResult() {
    guard let updater else { return }
    let alert = NSAlert()
    switch updater.state {
    case .upToDate:
      alert.messageText = "Baby is up to date."
      alert.informativeText = "You're running Baby \(updater.version) (\(updater.build))."
    case .ready(let version):
      alert.messageText = "Baby \(version) is ready to install."
      alert.informativeText = "Baby will restart to finish updating."
      alert.addButton(withTitle: "Restart Now")
      alert.addButton(withTitle: "Later")
    case .available(let version, _):
      alert.messageText = "Baby \(version) is available."
      alert.informativeText =
        "Baby can't update itself where it is. Download the new version and move it to Applications."
      alert.addButton(withTitle: "Download")
      alert.addButton(withTitle: "Later")
    case .failed(let reason), .stranded(let reason):
      alert.messageText = "Baby couldn't update."
      alert.informativeText = reason
      alert.alertStyle = .warning
    case .requiresNewerOS:
      alert.messageText = "Baby can't update."
      alert.informativeText = updater.state.caption ?? ""
    default:
      return
    }
    NSApp.activate()
    guard alert.runModal() == .alertFirstButtonReturn, alert.buttons.count == 2 else {
      return
    }
    performUpdateAction()
  }

  @objc private func releaseAllLeases() {
    leases.removeAll { _ in true }
    apply()
  }

  @objc private func activateFor(_ sender: NSMenuItem) {
    holdForUser(
      until: sender.tag == 0 ? nil : Date().addingTimeInterval(TimeInterval(sender.tag)))
  }

  @objc private func releaseLease(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    leases.removeAll { $0.id == id }
    apply()
  }

  @objc private func didWake() {
    // timers don't count time asleep, so deadlines may have passed
    apply()
  }

  private func holdForUser(until deadline: Date?) {
    if let deadline, deadline <= Date() { return }
    do {
      try leases.hold(Lease(id: LeaseSet.userID, label: "You", deadline: deadline))
      presentFailure(apply())
    } catch {
      presentFailure(error)
    }
  }

  private func presentFailure(_ error: (any Error)?) {
    guard let error else { return }
    NSApp.activate()
    NSAlert(error: error).runModal()
  }

  // apply drops finished leases, then makes the power assertions, the expiry
  // timer, the process watchers, and the menu bar item match the rest. If
  // macOS refuses an assertion, it ends every lease and returns why.
  @discardableResult
  private func apply() -> (any Error)? {
    leases.removeFinished(now: Date(), isRunning: processIsRunning)
    var failure: (any Error)?
    do {
      try assertions.hold(leases.powerAssertions)
    } catch {
      leases.removeAll { _ in true }
      // releasing never fails
      try? assertions.hold([])
      failure = error
    }
    scheduleExpiry()
    watchProcesses()
    update()
    return failure
  }

  private func scheduleExpiry() {
    expiryTimer?.invalidate()
    expiryTimer = nil
    guard let deadline = leases.nextDeadline else { return }
    let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.apply()
        return
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    expiryTimer = timer
  }

  // watchProcesses ends a lease as soon as its process exits.
  private func watchProcesses() {
    let pids = Set(leases.leases.compactMap(\.pid))
    for (pid, watcher) in processWatchers where !pids.contains(pid) {
      watcher.cancel()
      processWatchers[pid] = nil
    }
    for pid in pids where processWatchers[pid] == nil {
      let watcher = DispatchSource.makeProcessSource(
        identifier: pid, eventMask: .exit, queue: .main)
      watcher.setEventHandler { [weak self] in
        MainActor.assumeIsolated { self?.processExited(pid) }
      }
      watcher.resume()
      processWatchers[pid] = watcher
      // a process that exited before the watcher started never reports it
      if !processIsRunning(pid) {
        DispatchQueue.main.async { [weak self] in self?.processExited(pid) }
      }
    }
  }

  // processExited ends the leases tied to pid. It can't rely on
  // removeFinished: an exited process stays visible until its parent reaps it.
  private func processExited(_ pid: Int32) {
    leases.removeAll { $0.pid == pid }
    apply()
  }

  private func leaseMenuItem(_ lease: Lease) -> NSMenuItem {
    var title = lease.label
    if let deadline = lease.deadline {
      title += " — until \(Self.describe(deadline))"
    }
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    let submenu = NSMenu()
    submenu.autoenablesItems = false
    if let pid = lease.pid {
      let detail = NSMenuItem(title: "While process \(pid) runs", action: nil, keyEquivalent: "")
      detail.isEnabled = false
      submenu.addItem(detail)
    }
    let release = NSMenuItem(
      title: "Release", action: #selector(releaseLease(_:)), keyEquivalent: "")
    release.target = self
    release.representedObject = lease.id
    submenu.addItem(release)
    item.submenu = submenu
    return item
  }

  // describe names a deadline by its time, adding the date unless it's today.
  private static func describe(_ deadline: Date) -> String {
    guard Calendar.current.isDateInToday(deadline) else {
      return deadline.formatted(date: .abbreviated, time: .shortened)
    }
    return deadline.formatted(date: .omitted, time: .shortened)
  }

  private func update() {
    guard let button = statusItem.button else { return }
    let indicator = leases.indicator
    var image = NSImage(named: indicator == .asleep ? "baby-off" : "baby-on")
    image?.isTemplate = true
    if indicator == .awakeForOthers {
      image = image.map(Self.faded)
    }
    image?.accessibilityDescription =
      switch indicator {
      case .asleep: "Sleep allowed"
      case .awakeForUser: "Sleep prevented"
      case .awakeForOthers: "Sleep prevented by other apps"
      }
    button.image = image
    button.toolTip = toolTip
    // an agent can take or release a lease while the user reads the menu
    if menuIsOpen { refreshLeaseItems() }
  }

  // faded draws a template image at half strength. The result is still a
  // template, so it follows the menu bar's appearance.
  private static func faded(_ template: NSImage) -> NSImage {
    let image = NSImage(size: template.size, flipped: false) { rect in
      template.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.5)
      return true
    }
    image.isTemplate = true
    return image
  }

  private var toolTip: String {
    let others = leases.leases.filter { $0.id != LeaseSet.userID }.map(\.label)
    guard others.isEmpty else {
      let holders = (leases.holdsUserLease ? ["you"] : []) + others
      return "Baby: keeping your Mac awake for \(holders.formatted(.list(type: .and)))"
    }
    guard let user = leases.leases.first else { return "Baby: sleep allowed" }
    guard let deadline = user.deadline else { return "Baby: keeping your Mac awake" }
    return "Baby: keeping your Mac awake until \(Self.describe(deadline))"
  }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
