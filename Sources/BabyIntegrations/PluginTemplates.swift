import Foundation

/// Generates drop-in plugin/extension files for agents that execute in-process
/// JS/TS plugins instead of shell command hooks.
enum PluginTemplates {
  /// OpenCode global plugin installed at `~/.config/opencode/plugins/baby.js`.
  static func openCodePlugin(helper: URL) -> String {
    let encodedPath = jsStringLiteral(helper.path)
    return """
      \(ConfigFiles.managedHeader)
      import { spawn } from "node:child_process";

      const BABY_HELPER = \(encodedPath);

      function notifyBaby(action, sessionID) {
        try {
          const child = spawn(
            BABY_HELPER,
            ["hook", action, "--agent", "opencode", "--pid", String(process.pid)],
            { stdio: ["pipe", "ignore", "ignore"] },
          );
          child.on("error", () => {});
          if (child.stdin) {
            child.stdin.on("error", () => {});
            child.stdin.end(JSON.stringify(sessionID ? { session_id: sessionID } : {}));
          }
          child.unref();
        } catch {}
      }

      export const BabyPlugin = async () => ({
        event: async ({ event }) => {
          const props = event?.properties ?? event?.data ?? {};
          const sessionID = props.sessionID ?? props.sessionId ?? props.info?.id ?? "";
          switch (event?.type) {
            case "session.status": {
              const kind = props.status?.type;
              if (kind === "busy" || kind === "retry") {
                notifyBaby("hold", sessionID);
              } else if (kind === "idle") {
                notifyBaby("release", sessionID);
              }
              break;
            }
            case "session.idle":
            case "session.error":
            case "session.deleted":
              notifyBaby("release", sessionID);
              break;
          }
        },
      });

      export default BabyPlugin;
      """
  }

  /// Pi coding agent extension installed at `~/.pi/agent/extensions/baby.ts`.
  static func piExtension(helper: URL) -> String {
    let encodedPath = jsStringLiteral(helper.path)
    return """
      \(ConfigFiles.managedHeader)
      import { spawn } from "node:child_process";

      const BABY_HELPER = \(encodedPath);

      function notifyBaby(action: "hold" | "release", ctx: any) {
        try {
          const sessionID = ctx?.sessionManager?.getSessionId?.() ?? "";
          const child = spawn(
            BABY_HELPER,
            ["hook", action, "--agent", "pi", "--pid", String(process.pid)],
            { stdio: ["pipe", "ignore", "ignore"] },
          );
          child.on("error", () => {});
          if (child.stdin) {
            child.stdin.on("error", () => {});
            child.stdin.end(JSON.stringify(sessionID ? { session_id: sessionID } : {}));
          }
          child.unref();
        } catch {}
      }

      export default function (pi: any) {
        pi.on("agent_start", async (_event: any, ctx: any) => {
          notifyBaby("hold", ctx);
        });
        pi.on("turn_start", async (_event: any, ctx: any) => {
          notifyBaby("hold", ctx);
        });
        pi.on("agent_end", async (_event: any, ctx: any) => {
          notifyBaby("release", ctx);
        });
        pi.on("session_shutdown", async (_event: any, ctx: any) => {
          notifyBaby("release", ctx);
        });
      }
      """
  }

  private static func jsStringLiteral(_ value: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    guard let data = try? encoder.encode(value),
      let encoded = String(data: data, encoding: .utf8)
    else {
      return "\"\""
    }
    return encoded
  }
}
