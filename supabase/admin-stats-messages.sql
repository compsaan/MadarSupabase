-- Madar admin: quick stats, segmented admin messages, and prepared
-- withdrawal/transfer decisions (owner-approved 2026-12-31).
-- Withdrawal/transfer are NOT enabled in the customer platform yet;
-- this only prepares the admin side and the decision rules so they
-- work the moment the platform enables them. Money rule unchanged:
-- nothing completes before the owner's approval, each decision is
-- atomic and once-only, and the bell + external push reflect it.
--
-- Prepared balance rules (to be matched by the platform when it
-- enables withdrawal/transfer): the amount is deducted/reserved from
-- the sender at request creation. Approval of a withdrawal therefore
-- moves no balance (the owner sends externally, then approves);
-- rejection refunds the sender. Approval of a transfer credits the
-- recipient; rejection refunds the sender.

alter table public.transactions
  add column if not exists counterparty_user_id uuid
    references public.profiles(id) on delete set null,
  add column if not exists destination_address text not null default '';

-- Quick stats for the admin panel. Admin session token required.
create or replace function public.madar_admin_stats(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  used_bytes bigint;
  limit_bytes constant bigint := 500 * 1000 * 1000; -- free-plan 500 MB
begin
  perform public.madar_require_admin_token(p_token);
  used_bytes := pg_database_size(current_database());
  return jsonb_build_object(
    'ok', true,
    'db_used_mb', round(used_bytes / 1000000.0, 1),
    'db_remaining_mb', round(greatest(limit_bytes - used_bytes, 0) / 1000000.0, 1),
    'db_limit_mb', 500,
    'db_percent', round(used_bytes * 100.0 / limit_bytes, 1),
    'users_total', (select count(*) from public.profiles
                     where registration_complete),
    'users_today', (select count(*) from public.profiles
                     where registration_complete
                       and created_at >= date_trunc('day',
                             now() at time zone 'Asia/Damascus')
                             at time zone 'Asia/Damascus'),
    'pending_deposits', (select count(*) from public.transactions
                          where type = 'deposit' and status = 'pending'),
    'pending_withdrawals', (select count(*) from public.transactions
                             where type in ('withdraw', 'withdrawal')
                               and status = 'pending'),
    'pending_transfers', (select count(*) from public.transactions
                           where type = 'transfer' and status = 'pending'),
    'checked_at', now()
  );
end;
$$;
revoke all on function public.madar_admin_stats(text) from public;
grant execute on function public.madar_admin_stats(text) to anon, authenticated;

-- Audience for one segment. Internal helper: no client grant.
create or replace function public.madar_admin_segment_users(p_segment text)
returns setof uuid
language sql
security definer
set search_path = public
stable
as $$
  select p.id
  from public.profiles p
  where p.registration_complete
    and case p_segment
      when 'all' then true
      when 'verified' then p.kyc_status in ('verified', 'approved', 'completed')
      when 'deposited' then exists (
        select 1 from public.transactions t
        where t.user_id = p.id and t.type = 'deposit'
          and t.status = 'completed')
      when 'not_deposited' then not exists (
        select 1 from public.transactions t
        where t.user_id = p.id and t.type = 'deposit'
          and t.status = 'completed')
      when 'new_7d' then p.created_at >= now() - interval '7 days'
      else false
    end;
$$;
revoke all on function public.madar_admin_segment_users(text)
  from public, anon, authenticated;

-- How many users a segment message would reach, before sending.
create or replace function public.madar_admin_audience(
  p_token text, p_segment text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
begin
  perform public.madar_require_admin_token(p_token);
  if p_segment not in ('all', 'verified', 'deposited', 'not_deposited', 'new_7d') then
    raise exception 'BAD_SEGMENT';
  end if;
  return jsonb_build_object(
    'ok', true,
    'segment', p_segment,
    'recipients', (select count(*) from public.madar_admin_segment_users(p_segment))
  );
end;
$$;
revoke all on function public.madar_admin_audience(text, text) from public;
grant execute on function public.madar_admin_audience(text, text)
  to anon, authenticated;

-- Send one short admin message to a segment: one bell row per user
-- (type admin_message, 30-day system retention) and the external push
-- fires from the notification trigger through send-push, exactly once
-- per row. Returns the batch id so delivery can be checked.
create or replace function public.madar_admin_send_message(
  p_token text, p_segment text, p_title text, p_body text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  batch uuid := gen_random_uuid();
  title text := trim(coalesce(p_title, ''));
  body text := trim(coalesce(p_body, ''));
  n integer;
begin
  perform public.madar_require_admin_token(p_token);
  if p_segment not in ('all', 'verified', 'deposited', 'not_deposited', 'new_7d') then
    raise exception 'BAD_SEGMENT';
  end if;
  if length(title) < 1 or length(title) > 60 then
    raise exception 'BAD_TITLE';
  end if;
  if length(body) < 1 or length(body) > 200 then
    raise exception 'BAD_BODY';
  end if;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  select u, 'admin_message', title, body, 'home',
         'admin-msg:' || batch || ':' || u
  from public.madar_admin_segment_users(p_segment) as u
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object(
    'ok', true, 'batch_id', batch, 'segment', p_segment, 'recipients', n
  );
end;
$$;
revoke all on function public.madar_admin_send_message(text, text, text, text)
  from public;
grant execute on function public.madar_admin_send_message(text, text, text, text)
  to anon, authenticated;

-- Delivery of one sent batch: bell rows created, external pushes
-- accepted by FCM, still in flight, and users with no device token.
create or replace function public.madar_admin_message_status(
  p_token text, p_batch uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
begin
  perform public.madar_require_admin_token(p_token);
  return (
    select jsonb_build_object(
      'ok', true,
      'recipients', count(*),
      'push_accepted', count(*) filter (
        where push_result like 'fcm_accepted:%'
          and push_result not like 'fcm_accepted:0/%'),
      'push_no_device', count(*) filter (where push_result = 'no_tokens'),
      'push_pending', count(*) filter (where push_sent_at is null)
    )
    from public.notifications
    where dedupe_key like 'admin-msg:' || p_batch || ':%'
  );
end;
$$;
revoke all on function public.madar_admin_message_status(text, uuid) from public;
grant execute on function public.madar_admin_message_status(text, uuid)
  to anon, authenticated;

-- Unified money requests for the admin pending/history lists:
-- deposit + withdrawal + transfer in one place.
create or replace function public.madar_admin_money_requests(p_token text)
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
    select t.id, t.type, t.user_id, p.username, p.email, t.asset_symbol,
           t.network, t.amount, t.status, t.tx_hash, t.created_at,
           t.decided_at, t.destination_address,
           cp.username as counterparty_username
    from public.transactions t
    join public.profiles p on p.id = t.user_id
    left join public.profiles cp on cp.id = t.counterparty_user_id
    where t.type in ('deposit', 'withdraw', 'withdrawal', 'transfer')
    order by (t.status = 'pending') desc, t.created_at desc
    limit 200
  ) d;
  return jsonb_build_object('ok', true, 'requests', result);
end;
$$;
revoke all on function public.madar_admin_money_requests(text) from public;
grant execute on function public.madar_admin_money_requests(text)
  to anon, authenticated;

-- One decision entry for every money type. Deposit keeps its exact
-- existing behaviour; withdrawal/transfer follow the prepared rules
-- at the top of this file. Atomic and once-only for all three.
create or replace function public.madar_admin_decide_money(
  p_token text, p_id uuid, p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  tx public.transactions%rowtype;
  amount_text text;
  kind text;
  ntype text;
  ntitle text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into tx from public.transactions
  where id = p_id
    and type in ('deposit', 'withdraw', 'withdrawal', 'transfer')
  for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if tx.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  kind := case when tx.type in ('withdraw', 'withdrawal')
               then 'withdrawal' else tx.type end;
  amount_text := trim(to_char(tx.amount, 'FM999999999990.00'));

  update public.transactions
  set status = case when p_approve then 'completed' else 'rejected' end,
      confirmed_at = case when p_approve then now() else confirmed_at end,
      decided_at = now(), decided_by = null
  where id = tx.id
  returning * into tx;

  if kind = 'deposit' and p_approve then
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  elsif kind = 'transfer' and p_approve then
    if tx.counterparty_user_id is null then
      raise exception 'TRANSFER_NO_RECIPIENT';
    end if;
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.counterparty_user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  elsif kind in ('withdrawal', 'transfer') and not p_approve then
    -- Refund the amount reserved at request creation.
    insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
    values (tx.user_id, 'USDT', tx.amount, now())
    on conflict (user_id, asset_symbol) do update
      set available_amount = public.balances.available_amount + excluded.available_amount,
          updated_at = now();
  end if;
  -- Withdrawal approval moves no balance: it was reserved at request
  -- creation and the owner sends externally before approving.

  ntype := kind || case when p_approve then '_approved' else '_rejected' end;
  ntitle := case ntype
    when 'deposit_approved' then 'إيداع ناجح'
    when 'deposit_rejected' then 'فشل الإيداع'
    when 'withdrawal_approved' then 'سحب ناجح'
    when 'withdrawal_rejected' then 'فشل السحب'
    when 'transfer_approved' then 'تحويل ناجح'
    when 'transfer_rejected' then 'فشل التحويل'
  end;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (tx.user_id, ntype, ntitle,
          amount_text || ' USDT' ||
            case when coalesce(tx.network, '') <> ''
                 then ' · ' || tx.network else '' end,
          'wallet', kind || '-' ||
            case when p_approve then 'approved' else 'rejected' end ||
            ':' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  if kind = 'transfer' and p_approve and tx.counterparty_user_id is not null then
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.counterparty_user_id, 'transfer_approved', 'تحويل ناجح',
            amount_text || ' USDT', 'wallet',
            'transfer-approved-in:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_money(text, uuid, boolean)
  from public;
grant execute on function public.madar_admin_decide_money(text, uuid, boolean)
  to anon, authenticated;

-- Prepared request alerts for withdrawal/transfer (no such rows can be
-- created until the platform enables them): the user gets a bell-only
-- "قيد المراجعة" row, the admin gets the external alert — the owner's
-- routing rule. Deposit keeps its existing trigger.
create or replace function public.madar_notify_new_money_request()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  recipient_id uuid;
  uname text;
  kind text := case when new.type in ('withdraw', 'withdrawal')
                    then 'withdrawal' else 'transfer' end;
begin
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (new.user_id, kind || '_pending', 'قيد المراجعة',
          trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT' ||
            case when coalesce(new.network, '') <> ''
                 then ' · ' || new.network else '' end,
          'wallet', kind || '-pending:' || new.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  insert into public.admin_alerts (transaction_id)
  values (new.id)
  on conflict (transaction_id) do nothing;

  select id into recipient_id from public.profiles where admin_alerts limit 1;
  if recipient_id is null then return new; end if;
  select username into uname from public.profiles where id = new.user_id;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (recipient_id, kind || '_new',
          case when kind = 'withdrawal'
               then 'طلب سحب جديد' else 'طلب تحويل جديد' end,
          coalesce(uname, '') || ' · ' ||
          trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT' ||
            case when coalesce(new.network, '') <> ''
                 then ' · ' || new.network else '' end,
          'admin', kind || '-new:' || new.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  return new;
end;
$$;
revoke all on function public.madar_notify_new_money_request()
  from public, anon, authenticated;

drop trigger if exists on_money_request_created_notify_admin
  on public.transactions;
create trigger on_money_request_created_notify_admin
  after insert on public.transactions
  for each row
  when (new.type in ('withdraw', 'withdrawal', 'transfer')
        and new.status = 'pending')
  execute function public.madar_notify_new_money_request();

-- External push now also fires for admin messages and for the
-- withdrawal/transfer decisions and new-request admin alerts.
-- Bell-only rows (deposit_pending / withdrawal_pending /
-- transfer_pending / price_alert) never fire here.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type in (
    'deposit_new', 'deposit_approved', 'deposit_rejected',
    'withdrawal_new', 'withdrawal_approved', 'withdrawal_rejected',
    'transfer_new', 'transfer_approved', 'transfer_rejected',
    'admin_message'))
  execute function public.madar_fire_deposit_push();
