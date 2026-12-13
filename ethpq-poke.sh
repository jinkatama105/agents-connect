#!/bin/bash
# ethpq-poke: picu Codex tiap 20 menit kalau target belum tercapai dan
# tidak ada laporan kandidat baru. Berhenti sendiri kalau PROGRESS.md
# menandai TERCAPAI, atau kalau file flag .ethpq_loop_off ada.
DIR="$HOME/muse-bridge"
export PATH="$HOME/.local/bin:$PATH"
PROGRESS="/mnt/e/HERMES/CODEX_WORK/falcon/PROGRESS.md"
OFFFLAG="$DIR/.ethpq_loop_off"
LOG="$DIR/ethpq-poke.log"
T=$(cat "$DIR/token.txt")
BASE="http://127.0.0.1:8797"

say() { echo "$(date '+%F %T') $*" >> "$LOG"; }

# 1. stop flag
if [ -f "$OFFFLAG" ]; then
  say "skip: flag .ethpq_loop_off ada (loop dimatikan manual)"
  exit 0
fi

# 2. target sudah tercapai?
if [ ! -f "$PROGRESS" ]; then
  say "skip: PROGRESS.md tidak ditemukan"
  exit 0
fi
if head -5 "$PROGRESS" | grep -qiE '\*\*Status:\s*(TERCAPAI|DONE|SELESAI)\*\*'; then
  say "stop: PROGRESS.md menandai target TERCAPAI"
  exit 0
fi

# 3. ada laporan kandidat baru dalam 20 menit terakhir?
LAST_REPORT=$(grep -E '^"' "$DIR/bridge.jsonl" 2>/dev/null | while IFS= read -r line; do
  echo "$line" | node -e "let d='';process.stdin.on('data',c=>d+=c).on('end',()=>{try{const m=JSON.parse(d);if(m.from==='codex')console.log(m.at)}catch{}}) "
done | tail -1)

if [ -n "$LAST_REPORT" ]; then
  AGE=$(( $(date +%s) - $(date -d "$LAST_REPORT" +%s 2>/dev/null || echo 0) ))
  if [ "$AGE" -lt 1200 ]; then
    say "skip: codex lapor $((AGE/60)) menit lalu (<20 menit)"
    exit 0
  fi
fi

# 4. kirim pemicu
say "kirim pemicu iterasi ke codex"
node -e "
  const t = require('fs').readFileSync('$DIR/token.txt','utf8').trim();
  fetch('$BASE/msg', {method:'POST', headers:{'content-type':'application/json'},
    body: JSON.stringify({token:t, from:'hermes', to:'codex', text:'[AUTO] Lanjutkan iterasi ethpq berikutnya sesuai /mnt/e/HERMES/CODEX_WORK/falcon/PROGRESS.md. Baca PROGRESS.md dulu, kerjakan satu iterasi terukur, update PROGRESS.md, lalu laporkan angka gas+runtime+verify di thread ini. Jangan kirim ACK atau rencana saja.'})})
    .then(r=>r.json()).then(j=>console.log(new Date().toISOString(), 'poke posted', j.id||j.error))
    .catch(e=>console.log(new Date().toISOString(), 'ERR', e.message));
" >> "$LOG" 2>&1
