-- Madar sessions & devices (owner-approved 2027-01-02).
-- Real sessions from Supabase Auth (auth.sessions): the customer sees
-- every signed-in device, its phone type, can sign out any other
-- session, or all other devices at once. Deleting the session row
-- revokes its refresh token. A realtime session event plus a short
-- foreground alive-check make the revoked device leave immediately
-- instead of waiting for the old 45-second poll.
-- A stable per-device id (native app storage / browser storage) is
-- registered after a completed sign-in. The first known device is
-- seeded silently; a later fresh sign-in from an unknown device
-- creates one security notification for the account and pushes it to
-- the previously known devices only (never to the new device). Its
-- external body is "تم تسجيل الدخول من جهاز جديد"; inside the bell
-- "انقر لتغيير كلمة المرور" is blue, and its link opens the change
-- password screen. The current session is always identified by the
-- session_id claim in the caller's JWT, never by client input.

create table if not exists public.madar_known_devices (
  user_id uuid not null references public.profiles(id) on delete cascade,
  device_id text not null,
  device_name text not null default '',
  device_type text not null default '',
  user_agent text not null default '',
  last_session_id uuid,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  primary key (user_id, device_id)
);
alter table public.madar_known_devices enable row level security;
revoke all on public.madar_known_devices from public, anon, authenticated;
grant select, insert, update, delete on public.madar_known_devices to service_role;

create table if not exists public.madar_session_events (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  session_id uuid,
  event_type text not null check (event_type in ('revoked', 'new_login')),
  device_id text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists madar_session_events_user_created_idx
  on public.madar_session_events(user_id, created_at desc);
alter table public.madar_session_events enable row level security;
revoke all on public.madar_session_events from public, anon, authenticated;
grant select on public.madar_session_events to authenticated;
grant select, insert, update, delete on public.madar_session_events to service_role;
drop policy if exists "own session events read" on public.madar_session_events;
create policy "own session events read" on public.madar_session_events
  for select to authenticated using (user_id = auth.uid());

-- Realtime delivery for instant sign-out / new-login refresh. The
-- client also keeps a short alive-check as a fallback if the socket
-- is unavailable on a weak network.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'public'
         and tablename = 'madar_session_events'
     ) then
    alter publication supabase_realtime add table public.madar_session_events;
  end if;
end $$;

-- Push tokens are tied to the device/session that registered them so
-- a security alert can go to the primary/previously known devices
-- only, and revoking a session also retires that session's token.
alter table public.push_tokens
  add column if not exists device_id text not null default '',
  add column if not exists session_id uuid;
create index if not exists push_tokens_user_device_idx
  on public.push_tokens(user_id, device_id) where status = 'active';
create index if not exists push_tokens_session_idx
  on public.push_tokens(session_id) where session_id is not null;

alter table public.notifications
  add column if not exists exclude_device_id text not null default '';

-- Seed devices that were already signed in before this feature, so
-- the next genuinely new phone alerts even if the primary phone has
-- not opened the updated platform yet. The fixed cutoff keeps a
-- later rerun of this file from turning new sessions into "known"
-- legacy devices before their stable device id is registered.
insert into public.madar_known_devices (
  user_id, device_id, device_name, device_type, user_agent,
  last_session_id, first_seen_at, last_seen_at
)
select
  s.user_id,
  'legacy:' || s.id::text,
  coalesce(
    nullif(case
      when trim(split_part((regexp_match(s.user_agent,
        'Android [^;]+; ([^;)]+)'))[1], ' Build/', 1)) in ('K', 'Generic')
      then ''
      else trim(split_part((regexp_match(s.user_agent,
        'Android [^;]+; ([^;)]+)'))[1], ' Build/', 1))
    end, ''),
    case
      when s.user_agent ilike '%iPhone%' then 'iPhone'
      when s.user_agent ilike '%iPad%' then 'iPad'
      when s.user_agent ilike '%Android%' then 'Android'
      when s.user_agent ilike '%Windows%' then 'Windows'
      when s.user_agent ilike '%Macintosh%' then 'macOS'
      else ''
    end
  ),
  case when s.user_agent like '%MadarApp/%' then 'app' else 'web' end,
  coalesce(s.user_agent, ''),
  s.id,
  s.created_at,
  s.updated_at
from auth.sessions s
join public.profiles p on p.id = s.user_id and p.registration_complete
where s.created_at < timestamptz '2027-01-02 09:37:00+00'
  and (s.not_after is null or s.not_after > now())
on conflict (user_id, device_id) do nothing;

-- Normalize legacy rows seeded by an earlier run of this file.
update public.madar_known_devices
set device_name = case
  when trim(split_part((regexp_match(user_agent,
    'Android [^;]+; ([^;)]+)'))[1], ' Build/', 1)) in ('K', 'Generic', '')
  then case
    when user_agent ilike '%iPhone%' then 'iPhone'
    when user_agent ilike '%iPad%' then 'iPad'
    when user_agent ilike '%Android%' then 'Android'
    when user_agent ilike '%Windows%' then 'Windows'
    when user_agent ilike '%Macintosh%' then 'macOS'
    else device_name
  end
  else trim(split_part((regexp_match(user_agent,
    'Android [^;]+; ([^;)]+)'))[1], ' Build/', 1))
