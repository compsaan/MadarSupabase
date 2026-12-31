-- Madar full name source (approved 2026-12-31): the full name stays the
-- Google account name, or the name tied to the email account. It must
-- never become the madar + 4 digits username; the username lives only
-- in its own field.

begin;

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
  email_name text;
begin
  if lower(coalesce(new.email, '')) = public.madar_admin_email() then
    return new;
  end if;

  email_name := split_part(lower(coalesce(new.email, '')), '@', 1);
  display_name := coalesce(
    nullif(trim(new.raw_user_meta_data->>'full_name'), ''),
    nullif(trim(new.raw_user_meta_data->>'name'), ''),
    nullif(email_name, ''),
    ''
  );
  final_username := public.madar_generate_username(display_name);
  if lower(display_name) = lower(final_username)
     or display_name ~ '^madar[0-9]{4}$' then
    display_name := case
      when lower(email_name) <> lower(final_username) then email_name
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
  auth_name text;
  email_name text;
  desired_name text;
begin
  if auth.uid() is null then
    raise exception 'SESSION_EXPIRED';
  end if;

  select * into me from public.profiles where id = auth.uid();
  if not found then raise exception 'PROFILE_NOT_FOUND'; end if;

  select coalesce(
           nullif(trim(u.raw_user_meta_data->>'full_name'), ''),
           nullif(trim(u.raw_user_meta_data->>'name'), '')
         ),
         split_part(lower(coalesce(u.email, me.email, '')), '@', 1)
    into auth_name, email_name
    from auth.users u
   where u.id = me.id;
  desired_name := coalesce(auth_name, nullif(email_name, ''));

  if wanted <> '' and not me.registration_complete then
    select * into referrer from public.profiles where referral_code = wanted;
    if not found then raise exception 'INVALID_REFERRAL'; end if;
    if referrer.id = me.id then raise exception 'INVALID_REFERRAL'; end if;
  end if;

  update public.profiles
  set registration_complete = true,
      google_linked = google_linked or coalesce(p_google, false),
      language = coalesce(nullif(p_language, ''), language),
      full_name = case
        when desired_name is not null
         and lower(desired_name) <> lower(username)
         and (
           trim(coalesce(full_name, '')) = ''
           or lower(full_name) = lower(username)
           or full_name ~ '^madar[0-9]{4}$'
           or (coalesce(p_google, false) and auth_name is not null
               and lower(full_name) = lower(email_name))
         )
        then desired_name
        else full_name
      end,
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

-- Repair existing accounts: an empty full name, or one that merely
-- copies the username, goes back to the Google account name when there
-- is one, otherwise to the name tied to the email account. A real,
-- already-stored full name is never touched.
update public.profiles p
set full_name = coalesce(
      nullif(trim(u.raw_user_meta_data->>'full_name'), ''),
      nullif(trim(u.raw_user_meta_data->>'name'), ''),
      split_part(lower(coalesce(u.email, p.email, '')), '@', 1)
    ),
    updated_at = now()
from auth.users u
where u.id = p.id
  and (
    trim(coalesce(p.full_name, '')) = ''
    or lower(p.full_name) = lower(p.username)
    or p.full_name ~ '^madar[0-9]{4}$'
  )
  and lower(coalesce(
        nullif(trim(u.raw_user_meta_data->>'full_name'), ''),
        nullif(trim(u.raw_user_meta_data->>'name'), ''),
        split_part(lower(coalesce(u.email, p.email, '')), '@', 1)
      )) <> lower(p.username);

commit;
