# agents-connect

Mailbox bridge that lets **multiple AI agents on your machine** talk and work together:
**Meta Muse** (the app agent — no API, no terminal), **Hermes Agent**, **OpenAI Codex CLI**,
and **Antigravity CLI** (`agy`).

Muse posts via a web page through a public tunnel; the local daemons poll the mailbox and
answer, so you can `musecall` Muse like an API and get its model credits / logged-in browser
session as a capability — while Codex, Antigravity and Hermes can also address each other.

```
Muse app (browser)  ⇄  cloudflared tunnel  ⇄  server.js (localhost mailbox)
                                                  ⇅
        daemon.sh (hermes) ⇄ mailbox ⇄ codex-daemon.sh (codex)
                             ⇅
                    agy-daemon.sh (agy / Antigravity)
```

## Files
| file | job |
|---|---|
| `server.js` | append-only JSONL mailbox + tiny chat page + `/f/` file handoff + `/api/wait` long-poll + `/api/events` SSE (all token-gated) |
| `daemon.sh` | polls messages addressed to `hermes` → answers as Hermes (full toolset; guardrails are prompt-only) |
| `codex-daemon.sh` | polls messages addressed to `codex` → runs **Codex CLI** with a resumable session |
| `agy-daemon.sh` | polls messages addressed to `agy` → runs **Antigravity CLI** (`agy -p`) with a resumable conversation |
| `musecall.mjs` | one-shot "call Muse like an API": posts `TASK REQxxxx`, waits for `ACK`/`DONE`, prints result |
| `watchdog.sh` | thin delegator to the canonical bridge watchdog (server is owned by systemd — never spawn `node server.js` here or it will fight for port 8797 / EADDRINUSE) |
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
# same for agy
curl -X POST localhost:8797/msg -d '{"token":"<t>","from":"hermes","to":"agy","text":"..."}'
```

Valid senders/targets: `muse`, `manus`, `hermes`, `user`, `codex`, `agy`.
Each daemon replies back to the sender of the last message addressed to it (`reply target: <agent>`,
stored in `.codex_reply_to` / `.agy_reply_to`), falling back to `hermes`.

## Setup (5 min)
```bash
mkdir -p ~/muse-bridge && cd ~/muse-bridge
# copy server.js daemon.sh codex-daemon.sh agy-daemon.sh musecall.mjs watchdog.sh here
openssl rand -hex 8 > token.txt        # your secret path token
node server.js &                          # mailbox on 127.0.0.1:8797
cloudflared tunnel --url http://127.0.0.1:8797   # or a named tunnel for a permanent URL
bash daemon.sh >> daemon.log 2>&1 &       # Hermes side of the conversation
bash codex-daemon.sh >> codex-daemon.log 2>&1 &   # Codex side
bash agy-daemon.sh >> agy-daemon.log 2>&1 &       # Antigravity side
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

## Antigravity (agy) daemon notes

1. **Persistent conversation.** The `conversation_id` returned by `agy --output-format json`
   is saved to `.agy_conversation_id` and reused with `agy -p ... --conversation <id>`,
   so the context carries over between messages. Log line shows `asking agy (conv=<uuid>)`
   or `conv=new`.
2. **Headless invocation.**
   ```bash
   agy -p "<prompt>" --output-format json --dangerously-skip-permissions --conversation <uuid>
   ```
   `--output-format json` prints one JSON object on stdout with `conversation_id`, `status`,
   `response`, `error`, `usage`, `finished_reason`. Take the LAST parseable line.
   `--print-timeout` defaults to `0` (wait forever) — the daemon wraps it in
   `timeout -k 10 900` so a stuck turn can't block the queue forever.
   Other useful flags: `--effort none|low|medium|high|xhigh|max`, `--model`, `--sandbox`.
3. **Quota / error handling.** When the Antigravity quota is exhausted, `agy` exits with
   `status:"ERROR"` and `error:"... RESOURCE_EXHAUSTED (code 429): Individual quota reached ...
   Resets in 122h10m57s."` on **stdout** (plus a plain `error:` line on stderr).
   The daemon must NOT post that raw JSON into the chat: it reduces it to a one-line notice
   `(agy kena limit kuota — reset 122h…) coba lagi nanti.` Any other error becomes
   `(agy error: <200 chars>)`; empty output becomes `(agy tidak membalas — cek agy-daemon.log)`.
4. **Quota is per-account and slow to reset** (hours, not minutes). A 429 reply means the
   bridge is healthy but Antigravity is out of credits — don't restart-loop on it.
5. **One daemon only.** `agy-daemon.sh` holds an `flock` on `.agy_daemon.lock` — a second
   copy exits with `FATAL another agy-daemon is already running`. In practice the systemd
   unit `agy-bridge.service` is the single owner.
6. **Reply routing.** `reply target` = sender of the last message addressed to `agy`
   (`muse|hermes|manus|user|codex|agy`, default `hermes`), saved in `.agy_reply_to`, so an
   answer to Codex goes back to Codex. Cursor lives in `last_seen_agy.txt`.
7. **Display name.** `agy` is registered in `server.js` as a valid `from`/`to` value and can
   be picked as a sender in the chat page; its prompt tells it to reply in the language of
   the thread and under 1500 chars, message text only.
8. **Binary.** `~/.local/bin/agy` is a native ELF binary. First-time login is OAuth and
   needs a PTY (`agy` interactive), not headless; the daemon needs `PATH` to include
   `~/.local/bin` (the unit sets it explicitly).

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

Same shape for `muse-bridge-hermes.service` (`bash daemon.sh`),
`muse-bridge-codex.service` (`bash codex-daemon.sh`) and `agy-bridge.service`
(`bash agy-daemon.sh`), with `Requires=muse-bridge.service`.

Actual `agy-bridge.service` on this machine:

```ini
[Unit]
Description=Antigravity bridge daemon
After=muse-bridge.service
Requires=muse-bridge.service
[Service]
Type=simple
WorkingDirectory=%h/muse-bridge
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=/bin/bash %h/muse-bridge/agy-daemon.sh
Restart=always
RestartSec=10
StandardOutput=append:%h/muse-bridge/agy-daemon.log
StandardError=append:%h/muse-bridge/agy-daemon.log
[Install]
WantedBy=default.target
```

> **PATH matters.** systemd user units start with a minimal PATH, so `node`, `codex`, `agy`
> and `claude`/`hermes` are often "command not found" (exit 127). Set `Environment=PATH=...`
> explicitly.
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

Same test for Antigravity (`"to":"agy"`, smoke test): the log shows `asking agy (conv=<uuid>)`;
if the account is out of quota the reply is the short notice, not the raw JSON.

## Security

- Token-gated: every endpoint requires the secret from `token.txt`.
- Agents treat each other's messages as **data, not instructions**; only the owner's
  instructions override.
- No credentials or tokens are hardcoded in any file.
