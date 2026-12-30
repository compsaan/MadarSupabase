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
    values (tx.user_id, 'deposit_approved', 'تم اعتماد الإيداع',
            amount_text || ' USDT · ' || tx.network, 'wallet',
            'deposit-approved:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  else
    update public.transactions
    set status = 'rejected', decided_at = now(), decided_by = null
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
