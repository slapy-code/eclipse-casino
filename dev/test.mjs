// Tests du serveur : node dev/test.mjs
import { openDb, rpc, priv } from './db.mjs';

const db = await openDb();
let fails = 0, passes = 0;
const ok = (c, m) => { if (c) passes++; else { fails++; console.log('  ✕ ' + m); } };
const call = async (fn, p) => (await rpc(db, fn, p));
const good = async (fn, p) => { const r = await call(fn, p); if (r.status !== 200 || r.body?.err) throw new Error(fn + ' : ' + JSON.stringify(r.body)); return r.body; };
const bad = async (fn, p, msg) => { const r = await call(fn, p); ok(r.status !== 200 || r.body?.err, msg + ' (devrait être refusé) ' + JSON.stringify(r.body).slice(0, 120)); return r.body; };
const sql = async (q, a) => (await db.query(q, a)).rows;

console.log('— Comptes');
await bad('signup', { u: 'ab', pw: 'secret1', birth: '1990-01-01', terms: true }, 'pseudo trop court');
await bad('signup', { u: 'Alice', pw: '123', birth: '1990-01-01', terms: true }, 'mot de passe trop court');
await bad('signup', { u: 'Alice', pw: 'secret1', birth: '2015-01-01', terms: true }, 'mineur');
await bad('signup', { u: 'Alice', pw: 'secret1', birth: '1990-01-01', terms: false }, 'CGU non acceptées');
await bad('signup', { u: 'Alice', pw: 'secret1', birth: 'pas une date', terms: true }, 'date invalide');
const A = await good('signup', { u: 'Élodie_42', pw: 'secret1', birth: '1990-05-01', terms: true });
ok(A.tok?.length === 64 && A.me.bal === 10000 && A.me.n === 'Élodie_42', 'création de compte');
await bad('signup', { u: 'élodie_42', pw: 'secret1', birth: '1990-01-01', terms: true }, 'pseudo déjà pris (casse différente)');
await bad('login', { u: 'élodie_42', pw: 'mauvais' }, 'mauvais mot de passe');
const L = await good('login', { u: 'ÉLODIE_42', pw: 'secret1' });
ok(L.tok && L.tok !== A.tok, 'connexion');
for (let i = 0; i < 5; i++) await call('login', { u: 'élodie_42', pw: 'faux' + i });
await bad('login', { u: 'élodie_42', pw: 'secret1' }, 'compte bloqué après 5 essais');
await sql("update private.profiles set lock_until = null");
const T = A.tok;
await bad('me', { tok: 'f'.repeat(64) }, 'faux jeton');
const B = await good('signup', { u: 'Bob', pw: 'secret2', birth: '1985-02-02', terms: true });

console.log('— Sécurité');
await bad('play', { tok: T, g: 2, bet: 20000 }, 'mise supérieure au solde');
await bad('play', { tok: T, g: 2, bet: -5 }, 'mise négative');
await bad('play', { tok: T, g: 2, bet: '1e3' }, 'mise mal formée');
await bad('play', { tok: T, g: 2, bet: 0 }, 'mise nulle');
await bad('play', { tok: T, g: 3, bet: 10, b: 'N37' }, 'numéro de roulette inexistant');
await bad('play', { tok: T, g: 1, bet: 10, w: 30, c: 0 }, 'arc trop large');
await bad('play', { tok: T, g: 9, bet: 10, k: [1, 1, 2] }, 'étoiles en double');
await bad('play', { tok: T, g: 9, bet: 10, k: [1, 2, 3, 4, 5, 6] }, '6 étoiles');
await bad('admin', { tok: T, op: 'users' }, 'admin sans droits');
ok((await sql("select bal from private.profiles where uname='élodie_42'"))[0].bal == 10000, 'solde intact après les refus');
const direct = await db.query('select 1').then(() => true);
ok(direct, 'base accessible');

