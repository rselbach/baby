import Foundation

/// Coding agents that Baby can integrate with via lifecycle hooks or plugins.
public enum Agent: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
  case antigravity
  case claude
  case codex
  case copilot
  case opencode
  case pi

  public var id: String { rawValue }

  /// Human-readable agent name shown in settings and lease labels.
  public var displayName: String {
    switch self {
    case .antigravity: "Antigravity"
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .copilot: "Copilot CLI"
    case .opencode: "OpenCode"
    case .pi: "Pi"
    }
  }

  /// Looks up a known agent by its CLI identifier (case-insensitive).
  public init?(identifier: String) {
    switch identifier.lowercased() {
    case "antigravity", "agy": self = .antigravity
    case "claude", "claude-code": self = .claude
    case "codex": self = .codex
    case "copilot", "copilot-cli", "github-copilot": self = .copilot
    case "opencode": self = .opencode
    case "pi": self = .pi
    default: return nil
    }
  }
}

/// The lease transition a coding agent hook asks Baby to perform.
public enum HookAction: String, Equatable, Sendable {
  case hold
  case release
}

/// Shared conventions for hook commands and lease identifiers.
public enum HookConvention {
  /// Default lease duration for agent hooks when no `--for` is given.
  /// Safety backstop in case a turn is abandoned without firing a release hook.
  public static let defaultDurationSeconds: Double = 2 * 60 * 60

  /// Shell command Baby installs into command-hook configs.
  /// Guards against Baby.app being moved or deleted so hooks fail open.
  public static func shellCommand(helper: URL, action: HookAction, agent: Agent) -> String {
    let quoted = shellQuote(helper.path)
    return "[ -x \(quoted) ] && \(quoted) hook \(action.rawValue) --agent \(agent.rawValue) || true"
  }

  /// Reports whether `command` is a Baby-managed hook command, regardless of
  /// where Baby.app lived when it was installed.
  public static func isBabyHookCommand(_ command: String) -> Bool {
    command.contains("Contents/Helpers/baby")
      && (command.contains(" hook hold ") || command.contains(" hook release "))
  }

  /// Wraps `value` in POSIX single quotes, escaping embedded single quotes.
  public static func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  /// Builds a valid Baby lease ID (1...64 chars in `[A-Za-z0-9._-]`, never `"user"`).
  public static func leaseID(
    explicitID: String?,
    agentIdentifier: String?,
    sessionID: String?,
    pid: Int32?
  ) -> String {
    if let explicitID, !explicitID.isEmpty {
      return boundedLeaseID(prefix: nil, body: sanitizeIDComponent(explicitID))
    }
    let rawPrefix = agentIdentifier.flatMap { $0.isEmpty ? nil : sanitizeIDComponent($0.lowercased()) }
    let prefix = rawPrefix.flatMap { $0.isEmpty ? nil : $0 } ?? "agent"
    if let sessionID, !sessionID.isEmpty {
      let cleanSession = sanitizeIDComponent(sessionID)
      if !cleanSession.isEmpty {
        return boundedLeaseID(prefix: prefix, body: cleanSession, rawForHash: sessionID)
      }
    }
    if let pid, pid > 0 {
      return boundedLeaseID(prefix: prefix, body: "\(pid)")
    }
    return boundedLeaseID(prefix: nil, body: prefix)
  }

  /// Builds a human-readable lease label for an agent hook.
  public static func leaseLabel(
    explicitLabel: String?,
    agentIdentifier: String?,
    sessionID: String?
  ) -> String {
    let base: String
    if let explicitLabel, !explicitLabel.isEmpty {
      base = explicitLabel
    } else if let agentIdentifier, let known = Agent(identifier: agentIdentifier) {
      base = known.displayName
    } else if let agentIdentifier, !agentIdentifier.isEmpty {
      base = agentIdentifier
    } else {
      base = "Agent"
    }
    guard let sessionID, !sessionID.isEmpty else { return base }
    let short = String(sessionID.prefix(12))
    return "\(base) (\(short))"
  }

  private static let allowedIDCharacters = Set(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

  private static func sanitizeIDComponent(_ value: String) -> String {
    var result = ""
    result.reserveCapacity(value.count)
    for character in value {
      if allowedIDCharacters.contains(character) {
        result.append(character)
      } else {
        result.append("-")
      }
    }
    while result.contains("--") {
      result = result.replacingOccurrences(of: "--", with: "-")
    }
    return result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
  }

  private static func boundedLeaseID(
    prefix: String?, body: String, rawForHash: String? = nil
  ) -> String {
    var candidate: String
    if let prefix, !prefix.isEmpty {
      candidate = "\(prefix)-\(body)"
    } else {
      candidate = body
    }
    if candidate.isEmpty || candidate == "user" {
      candidate = "agent-lease"
    }
    if candidate.count <= 64 {
      return candidate
    }
    // Keep a readable prefix plus a deterministic 8-hex-char FNV-1a suffix so
    // hold and release always map long session IDs to the same lease ID.
    let hash = fnv1a64Hex(rawForHash ?? candidate)
    let suffix = "-\(hash.prefix(8))"
    let kept = String(candidate.prefix(64 - suffix.count))
    return kept + suffix
  }

  private static func fnv1a64Hex(_ text: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01b3
    }
    let hex = String(hash, radix: 16, uppercase: false)
    return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
  }
}
