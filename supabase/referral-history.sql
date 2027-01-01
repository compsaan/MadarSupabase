-- Madar referral history (owner-approved 2027-01-01): each user sees
-- his own invitees, who deposited and who has not yet, and the total
-- invited count. Username only -- never email or full name.
create or replace function public.madar_referral_status()
returns jsonb language plpgsql security definer
set search_path = public as $$
declare uid uuid := auth.uid(); code text; stats jsonb; invitees jsonb;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  select referral_code into code from public.profiles where id = uid;
  select coalesce(jsonb_agg(row_to_json(i) order by i.joined_at desc), '[]'::jsonb)
  into invitees from (
    select p.username,
           (select username from public.profiles where id = uid) as inviter_username,
           p.created_at as joined_at,
           exists (select 1 from public.transactions t
                   where t.user_id = p.id and t.type = 'deposit'
                     and t.status = 'completed') as has_deposit,
           coalesce((select sum(t.amount) from public.transactions t
                     where t.user_id = p.id and t.type = 'deposit'
                       and t.status = 'completed'), 0) as total_deposited,
           coalesce((select sum(r.reward_amount) from public.referral_rewards r
                     where r.referrer_id = uid and r.referee_id = p.id
                       and r.status = 'completed'), 0) as reward_total
    from public.profiles p
    where p.referred_by = uid and p.registration_complete
    order by p.created_at desc
    limit 100) i;
  select jsonb_build_object(
    'friends', (select count(*) from public.profiles
                where referred_by = uid and registration_complete),
    'deposited_friends', (select count(*) from public.profiles p
      where p.referred_by = uid and p.registration_complete
        and exists (select 1 from public.transactions t
                    where t.user_id = p.id and t.type = 'deposit'
                      and t.status = 'completed')),
    'total_reward', coalesce((select sum(reward_amount)
      from public.referral_rewards
      where referrer_id = uid and status = 'completed'), 0),
    'rewards_count', (select count(*) from public.referral_rewards
      where referrer_id = uid and status = 'completed'))
  into stats;
  return stats || jsonb_build_object(
    'referral_code', coalesce(code, ''),
    'inviter_username', (select username from public.profiles
                         where id = (select referred_by from public.profiles where id = uid)),
    'has_deposit', public.madar_has_completed_deposit(uid),
    'not_deposited_friends',
      (stats->>'friends')::int - (stats->>'deposited_friends')::int,
    'invitees', invitees);
end $$;
revoke all on function public.madar_referral_status() from public, anon;
grant execute on function public.madar_referral_status() to authenticated;