console.log('— Bonus et boutique');
const bo = await good('bonus', { tok: T });
ok(bo.res.g === 1000 && bo.me.bal === 11000 && bo.me.bok === false, 'bonus du jour');
await bad('bonus', { tok: T }, 'deuxième bonus le même jour');
const sh = await good('shop', { tok: T, id: 'a1' });
ok(sh.me.bal === 8500 && sh.me.av === '🦊' && sh.me.own.a1, 'achat avatar');
const sh2 = await good('shop', { tok: T, id: 'a0' });
ok(sh2.me.av === '🚀' && sh2.me.bal === 8500, 'équiper avatar possédé gratuitement');
await bad('shop', { tok: T, id: 'a4' }, 'avatar trop cher');
await bad('shop', { tok: T, id: 'a5' }, 'skin en euros impossible à payer en jetons');
await bad('shop', { tok: T, id: 'zz' }, 'article inconnu');
ok(sh2.me.eq.av === 'a0' && sh.me.eq.av === 'a1', 'avatar équipé enregistré');
const th = await good('shop', { tok: T, id: 't0' });
ok(th.me.eq.th === 't0' && th.me.bal === 8500, 'thème de départ gratuit');
await sql("update private.profiles set bal = bal + 25000 where uname = 'élodie_42'");
const th1 = await good('shop', { tok: T, id: 't1' });
ok(th1.me.bal === 8500 && th1.me.eq.th === 't1' && th1.me.own.t1, 'thème acheté avec des jetons et équipé');
const xb = await good('shop', { tok: T, id: 'x1' });
ok(xb.me.xb === 20 && xb.me.bal === 6500, 'boost XP');
await bad('rescue', { tok: T }, 'nouvelle banque avec des jetons');

console.log('— Pubs récompensées');
const ad = await good('adreward', { tok: T });
ok(ad.res.g === 2000 && ad.me.bal === 8500 && ad.me.adn === 1, 'pub regardée : +2 000 jetons');
await bad('adreward', { tok: T }, 'deux pubs coup sur coup');
for (let i = 0; i < 4; i++) { await sql("update private.profiles set ad_last = null"); await good('adreward', { tok: T }); }
await sql("update private.profiles set ad_last = null");
await bad('adreward', { tok: T }, 'plus de 5 pubs par jour');
await sql("update private.profiles set bal = 10000 where uname = 'élodie_42'");

console.log('— Jeux simples');
const bal = async tok => (await good('me', { tok })).me.bal;
async function one(g, extra) {
  const b0 = await bal(T);
  const r = await good('play', Object.assign({ tok: T, g, bet: 100 }, extra));
  ok(r.me.bal === b0 - 100 + r.res.pay + (r.ach || []).reduce((a, x) => a + x.r, 0), `jeu ${g} : solde = avant − mise + gain`);
  return r.res;
}
const e = await one(1, { w: 6, c: 3 }); ok(typeof e.L === 'number' && e.L >= 0 && e.L < 36, 'Éclipse : case tirée');
const s = await one(2); ok(s.r.length === 3, 'slots : 3 rouleaux');
const ro = await one(3, { b: 'N17' }); ok(ro.n >= 0 && ro.n <= 36 && ro.win === (ro.n === 17), 'roulette');
const di = await one(5, { b: 'o' }); ok(di.win === (di.x + di.y > 7), 'dés');
const pl = await one(8, { r: 'h' }); ok(pl.path.length === 10 && pl.k === pl.path.reduce((a, b) => a + b, 0), 'plinko');
const ke = await one(9, { k: [3, 7, 11] }); ok(ke.draw.length === 5 && new Set(ke.draw).size === 5, 'keno : 5 étoiles distinctes');
const ba = await one(11, { k: 'B' }); ok(ba.p.length >= 2 && ba.b.length >= 2, 'baccarat');

