import BabyControl
import BabyIntegrations
import Darwin
import Foundation

/// Options accepted by `baby hook hold` and `baby hook release`.
struct HookOptions: Equatable {
  var agent: String?
  var seconds: Double?
  var pid: Int32?
  var id: String?
  var label: String?
}

/// Fields extracted from an agent hook's JSON stdin payload.
struct HookPayload: Equatable {
  var sessionID: String?
  var fullyIdle: Bool?

  /// Parses JSON sent to a hook on stdin. Empty or non-JSON input returns an
  /// empty payload rather than failing the hook.
  static func parse(_ data: Data) -> HookPayload {
    guard !data.isEmpty,
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
      return HookPayload()
    }
    let sessionID =
      ["conversationId", "session_id", "sessionId", "thread_id", "threadId"]
      .lazy
      .compactMap { object[$0] as? String }
      .first { !$0.isEmpty }
    let fullyIdle = object["fullyIdle"] as? Bool
    return HookPayload(sessionID: sessionID, fullyIdle: fullyIdle)
  }
}

/// Parent link and executable name for a running process.
struct ProcessParentInfo: Equatable {
  let parent: Int32
  let name: String
}

private let shellNames: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "login"]

/// Reads parent PID and executable basename for `pid` from XNU without spawning `ps`.
func systemProcessInfo(_ pid: Int32) -> ProcessParentInfo? {
  var info = proc_bsdinfo()
  let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
  guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
  let name: String
  if let fullName = processName(pid) {
    name = fullName
  } else {
    name = withUnsafePointer(to: info.pbi_comm) { pointer in
      pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) {
        String(cString: $0)
      }
    }
  }
  return ProcessParentInfo(parent: Int32(info.pbi_ppid), name: name)
}

/// Walks ancestors starting at `startPID` to find the nearest non-shell process,
/// which is the agent whose exit should end the lease.
func findAgentPID(
  startingAt startPID: Int32 = getppid(),
  inspect: (Int32) -> ProcessParentInfo? = systemProcessInfo
) -> Int32? {
  var pid = startPID
  var visited: Set<Int32> = []
  while pid > 1, visited.insert(pid).inserted, visited.count <= 64 {
    guard let info = inspect(pid) else { return nil }
    var basename = URL(filePath: info.name).lastPathComponent
    if basename.hasPrefix("-") {
      basename.removeFirst()
    }
    if !shellNames.contains(basename.lowercased()) {
      return pid
    }
    pid = info.parent
  }
  return nil
}

/// Builds the control request a hook should send to Baby, or `nil` when the
/// hook should be a no-op (such as Antigravity's Stop with `fullyIdle: false`).
func hookRequest(
  action: HookAction,
  options: HookOptions,
  payload: HookPayload,
  resolvePID: () -> Int32? = { findAgentPID() }
) -> ControlRequest? {
  if action == .release, payload.fullyIdle == false {
    return nil
  }
  let pid = options.pid ?? resolvePID()
  let id = HookConvention.leaseID(
    explicitID: options.id,
    agentIdentifier: options.agent,
    sessionID: payload.sessionID,
    pid: pid)
  switch action {
  case .release:
    return ControlRequest(command: .release, id: id)
  case .hold:
    let label = HookConvention.leaseLabel(
      explicitLabel: options.label,
      agentIdentifier: options.agent,
      sessionID: payload.sessionID)
    let seconds = options.seconds ?? HookConvention.defaultDurationSeconds
    return ControlRequest(command: .hold, id: id, label: label, seconds: seconds, pid: pid)
  }
}

/// Executes a coding-agent hook. Fails open and prints nothing to stdout so
/// hooks never interfere with an agent's stdout JSON contract.
func runHook(action: HookAction, options: HookOptions) {
  let payload: HookPayload
  if isatty(STDIN_FILENO) == 0 {
    let data = FileHandle.standardInput.readData(ofLength: 1_048_576)
    payload = HookPayload.parse(data)
  } else {
    payload = HookPayload()
  }
  guard let request = hookRequest(action: action, options: options, payload: payload) else {
    return
  }
  // Keep hook latency well within a 5-second agent hook timeout.
  var connection = BabyConnection()
  connection.attempts = 30
  _ = try? send(request, launch: action == .hold, via: connection)
}
