-- Madar transfer external push (owner correction 2026-12-31).
-- The recipient gets an external push when the transfer request is
-- created AND another when it is decided; the sender gets the
-- decision push. The bell row itself still transforms in place
-- (pending -> success/failure), so there is never a second internal
-- row. push_generation separates the two external events on the same
-- row: send-push claims and finalises only its own generation, and
-- the app dedupes by notification_id:generation, so the decision
-- push is not swallowed as a redelivery of the pending push.
alter table public.notifications
  add column if not exists push_generation integer not null default 0;

-- Decision: balances/status are unchanged from the previous version.
-- Only the notification writes change: upsert on the pending row's
-- dedupe_key transforms that row, and the fallback insert (pending
-- row missing) creates the single result row under the same key.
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

  if kind = 'transfer' and p_approve and tx.counterparty_user_id is null then
    raise exception 'TRANSFER_NO_RECIPIENT';
  end if;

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
  elsif kind in ('withdrawal', 'transfer') then
    -- Release the reservation made at request creation.
    update public.balances
    set reserved_amount = greatest(reserved_amount - tx.amount, 0),
        updated_at = now()
    where user_id = tx.user_id and asset_symbol = 'USDT';
    if kind = 'transfer' and p_approve then
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.counterparty_user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    elsif not p_approve then
      -- Refund the reserved amount to the sender/requester.
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    end if;
    -- Withdrawal approval moves no available balance: it was reserved
    -- at request creation and the owner sends externally first.
  end if;

  ntype := kind || case when p_approve then '_approved' else '_rejected' end;
  ntitle := case ntype
    when 'deposit_approved' then 'إيداع ناجح'
    when 'deposit_rejected' then 'فشل الإيداع'
    when 'withdrawal_approved' then 'سحب ناجح'
    when 'withdrawal_rejected' then 'فشل السحب'
    when 'transfer_approved' then 'تحويل ناجح'
    when 'transfer_rejected' then 'فشل التحويل'
  end;

  -- Transform the requester's pending bell row in place. Bumping
  -- push_generation and resetting the push claim fields lets the
  -- update trigger below send the external result push for this
  -- same row as a new event.
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (tx.user_id, ntype, ntitle,
          amount_text || ' USDT' ||
            case when coalesce(tx.network, '') <> ''
                 then ' · ' || tx.network else '' end,
          'wallet', kind || '-pending:' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do update
    set type = excluded.type,
        title_ar = excluded.title_ar,
        body_ar = excluded.body_ar,
        link = excluded.link,
        is_read = false,
        read_at = null,
        created_at = now(),
        push_claimed_at = null,
        push_sent_at = null,
        push_result = null,
        push_attempts = 0,
        push_generation = public.notifications.push_generation + 1
    where public.notifications.user_id = excluded.user_id;

  if kind = 'transfer' and tx.counterparty_user_id is not null then
    -- Same in-place transform for the recipient's pending row, on
    -- both outcomes. Rejection keeps its recipient wording type.
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.counterparty_user_id,
            case when p_approve then 'transfer_approved'
                 else 'transfer_rejected_in' end,
            case when p_approve then 'تحويل ناجح' else 'فشل التحويل' end,
            amount_text || ' USDT', 'transactions:' || tx.id,
            'transfer-pending-in:' || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do update
      set type = excluded.type,
          title_ar = excluded.title_ar,
          body_ar = excluded.body_ar,
          link = excluded.link,
          is_read = false,
          read_at = null,
          created_at = now(),
          push_claimed_at = null,
          push_sent_at = null,
          push_result = null,
          push_attempts = 0,
          push_generation = public.notifications.push_generation + 1
      where public.notifications.user_id = excluded.user_id;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_money(text, uuid, boolean)
  from public;
grant execute on function public.madar_admin_decide_money(text, uuid, boolean)
  to anon, authenticated;

-- External push on insert: admin new-request alerts, the transfer
-- recipient's pending notice, and result rows created by the
-- fallback path.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type in (
    'deposit_new', 'deposit_approved', 'deposit_rejected',
    'withdrawal_new', 'withdrawal_approved', 'withdrawal_rejected',
    'transfer_new', 'transfer_approved', 'transfer_rejected',
    'transfer_pending_in', 'transfer_rejected_in',
    'admin_message'))
  execute function public.madar_fire_deposit_push();

-- External push when a pending row transforms into its result. The
-- type-change condition keeps send-push's own claim/sent updates
-- (which never change type) from re-firing this trigger.
drop trigger if exists on_money_notification_result_push on public.notifications;
create trigger on_money_notification_result_push
  after update of type on public.notifications
  for each row
  when (old.type is distinct from new.type
        and new.push_sent_at is null
        and new.type in (
          'deposit_approved', 'deposit_rejected',
          'withdrawal_approved', 'withdrawal_rejected',
          'transfer_approved', 'transfer_rejected',
          'transfer_rejected_in'))
  execute function public.madar_fire_deposit_push();
