import BabyIntegrations
import Foundation
import Observation
import os

/// Persists the user's coding-agent integration toggle and per-agent
/// exclusions, and synchronizes hooks/plugins on demand and at launch.
@MainActor
@Observable
final class AgentIntegrationPreferences {
  private let defaults: UserDefaults
  private let environment: AgentEnvironment
  private let log = Logger(subsystem: "com.rselbach.baby", category: "integrations")

  private(set) var enabled: Bool
  private(set) var excluded: Set<Agent>
  private(set) var statuses: [AgentStatus] = []
  private(set) var failures: [Agent: String] = [:]
  private(set) var generalError: String?

  init(
    defaults: UserDefaults = .standard,
    environment: AgentEnvironment = AgentEnvironment()
  ) {
    self.defaults = defaults
    self.environment = environment
    self.enabled = defaults.bool(forKey: SettingsKey.agentIntegrations)
    let rawExcluded = defaults.stringArray(forKey: SettingsKey.excludedAgents) ?? []
    self.excluded = Set(rawExcluded.compactMap(Agent.init(rawValue:)))
  }

  var detectedAgents: [Agent] {
    statuses.filter(\.detected).map(\.agent)
  }

  var installedAgents: [Agent] {
    statuses.filter(\.installed).map(\.agent)
  }

  /// Inspects current agent statuses and, when integrations are enabled,
  /// reconciles installed hooks so newly installed agents or a moved Baby.app
  /// stay up to date.
  func refresh(helper: URL) {
    if enabled {
      reconcile(helper: helper)
    } else {
      statuses = AgentIntegrations.statuses(helper: helper, in: environment)
      failures = [:]
      generalError = nil
    }
  }

  /// Called once at app startup so hooks stay in sync when enabled.
  func reconcileOnLaunch(helper: URL?) {
    guard enabled, let helper, !AgentIntegrations.isTemporary(helper) else { return }
    let report = AgentIntegrations.sync(
      enabled: true, helper: helper, excluded: excluded, in: environment)
    statuses = report.statuses
    failures = report.failures
    for (agent, message) in report.failures {
      log.error(
        "could not sync \(agent.displayName, privacy: .public) integration: \(message, privacy: .public)"
      )
    }
  }

  /// Enables or disables all coding-agent integrations.
  func setEnabled(_ newValue: Bool, helper: URL) {
    if newValue, AgentIntegrations.isTemporary(helper) {
      enabled = false
      defaults.set(false, forKey: SettingsKey.agentIntegrations)
      generalError = """
        Baby is running from a disk image or a temporary copy. Move Baby to \
        your Applications folder, then enable coding agent integrations.
        """
      statuses = AgentIntegrations.statuses(helper: helper, in: environment)
      return
    }
    enabled = newValue
    defaults.set(newValue, forKey: SettingsKey.agentIntegrations)
    generalError = nil
    reconcile(helper: helper)
  }

  /// Toggles whether a single agent is included when integrations are enabled.
  func setIncluded(_ included: Bool, for agent: Agent, helper: URL) {
    if included {
      excluded.remove(agent)
    } else {
      excluded.insert(agent)
    }
    defaults.set(excluded.map(\.rawValue).sorted(), forKey: SettingsKey.excludedAgents)
    if enabled {
      reconcile(helper: helper)
    } else {
      statuses = AgentIntegrations.statuses(helper: helper, in: environment)
    }
  }

  private func reconcile(helper: URL) {
    if enabled, AgentIntegrations.isTemporary(helper) {
      generalError = """
        Baby is running from a disk image or a temporary copy. Move Baby to \
        your Applications folder to update coding agent integrations.
        """
      statuses = AgentIntegrations.statuses(helper: helper, in: environment)
      return
    }
    generalError = nil
    let report = AgentIntegrations.sync(
      enabled: enabled, helper: helper, excluded: excluded, in: environment)
    statuses = report.statuses
    failures = report.failures
  }
}
