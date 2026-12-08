import AppKit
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

  let suite = "BabyTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }

  let presets = ActivationPresets(defaults: defaults)
  let integrations = AgentIntegrationPreferences(defaults: defaults)

  let withoutHelper = SettingsWindowController(
    presets: presets,
    integrations: integrations,
    updater: nil,
    helper: nil,
    updateAction: {})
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
