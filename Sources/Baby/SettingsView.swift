import AppKit
import BabyIntegrations
import BabyUpdate
import ServiceManagement
import SwiftUI

/// UserDefaults keys for Baby's settings.
enum SettingsKey {
  /// Whether Baby starts preventing sleep as soon as it launches.
  static let activateOnLaunch = "activateOnLaunch"
  /// Whether Baby installs lifecycle hooks/plugins for detected coding agents.
  static let agentIntegrations = "agentIntegrations"
  /// Agent identifiers explicitly opted out by the user.
  static let excludedAgents = "excludedAgents"
}

/// Top-level sections in the Settings window toolbar.
enum SettingsTab: String, CaseIterable {
  case general
  case presets
  case integrations

  var title: String {
    switch self {
    case .general: "General"
    case .presets: "Presets"
    case .integrations: "Integrations"
    }
  }

  var symbolName: String {
    switch self {
    case .general: "gearshape"
    case .presets: "timer"
    case .integrations: "terminal"
    }
  }

  var toolbarIdentifier: NSToolbarItem.Identifier {
    NSToolbarItem.Identifier("com.rselbach.baby.settings.\(rawValue)")
  }

  static func available(hasHelper: Bool) -> [SettingsTab] {
    hasHelper ? [.general, .presets, .integrations] : [.general, .presets]
  }
}

/// Shared selection state between the AppKit preference toolbar and SwiftUI content.
@MainActor
@Observable
final class SettingsTabSelection {
  var selected: SettingsTab = .general
}

/// Owns the Settings window and its native macOS Preferences toolbar.
@MainActor
final class SettingsWindowController: NSObject, NSToolbarDelegate {
  let window: NSWindow
  let selection = SettingsTabSelection()
  let tabs: [SettingsTab]
  private let toolbar: NSToolbar

  init(
    presets: ActivationPresets,
    integrations: AgentIntegrationPreferences,
    updater: Updater?,
    helper: URL? = CommandLineTool.helper,
    updateAction: @escaping @MainActor () -> Void
  ) {
    let availableTabs = SettingsTab.available(hasHelper: helper != nil)
    self.tabs = availableTabs

    let hosting = NSHostingController(
      rootView: SettingsView(
        selection: selection,
        presets: presets,
        integrations: integrations,
        updater: updater,
        helper: helper,
        updateAction: updateAction))
    let window = NSWindow(contentViewController: hosting)
    window.title = "Baby Settings"
    window.styleMask = [.titled, .closable]
    window.toolbarStyle = .preference
    window.isReleasedWhenClosed = false
    self.window = window

    let toolbar = NSToolbar(identifier: "com.rselbach.baby.settings.toolbar")
    toolbar.allowsUserCustomization = false
    toolbar.autosavesConfiguration = false
    toolbar.displayMode = .iconAndLabel
    self.toolbar = toolbar

    super.init()
    toolbar.delegate = self
    toolbar.selectedItemIdentifier = selection.selected.toolbarIdentifier
    window.toolbar = toolbar
    window.center()
  }

  func show() {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }

  func select(_ tab: SettingsTab) {
    guard tabs.contains(tab) else { return }
    selection.selected = tab
    toolbar.selectedItemIdentifier = tab.toolbarIdentifier
  }

  @objc private func toolbarItemClicked(_ sender: NSToolbarItem) {
    guard let tab = tabs.first(where: { $0.toolbarIdentifier == sender.itemIdentifier }) else {
      return
    }
    select(tab)
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    tabs.map(\.toolbarIdentifier)
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    tabs.map(\.toolbarIdentifier)
  }

  func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    tabs.map(\.toolbarIdentifier)
  }

  func toolbar(
    _ toolbar: NSToolbar,
    itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    guard let tab = tabs.first(where: { $0.toolbarIdentifier == itemIdentifier }) else {
      return nil
    }
    let item = NSToolbarItem(itemIdentifier: itemIdentifier)
    item.label = tab.title
    item.paletteLabel = tab.title
    item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
    item.target = self
    item.action = #selector(toolbarItemClicked(_:))
    return item
  }
}

/// The settings window content.
struct SettingsView: View {
  /// Active toolbar tab shared with `SettingsWindowController`.
  let selection: SettingsTabSelection
  /// Saved durations shared with the activation menu.
  let presets: ActivationPresets
  /// Coding agent integration settings and sync state.
  let integrations: AgentIntegrationPreferences
  /// The updater, or nil for builds that never update.
  let updater: Updater?
  /// Bundled `baby` CLI helper, or nil outside an app bundle.
  let helper: URL?
  /// Runs the updater's current action, such as checking or restarting.
  let updateAction: @MainActor () -> Void
  @Environment(\.colorScheme) private var colorScheme
  @AppStorage(SettingsKey.activateOnLaunch) private var activateOnLaunch = false
  @State private var loginStatus = SMAppService.mainApp.status
  @State private var loginError: String?
  @State private var presetMinutes = ""
  @State private var toolInstalled = false
  @State private var toolError: String?

