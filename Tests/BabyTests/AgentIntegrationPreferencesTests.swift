import BabyIntegrations
import Foundation
import Testing

@testable import Baby

@MainActor
@Test func integrationPreferencesPersistAndSync() throws {
  let root = FileManager.default.temporaryDirectory
    .appending(path: "baby-prefs-\(UUID().uuidString)", directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }

  let home = root.appending(path: "home", directoryHint: .isDirectory)
  let apps = root.appending(path: "Applications", directoryHint: .isDirectory)
  let helper = apps.appending(components: "Baby.app", "Contents", "Helpers", "baby")
  try FileManager.default.createDirectory(
    at: home.appending(path: ".claude"), withIntermediateDirectories: true)
  try FileManager.default.createDirectory(
    at: home.appending(components: ".pi", "agent"), withIntermediateDirectories: true)

  let suite = "com.rselbach.baby.tests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }

  let env = AgentEnvironment(
    homeDirectory: home, applicationsDirectory: apps, systemBinaryDirectories: [], environment: [:])
  let prefs = AgentIntegrationPreferences(defaults: defaults, environment: env)

  prefs.refresh(helper: helper)
  #expect(!prefs.enabled)
  #expect(Set(prefs.detectedAgents) == [.claude, .pi])
  #expect(prefs.installedAgents.isEmpty)

  prefs.setEnabled(true, helper: helper)
  #expect(prefs.enabled)
  #expect(Set(prefs.installedAgents) == [.claude, .pi])
  #expect(prefs.failures.isEmpty)

  // Excluding Pi removes Pi's extension while keeping Claude active.
  prefs.setIncluded(false, for: .pi, helper: helper)
  #expect(prefs.installedAgents == [.claude])
  #expect(!AgentIntegrations.isInstalled(.pi, helper: helper, in: env))

  // A freshly loaded instance remembers enabled + exclusions and reconciles on launch
  // when a new agent appears.
  try FileManager.default.createDirectory(
    at: home.appending(components: ".config", "opencode"), withIntermediateDirectories: true)
  let reloaded = AgentIntegrationPreferences(defaults: defaults, environment: env)
  #expect(reloaded.enabled)
  #expect(reloaded.excluded == [.pi])
  reloaded.reconcileOnLaunch(helper: helper)
  #expect(Set(reloaded.installedAgents) == [.claude, .opencode])

  // Turning off removes all Baby-managed integrations.
  reloaded.setEnabled(false, helper: helper)
  #expect(reloaded.installedAgents.isEmpty)
}

@MainActor
@Test func integrationPreferencesRefuseTemporaryHelper() throws {
  let root = FileManager.default.temporaryDirectory
    .appending(path: "baby-prefs-tmp-\(UUID().uuidString)", directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }

  let suite = "com.rselbach.baby.tests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }

  let env = AgentEnvironment(
    homeDirectory: root, applicationsDirectory: root, systemBinaryDirectories: [], environment: [:])
  let prefs = AgentIntegrationPreferences(defaults: defaults, environment: env)
  let translocated = root.appending(
    path: "AppTranslocation/1234/d/Baby.app/Contents/Helpers/baby")

  prefs.setEnabled(true, helper: translocated)
  #expect(!prefs.enabled)
  #expect(prefs.generalError != nil)
}
