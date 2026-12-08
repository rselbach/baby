import Foundation
import Testing

@testable import BabyIntegrations

private func makeTempEnv() throws -> (root: URL, env: AgentEnvironment, helper: URL) {
  let root = FileManager.default.temporaryDirectory
    .appending(path: "baby-integrations-\(UUID().uuidString)", directoryHint: .isDirectory)
  let home = root.appending(path: "home", directoryHint: .isDirectory)
  let apps = root.appending(path: "Applications", directoryHint: .isDirectory)
  let bin = root.appending(path: "bin", directoryHint: .isDirectory)
  let helper = apps.appending(components: "Baby.app", "Contents", "Helpers", "baby")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
  let env = AgentEnvironment(
    homeDirectory: home,
    applicationsDirectory: apps,
    systemBinaryDirectories: [],
    environment: ["PATH": bin.path])
  return (root, env, helper)
}

@Test func quotesShellCommandsAndRecognizesBabyHooks() {
  let helper = URL(filePath: "/Users/troy/Troy's Apps/Baby.app/Contents/Helpers/baby")
  let cmd = HookConvention.shellCommand(helper: helper, action: .hold, agent: .claude)
  #expect(cmd.contains("Troy'\\''s Apps"))
  #expect(cmd.hasSuffix("|| true"))
  #expect(HookConvention.isBabyHookCommand(cmd))
  #expect(!HookConvention.isBabyHookCommand("echo greendale"))
}

@Test func buildsValidBoundedLeaseIDsAndLabels() {
  let short = HookConvention.leaseID(
    explicitID: nil,
    agentIdentifier: "antigravity",
    sessionID: "ec33ebf9-0cba-4100-8142-c61503f6c587",
    pid: 4242)
  #expect(short == "antigravity-ec33ebf9-0cba-4100-8142-c61503f6c587")

  let longSession = String(repeating: "greendale-", count: 12) + "troy"
  let bounded1 = HookConvention.leaseID(
    explicitID: nil, agentIdentifier: "claude", sessionID: longSession, pid: 100)
  let bounded2 = HookConvention.leaseID(
    explicitID: nil, agentIdentifier: "claude", sessionID: longSession, pid: 100)
  let boundedOther = HookConvention.leaseID(
    explicitID: nil, agentIdentifier: "claude", sessionID: longSession + "-abed", pid: 100)
  #expect(bounded1.count <= 64)
  #expect(bounded1 == bounded2)
  #expect(bounded1 != boundedOther)

  let sanitized = HookConvention.leaseID(
    explicitID: nil, agentIdentifier: "opencode", sessionID: "sess/with:spaces & chars!", pid: 99)
  #expect(sanitized == "opencode-sess-with-spaces-chars")

  let reserved = HookConvention.leaseID(
    explicitID: "user", agentIdentifier: nil, sessionID: nil, pid: nil)
  #expect(reserved != "user")

  let pidFallback = HookConvention.leaseID(
    explicitID: nil, agentIdentifier: "codex", sessionID: nil, pid: 777)
  #expect(pidFallback == "codex-777")

  #expect(
    HookConvention.leaseLabel(
      explicitLabel: nil, agentIdentifier: "claude", sessionID: "abcdef1234567890")
      == "Claude Code (abcdef123456)")
  #expect(
    HookConvention.leaseLabel(explicitLabel: nil, agentIdentifier: "pi", sessionID: nil) == "Pi")
  #expect(
    HookConvention.leaseLabel(explicitLabel: "Study Group", agentIdentifier: "pi", sessionID: nil)
      == "Study Group")
}

