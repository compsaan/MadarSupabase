-- Madar rewards program + separate referral system (owner-approved
-- 2027-01-01). Daily point only by pressing the button inside the
-- rewards program (never by merely logging in). 1 point = 0.10 USDT,
-- 100 points = 10 USDT gift. Collecting points needs no deposit, but
-- submitting a gift request requires a completed deposit, and the
-- gift is credited only after admin approval. Referral is separate:
-- 10% of a friend's ACCEPTED deposit, only if the referrer has a
-- completed deposit of his own; no reward before acceptance.

create table if not exists public.reward_points (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  points integer not null default 0 check (points >= 0),
  updated_at timestamptz not null default now()
);
create table if not exists public.reward_claims (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  claim_date date not null,
  created_at timestamptz not null default now(),
  unique (user_id, claim_date)
);
create table if not exists public.reward_gift_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  points integer not null default 100,
  amount numeric not null default 10,
  status text not null default 'pending'
    check (status in ('pending','completed','rejected')),
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
create unique index if not exists reward_gift_one_pending
  on public.reward_gift_requests (user_id) where status = 'pending';
create table if not exists public.referral_rewards (
  id uuid primary key default gen_random_uuid(),
  referrer_id uuid not null references public.profiles(id) on delete cascade,
  referee_id uuid not null references public.profiles(id) on delete cascade,
  deposit_tx_id uuid not null unique references public.transactions(id) on delete cascade,
  deposit_amount numeric not null,
  reward_amount numeric not null,
  status text not null check (status in ('completed','ineligible')),
  created_at timestamptz not null default now()
);
alter table public.reward_points enable row level security;
alter table public.reward_claims enable row level security;
alter table public.reward_gift_requests enable row level security;
alter table public.referral_rewards enable row level security;
-- No direct client access: everything goes through the RPCs below.

create or replace function public.madar_has_completed_deposit(p_user uuid)
returns boolean language sql stable security definer
set search_path = public as $$
  select exists (select 1 from public.transactions
                 where user_id = p_user and type = 'deposit'
                   and status = 'completed');
$$;
revoke all on function public.madar_has_completed_deposit(uuid) from public;

create or replace function public.madar_rewards_status()
returns jsonb language plpgsql security definer
set search_path = public as $$
declare
  uid uuid := auth.uid();
  today date := (now() at time zone 'Asia/Damascus')::date;
  pts integer; claimed boolean; gift jsonb; week jsonb;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  insert into public.reward_points (user_id) values (uid)
    on conflict (user_id) do nothing;
  select points into pts from public.reward_points where user_id = uid;
  select exists (select 1 from public.reward_claims
                 where user_id = uid and claim_date = today) into claimed;
  select coalesce(jsonb_agg(to_char(d,'YYYY-MM-DD') order by d), '[]'::jsonb)
    into week
    from (select claim_date d from public.reward_claims
          where user_id = uid
            and claim_date > today - 7) s;
  select to_jsonb(g) into gift from (
    select id, points, amount, status, created_at
    from public.reward_gift_requests
    where user_id = uid and status = 'pending'
    order by created_at desc limit 1) g;
  return jsonb_build_object(
    'points', pts, 'claimed_today', claimed, 'week_claims', week,
    'has_deposit', public.madar_has_completed_deposit(uid),
    'pending_gift', gift);
end $$;
revoke all on function public.madar_rewards_status() from public, anon;
grant execute on function public.madar_rewards_status() to authenticated;

create or replace function public.madar_claim_daily_point()
returns jsonb language plpgsql security definer
set search_path = public as $$
declare
  uid uuid := auth.uid();
  today date := (now() at time zone 'Asia/Damascus')::date;
  pts integer;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  insert into public.reward_claims (user_id, claim_date)
  values (uid, today)
  on conflict (user_id, claim_date) do nothing;
  if not found then raise exception 'ALREADY_CLAIMED'; end if;
  insert into public.reward_points (user_id, points, updated_at)
  values (uid, 1, now())
  on conflict (user_id) do update
    set points = public.reward_points.points + 1, updated_at = now()
  returning points into pts;
  return jsonb_build_object('points', pts, 'claimed_today', true);
