-- =====================================================================
--  ÉCLIPSE – Casino orbital : base de données et jeux côté serveur
--  À coller en entier dans Supabase > SQL Editor > New query > Run.
--  Le script peut être relancé : il remplace les fonctions sans
--  toucher aux comptes ni à l'historique déjà enregistrés.
--
--  Principe : le navigateur ne décide de rien. Chaque mise, chaque
--  tirage et chaque gain est calculé ici, dans une transaction.
--  Les tables sont dans le schéma "private", invisible depuis le site :
--  on n'y accède que par les fonctions publiques en bas du fichier.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;
create schema if not exists private;
revoke all on schema private from public;

-- ---------------------------------------------------------------- tables
create table if not exists private.profiles (
  id          bigserial primary key,
  username    text not null,
  uname       text not null unique,          -- nom en minuscules, pour la connexion
  pw          text not null,                 -- mot de passe haché (bcrypt)
  birth       date,
  created     timestamptz not null default now(),
  seen        timestamptz not null default now(),
  banned      boolean not null default false,
  is_admin    boolean not null default false,
  fails       int not null default 0,        -- essais de connexion ratés
  lock_until  timestamptz,
  bal         bigint not null default 10000 check (bal >= 0),
  xp          bigint not null default 0,
  streak      int not null default 0,
  last_bonus  date,
  last_rescue date,
  xb          int not null default 0,        -- mises restantes avec XP ×2
  av          text not null default '🚀',
  own         jsonb not null default '{"a0":1}',
  st          jsonb not null default '{"n":0,"w":0,"l":0,"p":0,"b":0,"y":0,"best":0,"bm":0,"ws":0,"mws":0,"g":{}}',
  ach         jsonb not null default '{}',
  eh          jsonb not null default '[]',   -- 14 derniers tours du jeu Éclipse
  tr          int not null default 0,        -- position de l'éclipse au prochain tour
  peak        bigint not null default 10000
);

create table if not exists private.sessions (
  tok     bytea primary key,                 -- empreinte SHA-256 du jeton
  uid     bigint not null references private.profiles on delete cascade,
  created timestamptz not null default now(),
  expires timestamptz not null
);
create index if not exists sessions_uid on private.sessions(uid);

create table if not exists private.history (
  id  bigserial primary key,
  uid bigint not null references private.profiles on delete cascade,
  t   timestamptz not null default now(),
  g   smallint not null,
  b   bigint not null,
  p   bigint not null,
  r   char(1) not null,
  d   text
);
create index if not exists history_t on private.history(t desc);
create index if not exists history_uid on private.history(uid, t desc);
create index if not exists history_wins on private.history(t desc) where r = 'w';

-- parties en plusieurs coups (blackjack, comète, astéroïdes, supernova)
create table if not exists private.rounds (
  uid bigint not null references private.profiles on delete cascade,
  g   smallint not null,
  bet bigint not null,
  s   jsonb not null,
  t0  timestamptz not null default clock_timestamp(),
  primary key (uid, g)
);

-- jeu responsable : plafond d'achats sur 30 jours (en centimes) et pause de jeu
alter table private.profiles add column if not exists lim        int not null default 5000;
alter table private.profiles add column if not exists lim_next   int;           -- hausse demandée…
alter table private.profiles add column if not exists lim_at     timestamptz;   -- …appliquée seulement à cette date
alter table private.profiles add column if not exists excl_until timestamptz;   -- pause (auto-exclusion) jusqu'à cette date
alter table private.profiles add column if not exists bought     bigint not null default 0;  -- jetons achetés au total

-- réglages de l'admin, joueur par joueur
alter table private.profiles add column if not exists nx   text;               -- prochain résultat imposé : w gagnant, l perdant, e éclipse, m boost
alter table private.profiles add column if not exists fc   text;               -- résultat imposé à chaque partie : w ou l
alter table private.profiles add column if not exists luck int not null default 0;   -- chance du joueur, de -100 (malus) à +100 (boost)
-- skins équipés : avatar, thème, dos de cartes, effet de gain
alter table private.profiles add column if not exists eq   jsonb not null default '{"av":"a0","th":"t0","cb":"c0","fx":"f0"}';
-- pubs récompensées
alter table private.profiles add column if not exists ad_day  date;
alter table private.profiles add column if not exists ad_n    int not null default 0;
alter table private.profiles add column if not exists ad_last timestamptz;

-- réglages globaux du casino (une seule ligne), modifiés depuis le panneau admin
create table if not exists private.cfg (
  id       int primary key default 1 check (id = 1),
  mode     text not null default '' check (mode in ('', 'w', 'l')),       -- '' hasard, 'w' tout gagnant, 'l' tout perdant
  luck     int not null default 0 check (luck between -100 and 100),      -- chance de tous les joueurs
  pf       numeric not null default 0.9 check (pf between 0.5 and 1.2),   -- part des gains payée au jeu Éclipse
  ev_name  text,                                                          -- événement en cours
  ev_msg   text,
  ev_luck  int not null default 0 check (ev_luck between -100 and 100),
  ev_xp    numeric not null default 1 check (ev_xp between 1 and 3),
  ev_bonus numeric not null default 1 check (ev_bonus between 1 and 5),
  ev_until timestamptz
);
insert into private.cfg(id) values (1) on conflict (id) do nothing;

-- catalogue de la boutique : skins (av avatar, th thème, cb dos de cartes, fx effet de gain) et boosts XP (xp).
-- Prix soit en jetons (chips), soit en euros (cents, en centimes) : un skin payé en euros ne donne jamais de jetons.
create table if not exists private.items (
  id      text primary key,
  k       text not null check (k in ('av', 'th', 'cb', 'fx', 'xp')),
  name    text not null,
  icon    text not null,
  chips   bigint check (chips >= 0),
  cents   int check (cents >= 50),
  n       int not null default 0,          -- boosts XP : nombre de mises
  ord     int not null default 0,
  on_sale boolean not null default true,
  check ((chips is null) <> (cents is null))
);
insert into private.items(id, k, name, icon, chips, cents, n, ord) values
  ('a0', 'av', 'Fusée',                 '🚀', 0,      null, 0, 1),
  ('a1', 'av', 'Renard stellaire',      '🦊', 2500,   null, 0, 2),
  ('a2', 'av', 'Dragon d’éclipse',      '🐉', 12000,  null, 0, 3),
  ('a3', 'av', 'Couronne',              '👑', 40000,  null, 0, 4),
  ('a4', 'av', 'Lune d’or',             '🌙', 100000, null, 0, 5),
  ('a5', 'av', 'Licorne cosmique',      '🦄', null,   99,   0, 6),
  ('a6', 'av', 'Visiteur',              '👽', null,   99,   0, 7),
  ('a7', 'av', 'Loup lunaire',          '🐺', null,   149,  0, 8),
  ('a8', 'av', 'Oracle',                '🔮', null,   199,  0, 9),
  ('t0', 'th', 'Nuit dorée',            '🌌', 0,      null, 0, 1),
  ('t1', 'th', 'Aurore boréale',        '🌅', 25000,  null, 0, 2),
  ('t2', 'th', 'Nébuleuse rose',        '🌸', 60000,  null, 0, 3),
  ('t3', 'th', 'Abysses',               '🌊', null,   199,  0, 4),
  ('t4', 'th', 'Supernova rouge',       '🔥', null,   199,  0, 5),
  ('t5', 'th', 'Or royal',              '💎', null,   299,  0, 6),
  ('c0', 'cb', 'Classique',             '🂠', 0,      null, 0, 1),
  ('c1', 'cb', 'Céleste',               '✨', 15000,  null, 0, 2),
  ('c2', 'cb', 'Lunaire',               '🌙', null,   99,   0, 3),
  ('c3', 'cb', 'Galaxie',               '🌌', null,   149,  0, 4),
  ('f0', 'fx', 'Confettis',             '🎉', 0,      null, 0, 1),
  ('f1', 'fx', 'Pluie d’étoiles',       '🌠', 30000,  null, 0, 2),
  ('f2', 'fx', 'Feu d’artifice',        '🎆', null,   149,  0, 3),
  ('f3', 'fx', 'Pluie d’or',            '🪙', null,   199,  0, 4),
  ('x1', 'xp', 'Double XP',             '⚡', 2000,   null, 20, 1),
  ('x2', 'xp', 'Double XP longue durée','🌠', 8000,   null, 100, 2)
on conflict (id) do nothing;

-- l'ancienne vente de jetons contre de l'argent est supprimée
drop table if exists private.packs;

create table if not exists private.purchases (
  id       bigserial primary key,
  uid      bigint references private.profiles on delete set null,
  uname    text not null,
  pack     text not null,                -- article acheté (skin de private.items)
  chips    bigint not null,              -- toujours 0 : plus aucune vente de jetons
  cents    int not null,
  status   text not null default 'new' check (status in ('new', 'open', 'paid', 'expired', 'refunded', 'disputed')),
  sid      text unique,                  -- session Stripe Checkout
  pi       text,                         -- paiement Stripe (payment_intent)
  consent  timestamptz not null,         -- accord pour une livraison immédiate (fin du droit de rétractation)
  created  timestamptz not null default now(),
  paid     timestamptz,
  refunded timestamptz,
  taken    bigint not null default 0     -- jetons repris après un remboursement ou une contestation
);
create index if not exists purchases_uid on private.purchases(uid, created desc);
create index if not exists purchases_pi on private.purchases(pi);

create table if not exists private.admin_log (
  id    bigserial primary key,
  t     timestamptz not null default now(),
  admin bigint,
  cmd   text,
  tg    text,
  n     numeric
);

-- ---------------------------------------------------------------- outils
create or replace function private.today() returns date language sql stable
as $$ select (now() at time zone 'Europe/Paris')::date $$;

-- hasard cryptographique : nombre dans [0, 1)
create or replace function private.rnd() returns double precision language sql volatile
set search_path = private, extensions, public
as $$ select ((('x' || encode(gen_random_bytes(8), 'hex'))::bit(64)::bigint & 9007199254740991)::double precision / 9007199254740992.0) $$;

create or replace function private.rint(n int) returns int language sql volatile
as $$ select floor(private.rnd() * n)::int $$;

create or replace function private.dr() returns jsonb language sql volatile
as $$ select jsonb_build_object('v', private.rint(13), 's', private.rint(4)) $$;

create or replace function private.nf(x numeric) returns text language sql immutable
as $$ select replace(trim(trailing '.' from case when x = trunc(x) then trunc(x)::text else rtrim(x::text, '0') end), '.', ',') $$;

create or replace function private.hv(h jsonb) returns int language plpgsql immutable as $$
declare t int := 0; a int := 0; c jsonb; v int;
begin
  for c in select * from jsonb_array_elements(h) loop
    v := (c->>'v')::int;
    if v = 0 then t := t + 11; a := a + 1; else t := t + least(v + 1, 10); end if;
  end loop;
  while t > 21 and a > 0 loop t := t - 10; a := a - 1; end loop;
  return t;