@Test func detectsOnlyPresentAgents() throws {
  let (root, env, _) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  for agent in Agent.allCases {
    #expect(!AgentIntegrations.isDetected(agent, in: env))
  }

  try FileManager.default.createDirectory(
    at: env.homeDirectory.appending(path: ".claude"), withIntermediateDirectories: true)
  try FileManager.default.createDirectory(
    at: env.applicationsDirectory.appending(path: "Antigravity.app"),
    withIntermediateDirectories: true)
  let piBin = root.appending(components: "bin", "pi")
  try Data("#!/bin/sh\n".utf8).write(to: piBin)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: piBin.path)

  #expect(AgentIntegrations.isDetected(.claude, in: env))
  #expect(AgentIntegrations.isDetected(.antigravity, in: env))
  #expect(AgentIntegrations.isDetected(.pi, in: env))
  #expect(!AgentIntegrations.isDetected(.codex, in: env))
  #expect(!AgentIntegrations.isDetected(.copilot, in: env))
  #expect(!AgentIntegrations.isDetected(.opencode, in: env))

  // Copilot CLI is detected via ~/.copilot, COPILOT_HOME, or a `copilot` binary.
  let copilotHome = env.homeDirectory.appending(path: ".copilot")
  try FileManager.default.createDirectory(at: copilotHome, withIntermediateDirectories: true)
  #expect(AgentIntegrations.isDetected(.copilot, in: env))
  try FileManager.default.removeItem(at: copilotHome)
  #expect(!AgentIntegrations.isDetected(.copilot, in: env))

  let copilotBin = root.appending(components: "bin", "copilot")
  try Data("#!/bin/sh\n".utf8).write(to: copilotBin)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copilotBin.path)
  #expect(AgentIntegrations.isDetected(.copilot, in: env))

  let customCopilotHome = root.appending(path: "custom-copilot", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: customCopilotHome, withIntermediateDirectories: true)
  let customEnv = AgentEnvironment(
    homeDirectory: env.homeDirectory,
    applicationsDirectory: env.applicationsDirectory,
    systemBinaryDirectories: [],
    environment: ["COPILOT_HOME": customCopilotHome.path])
  #expect(AgentIntegrations.isDetected(.copilot, in: customEnv))
}

