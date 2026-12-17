# Mettre Éclipse en ligne (avec comptes et serveur)

Le site reste hébergé gratuitement sur GitHub Pages. Les comptes, les soldes et les tirages des jeux passent désormais par **Supabase** (gratuit jusqu’à 500 Mo de données et 50 000 utilisateurs actifs par mois).

## 1. Créer la base Supabase (10 minutes)

1. Va sur https://supabase.com et crée un compte (bouton **Start your project**).
2. **New project** : donne un nom (ex. `eclipse`), choisis un mot de passe de base de données (garde-le pour toi) et la région **West EU (Paris)** ou **Central EU (Frankfurt)**.
3. Attends que le projet soit prêt (environ 2 minutes).
4. Menu de gauche → **SQL Editor** → **New query**.
5. Ouvre le fichier `supabase/schema.sql` de ce dossier, copie **tout** son contenu, colle-le dans l’éditeur et clique sur **Run**. Le message attendu est « Success. No rows returned ».

## 2. Brancher le site sur la base

1. Dans Supabase : **Project Settings** (roue dentée) → **API** (ou **Data API**).
2. Copie l’**URL du projet** (`https://xxxx.supabase.co`) et la clé **anon public** (parfois appelée *publishable key*).
   ⚠️ Ne copie jamais la clé `service_role` / *secret* : elle ne doit jamais apparaître dans le site.
3. Ouvre `index.html` et remplis ces deux valeurs, vers le début du fichier :

```js
window.ECLIPSE_CONFIG = { url: 'https://xxxx.supabase.co', key: 'ta-clé-anon' };
```

La clé anon peut être publique sans risque : les tables sont dans un schéma privé, et le site ne peut appeler que les 13 fonctions prévues, qui vérifient tout côté serveur.

## 3. Publier sur GitHub

Dans ton dépôt `eclipse-casino`, remplace `index.html` par le nouveau et ajoute `cgu.html` (**Add file → Upload files**, puis **Commit changes**). Après une ou deux minutes, le site est à jour sur https://slapy-code.github.io/eclipse-casino/

N’envoie **pas** les dossiers `dev/`, `node_modules/` ni `supabase/` : ils ne servent qu’aux tests sur ton ordinateur.

## 4. Te donner les droits admin

1. Crée ton compte normalement sur le site.
2. Dans Supabase → **SQL Editor**, exécute la ligne suivante (en remplaçant `tonpseudo` par ton pseudo en minuscules) :

```sql
update private.profiles set is_admin = true where uname = 'tonpseudo';
```

3. Recharge le site : le bouton admin apparaît. Il n’y a plus de code PIN : les droits admin sont vérifiés par le serveur.

## 5. Avant d’ouvrir au public

- Complète les champs entre crochets de `cgu.html` et fais relire le texte par un juriste.
- Les anciens comptes (enregistrés dans le navigateur) ne sont pas transférés : chacun recrée son compte et repart avec ◈ 10 000.

## 6. Nouveau modèle : skins, publicité et panneau admin complet

Plus aucun jeton n'est vendu. Les revenus viennent des **skins** (cosmétiques, payés en euros ou en jetons) et de la **publicité**.

### Mettre la base à jour (obligatoire)
Relance le fichier `supabase/schema.sql` **en entier** dans le **SQL Editor** (étape 1), puis renvoie `index.html` et `cgu.html` sur GitHub. Le script supprime les packs de jetons, ajoute le catalogue de skins, les pubs récompensées et les réglages admin, sans toucher aux comptes existants.

### Le panneau admin (bouton ⚙️)
- **⚡ Actions** : choisis un joueur (ou tous), puis *Prochain gagnant / perdant / éclipse / boost*, *Toujours gagner / perdre*, *Hasard normal*, *Déplacer l'éclipse*, et un curseur de **chance** (−100 % à +100 %) par joueur. Ces réglages restent discrets.
- **🌍 Casino** : mode *Hasard / Tout gagnant / Tout perdant*, chance de tous les joueurs, gains du jeu Éclipse, et **événements** (5 modèles prêts ou sur mesure : nom, message, chance, XP ×, bonus ×, durée). Tout ce qui est réglé ici s'affiche aux joueurs dans un bandeau.
- Console : `next w|l|e|m`, `force w|l`, `auto`, `luck 30`, `trio`, avec `@pseudo` ou `@all`. Tape `help`.

### Changer les skins ou leurs prix
Dans le SQL Editor (prix en euros en centimes, `cents`, ou en jetons, `chips` : un seul des deux) :
```sql
update private.items set cents = 149 where id = 'a5';                 -- skin premium à 1,49 €
update private.items set chips = 20000 where id = 't1';               -- skin en jetons à ◈ 20 000
update private.items set on_sale = false where id = 'a6';             -- retirer de la vente (ceux qui l'ont le gardent)
```
Les couleurs des thèmes, dos de cartes et effets sont dans `index.html` (`THM`, `CBK`, `FXC`).

