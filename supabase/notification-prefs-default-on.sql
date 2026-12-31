-- Madar notification preferences on by default (approved 2026-12-31):
-- every new account starts with transactions, security and price
-- notifications enabled, and existing accounts that never changed a
-- preference get it enabled too. An explicit false (the user switched
-- it off) is always preserved.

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

-- Existing accounts with no preference row at all.
insert into public.user_preferences (user_id, prefs)
select p.id, jsonb_build_object(
  'notification_prefs', jsonb_build_object(
    'transactions', true,
    'security', true,
    'prices', true
  )
)
from public.profiles p
on conflict (user_id) do nothing;

-- Existing accounts: fill only the keys that were never set.
-- A stored false stays false.
update public.user_preferences up
set prefs = jsonb_set(
      coalesce(up.prefs, '{}'::jsonb),
      '{notification_prefs}',
      jsonb_build_object(
        'transactions',
          coalesce((up.prefs->'notification_prefs'->>'transactions')::boolean, true),
        'security',
          coalesce((up.prefs->'notification_prefs'->>'security')::boolean, true),
        'prices',
          coalesce((up.prefs->'notification_prefs'->>'prices')::boolean, true)
      ),
      true
    ),
    updated_at = now()
where up.prefs->'notification_prefs'->>'transactions' is null
   or up.prefs->'notification_prefs'->>'security' is null
   or up.prefs->'notification_prefs'->>'prices' is null;

commit;
