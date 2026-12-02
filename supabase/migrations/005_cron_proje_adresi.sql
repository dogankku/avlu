-- Avlu 005: zamanlanmış kanal senkronu, projenin kendi adresini private.secrets'tan okur
-- (böylece aynı kurulum dosyası her müşteri projesinde çalışır)
-- Kurulumda project_url tools/kurulum_sql.py tarafından eklenir.

select cron.unschedule('avlu-kanal-senkron') where exists (select 1 from cron.job where jobname = 'avlu-kanal-senkron');
select cron.schedule('avlu-kanal-senkron', '*/15 * * * *', $job$
  select net.http_post(
    url := (select value from private.secrets where name = 'project_url') || '/functions/v1/kanal',
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-cron-secret', (select value from private.secrets where name = 'kanal_cron')),
    body := '{"action":"sync"}'::jsonb,
    timeout_milliseconds := 60000);
$job$);