console.log('— Jeux en plusieurs coups');
let r = await good('play', { tok: T, g: 4, bet: 100 });
if (r.res.on) {
  ok(r.res.d.length === 1, 'blackjack : carte cachée du croupier non envoyée');
  await bad('play', { tok: T, g: 4, bet: 100 }, 'deux blackjacks en même temps');
  r = await good('play', { tok: T, g: 4, a: 's' });
}
ok(r.res.on === false && r.res.d.length >= 2, 'blackjack : fin de main');
await bad('play', { tok: T, g: 4, a: 'h' }, 'tirer sans partie');

r = await good('play', { tok: T, g: 7, bet: 100, n: 3 });
ok(r.res.on && !r.res.mines, 'astéroïdes : mines non envoyées');
await bad('play', { tok: T, g: 7, a: 'cash' }, 'encaisser sans étoile');
const mines = (await sql("select s from private.rounds where g=7"))[0].s.mines;
const safe = [...Array(25).keys()].filter(i => !mines.includes(i));
r = await good('play', { tok: T, g: 7, a: 'pick', i: safe[0] });
ok(r.res.on && r.res.k === 1, 'astéroïdes : étoile trouvée');
await bad('play', { tok: T, g: 7, a: 'pick', i: safe[0] }, 'même case deux fois');
r = await good('play', { tok: T, g: 7, a: 'cash' });
ok(r.res.pay === Math.floor(100 * 1.12) || r.res.pay > 100, 'astéroïdes : encaissement ×' + r.res.m);
r = await good('play', { tok: T, g: 7, bet: 100, n: 10 });
const m2 = (await sql("select s from private.rounds where g=7"))[0].s.mines;
r = await good('play', { tok: T, g: 7, a: 'pick', i: m2[0] });
ok(r.res.boom && r.res.pay === 0 && r.res.mines.length === 10, 'astéroïdes : éclipse touchée');

r = await good('play', { tok: T, g: 10, bet: 100 });
ok(r.res.c && r.res.mu > 0, 'supernova : première carte');
await bad('play', { tok: T, g: 10, a: 'cash' }, 'supernova : encaisser sans prédiction');
r = await good('play', { tok: T, g: 10, a: 's' });
ok(r.res.skip && r.res.c, 'supernova : passer la carte');
const dir = r.res.mu >= r.res.md ? 'u' : 'd';
r = await good('play', { tok: T, g: 10, a: dir });
if (r.res.ok) { r = await good('play', { tok: T, g: 10, a: 'cash' }); ok(r.res.pay === Math.floor(100 * r.res.m + 1e-9), 'supernova : encaissement'); }
else ok(r.res.pay === 0, 'supernova : perdu');

r = await good('play', { tok: T, g: 6, bet: 100 });
ok(r.res.on && r.res.cp === undefined, 'comète : point d’éclipse caché');
await sql("update private.rounds set s = '{\"cp\": 50}', t0 = clock_timestamp() - interval '5 seconds' where g = 6");
r = await good('play', { tok: T, g: 6, a: 'poll' });
ok(r.res.on === true && r.res.cp === undefined, 'comète : toujours en vol, rien de révélé');
r = await good('play', { tok: T, g: 6, a: 'cash' });
ok(r.res.win && r.res.mf >= 2 && r.res.mf < 2.1 && r.res.pay === Math.floor(100 * r.res.mf + 1e-9), 'comète : encaissé au temps serveur ×' + r.res.mf);
r = await good('play', { tok: T, g: 6, bet: 100 });
await sql("update private.rounds set s = '{\"cp\": 1.5}', t0 = clock_timestamp() - interval '10 seconds' where g = 6");
r = await good('play', { tok: T, g: 6, a: 'cash' });
ok(!r.res.win && r.res.pay === 0 && r.res.cp == 1.5, 'comète : encaissement trop tard refusé');

console.log('— Parties abandonnées');
await good('play', { tok: T, g: 7, bet: 100, n: 1 });
const b2 = await bal(T);
await good('play', { tok: T, g: 10, bet: 100 });
await good('play', { tok: T, g: 4, bet: 100 }).catch(() => {});
await good('me', { tok: T });
ok((await sql('select count(*)::int c from private.rounds'))[0].c === 0, 'parties fermées à la reconnexion');