  var body: some View {
    Group {
      switch selection.selected {
      case .general:
        generalTab
      case .presets:
        presetsTab
      case .integrations:
        if let helper {
          integrationsTab(helper)
        } else {
          generalTab
        }
      }
    }
    .padding(20)
    .frame(width: 460, alignment: .leading)
    .onAppear(perform: refreshState)
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in
      refreshState()
    }
    .onChange(of: selection.selected) {
      refreshState()
    }
  }

  private func refreshState() {
    loginStatus = SMAppService.mainApp.status
    if let helper {
      integrations.refresh(helper: helper)
      toolInstalled = CommandLineTool.isInstalled(helper)
    }
  }

  private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 0, content: content)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(
            colorScheme == .dark
              ? Color.white.opacity(0.055)
              : Color(nsColor: .controlBackgroundColor))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
      )
  }

  private var generalTab: some View {
    VStack(alignment: .leading, spacing: 14) {
      card {
        VStack(alignment: .leading, spacing: 8) {
          option(
            "Start at Login",
            detail: "Automatically opens Baby when you log in.",
            isOn: Binding(
              get: { loginStatus == .enabled || loginStatus == .requiresApproval },
              set: setStartAtLogin))
          if loginStatus == .requiresApproval {
            Button("Approve in Login Items…") {
              SMAppService.openSystemSettingsLoginItems()
            }
            .padding(.leading, 20)
          }
          if let loginError {
            Text(loginError)
              .font(.callout)
              .foregroundStyle(.red)
              .padding(.leading, 20)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .padding(14)
        Divider()
        option(
          "Activate on Launch",
          detail: "Immediately starts preventing sleep when Baby opens.",
          isOn: $activateOnLaunch)
          .padding(14)
      }
      if let updater {
        updates(updater)
      }
    }
  }

  private var presetsTab: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Choose these durations from Activate for.")
        .font(.callout)
        .foregroundStyle(.secondary)
      card {
        if presets.minutes.isEmpty {
          Text("No temporary presets. Add one below.")
            .foregroundStyle(.secondary)
            .padding(14)
        } else if presets.minutes.count <= 8 {
          presetRows
        } else {
          ScrollView {
            presetRows
          }
          .frame(height: 264)
        }
      }
      HStack {
        TextField("Minutes", text: $presetMinutes)
          .textFieldStyle(.roundedBorder)
          .frame(width: 110)
          .accessibilityLabel("Preset duration in minutes")
          .onSubmit(addPreset)
        Button("Add", action: addPreset)
          .disabled(minutesToAdd == nil)
      }
      if !presetMinutes.isEmpty, minutesToAdd == nil {
        Text(presetFeedback)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var presetRows: some View {
    VStack(spacing: 0) {
      ForEach(Array(presets.minutes.enumerated()), id: \.element) { index, minutes in
        if index > 0 {
          Divider()
        }
        HStack {
          Text(ActivationPresets.title(for: minutes))
          Spacer()
          Button {
            presets.remove(minutes: minutes)
          } label: {
            Image(systemName: "minus.circle")
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("Remove \(ActivationPresets.title(for: minutes)) preset")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
      }
    }
  }

  private var parsedMinutes: Int? {
    guard let minutes = Int(presetMinutes.trimmingCharacters(in: .whitespacesAndNewlines)),
      (1...ActivationPresets.maximumMinutes).contains(minutes)
    else {
      return nil
    }
    return minutes
  }

  private var minutesToAdd: Int? {
    guard let minutes = parsedMinutes, !presets.minutes.contains(minutes) else { return nil }
    return minutes
  }

  private var presetFeedback: String {
    if parsedMinutes != nil {
      return "This preset already exists."
    }
    return "Enter whole minutes between 1 and \(ActivationPresets.maximumMinutes)."
  }

  private func addPreset() {
    guard let minutes = minutesToAdd else { return }
    presets.add(minutes: minutes)
    presetMinutes = ""
  }

  private func integrationsTab(_ helper: URL) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      codingAgents(helper)
      commandLineTool(helper)
    }
  }

  private func codingAgents(_ helper: URL) -> some View {
    card {
      VStack(alignment: .leading, spacing: 8) {
        option(
          "Integrate with available agents",
          detail: "Installs hooks for supported agents so your Mac stays awake while they work.",
          isOn: Binding(
            get: { integrations.enabled },
            set: { integrations.setEnabled($0, helper: helper) }))
        Text(agentSummary)
          .font(.callout)
          .foregroundStyle(.secondary)
          .padding(.leading, 20)
          .fixedSize(horizontal: false, vertical: true)
        if integrations.installedAgents.contains(.codex) {
          Text("Codex may ask you to review and trust new hooks via /hooks.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.leading, 20)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let generalError = integrations.generalError {
          Text(generalError)
            .font(.callout)
            .foregroundStyle(.red)
            .padding(.leading, 20)
            .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(Agent.allCases) { agent in
          if let message = integrations.failures[agent] {
            Text("\(agent.displayName): \(message)")
              .font(.callout)
              .foregroundStyle(.red)
              .padding(.leading, 20)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(14)
      Divider()
      ForEach(Array(integrations.statuses.enumerated()), id: \.element.agent) { index, status in
        if index > 0 {
          Divider()
            .padding(.leading, 14)
        }
        HStack {
          Toggle(
            status.agent.displayName,
            isOn: Binding(
              get: { !integrations.excluded.contains(status.agent) },
              set: { integrations.setIncluded($0, for: status.agent, helper: helper) })
          )
          .toggleStyle(.checkbox)
          .disabled(!integrations.enabled || !status.detected)
          Spacer()
          Text(agentBadge(for: status))
            .font(.callout)
            .foregroundStyle(isAgentActive(status) ? Color.accentColor : .secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
      }
    }
  }

  private var agentSummary: String {
    let installed = integrations.installedAgents.map(\.displayName)
    let detected = integrations.detectedAgents.map(\.displayName)
    if integrations.enabled {
      if !installed.isEmpty {
        return "Active for \(installed.formatted(.list(type: .and)))."
      }
      if !detected.isEmpty {
        return "No detected agents are selected."
      }
      return "No supported coding agents found on this Mac."
    }
    if !detected.isEmpty {
      return "Detected \(detected.formatted(.list(type: .and)))."
    }
    let all = Agent.allCases.map(\.displayName)
    return "Supports \(all.formatted(.list(type: .and)))."
  }

  private func agentBadge(for status: AgentStatus) -> String {
    if !status.detected { return "Not detected" }
    if !integrations.enabled { return "Detected" }
    if integrations.excluded.contains(status.agent) { return "Excluded" }
    return status.installed ? "Active" : "Pending"
  }

  private func isAgentActive(_ status: AgentStatus) -> Bool {
    status.detected && integrations.enabled && !integrations.excluded.contains(status.agent)
      && status.installed
  }

  private func commandLineTool(_ helper: URL) -> some View {
    card {
      VStack(alignment: .leading, spacing: 10) {
        Text("Command line tool")
          .font(.headline)
        Text("Lets agents and scripts keep your Mac awake, as in `baby run make test`.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("Install") {
            do {
              try CommandLineTool.install(helper)
              toolError = nil
            } catch {
              toolError = error.localizedDescription
            }
            toolInstalled = CommandLineTool.isInstalled(helper)
          }
          .disabled(toolInstalled)
          Text(toolInstalled ? "Installed in ~/.local/bin" : "Adds baby to ~/.local/bin")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        // macOS doesn't put ~/.local/bin on PATH, and Baby can't see the
        // shell's PATH to tell whether the user already has
        Text(
          """
          If your shell can't find baby, add ~/.local/bin to your PATH, as in \
          `export PATH="$HOME/.local/bin:$PATH"` in ~/.zshrc.
          """
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        if let toolError {
          Text(toolError)
            .font(.callout)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(14)
    }
  }

  private func updates(_ updater: Updater) -> some View {
    @Bindable var updater = updater
    return card {
      Toggle("Check for updates automatically", isOn: $updater.automaticChecks)
        .toggleStyle(.checkbox)
        .padding(14)
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Button(updater.state.actionTitle, action: updateAction)
            .disabled(!updater.state.actionEnabled)
          Spacer()
          Text("Version \(updater.version) (\(updater.build))")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        if let caption = updater.state.caption {
          Text(caption)
            .font(.callout)
            .foregroundStyle(updater.state.isProblem ? .orange : .secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(14)
    }
  }

  private func option(_ title: String, detail: String, isOn: Binding<Bool>)
    -> some View
  {
    VStack(alignment: .leading, spacing: 4) {
      Toggle(title, isOn: isOn)
        .toggleStyle(.checkbox)
      Text(detail)
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.leading, 20)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  // setStartAtLogin registers or removes Baby as a login item.
  private func setStartAtLogin(_ enabled: Bool) {
    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      loginError = nil
    } catch {
      loginError = error.localizedDescription
    }
    loginStatus = SMAppService.mainApp.status
  }
}