end $$;
revoke all on function public.madar_claim_daily_point() from public, anon;
grant execute on function public.madar_claim_daily_point() to authenticated;

create or replace function public.madar_request_reward_gift()
returns jsonb language plpgsql security definer
set search_path = public as $$
declare
  uid uuid := auth.uid();
  pts integer; req public.reward_gift_requests%rowtype;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  if not public.madar_has_completed_deposit(uid) then
    raise exception 'DEPOSIT_REQUIRED';
  end if;
  select points into pts from public.reward_points
   where user_id = uid for update;
  if pts is null or pts < 100 then raise exception 'NOT_ENOUGH_POINTS'; end if;
  if exists (select 1 from public.reward_gift_requests
             where user_id = uid and status = 'pending') then
    raise exception 'GIFT_ALREADY_PENDING';
  end if;
  update public.reward_points
     set points = points - 100, updated_at = now()
   where user_id = uid returning points into pts;
  insert into public.reward_gift_requests (user_id, points, amount)
  values (uid, 100, 10) returning * into req;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (uid, 'reward_gift_pending', 'طلب هدية قيد المعالجة',
          '10.00 USDT', 'rewards', 'reward-gift-pending:' || req.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  -- Admin-only external alert (same routing as new money requests):
  -- a row owned by the requester would land in his bell, so the admin
  -- alert uses its own type and is excluded from the customer bell by
  -- the platform filter, exactly like deposit_new.
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (uid, 'reward_gift_new', 'طلب هدية جديد',
          '10.00 USDT', 'admin-requests', 'reward-gift-new:' || req.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  return jsonb_build_object('points', pts, 'gift', to_jsonb(req));
end $$;
revoke all on function public.madar_request_reward_gift() from public, anon;
grant execute on function public.madar_request_reward_gift() to authenticated;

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
    'has_deposit', public.madar_has_completed_deposit(uid),
    'not_deposited_friends',
      (stats->>'friends')::int - (stats->>'deposited_friends')::int,
    'invitees', invitees);
end $$;
revoke all on function public.madar_referral_status() from public, anon;
grant execute on function public.madar_referral_status() to authenticated;

-- Referral reward: fires only when a deposit becomes completed
-- (admin acceptance). 10% to the referrer, only if the referrer has
-- a completed deposit of his own at that moment.
create or replace function public.madar_referral_on_deposit_completed()
returns trigger language plpgsql security definer
set search_path = public as $$
declare
  referrer uuid; reward numeric;
begin
  select referred_by into referrer from public.profiles where id = new.user_id;
  if referrer is null or referrer = new.user_id then return new; end if;
  reward := round(new.amount * 0.10, 2);
  if reward <= 0 then return new; end if;
  if public.madar_has_completed_deposit(referrer) then
    insert into public.referral_rewards
      (referrer_id, referee_id, deposit_tx_id, deposit_amount, reward_amount, status)
    values (referrer, new.user_id, new.id, new.amount, reward, 'completed')
    on conflict (deposit_tx_id) do nothing;
    if found then
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (referrer, 'USDT', reward, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
      insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
      values (referrer, 'referral_reward', 'حصل على مكافأة إحالة',
              trim(to_char(reward, 'FM999999999990.00')) || ' USDT',
              'referral', 'referral-reward:' || new.id)
      on conflict (dedupe_key) where dedupe_key is not null do nothing;
    end if;
  else
    insert into public.referral_rewards
      (referrer_id, referee_id, deposit_tx_id, deposit_amount, reward_amount, status)
    values (referrer, new.user_id, new.id, new.amount, reward, 'ineligible')
    on conflict (deposit_tx_id) do nothing;
  end if;
  return new;
end $$;
drop trigger if exists on_deposit_completed_referral on public.transactions;
create trigger on_deposit_completed_referral
  after update of status on public.transactions
  for each row
  when (new.type = 'deposit' and new.status = 'completed'
        and old.status is distinct from 'completed')
  execute function public.madar_referral_on_deposit_completed();

-- Admin: gift requests list + decision (approve credits 10 USDT,
-- reject refunds the 100 points). Atomic and once-only.
create or replace function public.madar_admin_reward_requests(p_token text)
returns jsonb language plpgsql security definer
set search_path = public, extensions as $$
declare result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result from (
    select g.id, g.user_id, p.username, p.email, g.points, g.amount,
           g.status, g.created_at, g.decided_at
    from public.reward_gift_requests g
    join public.profiles p on p.id = g.user_id
    order by (g.status = 'pending') desc, g.created_at desc
    limit 100) d;
  return jsonb_build_object('ok', true, 'requests', result);
end $$;
revoke all on function public.madar_admin_reward_requests(text) from public;
grant execute on function public.madar_admin_reward_requests(text) to anon, authenticated;

create or replace function public.madar_admin_decide_reward(
  p_token text, p_id uuid, p_approve boolean)
returns jsonb language plpgsql security definer
set search_path = public, extensions as $$
declare req public.reward_gift_requests%rowtype;
begin
  perform public.madar_require_admin_token(p_token);
  select * into req from public.reward_gift_requests
   where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if req.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;
  update public.reward_gift_requests
     set status = case when p_approve then 'completed' else 'rejected' end,
         decided_at = now()
   where id = req.id returning * into req;
  if p_approve then
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (req.user_id, 'USDT', req.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  else
    insert into public.reward_points (user_id, points, updated_at)
    values (req.user_id, req.points, now())
    on conflict (user_id) do update
      set points = public.reward_points.points + excluded.points,
          updated_at = now();
  end if;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (req.user_id,
          case when p_approve then 'reward_gift_approved' else 'reward_gift_rejected' end,
          case when p_approve then 'هدية ناجحة' else 'فشل الهدية' end,
          trim(to_char(req.amount, 'FM999999999990.00')) || ' USDT',
          'rewards', 'reward-gift-pending:' || req.id)
  on conflict (dedupe_key) where dedupe_key is not null do update
    set type = excluded.type, title_ar = excluded.title_ar,
        body_ar = excluded.body_ar, link = excluded.link,
        is_read = false, read_at = null, created_at = now(),
        push_claimed_at = null, push_sent_at = null, push_result = null,
        push_attempts = 0,
        push_generation = public.notifications.push_generation + 1
    where public.notifications.user_id = excluded.user_id;
  return jsonb_build_object('ok', true, 'request', to_jsonb(req));
end $$;
revoke all on function public.madar_admin_decide_reward(text, uuid, boolean) from public;
grant execute on function public.madar_admin_decide_reward(text, uuid, boolean)
  to anon, authenticated;

-- External push for the new notification types (same exactly-once
-- claim path as money notifications).
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type = any (array['deposit_new','deposit_approved','deposit_rejected',
    'withdrawal_new','withdrawal_approved','withdrawal_rejected',
    'transfer_new','transfer_approved','transfer_rejected',
    'transfer_pending_in','transfer_rejected_in','admin_message',
    'reward_gift_new','reward_gift_approved','reward_gift_rejected',
    'referral_reward']))
  execute function madar_fire_deposit_push();
drop trigger if exists on_money_notification_result_push on public.notifications;
create trigger on_money_notification_result_push
  after update of type on public.notifications
  for each row
  when ((old.type is distinct from new.type)
    and (new.push_sent_at is null)
    and (new.type = any (array['deposit_approved','deposit_rejected',
      'withdrawal_approved','withdrawal_rejected','transfer_approved',
      'transfer_rejected','transfer_rejected_in',
      'reward_gift_approved','reward_gift_rejected'])))
  execute function madar_fire_deposit_push();