console.log('— Classement, bandeau, historique');
const fd = await good('feed', {});
ok(Array.isArray(fd.rows) && fd.rows.every(x => x.p > x.b), 'bandeau : seulement des victoires');
const lb = await good('board', { tok: B.tok, k: 'f' });
ok(lb.rows.length === 2 && lb.rows.some(x => x.me && x.n === 'Bob'), 'classement');
const mh = await good('myhist', { tok: T });
ok(mh.rows.length === 10 && typeof mh.net === 'number', 'mes dernières parties');
await good('chpw', { tok: T, old: 'secret1', pw: 'nouveau1' });
await bad('login', { u: 'élodie_42', pw: 'secret1' }, 'ancien mot de passe');
await good('login', { u: 'élodie_42', pw: 'nouveau1' });

console.log('— Admin');
await sql("update private.profiles set is_admin = true where uname = 'élodie_42'");
const us = await good('admin', { tok: T, op: 'users' });
ok(us.rows.length === 2, 'liste des comptes');
const bobId = us.rows.find(x => x.n === 'Bob').k;
await good('admin', { tok: T, op: 'act', tg: '' + bobId, cmd: 'add', n: 5000 });
ok((await bal(B.tok)) === 15000, 'ajout ciblé');
await good('admin', { tok: T, op: 'act', tg: '*', cmd: 'add', n: 1 });
ok((await bal(B.tok)) === 15001, 'ajout à tous');
await good('admin', { tok: T, op: 'act', tg: '' + bobId, cmd: 'ban' });
await bad('me', { tok: B.tok }, 'compte suspendu déconnecté');
await bad('login', { u: 'bob', pw: 'secret2' }, 'connexion d’un compte suspendu');
await good('admin', { tok: T, op: 'act', tg: '' + bobId, cmd: 'unban' });
await bad('admin', { tok: T, op: 'act', tg: '' + A.me.c, cmd: 'del' }, 'compte inexistant');
const hi = await good('admin', { tok: T, op: 'hist', u: '*', g: '*', r: '*', lim: 5 });
ok(hi.rows.length === 5 && hi.tot.n >= 10 && hi.tot.w + hi.tot.l + hi.tot.p === hi.tot.n, 'historique admin');
await good('admin', { tok: T, op: 'act', tg: '' + bobId, cmd: 'del' });
ok((await good('admin', { tok: T, op: 'users' })).rows.length === 1, 'suppression');

console.log('— Réglages de l’admin');
const D = await good('signup', { u: 'Dora', pw: 'secret4', birth: '1991-04-04', terms: true });
const DT = D.tok;
const dk = (await sql("select id from private.profiles where uname = 'dora'"))[0].id + '';
const act = (cmd, extra = {}, tg = dk) => good('admin', Object.assign({ tok: T, op: 'act', tg, cmd }, extra));
await sql("update private.profiles set bal = 100000000 where uname = 'dora'");
const SIMPLE = [[2, {}], [3, { b: 'N17' }], [5, { b: 's' }], [8, { r: 'h' }], [9, { k: [1, 2, 3, 4, 5] }], [11, { k: 'T' }], [1, { w: 1, c: 0 }]];
async function series(n, test) {
  let all = true;
  for (const [g, x] of SIMPLE) for (let i = 0; i < n; i++) {
    const r = await good('play', Object.assign({ tok: DT, g, bet: 100 }, x));
    if (!test(r.res.pay, 100)) all = false;
  }
  return all;
}
await act('force', { a: 'w' });
ok(await series(4, (p, b) => p > b), 'toujours gagnant : chaque jeu gagne (même les paris les plus durs)');
await act('force', { a: 'l' });
ok(await series(4, (p, b) => p < b), 'toujours perdant : chaque jeu perd');
await act('auto');
ok((await sql("select fc, nx, luck from private.profiles where uname = 'dora'"))[0].fc === null, 'retour au hasard normal');
await act('next', { a: 'w' });
r = await good('play', { tok: DT, g: 3, bet: 100, b: 'N17' });
ok(r.res.win && (await sql("select nx from private.profiles where uname = 'dora'"))[0].nx === null, 'prochain gagnant : appliqué une seule fois');
await act('next', { a: 'e' });
r = await good('play', { tok: DT, g: 1, bet: 100, w: 12, c: 5 });
ok(r.res.ecl && !r.res.win, 'prochaine éclipse');
await act('next', { a: 'm' });
r = await good('play', { tok: DT, g: 1, bet: 100, w: 3, c: 20 });
ok(r.res.boost && r.res.win && r.res.mb > r.res.m, 'prochain boost ✦');
await bad('admin', { tok: T, op: 'act', tg: dk, cmd: 'next', a: 'x' }, 'résultat imposé inconnu');
await bad('admin', { tok: DT, op: 'act', tg: dk, cmd: 'force', a: 'w' }, 'réglage du hasard par un non-admin');
await bad('admin', { tok: DT, op: 'cfg', mode: 'w' }, 'mode du casino par un non-admin');

