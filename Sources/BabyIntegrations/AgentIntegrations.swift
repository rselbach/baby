import CoreFoundation
import Foundation

/// Filesystem and environment view used to detect and configure coding agents.
/// Tests override this to run against an isolated temporary home directory.
public struct AgentEnvironment: Sendable {
  public var homeDirectory: URL
  public var applicationsDirectory: URL
  public var systemBinaryDirectories: [URL]
  public var environment: [String: String]

  public init(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    applicationsDirectory: URL = URL(filePath: "/Applications"),
    systemBinaryDirectories: [URL] = [
      URL(filePath: "/opt/homebrew/bin"),
      URL(filePath: "/usr/local/bin"),
    ],
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.homeDirectory = homeDirectory
    self.applicationsDirectory = applicationsDirectory
    self.systemBinaryDirectories = systemBinaryDirectories
    self.environment = environment
  }

  var codexHome: URL {
    if let override = environment["CODEX_HOME"], !override.isEmpty {
      return URL(filePath: override)
    }
    return homeDirectory.appending(path: ".codex", directoryHint: .isDirectory)
  }

  var copilotHome: URL {
    if let override = environment["COPILOT_HOME"], !override.isEmpty {
      return URL(filePath: override)
    }
    return homeDirectory.appending(path: ".copilot", directoryHint: .isDirectory)
  }

  var claudeHome: URL {
    if let override = environment["CLAUDE_CONFIG_DIR"], !override.isEmpty {
      return URL(filePath: override)
    }
    return homeDirectory.appending(path: ".claude", directoryHint: .isDirectory)
  }

  var antigravityConfig: URL {
    homeDirectory.appending(components: ".gemini", "config")
  }

  var openCodeConfig: URL {
    if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
      return URL(filePath: xdg).appending(path: "opencode", directoryHint: .isDirectory)
    }
    return homeDirectory.appending(components: ".config", "opencode")
  }

  var piAgentHome: URL {
    if let override = environment["PI_CODING_AGENT_DIR"], !override.isEmpty {
      return URL(filePath: override)
    }
    return homeDirectory.appending(components: ".pi", "agent")
  }

  func binaryExists(_ names: [String]) -> Bool {
    let files = FileManager.default
    var searchDirs: [URL] = []
    if let path = environment["PATH"], !path.isEmpty {
      searchDirs.append(contentsOf: path.split(separator: ":").map { URL(filePath: String($0)) })
    }
    searchDirs.append(contentsOf: systemBinaryDirectories)
    searchDirs.append(contentsOf: [
      homeDirectory.appending(components: ".local", "bin"),
      homeDirectory.appending(components: ".claude", "local"),
      homeDirectory.appending(components: ".bun", "bin"),
    ])
    for dir in searchDirs {
      for name in names {
        if files.isExecutableFile(atPath: dir.appending(path: name).path) {
          return true
        }
      }
    }
    return false
  }
}

/// Snapshot of a single agent's detection and installation state.
public struct AgentStatus: Equatable, Sendable {
  public let agent: Agent
  public let detected: Bool
  public let installed: Bool
  public let configPath: String

  public init(agent: Agent, detected: Bool, installed: Bool, configPath: String) {
    self.agent = agent
    self.detected = detected
    self.installed = installed
    self.configPath = configPath
  }
}

/// Result of installing or removing integrations across agents.
public struct IntegrationReport: Equatable, Sendable {
  public let statuses: [AgentStatus]
  public let failures: [Agent: String]

  public init(statuses: [AgentStatus], failures: [Agent: String]) {
    self.statuses = statuses
    self.failures = failures
  }

  public var detectedAgents: [Agent] {
    statuses.filter(\.detected).map(\.agent)
  }

  public var installedAgents: [Agent] {
    statuses.filter(\.installed).map(\.agent)
  }
}

/// Detects supported coding agents and installs or removes Baby's lifecycle
/// hooks and plugins.
public enum AgentIntegrations {
  private static let antigravityHookName = "baby"

