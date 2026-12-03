import { afterAll, describe, expect, test } from "bun:test";
import { createServer } from "net";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";

// A remote install does not ship this Mac's bridge binary: it bakes the host's
// socket path and a python relay into the extension. This is that copy — the
// shipped source with the installer's three patches, a stand-in relay in place
// of the host's script — and a blocking request must go through the relay.
const dir = mkdtempSync(join(tmpdir(), "codeisland-pi-relay-"));
const socketPath = join(dir, "island.sock");
const codeislandDir = join(dir, ".codeisland");
const relayPath = join(codeislandDir, "codeisland-remote-hook.py");
const argvLog = join(dir, "relay-argv.txt");
mkdirSync(codeislandDir, { recursive: true });
writeFileSync(
  relayPath,
  [
    "import pathlib, sys",
    `pathlib.Path(${JSON.stringify(argvLog)}).write_text(" ".join(sys.argv[1:]))`,
    `print('{"hookSpecificOutput": {"decision": {"behavior": "deny"}}}')`,
  ].join("\n"),
);
chmodSync(relayPath, 0o755);

const uid = process.getuid!();
const sourcePath = join(import.meta.dir, "../../Sources/CodeIsland/Resources/codeisland-pi.ts");
const patched = readFileSync(sourcePath, "utf8")
  .replace('const BAKED_SOCKET_PATH = "";', `const BAKED_SOCKET_PATH = ${JSON.stringify(socketPath)};`)
  .replace(
    "const BAKED_SOCKET_OWNER_UID: number | undefined = undefined;",
    `const BAKED_SOCKET_OWNER_UID: number | undefined = ${uid};`,
  )
  .replace('const BAKED_RELAY_SOCKET = "";', `const BAKED_RELAY_SOCKET = ${JSON.stringify(socketPath)};`);
const patchedPath = join(dir, "codeisland-pi-remote.ts");
writeFileSync(patchedPath, patched);

// The relay checks the socket's owner before it runs, so one this user owns
// has to be there. Nothing connects to it: the stand-in relay answers.
const island = createServer((sock) => {
  sock.on("data", () => {});
  sock.on("end", () => sock.end());
});
await new Promise<void>((resolve) => island.listen(socketPath, resolve));

const saved = { HOME: process.env.HOME };
process.env.HOME = dir;
const { default: codeislandExtension } = await import(patchedPath);

afterAll(async () => {
  for (const [key, value] of Object.entries(saved)) {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  }
  await new Promise<void>((resolve) => island.close(() => resolve()));
  rmSync(dir, { recursive: true, force: true });
});

type Handler = (event: unknown, ctx: unknown) => unknown;

function loadExtension(sessionId: string) {
  const handlers = new Map<string, Handler>();
  codeislandExtension({
    on: (name: string, handler: Handler) => {
      handlers.set(name, handler);
    },
    getSessionName: () => undefined,
  } as never);
  const ctx = { cwd: "/repo", sessionManager: { getSessionId: () => sessionId } };
  return async (name: string, event: Record<string, unknown> = {}) =>
    handlers.get(name)?.({ type: name, ...event }, ctx);
}

describe("a remote install's blocking client", () => {
  test("a dangerous bash call is answered by the python relay, not the bridge", async () => {
    const fire = loadExtension("remote-relay");

    const result = (await fire("tool_call", {
      toolName: "bash",
      toolCallId: "call-1",
      input: { command: "rm -rf /tmp/whatever" },
    })) as { block?: boolean; reason?: string } | undefined;

    expect(result?.block).toBe(true);
    expect(result?.reason).toBe("Blocked by CodeIsland");

    const argv = readFileSync(argvLog, "utf8");
    expect(argv).toContain("--relay");
    expect(argv).toContain(`--socket ${socketPath}`);
    expect(argv).toContain(`--socket-owner ${uid}`);
  });
});
