-- Madar internal transfer: the recipient is notified at request
-- creation (owner order 2026-12-31). The recipient gets a bell row
-- plus an external push saying the transfer is being processed, and
-- the pending transfer shows in their wallet history — with NO
-- amount credited before the owner's approval in admin. On the
-- decision the recipient gets the approved/rejected notification and
-- the history row updates to its final status. Sender and admin
-- routing are unchanged.

-- Wallet history: a user reads their own transactions AND transfers
-- addressed to them (counterparty), so a pending incoming transfer
-- is visible to the recipient before any decision.
drop policy if exists "own transactions read" on public.transactions;
create policy "own transactions read" on public.transactions
  for select to authenticated
  using (user_id = auth.uid() or counterparty_user_id = auth.uid());

-- New money request alerts: sender bell-only «قيد المراجعة», admin
-- external, and — for transfers — the recipient gets
-- «تحويل قيد المعالجة» in the bell with an external push (the push
-- trigger below includes transfer_pending_in). The recipient row is
-- inserted before the admin lookup so it never depends on an admin
-- recipient existing.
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

  if kind = 'transfer' and new.counterparty_user_id is not null then
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (new.counterparty_user_id, 'transfer_pending_in',
            'تحويل قيد المعالجة',
            trim(to_char(new.amount, 'FM999999999990.00')) || ' USDT',
            'transactions:' || new.id,
            'transfer-pending-in:' || new.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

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

-- External push also fires for the recipient's pending-transfer
-- notice and for the recipient's rejected notice. Bell-only rows
-- (deposit_pending / withdrawal_pending / transfer_pending /
-- price_alert) still never fire here.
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

-- Decision: same as withdraw-transfer.sql, plus the recipient is
-- notified on BOTH outcomes (approved credits them as before;
-- rejected tells them the transfer was not accepted, nothing was
-- credited, and the sender is refunded as before).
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
      insert into public.balances (user_id, asset_symbol, available_amount, updated_at)
      values (tx.user_id, 'USDT', tx.amount, now())
      on conflict (user_id, asset_symbol) do update
        set available_amount = public.balances.available_amount + excluded.available_amount,
            updated_at = now();
    end if;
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
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (tx.user_id, ntype, ntitle,
          amount_text || ' USDT' ||
            case when coalesce(tx.network, '') <> ''
                 then ' · ' || tx.network else '' end,
          'wallet', kind || '-' ||
            case when p_approve then 'approved' else 'rejected' end ||
            ':' || tx.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  if kind = 'transfer' and tx.counterparty_user_id is not null then
    insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
    values (tx.counterparty_user_id,
            case when p_approve then 'transfer_approved'
                 else 'transfer_rejected_in' end,
            case when p_approve then 'تحويل ناجح' else 'فشل التحويل' end,
            amount_text || ' USDT', 'transactions:' || tx.id,
            case when p_approve then 'transfer-approved-in:'
                 else 'transfer-rejected-in:' end || tx.id)
    on conflict (dedupe_key) where dedupe_key is not null do nothing;
  end if;

  return jsonb_build_object('ok', true, 'transaction', to_jsonb(tx));
end;
$$;
revoke all on function public.madar_admin_decide_money(text, uuid, boolean)
  from public;
grant execute on function public.madar_admin_decide_money(text, uuid, boolean)
  to anon, authenticated;