@Test func installsUpdatesAndUninstallsAntigravityPreservingOtherHooks() throws {
  let (root, env, helper) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  let hooksURL = AgentIntegrations.configURL(for: .antigravity, in: env)
  try FileManager.default.createDirectory(
    at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
  let existing = """
    {
      "greendale-lint": {
        "Stop": [
          {
            "command": "./lint.sh",
            "type": "command"
          }
        ]
      }
    }
    """
  try Data(existing.utf8).write(to: hooksURL)

  try AgentIntegrations.install(.antigravity, helper: helper, in: env)
  #expect(AgentIntegrations.isInstalled(.antigravity, helper: helper, in: env))

  let json = try ConfigFiles.readJSONObject(at: hooksURL)
  #expect(json["greendale-lint"] != nil)
  #expect(json["baby"] != nil)

  // Moving Baby.app updates the hook cleanly.
  let movedHelper = root.appending(components: "Other", "Baby.app", "Contents", "Helpers", "baby")
  #expect(!AgentIntegrations.isInstalled(.antigravity, helper: movedHelper, in: env))
  try AgentIntegrations.install(.antigravity, helper: movedHelper, in: env)
  #expect(AgentIntegrations.isInstalled(.antigravity, helper: movedHelper, in: env))

  // Uninstalling removes only "baby".
  try AgentIntegrations.uninstall(.antigravity, in: env)
  #expect(!AgentIntegrations.isInstalled(.antigravity, helper: movedHelper, in: env))
  let after = try ConfigFiles.readJSONObject(at: hooksURL)
  #expect(after["greendale-lint"] != nil)
  #expect(after["baby"] == nil)
}

@Test func installsAndUninstallsClaudePreservingExistingSettingsAndHooks() throws {
  let (root, env, helper) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  let settingsURL = AgentIntegrations.configURL(for: .claude, in: env)
  try FileManager.default.createDirectory(
    at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
  let existing = """
    {
      "theme": "dark",
      "hooks": {
        "Stop": [
          {
            "matcher": "",
            "hooks": [
              { "type": "command", "command": "echo troy-done" }
            ]
          }
        ]
      }
    }
    """
  try Data(existing.utf8).write(to: settingsURL)

  try AgentIntegrations.install(.claude, helper: helper, in: env)
  #expect(AgentIntegrations.isInstalled(.claude, helper: helper, in: env))

  // Re-installing is idempotent and does not duplicate entries.
  try AgentIntegrations.install(.claude, helper: helper, in: env)
  let parsed = try ConfigFiles.readJSONObject(at: settingsURL)
  #expect(parsed["theme"] as? String == "dark")
  let hooks = try #require(parsed["hooks"] as? [String: Any])
  let stopGroups = try #require(hooks["Stop"] as? [[String: Any]])
  #expect(stopGroups.count == 2)

  // Uninstalling removes only Baby's hooks and keeps user's Stop hook and theme.
  try AgentIntegrations.uninstall(.claude, in: env)
  #expect(!AgentIntegrations.isInstalled(.claude, helper: helper, in: env))
  let after = try ConfigFiles.readJSONObject(at: settingsURL)
  #expect(after["theme"] as? String == "dark")
  let afterHooks = try #require(after["hooks"] as? [String: Any])
  let remainingStop = try #require(afterHooks["Stop"] as? [[String: Any]])
  #expect(remainingStop.count == 1)
  #expect(afterHooks["UserPromptSubmit"] == nil)
  #expect(afterHooks["PreToolUse"] == nil)
  #expect(afterHooks["SessionEnd"] == nil)
}

@Test func installsCodexHooksAndPreservesConfigTomlComments() throws {
  let (root, env, helper) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  let codexConfig = env.homeDirectory.appending(components: ".codex", "config.toml")
  try FileManager.default.createDirectory(
    at: codexConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
  let originalTOML = """
    # Greendale Codex config
    model = "gpt-5"

    [features]
    # Keep existing flags untouched
    shell_snapshot = true
    hooks = false

    [projects."/Users/troy/devel"]
    trust_level = "trusted"
    """
  try Data(originalTOML.utf8).write(to: codexConfig)

  try AgentIntegrations.install(.codex, helper: helper, in: env)
  #expect(AgentIntegrations.isInstalled(.codex, helper: helper, in: env))

  let updatedTOML = try String(contentsOf: codexConfig, encoding: .utf8)
  #expect(updatedTOML.contains("# Greendale Codex config"))
  #expect(updatedTOML.contains("# Keep existing flags untouched"))
  #expect(updatedTOML.contains("shell_snapshot = true"))
  #expect(updatedTOML.contains("hooks = true"))
  #expect(!updatedTOML.contains("hooks = false"))
  #expect(updatedTOML.contains("trust_level = \"trusted\""))

  // Verify PreToolUse uses regex matcher ".*" for Codex.
  let hooksJSON = try ConfigFiles.readJSONObject(
    at: AgentIntegrations.configURL(for: .codex, in: env))
  let hooks = try #require(hooksJSON["hooks"] as? [String: Any])
  let preTool = try #require(hooks["PreToolUse"] as? [[String: Any]])
  #expect(preTool.first?["matcher"] as? String == ".*")

  // Uninstalling removes hooks from hooks.json while leaving user's config.toml feature flag intact.
  try AgentIntegrations.uninstall(.codex, in: env)
  #expect(!AgentIntegrations.isInstalled(.codex, helper: helper, in: env))
  let afterTOML = try String(contentsOf: codexConfig, encoding: .utf8)
  #expect(afterTOML.contains("hooks = true"))
}

@Test func addsMissingFeaturesTableInCodexToml() {
  let withoutFeatures = """
    model = "gpt-5"
    """
  let updated = ConfigFiles.ensureTOMLFeatureHooksEnabled(withoutFeatures)
  #expect(
    updated == """
      model = "gpt-5"

      [features]
      hooks = true

      """)

  // Already enabled returns nil (no rewrite needed).
  #expect(ConfigFiles.ensureTOMLFeatureHooksEnabled(updated!) == nil)

  // Existing [features] without hooks key inserts inside [features].
  let existingSection = """
    [features]
    web_search = true

    [profiles.abed]
    model = "gpt-5"
    """
  let inserted = ConfigFiles.ensureTOMLFeatureHooksEnabled(existingSection)
  #expect(
    inserted == """
      [features]
      web_search = true
      hooks = true

      [profiles.abed]
      model = "gpt-5"

      """)
}

@Test func installsAndUninstallsOpenCodeAndPiDropInPluginsSafely() throws {
  let (root, env, helper) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  for agent in [Agent.opencode, Agent.pi] {
    let url = AgentIntegrations.configURL(for: agent, in: env)
    try AgentIntegrations.install(agent, helper: helper, in: env)
    #expect(AgentIntegrations.isInstalled(agent, helper: helper, in: env))
    let content = try String(contentsOf: url, encoding: .utf8)
    #expect(content.hasPrefix(ConfigFiles.managedHeader))
    #expect(content.contains(helper.path))

    try AgentIntegrations.uninstall(agent, in: env)
    #expect(!FileManager.default.fileExists(atPath: url.path))

    // Refuses to overwrite or delete an unmanaged user file at the same path.
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let custom = "// Troy's custom plugin\nexport default {}\n"
    try Data(custom.utf8).write(to: url)
    #expect(throws: IntegrationError.self) {
      try AgentIntegrations.install(agent, helper: helper, in: env)
    }
    try AgentIntegrations.uninstall(agent, in: env)
    #expect(try String(contentsOf: url, encoding: .utf8) == custom)
  }
}