### Activer la publicité (Google AdSense)
1. Il te faut d'abord **ton propre nom de domaine** (ex. `eclipse-casino.fr`, environ 10 €/an) : AdSense n'accepte pas les adresses `github.io`. GitHub Pages sait l'utiliser (Settings → Pages → Custom domain).
2. Inscris-toi sur https://adsense.google.com, ajoute ton site et attends la validation (de quelques jours à quelques semaines). Le contenu « casino » peut être refusé : c'est la décision de Google.
3. Une fois validé : crée deux **blocs d'annonces display** (haut et bas de page), puis remplis la ligne `window.ECLIPSE_ADS` en haut du script de `index.html` : `client: 'ca-pub-…'`, `top: '…'`, `bottom: '…'`.
4. **Pub récompensée** (« Regarder une pub = +◈ 2 000 », 5 par jour) : demande l'accès à l'**API d'emplacement d'annonces H5** (jeux) dans AdSense, puis mets `rewarded: true`. Sans ça, le bouton n'apparaît pas en ligne (il est simulé en test local).
5. Ajoute la bannière de consentement aux cookies proposée par AdSense (Confidentialité et messages), obligatoire en Europe.

## 7. Vendre des skins premium (Stripe)

Fais d'abord tout en **mode test** : aucun vrai argent ne circule, et tu paies avec une carte de test. Si tu avais déjà installé la fonction `checkout`, **remplace son code** par le nouveau (`supabase/functions/checkout/index.ts`) et redéploie-la.
### b. Créer ton compte Stripe
1. Inscris-toi sur https://stripe.com, à ton nom (ou à celui de ton entreprise).
2. Reste en **mode test** (interrupteur « Mode test » ou « Sandbox » en haut du tableau de bord).
3. **Développeurs → Clés API** : copie la **clé secrète** (`sk_test_…`).
   ⚠️ Cette clé ne va **jamais** dans `index.html` ni sur GitHub : seulement dans les secrets Supabase (étape d).

### c. Installer les deux fonctions de paiement dans Supabase
Pour chacune des deux fonctions, `checkout` puis `stripe-webhook` :
1. Supabase → **Edge Functions** → **Deploy a new function** → **Via Editor**.
2. Nom : `checkout` (puis `stripe-webhook`), exactement comme ça.
3. Efface le code d'exemple et colle tout le contenu de `supabase/functions/checkout/index.ts` (puis `supabase/functions/stripe-webhook/index.ts`).
4. Clique sur **Deploy function**.
5. Dans les réglages de la fonction (**Details** ou **Settings**), **désactive « Enforce JWT verification » / « Verify JWT »**, puis enregistre. Sans ça, les paiements seront refusés.

### d. Ajouter les secrets
Supabase → **Edge Functions** → **Secrets** → ajoute :

| Nom | Valeur |
|---|---|
| `STRIPE_SECRET_KEY` | ta clé `sk_test_…` |
| `SITE_URL` | `https://slapy-code.github.io/eclipse-casino/` |
| `STRIPE_WEBHOOK_SECRET` | le secret `whsec_…` obtenu à l'étape e |

### e. Brancher Stripe sur le webhook
1. Stripe → **Développeurs → Webhooks** → **Ajouter un endpoint** (ou « Add destination »).
2. URL : `https://xxxx.supabase.co/functions/v1/stripe-webhook` (ton adresse de projet Supabase).
3. Événements à cocher :
   `checkout.session.completed`, `checkout.session.async_payment_succeeded`, `checkout.session.async_payment_failed`, `checkout.session.expired`, `charge.refunded`, `charge.dispute.created`.
4. Une fois créé, affiche le **secret de signature** (`whsec_…`) et ajoute-le dans les secrets Supabase (étape d).

### f. Tester un achat
1. Sur le site : **Boutique → un skin premium (prix en €) → coche la case → Payer**.
2. Sur la page Stripe, carte `4242 4242 4242 4242`, date future quelconque, n'importe quel code à 3 chiffres.
3. Retour sur le site : le skin est débloqué et équipé en quelques secondes. Ils apparaissent dans **Réglages → Jeu responsable** et dans l'onglet admin **💳 Achats**.
4. Teste un remboursement : Stripe → **Paiements** → l'achat → **Rembourser**. Le skin est retiré automatiquement.

Si le skin n'arrive pas : Supabase → **Edge Functions → stripe-webhook → Logs**, et Stripe → **Webhooks** → ton endpoint → les tentatives en échec.

### g. Passer en vrai paiement (plus tard)
1. Complète l'activation du compte Stripe : identité, statut d'entreprise, compte bancaire. Décris honnêtement l'activité (« jeu de casino social gratuit, jetons virtuels jamais vendus, vente d'objets cosmétiques, réservé aux majeurs ») : Stripe peut demander des précisions ou refuser, c'est sa décision.
2. En mode réel, recommence les étapes b (clé `sk_live_…`), d et e (nouvel endpoint, nouveau `whsec_…`).
3. Avant d'ouvrir les ventes : CGU relues par un juriste, mentions légales, TVA (les prix affichés sont TTC), médiateur de la consommation.

## Tester sur ton ordinateur (facultatif)

Avec Node.js installé, dans ce dossier :

```powershell
node dev/server.mjs
```

Ouvre ensuite http://127.0.0.1:8793. Le serveur local simule Supabase, et Stripe par une page de paiement factice (aucun argent). Pour te donner les droits admin en local, ouvre http://127.0.0.1:8793/dev/admin?u=tonpseudo puis recharge la page.

Tests automatiques du serveur : `node dev/test.mjs`
