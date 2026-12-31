-- SUPERSEDED 2026-12-31 by username-madar.sql: madar + 4 digits for everyone.
-- Madar usernames (approved 2026-12-31): first name + 4 digits, lowercase,
-- no spaces, and never any part of the email address. This applies to both
-- Google continue and email registration. Email registration has no name at
-- account creation, and an Arabic or otherwise unusable first name falls
-- back to the clean base "madar" (for example madar4821).

begin;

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
  -- Serialize generation so two simultaneous registrations cannot pick the
  -- same candidate before either profile row is visible.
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

-- Rename existing usernames that were derived from the email local part.
-- A full_name that merely copies the old username is cleared so the old
-- email-derived value does not remain visible as the person's name.
do $$
declare
  target record;
  new_username text;
begin
  for target in
    select p.id, p.username, p.full_name
    from public.profiles p
    cross join lateral (
      select left(lower(regexp_replace(split_part(p.email, '@', 1), '[^a-z0-9_.]', '', 'g')), 14) as email_base
    ) e
    where p.username = e.email_base
       or p.username ~ ('^' || regexp_replace(e.email_base, '([.])', '\\\1', 'g') || '[0-9]{4}$')
    order by p.created_at, p.id
  loop
    new_username := public.madar_generate_username(
      case when target.full_name = target.username then '' else target.full_name end,
      target.id,
      target.username
    );
    update public.profiles
    set username = new_username,
        full_name = case when full_name = target.username then '' else full_name end,
        updated_at = now()
    where id = target.id;
  end loop;
end;
$$;

commit;
