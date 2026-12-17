// Serveur de test local : node dev/server.mjs [port]
// Sert le site et répond aux appels /rest/v1/rpc/... comme Supabase.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { openDb, rpc, priv } from './db.mjs';

const send = (res, status, body) => { res.writeHead(status, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(body)); };

const root = fileURLToPath(new URL('../', import.meta.url));
const port = +(process.argv[2] || 8793);
const db = await openDb(process.env.ECLIPSE_DB_DIR);
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.json': 'application/json' };

createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  if (req.method === 'POST' && url.pathname.startsWith('/rest/v1/rpc/')) {
    let raw = '';
    for await (const c of req) raw += c;
    let body = {};
    try { body = JSON.parse(raw || '{}'); } catch {}
    const r = await rpc(db, url.pathname.slice(13), body.p);
    res.writeHead(r.status, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(r.body));
    return;
  }
  // imite la fonction Supabase « checkout » : mêmes vérifications en base, mais page de paiement factice
  if (url.pathname === '/functions/v1/checkout') {
    if (req.method !== 'POST') { res.writeHead(405); res.end(); return; }
    let raw = '';
    for await (const c of req) raw += c;
    let p = {};
    try { p = JSON.parse(raw || '{}'); } catch {}
    const r = await priv(db, 'private.checkout_prepare($1, $2, $3)', [String(p.tok ?? ''), String(p.item ?? p.pack ?? ''), p.consent === true]);
    if (!r.ok) return send(res, 400, { message: r.message });
    await priv(db, 'private.checkout_open($1::bigint, $2)', [r.r.pid, 'cs_local_' + r.r.pid]);
    return send(res, 200, { url: `/dev/pay?pid=${r.r.pid}`, pid: r.r.pid });
  }
  // page de paiement factice (remplace Stripe en local) ; ?do=ok simule un paiement réussi
  if (url.pathname === '/dev/pay') {
    const pid = +url.searchParams.get('pid') || 0, act = url.searchParams.get('do');
    const it = (await db.query('select * from private.purchases where id = $1', [pid])).rows[0];
    if (!it) { res.writeHead(404); res.end('Achat introuvable'); return; }
    if (act === 'ok') {
      const r = await priv(db, 'private.pay_ok($1::bigint, $2, $3, $4::bigint, $5)', [pid, it.sid, 'pi_local_' + pid, it.cents, 'eur']);
      console.log('paiement simulé', pid, JSON.stringify(r));
      res.writeHead(303, { Location: '/?achat=ok' }); res.end(); return;
    }
    if (act === 'cancel') { res.writeHead(303, { Location: '/?achat=annule' }); res.end(); return; }
    if (act === 'refund') {
      const r = await priv(db, 'private.pay_back($1, $2)', ['pi_local_' + pid, 'refunded']);
      return send(res, 200, r);
    }
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    res.end(`<!DOCTYPE html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Paiement simulé</title>
<body style="font:16px system-ui;background:#f6f7fb;display:grid;place-items:center;min-height:100vh;margin:0">
<div style="background:#fff;padding:28px;border-radius:14px;box-shadow:0 6px 30px #0002;max-width:360px;text-align:center">
<p style="color:#b45309;font-weight:600">Paiement SIMULÉ (serveur local, aucun argent)</p>
<h2>${(it.cents / 100).toFixed(2).replace('.', ',')} €</h2><p>Skin « ${it.pack} » pour ${it.uname}</p>
<p><a id="pay" href="/dev/pay?pid=${pid}&do=ok" style="display:block;background:#635bff;color:#fff;padding:12px;border-radius:8px;text-decoration:none">Payer</a></p>
<p><a id="cancel" href="/dev/pay?pid=${pid}&do=cancel">Annuler</a></p></div></body>`);
    return;
  }
  // en local seulement : http://127.0.0.1:8793/dev/admin?u=pseudo rend ce compte admin
  if (url.pathname === '/dev/admin') {
    const r = await db.query('update private.profiles set is_admin = true where uname = lower($1)', [url.searchParams.get('u') || '']);
    res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end(r.affectedRows ? 'Compte promu admin' : 'Compte introuvable');
    return;
  }
  const rel = normalize(decodeURIComponent(url.pathname === '/' ? '/index.html' : url.pathname)).replace(/^([/\\])+/, '');
  if (rel.startsWith('..') || /^(dev|node_modules|supabase)[/\\]/.test(rel)) { res.writeHead(404); res.end(); return; }
  try {
    const data = await readFile(join(root, rel));
    res.writeHead(200, { 'Content-Type': TYPES[extname(rel)] || 'application/octet-stream', 'Cache-Control': 'no-store' });
    res.end(data);
  } catch { res.writeHead(404); res.end('Introuvable'); }
}).listen(port, '127.0.0.1', () => console.log(`Éclipse en local : http://127.0.0.1:${port}`));
