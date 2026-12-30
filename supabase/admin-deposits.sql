-- Madar admin: deposit approvals (2026-12-30, approved preview).
-- Separate admin surface only; nothing administrative inside the customer
-- platform. Exactly one admin account may exist (partial unique index).
-- No real account is activated by this file: the owner flags his own
-- profile is_admin=true once, from the Table Editor or by telling Miral
-- the platform email to flag.

alter table public.profiles
  add column if not exists is_admin boolean not null default false;
create unique index if not exists profiles_one_admin_uidx
  on public.profiles (is_admin) where is_admin;

alter table public.transactions
  add column if not exists decided_at timestamptz,
  add column if not exists decided_by uuid references public.profiles(id) on delete set null;

alter table public.notifications
  add column if not exists dedupe_key text,
  add column if not exists push_claimed_at timestamptz,
  add column if not exists push_sent_at timestamptz,
  add column if not exists push_result text;
create unique index if not exists notifications_dedupe_uidx
  on public.notifications (dedupe_key) where dedupe_key is not null;
create index if not exists notifications_push_pending_idx
  on public.notifications (created_at)
  where push_sent_at is null
    and type in ('deposit_new', 'deposit_approved', 'deposit_rejected');

-- Clients can never set is_admin: the column is not in the update grant on
-- profiles, and RLS only exposes the caller's own row. Admin RPCs below
-- re-check is_admin server-side on every call.

create or replace function public.madar_require_admin()
returns uuid
language plpgsql
security definer
set search_path = public
stable
as $$
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and is_admin) then
    raise exception 'NOT_ADMIN';
  end if;
  return auth.uid();
end;
$$;
revoke all on function public.madar_require_admin() from public, anon, authenticated;

create or replace function public.madar_admin_deposits()
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $$
declare
  result jsonb;
begin
  perform public.madar_require_admin();
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result
  from (
    select t.id, t.user_id, p.username, p.email, t.asset_symbol, t.network,
           t.amount, t.status, t.tx_hash, t.created_at, t.decided_at
    from public.transactions t
    join public.profiles p on p.id = t.user_id
    where t.type = 'deposit'
    order by (t.status = 'pending') desc, t.created_at desc
    limit 200
  ) d;
  return jsonb_build_object('ok', true, 'deposits', result);
end;
$$;
revoke all on function public.madar_admin_deposits() from public, anon;
grant execute on function public.madar_admin_deposits() to authenticated;

-- Atomic single decision: the row lock plus the pending check make a second
-- approval impossible; balance is credited in the same transaction.
create or replace function public.madar_admin_decide_deposit(
  p_id uuid,
  p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  admin_id uuid := public.madar_require_admin();
  tx public.transactions%rowtype;
  amount_text text;
begin
  select * into tx from public.transactions
  where id = p_id and type = 'deposit'
  for update;
  if not found then raise exception 'DEPOSIT_NOT_FOUND'; end if;
  if tx.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  amount_text := trim(to_char(tx.amount, 'FM999999999990.00'));

  if p_approve then
    update public.transactions
    set status = 'completed', confirmed_at = now(), decided_at = now(),
        decided_by = admin_id
    where id = tx.id
    returning * into tx;

    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();

    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.user_id, 'deposit_approved', 'تم اعتماد الإيداع',
            amount_text || ' USDT · ' || tx.network, 'wallet',
            'deposit-approved:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  else
    update public.transactions
    set status = 'rejected', decided_at = now(), decided_by = admin_id
    where id = tx.id
    returning * into tx;

    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.user_id, 'deposit_rejected', 'تم رفض الإيداع',
            amount_text || ' USDT · ' || tx.network, 'wallet',
            'deposit-rejected:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_deposit(uuid, boolean) from public, anon;
grant execute on function public.madar_admin_decide_deposit(uuid, boolean) to authenticated;

-- Immediate admin alert on every new deposit request (bell row here; the
-- external push is sent by the send-push Edge Function, triggered below).
create or replace function public.madar_notify_admin_new_deposit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  admin_id uuid;
  uname text;
begin
  select id into admin_id from public.profiles where is_admin limit 1;
  if admin_id is null then return new; end if;
  select username into uname from public.profiles where id = new.user_id;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (admin_id, 'deposit_new', 'طلب إيداع جديد',
          coalesce(uname, '') || ' · ' ||
          trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT · ' || new.network,
          'admin', 'deposit-new:' || new.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  return new;
end;
$$;
revoke all on function public.madar_notify_admin_new_deposit() from public, anon, authenticated;

drop trigger if exists on_deposit_created_notify_admin on public.transactions;
create trigger on_deposit_created_notify_admin
  after insert on public.transactions
  for each row
  when (new.type = 'deposit' and new.status = 'pending')
  execute function public.madar_notify_admin_new_deposit();

-- Fire the external push at once; a per-minute cron sweep (cron.sql) retries
-- anything still unsent, so a missed trigger never loses the alert. The
-- function claims each notification once, so push is exactly-once.
create or replace function public.madar_fire_deposit_push()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'madar_project_url')
           || '/functions/v1/send-push',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'apikey', (select decrypted_secret from vault.decrypted_secrets where name = 'madar_publishable_key')
    ),
    body := jsonb_build_object('notification_id', new.id)
  );
  return new;
exception when others then
  return new; -- cron sweep will deliver; never block the money request
end;
$$;
revoke all on function public.madar_fire_deposit_push() from public, anon, authenticated;

drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type in ('deposit_new', 'deposit_approved', 'deposit_rejected'))
  execute function public.madar_fire_deposit_push();