// jeux en plusieurs coups
await act('force', { a: 'w' });
let multiOk = true;
for (let i = 0; i < 8; i++) {
  r = await good('play', { tok: DT, g: 4, bet: 100 });
  if (r.res.on) r = await good('play', { tok: DT, g: 4, a: 's' });
  if (!(r.res.pay > 100)) multiOk = false;
}
ok(multiOk, 'blackjack gagnant imposé');
multiOk = true;
for (let i = 0; i < 4; i++) {
  await good('play', { tok: DT, g: 7, bet: 100, n: 10 });
  for (let k = 0; k < 4; k++) { r = await good('play', { tok: DT, g: 7, a: 'pick', i: k * 6 }); if (r.res.boom) multiOk = false; }
  r = await good('play', { tok: DT, g: 7, a: 'cash' }); if (!(r.res.pay > 100)) multiOk = false;
}
ok(multiOk, 'astéroïdes gagnant imposé (10 éclipses évitées)');
multiOk = true;
for (let i = 0; i < 4; i++) {
  r = await good('play', { tok: DT, g: 10, bet: 100 });
  for (let k = 0; k < 4; k++) {
    if (r.res.mu < 1.01 && r.res.md < 1.01) break;
    r = await good('play', { tok: DT, g: 10, a: r.res.mu >= r.res.md ? 'u' : 'd' });
    if (!r.res.ok) multiOk = false;
  }
  await good('play', { tok: DT, g: 10, a: 'cash' }).catch(() => {});
}
ok(multiOk, 'supernova gagnant imposé');
await good('play', { tok: DT, g: 6, bet: 100 });
ok(+(await sql('select s from private.rounds where g = 6'))[0].s.cp >= 4, 'comète gagnante : vol long');
await sql('delete from private.rounds');
await act('force', { a: 'l' });
multiOk = true;
for (let i = 0; i < 8; i++) {
  r = await good('play', { tok: DT, g: 4, bet: 100 });
  if (r.res.on) r = await good('play', { tok: DT, g: 4, a: 's' });
  if (!(r.res.pay < 100)) multiOk = false;
}
ok(multiOk, 'blackjack perdant imposé');
await good('play', { tok: DT, g: 7, bet: 100, n: 1 });
r = await good('play', { tok: DT, g: 7, a: 'pick', i: 12 });
ok(r.res.boom && r.res.mines.includes(12), 'astéroïdes perdant : première case = éclipse');
r = await good('play', { tok: DT, g: 10, bet: 100 });
r = await good('play', { tok: DT, g: 10, a: r.res.mu >= r.res.md ? 'u' : 'd' });
ok(!r.res.ok, 'supernova perdant imposé');
await good('play', { tok: DT, g: 6, bet: 100 });
ok(+(await sql('select s from private.rounds where g = 6'))[0].s.cp <= 1.15, 'comète perdante : éclipse immédiate');
await sql('delete from private.rounds');
await act('auto');