end $$;

create or replace function private.bv(v int) returns int language sql immutable
as $$ select case when v >= 9 then 0 else v + 1 end $$;

create or replace function private.btot(h jsonb) returns int language sql immutable
as $$ select coalesce(sum(private.bv((c->>'v')::int)), 0)::int % 10 from jsonb_array_elements(h) c $$;

create or replace function private.mm(n int, k int) returns numeric language plpgsql immutable as $$
declare m numeric := 0.97; j int;
begin
  for j in 0 .. k - 1 loop m := m * (25 - j) / (25 - n - j); end loop;
  return floor(m * 100) / 100;
end $$;

create or replace function private.hmul(v int, d text) returns numeric language sql immutable
as $$ select floor(0.96 * 13 / (case when d = 'u' then 14 - v else v end) * 100) / 100 $$;

create or replace function private.sym() returns int language plpgsql volatile as $$
declare x int := private.rint(20);
begin
  return case when x < 7 then 0 when x < 12 then 1 when x < 16 then 2 when x < 18 then 3 when x < 19 then 4 else 5 end;
end $$;

-- ---------------------------------------------------------------- comptes
create or replace function private.auth(_tok text) returns bigint language plpgsql
set search_path = private, extensions, public as $$
declare u bigint; b boolean;
begin
  if _tok is null or _tok !~ '^[0-9a-f]{64}$' then raise exception 'AUTH'; end if;
  select s.uid, p.banned into u, b
    from private.sessions s join private.profiles p on p.id = s.uid
   where s.tok = digest(decode(_tok, 'hex'), 'sha256') and s.expires > now();
  if u is null then raise exception 'AUTH'; end if;
  if b then raise exception 'Ce compte a été suspendu par l’admin'; end if;
  return u;
end $$;

create or replace function private.new_session(u bigint) returns text language plpgsql
set search_path = private, extensions, public as $$
declare raw bytea := gen_random_bytes(32);
begin
  delete from private.sessions where uid = u and expires < now();
  insert into private.sessions(tok, uid, expires) values (digest(raw, 'sha256'), u, now() + interval '60 days');
  return encode(raw, 'hex');
end $$;

-- état public du casino : réglage Éclipse, mode, chance globale, événement en cours (affiché aux joueurs)
create or replace function private.cstate() returns jsonb language sql stable as $$
  select jsonb_build_object('pf', pf, 'mode', mode, 'luck', luck,
    'ev', case when ev_until > now() then jsonb_build_object('n', ev_name, 'msg', ev_msg, 'luck', ev_luck, 'xp', ev_xp,
                                                              'bonus', ev_bonus, 'until', (extract(epoch from ev_until) * 1000)::bigint) end)
    from private.cfg where id = 1
$$;

create or replace function private.snap(u bigint) returns jsonb language sql volatile as $$
  select jsonb_build_object(
    'n', username, 'bal', bal, 'xp', xp, 'streak', streak, 'xb', xb, 'av', av, 'own', own, 'eq', eq, 'cs', private.cstate(),
    'adn', case when ad_day = private.today() then ad_n else 0 end,
    'st', st, 'ach', ach, 'eh', eh, 'tr', tr, 'adm', is_admin,
    'c', (extract(epoch from created) * 1000)::bigint,
    'bok', last_bonus is distinct from private.today(),
    'rok', bal < 1 and last_rescue is distinct from private.today(),
    'ex', case when excl_until > now() then (extract(epoch from excl_until) * 1000)::bigint end)
  from private.profiles where id = u
$$;

