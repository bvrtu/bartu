# Integration security (activity API, protocol 2)

Local tools — developer agents such as Claude Code or Codex, build scripts —
can show activities in the notch and receive button clicks (Approve / Deny).
Because a click can confirm a real action, the channel is authenticated.

## Threat model

| Threat | Mitigation |
|---|---|
| Another user on the Mac | Socket is `0600` in the user's Application Support folder (created under `umask 077`). |
| Any local process of the same user posting fake approvals or reading clicks | No request is accepted without a **registered integration token**. A click is delivered only to the open connection of the integration that posted that activity. |
| A trusted app (Terminal) implying trust for everything it launches | Trust is **per integration** (a token the user approved), not per app. Terminal being trusted means nothing by itself. |
| A token copied to a different app | Each integration is **bound to the code-signing identity** of the app it registered from (`TEAMID:bundle id`, `noteam:identifier` for Apple / ad-hoc code, or the executable path when unsigned). A request whose caller identity differs is refused (`identity_mismatch`). |
| Token theft from app storage | The app stores only the token's **SHA-256** (Keychain, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, service `com.bartuerdem.Bartu.integrations`). The raw token is returned once, at registration. |
| Timing attacks on comparison | Digests are compared in constant time. |
| Replay within a connection | Optional strictly increasing `seq` per connection; a repeated / older `seq` is `replayed`. (Across connections, a recorded request is only useful to someone who already holds the token.) |
| Flooding / resource exhaustion | ≤16 connections; ≤20 frames/s per connection; ≤30 requests burst, 3/s sustained per integration; ≤3 pending registrations per identity, ≤8 in total, ≤3 registration attempts per identity then 1 per 20 s; ≤20 activities; 16 KB frames; 64 KB outgoing backlog per connection. |
| Malformed input | Frames must be UTF-8 JSON with a supported `protocolVersion`; fields are clipped and sanitized (SF Symbol names, bundle ids only); nothing sent is executed, opened or used as a path. |
| Code execution | None: data only. Button ids are echoed back to the owning integration. |
| Covering notifications | External activities never outrank notifications. |

Not in scope: an attacker who already runs code as the same user can also
read that user's Keychain items the `security` tool created and inspect
process arguments — the design raises the bar against *other apps and
casual spoofing*, it can't isolate the user from their own processes.

## Protocol

One JSON object per line, UTF-8, ≤16 KB.

Every frame:

```json
{"protocolVersion": "2.0", "schemaVersion": 1, ...}
```

A different major version (including frames without `protocolVersion`,
i.e. protocol 1) is refused:

```json
{"ok": false, "error": "unsupported_protocol", "supported": "2.x"}
```

### Registration (once per integration)

```json
→ {"protocolVersion":"2.0","type":"register","name":"Claude Code"}
← {"ok":true,"pending":"approval"}
   … the notch shows “Claude Code” wants to show activities — Allow / Deny …
← {"ok":true,"type":"registered","integration":"int_…","token":"<43 chars>"}
```

The client stores `integration` and `token` (the bundled script uses the
login Keychain, service "Bartu Activity", account = name).

### Activities

```json
→ {"protocolVersion":"2.0","schemaVersion":1,"integration":"int_…","token":"…",
   "seq":1,"id":"build","title":"Building","state":"working","close":true}
← {"ok":true}
```

- `close: true` — the server hangs up after replying (fire-and-forget).
- A peer that half-closes (e.g. `nc` after stdin EOF) still gets its
  replies for 1 s.
- Buttons: `"actions":[{"id":"approve","title":"Approve"}]`; a click sends
  `{"id":"build","action":"approve"}` to that integration's connection.

### Rotation and revocation

```json
→ {"protocolVersion":"2.0","type":"rotate","integration":"int_…","token":"<old>"}
← {"ok":true,"type":"rotated","integration":"int_…","token":"<new>"}
```

The old token stops working at once. **Revoke** (Settings › Extensions)
deletes the digest; the integration is refused with `revoked` and its
activities disappear. **Forget** also removes the record. A revoked
client (the bundled script) deletes its stored token and registers again —
which asks the user again.

### Errors

`malformed`, `invalid_utf8`, `frame_too_large` (connection closed),
`unsupported_protocol`, `unauthenticated`, `unknown_integration`,
`revoked`, `identity_mismatch`, `replayed`, `too_many_pending`,
`rate_limited`, `denied`, `missing_id`, `missing_title`.

## Implementation

| Piece | File |
|---|---|
| Frames, versions, errors, framer, write buffer, rate limiter (pure) | `Modules/Extensions/IntegrationProtocol.swift` |
| Tokens, digests, Keychain store, code identity, registry | `Modules/Extensions/IntegrationRegistry.swift` |
| Registration, authentication, limits, click delivery | `Modules/Extensions/ExtensionHub.swift` |
| Socket IO (non-blocking, partial writes, half-close, teardown) | `Modules/Extensions/ActivitySocketServer.swift` |
| Client | `scripts/notch-activity` (+ hooks, which never block: an unregistered hook registers in the background and skips that event) |

Tests: `BartuKitTests/IntegrationSecurityTests.swift` —
truncated frames, oversized frames (pure and over a real socket), partial
writes and would-block, overflow, invalid UTF-8, protocol mismatch,
registration approve / deny, unauthenticated / forged / stolen tokens,
revocation, rotation, pending limits, rate limits, replay, reconnect,
click delivery only to the owner.

## Migration from protocol 1

Protocol-1 trust decisions ("Allow Terminal") are no longer used: they
trusted whole apps. Existing tools re-register once; the bundled scripts
do it automatically.