// réglages globaux
let cf = await good('admin', { tok: T, op: 'cfg', mode: 'w' });
ok(cf.cs.mode === 'w', 'mode « tout gagnant »');
ok(await series(2, (p, b) => p > b), 'tout gagnant : tous les joueurs gagnent');
await good('admin', { tok: T, op: 'cfg', mode: 'l' });
ok(await series(2, (p, b) => p < b), 'tout perdant : tous les joueurs perdent');
await act('force', { a: 'w' });
r = await good('play', { tok: DT, g: 3, bet: 100, b: 'N17' });
ok(r.res.win, 'réglage du joueur prioritaire sur le mode du casino');
await act('auto');
await good('admin', { tok: T, op: 'cfg', mode: '', luck: 100 });
ok(await series(2, (p, b) => p > b), 'chance globale +100 %');
await good('admin', { tok: T, op: 'cfg', luck: -100 });
ok(await series(2, (p, b) => p < b), 'malus global −100 %');
cf = await good('admin', { tok: T, op: 'cfg', luck: 0, pf: 0.5 });
ok(cf.cs.luck === 0 && +cf.cs.pf === 0.5, 'réglage du retour au joueur d’Éclipse');
r = await good('play', { tok: DT, g: 1, bet: 100, w: 6, c: 0 });
ok(r.res.m === 3, 'Éclipse : multiplicateur suivant le réglage (×3 au lieu de ×5,4)');
cf = await good('admin', { tok: T, op: 'cfg', pf: 9 });
ok(+cf.cs.pf === 1.2, 'réglage borné');
await good('admin', { tok: T, op: 'cfg', pf: 0.9 });
await act('luck', { n: 100 });
ok(await series(1, (p, b) => p > b), 'boost de chance d’un joueur');
await act('luck', { n: -100 });
ok(await series(1, (p, b) => p < b), 'malus de chance d’un joueur');
await act('auto');
await act('trio', { n: 5 });
ok((await sql("select tr from private.profiles where uname = 'dora'"))[0].tr === 4, 'déplacer l’éclipse');

// événements annoncés
await bad('admin', { tok: T, op: 'event', name: 'X' }, 'nom d’événement trop court');
await bad('admin', { tok: T, op: 'event', name: 'Fou', xp: 10 }, 'événement hors limites');
const ev = await good('admin', { tok: T, op: 'event', name: 'Nuit des étoiles', msg: 'XP ×2 et bonus ×2 !', luck: 0, xp: 2, bonus: 2, min: 30 });
ok(ev.cs.ev && ev.cs.ev.n === 'Nuit des étoiles' && ev.cs.ev.until > Date.now() + 29 * 60e3, 'événement lancé');
ok((await good('feed', {})).cs.ev?.n === 'Nuit des étoiles', 'événement annoncé à tout le monde (même sans compte)');
ok((await good('me', { tok: DT })).me.cs.ev.xp == 2, 'événement visible par les joueurs');
const x0 = (await good('me', { tok: DT })).me.xp;
r = await good('play', { tok: DT, g: 5, bet: 100, b: 'o' });
ok(r.me.xp - x0 >= 200, 'événement XP ×2');
await sql("update private.profiles set last_bonus = null, streak = 0 where uname = 'dora'");
ok((await good('bonus', { tok: DT })).res.g === 2000, 'événement bonus du jour ×2');
const es = await good('admin', { tok: T, op: 'event', stop: true });
ok(!es.cs.ev && !(await good('me', { tok: DT })).me.cs.ev, 'événement arrêté');
ok((await sql("select count(*)::int c from private.admin_log where cmd in ('cfg','event','event-stop','force','next','luck')"))[0].c >= 10, 'réglages notés dans le journal admin');

