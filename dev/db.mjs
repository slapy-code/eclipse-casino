// Base de données locale pour les tests : le vrai moteur Postgres (PGlite),
// avec exactement le même fichier supabase/schema.sql que sur Supabase.
import { PGlite } from '@electric-sql/pglite';
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto';
import { readFileSync } from 'node:fs';

export async function openDb(dir) {
  const db = await PGlite.create(Object.assign({ extensions: { pgcrypto } }, dir ? { dataDir: dir } : {}));
  await db.exec(`
    do $$ begin
      if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
      if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
    end $$;
    create schema if not exists extensions;`);
  await db.exec(readFileSync(new URL('../supabase/schema.sql', import.meta.url), 'utf8'));
  return db;
}

const FN = new Set(['signup', 'login', 'logout', 'me', 'play', 'bonus', 'rescue', 'shop', 'chpw', 'feed', 'board', 'myhist', 'admin', 'wallet', 'setlim', 'pause', 'adreward']);

// appel direct d'une fonction privée (comme le font les fonctions Stripe côté serveur)
export async function priv(db, sql, args) {
  try {
    const r = await db.query(`select ${sql} as r`, args);
    return { ok: true, r: r.rows[0].r };
  } catch (e) {
    return { ok: false, message: e.message };
  }
}

// imite PostgREST : POST /rest/v1/rpc/<fn> avec {"p": {...}}
export async function rpc(db, fn, p) {
  if (!FN.has(fn)) return { status: 404, body: { message: 'Fonction inconnue' } };
  try {
    const r = await db.query(`select public.${fn}($1::jsonb) as r`, [JSON.stringify(p || {})]);
    return { status: 200, body: r.rows[0].r };
  } catch (e) {
    return { status: 400, body: { message: e.message } };
  }
}
