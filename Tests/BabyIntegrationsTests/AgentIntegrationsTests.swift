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

@Test func openCodePluginSupportsV2SetupAndV1Server() async throws {
  let (root, env, _) = try makeTempEnv()
  defer { try? FileManager.default.removeItem(at: root) }

  let logURL = root.appending(path: "calls.jsonl")
  let fakeHelper = root.appending(components: "bin", "baby")
  let helperScript = """
    #!/bin/sh
    body=$(cat)
    printf '%s|%s\\n' "$*" "$body" >> "\(logURL.path)"
    """
  try Data(helperScript.utf8).write(to: fakeHelper)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeHelper.path)

  // Stale V1 Baby-managed file is detected as outdated and upgraded in place.
  let pluginURL = AgentIntegrations.configURL(for: .opencode, in: env)
  try FileManager.default.createDirectory(
    at: pluginURL.deletingLastPathComponent(), withIntermediateDirectories: true)
  let staleV1 = """
    \(ConfigFiles.managedHeader)
    export const BabyPlugin = async () => ({});
    export default BabyPlugin;
    """
  try Data(staleV1.utf8).write(to: pluginURL)
  #expect(!AgentIntegrations.isInstalled(.opencode, helper: fakeHelper, in: env))

  try AgentIntegrations.install(.opencode, helper: fakeHelper, in: env)
  #expect(AgentIntegrations.isInstalled(.opencode, helper: fakeHelper, in: env))

  // Locate node to execute the generated ES module directly.
  let nodeCandidates = [
    "/opt/homebrew/bin/node",
    "/usr/local/bin/node",
    "/usr/bin/node",
  ]
  let envNode = ProcessInfo.processInfo.environment["PATH"]?
    .split(separator: ":")
    .map { "\(String($0))/node" } ?? []
  guard
    let nodePath = (envNode + nodeCandidates).first(where: {
      FileManager.default.isExecutableFile(atPath: $0)
    })
  else {
    Issue.record("node executable not found to verify OpenCode plugin module")
    return
  }

  let mjsURL = root.appending(path: "baby-plugin.mjs")
  try FileManager.default.copyItem(at: pluginURL, to: mjsURL)

  let harnessURL = root.appending(path: "verify.mjs")
  let harness = """
    import assert from "node:assert/strict";
    import fs from "node:fs";
    import { pathToFileURL } from "node:url";

    const mod = await import(pathToFileURL(process.argv[2]).href);
    const logPath = process.argv[3];

    assert.equal(typeof mod.default, "object");
    assert.equal(mod.default.id, "baby");
    assert.equal(typeof mod.default.setup, "function");
    assert.equal(typeof mod.default.server, "function");
    assert.equal(mod.BabyPlugin, mod.default.server);

    const v2Events = [
      { type: "session.status", data: { sessionID: "greendale-troy", status: { type: "busy" } } },
      { type: "session.status", data: { sessionID: "greendale-troy", status: { type: "idle" } } },
      { type: "session.execution.started", data: { sessionID: "greendale-abed" } },
      { type: "session.execution.succeeded", data: { sessionID: "greendale-abed" } },
      { type: "session.execution.started", data: { sessionID: "greendale-annie" } },
      { type: "session.execution.failed", data: { sessionID: "greendale-annie" } },
      { type: "session.execution.started", data: { sessionID: "greendale-britta" } },
      { type: "session.execution.interrupted", data: { sessionID: "greendale-britta" } },
      { type: "session.status", data: { sessionID: "greendale-jeff", status: { type: "retry" } } },
      { type: "session.archived", data: { sessionID: "greendale-jeff" } },
      { type: "session.execution.started", data: { sessionID: "greendale-shirley" } },
    ];

    let capturedSignal;
    let resolveDone;
    const allConsumed = new Promise((r) => { resolveDone = r; });

    const cleanup = mod.default.setup({
      event: {
        subscribe({ signal }) {
          capturedSignal = signal;
          return {
            async *[Symbol.asyncIterator]() {
              for (const ev of v2Events) {
                yield ev;
              }
              resolveDone();
              await new Promise((resolve) => signal.addEventListener("abort", resolve, { once: true }));
            },
          };
        },
      },
    });
    assert.equal(typeof cleanup, "function");

    await allConsumed;
    // Allow microtasks from the final event iteration to finish before cleanup.
    await new Promise((r) => setTimeout(r, 20));
    cleanup();
    assert.equal(capturedSignal.aborted, true);

    // Verify V1 server() hook and dispose().
    const v1 = await mod.default.server();
    await v1.event({
      event: { type: "session.status", properties: { sessionID: "greendale-pierce", status: { type: "busy" } } },
    });
    await v1.event({
      event: { type: "session.error", properties: { sessionID: "greendale-pierce" } },
    });
    await v1.event({
      event: { type: "session.status", properties: { sessionID: "greendale-chang", status: { type: "busy" } } },
    });
    await v1.dispose();

    // Wait for detached helper spawns to append all 16 lines.
    const expectedCount = 16;
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
      if (fs.existsSync(logPath)) {
        const lines = fs.readFileSync(logPath, "utf8").trim().split("\\n").filter(Boolean);
        if (lines.length >= expectedCount) break;
      }
      await new Promise((r) => setTimeout(r, 20));
    }
    """
  try Data(harness.utf8).write(to: harnessURL)

  let stderrURL = root.appending(path: "stderr.txt")
  try Data().write(to: stderrURL)
  let stderrHandle = try FileHandle(forWritingTo: stderrURL)
  defer { try? stderrHandle.close() }

  let proc = Process()
  proc.executableURL = URL(filePath: nodePath)
  proc.arguments = [harnessURL.path, mjsURL.path, logURL.path]
  proc.standardInput = FileHandle.nullDevice
  proc.standardOutput = FileHandle.nullDevice
  proc.standardError = stderrHandle
  let exitStatus = try await withCheckedThrowingContinuation { continuation in
    proc.terminationHandler = { finished in
      continuation.resume(returning: finished.terminationStatus)
    }
    do {
      try proc.run()
    } catch {
      proc.terminationHandler = nil
      continuation.resume(throwing: error)
    }
  }
  try? stderrHandle.close()
  let stderr = String(decoding: try Data(contentsOf: stderrURL), as: UTF8.self)
  #expect(exitStatus == 0, "node harness failed: \(stderr)")

  let lines = try String(contentsOf: logURL, encoding: .utf8)
    .split(separator: "\n")
    .map(String.init)
  let pairs = Set(lines.map { line -> String in
    let parts = line.split(separator: "|", maxSplits: 1)
    let action = parts[0].split(separator: " ").dropFirst().first.map(String.init) ?? ""
    return "\(action)|\(parts.count > 1 ? String(parts[1]) : "")"
  })
  #expect(lines.count == 16)
  #expect(pairs.contains(#"hold|{"session_id":"greendale-troy"}"#))
  #expect(pairs.contains(#"release|{"session_id":"greendale-troy"}"#))
  #expect(pairs.contains(#"hold|{"session_id":"greendale-abed"}"#))
  #expect(pairs.contains(#"release|{"session_id":"greendale-abed"}"#))
  #expect(pairs.contains(#"hold|{"session_id":"greendale-annie"}"#))
  #expect(pairs.contains(#"release|{"session_id":"greendale-annie"}"#))
  #expect(pairs.contains(#"hold|{"session_id":"greendale-britta"}"#))
  #expect(pairs.contains(#"release|{"session_id":"greendale-britta"}"#))
  #expect(pairs.contains(#"hold|{"session_id":"greendale-jeff"}"#))
  #expect(pairs.contains(#"release|{"session_id":"greendale-jeff"}"#))
  // Cleanup released the still-active session.
  #expect(pairs.contains(#"hold|{"session_id":"greendale-shirley"}"#))
  #expect(pairs.contains(#"release|{"session_id":"greendale-shirley"}"#))
  // V1 events + dispose.
  #expect(pairs.contains(#"hold|{"session_id":"greendale-pierce"}"#))
  #expect(pairs.contains(#"release|{"session_id":"greendale-pierce"}"#))
  #expect(pairs.contains(#"hold|{"session_id":"greendale-chang"}"#))
  #expect(pairs.contains(#"release|{"session_id":"greendale-chang"}"#))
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
