-- 014: weekly payout schedule (applied). Needs the vault entry 'ranked_admin_key', added once by the owner:
--   select vault.create_secret('<same value as the RANKED_ADMIN_KEY Edge Function secret>', 'ranked_admin_key');
create extension if not exists pg_cron;
select cron.unschedule(jobid) from cron.job where jobname = 'weekly-payouts';
select cron.schedule('weekly-payouts', '10 0 * * 1', $job$
  select net.http_post(
    url := 'https://ieiluyjwhpjzofvasyck.supabase.co/functions/v1/ranked',
    headers := jsonb_build_object('content-type', 'application/json',
                 'x-admin-key', (select decrypted_secret from vault.decrypted_secrets where name = 'ranked_admin_key')),
    body := '{"action":"close_due"}'::jsonb,
    timeout_milliseconds := 120000);
$job$);
