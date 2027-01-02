-- Madar: all notifications enabled automatically (owner order 2027-01-02).
-- Transactions, security and price notifications are switched on for
-- every existing account, accounts without a preference row get one
-- with all three on, and the column default carries all three on for
-- any future row. The one-time flag lets the platform respect the
-- user's own toggles after this switch-on. New accounts already start
-- with all three on from handle_new_madar_user.

begin;

insert into public.user_preferences (user_id, prefs)
select p.id, jsonb_build_object(
  'notification_prefs', jsonb_build_object(
    'transactions', true,
    'security', true,
    'prices', true
  ),
  'notification_prefs_all_on', true
)
from public.profiles p
on conflict (user_id) do nothing;

update public.user_preferences
set prefs = jsonb_set(
      jsonb_set(
        coalesce(prefs, '{}'::jsonb),
        '{notification_prefs}',
        jsonb_build_object(
          'transactions', true,
          'security', true,
          'prices', true
        ),
        true
      ),
      '{notification_prefs_all_on}',
      'true'::jsonb,
      true
    ),
    updated_at = now();

alter table public.user_preferences
  alter column prefs set default
  '{"notification_prefs":{"transactions":true,"security":true,"prices":true},"notification_prefs_all_on":true}'::jsonb;

commit;