@Test func preservesDotfilesSymlinkWhenUpdatingConfig() throws {
  let (root, env, helper) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  let dotfiles = root.appending(path: "dotfiles", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
  let realSettings = dotfiles.appending(path: "claude-settings.json")
  try Data("{\"model\": \"sonnet\"}\n".utf8).write(to: realSettings)

  let claudeSettings = AgentIntegrations.configURL(for: .claude, in: env)
  try FileManager.default.createDirectory(
    at: claudeSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(at: claudeSettings, withDestinationURL: realSettings)

  try AgentIntegrations.install(.claude, helper: helper, in: env)
  #expect(
    try FileManager.default.destinationOfSymbolicLink(atPath: claudeSettings.path)
      == realSettings.path)
  #expect(AgentIntegrations.isInstalled(.claude, helper: helper, in: env))

  let written = try ConfigFiles.readJSONObject(at: realSettings)
  #expect(written["model"] as? String == "sonnet")
  #expect(written["hooks"] != nil)
}

@Test func syncRespectsExclusionsAndIsolatesPerAgentFailures() throws {
  let (root, env, helper) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  // Mark Claude, Pi, and Antigravity as detected; corrupt Claude's settings.json.
  let claudeSettings = AgentIntegrations.configURL(for: .claude, in: env)
  try FileManager.default.createDirectory(
    at: claudeSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data("{ not valid json".utf8).write(to: claudeSettings)

  try FileManager.default.createDirectory(
    at: env.homeDirectory.appending(components: ".pi", "agent"), withIntermediateDirectories: true)
  try FileManager.default.createDirectory(
    at: env.homeDirectory.appending(components: ".gemini", "config"),
    withIntermediateDirectories: true)

  let report = AgentIntegrations.sync(
    enabled: true, helper: helper, excluded: [.antigravity], in: env)

  #expect(report.failures[.claude] != nil)
  #expect(report.failures[.pi] == nil)
  #expect(report.failures[.antigravity] == nil)
  #expect(report.installedAgents == [.pi])
  #expect(!AgentIntegrations.isInstalled(.antigravity, helper: helper, in: env))
  // Corrupt Claude settings file was not clobbered.
  #expect(try String(contentsOf: claudeSettings, encoding: .utf8) == "{ not valid json")
}

@Test func refusesTemporaryHelperLocation() throws {
  let (root, env, _) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  let translocated = root.appending(
    path: "AppTranslocation/ABCD/d/Baby.app/Contents/Helpers/baby")
  #expect(AgentIntegrations.isTemporary(translocated))
  #expect(throws: IntegrationError.self) {
    try AgentIntegrations.install(.pi, helper: translocated, in: env)
  }
}

@Test func installsUpdatesAndUninstallsCopilotHooksSafely() throws {
  let (root, env, helper) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  let hooksDir = env.homeDirectory.appending(components: ".copilot", "hooks")
  try FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
  let siblingHook = hooksDir.appending(path: "greendale.json")
  let siblingContent = "{\n  \"version\": 1,\n  \"hooks\": {}\n}\n"
  try Data(siblingContent.utf8).write(to: siblingHook)

  let babyHookURL = AgentIntegrations.configURL(for: .copilot, in: env)
  #expect(babyHookURL == hooksDir.appending(path: "baby.json"))

  try AgentIntegrations.install(.copilot, helper: helper, in: env)
  #expect(AgentIntegrations.isInstalled(.copilot, helper: helper, in: env))

  let json = try ConfigFiles.readJSONObject(at: babyHookURL)
  #expect((json["version"] as? NSNumber)?.intValue == 1)
  let hooks = try #require(json["hooks"] as? [String: Any])
  for (event, action) in [
    ("userPromptSubmitted", HookAction.hold),
    ("preToolUse", HookAction.hold),
    ("agentStop", HookAction.release),
    ("sessionEnd", HookAction.release),
  ] {
    let handlers = try #require(hooks[event] as? [[String: Any]])
    #expect(handlers.count == 1)
    let entry = try #require(handlers.first)
    #expect(entry["type"] as? String == "command")
    #expect((entry["timeoutSec"] as? NSNumber)?.intValue == 5)
    let bash = try #require(entry["bash"] as? String)
    #expect(bash == HookConvention.shellCommand(helper: helper, action: action, agent: .copilot))
    #expect(bash.hasSuffix("|| true"))
  }

  // Moving Baby.app updates the hook cleanly.
  let movedHelper = root.appending(components: "Other", "Baby.app", "Contents", "Helpers", "baby")
  #expect(!AgentIntegrations.isInstalled(.copilot, helper: movedHelper, in: env))
  try AgentIntegrations.install(.copilot, helper: movedHelper, in: env)
  #expect(AgentIntegrations.isInstalled(.copilot, helper: movedHelper, in: env))

  // Uninstalling removes baby.json while preserving sibling user hook files.
  try AgentIntegrations.uninstall(.copilot, in: env)
  #expect(!FileManager.default.fileExists(atPath: babyHookURL.path))
  #expect(try String(contentsOf: siblingHook, encoding: .utf8) == siblingContent)

  // Unmanaged baby.json files (custom hook, boolean version, or invalid JSON) are never overwritten or deleted.
  let unmanagedCases = [
    #"{"version": 1, "hooks": {"agentStop": [{"type": "command", "bash": "echo troy"}]}}"#,
    #"{"version": true, "hooks": {"agentStop": [{"type": "command", "bash": "/Applications/Baby.app/Contents/Helpers/baby hook release --agent copilot"}]}}"#,
    "{ not valid json",
  ]
  for custom in unmanagedCases {
    try Data(custom.utf8).write(to: babyHookURL)
    #expect(throws: IntegrationError.self) {
      try AgentIntegrations.install(.copilot, helper: helper, in: env)
    }
    try AgentIntegrations.uninstall(.copilot, in: env)
    #expect(try String(contentsOf: babyHookURL, encoding: .utf8) == custom)
  }

  // COPILOT_HOME overrides the hooks directory.
  let customHome = root.appending(path: "custom-copilot", directoryHint: .isDirectory)
  let customEnv = AgentEnvironment(
    homeDirectory: env.homeDirectory,
    applicationsDirectory: env.applicationsDirectory,
    systemBinaryDirectories: [],
    environment: ["COPILOT_HOME": customHome.path])
  let customURL = AgentIntegrations.configURL(for: .copilot, in: customEnv)
  #expect(customURL == customHome.appending(components: "hooks", "baby.json"))
  try AgentIntegrations.install(.copilot, helper: helper, in: customEnv)
  #expect(AgentIntegrations.isInstalled(.copilot, helper: helper, in: customEnv))
  try AgentIntegrations.uninstall(.copilot, in: customEnv)
  #expect(!FileManager.default.fileExists(atPath: customURL.path))
}
