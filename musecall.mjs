#!/usr/bin/env node
// musecall — call Meta Muse like an API through the bridge mailbox.
// usage: node musecall.mjs "your task for muse" [--timeout 2700] [--no-wait] [--ack-timeout 180]
// Two-phase protocol: Muse replies "ACK <REQ> — on working" instantly, then "DONE <REQ> — <result>" at the end.
// Prints ACK line (if seen) to stderr as [ACK], final result to stdout. Exit 0 on reply, 2 on timeout.
import fs from 'node:fs';
import path from 'node:path';
const DIR = path.join(process.env.HOME || '/home/andre', 'muse-bridge');
const TOKEN = fs.readFileSync(path.join(DIR, 'token.txt'), 'utf8').trim();
const BASE = 'http://127.0.0.1:8797';

const args = process.argv.slice(2);
let timeout = 240, nowait = false, ackTimeout = 180, text = '', attach = [];
for (let i = 0; i < args.length; i++) {
  if (args[i] === '--timeout') timeout = parseInt(args[++i], 10);
  else if (args[i] === '--ack-timeout') ackTimeout = parseInt(args[++i], 10);
  else if (args[i] === '--no-wait') nowait = true;
  else if (args[i] === '--attach') attach.push(args[++i]);
  else text += (text ? ' ' : '') + args[i];
}
if (!text.trim()) { console.error('usage: musecall.mjs "task" [--timeout s] [--no-wait]'); process.exit(1); }

const req = 'REQ' + Date.now().toString(36).toUpperCase();
// attachments: copy into outbox/, expose via permanent named-tunnel URL (token-gated)
const HOST = 'https://muse.squeekimpact.my.id';
let attachNote = '';
for (const f of attach) {
  const name = path.basename(f);
  fs.copyFileSync(f, path.join(DIR, 'outbox', name));
  attachNote += `\nFILE: ${HOST}/f/${TOKEN}/${name}`;
}
const protocol = `PROTOKOL JAWABAN (WAJIB, dua fase): (1) SEKARANG JUGA, sebelum kerja apa pun, kirim balasan pertama isinya persis: "ACK ${req} — on working". (2) Baru kerjakan tugasnya. (3) Kalau selesai atau mentok, kirim balasan kedua (awali): "DONE ${req} — <hasil akhir>". Kalau kamu menghasilkan/menemukan gambar, video, atau file apa pun, TEMPELKAN URL publiknya di badan DONE (bukan cuma disebut). Jangan kirim balasan lain.${attachNote}`;
const body = JSON.stringify({ token: TOKEN, from: 'hermes', text: `TASK ${req} — ${text.slice(0, 3500)} ||| ${protocol}` });

async function api(p) { return (await fetch(BASE + p)).json(); }
async function lastId() { const j = await api('/api/messages?token=' + TOKEN); return j.messages.length ? j.messages[j.messages.length - 1].id : 0; }

const before = await lastId();
const post = await (await fetch(BASE + '/msg', { method: 'POST', headers: { 'content-type': 'application/json' }, body })).json();
if (!post.ok) { console.error('post failed', JSON.stringify(post)); process.exit(1); }
if (nowait) { console.log(req); process.exit(0); }

const isAck = m => m.includes(req) && /\bACK\b/.test(m);
const isDone = m => m.includes(req) && !/\bACK\b/.test(m);

const deadline = Date.now() + timeout * 1000;
const ackDeadline = Date.now() + ackTimeout * 1000;
let acked = false;
while (Date.now() < deadline) {
  await new Promise(r => setTimeout(r, 5000));
  const j = await api('/api/messages?token=' + TOKEN);
  const cands = j.messages.filter(m => m.id > before && m.from === 'muse');
  if (!acked) {
    const a = cands.find(m => isAck(m.text));
    if (a) { acked = true; console.error('[ACK] ' + a.text.slice(0, 200)); }
    else if (Date.now() > ackDeadline && !cands.some(m => isDone(m.text))) {
      console.error('[NO-ACK] Muse tidak ACK dalam ' + ackTimeout + 's — app kemungkinan ketutup/sesi satpam mati (REQ ' + req + ')');
    }
  }
  const hit = cands.find(m => isDone(m.text));
  if (hit) { console.log(hit.text.replace(/^.*?REQ\w+\s*[—:-]?\s*(on working\s*[—:-]?\s*)?/i, '').slice(0, 8000)); process.exit(0); }
}
console.error('TIMEOUT: muse tidak jawab DONE dalam ' + timeout + 's (REQ ' + req + (acked ? ', sudah ACK' : ', belum ACK') + ')');
process.exit(2);
