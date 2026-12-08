import BabyControl
import BabyIntegrations
import Foundation
import Testing

@testable import BabyCLI

@Test func parsesHookCommands() throws {
  let cases: [String: ([String], Command)] = [
    "hold minimal": (["hook", "hold"], .hook(.hold, HookOptions())),
    "hold full": (
      [
        "hook", "hold", "--agent", "antigravity", "--for", "90m", "--pid", "4242",
        "--id", "study-group", "--label", "Greendale",
      ],
      .hook(
        .hold,
        HookOptions(
          agent: "antigravity", seconds: 5400, pid: 4242, id: "study-group", label: "Greendale"))
    ),
    "hold equals syntax": (
      ["hook", "hold", "--agent=claude", "--for=2h"],
      .hook(.hold, HookOptions(agent: "claude", seconds: 7200))
    ),
    "release": (
      ["hook", "release", "--agent", "codex", "--pid", "99"],
      .hook(.release, HookOptions(agent: "codex", pid: 99))
    ),
  ]
  for (name, tc) in cases {
    let (arguments, want) = tc
    #expect(try Command.parse(arguments) == want, "\(name)")
  }
}

@Test func rejectsBadHookCommandLines() {
  let cases: [String: ([String], String)] = [
    "missing action": (["hook"], "hook needs hold or release"),
    "unknown action": (["hook", "pause"], "hook needs hold or release"),
    "release with duration": (["hook", "release", "--for", "1h"], "unknown option --for"),
    "release with label": (["hook", "release", "--label", "Troy"], "unknown option --label"),
    "empty agent": (["hook", "hold", "--agent="], "--agent needs a value"),
    "positional": (["hook", "hold", "extra"], "unexpected argument extra"),
  ]
  for (name, tc) in cases {
    let (arguments, want) = tc
    #expect(throws: UsageError(message: want), "\(name)") { try Command.parse(arguments) }
  }
}

@Test func parsesHookPayloadsDefensively() {
  let agy = HookPayload.parse(
    Data(#"{"conversationId": "conv-troy-123", "fullyIdle": false}"#.utf8))
  #expect(agy == HookPayload(sessionID: "conv-troy-123", fullyIdle: false))

  let claude = HookPayload.parse(Data(#"{"session_id": "sess-abed-456"}"#.utf8))
  #expect(claude == HookPayload(sessionID: "sess-abed-456", fullyIdle: nil))

  let camel = HookPayload.parse(Data(#"{"sessionId": "sess-annie-789"}"#.utf8))
  #expect(camel == HookPayload(sessionID: "sess-annie-789", fullyIdle: nil))

  #expect(HookPayload.parse(Data()) == HookPayload())
  #expect(HookPayload.parse(Data("not json".utf8)) == HookPayload())
  #expect(HookPayload.parse(Data("[1, 2, 3]".utf8)) == HookPayload())
}

@Test func findsNearestNonShellAncestorPID() {
  let tree: [Int32: ProcessParentInfo] = [
    500: ProcessParentInfo(parent: 400, name: "/bin/sh"),
    400: ProcessParentInfo(parent: 300, name: "-zsh"),
    300: ProcessParentInfo(parent: 200, name: "env"),
    200: ProcessParentInfo(parent: 1, name: "/Applications/Antigravity.app/Contents/MacOS/agy"),
  ]
  #expect(findAgentPID(startingAt: 500, inspect: { tree[$0] }) == 200)

  // Stops safely on cycles or missing entries.
  let cycle: [Int32: ProcessParentInfo] = [
    10: ProcessParentInfo(parent: 11, name: "bash"),
    11: ProcessParentInfo(parent: 10, name: "sh"),
  ]
  #expect(findAgentPID(startingAt: 10, inspect: { cycle[$0] }) == nil)
  #expect(findAgentPID(startingAt: 999, inspect: { tree[$0] }) == nil)
}

@Test func buildsHookRequestsAndRespectsFullyIdle() {
  let hold = hookRequest(
    action: .hold,
    options: HookOptions(agent: "antigravity"),
    payload: HookPayload(sessionID: "ec33ebf9-0cba-4100-8142-c61503f6c587", fullyIdle: nil),
    resolvePID: { 5150 })
  #expect(
    hold
      == ControlRequest(
        command: .hold,
        id: "antigravity-ec33ebf9-0cba-4100-8142-c61503f6c587",
        label: "Antigravity (ec33ebf9-0cb)",
        seconds: HookConvention.defaultDurationSeconds,
        pid: 5150))

  // Antigravity Stop with fullyIdle == false must NOT release the lease.
  let skippedRelease = hookRequest(
    action: .release,
    options: HookOptions(agent: "antigravity"),
    payload: HookPayload(sessionID: "ec33ebf9-0cba-4100-8142-c61503f6c587", fullyIdle: false),
    resolvePID: { 5150 })
  #expect(skippedRelease == nil)

  // Antigravity Stop with fullyIdle == true releases the matching lease ID.
  let release = hookRequest(
    action: .release,
    options: HookOptions(agent: "antigravity"),
    payload: HookPayload(sessionID: "ec33ebf9-0cba-4100-8142-c61503f6c587", fullyIdle: true),
    resolvePID: { 5150 })
  #expect(
    release
      == ControlRequest(command: .release, id: "antigravity-ec33ebf9-0cba-4100-8142-c61503f6c587"))

  // Without a session ID, falls back to agent-PID and respects explicit --pid.
  let fallback = hookRequest(
    action: .hold,
    options: HookOptions(agent: "pi", pid: 8080),
    payload: HookPayload(),
    resolvePID: { 9999 })
  #expect(
    fallback
      == ControlRequest(
        command: .hold,
        id: "pi-8080",
        label: "Pi",
        seconds: HookConvention.defaultDurationSeconds,
        pid: 8080))

  // Copilot CLI uses sessionId from stdin and formats the Copilot CLI label.
  let copilotHold = hookRequest(
    action: .hold,
    options: HookOptions(agent: "copilot"),
    payload: HookPayload(sessionID: "copilot-sess-1234567890", fullyIdle: nil),
    resolvePID: { 6060 })
  #expect(
    copilotHold
      == ControlRequest(
        command: .hold,
        id: "copilot-copilot-sess-1234567890",
        label: "Copilot CLI (copilot-sess)",
        seconds: HookConvention.defaultDurationSeconds,
        pid: 6060))

  let copilotRelease = hookRequest(
    action: .release,
    options: HookOptions(agent: "copilot"),
    payload: HookPayload(sessionID: "copilot-sess-1234567890", fullyIdle: nil),
    resolvePID: { 6060 })
  #expect(
    copilotRelease
      == ControlRequest(command: .release, id: "copilot-copilot-sess-1234567890"))

  #expect(Agent(identifier: "copilot") == .copilot)
  #expect(Agent(identifier: "copilot-cli") == .copilot)
  #expect(Agent(identifier: "github-copilot") == .copilot)
}
