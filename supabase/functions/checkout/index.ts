// Fonction Supabase « checkout » : ouvre une page de paiement Stripe pour un skin (cosmétique).
// Aucun jeton n'est vendu. Le prix vient de la base (table private.items), jamais du navigateur.
//
// Secrets à définir dans Supabase > Edge Functions > Secrets :
//   STRIPE_SECRET_KEY  clé secrète Stripe (sk_test_… pour les essais, sk_live_… en production)
//   SITE_URL           adresse du site, ex. https://slapy-code.github.io/eclipse-casino/
// SUPABASE_DB_URL est fourni automatiquement par Supabase.
// Réglage obligatoire : « Verify JWT » désactivé (le site envoie sa propre session).

import Stripe from 'npm:stripe@17.7.0';
import postgres from 'npm:postgres@3.4.5';

const stripe = new Stripe(Deno.env.get('STRIPE_SECRET_KEY') ?? '', { httpClient: Stripe.createFetchHttpClient() });
const sql = postgres(Deno.env.get('SUPABASE_DB_URL') ?? '', { prepare: false, max: 2 });
const SITE = (Deno.env.get('SITE_URL') ?? '').replace(/\/?$/, '/');
const ORIGIN = SITE ? new URL(SITE).origin : '*';

const CORS = {
  'Access-Control-Allow-Origin': ORIGIN,
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Vary': 'Origin',
};
const reply = (status, body) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (req.method !== 'POST') return reply(405, { message: 'Méthode non autorisée' });
  if (!SITE || !Deno.env.get('STRIPE_SECRET_KEY')) return reply(500, { message: 'Boutique pas encore configurée' });

  let p = {};
  try { p = await req.json(); } catch { /* corps vide */ }
  const tok = String(p.tok ?? ''), item = String(p.item ?? p.pack ?? ''), consent = p.consent === true;

  // 1. vérifications côté base : session, pause de jeu, plafond sur 30 jours, skin en vente et pas déjà possédé
  let it;
  try {
    [{ r: it }] = await sql`select private.checkout_prepare(${tok}, ${item}, ${consent}) as r`;
  } catch (e) {
    return reply(400, { message: e.message });
  }

  // 2. page de paiement Stripe, valable 30 minutes
  try {
    const s = await stripe.checkout.sessions.create({
      mode: 'payment',
      locale: 'fr',
      submit_type: 'pay',
      client_reference_id: String(it.pid),
      metadata: { pid: String(it.pid), uid: String(it.uid), item: it.item },
      payment_intent_data: { metadata: { pid: String(it.pid), uid: String(it.uid), item: it.item } },
      line_items: [{
        quantity: 1,
        price_data: {
          currency: 'eur',
          unit_amount: it.cents,
          product_data: {
            name: `Skin Éclipse : ${it.icon} ${it.name}`,
            description: `Objet cosmétique pour le compte ${it.n} (ne donne aucun jeton ni avantage de jeu)`,
          },
        },
      }],
      custom_text: {
        submit: { message: 'Skin purement cosmétique : il ne donne ni jetons ni avantage de jeu et ne peut être ni revendu ni échangé. Livraison immédiate sur ton compte.' },
      },
      expires_at: Math.floor(Date.now() / 1000) + 30 * 60,
      success_url: `${SITE}?achat=ok`,
      cancel_url: `${SITE}?achat=annule`,
    });
    await sql`select private.checkout_open(${it.pid}::bigint, ${s.id})`;
    return reply(200, { url: s.url, pid: it.pid });
  } catch (e) {
    await sql`select private.checkout_cancel(${it.pid}::bigint)`.catch(() => {});
    console.error('Stripe', e);
    return reply(502, { message: 'Le service de paiement ne répond pas, réessaie dans un instant' });
  }
});
