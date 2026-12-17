import Foundation

/// Generates drop-in plugin/extension files for agents that execute in-process
/// JS/TS plugins instead of shell command hooks.
enum PluginTemplates {
  /// OpenCode global plugin installed at `~/.config/opencode/plugins/baby.js`.
  /// Supports both OpenCode V2 (`default.setup`) and V1 (`default.server` / `BabyPlugin`).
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

      function handleEvent(event, active) {
        const props = event?.data ?? event?.properties ?? {};
        const sessionID = props.sessionID ?? props.sessionId ?? props.info?.id ?? "";
        switch (event?.type) {
          case "session.status": {
            const kind = props.status?.type;
            if (kind === "busy" || kind === "retry") {
              active.add(sessionID);
              notifyBaby("hold", sessionID);
            } else if (kind === "idle") {
              active.delete(sessionID);
              notifyBaby("release", sessionID);
            }
            break;
          }
          case "session.execution.started":
            active.add(sessionID);
            notifyBaby("hold", sessionID);
            break;
          case "session.execution.succeeded":
          case "session.execution.failed":
          case "session.execution.interrupted":
          case "session.idle":
          case "session.error":
          case "session.deleted":
          case "session.archived":
            active.delete(sessionID);
            notifyBaby("release", sessionID);
            break;
        }
      }

      function releaseAll(active) {
        for (const sessionID of active) {
          notifyBaby("release", sessionID);
        }
        active.clear();
      }

      const server = async () => {
        const active = new Set();
        return {
          event: async ({ event }) => {
            handleEvent(event, active);
          },
          dispose: async () => {
            releaseAll(active);
          },
        };
      };

      const setup = (ctx) => {
        if (typeof ctx?.event?.subscribe !== "function") return;
        const active = new Set();
        const abort = new AbortController();
        void (async () => {
          try {
            for await (const event of ctx.event.subscribe({ signal: abort.signal })) {
              handleEvent(event, active);
            }
          } catch {}
        })();
        return () => {
          abort.abort();
          releaseAll(active);
        };
      };

      export const BabyPlugin = server;

      export default { id: "baby", server, setup };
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
