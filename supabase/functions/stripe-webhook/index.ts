// Fonction Supabase « stripe-webhook » : Stripe l'appelle à chaque paiement.
// C'est la SEULE porte par laquelle des jetons achetés sont crédités : le message
// est signé par Stripe et vérifié ici, donc impossible à imiter depuis le site.
//
// Secrets à définir dans Supabase > Edge Functions > Secrets :
//   STRIPE_SECRET_KEY      clé secrète Stripe
//   STRIPE_WEBHOOK_SECRET  secret de signature du webhook (whsec_…)
// Réglage obligatoire : « Verify JWT » désactivé (Stripe n'envoie pas de jeton Supabase).
//
// Événements à cocher dans Stripe > Développeurs > Webhooks :
//   checkout.session.completed, checkout.session.async_payment_succeeded,
//   checkout.session.async_payment_failed, checkout.session.expired,
//   charge.refunded, charge.dispute.created

import Stripe from 'npm:stripe@17.7.0';
import postgres from 'npm:postgres@3.4.5';

const stripe = new Stripe(Deno.env.get('STRIPE_SECRET_KEY') ?? '', { httpClient: Stripe.createFetchHttpClient() });
const crypto = Stripe.createSubtleCryptoProvider();
const sql = postgres(Deno.env.get('SUPABASE_DB_URL') ?? '', { prepare: false, max: 2 });
const ok = (body = { received: true }) => new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('Méthode non autorisée', { status: 405 });
  const body = await req.text();
  let ev;
  try {
    ev = await stripe.webhooks.constructEventAsync(
      body, req.headers.get('Stripe-Signature') ?? '', Deno.env.get('STRIPE_WEBHOOK_SECRET') ?? '', undefined, crypto);
  } catch (e) {
    return new Response(`Signature invalide : ${e.message}`, { status: 400 });
  }

  const o = ev.data.object;
  const piOf = (x) => (typeof x === 'string' ? x : x?.id) ?? null;
  let r = null;

  // en cas d'erreur de base, on répond 500 : Stripe renverra l'événement plus tard
  try {
    switch (ev.type) {
      case 'checkout.session.completed':
      case 'checkout.session.async_payment_succeeded':
        if (o.payment_status === 'paid' && o.metadata?.pid) {
          [{ r }] = await sql`select private.pay_ok(${o.metadata.pid}::bigint, ${o.id}, ${piOf(o.payment_intent)}, ${o.amount_total}::bigint, ${o.currency}) as r`;
        }
        break;
      case 'checkout.session.expired':
      case 'checkout.session.async_payment_failed':
        await sql`select private.pay_expired(${o.id})`;
        break;
      case 'charge.refunded':
        [{ r }] = await sql`select private.pay_back(${piOf(o.payment_intent)}, 'refunded') as r`;
        break;
      case 'charge.dispute.created':
        [{ r }] = await sql`select private.pay_back(${piOf(o.payment_intent)}, 'disputed') as r`;
        break;
    }
  } catch (e) {
    console.error(ev.type, e);
    return new Response('Erreur base de données', { status: 500 });
  }
  if (r?.err) console.error(ev.type, ev.id, r.err);   // à vérifier à la main dans les journaux
  return ok();
});
