-- Every-minute price-alert check. The project URL and publishable key live
-- in Supabase Vault under madar_project_url / madar_publishable_key and are
-- never written in this repo. Run once after creating those vault secrets.
create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.unschedule(jobid) from cron.job where jobname = 'madar-check-price-alerts';

select cron.schedule(
  'madar-check-price-alerts',
  '* * * * *',
  $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'madar_project_url')
           || '/functions/v1/check-price-alerts',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'apikey', (select decrypted_secret from vault.decrypted_secrets where name = 'madar_publishable_key')
    ),
    body := '{}'::jsonb
  );
  $$
);

-- Every-minute sweep for deposit push notifications the instant trigger
-- could not deliver (send-push claims each one once, so no duplicates).
select cron.unschedule(jobid) from cron.job where jobname = 'madar-send-push-sweep';

select cron.schedule(
  'madar-send-push-sweep',
  '* * * * *',
  $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'madar_project_url')
           || '/functions/v1/send-push',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'apikey', (select decrypted_secret from vault.decrypted_secrets where name = 'madar_publishable_key')
    ),
    body := '{}'::jsonb
  );
  $$
);

-- Weekly notification-retention cleanup (owner decisions 2026-12-31).
-- Classification verified against the live table that day: the only
-- types present were deposit_new / deposit_pending / deposit_approved
-- (deposit_rejected exists in code); price_alert, withdraw_* and
-- transfer_* are prepared types, and system/admin types (welcome,
-- gift, session, trade, ...) do not exist yet. Rules by type:
--   price_alert                              -> delete after 10 days
--   system/admin (anything else)             -> delete after 30 days
--   money (deposit*/withdraw*/transfer*)     -> delete after 150 days
--   (five months; owner changed 90 -> 150 later on 2026-12-31)
-- Only the notification row is deleted; the transactions table (wallet
-- history) is never touched. There is no gift-expiry column on
-- notifications (verified 2026-12-31), so gifts follow the plain
-- 30-day system rule until such a column exists.
create or replace function public.madar_cleanup_notifications()
returns table (price_deleted bigint, system_deleted bigint, money_deleted bigint)
language plpgsql
security definer
set search_path = public
as $$
declare
  n_price bigint;
  n_system bigint;
  n_money bigint;
begin
  delete from public.notifications
   where type = 'price_alert'
     and created_at < now() - interval '10 days';
  get diagnostics n_price = row_count;

  delete from public.notifications
   where type ~ '^(deposit|withdraw|transfer)(_|$)'
     and created_at < now() - interval '150 days';
  get diagnostics n_money = row_count;

  delete from public.notifications
   where type <> 'price_alert'
     and type !~ '^(deposit|withdraw|transfer)(_|$)'
     and created_at < now() - interval '30 days';
  get diagnostics n_system = row_count;

  return query select n_price, n_system, n_money;
end;
$$;

revoke all on function public.madar_cleanup_notifications() from public, anon, authenticated;

-- Runs Sundays 03:00 UTC. Supersedes the earlier price-only job.
select cron.unschedule(jobid) from cron.job
 where jobname in ('madar-cleanup-price-notifications', 'madar-cleanup-notifications');

select cron.schedule(
  'madar-cleanup-notifications',
  '0 3 * * 0',
  $$ select public.madar_cleanup_notifications(); $$
);

-- Keep the markets Edge Function warm (speed batch 2026-12-31): a call
-- every 4 minutes keeps its in-memory price cache fresh, so opening
-- Markets directly answers instantly instead of paying a cold build.
select cron.unschedule(jobid) from cron.job where jobname = 'madar-warm-markets';

select cron.schedule(
  'madar-warm-markets',
  '*/4 * * * *',
  $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'madar_project_url')
           || '/functions/v1/markets',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'apikey', (select decrypted_secret from vault.decrypted_secrets where name = 'madar_publishable_key')
    ),
    body := '{}'::jsonb
  );
  $$
);
