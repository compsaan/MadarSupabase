-- Madar on Supabase: empty database, new accounts only.
-- Run once in Supabase Dashboard > SQL Editor for project Madar (eu-central-1).
-- No rows from the Sheets version are copied by this file.

create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text not null unique,
  username text not null unique,
  full_name text not null default '',
  language text not null default 'ar',
  display_currency text not null default 'USD',
  hide_balances boolean not null default false,
  account_status text not null default 'active',
  kyc_status text not null default 'not_started',
  referral_code text not null unique,
  referred_by uuid references public.profiles(id) on delete set null,
  registration_complete boolean not null default false,
  google_linked boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.user_preferences (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  prefs jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.watchlist (
  user_id uuid not null references public.profiles(id) on delete cascade,
  symbol text not null check (symbol ~ '^[A-Z0-9]{2,12}$'),
  created_at timestamptz not null default now(),
  primary key (user_id, symbol)
);

-- Financial rows are read-only for signed-in users. Only a verified provider /
-- service-role process may write them; the browser can never invent a balance.
create table if not exists public.balances (
  user_id uuid not null references public.profiles(id) on delete cascade,
  asset_symbol text not null,
  available_amount numeric not null default 0,
  reserved_amount numeric not null default 0,
  provider_updated_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (user_id, asset_symbol)
);

create table if not exists public.transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  type text not null,
  asset_symbol text not null default '',
  network text not null default '',
  amount numeric,
  fee_amount numeric,
  net_amount numeric,
  status text not null default 'pending',
  tx_hash text not null default '',
  created_at timestamptz not null default now(),
  confirmed_at timestamptz
);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  order_type text not null,
  buy_asset text not null default '',
  sell_asset text not null default '',
  amount numeric,
  status text not null default 'pending',
  created_at timestamptz not null default now()
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  type text not null default 'info',
  title_ar text not null,
  body_ar text not null default '',
  link text not null default '',
  is_read boolean not null default false,
  read_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.price_alerts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  symbol text not null check (symbol ~ '^[A-Z0-9]{2,12}$'),
  target_price numeric not null check (target_price > 0),
  created_price numeric,
  direction text not null check (direction in ('above','below')),
  triggered_at timestamptz,
  triggered_price numeric,
  created_at timestamptz not null default now()
);

create table if not exists public.push_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  push_token text not null unique,
  platform text not null default 'web',
  device_name text not null default '',
  language text not null default 'ar',
  status text not null default 'active',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.kyc_submissions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'not_started',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists notifications_user_created_idx
  on public.notifications(user_id, created_at desc);
create index if not exists transactions_user_created_idx
  on public.transactions(user_id, created_at desc);
create index if not exists price_alerts_open_idx
  on public.price_alerts(symbol) where triggered_at is null;

alter table public.profiles enable row level security;
alter table public.user_preferences enable row level security;
alter table public.watchlist enable row level security;
alter table public.balances enable row level security;
alter table public.transactions enable row level security;
alter table public.orders enable row level security;
alter table public.notifications enable row level security;
alter table public.price_alerts enable row level security;
alter table public.push_tokens enable row level security;
alter table public.kyc_submissions enable row level security;

-- Data API grants (RLS below still decides which rows each user can touch).
grant select on public.profiles to authenticated;
-- Only harmless profile fields are client-writable; referral/status/completion
-- change solely through the security-definer functions below.
grant update (full_name, language, display_currency, hide_balances, updated_at)
  on public.profiles to authenticated;
grant select, insert, update on public.user_preferences to authenticated;
grant select, insert, delete on public.watchlist to authenticated;
grant select on public.balances, public.transactions, public.orders to authenticated;
grant select on public.notifications to authenticated;
grant update (is_read, read_at) on public.notifications to authenticated;
grant select, insert, delete on public.price_alerts to authenticated;
grant select, insert, update, delete on public.push_tokens to authenticated;
grant select on public.kyc_submissions to authenticated;

drop policy if exists "own profile read" on public.profiles;
create policy "own profile read" on public.profiles
  for select to authenticated using (id = auth.uid());
drop policy if exists "own profile update" on public.profiles;
create policy "own profile update" on public.profiles
  for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "own preferences" on public.user_preferences;
create policy "own preferences" on public.user_preferences
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "own watchlist" on public.watchlist;
create policy "own watchlist" on public.watchlist
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "own balances read" on public.balances;
create policy "own balances read" on public.balances
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "own transactions read" on public.transactions;
create policy "own transactions read" on public.transactions
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "own orders read" on public.orders;
create policy "own orders read" on public.orders
  for select to authenticated using (user_id = auth.uid());

drop policy if exists "own notifications read" on public.notifications;
create policy "own notifications read" on public.notifications
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "own notifications update" on public.notifications;
create policy "own notifications update" on public.notifications
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "own price alerts" on public.price_alerts;
create policy "own price alerts" on public.price_alerts
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "own push tokens" on public.push_tokens;
create policy "own push tokens" on public.push_tokens
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "own kyc read" on public.kyc_submissions;
create policy "own kyc read" on public.kyc_submissions
  for select to authenticated using (user_id = auth.uid());

create or replace function public.madar_username_base(p_full_name text)
returns text
language sql
immutable
as $$
  select 'madar'::text
$$;
revoke all on function public.madar_username_base(text) from public, anon, authenticated;

create or replace function public.madar_generate_username(
  p_full_name text,
  p_exclude_id uuid default null,
  p_exclude_username text default ''
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  base_username text := public.madar_username_base(p_full_name);
  candidate text;
begin
  perform pg_advisory_xact_lock(hashtext('madar_username_generation'));
  loop
    candidate := 'madar' || floor(random() * 9000 + 1000)::int::text;
    exit when candidate <> lower(coalesce(p_exclude_username, ''))
      and not exists (
        select 1
        from public.profiles
        where lower(username) = candidate
          and (p_exclude_id is null or id <> p_exclude_id)
      );
  end loop;
  return candidate;
end;
$$;
revoke all on function public.madar_generate_username(text, uuid, text) from public, anon, authenticated;

create or replace function public.handle_new_madar_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  final_username text;
  final_referral text;
  display_name text;
begin
  -- Full name: Google account name, else the name tied to the email
  -- account. Never the madar + 4 digits username (full-name-source.sql).
  display_name := coalesce(
    nullif(trim(new.raw_user_meta_data->>'full_name'), ''),
    nullif(trim(new.raw_user_meta_data->>'name'), ''),
    nullif(split_part(lower(coalesce(new.email, '')), '@', 1), ''),
    ''
  );
  final_username := public.madar_generate_username(display_name);
  if lower(display_name) = lower(final_username)
     or display_name ~ '^madar[0-9]{4}$' then
    display_name := case
      when lower(split_part(lower(coalesce(new.email, '')), '@', 1)) <> lower(final_username)
      then split_part(lower(coalesce(new.email, '')), '@', 1)
      else ''
    end;
  end if;

  loop
    final_referral := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 8));
    exit when not exists (select 1 from public.profiles where referral_code = final_referral);
  end loop;

  insert into public.profiles (
    id, email, username, full_name, language, referral_code
  ) values (
    new.id,
    lower(new.email),
    final_username,
    display_name,
    coalesce(nullif(new.raw_user_meta_data->>'language', ''), 'ar'),
    final_referral
  )
  on conflict (id) do nothing;

  insert into public.user_preferences (user_id, prefs)
  values (new.id, jsonb_build_object(
    'language', coalesce(nullif(new.raw_user_meta_data->>'language', ''), 'ar'),
    'notification_prefs', jsonb_build_object(
      'transactions', true,
      'security', true,
      'prices', true
    )
  ))
  on conflict (user_id) do nothing;

  return new;
end;
$$;

drop trigger if exists on_auth_user_created_madar on auth.users;
create trigger on_auth_user_created_madar
  after insert on auth.users
  for each row execute function public.handle_new_madar_user();

-- The welcome flow must know whether to ask for a password or send a code.
-- Only completed registrations count; an abandoned code step can continue.
create or replace function public.madar_email_status(p_email text)
returns jsonb
language sql
security definer
set search_path = public
stable
as $$
  select coalesce((
    select jsonb_build_object(
      'registered', registration_complete,
      'google_linked', google_linked
    )
    from public.profiles
    where email = lower(trim(p_email))
  ), jsonb_build_object('registered', false, 'google_linked', false));
$$;
revoke all on function public.madar_email_status(text) from public;
grant execute on function public.madar_email_status(text) to anon, authenticated;