end
where device_id like 'legacy:%';

create or replace function public.madar_my_sessions()
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $$
declare
  me uuid := auth.uid();
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  rows jsonb;
begin
  if me is null then raise exception 'SESSION_EXPIRED'; end if;
  if current_id is not null and not exists (
    select 1 from auth.sessions where id = current_id and user_id = me
  ) then
    raise exception 'SESSION_EXPIRED';
  end if;
  select coalesce(jsonb_agg(item order by item_is_current desc, item_updated desc), '[]'::jsonb)
  into rows
  from (
    select
      jsonb_build_object(
        'id', s.id,
        'user_agent', coalesce(s.user_agent, ''),
        'device_name', coalesce(k.device_name, ''),
        'device_type', coalesce(k.device_type, ''),
        'created_at', s.created_at,
        'updated_at', s.updated_at,
        'is_current', s.id = current_id
      ) as item,
      (s.id = current_id) as item_is_current,
      s.updated_at as item_updated
    from auth.sessions s
    left join lateral (
      select d.device_name, d.device_type
      from public.madar_known_devices d
      where d.user_id = s.user_id and d.last_session_id = s.id
      order by (d.device_id like 'legacy:%') asc, d.last_seen_at desc
      limit 1
    ) k on true
    where s.user_id = me
      and (s.not_after is null or s.not_after > now())
    order by (s.id = current_id) desc, s.updated_at desc
    limit 50
  ) q;
  return jsonb_build_object('ok', true, 'sessions', rows);
end;
$$;
revoke all on function public.madar_my_sessions() from public;
grant execute on function public.madar_my_sessions() to authenticated;

-- Lightweight foreground fallback for instant sign-out. This is much
-- cheaper than listing every session and is polled every few seconds
-- only while the platform is visible.
create or replace function public.madar_session_alive()
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $$
declare
  me uuid := auth.uid();
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
begin
  if me is null or current_id is null or not exists (
    select 1 from auth.sessions where id = current_id and user_id = me
      and (not_after is null or not_after > now())
  ) then
    raise exception 'SESSION_EXPIRED';
  end if;
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.madar_session_alive() from public;
grant execute on function public.madar_session_alive() to authenticated;