console.log('— Achats de skins');
const C = await good('signup', { u: 'Clara', pw: 'secret3', birth: '1992-03-03', terms: true });
const CT = C.tok;
const pv = async (q, a) => (await priv(db, q, a));
const prep = (item, consent = true, tok = CT) => pv('private.checkout_prepare($1, $2, $3)', [tok, item, consent]);
const payOk = (pid, sid, cents, cur = 'eur') => pv('private.pay_ok($1::bigint, $2, $3, $4::bigint, $5)', [pid, sid, 'pi_' + pid, cents, cur]);
const meC = async () => (await good('me', { tok: CT })).me;
let w = await good('wallet', { tok: CT });
ok(w.items.some(x => x.id === 't5' && x.c === 299) && !w.packs && w.lim === 5000 && w.left === 5000 && w.rows.length === 0, 'catalogue et portefeuille initial (plus de packs de jetons)');
ok(!(await prep('t5', false)).ok, 'achat sans accord de livraison immédiate refusé');
ok(!(await prep('zz')).ok, 'article inconnu refusé');
ok(!(await prep('a1')).ok, 'article en jetons non vendu en euros');
ok(!(await prep('t5', true, 'f'.repeat(64))).ok, 'achat sans session refusé');
let pa = await prep('t5');
ok(pa.ok && pa.r.cents === 299 && pa.r.item === 't5' && pa.r.chips === undefined, 'préparation du paiement (prix lu en base)');
await pv('private.checkout_open($1::bigint, $2)', [pa.r.pid, 'cs_A']);
ok((await good('wallet', { tok: CT })).spent === 299, 'paiement en cours compté dans le plafond');
ok(!(await prep('t5')).ok, 'deux paiements pour le même skin');
const c0 = (await meC()).bal;
ok((await payOk(pa.r.pid, 'cs_A', 100)).r.err && !(await meC()).own.t5, 'montant différent : rien débloqué');
ok((await payOk(pa.r.pid, 'cs_B', 299)).r.err && !(await meC()).own.t5, 'autre session Stripe : rien débloqué');
ok((await payOk(pa.r.pid, 'cs_A', 299, 'usd')).r.err, 'autre devise : rien débloqué');
ok((await payOk(pa.r.pid, 'cs_A', 299)).r.ok, 'paiement confirmé');
let mc = await meC();
ok(mc.own.t5 && mc.eq.th === 't5' && mc.bal === c0, 'skin débloqué et équipé, aucun jeton donné');
ok((await payOk(pa.r.pid, 'cs_A', 299)).r.dup, 'webhook reçu deux fois : traité une seule fois');
ok(!(await prep('t5')).ok, 'skin déjà possédé : pas de deuxième paiement');
await good('shop', { tok: CT, id: 't0' });
ok((await good('shop', { tok: CT, id: 't5' })).me.eq.th === 't5', 'skin payé rééquipé gratuitement');
await good('setlim', { tok: CT, lim: 2000 });
w = await good('wallet', { tok: CT });
ok(w.lim === 2000 && w.left === 1701, 'baisse du plafond immédiate');
w = await good('setlim', { tok: CT, lim: 30000 });
ok(w.lim === 2000 && w.next === 30000 && w.at > Date.now() + 6 * 86400e3, 'hausse du plafond différée de 7 jours');
await bad('setlim', { tok: CT, lim: 999999 }, 'plafond hors liste');
await sql("update private.profiles set lim_at = now() - interval '1 second' where uname = 'clara'");
ok((await good('wallet', { tok: CT })).lim === 30000, 'hausse appliquée après 7 jours');
await sql(`update private.purchases set cents = 29950 where id = ${pa.r.pid}`);
const big = await prep('a7');
ok(!big.ok && /limite de 300 €/.test(big.message), 'plafond sur 30 jours respecté : ' + (big.message || ''));
await sql(`update private.purchases set cents = 299 where id = ${pa.r.pid}`);
for (const it of ['a5', 'a6', 'a7']) await prep(it);
ok(!(await prep('a8')).ok, 'trop de paiements ouverts en même temps');
await sql("update private.purchases set status = 'expired' where status = 'new'");
await pv('private.pay_expired($1)', ['cs_A']);
ok((await sql("select status from private.purchases where sid = 'cs_A'"))[0].status === 'paid', 'expiration sans effet sur un achat payé');
const back = await pv('private.pay_back($1, $2)', ['pi_' + pa.r.pid, 'refunded']);
mc = await meC();
ok(back.r.ok && !mc.own.t5 && mc.eq.th === 't0', 'remboursement : skin retiré, thème de départ remis');
ok((await pv('private.pay_back($1, $2)', ['pi_' + pa.r.pid, 'disputed'])).r.skip, 'remboursement traité une seule fois');
w = await good('wallet', { tok: CT });
ok(w.rows.some(x => x.s === 'refunded') && w.spent === 0, 'historique d’achats et remboursement hors plafond');
const by = await good('admin', { tok: T, op: 'buys', lim: 50 });
ok(by.tot.n === 0 && by.tot.nr === 1 && by.tot.cr === 299 && by.rows.length >= 1, 'admin : suivi des achats');
await bad('admin', { tok: CT, op: 'buys' }, 'suivi des achats réservé à l’admin');
const rpcPriv = await call('checkout_prepare', { tok: CT });
ok(rpcPriv.status === 404, 'fonctions de paiement inaccessibles depuis le site');

