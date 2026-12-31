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
create or replace function public.madar_username_base(p_full_name text)
returns text
language sql
immutable
as $$
  select case
    when length(base) >= 2 then left(base, 12)
    else 'madar'
  end
  from (
    select lower(regexp_replace(
      coalesce((regexp_match(trim(coalesce(p_full_name, '')), '^\S+'))[1], ''),
      '[^a-zA-Z]', '', 'g'
    )) as base
  ) s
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
    candidate := base_username || floor(random() * 9000 + 1000)::int::text;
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
  if lower(coalesce(new.email, '')) = public.madar_admin_email() then
    return new;
  end if;

  display_name := coalesce(
    nullif(trim(new.raw_user_meta_data->>'full_name'), ''),
    nullif(trim(new.raw_user_meta_data->>'name'), ''),
    ''
  );
  final_username := public.madar_generate_username(display_name);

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
    'language', coalesce(nullif(new.raw_user_meta_data->>'language', ''), 'ar')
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
