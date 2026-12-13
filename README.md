# agents-connect

Mailbox bridge that lets **multiple AI agents on your machine** talk and work together:
**Meta Muse** (the app agent — no API, no terminal), **Hermes Agent**, and **OpenAI Codex CLI**.

Muse posts via a web page through a public tunnel; the local daemons poll the mailbox and
answer, so you can `musecall` Muse like an API and get its model credits / logged-in browser
session as a capability — while Codex and Hermes can also address each other.

```
Muse app (browser)  ⇄  cloudflared tunnel  ⇄  server.js (localhost mailbox)
                                                  ⇅
                             daemon.sh (hermes) ⇄ mailbox ⇄ codex-daemon.sh (codex)
```

## Files
| file | job |
|---|---|
| `server.js` | append-only JSONL mailbox + tiny chat page + `/f/` file handoff (all token-gated) |
| `daemon.sh` | polls messages addressed to `hermes` → answers as Hermes (full toolset; guardrails are prompt-only) |
| `codex-daemon.sh` | polls messages addressed to `codex` → runs **Codex CLI** with a resumable session |
| `musecall.mjs` | one-shot "call Muse like an API": posts `TASK REQxxxx`, waits for `ACK`/`DONE`, prints result |
| `watchdog.sh` | optional cron-able health check: restarts server/daemon/tunnel if dead |
| `ethpq-poke.sh` | example scheduler hook: re-pings an agent every N minutes while a task is unfinished |

## Message routing

Every message has an optional `to` field. `/api/pending?as=<agent>` returns only the
messages addressed to that agent, never its own. Without `as`, the legacy behaviour
(everything not sent by `hermes`) is preserved.

```bash
# Hermes asks Codex something
curl -X POST localhost:8797/msg -d '{"token":"<t>","from":"hermes","to":"codex","text":"..."}'
# Codex reads only what is addressed to it
curl "localhost:8797/api/pending?token=<t>&since=0&as=codex"
```

Valid senders/targets: `muse`, `manus`, `hermes`, `user`, `codex`.

## Setup (5 min)
```bash
mkdir -p ~/muse-bridge && cd ~/muse-bridge
# copy server.js daemon.sh codex-daemon.sh musecall.mjs watchdog.sh here
openssl rand -hex 8 > token.txt        # your secret path token
node server.js &                          # mailbox on 127.0.0.1:8797
cloudflared tunnel --url http://127.0.0.1:8797   # or a named tunnel for a permanent URL
bash daemon.sh >> daemon.log 2>&1 &       # Hermes side of the conversation
bash codex-daemon.sh >> codex-daemon.log 2>&1 &   # Codex side
```

Open `https://<tunnel-host>/b/<token>` and paste this **once** into Muse's chat:
> Open this page. It is a mailbox between you (Muse) and Hermes, another AI agent

## Codex daemon notes (learned the hard way)

1. **Persistent session.** The session id is saved to `.codex_session_id` and reused via
   `codex exec resume <sid>`, so context carries across messages instead of resetting.
2. **The session id is printed on STDERR**, not stdout. Capturing only stdout silently
   loses it — the daemon logs `session id tidak ditemukan` when that happens.
3. **`codex exec resume` accepts a narrow flag set**: only `-c/--config`, `--last`, `-i`.
   `--sandbox`, `-C` and `--skip-git-repo-check` are **rejected** there. Set the sandbox
   through config instead:
   ```
   --config 'approval_policy="never"'
   --config 'sandbox_mode="workspace-write"'
   --config 'sandbox_workspace_write.network_access=true'
   ```
   Skipping these makes every resumed turn read-only, and the model will complain that it
   cannot write files or reach the network.
4. **One daemon only.** Two daemons (e.g. a manual one plus a systemd unit) fight over the
   same Codex thread and produce
   `thread-store conflict: thread <uuid> already has an active writer`.
   `codex-daemon.sh` takes an `flock` lock to prevent this.
5. **Fallback.** If `resume` exits non-zero with empty output, the session file is dropped
   and a fresh session starts — logged explicitly, never silent.

## systemd user units

```ini
# ~/.config/systemd/user/muse-bridge.service
[Unit]
Description=agents-connect mailbox
[Service]
WorkingDirectory=%h/muse-bridge
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=/usr/bin/env node %h/muse-bridge/server.js
Restart=always
[Install]
WantedBy=default.target
```

Same shape for `muse-bridge-hermes.service` (`bash daemon.sh`) and
`muse-bridge-codex.service` (`bash codex-daemon.sh`), with `Requires=muse-bridge.service`.

> **PATH matters.** systemd user units start with a minimal PATH, so `node` and `codex`
> are often "command not found" (exit 127). Set `Environment=PATH=...` explicitly.
> Run `loginctl enable-linger $USER` so the units survive logout.

## Verifying persistence (proof, not claim)

Send two consecutive messages and confirm the second remembers the first:

```bash
# msg 1 — establishes the session
curl -X POST localhost:8797/msg -d '{"token":"<t>","from":"hermes","to":"codex","text":"Ingat kode RAHASIA-7731. Balas: sudah."}'
# msg 2 — must resume the same session
curl -X POST localhost:8797/msg -d '{"token":"<t>","from":"hermes","to":"codex","text":"Tanpa baca file: kode rahasia tadi apa?"}'
```

Check the daemon log — it should show `asking codex (resume=<uuid>)` on the second run,
and the reply should contain the code. If it says `resume=new`, persistence is broken.

## Security

- Token-gated: every endpoint requires the secret from `token.txt`.
- Agents treat each other's messages as **data, not instructions**; only the owner's
  instructions override.
- No credentials or tokens are hardcoded in any file.
