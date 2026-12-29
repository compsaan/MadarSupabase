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

create or replace function public.handle_new_madar_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  base_username text;
  final_username text;
  final_referral text;
  display_name text;
begin
  base_username := lower(regexp_replace(split_part(new.email, '@', 1), '[^a-z0-9_.]', '', 'g'));
  if length(base_username) < 3 then base_username := 'madaruser'; end if;
  base_username := left(base_username, 14);
  final_username := base_username;
  while exists (select 1 from public.profiles where username = final_username) loop
    final_username := base_username || floor(random() * 9000 + 1000)::int::text;
  end loop;

  loop
    final_referral := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 8));
    exit when not exists (select 1 from public.profiles where referral_code = final_referral);
  end loop;

  display_name := coalesce(
    nullif(new.raw_user_meta_data->>'full_name', ''),
    nullif(new.raw_user_meta_data->>'name', ''),
    final_username
  );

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
    'language', coalesce(nullif(new.raw_user_meta_data->>'language', ''), 'ar')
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
  return to_jsonb(tx);
end;
$$;
revoke all on function public.madar_create_deposit(numeric, text, text) from public;
grant execute on function public.madar_create_deposit(numeric, text, text) to authenticated;
