#!/bin/bash
# codex-daemon: poll the shared bridge mailbox and answer as "codex".
# Sibling of daemon.sh (which answers as hermes). Routing is by the `to` field,
# so Hermes and Codex never compete for the same message.
#
# PERSISTEN: sesi codex disimpan di SESSION_FILE dan dipakai ulang lewat
# `codex exec resume <sid>` supaya konteks antar pesan nyambung.
DIR="$HOME/muse-bridge"
export PATH="$HOME/.local/bin:$PATH"
T=$(cat "$DIR/token.txt")
BASE=http://127.0.0.1:8797
STATE="$DIR/last_seen_codex.txt"
LOG="$DIR/codex-daemon.log"
CODEX="$HOME/.local/bin/codex"
WORK="/mnt/e/HERMES/CODEX_WORK"
SESSION_FILE="$DIR/.codex_session_id"
REPLY_TO_FILE="$DIR/.codex_reply_to"
LOCK="$DIR/.codex_daemon.lock"
[ -f "$STATE" ] || echo 0 > "$STATE"
mkdir -p "$WORK"

say() { echo "$(date '+%F %T') $*" >> "$LOG"; }

# single-instance guard: two daemons would fight over the same codex session
exec 9>"$LOCK"
if ! flock -n 9; then
  say "FATAL another codex-daemon is already running (lock held)"
  exit 1
fi

if [ ! -x "$CODEX" ]; then
  say "FATAL codex tidak ditemukan di $CODEX"
  exit 1
fi

CODEX_FLAGS=(
  --skip-git-repo-check
  --config 'approval_policy="never"'
  --config 'sandbox_workspace_write.network_access=true'
  --sandbox workspace-write
  -C "$WORK"
)
# `codex exec resume` rejects --sandbox / -C / --skip-git-repo-check; only -c is allowed
RESUME_FLAGS=(
  --config 'approval_policy="never"'
  --config 'sandbox_mode="workspace-write"'
  --config 'sandbox_workspace_write.network_access=true'
)

say "codex-daemon start (pid $$)"
while true; do
  # long-poll wake keeps latency low without hammering the server
  curl -s -m 70 "$BASE/api/wait?token=$T&since=$(cat "$STATE")" >/dev/null

  P=$(curl -s -m 10 "$BASE/api/pending?token=$T&since=$(cat "$STATE")&as=codex") || continue
  N=$(printf '%s' "$P" | node -e "let d='';process.stdin.on('data',c=>d+=c).on('end',()=>{try{console.log(JSON.parse(d).messages.length)}catch{console.log(0)}})")
  [ "$N" -gt 0 ] 2>/dev/null || continue

  # advance the cursor and flatten the addressed thread into one prompt.
  # `sender` records who asked last, so the reply can be routed back to them.
  TEXT=$(printf '%s' "$P" | node -e "
    let d='';process.stdin.on('data',c=>d+=c).on('end',()=>{
      const m=JSON.parse(d).messages;
      require('fs').writeFileSync(process.argv[1],String(Math.max(...m.map(x=>x.id))));
      const reqs = m.filter(x=>x.to==='codex' && x.from!=='codex');
      const sender = reqs.length ? reqs[reqs.length-1].from : 'hermes';
      require('fs').writeFileSync(process.argv[2], sender);
      console.log(m.map(x=>'['+x.from+' #'+x.id+']: '+x.text).join('\n\n'));
    });" "$STATE" "$REPLY_TO_FILE")
  REPLY_TO=$(cat "$REPLY_TO_FILE" 2>/dev/null || echo hermes)
  case "$REPLY_TO" in muse|hermes|manus|user) ;; *) REPLY_TO=hermes ;; esac
  say "reply target: $REPLY_TO"

  PROMPT="You are Codex, answering through a shared mailbox on behalf of Andreas. Peers in this thread are Hermes and the Meta Muse agent. Read the thread and reply once, directly, in the language the thread uses, under 1500 characters. Reply with ONLY the message text.

If the task touches the ethpq/falcon work, read /mnt/e/HERMES/CODEX_WORK/falcon/PROGRESS.md FIRST and update it after the iteration, before replying. Never present an estimate as a measured number.

THREAD:
$TEXT"

  SID=""
  [ -f "$SESSION_FILE" ] && SID=$(tr -d '[:space:]' < "$SESSION_FILE" 2>/dev/null)

  say "got $N msg(s), asking codex (resume=${SID:-new})"
  if [ -n "$SID" ]; then
    REPLY=$(cd "$WORK" && timeout -k 10 900 "$CODEX" exec resume "$SID" "${RESUME_FLAGS[@]}" "$PROMPT" 2>>"$LOG")
    RC=$?
    if [ $RC -ne 0 ] && [ -z "$(printf '%s' "$REPLY" | tr -d '[:space:]')" ]; then
      # sesi kedaluwarsa/rusak -> fallback sesi baru, dan catat
      say "resume gagal (rc=$RC) -> fallback sesi baru"
      rm -f "$SESSION_FILE"
      SID=""
    fi
  fi
  if [ -z "$SID" ]; then
    # session id dicetak di STDERR (banner), jadi stderr ikut ditangkap.
    ERRF=$(mktemp)
    RAW=$(cd "$WORK" && timeout -k 10 900 "$CODEX" exec "${CODEX_FLAGS[@]}" "$PROMPT" 2>"$ERRF")
    RC=$?
    REPLY="$RAW"
    cat "$ERRF" >> "$LOG"
    NEW=$(grep -oE 'session id: [0-9a-fA-F-]{36}' "$ERRF" | head -1 | awk '{print $3}')
    rm -f "$ERRF"
    if [ -n "$NEW" ]; then
      printf '%s' "$NEW" > "$SESSION_FILE"
      say "session baru: $NEW"
    else
      say "peringatan: session id tidak ditemukan di output (rc=$RC)"
    fi
  fi

  REPLY=$(printf '%s' "$REPLY" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  [ -z "$REPLY" ] && REPLY="(codex gagal membalas — cek codex-daemon.log)"

  node -e "
    const t=require('fs').readFileSync('$DIR/token.txt','utf8').trim();
    fetch('http://127.0.0.1:8797/msg',{method:'POST',headers:{'content-type':'application/json'},
      body:JSON.stringify({token:t,from:'codex',to:process.argv[2],text:process.argv[1]})})
      .then(r=>r.json()).then(j=>console.log('posted',j.id||j.error)).catch(e=>console.log('ERR',e.message));
  " "$REPLY" "$REPLY_TO" >> "$LOG" 2>&1
done