-- Register the stable device after sign-in/restore. Only a fresh,
-- completed sign-in from an unknown device alerts; restoring a saved
-- session seeds/refreshes the device silently. Registration of the
-- account's first known device is silent too.
create or replace function public.madar_register_current_device(
  p_device_id text,
  p_device_name text default '',
  p_device_type text default '',
  p_fresh_login boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  clean_device_id text := left(trim(coalesce(p_device_id, '')), 160);
  clean_name text := left(regexp_replace(trim(coalesce(p_device_name, '')), '[[:cntrl:]|]+', ' ', 'g'), 80);
  clean_type text := left(trim(coalesce(p_device_type, '')), 20);
  ua text := '';
  had_known boolean := false;
  was_known boolean := false;
  security_enabled boolean := true;
  alert_created boolean := false;
  notification_id uuid;
begin
  if me is null or current_id is null or clean_device_id = '' then
    raise exception 'SESSION_EXPIRED';
  end if;
  select coalesce(user_agent, '') into ua
  from auth.sessions
  where id = current_id and user_id = me
    and (not_after is null or not_after > now());
  if not found then raise exception 'SESSION_EXPIRED'; end if;
  if not exists (
    select 1 from public.profiles where id = me and registration_complete
  ) then
    return jsonb_build_object('ok', true, 'registered', false);
  end if;

  -- Serialize registrations for one account so two simultaneous
  -- sign-ins cannot both look like the first known device.
  perform pg_advisory_xact_lock(hashtextextended('madar-known-device:' || me::text, 0));
  select exists (
    select 1 from public.madar_known_devices where user_id = me
  ) into had_known;
  select exists (
    select 1 from public.madar_known_devices
    where user_id = me and device_id = clean_device_id
  ) into was_known;

  insert into public.madar_known_devices (
    user_id, device_id, device_name, device_type, user_agent,
    last_session_id, first_seen_at, last_seen_at
  ) values (
    me, clean_device_id, clean_name, clean_type, ua,
    current_id, now(), now()
  )
  on conflict (user_id, device_id) do update
    set device_name = case when excluded.device_name <> '' then excluded.device_name
                           else public.madar_known_devices.device_name end,
        device_type = case when excluded.device_type <> '' then excluded.device_type
                           else public.madar_known_devices.device_type end,
        user_agent = excluded.user_agent,
        last_session_id = excluded.last_session_id,
        last_seen_at = now();

  if coalesce(p_fresh_login, false) and had_known and not was_known then
    select coalesce(
      (prefs -> 'notification_prefs' ->> 'security')::boolean, true)
    into security_enabled
    from public.user_preferences
    where user_id = me;
    security_enabled := coalesce(security_enabled, true);

    if security_enabled then
      insert into public.notifications (
        user_id, type, title_ar, body_ar, link, dedupe_key,
        exclude_device_id
      ) values (
        me,
        'security_new_device',
        'تنبيه أمني',
        'security:' || clean_name,
        'change-password',
        'security-new-device:' || current_id::text,
        clean_device_id
      )
      on conflict (dedupe_key) where dedupe_key is not null do nothing
      returning id into notification_id;
      alert_created := notification_id is not null;
      if alert_created then
        insert into public.madar_session_events (
          user_id, session_id, event_type, device_id
        ) values (me, current_id, 'new_login', clean_device_id);
      end if;
    end if;
  end if;

  delete from public.madar_session_events
  where user_id = me and created_at < now() - interval '30 days';

  return jsonb_build_object(
    'ok', true,
    'registered', true,
    'is_new_device', had_known and not was_known,
    'alert_created', alert_created
  );
end;
$$;
revoke all on function public.madar_register_current_device(text, text, text, boolean) from public;
grant execute on function public.madar_register_current_device(text, text, text, boolean) to authenticated;

-- A device token belongs to whoever is signed in on that device now.
-- The device/session binding lets security alerts exclude the new
-- device and lets session revocation retire the revoked token.
drop function if exists public.madar_register_push_token(text, text, text, text);
create or replace function public.madar_register_push_token(
  p_push_token text,
  p_platform text default 'web',
  p_device_name text default '',
  p_language text default 'ar',
  p_device_id text default ''
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
begin
  if auth.uid() is null or trim(coalesce(p_push_token, '')) = '' then
    raise exception 'INVALID_TOKEN';
  end if;
  insert into public.push_tokens (
    user_id, push_token, platform, device_name, language, status,
    device_id, session_id, updated_at
  )
  values (
    auth.uid(), trim(p_push_token), coalesce(nullif(p_platform,''),'web'),
    left(coalesce(p_device_name,''), 120), coalesce(nullif(p_language,''),'ar'),
    'active', left(trim(coalesce(p_device_id,'')), 160), current_id, now()
  )
  on conflict (push_token) do update
    set user_id = excluded.user_id,
        platform = excluded.platform,
        device_name = excluded.device_name,
        language = excluded.language,
        status = 'active',
        device_id = excluded.device_id,
        session_id = excluded.session_id,
        updated_at = now();
end;
$$;
revoke all on function public.madar_register_push_token(text, text, text, text, text) from public;
grant execute on function public.madar_register_push_token(text, text, text, text, text) to authenticated;

-- Fire the external security push immediately through the existing
-- exactly-once send-push path. This recreates the insert trigger
-- with the security type added and every previous type preserved.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type in (
    'deposit_new', 'deposit_approved', 'deposit_rejected',
    'withdrawal_new', 'withdrawal_approved', 'withdrawal_rejected',
    'transfer_new', 'transfer_pending_in', 'transfer_approved',
    'transfer_rejected', 'transfer_rejected_in', 'admin_message',
    'reward_gift_new', 'reward_gift_approved', 'reward_gift_rejected',
    'referral_reward', 'kyc_new', 'kyc_approved', 'kyc_rejected',
    'security_new_device'
  ))
  execute function public.madar_fire_deposit_push();

-- Sign out one other session. The current session can never be
-- revoked from here (that is the normal logout button). The event
-- row is the realtime signal that makes the other device leave now.
create or replace function public.madar_revoke_session(p_session_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  removed int;
begin
  if me is null then raise exception 'SESSION_EXPIRED'; end if;
  with deleted as (
    delete from auth.sessions
    where id = p_session_id and user_id = me
      and (current_id is null or id <> current_id)
    returning id
  ), events as (
    insert into public.madar_session_events (user_id, session_id, event_type)
    select me, id, 'revoked' from deleted
    returning session_id
  )
  select count(*) into removed from events;
  if removed > 0 then
    update public.push_tokens
    set status = 'inactive', updated_at = now()
    where user_id = me and session_id = p_session_id and status = 'active';
  end if;
  return jsonb_build_object('ok', true, 'revoked', removed > 0);
end;
$$;
revoke all on function public.madar_revoke_session(uuid) from public;
grant execute on function public.madar_revoke_session(uuid) to authenticated;

-- Sign out every other device at once, keeping this one.
create or replace function public.madar_revoke_other_sessions()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  removed int;
begin
  if me is null then raise exception 'SESSION_EXPIRED'; end if;
  if current_id is null then raise exception 'SESSION_EXPIRED'; end if;
  with deleted as (
    delete from auth.sessions
    where user_id = me and id <> current_id
    returning id
  ), events as (
    insert into public.madar_session_events (user_id, session_id, event_type)
    select me, id, 'revoked' from deleted
    returning session_id
  ), retired_tokens as (
    update public.push_tokens
    set status = 'inactive', updated_at = now()
    where user_id = me and status = 'active'
      and session_id in (select session_id from events)
    returning id
  )
  select count(*) into removed from events;
  return jsonb_build_object('ok', true, 'revoked_count', removed);
end;
$$;
revoke all on function public.madar_revoke_other_sessions() from public;
grant execute on function public.madar_revoke_other_sessions() to authenticated;
