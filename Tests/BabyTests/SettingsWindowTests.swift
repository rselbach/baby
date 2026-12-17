import AppKit
import BabyIntegrations
import Foundation
import Testing

@testable import Baby

@MainActor
@Test func availableTabsDependOnHelper() {
  #expect(SettingsTab.available(hasHelper: true) == [.general, .presets, .integrations])
  #expect(SettingsTab.available(hasHelper: false) == [.general, .presets])
}

@MainActor
@Test func windowControllerConfiguresPreferenceToolbarAndSelection() throws {
  _ = NSApplication.shared

  let root = FileManager.default.temporaryDirectory
    .appending(path: "baby-settings-\(UUID().uuidString)", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let suite = "BabyTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }

  let env = AgentEnvironment(
    homeDirectory: root, applicationsDirectory: root, systemBinaryDirectories: [], environment: [:])
  let presets = ActivationPresets(defaults: defaults)
  let integrations = AgentIntegrationPreferences(defaults: defaults, environment: env)

  let withoutHelper = SettingsWindowController(
    presets: presets,
    integrations: integrations,
    updater: nil,
    helper: nil,
    updateAction: {})
  defer { withoutHelper.window.close() }
  #expect(withoutHelper.window.title == "Baby Settings")
  #expect(withoutHelper.window.toolbarStyle == .preference)
  #expect(
    withoutHelper.toolbarSelectableItemIdentifiers(try #require(withoutHelper.window.toolbar))
      == [SettingsTab.general.toolbarIdentifier, SettingsTab.presets.toolbarIdentifier])

  withoutHelper.select(.presets)
  #expect(withoutHelper.selection.selected == .presets)
  #expect(
    withoutHelper.window.toolbar?.selectedItemIdentifier == SettingsTab.presets.toolbarIdentifier)

  withoutHelper.select(.integrations)
  #expect(withoutHelper.selection.selected == .presets)
  #expect(
    withoutHelper.window.toolbar?.selectedItemIdentifier == SettingsTab.presets.toolbarIdentifier)

  let helper = URL(filePath: "/Applications/Baby.app/Contents/Helpers/baby")
  let withHelper = SettingsWindowController(
    presets: presets,
    integrations: integrations,
    updater: nil,
    helper: helper,
    updateAction: {})
  defer { withHelper.window.close() }
  #expect(
    withHelper.toolbarSelectableItemIdentifiers(try #require(withHelper.window.toolbar))
      == [
        SettingsTab.general.toolbarIdentifier,
        SettingsTab.presets.toolbarIdentifier,
        SettingsTab.integrations.toolbarIdentifier,
      ])

  withHelper.select(.integrations)
  #expect(withHelper.selection.selected == .integrations)
  #expect(
    withHelper.window.toolbar?.selectedItemIdentifier
      == SettingsTab.integrations.toolbarIdentifier)
}