create or replace function public.madar_complete_registration(
  p_referral_code text default '',
  p_language text default 'ar',
  p_google boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me public.profiles%rowtype;
  referrer public.profiles%rowtype;
  wanted text := upper(trim(coalesce(p_referral_code, '')));
begin
  if auth.uid() is null then
    raise exception 'SESSION_EXPIRED';
  end if;

  select * into me from public.profiles where id = auth.uid();
  if not found then raise exception 'PROFILE_NOT_FOUND'; end if;

  if wanted <> '' and not me.registration_complete then
    select * into referrer from public.profiles where referral_code = wanted;
    if not found then raise exception 'INVALID_REFERRAL'; end if;
    if referrer.id = me.id then raise exception 'INVALID_REFERRAL'; end if;
  end if;

  update public.profiles
  set registration_complete = true,
      google_linked = google_linked or coalesce(p_google, false),
      language = coalesce(nullif(p_language, ''), language),
      referred_by = case
        when referred_by is null and wanted <> '' and not registration_complete
          then referrer.id else referred_by end,
      updated_at = now()
  where id = me.id
  returning * into me;

  return to_jsonb(me);
end;
$$;
revoke all on function public.madar_complete_registration(text, text, boolean) from public;
grant execute on function public.madar_complete_registration(text, text, boolean) to authenticated;

-- A device token belongs to whoever is signed in on that device now.
create or replace function public.madar_register_push_token(
  p_push_token text,
  p_platform text default 'web',
  p_device_name text default '',
  p_language text default 'ar'
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null or trim(coalesce(p_push_token, '')) = '' then
    raise exception 'INVALID_TOKEN';
  end if;
  insert into public.push_tokens (user_id, push_token, platform, device_name, language, status, updated_at)
  values (auth.uid(), trim(p_push_token), coalesce(nullif(p_platform,''),'web'),
          left(coalesce(p_device_name,''), 120), coalesce(nullif(p_language,''),'ar'), 'active', now())
  on conflict (push_token) do update
    set user_id = excluded.user_id,
        platform = excluded.platform,
        device_name = excluded.device_name,
        language = excluded.language,
        status = 'active',
        updated_at = now();
end;
$$;
revoke all on function public.madar_register_push_token(text, text, text, text) from public;
grant execute on function public.madar_register_push_token(text, text, text, text) to authenticated;

-- Edge Functions run as service_role and need table privileges even though
-- RLS is bypassed for that role. Added 2026-12-29 after the first
-- check-price-alerts invocation returned permission denied.
grant select, insert, update, delete on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;

-- Deposit requests (2026-12-29, approved): a signed-in user may only create
-- their own pending deposit through this function. They cannot insert into
-- transactions directly, change status, or touch balances. The same TXID
-- cannot be submitted twice by the same user.
create unique index if not exists transactions_user_deposit_txid_uidx
  on public.transactions (user_id, lower(tx_hash))
  where type = 'deposit' and tx_hash <> '';

create or replace function public.madar_create_deposit(
  p_amount numeric,
  p_network text,
  p_tx_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  tx public.transactions%rowtype;
  clean_tx text := trim(coalesce(p_tx_hash, ''));
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;
  if p_amount is null or p_amount < 1 or p_amount > 100000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  if p_network not in ('TRC20', 'ERC20', 'BEP20') then
    raise exception 'INVALID_NETWORK';
  end if;
  if length(clean_tx) < 10 or length(clean_tx) > 128 then
    raise exception 'INVALID_TXID';
  end if;
  begin
    insert into public.transactions (user_id, type, asset_symbol, network, amount, status, tx_hash)
    values (auth.uid(), 'deposit', 'USDT', p_network, p_amount, 'pending', clean_tx)
    returning * into tx;
  exception when unique_violation then
    raise exception 'DUPLICATE_TXID';
  end;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (auth.uid(), 'deposit_pending', 'طلب إيداع',
          trim(to_char(tx.amount, 'FM999999999990.00')) || ' USDT · ' || tx.network,
          'wallet', 'deposit-pending:' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  return to_jsonb(tx);
end;
$$;
revoke all on function public.madar_create_deposit(numeric, text, text) from public;
grant execute on function public.madar_create_deposit(numeric, text, text) to authenticated;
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
    values (tx.user_id, 'deposit_approved', 'إيداع ناجح',
            amount_text || ' USDT · ' || tx.network, 'wallet',
            'deposit-approved:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  else
    update public.transactions
    set status = 'rejected', decided_at = now(), decided_by = admin_id
    where id = tx.id
    returning * into tx;

    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.user_id, 'deposit_rejected', 'فشل الإيداع',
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
-- Madar admin: independent admin email, no platform account (2026-12-30).
-- Owner's correction: administration signs in with the dedicated admin
-- email and an admin-only password. There is NO customer profile for the
-- admin email, and no platform account carries admin permission.
-- First sign-in (or password reset): a 6-digit code is emailed to the
-- admin address itself, then the owner sets the admin password.
-- Supersedes the profiles.is_admin mechanism in admin-deposits.sql.

create or replace function public.madar_admin_email()
returns text
language sql
immutable
as $$ select 'madarinvest.verify@gmail.com'::text $$;
revoke all on function public.madar_admin_email() from public, anon, authenticated;

-- The admin email never becomes a customer: no profile, no preferences.
create or replace function public.handle_new_madar_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  final_username text;
  final_referral text;
  display_name text;
begin
  if lower(coalesce(new.email, '')) = public.madar_admin_email() then
    return new;
  end if;

  -- Full name: Google account name, else the name tied to the email
  -- account. Never the madar + 4 digits username (full-name-source.sql).
  display_name := coalesce(
    nullif(trim(new.raw_user_meta_data->>'full_name'), ''),
    nullif(trim(new.raw_user_meta_data->>'name'), ''),
    nullif(split_part(lower(coalesce(new.email, '')), '@', 1), ''),
    ''
  );
  final_username := public.madar_generate_username(display_name);
  if lower(display_name) = lower(final_username)
     or display_name ~ '^madar[0-9]{4}$' then
    display_name := case
      when lower(split_part(lower(coalesce(new.email, '')), '@', 1)) <> lower(final_username)
      then split_part(lower(coalesce(new.email, '')), '@', 1)
      else ''
    end;
  end if;

  loop
    final_referral := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 8));
    exit when not exists (select 1 from public.profiles where referral_code = final_referral);
  end loop;

  insert into public.profiles (
    id, email, username, full_name, language, referral_code
  ) values (
    new.id,
    lower(new.email),
    final_username,
    display_name,
    coalesce(nullif(new.raw_user_meta_data->>'language', ''), 'ar'),
    final_referral
  )
  on conflict (id) do nothing;

  insert into public.user_preferences (user_id, prefs)
  values (new.id, jsonb_build_object(
    'language', coalesce(nullif(new.raw_user_meta_data->>'language', ''), 'ar'),
    'notification_prefs', jsonb_build_object(
      'transactions', true,
      'security', true,
      'prices', true
    )
  ))
  on conflict (user_id) do nothing;

  return new;
end;
$$;

-- The customer platform must not offer registration for the admin email.
create or replace function public.madar_email_status(p_email text)
returns jsonb
language sql
security definer
set search_path = public
stable
as $$
  select case
    when lower(trim(p_email)) = public.madar_admin_email()
      then jsonb_build_object('registered', true, 'google_linked', false)
    else coalesce((
      select jsonb_build_object(
        'registered', registration_complete,
        'google_linked', google_linked
      )
      from public.profiles
      where email = lower(trim(p_email))
    ), jsonb_build_object('registered', false, 'google_linked', false))
  end;
$$;
revoke all on function public.madar_email_status(text) from public;
grant execute on function public.madar_email_status(text) to anon, authenticated;

-- Admin permission is the verified admin email in the session token,
-- checked server-side on every admin call. Any other email is refused,
-- including every customer account.
create or replace function public.madar_require_admin()
returns uuid
language plpgsql
security definer
set search_path = public
stable
as $$
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;
  if lower(coalesce(auth.jwt() ->> 'email', '')) <> public.madar_admin_email() then
    raise exception 'NOT_ADMIN';
  end if;
  return auth.uid();
end;
$$;
revoke all on function public.madar_require_admin() from public, anon, authenticated;

-- decided_by now holds the admin auth id, which has no customer profile.
alter table public.transactions
  drop constraint if exists transactions_decided_by_fkey;

-- Remove the superseded per-account admin flag entirely.
drop index if exists public.profiles_one_admin_uidx;
alter table public.profiles drop column if exists is_admin;

-- New-deposit alerts reach the owner's phone through the platform account
-- he already uses there. That account is only an alert recipient: it has
-- no admin permission and cannot open the admin panel. Exactly one such
-- recipient may exist. Every alert is also recorded in admin_alerts.
alter table public.profiles
  add column if not exists admin_alerts boolean not null default false;
create unique index if not exists profiles_one_admin_alerts_uidx
  on public.profiles (admin_alerts) where admin_alerts;

create table if not exists public.admin_alerts (
  id uuid primary key default gen_random_uuid(),
  transaction_id uuid not null unique references public.transactions(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.admin_alerts enable row level security;
revoke all on public.admin_alerts from public, anon, authenticated;

create or replace function public.madar_notify_admin_new_deposit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  recipient_id uuid;
  uname text;
begin
  insert into public.admin_alerts (transaction_id)
  values (new.id)
  on conflict (transaction_id) do nothing;

  select id into recipient_id from public.profiles where admin_alerts limit 1;
  if recipient_id is null then return new; end if;
  select username into uname from public.profiles where id = new.user_id;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (recipient_id, 'deposit_new', 'طلب إيداع جديد',
          coalesce(uname, '') || ' · ' ||
          trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT · ' || new.network,
          'admin', 'deposit-new:' || new.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  return new;
end;
$$;
revoke all on function public.madar_notify_admin_new_deposit() from public, anon, authenticated;

-- Point alerts at the owner's existing phone account (the profile holding
-- the active Android push token) when no recipient is set yet.
update public.profiles
set admin_alerts = true
where id = (
  select user_id from public.push_tokens
  where status = 'active' and platform = 'android'
  order by created_at asc
  limit 1
)
and not exists (select 1 from public.profiles where admin_alerts);
-- Madar admin: password-only sign-in, like the FXMT admin model
-- (2026-12-30, owner's correction). No email sign-in, no platform
-- account. The owner sets the admin password himself on first use:
-- ownership is proven once with a 6-digit code emailed to the admin
-- address (never through chat), the password is stored only as a
-- bcrypt hash, and every later sign-in is password only, verified
-- server-side with rate limiting. Sessions are random tokens stored
-- hashed. Supersedes the email sign-in in admin-email.sql; the admin
-- email guard there (no customer profile for the admin address) stays.

create table if not exists public.admin_auth (
  id int primary key check (id = 1),
  password_hash text,
  updated_at timestamptz not null default now()
);
insert into public.admin_auth (id) values (1) on conflict (id) do nothing;
alter table public.admin_auth enable row level security;
revoke all on public.admin_auth from public, anon, authenticated;

create table if not exists public.admin_sessions (
  token_hash text primary key,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
alter table public.admin_sessions enable row level security;
revoke all on public.admin_sessions from public, anon, authenticated;

create table if not exists public.admin_login_attempts (
  id bigint generated always as identity primary key,
  success boolean not null,
  created_at timestamptz not null default now()
);
alter table public.admin_login_attempts enable row level security;
revoke all on public.admin_login_attempts from public, anon, authenticated;

create table if not exists public.admin_push_tokens (
  push_token text primary key,
  platform text not null default 'android',
  language text not null default 'ar',
  status text not null default 'active',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.admin_push_tokens enable row level security;
revoke all on public.admin_push_tokens from public, anon, authenticated;

create or replace function public.madar_admin_status()
returns jsonb
language sql
security definer
set search_path = public, extensions
stable
as $$
  select jsonb_build_object(
    'password_set', exists (
      select 1 from public.admin_auth where id = 1 and password_hash is not null
    )
  );
$$;
revoke all on function public.madar_admin_status() from public;
grant execute on function public.madar_admin_status() to anon, authenticated;

-- First setup / forgotten password: caller must hold a fresh session
-- proven by the code emailed to the admin address. The temporary auth
-- user is deleted here, so nothing email-based remains afterwards.
create or replace function public.madar_admin_set_password(p_password text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  token text;
begin
  if auth.uid() is null
     or lower(coalesce(auth.jwt() ->> 'email', '')) <> public.madar_admin_email() then
    raise exception 'NOT_ADMIN';
  end if;
  if length(coalesce(p_password, '')) < 8 then
    raise exception 'PASSWORD_TOO_SHORT';
  end if;

  update public.admin_auth
  set password_hash = crypt(p_password, gen_salt('bf', 10)), updated_at = now()
  where id = 1;

  delete from public.admin_sessions where true;
  delete from public.admin_login_attempts where true;
  delete from auth.users where id = auth.uid();

  token := encode(gen_random_bytes(32), 'hex');
  insert into public.admin_sessions (token_hash, expires_at)
  values (encode(digest(token, 'sha256'), 'hex'), now() + interval '30 days');
  return jsonb_build_object('ok', true, 'admin_token', token);
end;
$$;
revoke all on function public.madar_admin_set_password(text) from public, anon;
grant execute on function public.madar_admin_set_password(text) to authenticated;

-- Password-only sign-in, verified server-side. Ten failures inside
-- fifteen minutes lock further attempts until the window passes.
create or replace function public.madar_admin_login(p_password text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  stored text;
  failures int;
  token text;
begin
  select password_hash into stored from public.admin_auth where id = 1;
  if stored is null then raise exception 'PASSWORD_NOT_SET'; end if;

  select count(*) into failures
  from public.admin_login_attempts
  where not success and created_at > now() - interval '15 minutes';
  if failures >= 10 then raise exception 'TOO_MANY_ATTEMPTS'; end if;

  if crypt(coalesce(p_password, ''), stored) <> stored then
    insert into public.admin_login_attempts (success) values (false);
    raise exception 'WRONG_PASSWORD';
  end if;

  insert into public.admin_login_attempts (success) values (true);
  delete from public.admin_sessions where expires_at < now();
  token := encode(gen_random_bytes(32), 'hex');
  insert into public.admin_sessions (token_hash, expires_at)
  values (encode(digest(token, 'sha256'), 'hex'), now() + interval '30 days');
  return jsonb_build_object('ok', true, 'admin_token', token);
end;
$$;
revoke all on function public.madar_admin_login(text) from public;
grant execute on function public.madar_admin_login(text) to anon, authenticated;

create or replace function public.madar_require_admin_token(p_token text)
returns void
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
begin
  if coalesce(p_token, '') = '' or not exists (
    select 1 from public.admin_sessions
    where token_hash = encode(digest(p_token, 'sha256'), 'hex')
      and expires_at > now()
  ) then
    raise exception 'NOT_ADMIN';
  end if;
end;
$$;
revoke all on function public.madar_require_admin_token(text) from public, anon, authenticated;

create or replace function public.madar_admin_logout(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  delete from public.admin_sessions
  where token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex');
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.madar_admin_logout(text) from public;
grant execute on function public.madar_admin_logout(text) to anon, authenticated;

create or replace function public.madar_admin_register_push(
  p_token text, p_push_token text, p_language text default 'ar'
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform public.madar_require_admin_token(p_token);
  if length(coalesce(p_push_token, '')) < 20 then
    raise exception 'BAD_PUSH_TOKEN';
  end if;
  insert into public.admin_push_tokens (push_token, language)
  values (p_push_token, coalesce(nullif(p_language, ''), 'ar'))
  on conflict (push_token) do update
    set status = 'active', language = excluded.language, updated_at = now();
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.madar_admin_register_push(text, text, text) from public;
grant execute on function public.madar_admin_register_push(text, text, text) to anon, authenticated;

-- Deposit list/decision now take the admin session token instead of a
-- platform account session.
drop function if exists public.madar_admin_deposits();
create or replace function public.madar_admin_deposits(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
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
revoke all on function public.madar_admin_deposits(text) from public;
grant execute on function public.madar_admin_deposits(text) to anon, authenticated;

drop function if exists public.madar_admin_decide_deposit(uuid, boolean);
create or replace function public.madar_admin_decide_deposit(
  p_token text,
  p_id uuid,
  p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  tx public.transactions%rowtype;
  amount_text text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into tx from public.transactions
  where id = p_id and type = 'deposit'
  for update;
  if not found then raise exception 'DEPOSIT_NOT_FOUND'; end if;
  if tx.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  amount_text := trim(to_char(tx.amount, 'FM999999999990.00'));

  if p_approve then
    update public.transactions
    set status = 'completed', confirmed_at = now(), decided_at = now(),
        decided_by = null
    where id = tx.id
    returning * into tx;

    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();

    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.user_id, 'deposit_approved', 'إيداع ناجح',
            amount_text || ' USDT · ' || tx.network, 'wallet',
            'deposit-approved:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  else
    update public.transactions
    set status = 'rejected', decided_at = now(), decided_by = null
    where id = tx.id
    returning * into tx;

    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.user_id, 'deposit_rejected', 'فشل الإيداع',
            amount_text || ' USDT · ' || tx.network, 'wallet',
            'deposit-rejected:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_deposit(text, uuid, boolean) from public;
grant execute on function public.madar_admin_decide_deposit(text, uuid, boolean) to anon, authenticated;

-- 2026-12-30 fix: admin tables were created after the blanket
-- service_role grant above, so send-push (service_role via REST) got
-- 403 on admin_push_tokens and the new-deposit alert never sent, yet
-- was marked sent. Grant explicitly and track push attempts so a
-- failed send is retried by the sweep instead of closed.
grant select, insert, update, delete on
  public.admin_auth, public.admin_sessions, public.admin_login_attempts,
  public.admin_push_tokens, public.admin_alerts
  to service_role;
alter table public.notifications
  add column if not exists push_attempts integer not null default 0;

-- Queued sharp price notifications (owner rule 2026-12-31): when two or
-- more big coins (BTC, GOLD(XAU)/PAXG, ETH, SOL) move sharply together
-- (>=3% in an hour, 3x their normal 1% threshold), up to three
-- notifications go out spaced one minute apart. Extras wait here; at
-- send time check-price-alerts recomputes price/percentage from live
-- data and deletes the row unsent if the sharp move no longer holds.
-- Service-role only: RLS on, no client policies or grants.
create table if not exists public.price_notification_queue (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  symbol text not null,
  direction smallint not null check (direction in (-1, 1)),
  send_after timestamptz not null,
  created_at timestamptz not null default now()
);
create index if not exists price_notification_queue_due_idx
  on public.price_notification_queue(send_after);
alter table public.price_notification_queue enable row level security;
revoke all on public.price_notification_queue from public, anon, authenticated;
grant select, insert, delete on public.price_notification_queue to service_role;
-- Database usage for the Madar admin panel (2026-12-31).
-- Real size from PostgreSQL itself; admin session token required,
-- so customers cannot read it and no secret key is exposed.
create or replace function public.madar_admin_db_size(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  used_bytes bigint;
  limit_bytes constant bigint := 500 * 1000 * 1000; -- free-plan 500 MB
begin
  perform public.madar_require_admin_token(p_token);
  used_bytes := pg_database_size(current_database());
  return jsonb_build_object(
    'ok', true,
    'used_bytes', used_bytes,
    'limit_bytes', limit_bytes,
    'used_mb', round(used_bytes / 1000000.0, 2),
    'remaining_mb', round(greatest(limit_bytes - used_bytes, 0) / 1000000.0, 2),
    'percent', round(used_bytes * 100.0 / limit_bytes, 2),
    'checked_at', now()
  );
end;
$$;
revoke all on function public.madar_admin_db_size(text) from public;
grant execute on function public.madar_admin_db_size(text) to anon, authenticated;

-- Madar admin: quick stats, segmented admin messages, and prepared
-- withdrawal/transfer decisions (owner-approved 2026-12-31).
-- Withdrawal/transfer are NOT enabled in the customer platform yet;
-- this only prepares the admin side and the decision rules so they
-- work the moment the platform enables them. Money rule unchanged:
-- nothing completes before the owner's approval, each decision is
-- atomic and once-only, and the bell + external push reflect it.
--
-- Prepared balance rules (to be matched by the platform when it
-- enables withdrawal/transfer): the amount is deducted/reserved from
-- the sender at request creation. Approval of a withdrawal therefore
-- moves no balance (the owner sends externally, then approves);
-- rejection refunds the sender. Approval of a transfer credits the
-- recipient; rejection refunds the sender.

alter table public.transactions
  add column if not exists counterparty_user_id uuid
    references public.profiles(id) on delete set null,
  add column if not exists destination_address text not null default '';

-- Quick stats for the admin panel. Admin session token required.
create or replace function public.madar_admin_stats(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  used_bytes bigint;
  limit_bytes constant bigint := 500 * 1000 * 1000; -- free-plan 500 MB
begin
  perform public.madar_require_admin_token(p_token);
  used_bytes := pg_database_size(current_database());
  return jsonb_build_object(
    'ok', true,
    'db_used_mb', round(used_bytes / 1000000.0, 1),
    'db_remaining_mb', round(greatest(limit_bytes - used_bytes, 0) / 1000000.0, 1),
    'db_limit_mb', 500,
    'db_percent', round(used_bytes * 100.0 / limit_bytes, 1),
    'users_total', (select count(*) from public.profiles
                     where registration_complete),
    'users_today', (select count(*) from public.profiles
                     where registration_complete
                       and created_at >= date_trunc('day',
                             now() at time zone 'Asia/Damascus')
                             at time zone 'Asia/Damascus'),
    'pending_deposits', (select count(*) from public.transactions
                          where type = 'deposit' and status = 'pending'),
    'pending_withdrawals', (select count(*) from public.transactions
                             where type in ('withdraw', 'withdrawal')
                               and status = 'pending'),
    'pending_transfers', (select count(*) from public.transactions
                           where type = 'transfer' and status = 'pending'),
    'checked_at', now()
  );
end;
$$;
revoke all on function public.madar_admin_stats(text) from public;
grant execute on function public.madar_admin_stats(text) to anon, authenticated;

-- Audience for one segment. Internal helper: no client grant.
create or replace function public.madar_admin_segment_users(p_segment text)
returns setof uuid
language sql
security definer
set search_path = public
stable
as $$
  select p.id
  from public.profiles p
  where p.registration_complete
    and case p_segment
      when 'all' then true
      when 'verified' then p.kyc_status in ('verified', 'approved', 'completed')
      when 'deposited' then exists (
        select 1 from public.transactions t
        where t.user_id = p.id and t.type = 'deposit'
          and t.status = 'completed')
      when 'not_deposited' then not exists (
        select 1 from public.transactions t
        where t.user_id = p.id and t.type = 'deposit'
          and t.status = 'completed')
      when 'new_7d' then p.created_at >= now() - interval '7 days'
      else false
    end;
$$;
revoke all on function public.madar_admin_segment_users(text)
  from public, anon, authenticated;

-- How many users a segment message would reach, before sending.
create or replace function public.madar_admin_audience(
  p_token text, p_segment text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
begin
  perform public.madar_require_admin_token(p_token);
  if p_segment not in ('all', 'verified', 'deposited', 'not_deposited', 'new_7d') then
    raise exception 'BAD_SEGMENT';
  end if;
  return jsonb_build_object(
    'ok', true,
    'segment', p_segment,
    'recipients', (select count(*) from public.madar_admin_segment_users(p_segment))
  );
end;
$$;
revoke all on function public.madar_admin_audience(text, text) from public;
grant execute on function public.madar_admin_audience(text, text)
  to anon, authenticated;

-- Send one short admin message to a segment: one bell row per user
-- (type admin_message, 30-day system retention) and the external push
-- fires from the notification trigger through send-push, exactly once
-- per row. Returns the batch id so delivery can be checked.
create or replace function public.madar_admin_send_message(
  p_token text, p_segment text, p_title text, p_body text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  batch uuid := gen_random_uuid();
  title text := trim(coalesce(p_title, ''));
  body text := trim(coalesce(p_body, ''));
  n integer;
begin
  perform public.madar_require_admin_token(p_token);
  if p_segment not in ('all', 'verified', 'deposited', 'not_deposited', 'new_7d') then
    raise exception 'BAD_SEGMENT';
  end if;
  if length(title) < 1 or length(title) > 60 then
    raise exception 'BAD_TITLE';
  end if;
  if length(body) < 1 or length(body) > 200 then
    raise exception 'BAD_BODY';
  end if;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  select u, 'admin_message', title, body, 'home',
         'admin-msg:' || batch || ':' || u
  from public.madar_admin_segment_users(p_segment) as u
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object(
    'ok', true, 'batch_id', batch, 'segment', p_segment, 'recipients', n
  );
end;
$$;
revoke all on function public.madar_admin_send_message(text, text, text, text)
  from public;
grant execute on function public.madar_admin_send_message(text, text, text, text)
  to anon, authenticated;

-- Delivery of one sent batch: bell rows created, external pushes
-- accepted by FCM, still in flight, and users with no device token.
create or replace function public.madar_admin_message_status(
  p_token text, p_batch uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
begin
  perform public.madar_require_admin_token(p_token);
  return (
    select jsonb_build_object(
      'ok', true,
      'recipients', count(*),
      'push_accepted', count(*) filter (
        where push_result like 'fcm_accepted:%'
          and push_result not like 'fcm_accepted:0/%'),
      'push_no_device', count(*) filter (where push_result = 'no_tokens'),
      'push_pending', count(*) filter (where push_sent_at is null)
    )
    from public.notifications
    where dedupe_key like 'admin-msg:' || p_batch || ':%'
  );
end;
$$;
revoke all on function public.madar_admin_message_status(text, uuid) from public;
grant execute on function public.madar_admin_message_status(text, uuid)
  to anon, authenticated;

-- Unified money requests for the admin pending/history lists:
-- deposit + withdrawal + transfer in one place.
create or replace function public.madar_admin_money_requests(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result
  from (
    select t.id, t.type, t.user_id, p.username, p.email, t.asset_symbol,
           t.network, t.amount, t.status, t.tx_hash, t.created_at,
           t.decided_at, t.destination_address,
           cp.username as counterparty_username
    from public.transactions t
    join public.profiles p on p.id = t.user_id
    left join public.profiles cp on cp.id = t.counterparty_user_id
    where t.type in ('deposit', 'withdraw', 'withdrawal', 'transfer')
    order by (t.status = 'pending') desc, t.created_at desc
    limit 200
  ) d;
  return jsonb_build_object('ok', true, 'requests', result);
end;
$$;
revoke all on function public.madar_admin_money_requests(text) from public;
grant execute on function public.madar_admin_money_requests(text)
  to anon, authenticated;

-- One decision entry for every money type. Deposit keeps its exact
-- existing behaviour; withdrawal/transfer follow the prepared rules
-- at the top of this file. Atomic and once-only for all three.
create or replace function public.madar_admin_decide_money(
  p_token text, p_id uuid, p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  tx public.transactions%rowtype;
  amount_text text;
  kind text;
  ntype text;
  ntitle text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into tx from public.transactions
  where id = p_id
    and type in ('deposit', 'withdraw', 'withdrawal', 'transfer')
  for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if tx.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  kind := case when tx.type in ('withdraw', 'withdrawal')
               then 'withdrawal' else tx.type end;
  amount_text := trim(to_char(tx.amount, 'FM999999999990.00'));

  update public.transactions
  set status = case when p_approve then 'completed' else 'rejected' end,
      confirmed_at = case when p_approve then now() else confirmed_at end,
      decided_at = now(), decided_by = null
  where id = tx.id
  returning * into tx;

  if kind = 'deposit' and p_approve then
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  elsif kind = 'transfer' and p_approve then
    if tx.counterparty_user_id is null then
      raise exception 'TRANSFER_NO_RECIPIENT';
    end if;
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.counterparty_user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  elsif kind in ('withdrawal', 'transfer') and not p_approve then
    -- Refund the amount reserved at request creation.
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  end if;
  -- Withdrawal approval moves no balance: it was reserved at request
  -- creation and the owner sends externally before approving.

  ntype := kind || case when p_approve then '_approved' else '_rejected' end;
  ntitle := case ntype
    when 'deposit_approved' then 'إيداع ناجح'
    when 'deposit_rejected' then 'فشل الإيداع'
    when 'withdrawal_approved' then 'سحب ناجح'
    when 'withdrawal_rejected' then 'فشل السحب'
    when 'transfer_approved' then 'تحويل ناجح'
    when 'transfer_rejected' then 'فشل التحويل'
  end;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (tx.user_id, ntype, ntitle,
          amount_text || ' USDT' ||
            case when coalesce(tx.network, '') <> ''
                 then ' · ' || tx.network else '' end,
          'wallet', kind || '-' ||
            case when p_approve then 'approved' else 'rejected' end ||
            ':' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  if kind = 'transfer' and p_approve and tx.counterparty_user_id is not null then
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.counterparty_user_id, 'transfer_approved', 'تحويل ناجح',
            amount_text || ' USDT', 'wallet',
            'transfer-approved-in:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_money(text, uuid, boolean)
  from public;
grant execute on function public.madar_admin_decide_money(text, uuid, boolean)
  to anon, authenticated;

-- Prepared request alerts for withdrawal/transfer (no such rows can be
-- created until the platform enables them): the user gets a bell-only
-- "قيد المراجعة" row, the admin gets the external alert — the owner's
-- routing rule. Deposit keeps its existing trigger.
create or replace function public.madar_notify_new_money_request()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  recipient_id uuid;
  uname text;
  kind text := case when new.type in ('withdraw', 'withdrawal')
                    then 'withdrawal' else 'transfer' end;
begin
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (new.user_id, kind || '_pending', 'قيد المراجعة',
          trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT' ||
            case when coalesce(new.network, '') <> ''
                 then ' · ' || new.network else '' end,
          'wallet', kind || '-pending:' || new.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  insert into public.admin_alerts (transaction_id)
  values (new.id)
  on conflict (transaction_id) do nothing;

  select id into recipient_id from public.profiles where admin_alerts limit 1;
  if recipient_id is null then return new; end if;
  select username into uname from public.profiles where id = new.user_id;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (recipient_id, kind || '_new',
          case when kind = 'withdrawal'
               then 'طلب سحب جديد' else 'طلب تحويل جديد' end,
          coalesce(uname, '') || ' · ' ||
          trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT' ||
            case when coalesce(new.network, '') <> ''
                 then ' · ' || new.network else '' end,
          'admin', kind || '-new:' || new.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  return new;
end;
$$;
revoke all on function public.madar_notify_new_money_request()
  from public, anon, authenticated;

drop trigger if exists on_money_request_created_notify_admin
  on public.transactions;
create trigger on_money_request_created_notify_admin
  after insert on public.transactions
  for each row
  when (new.type in ('withdraw', 'withdrawal', 'transfer')
        and new.status = 'pending')
  execute function public.madar_notify_new_money_request();

-- External push now also fires for admin messages and for the
-- withdrawal/transfer decisions and new-request admin alerts.
-- Bell-only rows (deposit_pending / withdrawal_pending /
-- transfer_pending / price_alert) never fire here.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type in (
    'deposit_new', 'deposit_approved', 'deposit_rejected',
    'withdrawal_new', 'withdrawal_approved', 'withdrawal_rejected',
    'transfer_new', 'transfer_approved', 'transfer_rejected',
    'admin_message'))
  execute function public.madar_fire_deposit_push();

-- Madar withdrawal + internal transfer enabled in the customer platform
-- (owner-approved 2026-12-31). Same money rules as prepared in
-- admin-stats-messages.sql: the amount is reserved (deducted from the
-- available balance) at request creation, the request stays pending,
-- and nothing shows completed before the owner's approval in admin.
-- Withdrawal approval moves no available balance (owner sends
-- externally, then approves); rejection refunds. Transfer approval
-- credits the recipient; rejection refunds the sender. Reserved
-- amounts are released on either decision.
--
-- Owner rule (2026-12-31): a transfer to a wrong / non-existent
-- username must not proceed at all — the recipient is verified BEFORE
-- any reservation or deduction, and nothing is deducted on failure.

-- Recipient check for the transfer screen, before any money moves.
create or replace function public.madar_check_transfer_recipient(
  p_username text
)
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $$
declare
  wanted text := lower(trim(regexp_replace(coalesce(p_username, ''), '^@', '')));
  found_user public.profiles%rowtype;
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;
  if wanted = '' then
    return jsonb_build_object('ok', true, 'exists', false, 'is_self', false);
  end if;
  select * into found_user from public.profiles
  where lower(username) = wanted and registration_complete;
  if not found then
    return jsonb_build_object('ok', true, 'exists', false, 'is_self', false);
  end if;
  return jsonb_build_object(
    'ok', true, 'exists', true,
    'is_self', found_user.id = auth.uid(),
    'username', found_user.username
  );
end;
$$;
revoke all on function public.madar_check_transfer_recipient(text) from public;
grant execute on function public.madar_check_transfer_recipient(text)
  to authenticated;

-- Withdrawal request: amount reserved at creation, pending until the
-- owner approves in admin. The pending bell row and the external
-- admin alert fire from the existing trigger on transactions.
create or replace function public.madar_create_withdrawal(
  p_amount numeric,
  p_network text,
  p_address text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  tx public.transactions%rowtype;
  bal public.balances%rowtype;
  clean_address text := trim(coalesce(p_address, ''));
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;
  if p_amount is null or p_amount < 1 or p_amount > 100000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  if p_network not in ('TRC20', 'ERC20', 'BEP20') then
    raise exception 'INVALID_NETWORK';
  end if;
  if p_network = 'TRC20' then
    if clean_address !~ '^T[1-9A-HJ-NP-Za-km-z]{33}$' then
      raise exception 'INVALID_ADDRESS';
    end if;
  else
    if clean_address !~ '^0x[0-9a-fA-F]{40}$' then
      raise exception 'INVALID_ADDRESS';
    end if;
  end if;

  select * into bal from public.balances
  where user_id = auth.uid() and asset_symbol = 'USDT'
  for update;
  if not found or bal.available_amount < p_amount then
    raise exception 'INSUFFICIENT_BALANCE';
  end if;

  update public.balances
  set available_amount = available_amount - p_amount,
      reserved_amount = reserved_amount + p_amount,
      updated_at = now()
  where user_id = auth.uid() and asset_symbol = 'USDT';

  insert into public.transactions
    (user_id, type, asset_symbol, network, amount, status, destination_address)
  values
    (auth.uid(), 'withdrawal', 'USDT', p_network, p_amount, 'pending', clean_address)
  returning * into tx;

  return to_jsonb(tx);
end;
$$;
revoke all on function public.madar_create_withdrawal(numeric, text, text)
  from public;
grant execute on function public.madar_create_withdrawal(numeric, text, text)
  to authenticated;

-- Internal transfer request to another user by username. The
-- recipient is verified first: a wrong or non-existent username (or
-- the sender themself) stops the transfer before any reservation or
-- deduction. Amount reserved at creation, pending until approval.
create or replace function public.madar_create_transfer(
  p_amount numeric,
  p_username text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  tx public.transactions%rowtype;
  bal public.balances%rowtype;
  recipient public.profiles%rowtype;
  wanted text := lower(trim(regexp_replace(coalesce(p_username, ''), '^@', '')));
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;

  -- Recipient first: nothing is reserved or deducted for a wrong,
  -- non-existent, or self username.
  if wanted = '' then raise exception 'USER_NOT_FOUND'; end if;
  select * into recipient from public.profiles
  where lower(username) = wanted and registration_complete;
  if not found then raise exception 'USER_NOT_FOUND'; end if;
  if recipient.id = auth.uid() then raise exception 'TRANSFER_TO_SELF'; end if;

  if p_amount is null or p_amount < 1 or p_amount > 100000 then
    raise exception 'INVALID_AMOUNT';
  end if;

  select * into bal from public.balances
  where user_id = auth.uid() and asset_symbol = 'USDT'
  for update;
  if not found or bal.available_amount < p_amount then
    raise exception 'INSUFFICIENT_BALANCE';
  end if;

  update public.balances
  set available_amount = available_amount - p_amount,
      reserved_amount = reserved_amount + p_amount,
      updated_at = now()
  where user_id = auth.uid() and asset_symbol = 'USDT';

  insert into public.transactions
    (user_id, type, asset_symbol, network, amount, status, counterparty_user_id)
  values
    (auth.uid(), 'transfer', 'USDT', '', p_amount, 'pending', recipient.id)
  returning * into tx;

  return to_jsonb(tx);
end;
$$;
revoke all on function public.madar_create_transfer(numeric, text) from public;
grant execute on function public.madar_create_transfer(numeric, text)
  to authenticated;

-- Decision: same as prepared, plus releasing the reserved amount on
-- either decision so reserved balances never stay stuck.
create or replace function public.madar_admin_decide_money(
  p_token text, p_id uuid, p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  tx public.transactions%rowtype;
  amount_text text;
  kind text;
  ntype text;
  ntitle text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into tx from public.transactions
  where id = p_id
    and type in ('deposit', 'withdraw', 'withdrawal', 'transfer')
  for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if tx.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  kind := case when tx.type in ('withdraw', 'withdrawal')
               then 'withdrawal' else tx.type end;
  amount_text := trim(to_char(tx.amount, 'FM999999999990.00'));

  if kind = 'transfer' and p_approve and tx.counterparty_user_id is null then
    raise exception 'TRANSFER_NO_RECIPIENT';
  end if;

  update public.transactions
  set status = case when p_approve then 'completed' else 'rejected' end,
      confirmed_at = case when p_approve then now() else confirmed_at end,
      decided_at = now(), decided_by = null
  where id = tx.id
  returning * into tx;

  if kind = 'deposit' and p_approve then
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  elsif kind in ('withdrawal', 'transfer') then
    -- Release the reservation made at request creation.
    update public.balances
    set reserved_amount = greatest(reserved_amount - tx.amount, 0),
        updated_at = now()
    where user_id = tx.user_id and asset_symbol = 'USDT';
    if kind = 'transfer' and p_approve then
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.counterparty_user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    elsif not p_approve then
      -- Refund the reserved amount to the sender.
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    end if;
    -- Withdrawal approval moves no available balance: it was reserved
    -- at request creation and the owner sends externally first.
  end if;

  ntype := kind || case when p_approve then '_approved' else '_rejected' end;
  ntitle := case ntype
    when 'deposit_approved' then 'إيداع ناجح'
    when 'deposit_rejected' then 'فشل الإيداع'
    when 'withdrawal_approved' then 'سحب ناجح'
    when 'withdrawal_rejected' then 'فشل السحب'
    when 'transfer_approved' then 'تحويل ناجح'
    when 'transfer_rejected' then 'فشل التحويل'
  end;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (tx.user_id, ntype, ntitle,
          amount_text || ' USDT' ||
            case when coalesce(tx.network, '') <> ''
                 then ' · ' || tx.network else '' end,
          'wallet', kind || '-' ||
            case when p_approve then 'approved' else 'rejected' end ||
            ':' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  if kind = 'transfer' and p_approve and tx.counterparty_user_id is not null then
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.counterparty_user_id, 'transfer_approved', 'تحويل ناجح',
            amount_text || ' USDT', 'wallet',
            'transfer-approved-in:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_money(text, uuid, boolean)
  from public;
grant execute on function public.madar_admin_decide_money(text, uuid, boolean)
  to anon, authenticated;

-- Full name source (2026-12-31, see supabase/full-name-source.sql):
-- Google account name, else the name tied to the email account; never
-- the madar + 4 digits username. The definitions in that file are the
-- current ones for handle_new_madar_user and
-- madar_complete_registration, including repair of existing accounts.
-- Madar internal transfer: the recipient is notified at request
-- creation (owner order 2026-12-31). The recipient gets a bell row
-- plus an external push saying the transfer is being processed, and
-- the pending transfer shows in their wallet history — with NO
-- amount credited before the owner's approval in admin. On the
-- decision the recipient gets the approved/rejected notification and
-- the history row updates to its final status. Sender and admin
-- routing are unchanged.

-- Wallet history: a user reads their own transactions AND transfers
-- addressed to them (counterparty), so a pending incoming transfer
-- is visible to the recipient before any decision.
drop policy if exists "own transactions read" on public.transactions;
create policy "own transactions read" on public.transactions
  for select to authenticated
  using (user_id = auth.uid() or counterparty_user_id = auth.uid());

-- New money request alerts: sender bell-only «قيد المراجعة», admin
-- external, and — for transfers — the recipient gets
-- «تحويل قيد المعالجة» in the bell with an external push (the push
-- trigger below includes transfer_pending_in). The recipient row is
-- inserted before the admin lookup so it never depends on an admin
-- recipient existing.
create or replace function public.madar_notify_new_money_request()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  recipient_id uuid;
  uname text;
  kind text := case when new.type in ('withdraw', 'withdrawal')
                    then 'withdrawal' else 'transfer' end;
begin
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (new.user_id, kind || '_pending', 'قيد المراجعة',
          trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT' ||
            case when coalesce(new.network, '') <> ''
                 then ' · ' || new.network else '' end,
          'wallet', kind || '-pending:' || new.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  if kind = 'transfer' and new.counterparty_user_id is not null then
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (new.counterparty_user_id, 'transfer_pending_in',
            'تحويل قيد المعالجة',
            trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT',
            'transactions:' || new.id,
            'transfer-pending-in:' || new.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

  insert into public.admin_alerts (transaction_id)
  values (new.id)
  on conflict (transaction_id) do nothing;

  select id into recipient_id from public.profiles where admin_alerts limit 1;
  if recipient_id is null then return new; end if;
  select username into uname from public.profiles where id = new.user_id;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (recipient_id, kind || '_new',
          case when kind = 'withdrawal'
               then 'طلب سحب جديد' else 'طلب تحويل جديد' end,
          coalesce(uname, '') || ' · ' ||
          trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT' ||
            case when coalesce(new.network, '') <> ''
                 then ' · ' || new.network else '' end,
          'admin', kind || '-new:' || new.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  return new;
end;
$$;
revoke all on function public.madar_notify_new_money_request()
  from public, anon, authenticated;

-- External push also fires for the recipient's pending-transfer
-- notice and for the recipient's rejected notice. Bell-only rows
-- (deposit_pending / withdrawal_pending / transfer_pending /
-- price_alert) still never fire here.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type in (
    'deposit_new', 'deposit_approved', 'deposit_rejected',
    'withdrawal_new', 'withdrawal_approved', 'withdrawal_rejected',
    'transfer_new', 'transfer_approved', 'transfer_rejected',
    'transfer_pending_in', 'transfer_rejected_in',
    'admin_message'))
  execute function public.madar_fire_deposit_push();

-- Decision: same as withdraw-transfer.sql, plus the recipient is
-- notified on BOTH outcomes (approved credits them as before;
-- rejected tells them the transfer was not accepted, nothing was
-- credited, and the sender is refunded as before).
create or replace function public.madar_admin_decide_money(
  p_token text, p_id uuid, p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  tx public.transactions%rowtype;
  amount_text text;
  kind text;
  ntype text;
  ntitle text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into tx from public.transactions
  where id = p_id
    and type in ('deposit', 'withdraw', 'withdrawal', 'transfer')
  for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if tx.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  kind := case when tx.type in ('withdraw', 'withdrawal')
               then 'withdrawal' else tx.type end;
  amount_text := trim(to_char(tx.amount, 'FM999999999990.00'));

  if kind = 'transfer' and p_approve and tx.counterparty_user_id is null then
    raise exception 'TRANSFER_NO_RECIPIENT';
  end if;

  update public.transactions
  set status = case when p_approve then 'completed' else 'rejected' end,
      confirmed_at = case when p_approve then now() else confirmed_at end,
      decided_at = now(), decided_by = null
  where id = tx.id
  returning * into tx;

  if kind = 'deposit' and p_approve then
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  elsif kind in ('withdrawal', 'transfer') then
    update public.balances
    set reserved_amount = greatest(reserved_amount - tx.amount, 0),
        updated_at = now()
    where user_id = tx.user_id and asset_symbol = 'USDT';
    if kind = 'transfer' and p_approve then
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.counterparty_user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    elsif not p_approve then
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    end if;
  end if;

  ntype := kind || case when p_approve then '_approved' else '_rejected' end;
  ntitle := case ntype
    when 'deposit_approved' then 'إيداع ناجح'
    when 'deposit_rejected' then 'فشل الإيداع'
    when 'withdrawal_approved' then 'سحب ناجح'
    when 'withdrawal_rejected' then 'فشل السحب'
    when 'transfer_approved' then 'تحويل ناجح'
    when 'transfer_rejected' then 'فشل التحويل'
  end;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (tx.user_id, ntype, ntitle,
          amount_text || ' USDT' ||
            case when coalesce(tx.network, '') <> ''
                 then ' · ' || tx.network else '' end,
          'wallet', kind || '-' ||
            case when p_approve then 'approved' else 'rejected' end ||
            ':' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  if kind = 'transfer' and tx.counterparty_user_id is not null then
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.counterparty_user_id,
            case when p_approve then 'transfer_approved'
                 else 'transfer_rejected_in' end,
            case when p_approve then 'تحويل ناجح' else 'فشل التحويل' end,
            amount_text || ' USDT', 'transactions:' || tx.id,
            case when p_approve then 'transfer-approved-in:'
                 else 'transfer-rejected-in:' end || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_money(text, uuid, boolean)
  from public;
grant execute on function public.madar_admin_decide_money(text, uuid, boolean)
  to anon, authenticated;

-- Madar money notifications transform in place (owner-approved
-- 2026-12-31). A pending deposit / withdrawal / transfer bell row is
-- the SAME row after the admin decision: its type/title become the
-- success or failure result, it is marked unread again, and only then
-- does the external push fire. No second internal result row is
-- created for the sender/requester or for a transfer recipient.
-- The recipient's pending-transfer bell row is internal-only; the
-- external push arrives on the decision (approval or rejection).

-- Decision: balances/status are unchanged from the previous version.
-- Only the notification writes change: upsert on the pending row's
-- dedupe_key transforms that row, and the fallback insert (pending
-- row missing) creates the single result row under the same key.
create or replace function public.madar_admin_decide_money(
  p_token text, p_id uuid, p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  tx public.transactions%rowtype;
  amount_text text;
  kind text;
  ntype text;
  ntitle text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into tx from public.transactions
  where id = p_id
    and type in ('deposit', 'withdraw', 'withdrawal', 'transfer')
  for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if tx.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  kind := case when tx.type in ('withdraw', 'withdrawal')
               then 'withdrawal' else tx.type end;
  amount_text := trim(to_char(tx.amount, 'FM999999999990.00'));

  if kind = 'transfer' and p_approve and tx.counterparty_user_id is null then
    raise exception 'TRANSFER_NO_RECIPIENT';
  end if;

  update public.transactions
  set status = case when p_approve then 'completed' else 'rejected' end,
      confirmed_at = case when p_approve then now() else confirmed_at end,
      decided_at = now(), decided_by = null
  where id = tx.id
  returning * into tx;

  if kind = 'deposit' and p_approve then
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  elsif kind in ('withdrawal', 'transfer') then
    -- Release the reservation made at request creation.
    update public.balances
    set reserved_amount = greatest(reserved_amount - tx.amount, 0),
        updated_at = now()
    where user_id = tx.user_id and asset_symbol = 'USDT';
    if kind = 'transfer' and p_approve then
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.counterparty_user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    elsif not p_approve then
      -- Refund the reserved amount to the sender/requester.
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    end if;
    -- Withdrawal approval moves no available balance: it was reserved
    -- at request creation and the owner sends externally first.
  end if;

  ntype := kind || case when p_approve then '_approved' else '_rejected' end;
  ntitle := case ntype
    when 'deposit_approved' then 'إيداع ناجح'
    when 'deposit_rejected' then 'فشل الإيداع'
    when 'withdrawal_approved' then 'سحب ناجح'
    when 'withdrawal_rejected' then 'فشل السحب'
    when 'transfer_approved' then 'تحويل ناجح'
    when 'transfer_rejected' then 'فشل التحويل'
  end;

  -- Transform the requester's pending bell row in place. Resetting
  -- the push claim fields lets the update trigger below send the
  -- single external result push for this same row.
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (tx.user_id, ntype, ntitle,
          amount_text || ' USDT' ||
            case when coalesce(tx.network, '') <> ''
                 then ' · ' || tx.network else '' end,
          'wallet', kind || '-pending:' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do update
    set type = excluded.type,
        title_ar = excluded.title_ar,
        body_ar = excluded.body_ar,
        link = excluded.link,
        is_read = false,
        read_at = null,
        created_at = now(),
        push_claimed_at = null,
        push_sent_at = null,
        push_result = null,
        push_attempts = 0
    where public.notifications.user_id = excluded.user_id;

  if kind = 'transfer' and tx.counterparty_user_id is not null then
    -- Same in-place transform for the recipient's pending row, on
    -- both outcomes. Rejection keeps its recipient wording type.
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.counterparty_user_id,
            case when p_approve then 'transfer_approved'
                 else 'transfer_rejected_in' end,
            case when p_approve then 'تحويل ناجح' else 'فشل التحويل' end,
            amount_text || ' USDT', 'transactions:' || tx.id,
            'transfer-pending-in:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do update
      set type = excluded.type,
          title_ar = excluded.title_ar,
          body_ar = excluded.body_ar,
          link = excluded.link,
          is_read = false,
          read_at = null,
          created_at = now(),
          push_claimed_at = null,
          push_sent_at = null,
          push_result = null,
          push_attempts = 0
      where public.notifications.user_id = excluded.user_id;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_money(text, uuid, boolean)
  from public;
grant execute on function public.madar_admin_decide_money(text, uuid, boolean)
  to anon, authenticated;

-- External push on insert: admin new-request alerts and result rows
-- created by the fallback path. transfer_pending_in is deliberately
-- absent: the recipient pending notice is internal-only now.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type in (
    'deposit_new', 'deposit_approved', 'deposit_rejected',
    'withdrawal_new', 'withdrawal_approved', 'withdrawal_rejected',
    'transfer_new', 'transfer_approved', 'transfer_rejected',
    'transfer_rejected_in',
    'admin_message'))
  execute function public.madar_fire_deposit_push();

-- External push when a pending row transforms into its result. The
-- type-change condition keeps send-push's own claim/sent updates
-- (which never change type) from re-firing this trigger.
drop trigger if exists on_money_notification_result_push on public.notifications;
create trigger on_money_notification_result_push
  after update of type on public.notifications
  for each row
  when (old.type is distinct from new.type
        and new.push_sent_at is null
        and new.type in (
          'deposit_approved', 'deposit_rejected',
          'withdrawal_approved', 'withdrawal_rejected',
          'transfer_approved', 'transfer_rejected',
          'transfer_rejected_in'))
  execute function public.madar_fire_deposit_push();

-- Existing duplicates: where a decided request already has both its
-- pending row and a separate result row for the same user, remove
-- the stale pending row so one notification remains. The result row
-- (and its already-sent external push record) is kept.
delete from public.notifications p
using public.notifications r
where p.user_id = r.user_id
  and split_part(p.dedupe_key, ':', 2) = split_part(r.dedupe_key, ':', 2)
  and p.dedupe_key ~ '^(deposit|withdrawal|transfer)-pending(-in)?:[0-9a-f-]{36}$'
  and r.dedupe_key ~ '^(deposit|withdrawal|transfer)-(approved|rejected)(-in)?:[0-9a-f-]{36}$';
-- Madar transfer external push (owner correction 2026-12-31).
-- The recipient gets an external push when the transfer request is
-- created AND another when it is decided; the sender gets the
-- decision push. The bell row itself still transforms in place
-- (pending -> success/failure), so there is never a second internal
-- row. push_generation separates the two external events on the same
-- row: send-push claims and finalises only its own generation, and
-- the app dedupes by notification_id:generation, so the decision
-- push is not swallowed as a redelivery of the pending push.
alter table public.notifications
  add column if not exists push_generation integer not null default 0;

-- Decision: balances/status are unchanged from the previous version.
-- Only the notification writes change: upsert on the pending row's
-- dedupe_key transforms that row, and the fallback insert (pending
-- row missing) creates the single result row under the same key.
create or replace function public.madar_admin_decide_money(
  p_token text, p_id uuid, p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  tx public.transactions%rowtype;
  amount_text text;
  kind text;
  ntype text;
  ntitle text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into tx from public.transactions
  where id = p_id
    and type in ('deposit', 'withdraw', 'withdrawal', 'transfer')
  for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if tx.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  kind := case when tx.type in ('withdraw', 'withdrawal')
               then 'withdrawal' else tx.type end;
  amount_text := trim(to_char(tx.amount, 'FM999999999990.00'));

  if kind = 'transfer' and p_approve and tx.counterparty_user_id is null then
    raise exception 'TRANSFER_NO_RECIPIENT';
  end if;

  update public.transactions
  set status = case when p_approve then 'completed' else 'rejected' end,
      confirmed_at = case when p_approve then now() else confirmed_at end,
      decided_at = now(), decided_by = null
  where id = tx.id
  returning * into tx;

  if kind = 'deposit' and p_approve then
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  elsif kind in ('withdrawal', 'transfer') then
    -- Release the reservation made at request creation.
    update public.balances
    set reserved_amount = greatest(reserved_amount - tx.amount, 0),
        updated_at = now()
    where user_id = tx.user_id and asset_symbol = 'USDT';
    if kind = 'transfer' and p_approve then
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.counterparty_user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    elsif not p_approve then
      -- Refund the reserved amount to the sender/requester.
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    end if;
    -- Withdrawal approval moves no available balance: it was reserved
    -- at request creation and the owner sends externally first.
  end if;

  ntype := kind || case when p_approve then '_approved' else '_rejected' end;
  ntitle := case ntype
    when 'deposit_approved' then 'إيداع ناجح'
    when 'deposit_rejected' then 'فشل الإيداع'
    when 'withdrawal_approved' then 'سحب ناجح'
    when 'withdrawal_rejected' then 'فشل السحب'
    when 'transfer_approved' then 'تحويل ناجح'
    when 'transfer_rejected' then 'فشل التحويل'
  end;

  -- Transform the requester's pending bell row in place. Bumping
  -- push_generation and resetting the push claim fields lets the
  -- update trigger below send the external result push for this
  -- same row as a new event.
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (tx.user_id, ntype, ntitle,
          amount_text || ' USDT' ||
            case when coalesce(tx.network, '') <> ''
                 then ' · ' || tx.network else '' end,
          'wallet', kind || '-pending:' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do update
    set type = excluded.type,
        title_ar = excluded.title_ar,
        body_ar = excluded.body_ar,
        link = excluded.link,
        is_read = false,
        read_at = null,
        created_at = now(),
        push_claimed_at = null,
        push_sent_at = null,
        push_result = null,
        push_attempts = 0,
        push_generation = public.notifications.push_generation + 1
    where public.notifications.user_id = excluded.user_id;

  if kind = 'transfer' and tx.counterparty_user_id is not null then
    -- Same in-place transform for the recipient's pending row, on
    -- both outcomes. Rejection keeps its recipient wording type.
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.counterparty_user_id,
            case when p_approve then 'transfer_approved'
                 else 'transfer_rejected_in' end,
            case when p_approve then 'تحويل ناجح' else 'فشل التحويل' end,
            amount_text || ' USDT', 'transactions:' || tx.id,
            'transfer-pending-in:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do update
      set type = excluded.type,
          title_ar = excluded.title_ar,
          body_ar = excluded.body_ar,
          link = excluded.link,
          is_read = false,
          read_at = null,
          created_at = now(),
          push_claimed_at = null,
          push_sent_at = null,
          push_result = null,
          push_attempts = 0,
          push_generation = public.notifications.push_generation + 1
      where public.notifications.user_id = excluded.user_id;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_money(text, uuid, boolean)
  from public;
grant execute on function public.madar_admin_decide_money(text, uuid, boolean)
  to anon, authenticated;

-- External push on insert: admin new-request alerts, the transfer
-- recipient's pending notice, and result rows created by the
-- fallback path.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type in (
    'deposit_new', 'deposit_approved', 'deposit_rejected',
    'withdrawal_new', 'withdrawal_approved', 'withdrawal_rejected',
    'transfer_new', 'transfer_approved', 'transfer_rejected',
    'transfer_pending_in', 'transfer_rejected_in',
    'admin_message'))
  execute function public.madar_fire_deposit_push();

-- External push when a pending row transforms into its result. The
-- type-change condition keeps send-push's own claim/sent updates
-- (which never change type) from re-firing this trigger.
drop trigger if exists on_money_notification_result_push on public.notifications;
create trigger on_money_notification_result_push
  after update of type on public.notifications
  for each row
  when (old.type is distinct from new.type
        and new.push_sent_at is null
        and new.type in (
          'deposit_approved', 'deposit_rejected',
          'withdrawal_approved', 'withdrawal_rejected',
          'transfer_approved', 'transfer_rejected',
          'transfer_rejected_in'))
  execute function public.madar_fire_deposit_push();
-- Madar identity verification (KYC), activated 2027-01-01 at owner's order.
-- Documents arrive at original quality (data URLs, capped below) and
-- stored in kyc_submissions. RLS exposes a submission only to its owner;
-- the admin reads images only through the token-checked RPCs below, on
-- demand per request, never in the list. Nothing is verified before the
-- admin approves: submission only sets status 'pending'.

alter table public.kyc_submissions
  add column if not exists doc_type text not null default 'id_card',
  add column if not exists front_image text not null default '',
  add column if not exists back_image text not null default '',
  add column if not exists rejection_reason text not null default '',
  add column if not exists decided_at timestamptz;

create index if not exists kyc_submissions_user_created_idx
  on public.kyc_submissions(user_id, created_at desc);
create index if not exists kyc_submissions_pending_idx
  on public.kyc_submissions(created_at desc) where status = 'pending';

-- Own submission status for the customer screen (no images needed there,
-- but the owner may read their own row under the existing RLS policy).
create or replace function public.madar_kyc_status()
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  uid uuid := auth.uid();
  sub public.kyc_submissions%rowtype;
  prof_status text;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  select kyc_status into prof_status from public.profiles where id = uid;
  select * into sub from public.kyc_submissions
   where user_id = uid order by created_at desc limit 1;
  return jsonb_build_object(
    'ok', true,
    'kyc_status', coalesce(prof_status, 'not_started'),
    'submission', case when sub.id is null then null else jsonb_build_object(
      'id', sub.id, 'doc_type', sub.doc_type, 'status', sub.status,
      'rejection_reason', sub.rejection_reason,
      'created_at', sub.created_at, 'decided_at', sub.decided_at) end);
end $$;
revoke all on function public.madar_kyc_status() from public, anon;
grant execute on function public.madar_kyc_status() to authenticated;

-- Submit identity documents. Passport needs one image; ID card and
-- driving licence need front and back. Images are JPEG/PNG data URLs,
-- Original quality, no client compression: each photo up to
-- 5 MB (about 7.1M base64 characters), 10 MB for both.
create or replace function public.madar_submit_kyc(
  p_doc_type text, p_front text, p_back text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  uid uuid := auth.uid();
  prof public.profiles%rowtype;
  sub public.kyc_submissions%rowtype;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  if p_doc_type not in ('id_card', 'passport', 'driving_licence', 'residence_permit') then
    raise exception 'INVALID_DOC_TYPE';
  end if;
  if p_front is null or p_front !~ '^data:image/(jpeg|png|webp|heic|heif);base64,[A-Za-z0-9+/=]+$'
     or length(p_front) > 7100000 then
    raise exception 'INVALID_IMAGE';
  end if;
  if p_doc_type = 'passport' then
    p_back := '';
  elsif p_back is null or p_back !~ '^data:image/(jpeg|png|webp|heic|heif);base64,[A-Za-z0-9+/=]+$'
     or length(p_back) > 7100000 then
    raise exception 'INVALID_IMAGE';
  end if;

  select * into prof from public.profiles where id = uid for update;
  if not found then raise exception 'SESSION_EXPIRED'; end if;
  if prof.kyc_status in ('verified', 'approved', 'completed') then
    raise exception 'ALREADY_VERIFIED';
  end if;
  if exists (select 1 from public.kyc_submissions
              where user_id = uid and status = 'pending') then
    raise exception 'KYC_ALREADY_PENDING';
  end if;

  insert into public.kyc_submissions
    (user_id, doc_type, front_image, back_image, status)
  values (uid, p_doc_type, p_front, coalesce(p_back, ''), 'pending')
  returning * into sub;

  update public.profiles
     set kyc_status = 'pending', updated_at = now()
   where id = uid;

  -- One bell row for the user, converting to the result at decision
  -- time (same pattern as money requests), plus an admin-only alert
  -- row that never shows in the customer bell.
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (uid, 'kyc_pending', 'طلب تحقق من الهوية', 'kyc:' || sub.doc_type,
          'kyc', 'kyc-pending:' || sub.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (uid, 'kyc_new', 'طلب تحقق هوية جديد',
          coalesce(prof.username, ''), 'admin', 'kyc-new:' || sub.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  return jsonb_build_object('ok', true, 'kyc_status', 'pending',
    'submission', jsonb_build_object('id', sub.id, 'doc_type', sub.doc_type,
      'status', sub.status, 'created_at', sub.created_at));
end $$;
revoke all on function public.madar_submit_kyc(text, text, text) from public, anon;
grant execute on function public.madar_submit_kyc(text, text, text) to authenticated;

-- Admin: verification requests list (metadata only, no images).
create or replace function public.madar_admin_kyc_requests(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result from (
    select k.id, k.user_id, p.username, p.email, p.full_name,
           k.doc_type, k.status, k.rejection_reason,
           (k.back_image <> '') as has_back,
           k.created_at, k.decided_at
    from public.kyc_submissions k
    join public.profiles p on p.id = k.user_id
    order by (k.status = 'pending') desc, k.created_at desc
    limit 100) d;
  return jsonb_build_object('ok', true, 'requests', result);
end $$;
revoke all on function public.madar_admin_kyc_requests(text) from public;
grant execute on function public.madar_admin_kyc_requests(text) to anon, authenticated;

-- Admin: document images for one request, fetched only when the admin
-- opens that request.
create or replace function public.madar_admin_kyc_document(p_token text, p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare sub public.kyc_submissions%rowtype;
begin
  perform public.madar_require_admin_token(p_token);
  select * into sub from public.kyc_submissions where id = p_id;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  return jsonb_build_object('ok', true, 'id', sub.id, 'doc_type', sub.doc_type,
    'front_image', sub.front_image, 'back_image', sub.back_image);
end $$;
revoke all on function public.madar_admin_kyc_document(text, uuid) from public;
grant execute on function public.madar_admin_kyc_document(text, uuid) to anon, authenticated;

-- Admin decision: atomic and once-only. Approval marks the profile
-- verified; rejection stores the reason and lets the user resubmit.
-- The user's pending bell row converts to the result in the same row
-- and pushes externally (trigger below).
create or replace function public.madar_admin_decide_kyc(
  p_token text, p_id uuid, p_approve boolean, p_reason text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare sub public.kyc_submissions%rowtype;
begin
  perform public.madar_require_admin_token(p_token);
  select * into sub from public.kyc_submissions where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if sub.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  update public.kyc_submissions
     set status = case when p_approve then 'approved' else 'rejected' end,
         rejection_reason = case when p_approve then ''
                                 else left(coalesce(p_reason, ''), 300) end,
         decided_at = now(), updated_at = now()
   where id = sub.id
   returning * into sub;

  update public.profiles
     set kyc_status = case when p_approve then 'verified' else 'rejected' end,
         updated_at = now()
   where id = sub.user_id;

  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (sub.user_id,
          case when p_approve then 'kyc_approved' else 'kyc_rejected' end,
          case when p_approve then 'تم التحقق من الهوية' else 'لم يُقبل التحقق' end,
          case when p_approve then 'kyc:' || sub.doc_type
               else 'kyc:' || sub.doc_type || '|' ||
                    left(coalesce(p_reason, ''), 120) end,
          'kyc', 'kyc-pending:' || sub.id)
  on conflict (dedupe_key) where dedupe_key is not null do update
    set type = excluded.type, title_ar = excluded.title_ar,
        body_ar = excluded.body_ar, link = excluded.link,
        is_read = false, read_at = null, created_at = now(),
        push_claimed_at = null, push_sent_at = null, push_result = null,
        push_attempts = 0,
        push_generation = public.notifications.push_generation + 1
    where public.notifications.user_id = excluded.user_id;

  return jsonb_build_object('ok', true, 'request', jsonb_build_object(
    'id', sub.id, 'status', sub.status, 'decided_at', sub.decided_at));
end $$;
revoke all on function public.madar_admin_decide_kyc(text, uuid, boolean, text) from public;
grant execute on function public.madar_admin_decide_kyc(text, uuid, boolean, text)
  to anon, authenticated;

-- External push for KYC events through the same exactly-once claim
-- path: kyc_new alerts the admin app only (send-push routes it),
-- kyc_approved/kyc_rejected reach the user. The full type list is
-- restated so earlier types keep firing.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type = any (array['deposit_new','deposit_approved','deposit_rejected',
    'withdrawal_new','withdrawal_approved','withdrawal_rejected',
    'transfer_new','transfer_approved','transfer_rejected',
    'transfer_pending_in','transfer_rejected_in','admin_message',
    'reward_gift_new','reward_gift_approved','reward_gift_rejected',
    'referral_reward','kyc_new','kyc_approved','kyc_rejected']))
  execute function public.madar_fire_deposit_push();
drop trigger if exists on_money_notification_result_push on public.notifications;
create trigger on_money_notification_result_push
  after update of type on public.notifications
  for each row
  when ((old.type is distinct from new.type)
    and (new.push_sent_at is null)
    and (new.type = any (array['deposit_approved','deposit_rejected',
      'withdrawal_approved','withdrawal_rejected','transfer_approved',
      'transfer_rejected','transfer_rejected_in',
      'reward_gift_approved','reward_gift_rejected',
      'kyc_approved','kyc_rejected'])))
  execute function public.madar_fire_deposit_push();

-- Admin: delete KYC document images after download + approval, so
-- images do not accumulate in the database. Only the image data is
-- cleared; the submission stays 'approved' and the profile stays
-- 'verified' — deleting the image never changes the user's status.
alter table public.kyc_submissions
  add column if not exists images_deleted_at timestamptz;

create or replace function public.madar_admin_kyc_requests(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result from (
    select k.id, k.user_id, p.username, p.email, p.full_name,
           k.doc_type, k.status, k.rejection_reason,
           (k.front_image <> '') as has_front,
           (k.back_image <> '') as has_back,
           k.images_deleted_at,
           k.created_at, k.decided_at
    from public.kyc_submissions k
    join public.profiles p on p.id = k.user_id
    order by (k.status = 'pending') desc, k.created_at desc
    limit 100) d;
  return jsonb_build_object('ok', true, 'requests', result);
end $$;
revoke all on function public.madar_admin_kyc_requests(text) from public;
grant execute on function public.madar_admin_kyc_requests(text) to anon, authenticated;

create or replace function public.madar_admin_delete_kyc_images(p_token text, p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare sub public.kyc_submissions%rowtype;
begin
  perform public.madar_require_admin_token(p_token);
  select * into sub from public.kyc_submissions where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if sub.status <> 'approved' then raise exception 'KYC_NOT_APPROVED'; end if;
  update public.kyc_submissions
     set front_image = '', back_image = '',
         images_deleted_at = coalesce(images_deleted_at, now()),
         updated_at = now()
   where id = sub.id
   returning * into sub;
  -- Deliberately no change to profiles.kyc_status or submission
  -- status: the user remains verified after image deletion.
  return jsonb_build_object('ok', true, 'id', sub.id, 'status', sub.status,
    'images_deleted_at', sub.images_deleted_at);
end $$;
revoke all on function public.madar_admin_delete_kyc_images(text, uuid) from public;
grant execute on function public.madar_admin_delete_kyc_images(text, uuid)
  to anon, authenticated;

-- KYC status screens (2027-01-01, owner-approved previews): verified
-- screen shows document details with birth date and national number
-- masked. Only the birth YEAR and the last 4 of the national number
-- are stored; the full values the admin types are never kept.
-- Rejection note is optional: empty note rejects with no reason text.
alter table public.kyc_submissions
  add column if not exists verified_name text not null default '',
  add column if not exists verified_country text not null default '',
  add column if not exists verified_birth_year int,
  add column if not exists verified_national_last4 text not null default '';

create or replace function public.madar_kyc_status()
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  uid uuid := auth.uid();
  sub public.kyc_submissions%rowtype;
  prof_status text;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  select kyc_status into prof_status from public.profiles where id = uid;
  select * into sub from public.kyc_submissions
   where user_id = uid order by created_at desc limit 1;
  return jsonb_build_object(
    'ok', true,
    'kyc_status', coalesce(prof_status, 'not_started'),
    'submission', case when sub.id is null then null else jsonb_build_object(
      'id', sub.id, 'doc_type', sub.doc_type, 'status', sub.status,
      'rejection_reason', sub.rejection_reason,
      'verified_name', sub.verified_name,
      'verified_country', sub.verified_country,
      'verified_birth_year', sub.verified_birth_year,
      'verified_national_last4', sub.verified_national_last4,
      'created_at', sub.created_at, 'decided_at', sub.decided_at) end);
end $$;
revoke all on function public.madar_kyc_status() from public, anon;
grant execute on function public.madar_kyc_status() to authenticated;

create or replace function public.madar_admin_kyc_requests(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result from (
    select k.id, k.user_id, p.username, p.email, p.full_name,
           k.doc_type, k.status, k.rejection_reason,
           k.verified_name, k.verified_country,
           k.verified_birth_year, k.verified_national_last4,
           (k.front_image <> '') as has_front,
           (k.back_image <> '') as has_back,
           k.images_deleted_at,
           k.created_at, k.decided_at
    from public.kyc_submissions k
    join public.profiles p on p.id = k.user_id
    order by (k.status = 'pending') desc, k.created_at desc
    limit 100) d;
  return jsonb_build_object('ok', true, 'requests', result);
end $$;
revoke all on function public.madar_admin_kyc_requests(text) from public;
grant execute on function public.madar_admin_kyc_requests(text) to anon, authenticated;

-- Admin saves document details for a pending or approved request.
-- Blank fields keep what is stored. Birth date: only the year is kept.
-- National number: only the last 4 characters are kept.
create or replace function public.madar_admin_save_kyc_details(
  p_token text, p_id uuid, p_name text default '', p_country text default '',
  p_birth text default '', p_national text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  sub public.kyc_submissions%rowtype;
  birth_year int;
  national_clean text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into sub from public.kyc_submissions where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if sub.status = 'rejected' then raise exception 'KYC_REJECTED'; end if;

  if coalesce(trim(p_birth), '') <> '' then
    birth_year := (regexp_match(trim(p_birth), '(\d{4})\s*$'))[1]::int;
    if birth_year is null or birth_year < 1900
       or birth_year > extract(year from now())::int then
      raise exception 'INVALID_BIRTH_DATE';
    end if;
  end if;
  national_clean := regexp_replace(coalesce(p_national, ''), '[^A-Za-z0-9]', '', 'g');
  if national_clean <> '' and length(national_clean) < 4 then
    raise exception 'INVALID_NATIONAL_NUMBER';
  end if;

  update public.kyc_submissions set
    verified_name = case when coalesce(trim(p_name), '') <> ''
                         then left(trim(p_name), 120) else verified_name end,
    verified_country = case when coalesce(trim(p_country), '') <> ''
                            then left(trim(p_country), 80) else verified_country end,
    verified_birth_year = coalesce(birth_year, verified_birth_year),
    verified_national_last4 = case when national_clean <> ''
                                   then right(national_clean, 4)
                                   else verified_national_last4 end,
    updated_at = now()
  where id = sub.id
  returning * into sub;

  return jsonb_build_object('ok', true, 'id', sub.id,
    'verified_name', sub.verified_name,
    'verified_country', sub.verified_country,
    'verified_birth_year', sub.verified_birth_year,
    'verified_national_last4', sub.verified_national_last4);
end $$;
revoke all on function public.madar_admin_save_kyc_details(text, uuid, text, text, text, text) from public;
grant execute on function public.madar_admin_save_kyc_details(text, uuid, text, text, text, text)
  to anon, authenticated;
