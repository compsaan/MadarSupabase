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
