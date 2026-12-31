-- Madar usernames (corrected 2026-12-31): madar + 4 digits for everyone,
-- both Google continue and email registration. Lowercase, no spaces, and
-- never derived from the email address or the person's name (Arabic or not).
-- Example: madar4821.

begin;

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
  candidate text;
begin
  -- Serialize generation so two simultaneous registrations cannot pick the
  -- same candidate before either profile row is visible.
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

-- Rename every existing username that does not already match madar + 4 digits.
do $$
declare
  target record;
begin
  for target in
    select id, username
    from public.profiles
    where username !~ '^madar[0-9]{4}$'
    order by created_at, id
  loop
    update public.profiles
    set username = public.madar_generate_username('', target.id, target.username),
        updated_at = now()
    where id = target.id;
  end loop;
end;
$$;

commit;
