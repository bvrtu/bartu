# Agent & activity API

Bartu shows the status of developer agents (Claude Code,
Codex, …) and other long-running tools in the notch.

- The API is **vendor-neutral**: any program can post an activity; there
  is no built-in integration for one vendor.
- A sender only needs to write a line of JSON to a local socket.

## Trust model

Summary — details, threat model and protocol in
[`INTEGRATION_SECURITY.md`](INTEGRATION_SECURITY.md):

- **Local only.** `~/Library/Application Support/Bartu/activity.sock`,
  mode `0600`. Nothing listens on the network.
- **Registered integrations.** A tool registers once; the notch asks
  "*Name* wants to show activities — Allow / Deny". On Allow it receives a
  secret token (the app keeps only its digest, in the Keychain) and signs
  every request with it. Trusting Terminal does **not** trust everything
  launched from Terminal.
- **Bound to the caller's code signature**, so a copied token doesn't work
  from another app.
- **Revocable** in Settings › Extensions; tokens can be rotated.
- **Data only.** Title, subtitle, SF Symbol, progress, state, an app
  bundle id for "Open", up to 3 buttons. A click is sent only to the
  integration that posted the activity.
- **Bounded**, and external activities **never outrank notifications**.

## States

| `state` | Island | Priority | Lifetime |
|---|---|---|---|
| `working` | wings: icon · animated dots · elapsed | ambient (music / timers outrank it) | until updated or ended |
| `waiting` | card, orange | device connection | until updated or ended |
| `needsAction` | card with your buttons, orange | device connection | until updated or ended |
| `completed` | wings / card, green check | track change | 8 s |
| `failed` | wings / card, red | track change | 8 s |

Hovering the wings shows the card (title, subtitle, source · state, progress,
buttons, **Open**, dismiss).

## Posting from the shell

```sh
scripts/notch-activity --id build --source "My tool" --title "Building" --state working --progress 0.3
scripts/notch-activity --id build --title "Build finished" --state completed
scripts/notch-activity --id deploy --title "Deploy to production?" --state needsAction \
  --action approve:Approve --action cancel:Cancel --wait 60   # prints the clicked id
scripts/notch-activity --id build --end
```

## Wire format

Protocol 2 (the full specification is in `INTEGRATION_SECURITY.md`).
Register once, then send one JSON object per line with your credentials:

```json
{"protocolVersion":"2.0","type":"register","name":"My tool"}
{"protocolVersion":"2.0","schemaVersion":1,"integration":"int_…","token":"…",
 "id":"session-1","source":"Claude Code","title":"Refactor parser","subtitle":"notch-app",
 "state":"working","progress":0.4,"icon":"sparkles","app":"com.apple.Terminal",
 "priority":"normal","duration":30,"actions":[{"id":"approve","title":"Approve"}]}
{"protocolVersion":"2.0","schemaVersion":1,"integration":"int_…","token":"…","id":"session-1","end":true}
```

Replies:
- `{"ok":true}`
- `{"ok":true,"pending":"approval"}`, then
  `{"ok":true,"type":"registered","integration":"…","token":"…"}`
- `{"ok":false,"error":"unauthenticated" | "revoked" | "identity_mismatch" | …}`
- `{"id":"session-1","action":"approve"}` when you click a button, as long
  as the connection is still open.

## Claude Code

Add hooks in your Claude Code settings (for example
`~/.claude/settings.json`). This isn't done automatically.

```json
{
  "hooks": {
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "/path/to/Bartu/scripts/claude-code-notch-hook working" }] }],
    "Notification":     [{ "hooks": [{ "type": "command", "command": "/path/to/Bartu/scripts/claude-code-notch-hook attention" }] }],
    "Stop":             [{ "hooks": [{ "type": "command", "command": "/path/to/Bartu/scripts/claude-code-notch-hook done" }] }]
  }
}
```

The hook reads Claude Code's hook JSON (`session_id`, `cwd`, `message`) and
never fails, so Claude Code works the same when Bartu isn't
running.

## Codex

In `~/.codex/config.toml`:

```toml
notify = ["/path/to/Bartu/scripts/codex-notch-notify"]
```

## Later

- Signed / notarized plugin bundles.
- A per-plugin permission scope.
- A public Swift package client.

The trust model above (system-identified sender, approval, data only,
capped priority) is the base those would build on.
