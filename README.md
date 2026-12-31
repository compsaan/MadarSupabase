# Madar on Supabase

Separate real version of Madar. Same interface, design, languages and live
markets as `MadarInvest`; accounts and data are new and live in Supabase
(project `Madar`, Frankfurt `eu-central-1`). Nothing here reads or writes the
Google Sheets database or its accounts.

- Site (after GitHub Pages is enabled): https://compsaan.github.io/MadarSupabase/
- Supabase project URL: https://qegqhkwlyfhlqnlwgpom.supabase.co
- Schema: `supabase/schema.sql` (empty tables, row-level security)
- Markets/history Edge Function: `supabase/functions/markets/index.ts`
- Price-alert checker: `supabase/functions/check-price-alerts/index.ts`

## Owner setup (one time)

1. In Supabase Dashboard → Project Settings → API Keys, copy the
   **publishable** key (`sb_publishable_...`). It is public by design and is
   the only key that goes into `index.html`
   (`SUPABASE_PUBLISHABLE_KEY`). Never put the secret/service-role key or the
   database password in this repo or in chat.
2. SQL Editor → paste all of `supabase/schema.sql` → Run.
3. Authentication → Emails → templates: in **Magic Link** and **Reset
   Password**, show the code `{{ .Token }}` (the interface asks for a
   6-digit code, not a link). Authentication → Providers → Email: OTP length
   6. Built-in email sending is rate-limited; custom SMTP with the dedicated
   Madar sender is the production step after that.
4. Edge Functions → deploy `markets` (paste `supabase/functions/markets/index.ts`,
   JWT verification off) so all 100 coins load from Binance / Binance US /
   MEXC / KuCoin (ALT) / Kraken (TON). Without it the page still shows real
   Binance prices for the coins Binance lists, never invented numbers.
5. Edge Functions → deploy `check-price-alerts`, schedule it every minute,
   and set the `FCM_SERVICE_ACCOUNT_JSON` secret there for external push.
   In-app notifications are written even before that secret exists.
6. Google sign-in: Authentication → Providers → Google → enable with the
   existing Madar Google client ID and its secret (entered only in the
   Supabase Dashboard), and add the Supabase callback URL shown there to the
   Google Cloud OAuth client. Until then email/password accounts work and
   the Google button reports failure honestly.

Balances, transactions and orders are read-only for signed-in users through
row-level security; only a verified provider process using the service role
can write them. A new account therefore shows a real $0.00 from an empty
database, and deposit/withdraw stay unavailable until a provider is linked.

## Price notifications (owner rules, 2026-12-31)

`check-price-alerts` runs every minute. Important notifications only, at
most 8 per user per day (Asia/Damascus day), user-set and automatic counted
together; there is no forced minimum when nothing important moves. If two
or more would fire together for the same user, only the most important is
shown and the rest are deleted, never deferred. Sharp-move exception: the
big linked coins (BTC, GOLD(XAU), ETH, SOL) count as sharp at an hourly
move of at least 3% (three times their normal 1% threshold); when two or
more of them are sharp together, up to three notifications may go out
spaced one minute apart. A queued sharp notification is never sent with
its old price: price and percentage are recomputed at send time, and it
is deleted unsent if the sharp move no longer holds. User-set alerts have top
priority and may fire at night. Among automatic moves the important
coins come first (BTC, GOLD(XAU), ETH, SOL, then the other popular
coins), then the largest move. Automatic market-move alerts go only to
users who turned price notifications on, are evaluated in hourly batches,
need a 1% hourly move for the top-10 coins or 3% for the rest, keep a
4-hour cooldown per coin per user, and never fire at night
(23:00-07:00 Asia/Damascus). Price notifications are cleaned up after
10 days by the weekly retention job in `supabase/cron.sql`.