-- en plpgsql (et pas en sql) pour ne pas être « inliné » : ainsi le solde est relu
-- après le paiement, calculé dans les arguments de l'appel
create or replace function private.ret(u bigint, res jsonb, ach jsonb) returns jsonb language plpgsql volatile as $$
begin
  return jsonb_build_object('res', res, 'me', private.snap(u), 'ach', coalesce(ach, '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- mises et gains
create or replace function private.betv(p jsonb) returns bigint language plpgsql immutable as $$
begin
  if coalesce(p->>'bet', '') !~ '^[0-9]{1,13}$' or (p->>'bet')::bigint < 1 then
    raise exception 'Mise invalide';
  end if;
  return (p->>'bet')::bigint;
end $$;

-- pause de jeu choisie par le joueur : ni mise, ni bonus, ni achat jusqu'à la date prévue
create or replace function private.excl(u bigint) returns void language plpgsql as $$
declare x timestamptz;
begin
  select excl_until into x from private.profiles where id = u;
  if x > now() then
    raise exception 'Pause de jeu en cours jusqu’au % : ni partie ni achat d’ici là',
      to_char(x at time zone 'Europe/Paris', 'DD/MM/YYYY à HH24:MI');
  end if;
end $$;

create or replace function private.take(u bigint, bet bigint) returns void language plpgsql as $$
begin
  perform private.excl(u);
  update private.profiles set bal = bal - bet where id = u and bal >= bet;
  if not found then raise exception 'Solde insuffisant pour cette mise'; end if;
end $$;

-- ---------------------------------------------------------------- réglages de l'admin
-- Résultat voulu pour la partie qui commence, par ordre de priorité :
--   1. « prochain coup » imposé au joueur (consommé), 2. « toujours » imposé au joueur,
--   3. mode du casino (tout gagnant / tout perdant), 4. chance : globale + événement + joueur.
-- Renvoie 'w' gagnant, 'l' perdant, 'e' éclipse, 'm' boost (jeu Éclipse) ou '' : hasard normal.
create or replace function private.want(u bigint) returns text language plpgsql as $$
declare _nx text; _fc text; _ul int; _c record; _l int;
begin
  select nx, fc, luck into _nx, _fc, _ul from private.profiles where id = u;
  if coalesce(_nx, '') <> '' then
    update private.profiles set nx = null where id = u;
    return _nx;
  end if;
  if _fc in ('w', 'l') then return _fc; end if;
  select * into _c from private.cfg where id = 1;
  if _c.mode in ('w', 'l') then return _c.mode; end if;
  _l := greatest(-100, least(100, coalesce(_c.luck, 0) + coalesce(_ul, 0)
                                  + case when _c.ev_until > now() then _c.ev_luck else 0 end));
  if _l > 0 and private.rnd() * 100 < _l then return 'w'; end if;
  if _l < 0 and private.rnd() * 100 < -_l then return 'l'; end if;
  return '';
end $$;

-- pour les jeux autres qu'Éclipse : éclipse = perdant, boost = gagnant
create or replace function private.wl(w text) returns text language sql immutable
as $$ select case when w in ('w', 'm') then 'w' when w in ('l', 'e') then 'l' else '' end $$;

-- le tirage convient-il au résultat voulu ?
create or replace function private.okw(w text, pay bigint, bet bigint) returns boolean language sql immutable
as $$ select case when w = 'w' then pay > bet when w = 'l' then pay < bet else true end $$;

-- succès : vérifiés et payés par le serveur
create or replace function private.achk(u bigint) returns jsonb language plpgsql as $$
declare pr record; a record; res jsonb := '[]'; ok boolean; bonus bigint := 0; na jsonb;
begin
  select * into pr from private.profiles where id = u for update;
  na := pr.ach;
  for a in select * from (values
      ('w1','🌟','Première étoile',500), ('n10','🎯','Habitué',1000), ('n100','🛰️','Pilier du casino',5000),
      ('all','🧭','Explorateur',5000), ('x10','💎','Coup de maître',3000), ('ws5','🔥','En feu',2500),
      ('b100','💰','Magnat',10000), ('or','🏅','Rang Or',8000)) v(id, i, t, r)
  loop
    continue when na ? a.id;
    ok := case a.id
      when 'w1'   then (pr.st->>'w')::int >= 1
      when 'n10'  then (pr.st->>'n')::int >= 10
      when 'n100' then (pr.st->>'n')::int >= 100
      when 'all'  then (select count(*) from jsonb_object_keys(pr.st->'g')) >= 11
      when 'x10'  then (pr.st->>'bm')::numeric >= 10
      when 'ws5'  then (pr.st->>'mws')::int >= 5
      when 'b100' then pr.bal >= 100000
      when 'or'   then pr.xp >= 40000
      else false end;
    if ok then
      na := na || jsonb_build_object(a.id, (extract(epoch from now()) * 1000)::bigint);
      bonus := bonus + a.r;
      res := res || jsonb_build_array(jsonb_build_object('id', a.id, 'i', a.i, 't', a.t, 'r', a.r));
    end if;
  end loop;
  if bonus > 0 then
    update private.profiles set ach = na, bal = bal + bonus, peak = greatest(peak, bal + bonus) where id = u;
  end if;
  return res;
end $$;

-- fin de partie : paiement, XP, statistiques, historique, succès
create or replace function private.settle(u bigint, g int, bet bigint, pay bigint, d text) returns jsonb language plpgsql as $$
declare r text := case when pay > bet then 'w' when pay < bet then 'l' else 'p' end; s jsonb; pr record; x bigint;
begin
  select * into pr from private.profiles where id = u for update;
  x := case when pr.xb > 0 then bet * 2 else bet end;
  x := floor(x * coalesce((select ev_xp from private.cfg where id = 1 and ev_until > now()), 1));   -- événement « XP ×2 »
  s := pr.st;
  s := jsonb_set(s, '{n}', to_jsonb(coalesce((s->>'n')::bigint, 0) + 1));
  s := jsonb_set(s, array[r], to_jsonb(coalesce((s->>r)::bigint, 0) + 1));
  s := jsonb_set(s, '{b}', to_jsonb(coalesce((s->>'b')::bigint, 0) + bet));
  s := jsonb_set(s, '{y}', to_jsonb(coalesce((s->>'y')::bigint, 0) + pay));
  if s->'g' is null then s := jsonb_set(s, '{g}', '{}'); end if;
  s := jsonb_set(s, array['g', g::text], to_jsonb(coalesce((s->'g'->>g::text)::int, 0) + 1));
  if r = 'w' then
    s := jsonb_set(s, '{ws}', to_jsonb(coalesce((s->>'ws')::int, 0) + 1));
    s := jsonb_set(s, '{mws}', to_jsonb(greatest(coalesce((s->>'mws')::int, 0), (s->>'ws')::int)));
    s := jsonb_set(s, '{best}', to_jsonb(greatest(coalesce((s->>'best')::bigint, 0), pay - bet)));
    if bet > 0 then
      s := jsonb_set(s, '{bm}', to_jsonb(greatest(coalesce((s->>'bm')::numeric, 0), round(pay::numeric / bet, 2))));
    end if;
  elsif r = 'l' then
    s := jsonb_set(s, '{ws}', '0');
  end if;
  update private.profiles
     set bal = bal + pay, xp = xp + x, xb = greatest(xb - 1, 0), st = s,
         peak = greatest(peak, bal + pay), seen = now()
   where id = u;
  insert into private.history(uid, g, b, p, r, d) values (u, g, bet, pay, r, left(d, 80));
  return private.achk(u);
end $$;

-- ================================================================ JEUX
-- 1 · Éclipse (anneau de 36 cases)
create or replace function private.g1(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _w int; _c int; _bet bigint; _tr int; _eh jsonb; _m numeric; _l int; _st int; _hit boolean; _dk int;
        _ecl boolean; _boost boolean; _win boolean; _mb numeric := 0; _pay bigint := 0; _d text; _ach jsonb; _wa text; _pf numeric;
begin
  if coalesce(p->>'w', '') !~ '^[0-9]{1,2}$' or coalesce(p->>'c', '') !~ '^[0-9]{1,2}$' then raise exception 'Paramètres invalides'; end if;
  _w := (p->>'w')::int; _c := (p->>'c')::int;
  if _w < 1 or _w > 24 or _c > 35 then raise exception 'Paramètres invalides'; end if;
  _bet := private.betv(p); perform private.take(u, _bet);
  select tr, eh into _tr, _eh from private.profiles where id = u;
  select pf into _pf from private.cfg where id = 1;
  _m := floor(coalesce(_pf, 0.9) * 36 / _w * 100) / 100;
  _st := ((_c - (_w - 1) / 2) % 36 + 36) % 36;
  _wa := private.want(u);
  for _try in 1 .. 1000 loop
    _l := private.rint(36);
    if _wa = 'm' then _l := (_st + private.rint(_w)) % 36; _tr := _l; end if;   -- boost : l'étoile se place dans l'arc du joueur
    _hit := ((_l - _st) % 36 + 36) % 36 < _w;
    _dk := ((_l - _tr) % 36 + 36) % 36;
    _ecl := _dk in (1, 35); _boost := _dk = 0; _win := _hit and not _ecl;
    exit when _wa in ('', 'm') or (_wa = 'w' and _win) or (_wa = 'l' and not _hit) or (_wa = 'e' and _ecl);
  end loop;
  if _win then _mb := case when _boost then floor(_m) + 1 else _m end; _pay := floor(_bet * _mb); end if;
  _d := case
    when _win and _boost then '✦ Boost : ×' || private.nf(_m) || ' devient ×' || private.nf(_mb)
    when _win then '×' || private.nf(_mb) || ' · case ' || (_l + 1)
    when _ecl then case when _hit then 'L’Éclipse a englouti ta victoire !' else 'La banque avale le tour' end
    else 'Posé en case ' || (_l + 1) end;
  _eh := jsonb_build_array(jsonb_build_object('r', case when _win then 'w' when _ecl then 'e' else 'l' end, 'm', _mb)) || _eh;
  _eh := (select coalesce(jsonb_agg(e order by i), '[]') from jsonb_array_elements(_eh) with ordinality t(e, i) where i <= 14);
  update private.profiles set eh = _eh, tr = private.rint(36) where id = u;
  _ach := private.settle(u, 1, _bet, _pay, _d);
  return private.ret(u, jsonb_build_object('L', _l, 'hit', _hit, 'ecl', _ecl, 'boost', _win and _boost, 'win', _win,
                                           'm', _m, 'mb', _mb, 'pay', _pay, 'tr', _tr), _ach);
end $$;

-- 2 · Machine à sous
create or replace function private.g2(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _bet bigint := private.betv(p); _r int[]; _sm int[] := array[4,11,25,80,300,800];
        _sy text[] := array['🌙','⭐','☄️','🪐','💎','🌑']; _mul int; _pay bigint; _d text; _wa text;
begin
  perform private.take(u, _bet);
  _wa := private.wl(private.want(u));
  for _try in 1 .. 1000 loop
    _r := array[private.sym(), private.sym(), private.sym()];
    _mul := case when _r[1] <> _r[2] then 0 when _r[2] = _r[3] then _sm[_r[1] + 1] when _r[1] < 2 then 1 else 0 end;
    _pay := _bet * _mul;
    exit when private.okw(_wa, _pay, _bet);
  end loop;
  _d := case when _mul = 1 then 'Paire à gauche : mise rendue'
             when _mul > 0 then repeat(_sy[_r[1] + 1], 3) || ' · ×' || _mul
             when _r[1] = _r[2] then 'Si près… deux symboles alignés !' else 'Aucune combinaison' end;
  return private.ret(u, jsonb_build_object('r', to_jsonb(_r), 'mul', _mul, 'pay', _pay), private.settle(u, 2, _bet, _pay, _d));
end $$;

-- 3 · Roulette (européenne, 37 cases)
create or replace function private.g3(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _b text := p->>'b'; _bet bigint; _j int; _n int; _win boolean; _mul int; _pay bigint; _col text; _wa text;
        _wo int[] := array[0,32,15,19,4,21,2,25,17,34,6,27,13,36,11,30,8,23,10,5,24,16,33,1,20,14,31,9,22,18,29,7,28,12,35,3,26];
        _rd int[] := array[1,3,5,7,9,12,14,16,18,19,21,23,25,27,30,32,34,36];
begin
  if _b is null or not (_b in ('o','l','p','i','d1','d2','d3') or _b ~ '^N([0-9]|[12][0-9]|3[0-6])$') then
    raise exception 'Pari invalide';
  end if;
  _bet := private.betv(p); perform private.take(u, _bet);
  _mul := case when left(_b, 1) = 'N' then 36 when left(_b, 1) = 'd' then 3 else 2 end;
  _wa := private.wl(private.want(u));
  for _try in 1 .. 1000 loop
    _j := private.rint(37); _n := _wo[_j + 1];
    _win := case _b
      when 'o' then _n = any(_rd)
      when 'l' then _n > 0 and not (_n = any(_rd))
      when 'p' then _n > 0 and _n % 2 = 0
      when 'i' then _n % 2 = 1
      else case when left(_b, 1) = 'N' then _n = substr(_b, 2)::int
                else _n > 0 and ceil(_n / 12.0) = substr(_b, 2)::int end end;
    _pay := case when _win then _bet * _mul else 0 end;
    exit when private.okw(_wa, _pay, _bet);
  end loop;
  _col := case when _n = 0 then 'Éclipse' when _n = any(_rd) then 'Or' else 'Lune' end;
  return private.ret(u, jsonb_build_object('j', _j, 'n', _n, 'win', _win, 'mul', _mul, 'pay', _pay),
    private.settle(u, 3, _bet, _pay, case when _win then _n || ' ' || _col || ' · ×' || _mul else 'Sorti : ' || _n || ' ' || _col end));
end $$;

-- 4 · Blackjack (le croupier reste à 17, blackjack payé 3 pour 2)
create or replace function private.bj_draw(d jsonb) returns jsonb language plpgsql volatile as $$
begin
  while private.hv(d) < 17 loop d := d || jsonb_build_array(private.dr()); end loop;
  return d;
end $$;

create or replace function private.bj_pay(bet bigint, pc jsonb, dc jsonb) returns bigint language plpgsql immutable as $$
declare _p int := private.hv(pc); _d int := private.hv(dc); _nat boolean := _p = 21 and jsonb_array_length(pc) = 2;
        _dn boolean := _d = 21 and jsonb_array_length(dc) = 2;
begin
  return case when _p > 21 then 0 when _nat and not _dn then floor(bet * 2.5) when _dn and not _nat then 0
              when _d > 21 then bet * 2 when _p > _d then bet * 2 when _p = _d then bet else 0 end;
end $$;

-- main finale du croupier. Avec un résultat voulu par l'admin, la carte cachée (jamais montrée
-- au joueur) et les cartes suivantes sont retirées jusqu'à l'obtenir.
create or replace function private.bj_deal(pc jsonb, dc jsonb, wa text, bet bigint, draw boolean) returns jsonb language plpgsql volatile as $$
declare d jsonb;
begin
  for i in 1 .. 300 loop
    d := case when i = 1 then dc else jsonb_build_array(dc->0, private.dr()) end;
    if draw then d := private.bj_draw(d); end if;
    exit when private.okw(wa, private.bj_pay(bet, pc, d), bet);
  end loop;
  return d;
end $$;

-- carte tirée par le joueur : avec « gagnant » voulu, on évite qu'il dépasse 21
create or replace function private.bj_card(pc jsonb, wa text) returns jsonb language plpgsql volatile as $$
declare c jsonb;
begin
  for i in 1 .. 60 loop
    c := private.dr();
    exit when wa <> 'w' or private.hv(pc || jsonb_build_array(c)) <= 21;
  end loop;
  return pc || jsonb_build_array(c);
end $$;

create or replace function private.bj_end(u bigint, bet bigint, pc jsonb, dc jsonb) returns jsonb language plpgsql as $$
declare _p int := private.hv(pc); _d int := private.hv(dc); _nat boolean; _dn boolean; _pay bigint := private.bj_pay(bet, pc, dc); _t text := 'Le croupier l’emporte';
begin
  _nat := _p = 21 and jsonb_array_length(pc) = 2;
  _dn := _d = 21 and jsonb_array_length(dc) = 2;
  if _p > 21 then _t := 'Tu dépasses 21';
  elsif _nat and not _dn then _t := 'Blackjack ! Payé 3 pour 2';
  elsif _dn and not _nat then _t := 'Blackjack du croupier';
  elsif _d > 21 then _t := 'Le croupier dépasse 21';
  elsif _p > _d then _t := _p || ' contre ' || _d;
  elsif _p = _d then _t := 'Égalité : mise rendue';
  end if;
  return private.ret(u, jsonb_build_object('on', false, 'p', pc, 'd', dc, 'bet', bet, 'pay', _pay, 't', _t),
                     private.settle(u, 4, bet, _pay, _t));
end $$;

create or replace function private.g4(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _a text := coalesce(p->>'a', 'go'); _rd record; _bet bigint; _pc jsonb; _dc jsonb; _v int; _wa text;
begin
  select * into _rd from private.rounds where uid = u and g = 4 for update;
  if _a = 'go' then
    if found then raise exception 'Une partie de blackjack est déjà en cours'; end if;
    _bet := private.betv(p); perform private.take(u, _bet);
    _wa := private.wl(private.want(u));
    for _try in 1 .. 100 loop
      _pc := jsonb_build_array(private.dr(), private.dr());
      exit when _wa <> 'l' or private.hv(_pc) < 21;          -- « perdant » : pas de blackjack d'entrée
    end loop;
    _dc := jsonb_build_array(private.dr(), private.dr());
    if private.hv(_pc) = 21 then return private.bj_end(u, _bet, _pc, private.bj_deal(_pc, _dc, _wa, _bet, false)); end if;
    insert into private.rounds(uid, g, bet, s) values (u, 4, _bet, jsonb_build_object('p', _pc, 'd', _dc, 'wa', _wa));
    return private.ret(u, jsonb_build_object('on', true, 'p', _pc, 'd', jsonb_build_array(_dc->0), 'bet', _bet), null);
  end if;
  if not found then raise exception 'Aucune partie de blackjack en cours'; end if;
  _pc := _rd.s->'p'; _dc := _rd.s->'d'; _bet := _rd.bet; _wa := coalesce(_rd.s->>'wa', '');
  if _a = 'h' then
    _pc := private.bj_card(_pc, _wa); _v := private.hv(_pc);
    if _v > 21 then
      delete from private.rounds where uid = u and g = 4; return private.bj_end(u, _bet, _pc, _dc);
    elsif _v = 21 then
      delete from private.rounds where uid = u and g = 4; return private.bj_end(u, _bet, _pc, private.bj_deal(_pc, _dc, _wa, _bet, true));
    end if;
    update private.rounds set s = jsonb_set(s, '{p}', _pc) where uid = u and g = 4;
    return private.ret(u, jsonb_build_object('on', true, 'p', _pc, 'd', jsonb_build_array(_dc->0), 'bet', _bet), null);
  elsif _a = 'd' then
    if jsonb_array_length(_pc) <> 2 then raise exception 'Tu ne peux doubler qu’avec deux cartes'; end if;
    perform private.take(u, _bet); _bet := _bet * 2;
    _pc := private.bj_card(_pc, _wa);
    delete from private.rounds where uid = u and g = 4;
    if private.hv(_pc) > 21 then return private.bj_end(u, _bet, _pc, _dc); end if;
    return private.bj_end(u, _bet, _pc, private.bj_deal(_pc, _dc, _wa, _bet, true));
  elsif _a = 's' then
    delete from private.rounds where uid = u and g = 4;
    return private.bj_end(u, _bet, _pc, private.bj_deal(_pc, _dc, _wa, _bet, true));
  end if;
  raise exception 'Action invalide';
end $$;

-- 5 · Dés
create or replace function private.g5(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _b text := p->>'b'; _bet bigint; _x int; _y int; _win boolean; _mul numeric; _pay bigint := 0; _wa text;
begin
  if _b is null or _b not in ('u','s','o','d') then raise exception 'Pari invalide'; end if;
  _bet := private.betv(p); perform private.take(u, _bet);
  _mul := case _b when 'u' then 2.2 when 's' then 5.6 when 'o' then 2.2 else 5.4 end;
  _wa := private.wl(private.want(u));
  for _try in 1 .. 1000 loop
    _x := 1 + private.rint(6); _y := 1 + private.rint(6);
    _win := case _b when 'u' then _x + _y < 7 when 'o' then _x + _y > 7 when 's' then _x + _y = 7 else _x = _y end;
    _pay := case when _win then floor(_bet * _mul) else 0 end;
    exit when private.okw(_wa, _pay, _bet);
  end loop;
  return private.ret(u, jsonb_build_object('x', _x, 'y', _y, 'win', _win, 'mul', _mul, 'pay', _pay),
    private.settle(u, 5, _bet, _pay, _x || ' + ' || _y || ' = ' || (_x + _y)));
end $$;

-- 6 · Comète (le multiplicateur monte jusqu'à l'éclipse, tirée au départ)
create or replace function private.g6(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _a text := coalesce(p->>'a', 'go'); _rd record; _bet bigint; _x double precision; _cp numeric; _m numeric; _mf numeric; _pay bigint;
begin
  select * into _rd from private.rounds where uid = u and g = 6 for update;
  if _a = 'go' then
    if found then raise exception 'Une comète est déjà en vol'; end if;
    _bet := private.betv(p); perform private.take(u, _bet);
    _x := private.rnd(); if _x <= 0 then _x := 1e-9; end if;
    _cp := least(200, greatest(1, floor(97 / _x) / 100))::numeric;
    case private.wl(private.want(u))
      when 'l' then _cp := 1 + floor(private.rnd() * 15) / 100;                      -- éclipse presque immédiate
      when 'w' then _cp := greatest(_cp, 4 + floor(private.rnd() * 2600) / 100);     -- vol long : le joueur a le temps d'encaisser
      else null;
    end case;
    insert into private.rounds(uid, g, bet, s) values (u, 6, _bet, jsonb_build_object('cp', _cp));
    return private.ret(u, jsonb_build_object('on', true), null);
  end if;
  if not found then raise exception 'Aucune comète en vol'; end if;
  if _a not in ('poll', 'cash') then raise exception 'Action invalide'; end if;
  _cp := (_rd.s->>'cp')::numeric;
  _m := exp(0.14 * extract(epoch from clock_timestamp() - _rd.t0)::numeric);
  if _m >= _cp then
    delete from private.rounds where uid = u and g = 6;
    return private.ret(u, jsonb_build_object('on', false, 'win', false, 'cp', _cp, 'pay', 0),
                       private.settle(u, 6, _rd.bet, 0, 'Éclipse à ×' || private.nf(_cp)));
  end if;
  if _a = 'poll' then return jsonb_build_object('res', jsonb_build_object('on', true)); end if;
  _mf := floor(_m * 100) / 100; _pay := floor(_rd.bet * _mf);
  delete from private.rounds where uid = u and g = 6;
  return private.ret(u, jsonb_build_object('on', false, 'win', true, 'mf', _mf, 'cp', _cp, 'pay', _pay),
                     private.settle(u, 6, _rd.bet, _pay, 'Encaissé à ×' || private.nf(_mf) || ' · éclipse prévue à ×' || private.nf(_cp)));
end $$;

-- 7 · Astéroïdes (25 cases, 1 à 10 éclipses cachées)
create or replace function private.g7(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _a text := coalesce(p->>'a', 'go'); _rd record; _bet bigint; _nm int; _mines int[] := '{}'; _open int[]; _k int; _i int; _x int; _pay bigint; _mul numeric;
begin
  select * into _rd from private.rounds where uid = u and g = 7 for update;
  if _a = 'go' then
    if found then raise exception 'Une partie d’Astéroïdes est déjà en cours'; end if;
    if coalesce(p->>'n', '') not in ('1','3','5','10') then raise exception 'Nombre d’éclipses invalide'; end if;
    _nm := (p->>'n')::int;
    _bet := private.betv(p); perform private.take(u, _bet);
    while coalesce(array_length(_mines, 1), 0) < _nm loop
      _x := private.rint(25); if not (_x = any(_mines)) then _mines := _mines || _x; end if;
    end loop;
    insert into private.rounds(uid, g, bet, s) values (u, 7, _bet, jsonb_build_object('nm', _nm, 'mines', to_jsonb(_mines), 'open', '[]'::jsonb, 'k', 0,
                                                                                    'wa', private.wl(private.want(u))));
    return private.ret(u, jsonb_build_object('on', true, 'nm', _nm, 'k', 0), null);
  end if;
  if not found then raise exception 'Aucune partie d’Astéroïdes en cours'; end if;
  _nm := (_rd.s->>'nm')::int; _k := (_rd.s->>'k')::int;
  select array_agg(x::int) into _mines from jsonb_array_elements_text(_rd.s->'mines') x;
  select coalesce(array_agg(x::int), '{}') into _open from jsonb_array_elements_text(_rd.s->'open') x;
  if _a = 'pick' then
    if coalesce(p->>'i', '') !~ '^[0-9]{1,2}$' or (p->>'i')::int > 24 then raise exception 'Case invalide'; end if;
    _i := (p->>'i')::int;
    if _i = any(_open) then raise exception 'Case déjà ouverte'; end if;
    -- les éclipses sont cachées jusqu'à la fin : avec un résultat voulu, on les déplace
    if _rd.s->>'wa' = 'w' and _i = any(_mines) then
      select x into _x from generate_series(0, 24) x
       where x <> _i and not (x = any(_mines)) and not (x = any(_open)) order by private.rnd() limit 1;
      if found then _mines := array_replace(_mines, _i, _x); end if;
    elsif _rd.s->>'wa' = 'l' and not (_i = any(_mines)) then
      _mines[1] := _i;
    end if;
    if _i = any(_mines) then
      delete from private.rounds where uid = u and g = 7;
      return private.ret(u, jsonb_build_object('on', false, 'boom', true, 'i', _i, 'mines', to_jsonb(_mines), 'k', _k, 'pay', 0),
                         private.settle(u, 7, _rd.bet, 0, 'Éclipse après ' || _k || ' étoile' || case when _k > 1 then 's' else '' end));
    end if;
    _open := _open || _i; _k := _k + 1;
    if _k < 25 - _nm then
      update private.rounds set s = s || jsonb_build_object('open', to_jsonb(_open), 'k', _k, 'mines', to_jsonb(_mines)) where uid = u and g = 7;
      return private.ret(u, jsonb_build_object('on', true, 'boom', false, 'i', _i, 'k', _k), null);
    end if;
  elsif _a <> 'cash' then raise exception 'Action invalide';
  end if;
  if _k < 1 then raise exception 'Trouve au moins une étoile avant d’encaisser'; end if;
  _mul := private.mm(_nm, _k); _pay := floor(_rd.bet * _mul);
  delete from private.rounds where uid = u and g = 7;
  return private.ret(u, jsonb_build_object('on', false, 'boom', false, 'mines', to_jsonb(_mines), 'k', _k, 'm', _mul, 'pay', _pay),
                     private.settle(u, 7, _rd.bet, _pay, _k || ' étoile' || case when _k > 1 then 's' else '' end || ' · ×' || private.nf(_mul)));
end $$;

-- 8 · Pluie stellaire (plinko, 10 rangées)
create or replace function private.g8(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _r text := p->>'r'; _bet bigint; _path int[]; _k int; _b int; _t numeric[]; _mul numeric; _pay bigint; _wa text;
begin
  if _r is null or _r not in ('f','m','h') then raise exception 'Niveau de risque invalide'; end if;
  _bet := private.betv(p); perform private.take(u, _bet);
  _t := case _r when 'f' then array[7,2.5,1.4,1.1,1,0.4] when 'm' then array[24,6,2,1.4,0.5,0.3] else array[66,10,2.7,0.9,0.3,0.2] end;
  _wa := private.wl(private.want(u));
  for _try in 1 .. 1000 loop
    _path := '{}'; _k := 0;
    for i in 1 .. 10 loop _b := private.rint(2); _path := _path || _b; _k := _k + _b; end loop;
    _mul := _t[least(_k, 10 - _k) + 1]; _pay := floor(_bet * _mul);
    exit when private.okw(_wa, _pay, _bet);
  end loop;
  return private.ret(u, jsonb_build_object('path', to_jsonb(_path), 'k', _k, 'mul', _mul, 'pay', _pay),
    private.settle(u, 8, _bet, _pay, '×' || private.nf(_mul) || ' · risque ' || case _r when 'f' then 'faible' when 'm' then 'moyen' else 'élevé' end));
end $$;

-- 9 · Constellation (keno : 5 étoiles tirées sur 20)
create or replace function private.g9(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _bet bigint; _pk int[]; _np int; _dr int[]; _x int; _h int; _mul numeric; _pay bigint; _wa text;
        _kt jsonb := '{"1":{"1":3.7},"2":{"1":1.1,"2":9.5},"3":{"2":3.8,"3":50},"4":{"2":1.6,"3":12,"4":200},"5":{"2":0.9,"3":5.4,"4":50,"5":1000}}';
begin
  if jsonb_typeof(p->'k') <> 'array' or exists (select 1 from jsonb_array_elements_text(p->'k') x where x !~ '^[0-9]{1,2}$' or x::int not between 1 and 20) then
    raise exception 'Choisis de 1 à 5 étoiles';
  end if;
  select array_agg(distinct x::int) into _pk from jsonb_array_elements_text(p->'k') x;
  _np := coalesce(array_length(_pk, 1), 0);
  if _np < 1 or _np > 5 or _np <> jsonb_array_length(p->'k') then raise exception 'Choisis de 1 à 5 étoiles différentes'; end if;
  _bet := private.betv(p); perform private.take(u, _bet);
  _wa := private.wl(private.want(u));
  for _try in 1 .. 1000 loop
    _dr := '{}';
    while coalesce(array_length(_dr, 1), 0) < 5 loop
      _x := 1 + private.rint(20); if not (_x = any(_dr)) then _dr := _dr || _x; end if;
    end loop;
    select count(*) into _h from unnest(_dr) d where d = any(_pk);
    _mul := coalesce((_kt->(_np::text)->>(_h::text))::numeric, 0); _pay := floor(_bet * _mul);
    exit when private.okw(_wa, _pay, _bet);
  end loop;
  return private.ret(u, jsonb_build_object('draw', to_jsonb(_dr), 'h', _h, 'mul', _mul, 'pay', _pay),
    private.settle(u, 9, _bet, _pay, _h || ' étoile' || case when _h > 1 then 's' else '' end || ' trouvée' || case when _h > 1 then 's' else '' end
                   || ' sur ' || _np || case when _mul > 0 then ' · ×' || private.nf(_mul) else '' end));
end $$;

-- 10 · Supernova (plus haut / plus bas)
create or replace function private.g10(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _a text := coalesce(p->>'a', 'go'); _rd record; _bet bigint; _c jsonb; _nc jsonb; _v int; _nv int; _mu numeric; _m numeric; _k int; _ok boolean; _pay bigint;
begin
  select * into _rd from private.rounds where uid = u and g = 10 for update;
  if _a = 'go' then
    if found then raise exception 'Une partie de Supernova est déjà en cours'; end if;
    _bet := private.betv(p); perform private.take(u, _bet);
    _c := private.dr(); _v := (_c->>'v')::int + 1;
    insert into private.rounds(uid, g, bet, s) values (u, 10, _bet, jsonb_build_object('c', _c, 'm', 1, 'k', 0, 'wa', private.wl(private.want(u))));
    return private.ret(u, jsonb_build_object('on', true, 'c', _c, 'm', 1, 'k', 0, 'mu', private.hmul(_v, 'u'), 'md', private.hmul(_v, 'd')), null);
  end if;
  if not found then raise exception 'Aucune partie de Supernova en cours'; end if;
  _c := _rd.s->'c'; _m := (_rd.s->>'m')::numeric; _k := (_rd.s->>'k')::int; _v := (_c->>'v')::int + 1;
  if _a = 's' then
    _nc := private.dr(); _nv := (_nc->>'v')::int + 1;
    update private.rounds set s = s || jsonb_build_object('c', _nc) where uid = u and g = 10;
    return private.ret(u, jsonb_build_object('on', true, 'skip', true, 'c', _nc, 'm', _m, 'k', _k, 'mu', private.hmul(_nv, 'u'), 'md', private.hmul(_nv, 'd')), null);
  elsif _a in ('u', 'd') then
    _mu := private.hmul(_v, _a);
    if _mu < 1.01 then raise exception 'Ce choix ne rapporte rien, choisis l’autre ou passe la carte'; end if;
    for _try in 1 .. 100 loop
      _nc := private.dr(); _nv := (_nc->>'v')::int + 1;
      _ok := (_a = 'u' and _nv >= _v) or (_a = 'd' and _nv <= _v);
      exit when coalesce(_rd.s->>'wa', '') = '' or (_rd.s->>'wa' = 'w') = _ok;
    end loop;
    if not _ok then
      delete from private.rounds where uid = u and g = 10;
      return private.ret(u, jsonb_build_object('on', false, 'ok', false, 'c', _nc, 'pay', 0),
                         private.settle(u, 10, _rd.bet, 0, 'Supernova après ' || _k || ' bonne' || case when _k > 1 then 's' else '' end || ' prédiction' || case when _k > 1 then 's' else '' end));
    end if;
    _k := _k + 1; _m := least(10000, floor(_m * _mu * 100) / 100);
    update private.rounds set s = s || jsonb_build_object('c', _nc, 'm', _m, 'k', _k) where uid = u and g = 10;
    return private.ret(u, jsonb_build_object('on', true, 'ok', true, 'c', _nc, 'm', _m, 'k', _k, 'mu', private.hmul(_nv, 'u'), 'md', private.hmul(_nv, 'd')), null);
  elsif _a = 'cash' then
    if _k < 1 then raise exception 'Fais au moins une bonne prédiction avant d’encaisser'; end if;
    _pay := floor(_rd.bet * _m);
    delete from private.rounds where uid = u and g = 10;
    return private.ret(u, jsonb_build_object('on', false, 'cash', true, 'm', _m, 'k', _k, 'pay', _pay),
                       private.settle(u, 10, _rd.bet, _pay, _k || ' bonne' || case when _k > 1 then 's' else '' end || ' prédiction' || case when _k > 1 then 's' else '' end || ' · ×' || private.nf(_m)));
  end if;
  raise exception 'Action invalide';
end $$;

-- 11 · Baccarat (vraies règles de la troisième carte)
create or replace function private.g11(u bigint, p jsonb) returns jsonb language plpgsql as $$
declare _k text := p->>'k'; _bet bigint; _pc jsonb; _bc jsonb; _p3 jsonb; _a int; _b int; _t int; _v3 int; _w text; _pay bigint; _wa text;
begin
  if _k is null or _k not in ('P','B','T') then raise exception 'Pari invalide'; end if;
  _bet := private.betv(p); perform private.take(u, _bet);
  _wa := private.wl(private.want(u));
  for _try in 1 .. 1000 loop
    _p3 := null;
    _pc := jsonb_build_array(private.dr(), private.dr()); _bc := jsonb_build_array(private.dr(), private.dr());
    _a := private.btot(_pc); _t := private.btot(_bc);
    if _a < 8 and _t < 8 then
      if _a <= 5 then _p3 := private.dr(); _pc := _pc || jsonb_build_array(_p3); end if;
      _v3 := case when _p3 is null then -1 else private.bv((_p3->>'v')::int) end;
      if (_p3 is null and _t <= 5) or (_p3 is not null and (_t <= 2 or (_t = 3 and _v3 <> 8) or (_t = 4 and _v3 between 2 and 7)
          or (_t = 5 and _v3 between 4 and 7) or (_t = 6 and _v3 between 6 and 7))) then
        _bc := _bc || jsonb_build_array(private.dr());
      end if;
    end if;
    _a := private.btot(_pc); _b := private.btot(_bc);
    _w := case when _a > _b then 'P' when _b > _a then 'B' else 'T' end;
    _pay := case when _k = 'T' then case when _w = 'T' then _bet * 9 else 0 end
                 when _w = 'T' then _bet
                 when _w = _k then floor(_bet * case _k when 'P' then 2 else 1.95 end)
                 else 0 end;
    exit when private.okw(_wa, _pay, _bet);
  end loop;
  return private.ret(u, jsonb_build_object('p', _pc, 'b', _bc, 'w', _w, 'pay', _pay),
    private.settle(u, 11, _bet, _pay, case _w when 'T' then 'Égalité à ' || _a when 'P' then 'Joueur gagne ' || _a || ' à ' || _b else 'Banquier gagne ' || _b || ' à ' || _a end));
end $$;

-- parties laissées en plan (page fermée) : réglées à la reconnexion
create or replace function private.close_rounds(u bigint) returns void language plpgsql as $$
declare _rd record;
begin
  for _rd in select * from private.rounds where uid = u loop
    if _rd.g = 4 then perform private.g4(u, '{"a":"s"}');
    elsif _rd.g = 6 then perform private.g6(u, '{"a":"cash"}');
    elsif (_rd.s->>'k')::int > 0 then perform case _rd.g when 7 then private.g7(u, '{"a":"cash"}') else private.g10(u, '{"a":"cash"}') end;
    else
      delete from private.rounds where uid = u and g = _rd.g;
      update private.profiles set bal = bal + _rd.bet where id = u;   -- aucun coup joué : mise rendue
    end if;
  end loop;
end $$;

-- ================================================================ API PUBLIQUE
-- Chaque fonction reçoit un seul objet JSON "p". Le site les appelle via
-- https://<projet>.supabase.co/rest/v1/rpc/<nom>.

create or replace function public.signup(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _n text := btrim(coalesce(p->>'u', '')); _pw text := coalesce(p->>'pw', ''); _b date; _u bigint;
begin
  if _n !~ '^[A-Za-z0-9_.À-ÖØ-öø-ÿ-]{3,16}$' then return jsonb_build_object('err', 'Nom d’utilisateur : 3 à 16 caractères (lettres, chiffres, _ . -)'); end if;
  if length(_pw) < 6 or length(_pw) > 72 then return jsonb_build_object('err', 'Mot de passe : 6 caractères minimum'); end if;
  begin _b := (p->>'birth')::date; exception when others then _b := null; end;
  if _b is null or _b < date '1900-01-01' then return jsonb_build_object('err', 'Indique ta date de naissance'); end if;
  if _b > (current_date - interval '18 years')::date then
    return jsonb_build_object('err', 'Éclipse est réservé aux personnes majeures (18 ans et plus)');
  end if;
  if coalesce(p->>'terms', 'false') <> 'true' then return jsonb_build_object('err', 'Accepte les conditions d’utilisation pour créer ton compte'); end if;
  if exists (select 1 from private.profiles where uname = lower(_n)) then return jsonb_build_object('err', 'Ce nom d’utilisateur est déjà pris'); end if;
  insert into private.profiles(username, uname, pw, birth, tr)
    values (_n, lower(_n), crypt(_pw, gen_salt('bf', 10)), _b, private.rint(36)) returning id into _u;
  return jsonb_build_object('tok', private.new_session(_u), 'me', private.snap(_u));
end $$;

-- erreurs renvoyées (et non levées) pour que le compteur d'essais ratés soit bien enregistré
create or replace function public.login(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _pr record; _bad text := 'Nom d’utilisateur ou mot de passe incorrect';
begin
  select * into _pr from private.profiles where uname = lower(btrim(coalesce(p->>'u', ''))) for update;
  if not found then return jsonb_build_object('err', _bad); end if;
  if _pr.lock_until > now() then return jsonb_build_object('err', 'Trop d’essais ratés : réessaie dans quelques minutes'); end if;
  if _pr.pw <> crypt(coalesce(p->>'pw', ''), _pr.pw) then
    update private.profiles set lock_until = case when fails + 1 >= 5 then now() + interval '5 minutes' end,
           fails = case when fails + 1 >= 5 then 0 else fails + 1 end
     where id = _pr.id;
    return jsonb_build_object('err', _bad);
  end if;
  if _pr.banned then return jsonb_build_object('err', 'Ce compte a été suspendu par l’admin'); end if;
  update private.profiles set fails = 0, lock_until = null, seen = now() where id = _pr.id;
  return jsonb_build_object('tok', private.new_session(_pr.id), 'me', private.snap(_pr.id));
end $$;

create or replace function public.logout(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
begin
  if coalesce(p->>'tok', '') ~ '^[0-9a-f]{64}$' then
    delete from private.sessions where tok = digest(decode(p->>'tok', 'hex'), 'sha256');
  end if;
  return '{}';
end $$;

create or replace function public.me(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok');
begin
  perform 1 from private.profiles where id = _u for update;
  perform private.close_rounds(_u);
  update private.profiles set seen = now() where id = _u;
  return jsonb_build_object('me', private.snap(_u));
end $$;

create or replace function public.play(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _g int;
begin
  if coalesce(p->>'g', '') !~ '^[0-9]{1,2}$' then raise exception 'Jeu inconnu'; end if;
  _g := (p->>'g')::int;
  perform 1 from private.profiles where id = _u for update;   -- une action à la fois par joueur
  return case _g
    when 1 then private.g1(_u, p)  when 2 then private.g2(_u, p)  when 3 then private.g3(_u, p)
    when 4 then private.g4(_u, p)  when 5 then private.g5(_u, p)  when 6 then private.g6(_u, p)
    when 7 then private.g7(_u, p)  when 8 then private.g8(_u, p)  when 9 then private.g9(_u, p)
    when 10 then private.g10(_u, p) when 11 then private.g11(_u, p)
    else jsonb_build_object('err', 'Jeu inconnu') end;
end $$;

create or replace function public.bonus(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _pr record; _s int; _g int;
begin
  select * into _pr from private.profiles where id = _u for update;
  perform private.excl(_u);
  if _pr.last_bonus = private.today() then return jsonb_build_object('err', 'Bonus déjà pris aujourd’hui, reviens demain !'); end if;
  _s := case when _pr.last_bonus = private.today() - 1 then least(_pr.streak + 1, 7) else 1 end;
  _g := 1000 + (_s - 1) * 500;
  _g := floor(_g * coalesce((select ev_bonus from private.cfg where id = 1 and ev_until > now()), 1));   -- événement « bonus ×2 »
  update private.profiles set streak = _s, last_bonus = private.today(), bal = bal + _g, peak = greatest(peak, bal + _g) where id = _u;
  return private.ret(_u, jsonb_build_object('g', _g, 'streak', _s), private.achk(_u));
end $$;

create or replace function public.rescue(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _pr record;
begin
  select * into _pr from private.profiles where id = _u for update;
  perform private.excl(_u);
  if _pr.bal >= 1 then return jsonb_build_object('err', 'Il te reste des jetons'); end if;
  if exists (select 1 from private.rounds where uid = _u) then return jsonb_build_object('err', 'Termine ta partie en cours'); end if;
  if _pr.last_rescue = private.today() then return jsonb_build_object('err', 'Une seule nouvelle banque par jour, reviens demain !'); end if;
  update private.profiles set bal = 5000, last_rescue = private.today() where id = _u;
  return private.ret(_u, jsonb_build_object('g', 5000), null);
end $$;

-- boutique : équiper un skin possédé, ou acheter avec des jetons (les skins en euros passent par Stripe)
create or replace function public.shop(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _id text := coalesce(p->>'id', ''); _pr record; _it record;
begin
  select * into _it from private.items where id = _id;
  if not found then return jsonb_build_object('err', 'Article inconnu'); end if;
  select * into _pr from private.profiles where id = _u for update;
  if _it.k <> 'xp' and (_pr.own ? _id or _it.chips = 0) then
    update private.profiles set eq = eq || jsonb_build_object(_it.k, _id),
           av = case when _it.k = 'av' then _it.icon else av end where id = _u;
    return private.ret(_u, jsonb_build_object('equip', true), null);
  end if;
  if not _it.on_sale then return jsonb_build_object('err', 'Cet article n’est plus en vente'); end if;
  if _it.chips is null then return jsonb_build_object('err', 'Cet article s’achète en euros'); end if;
  perform private.excl(_u);
  if _pr.bal < _it.chips then return jsonb_build_object('err', 'Il te manque ◈ ' || (_it.chips - _pr.bal)); end if;
  if _it.k = 'xp' then
    update private.profiles set bal = bal - _it.chips, xb = xb + _it.n where id = _u;
  else
    update private.profiles set bal = bal - _it.chips, own = own || jsonb_build_object(_id, 1), eq = eq || jsonb_build_object(_it.k, _id),
           av = case when _it.k = 'av' then _it.icon else av end where id = _u;
  end if;
  return private.ret(_u, jsonb_build_object('bought', true), null);
end $$;

-- pub récompensée : +2 000 jetons, 5 fois par jour, une toutes les 45 secondes au plus
create or replace function public.adreward(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _pr record; _n int; _g int := 2000;
begin
  select * into _pr from private.profiles where id = _u for update;
  perform private.excl(_u);
  _n := case when _pr.ad_day = private.today() then _pr.ad_n else 0 end;
  if _n >= 5 then return jsonb_build_object('err', 'Tu as vu toutes les pubs du jour (5), reviens demain !'); end if;
  if _pr.ad_last > now() - interval '45 seconds' then return jsonb_build_object('err', 'Attends quelques secondes avant la prochaine pub'); end if;
  update private.profiles set bal = bal + _g, peak = greatest(peak, bal + _g), ad_day = private.today(), ad_n = _n + 1, ad_last = now() where id = _u;
  return private.ret(_u, jsonb_build_object('g', _g, 'left', 4 - _n), null);
end $$;

create or replace function public.chpw(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _pr record; _np text := coalesce(p->>'pw', '');
begin
  select * into _pr from private.profiles where id = _u for update;
  if _pr.pw <> crypt(coalesce(p->>'old', ''), _pr.pw) then return jsonb_build_object('err', 'Mot de passe actuel incorrect'); end if;
  if length(_np) < 6 or length(_np) > 72 then return jsonb_build_object('err', 'Nouveau mot de passe : 6 caractères minimum'); end if;
  update private.profiles set pw = crypt(_np, gen_salt('bf', 10)) where id = _u;
  delete from private.sessions where uid = _u and tok <> digest(decode(p->>'tok', 'hex'), 'sha256');
  return '{"ok":true}';
end $$;

-- bandeau des gains : les 15 dernières vraies victoires
create or replace function public.feed(p jsonb) returns jsonb language sql security definer stable
set search_path = private, extensions, public as $$
  select jsonb_build_object('cs', private.cstate(), 'rows', coalesce((select jsonb_agg(x order by t desc) from (
    select h.t, jsonb_build_object('n', pr.username, 'a', pr.av, 'g', h.g, 'b', h.b, 'p', h.p, 't', (extract(epoch from h.t) * 1000)::bigint) x
      from private.history h join private.profiles pr on pr.id = h.uid
     where h.r = 'w' and not pr.banned
     order by h.t desc limit 15) q), '[]'))
$$;

create or replace function public.board(p jsonb) returns jsonb language plpgsql security definer stable
set search_path = private, extensions, public as $$
declare _k text := coalesce(p->>'k', 'f'); _me text := '';
begin
  begin
    select username into _me from private.profiles where id = private.auth(p->>'tok');
  exception when others then _me := '';
  end;
  return jsonb_build_object('rows', coalesce((select jsonb_agg(x order by s desc) from (
    select jsonb_build_object('n', username, 'a', av, 'xp', xp, 'g', coalesce((st->>'n')::bigint, 0), 's', v, 'me', username = _me) x, v s
      from (select *, case _k when 'x' then xp when 'n' then coalesce((st->>'y')::bigint, 0) - coalesce((st->>'b')::bigint, 0) else bal end v
              from private.profiles where not banned) z
     order by v desc limit 50) q), '[]'));
end $$;

create or replace function public.myhist(p jsonb) returns jsonb language plpgsql security definer stable
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _since timestamptz := private.today()::timestamp at time zone 'Europe/Paris';
begin
  return jsonb_build_object(
    'rows', coalesce((select jsonb_agg(x order by t desc) from (
        select h.t, jsonb_build_object('g', h.g, 'b', h.b, 'p', h.p, 'r', h.r, 't', (extract(epoch from h.t) * 1000)::bigint) x
          from private.history h where h.uid = _u order by h.t desc limit 10) q), '[]'),
    'n', (select count(*) from private.history h where h.uid = _u and h.t >= _since),
    'net', (select coalesce(sum(h.p - h.b), 0) from private.history h where h.uid = _u and h.t >= _since));
end $$;

-- ---------------------------------------------------------------- admin
create or replace function public.admin(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _op text := coalesce(p->>'op', ''); _tg text := coalesce(p->>'tg', '*');
        _cmd text := lower(coalesce(p->>'cmd', '')); _n numeric; _ids bigint[]; _cnt int; _msg text;
        _fu text := coalesce(p->>'u', '*'); _fg text := coalesce(p->>'g', '*'); _fr text := coalesce(p->>'r', '*');
        _lim int := least(greatest(coalesce((p->>'lim')::int, 80), 1), 5000);
begin
  if not (select is_admin from private.profiles where id = _u) then raise exception 'Accès réservé aux administrateurs'; end if;

  if _op = 'users' then
    return jsonb_build_object('rows', coalesce((select jsonb_agg(jsonb_build_object(
        'k', id, 'n', username, 'av', av, 'bal', bal, 'xp', xp, 'st', st, 'ban', banned, 'adm', is_admin,
        'fc', fc, 'nx', nx, 'luck', luck, 'tr', tr,
        'seen', (extract(epoch from seen) * 1000)::bigint, 'c', (extract(epoch from created) * 1000)::bigint) order by seen desc)
      from private.profiles), '[]'));
  end if;

  if _op in ('hist', 'hdel') then
    if _fu <> '*' and _fu !~ '^[0-9]+$' then _fu := '0'; end if;
    if _fg <> '*' and _fg !~ '^[0-9]+$' then _fg := '0'; end if;
    if _op = 'hdel' then
      delete from private.history h where (_fu = '*' or h.uid = _fu::bigint) and (_fg = '*' or h.g = _fg::int) and (_fr = '*' or h.r = _fr);
      get diagnostics _cnt = row_count;
      insert into private.admin_log(admin, cmd, tg, n) values (_u, 'hdel', _fu || '/' || _fg || '/' || _fr, _cnt);
      return jsonb_build_object('msg', '✓ ' || _cnt || ' parties supprimées');
    end if;
    return (select jsonb_build_object(
        'tot', (select jsonb_build_object('n', count(*), 'w', count(*) filter (where r = 'w'), 'l', count(*) filter (where r = 'l'),
                                          'p', count(*) filter (where r = 'p'), 'b', coalesce(sum(b), 0), 'y', coalesce(sum(h.p), 0))
                  from private.history h where (_fu = '*' or h.uid = _fu::bigint) and (_fg = '*' or h.g = _fg::int) and (_fr = '*' or h.r = _fr)),
        'rows', coalesce((select jsonb_agg(x order by t desc) from (
            select h.t, jsonb_build_object('u', h.uid, 'n', pr.username, 'a', pr.av, 'g', h.g, 'b', h.b, 'p', h.p, 'r', h.r, 'd', h.d,
                                           't', (extract(epoch from h.t) * 1000)::bigint) x
              from private.history h join private.profiles pr on pr.id = h.uid
             where (_fu = '*' or h.uid = _fu::bigint) and (_fg = '*' or h.g = _fg::int) and (_fr = '*' or h.r = _fr)
             order by h.t desc limit _lim) q), '[]')));
  end if;

  -- réglages globaux : mode (hasard / tout gagnant / tout perdant), chance de tous, gains du jeu Éclipse
  if _op = 'cfg' then
    if p ? 'mode' then
      if p->>'mode' not in ('', 'w', 'l') then raise exception 'Mode inconnu'; end if;
      update private.cfg set mode = p->>'mode' where id = 1;
    end if;
    if p ? 'luck' then
      begin _n := (p->>'luck')::numeric; exception when others then raise exception 'Chance invalide'; end;
      update private.cfg set luck = greatest(-100, least(100, round(_n)))::int where id = 1;
    end if;
    if p ? 'pf' then
      begin _n := (p->>'pf')::numeric; exception when others then raise exception 'Réglage invalide'; end;
      update private.cfg set pf = greatest(0.5, least(1.2, round(_n, 2))) where id = 1;
    end if;
    if p ? 'mode' or p ? 'luck' or p ? 'pf' then
      insert into private.admin_log(admin, cmd, tg, n) values (_u, 'cfg', left((p - 'tok' - 'op')::text, 200), null);
    end if;
    return jsonb_build_object('cs', private.cstate());
  end if;

  -- événements annoncés aux joueurs : chance, XP, bonus du jour, pendant une durée donnée
  if _op = 'event' then
    if coalesce(p->>'stop', '') = 'true' then
      update private.cfg set ev_until = null where id = 1;
      insert into private.admin_log(admin, cmd, tg, n) values (_u, 'event-stop', null, null);
      return jsonb_build_object('msg', '✓ Événement arrêté', 'cs', private.cstate());
    end if;
    declare _nm text := btrim(coalesce(p->>'name', '')); _ms text := btrim(coalesce(p->>'msg', ''));
            _lk int; _xp numeric; _bo numeric; _mi int;
    begin
      if length(_nm) < 2 or length(_nm) > 40 then raise exception 'Nom de l’événement : 2 à 40 caractères'; end if;
      if length(_ms) > 140 then raise exception 'Message : 140 caractères au maximum'; end if;
      begin
        _lk := round(coalesce((p->>'luck')::numeric, 0)); _xp := coalesce((p->>'xp')::numeric, 1);
        _bo := coalesce((p->>'bonus')::numeric, 1); _mi := round(coalesce((p->>'min')::numeric, 60));
      exception when others then raise exception 'Réglages de l’événement invalides'; end;
      if _lk not between -100 and 100 or _xp not between 1 and 3 or _bo not between 1 and 5 or _mi not between 5 and 10080 then
        raise exception 'Réglages hors limites (chance -100 à +100, XP ×1 à ×3, bonus ×1 à ×5, durée 5 min à 7 jours)';
      end if;
      update private.cfg set ev_name = _nm, ev_msg = nullif(_ms, ''), ev_luck = _lk, ev_xp = _xp, ev_bonus = _bo,
             ev_until = now() + make_interval(mins => _mi) where id = 1;
      insert into private.admin_log(admin, cmd, tg, n) values (_u, 'event', _nm, _mi);
    end;
    return jsonb_build_object('msg', '✓ Événement lancé', 'cs', private.cstate());
  end if;

  if _op = 'buys' then
    return jsonb_build_object(
      'tot', (select jsonb_build_object(
          'n',    count(*) filter (where status = 'paid'),
          'c',    coalesce(sum(cents) filter (where status = 'paid'), 0),
          'n30',  count(*) filter (where status = 'paid' and paid > now() - interval '30 days'),
          'c30',  coalesce(sum(cents) filter (where status = 'paid' and paid > now() - interval '30 days'), 0),
          'nr',   count(*) filter (where status in ('refunded', 'disputed')),
          'cr',   coalesce(sum(cents) filter (where status in ('refunded', 'disputed')), 0),
          'buyers', count(distinct uid) filter (where status = 'paid'))
        from private.purchases),
      'rows', coalesce((select jsonb_agg(x order by id desc) from (
          select pu.id, jsonb_build_object('id', pu.id, 'u', pu.uid, 'n', pu.uname, 'pk', pu.pack, 'it', coalesce(it.icon || ' ' || it.name, pu.pack),
                                           'c', pu.cents, 's', pu.status, 't', (extract(epoch from coalesce(pu.paid, pu.created)) * 1000)::bigint) x
            from private.purchases pu left join private.items it on it.id = pu.pack
           where pu.status <> 'new' order by pu.id desc limit _lim) q), '[]'));
  end if;

  if _op <> 'act' then raise exception 'Opération inconnue'; end if;
  begin _n := greatest(coalesce((p->>'n')::numeric, 0), 0); exception when others then _n := 0; end;
  if _tg = '*' then
    select array_agg(id) into _ids from private.profiles;
  elsif _tg ~ '^[0-9]+$' and exists (select 1 from private.profiles where id = _tg::bigint) then
    _ids := array[_tg::bigint];
  else
    raise exception 'Compte introuvable';
  end if;
  _ids := coalesce(_ids, '{}');
  _cnt := array_length(_ids, 1);
  _msg := '✓ Fait';

  if _cmd = 'add' then update private.profiles set bal = least(bal + floor(_n)::bigint, 1000000000000) where id = any(_ids);
  elsif _cmd = 'sub' then update private.profiles set bal = greatest(bal - floor(_n)::bigint, 0) where id = any(_ids);
  elsif _cmd = 'set' then update private.profiles set bal = least(floor(_n)::bigint, 1000000000000) where id = any(_ids);
  elsif _cmd = 'xp' then update private.profiles set xp = xp + floor(_n)::bigint where id = any(_ids);
  elsif _cmd = 'vip' then
    update private.profiles set xp = greatest(xp, case when xp < 1500 then 1500 when xp < 8000 then 8000 when xp < 40000 then 40000
                                                       when xp < 150000 then 150000 else 600000 end) where id = any(_ids);
  elsif _cmd = 'next' then
    if coalesce(p->>'a', '') not in ('w', 'l', 'e', 'm') then raise exception 'Choisis : w gagnant, l perdant, e éclipse, m boost'; end if;
    update private.profiles set nx = p->>'a' where id = any(_ids);
    _msg := '✓ Prochaine partie : ' || case p->>'a' when 'w' then 'gagnante' when 'l' then 'perdante' when 'e' then 'éclipse' else 'boost ✦' end;
  elsif _cmd = 'force' then
    if coalesce(p->>'a', '') not in ('w', 'l') then raise exception 'Choisis : w toujours gagner, l toujours perdre'; end if;
    update private.profiles set fc = p->>'a', nx = null where id = any(_ids);
    _msg := case when p->>'a' = 'w' then '✓ Toujours gagnant' else '✓ Toujours perdant' end;
  elsif _cmd = 'auto' then
    update private.profiles set fc = null, nx = null, luck = 0 where id = any(_ids); _msg := '✓ Hasard normal';
  elsif _cmd = 'luck' then
    begin _n := (p->>'n')::numeric; exception when others then raise exception 'Chance invalide (-100 à +100)'; end;
    update private.profiles set luck = greatest(-100, least(100, round(_n)))::int where id = any(_ids);
    _msg := '✓ Chance ' || case when _n > 0 then '+' else '' end || greatest(-100, least(100, round(_n))) || ' %';
  elsif _cmd = 'trio' then
    update private.profiles set tr = case when _n between 1 and 36 then floor(_n)::int - 1 else private.rint(36) end where id = any(_ids);
    _msg := '✓ Éclipse déplacée';
  elsif _cmd = 'bonus' then update private.profiles set last_bonus = null, last_rescue = null, ad_n = 0 where id = any(_ids); _msg := '✓ Bonus du jour rechargé';
  elsif _cmd = 'clear' then delete from private.history where uid = any(_ids); update private.profiles set eh = '[]' where id = any(_ids); _msg := '✓ Historique vidé';
  elsif _cmd = 'reset' then
    delete from private.rounds where uid = any(_ids);
    update private.profiles set bal = 10000, xp = 0, streak = 0, last_bonus = null, last_rescue = null, xb = 0, eh = '[]', ach = '{}', peak = 10000,
           fc = null, nx = null, luck = 0,
           st = '{"n":0,"w":0,"l":0,"p":0,"b":0,"y":0,"best":0,"bm":0,"ws":0,"mws":0,"g":{}}' where id = any(_ids);
    _msg := '✓ Réinitialisé';
  elsif _cmd in ('ban', 'unban') then
    update private.profiles set banned = (_cmd = 'ban') where id = any(_ids) and id <> _u;
    if _cmd = 'ban' then delete from private.sessions where uid = any(_ids) and uid <> _u; end if;
    _msg := case when _cmd = 'ban' then '✓ Suspendu (sauf ton propre compte)' else '✓ Réactivé' end;
  elsif _cmd = 'pw' then
    if _tg = '*' then raise exception 'Choisis un seul compte'; end if;
    if length(coalesce(p->>'pw', '')) < 6 then raise exception 'Mot de passe : 6 caractères minimum'; end if;
    update private.profiles set pw = crypt(p->>'pw', gen_salt('bf', 10)), fails = 0, lock_until = null where id = _ids[1];
    delete from private.sessions where uid = _ids[1] and uid <> _u;
    _msg := '✓ Nouveau mot de passe enregistré';
  elsif _cmd = 'del' then
    if _tg = '*' then raise exception 'Choisis un seul compte'; end if;
    if _ids[1] = _u then raise exception 'Tu ne peux pas supprimer ton propre compte'; end if;
    delete from private.profiles where id = _ids[1];
    _msg := '✓ Compte supprimé';
  else
    raise exception 'Commande inconnue, tape help';
  end if;
  insert into private.admin_log(admin, cmd, tg, n) values (_u, _cmd, _tg, _n);
  return jsonb_build_object('msg', _msg || ' · ' || case when _tg = '*' then 'tous les comptes (' || coalesce(_cnt, 0) || ')' else '1 compte' end);
end $$;

-- ================================================================ ACHATS DE SKINS (euros)
-- Seuls des skins (purement cosmétiques) s'achètent en euros : aucun jeton n'est vendu.
-- Le paiement passe par Stripe (dossier supabase/functions). Les fonctions private.checkout_*
-- et private.pay_* ne sont appelables que par ces fonctions serveur, jamais depuis le site.

-- plafonds possibles sur 30 jours glissants, en centimes (300 € au maximum)
create or replace function private.lims() returns int[] language sql immutable
as $$ select array[1000, 2000, 5000, 10000, 20000, 30000] $$;

create or replace function private.eur(c bigint) returns text language sql immutable
as $$ select case when c % 100 = 0 then (c / 100)::text else replace(to_char(c / 100.0, 'FM999999990.00'), '.', ',') end || ' €' $$;

-- une hausse de plafond ne s'applique qu'après 7 jours
create or replace function private.lim_apply(u bigint) returns void language sql as $$
  update private.profiles set lim = lim_next, lim_next = null, lim_at = null
   where id = u and lim_next is not null and lim_at <= now()
$$;

-- dépensé sur 30 jours, paiements en cours compris
create or replace function private.spent(u bigint) returns bigint language sql stable as $$
  select coalesce(sum(cents), 0)::bigint from private.purchases
   where uid = u and ((status = 'paid' and paid > now() - interval '30 days')
                   or (status in ('new', 'open') and created > now() - interval '40 minutes'))
$$;

create or replace function private.wallet_of(u bigint) returns jsonb language plpgsql as $$
declare _pr record; _s bigint;
begin
  perform private.lim_apply(u);
  select * into _pr from private.profiles where id = u;
  _s := private.spent(u);
  return jsonb_build_object(
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'k', k, 'n', name, 'i', icon, 'ch', chips, 'c', cents, 'xn', n)
                                        order by k, ord), '[]')
                from private.items where on_sale or _pr.own ? id),
    'lim', _pr.lim, 'next', _pr.lim_next, 'at', (extract(epoch from _pr.lim_at) * 1000)::bigint,
    'spent', _s, 'left', greatest(_pr.lim - _s, 0), 'lims', to_jsonb(private.lims()),
    'ex', case when _pr.excl_until > now() then (extract(epoch from _pr.excl_until) * 1000)::bigint end,
    'rows', coalesce((select jsonb_agg(x order by id desc) from (
        select pu.id, jsonb_build_object('id', pu.id, 'n', coalesce(it.icon || ' ' || it.name, pu.pack), 'it', pu.pack, 'c', pu.cents, 's', pu.status,
                                         't', (extract(epoch from coalesce(pu.paid, pu.created)) * 1000)::bigint) x
          from private.purchases pu left join private.items it on it.id = pu.pack
         where pu.uid = u and pu.status <> 'new' order by pu.id desc limit 30) q), '[]'));
end $$;

-- appelée par la fonction Stripe « checkout » avant d'ouvrir la page de paiement
drop function if exists private.checkout_prepare(text, text, boolean);
create or replace function private.checkout_prepare(_tok text, _item text, _consent boolean) returns jsonb language plpgsql as $$
declare _u bigint := private.auth(_tok); _pr record; _it record; _s bigint; _id bigint;
begin
  perform private.lim_apply(_u);
  select * into _pr from private.profiles where id = _u for update;
  perform private.excl(_u);
  if not coalesce(_consent, false) then raise exception 'Coche la case de livraison immédiate pour continuer'; end if;
  select * into _it from private.items where id = _item and on_sale and cents is not null;
  if not found then raise exception 'Cet article ne s’achète pas en euros'; end if;
  if _pr.own ? _it.id then raise exception 'Tu possèdes déjà ce skin'; end if;
  if exists (select 1 from private.purchases where uid = _u and pack = _it.id and status in ('new', 'open') and created > now() - interval '40 minutes') then
    raise exception 'Un paiement pour ce skin est déjà en cours : termine-le ou attends quelques minutes';
  end if;
  if (select count(*) from private.purchases where uid = _u and status in ('new', 'open') and created > now() - interval '40 minutes') >= 3 then
    raise exception 'Trop de paiements en cours : termine-les ou attends quelques minutes';
  end if;
  _s := private.spent(_u);
  if _s + _it.cents > _pr.lim then
    raise exception 'Cet achat dépasserait ta limite de % sur 30 jours (il te reste %)', private.eur(_pr.lim), private.eur(greatest(_pr.lim - _s, 0));
  end if;
  insert into private.purchases(uid, uname, pack, chips, cents, consent)
    values (_u, _pr.username, _it.id, 0, _it.cents, now()) returning id into _id;
  return jsonb_build_object('pid', _id, 'uid', _u, 'n', _pr.username, 'item', _it.id, 'name', _it.name, 'icon', _it.icon, 'cents', _it.cents);
end $$;

create or replace function private.checkout_open(_pid bigint, _sid text) returns void language sql as $$
  update private.purchases set status = 'open', sid = _sid where id = _pid and status = 'new'
$$;

create or replace function private.checkout_cancel(_pid bigint) returns void language sql as $$
  update private.purchases set status = 'expired' where id = _pid and status = 'new'
$$;

-- paiement confirmé par Stripe (webhook signé) : débloque et équipe le skin, une seule fois
create or replace function private.pay_ok(_pid bigint, _sid text, _pi text, _cents bigint, _cur text) returns jsonb language plpgsql as $$
declare _p record; _k text;
begin
  select * into _p from private.purchases where id = _pid for update;
  if not found then return '{"err":"Achat introuvable"}'; end if;
  if _p.status in ('paid', 'refunded', 'disputed') then return '{"dup":true}'; end if;
  if _p.sid is not null and _p.sid <> _sid then return '{"err":"Session Stripe différente"}'; end if;
  if _cents <> _p.cents or lower(coalesce(_cur, '')) <> 'eur' then return '{"err":"Montant inattendu"}'; end if;
  update private.purchases set status = 'paid', paid = now(), pi = _pi, sid = coalesce(sid, _sid) where id = _pid;
  select k into _k from private.items where id = _p.pack;
  if _p.uid is not null and _k is not null then
    update private.profiles set own = own || jsonb_build_object(_p.pack, 1), eq = eq || jsonb_build_object(_k, _p.pack),
           av = case when _k = 'av' then (select icon from private.items where id = _p.pack) else av end
     where id = _p.uid;
  end if;
  return jsonb_build_object('ok', true, 'item', _p.pack);
end $$;

create or replace function private.pay_expired(_sid text) returns void language sql as $$
  update private.purchases set status = 'expired' where sid = _sid and status in ('new', 'open')
$$;

-- remboursement ou contestation : le skin est retiré (et remplacé par celui de départ s'il était équipé)
create or replace function private.pay_back(_pi text, _kind text) returns jsonb language plpgsql as $$
declare _p record; _k text;
begin
  if _kind not in ('refunded', 'disputed') then return '{"err":"Type inconnu"}'; end if;
  select * into _p from private.purchases where pi = _pi and status = 'paid' for update;
  if not found then return '{"skip":true}'; end if;
  select k into _k from private.items where id = _p.pack;
  if _p.uid is not null then
    update private.profiles set own = own - _p.pack,
           eq = case when eq->>_k = _p.pack then eq || jsonb_build_object(_k, left(_p.pack, 1) || '0') else eq end,
           av = case when _k = 'av' and eq->>'av' = _p.pack then '🚀' else av end
     where id = _p.uid;
  end if;
  update private.purchases set status = _kind, refunded = now() where id = _p.id;
  return jsonb_build_object('ok', true, 'item', _p.pack);
end $$;

-- côté site : catalogue, plafond, dépenses et achats du joueur
create or replace function public.wallet(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
begin
  return private.wallet_of(private.auth(p->>'tok'));
end $$;

create or replace function public.setlim(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _v int; _pr record;
begin
  begin _v := (p->>'lim')::int; exception when others then _v := null; end;
  if _v is null or not (_v = any(private.lims())) then raise exception 'Limite invalide'; end if;
  perform private.lim_apply(_u);
  select * into _pr from private.profiles where id = _u for update;
  if _v <= _pr.lim then
    update private.profiles set lim = _v, lim_next = null, lim_at = null where id = _u;
  else
    update private.profiles set lim_next = _v, lim_at = now() + interval '7 days' where id = _u;
  end if;
  return private.wallet_of(_u);
end $$;

-- pause de jeu : irrévocable jusqu'à son terme, même par l'admin depuis le site
create or replace function public.pause(p jsonb) returns jsonb language plpgsql security definer
set search_path = private, extensions, public as $$
declare _u bigint := private.auth(p->>'tok'); _d int;
begin
  begin _d := (p->>'days')::int; exception when others then _d := null; end;
  if _d is null or _d not in (1, 7, 30, 90, 182) then raise exception 'Durée invalide'; end if;
  perform 1 from private.profiles where id = _u for update;
  perform private.close_rounds(_u);
  update private.profiles set excl_until = greatest(coalesce(excl_until, now()), now() + make_interval(days => _d)) where id = _u;
  return jsonb_build_object('me', private.snap(_u));
end $$;

-- ---------------------------------------------------------------- droits
revoke all on all functions in schema private from public;
revoke all on all tables in schema private from public;
do $$
declare f text;
begin
  foreach f in array array['signup','login','logout','me','play','bonus','rescue','shop','chpw','feed','board','myhist','admin','wallet','setlim','pause','adreward'] loop
    execute format('revoke all on function public.%I(jsonb) from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('grant execute on function public.%I(jsonb) to anon, authenticated', f);
    end if;
  end loop;
end $$;
