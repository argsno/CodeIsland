# CodeIsland Project Memory

## Architecture: Bridge + Server Permission Routing

Two files must stay in sync for permission/blocking events:
- `Sources/CodeIslandBridge/main.swift` — `isPermission` flag (controls socket blocking)
- `Sources/CodeIsland/HookServer.swift` — `routeKind(for:)` (controls UI routing)

**Always update both** when adding new CLI source support. See rule:
`.omg/rules/learned/hookserver-and-bridge-permission-routing-must-stay-in-sync.md`

---

## Gemini-Based CLI Sources

Both `--source gemini` (agy) and `--source google-antigravity` share hook
payload structure. They both:
- Send `hook_event_name: "PreToolUse"` in JSON (not `"BeforeTool"`)
- Omit `cwd` — bridge injects it from `FileManager.default.currentDirectoryPath`
- Need `PreToolUse` treated as a blocking permission event

Use `isGeminiBasedSource = (source == "gemini" || source == "google-antigravity")`
as a named variable rather than duplicating inline checks.

See rules:
- `.omg/rules/learned/agy-hook-event-name-is-pretooluse.md`
- `.omg/rules/learned/gemini-bridge-inject-cwd.md`
- `.omg/rules/learned/gemini-and-google-antigravity-are-both-gemini-based.md`
- `.omg/rules/learned/google_antigravity_toolcall_payload.md`
- `.omg/rules/learned/terminal_focus_stealing_bridge_delay.md`

---

## Testing agy Hook Events

**Never run `agy` from within the agent's `run_command` tool** — it hangs (no TTY).

To test bridge+server pipeline end-to-end, pipe a mock payload:
```bash
echo '{"hook_event_name":"PreToolUse","session_id":"test","tool_name":"Bash","tool_input":{"command":"rm -rf bar"}}' \
  | CODEISLAND_DEBUG=1 /Users/matthewgold/.codeisland/codeisland-bridge --source gemini --event BeforeTool
```

Instruct the user to run `agy` from their own interactive terminal for real tests.

See rule: `.omg/rules/learned/agy-cannot-run-in-background-agent-shell.md`

---

## Build & Deploy

```bash
./build.sh               # arm64-only build + bundle
cp -R .build/release/CodeIsland.app /Applications/CodeIsland.app
pkill -x CodeIsland; open /Applications/CodeIsland.app
```

Bridge binary auto-extracts from app bundle to `~/.codeisland/codeisland-bridge` on first launch.

See rule:
- `.omg/rules/learned/macos_app_bundle_overwrite.md`

---

## Multiplexer env is inherited, not proof of origin

`REX_*` (and the same goes for `HERDR_*`) reaches every process of an app started
from that multiplexer's pane — `open -a Ghostty` inside Rex puts `REX_BLOCK` into
Ghostty and every shell it starts. A payload naming a pane therefore does not
mean the agent runs in it; the id can even point at a pane closed hours earlier.
Route on the terminal the hook reported (`TERM_PROGRAM` / `__CFBundleIdentifier`)
and keep the pane id for locating the target only. Rex's own PTY is
`TERM_PROGRAM=rex` with no bundle id; see `RexController.shouldRoute`.