  /// Whether `helper` lives inside a temporary location (such as a mounted disk
  /// image or App Translocation) whose path would break once unmounted.
  public static func isTemporary(_ helper: URL) -> Bool {
    helper.pathComponents.contains("AppTranslocation")
      || (try? helper.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
  }

  /// Primary configuration file Baby touches for `agent`.
  public static func configURL(for agent: Agent, in env: AgentEnvironment = AgentEnvironment())
    -> URL
  {
    switch agent {
    case .antigravity:
      env.antigravityConfig.appending(path: "hooks.json")
    case .claude:
      env.claudeHome.appending(path: "settings.json")
    case .codex:
      env.codexHome.appending(path: "hooks.json")
    case .copilot:
      env.copilotHome.appending(components: "hooks", "baby.json")
    case .opencode:
      env.openCodeConfig.appending(components: "plugins", "baby.js")
    case .pi:
      env.piAgentHome.appending(components: "extensions", "baby.ts")
    }
  }

  /// Reports whether `agent` appears to be installed on this Mac.
  public static func isDetected(_ agent: Agent, in env: AgentEnvironment = AgentEnvironment())
    -> Bool
  {
    let files = FileManager.default
    switch agent {
    case .antigravity:
      return files.fileExists(atPath: env.antigravityConfig.path)
        || files.fileExists(atPath: env.homeDirectory.appending(components: ".gemini", "antigravity").path)
        || files.fileExists(atPath: env.applicationsDirectory.appending(path: "Antigravity.app").path)
        || env.binaryExists(["agy", "antigravity"])
    case .claude:
      return files.fileExists(atPath: env.claudeHome.path)
        || env.binaryExists(["claude"])
    case .codex:
      return files.fileExists(atPath: env.codexHome.path)
        || files.fileExists(atPath: env.applicationsDirectory.appending(path: "Codex.app").path)
        || env.binaryExists(["codex"])
    case .copilot:
      return files.fileExists(atPath: env.copilotHome.path)
        || env.binaryExists(["copilot"])
    case .opencode:
      return files.fileExists(atPath: env.openCodeConfig.path)
        || files.fileExists(atPath: env.applicationsDirectory.appending(path: "OpenCode.app").path)
        || env.binaryExists(["opencode"])
    case .pi:
      return files.fileExists(atPath: env.piAgentHome.path)
        || env.binaryExists(["pi"])
    }
  }

  /// Reports whether Baby's current `helper` integration is installed for `agent`.
  public static func isInstalled(
    _ agent: Agent, helper: URL, in env: AgentEnvironment = AgentEnvironment()
  ) -> Bool {
    switch agent {
    case .antigravity:
      return isAntigravityInstalled(helper: helper, in: env)
    case .claude:
      return isMatcherHooksInstalled(
        at: configURL(for: .claude, in: env),
        agent: .claude,
        events: claudeEvents,
        helper: helper)
    case .codex:
      return isMatcherHooksInstalled(
        at: configURL(for: .codex, in: env),
        agent: .codex,
        events: codexEvents,
        helper: helper)
        && isCodexFeatureEnabled(in: env)
    case .copilot:
      return isCopilotInstalled(helper: helper, in: env)
    case .opencode:
      return isDropInInstalled(
        at: configURL(for: .opencode, in: env),
        expected: PluginTemplates.openCodePlugin(helper: helper))
    case .pi:
      return isDropInInstalled(
        at: configURL(for: .pi, in: env),
        expected: PluginTemplates.piExtension(helper: helper))
    }
  }

  /// Inspects every supported agent without modifying any files.
  public static func statuses(helper: URL, in env: AgentEnvironment = AgentEnvironment())
    -> [AgentStatus]
  {
    Agent.allCases.map { agent in
      AgentStatus(
        agent: agent,
        detected: isDetected(agent, in: env),
        installed: isInstalled(agent, helper: helper, in: env),
        configPath: configURL(for: agent, in: env).path)
    }
  }

  /// Installs Baby's hook or plugin for a single `agent`.
  public static func install(
    _ agent: Agent, helper: URL, in env: AgentEnvironment = AgentEnvironment()
  ) throws {
    guard !isTemporary(helper) else {
      throw IntegrationError(
        """
        Baby is running from a disk image or a temporary copy. Move Baby to \
        your Applications folder, then enable agent integrations.
        """)
    }
    switch agent {
    case .antigravity:
      try installAntigravity(helper: helper, in: env)
    case .claude:
      try installMatcherHooks(
        at: configURL(for: .claude, in: env),
        agent: .claude,
        events: claudeEvents,
        helper: helper)
    case .codex:
      try installMatcherHooks(
        at: configURL(for: .codex, in: env),
        agent: .codex,
        events: codexEvents,
        helper: helper)
      try enableCodexHooksFeature(in: env)
    case .copilot:
      try installCopilot(helper: helper, in: env)
    case .opencode:
      try installDropIn(
        at: configURL(for: .opencode, in: env),
        content: PluginTemplates.openCodePlugin(helper: helper))
    case .pi:
      try installDropIn(
        at: configURL(for: .pi, in: env),
        content: PluginTemplates.piExtension(helper: helper))
    }
  }

  /// Removes only Baby's hook or plugin entries for a single `agent`.
  public static func uninstall(_ agent: Agent, in env: AgentEnvironment = AgentEnvironment()) throws {
    switch agent {
    case .antigravity:
      try uninstallAntigravity(in: env)
    case .claude:
      try uninstallMatcherHooks(at: configURL(for: .claude, in: env))
    case .codex:
      try uninstallMatcherHooks(at: configURL(for: .codex, in: env))
    case .copilot:
      try uninstallCopilot(in: env)
    case .opencode:
      try uninstallDropIn(at: configURL(for: .opencode, in: env))
    case .pi:
      try uninstallDropIn(at: configURL(for: .pi, in: env))
    }
  }

  /// Installs hooks for every detected agent not in `excluded`, and removes
  /// Baby's hooks from any agent in `excluded`.
  @discardableResult
  public static func sync(
    enabled: Bool,
    helper: URL,
    excluded: Set<Agent> = [],
    in env: AgentEnvironment = AgentEnvironment()
  ) -> IntegrationReport {
    var failures: [Agent: String] = [:]
    for agent in Agent.allCases {
      let shouldInstall = enabled && !excluded.contains(agent) && isDetected(agent, in: env)
      do {
        if shouldInstall {
          if !isInstalled(agent, helper: helper, in: env) {
            try install(agent, helper: helper, in: env)
          }
        } else {
          try uninstall(agent, in: env)
        }
      } catch {
        failures[agent] = error.localizedDescription
      }
    }
    return IntegrationReport(statuses: statuses(helper: helper, in: env), failures: failures)
  }

  // MARK: - Antigravity (~/.gemini/config/hooks.json)

  private static func isAntigravityInstalled(helper: URL, in env: AgentEnvironment) -> Bool {
    let url = configURL(for: .antigravity, in: env)
    guard let root = try? ConfigFiles.readJSONObject(at: url),
      let spec = root[antigravityHookName] as? [String: Any]
    else { return false }
    if let enabled = spec["enabled"] as? Bool, !enabled { return false }
    let holdCmd = HookConvention.shellCommand(helper: helper, action: .hold, agent: .antigravity)
    let releaseCmd = HookConvention.shellCommand(
      helper: helper, action: .release, agent: .antigravity)
    return flatHandlers(spec["PreInvocation"]).contains { $0["command"] as? String == holdCmd }
      && flatHandlers(spec["Stop"]).contains { $0["command"] as? String == releaseCmd }
  }

  private static func installAntigravity(helper: URL, in env: AgentEnvironment) throws {
    let url = configURL(for: .antigravity, in: env)
    var root = try ConfigFiles.readJSONObject(at: url)
    let holdCmd = HookConvention.shellCommand(helper: helper, action: .hold, agent: .antigravity)
    let releaseCmd = HookConvention.shellCommand(
      helper: helper, action: .release, agent: .antigravity)
    root[antigravityHookName] = [
      "PreInvocation": [
        [
          "type": "command",
          "command": holdCmd,
          "timeout": 5,
        ]
      ],
      "Stop": [
        [
          "type": "command",
          "command": releaseCmd,
          "timeout": 5,
        ]
      ],
    ]
    try ConfigFiles.writeJSONObject(root, to: url)
  }

  private static func uninstallAntigravity(in env: AgentEnvironment) throws {
    let url = configURL(for: .antigravity, in: env)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    var root = try ConfigFiles.readJSONObject(at: url)
    guard root[antigravityHookName] != nil else { return }
    root.removeValue(forKey: antigravityHookName)
    try ConfigFiles.writeJSONObject(root, to: url)
  }

  private static func flatHandlers(_ value: Any?) -> [[String: Any]] {
    value as? [[String: Any]] ?? []
  }

  // MARK: - Matcher-group hooks (Claude Code & Codex)

  private struct EventHookSpec {
    let event: String
    let action: HookAction
    let matcher: String?
  }

  private static let claudeEvents: [EventHookSpec] = [
    EventHookSpec(event: "UserPromptSubmit", action: .hold, matcher: ""),
    EventHookSpec(event: "PreToolUse", action: .hold, matcher: ""),
    EventHookSpec(event: "Stop", action: .release, matcher: ""),
    EventHookSpec(event: "SessionEnd", action: .release, matcher: ""),
  ]

  private static let codexEvents: [EventHookSpec] = [
    EventHookSpec(event: "UserPromptSubmit", action: .hold, matcher: nil),
    EventHookSpec(event: "PreToolUse", action: .hold, matcher: ".*"),
    EventHookSpec(event: "Stop", action: .release, matcher: nil),
  ]

  private static func isMatcherHooksInstalled(
    at url: URL, agent: Agent, events: [EventHookSpec], helper: URL
  ) -> Bool {
    guard let root = try? ConfigFiles.readJSONObject(at: url),
      let hooks = root["hooks"] as? [String: Any]
    else { return false }
    for spec in events {
      let expected = HookConvention.shellCommand(helper: helper, action: spec.action, agent: agent)
      guard let groups = hooks[spec.event] as? [[String: Any]] else { return false }
      let found = groups.contains { group in
        guard let handlers = group["hooks"] as? [[String: Any]] else { return false }
        return handlers.contains { $0["command"] as? String == expected }
      }
      if !found { return false }
    }
    return true
  }

  private static func installMatcherHooks(
    at url: URL, agent: Agent, events: [EventHookSpec], helper: URL
  ) throws {
    var root = try ConfigFiles.readJSONObject(at: url)
    var hooks: [String: Any]
    if let existing = root["hooks"] {
      guard let dict = existing as? [String: Any] else {
        throw IntegrationError("\(url.path) has a non-object \"hooks\" field.")
      }
      hooks = dict
    } else {
      hooks = [:]
    }

    for spec in events {
      let existingGroups = hooks[spec.event] as? [[String: Any]] ?? []
      var cleaned = strippingBabyHandlers(from: existingGroups)
      var entry: [String: Any] = [
        "hooks": [
          [
            "type": "command",
            "command": HookConvention.shellCommand(
              helper: helper, action: spec.action, agent: agent),
            "timeout": 5,
          ]
        ]
      ]
      if let matcher = spec.matcher {
        entry["matcher"] = matcher
      }
      cleaned.append(entry)
      hooks[spec.event] = cleaned
    }
    root["hooks"] = hooks
    try ConfigFiles.writeJSONObject(root, to: url)
  }

  private static func uninstallMatcherHooks(at url: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    var root = try ConfigFiles.readJSONObject(at: url)
    guard var hooks = root["hooks"] as? [String: Any] else { return }

    var changed = false
    for (event, value) in hooks {
      guard let groups = value as? [[String: Any]] else { continue }
      let cleaned = strippingBabyHandlers(from: groups)
      if cleaned.count != groups.count || handlerCount(cleaned) != handlerCount(groups) {
        changed = true
        if cleaned.isEmpty {
          hooks.removeValue(forKey: event)
        } else {
          hooks[event] = cleaned
        }
      }
    }
    guard changed else { return }
    if hooks.isEmpty {
      root.removeValue(forKey: "hooks")
    } else {
      root["hooks"] = hooks
    }
    try ConfigFiles.writeJSONObject(root, to: url)
  }

  private static func strippingBabyHandlers(from groups: [[String: Any]]) -> [[String: Any]] {
    var result: [[String: Any]] = []
    for var group in groups {
      guard let handlers = group["hooks"] as? [[String: Any]] else {
        result.append(group)
        continue
      }
      let kept = handlers.filter { handler in
        guard let command = handler["command"] as? String else { return true }
        return !HookConvention.isBabyHookCommand(command)
      }
      if kept.isEmpty { continue }
      group["hooks"] = kept
      result.append(group)
    }
    return result
  }

  private static func handlerCount(_ groups: [[String: Any]]) -> Int {
    groups.reduce(0) { $0 + (($1["hooks"] as? [[String: Any]])?.count ?? 0) }
  }

  // MARK: - Codex config.toml feature flag

  private static func codexConfigURL(in env: AgentEnvironment) -> URL {
    env.codexHome.appending(path: "config.toml")
  }

  private static func isCodexFeatureEnabled(in env: AgentEnvironment) -> Bool {
    let url = codexConfigURL(in: env)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
    return ConfigFiles.ensureTOMLFeatureHooksEnabled(text) == nil
  }

  private static func enableCodexHooksFeature(in env: AgentEnvironment) throws {
    let url = codexConfigURL(in: env)
    let existing: String
    if FileManager.default.fileExists(atPath: url.path) {
      existing = try String(contentsOf: url, encoding: .utf8)
    } else {
      existing = ""
    }
    guard let updated = ConfigFiles.ensureTOMLFeatureHooksEnabled(existing) else { return }
    try ConfigFiles.writePreservingSymlink(Data(updated.utf8), to: url)
  }

  // MARK: - Drop-in JS/TS plugins (OpenCode & Pi)

  private static func isDropInInstalled(at url: URL, expected: String) -> Bool {
    guard let current = try? String(contentsOf: url, encoding: .utf8) else { return false }
    return current == expected
  }

  private static func installDropIn(at url: URL, content: String) throws {
    if FileManager.default.fileExists(atPath: url.path), !ConfigFiles.isManagedFile(at: url) {
      throw IntegrationError(
        "\(url.path) already exists and isn't managed by Baby. Move it aside to install Baby's plugin."
      )
    }
    try ConfigFiles.writePreservingSymlink(Data(content.utf8), to: url)
  }

  private static func uninstallDropIn(at url: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    guard ConfigFiles.isManagedFile(at: url) else { return }
    try FileManager.default.removeItem(at: url)
  }

  // MARK: - Copilot CLI (~/.copilot/hooks/baby.json)

  private static let copilotEvents: [(event: String, action: HookAction)] = [
    ("userPromptSubmitted", .hold),
    ("preToolUse", .hold),
    ("agentStop", .release),
    ("sessionEnd", .release),
  ]

  private static func isCopilotVersionOne(_ value: Any?) -> Bool {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    else {
      return false
    }
    return Int(exactly: number.doubleValue) == 1
  }

  private static func isManagedCopilotHooksFile(at url: URL) -> Bool {
    guard let root = try? ConfigFiles.readJSONObject(at: url),
      Set(root.keys) == ["version", "hooks"],
      isCopilotVersionOne(root["version"]),
      let hooks = root["hooks"] as? [String: Any],
      !hooks.isEmpty
    else {
      return false
    }
    for (_, value) in hooks {
      guard let handlers = value as? [[String: Any]], !handlers.isEmpty else {
        return false
      }
      for handler in handlers {
        guard handler["type"] as? String == "command",
          let bash = handler["bash"] as? String,
          HookConvention.isBabyHookCommand(bash)
        else {
          return false
        }
      }
    }
    return true
  }

  private static func isCopilotInstalled(helper: URL, in env: AgentEnvironment) -> Bool {
    let url = configURL(for: .copilot, in: env)
    guard let root = try? ConfigFiles.readJSONObject(at: url),
      isCopilotVersionOne(root["version"]),
      let hooks = root["hooks"] as? [String: Any]
    else {
      return false
    }
    for (event, action) in copilotEvents {
      let expected = HookConvention.shellCommand(helper: helper, action: action, agent: .copilot)
      guard let handlers = hooks[event] as? [[String: Any]] else { return false }
      let found = handlers.contains { handler in
        handler["type"] as? String == "command" && handler["bash"] as? String == expected
      }
      if !found { return false }
    }
    return true
  }

  private static func installCopilot(helper: URL, in env: AgentEnvironment) throws {
    let url = configURL(for: .copilot, in: env)
    if FileManager.default.fileExists(atPath: url.path), !isManagedCopilotHooksFile(at: url) {
      throw IntegrationError(
        "\(url.path) already exists and isn't managed by Baby. Move it aside to install Baby's hooks."
      )
    }
    var hooks: [String: Any] = [:]
    for (event, action) in copilotEvents {
      hooks[event] = [
        [
          "type": "command",
          "bash": HookConvention.shellCommand(helper: helper, action: action, agent: .copilot),
          "timeoutSec": 5,
        ]
      ]
    }
    let root: [String: Any] = [
      "version": 1,
      "hooks": hooks,
    ]
    try ConfigFiles.writeJSONObject(root, to: url)
  }

  private static func uninstallCopilot(in env: AgentEnvironment) throws {
    let url = configURL(for: .copilot, in: env)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    guard isManagedCopilotHooksFile(at: url) else { return }
    try FileManager.default.removeItem(at: url)
  }
}