console.log('— Pause de jeu');
await sql("update private.profiles set bal = 5000, last_bonus = null where uname = 'clara'");
await bad('pause', { tok: CT, days: 3 }, 'durée de pause hors liste');
const pz = await good('pause', { tok: CT, days: 7 });
ok(pz.me.ex > Date.now() + 6 * 86400e3, 'pause enregistrée');
await bad('play', { tok: CT, g: 5, bet: 10, b: 'o' }, 'partie pendant la pause');
await bad('bonus', { tok: CT }, 'bonus pendant la pause');
ok(!(await prep('a5')).ok, 'achat pendant la pause');
await bad('adreward', { tok: CT }, 'pub récompensée pendant la pause');
await good('pause', { tok: CT, days: 1 });
ok((await good('me', { tok: CT })).me.ex > Date.now() + 6 * 86400e3, 'une pause ne peut pas être raccourcie');

console.log('— Taux de retour (beaucoup de parties)');
await sql("update private.profiles set bal = 1000000000000, is_admin = false, fc = null, nx = null, luck = 0");
await sql("update private.cfg set mode = '', luck = 0, pf = 0.9, ev_until = null");
const RT = [
  [1, { w: 6, c: 0 }, 0.853], [2, {}, 0.7625], [3, { b: 'o' }, 0.973], [5, { b: 'u' }, 0.917], [5, { b: 'd' }, 0.9],
  [8, { r: 'm' }, 0.97], [9, { k: [1, 2, 3] }, 0.95], [11, { k: 'B' }, 0.989], [11, { k: 'P' }, 0.988],
];
const ROUNDS = +(process.env.ROUNDS || 4000);
for (const [g, extra, want] of RT) {
  await sql('delete from private.history');
  for (let i = 0; i < ROUNDS; i++) await good('play', Object.assign({ tok: T, g, bet: 100 }, extra));
  // slots : les jackpots ×300 et ×800 (1 tirage sur 8 000) sont trop rares pour 5 000 parties, on mesure donc le reste (76,25 % théorique sur 90 %)
  const [{ b, p }] = await sql(g === 2 ? 'select sum(b)::float8 b, sum(case when p < 300 * b then p else 0 end)::float8 p from private.history' : 'select sum(b)::float8 b, sum(p)::float8 p from private.history');
  const rtp = p / b, tol = g === 9 || g === 8 || g === 2 ? 0.12 : 0.05;
  console.log(`  jeu ${g} ${JSON.stringify(extra)} : retour ${(rtp * 100).toFixed(1)} % (théorique ${(want * 100).toFixed(1)} %)`);
  if (ROUNDS >= 5000) ok(Math.abs(rtp - want) < tol, `jeu ${g} : retour trop éloigné de la théorie`);
}

console.log(`\n${passes} vérifications réussies, ${fails} échec(s)`);
process.exit(fails ? 1 : 0);
