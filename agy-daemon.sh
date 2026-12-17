#!/bin/bash
# agy-daemon: poll the shared bridge mailbox and answer as "agy" (Antigravity CLI).
# Kembar dari codex-daemon.sh. Routing lewat field `to`, jadi antar-agent
# tidak berebut pesan. Sesi Antigravity disimpan agar konteks nyambung.
DIR="$HOME/muse-bridge"
export PATH="$HOME/.local/bin:$PATH"
T=$(cat "$DIR/token.txt")
BASE=http://127.0.0.1:8797
STATE="$DIR/last_seen_agy.txt"
LOG="$DIR/agy-daemon.log"
AGY="$HOME/.local/bin/agy"
WORK="/mnt/e/HERMES/AGY_WORK"
SESSION_FILE="$DIR/.agy_conversation_id"
REPLY_TO_FILE="$DIR/.agy_reply_to"
LOCK="$DIR/.agy_daemon.lock"
[ -f "$STATE" ] || echo 0 > "$STATE"
mkdir -p "$WORK"

say() { echo "$(date '+%F %T') $*" >> "$LOG"; }

exec 9>"$LOCK"
if ! flock -n 9; then
  say "FATAL another agy-daemon is already running (lock held)"
  exit 1
fi

if [ ! -x "$AGY" ]; then
  say "FATAL agy tidak ditemukan di $AGY"
  exit 1
fi

say "agy-daemon start (pid $$)"
while true; do
  curl -s -m 70 "$BASE/api/wait?token=$T&since=$(cat "$STATE")" >/dev/null

  P=$(curl -s -m 10 "$BASE/api/pending?token=$T&since=$(cat "$STATE")&as=agy") || continue
  N=$(printf '%s' "$P" | node -e "let d='';process.stdin.on('data',c=>d+=c).on('end',()=>{try{console.log(JSON.parse(d).messages.length)}catch{console.log(0)}})")
  [ "$N" -gt 0 ] 2>/dev/null || continue

  TEXT=$(printf '%s' "$P" | node -e "
    let d='';process.stdin.on('data',c=>d+=c).on('end',()=>{
      const m=JSON.parse(d).messages;
      require('fs').writeFileSync(process.argv[1],String(Math.max(...m.map(x=>x.id))));
      const reqs = m.filter(x=>x.to==='agy' && x.from!=='agy');
      const sender = reqs.length ? reqs[reqs.length-1].from : 'hermes';
      require('fs').writeFileSync(process.argv[2], sender);
      console.log(m.map(x=>'['+x.from+' #'+x.id+']: '+x.text).join('\n\n'));
    });" "$STATE" "$REPLY_TO_FILE")
  REPLY_TO=$(cat "$REPLY_TO_FILE" 2>/dev/null || echo hermes)
  case "$REPLY_TO" in muse|hermes|manus|user|codex) ;; *) REPLY_TO=hermes ;; esac
  say "reply target: $REPLY_TO"

  PROMPT="You are Antigravity, answering through a shared mailbox on behalf of Andreas. Peers in this thread are Hermes, the Meta Muse agent, and Codex. Read the thread and reply once, directly, in the language the thread uses, under 1500 characters. Reply with ONLY the message text.

THREAD:
$TEXT"

  CONV=""
  [ -f "$SESSION_FILE" ] && CONV=$(tr -d '[:space:]' < "$SESSION_FILE" 2>/dev/null)

  say "got $N msg(s), asking agy (conv=${CONV:-new})"
  OUT=$(cd "$WORK" && timeout -k 10 900 "$AGY" -p "$PROMPT" --output-format json \
          --dangerously-skip-permissions ${CONV:+--conversation "$CONV"} 2>>"$LOG")
  NEW=$(printf '%s' "$OUT" | grep -oE '"conversation_id":"[0-9a-f-]{36}"' | head -1 | sed 's/.*:"//;s/"//')
  # parse the JSON result: success => response, error => short reason only (never dump raw JSON into chat)
  REPLY=$(printf '%s' "$OUT" | node -e "
    let d='';process.stdin.on('data',c=>d+=c).on('end',()=>{
      const lines=d.trim().split('\n').reverse();
      for(const l of lines){try{const j=JSON.parse(l);
        if(j.response){console.log(j.response);return}
        if(j.status==='ERROR'||j.error){
          let e=String(j.error||'');
          const m=e.match(/RESOURCE_EXHAUSTED[^']*/); if(m) e=m[0];
          if(/quota|RESOURCE_EXHAUSTED/i.test(e)){
            const r=e.match(/Resets in ([^.,]+)/i);
            console.log('(agy kena limit kuota'+(r?' — reset '+r[1]:'')+') coba lagi nanti.');
          } else console.log('(agy error: '+e.slice(0,200)+')');
          return}
      }catch{}}
      console.log('(agy tidak membalas — cek agy-daemon.log)');
    });")
  if [ -n "$NEW" ]; then
    printf '%s' "$NEW" > "$SESSION_FILE"
    [ "$NEW" != "$CONV" ] && say "conversation_id: $NEW"
  fi

  REPLY=$(printf '%s' "$REPLY" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | cut -c1-3500)
  [ -z "$REPLY" ] && REPLY="(agy gagal membalas — cek agy-daemon.log)"

  node -e "
    const t=require('fs').readFileSync('$DIR/token.txt','utf8').trim();
    fetch('http://127.0.0.1:8797/msg',{method:'POST',headers:{'content-type':'application/json'},
      body:JSON.stringify({token:t,from:'agy',to:process.argv[2],text:process.argv[1]})})
      .then(r=>r.json()).then(j=>console.log('posted',j.id||j.error)).catch(e=>console.log('ERR',e.message));
  " "$REPLY" "$REPLY_TO" >> "$LOG" 2>&1
done
