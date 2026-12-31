-- Madar withdrawal + internal transfer enabled in the customer platform
-- (owner-approved 2026-12-31). Same money rules as prepared in
-- admin-stats-messages.sql: the amount is reserved (deducted from the
-- available balance) at request creation, the request stays pending,
-- and nothing shows completed before the owner's approval in admin.
-- Withdrawal approval moves no available balance (owner sends
-- externally, then approves); rejection refunds. Transfer approval
-- credits the recipient; rejection refunds the sender. Reserved
-- amounts are released on either decision.
--
-- Owner rule (2026-12-31): a transfer to a wrong / non-existent
-- username must not proceed at all — the recipient is verified BEFORE
-- any reservation or deduction, and nothing is deducted on failure.

-- Recipient check for the transfer screen, before any money moves.
create or replace function public.madar_check_transfer_recipient(
  p_username text
)
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $$
declare
  wanted text := lower(trim(regexp_replace(coalesce(p_username, ''), '^@', '')));
  found_user public.profiles%rowtype;
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;
  if wanted = '' then
    return jsonb_build_object('ok', true, 'exists', false, 'is_self', false);
  end if;
  select * into found_user from public.profiles
  where lower(username) = wanted and registration_complete;
  if not found then
    return jsonb_build_object('ok', true, 'exists', false, 'is_self', false);
  end if;
  return jsonb_build_object(
    'ok', true, 'exists', true,
    'is_self', found_user.id = auth.uid(),
    'username', found_user.username
  );
end;
$$;
revoke all on function public.madar_check_transfer_recipient(text) from public;
grant execute on function public.madar_check_transfer_recipient(text)
  to authenticated;

-- Withdrawal request: amount reserved at creation, pending until the
-- owner approves in admin. The pending bell row and the external
-- admin alert fire from the existing trigger on transactions.
create or replace function public.madar_create_withdrawal(
  p_amount numeric,
  p_network text,
  p_address text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  tx public.transactions%rowtype;
  bal public.balances%rowtype;
  clean_address text := trim(coalesce(p_address, ''));
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;
  if p_amount is null or p_amount < 1 or p_amount > 100000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  if p_network not in ('TRC20', 'ERC20', 'BEP20') then
    raise exception 'INVALID_NETWORK';
  end if;
  if p_network = 'TRC20' then
    if clean_address !~ '^T[1-9A-HJ-NP-Za-km-z]{33}$' then
      raise exception 'INVALID_ADDRESS';
    end if;
  else
    if clean_address !~ '^0x[0-9a-fA-F]{40}$' then
      raise exception 'INVALID_ADDRESS';
    end if;
  end if;

  select * into bal from public.balances
  where user_id = auth.uid() and asset_symbol = 'USDT'
  for update;
  if not found or bal.available_amount < p_amount then
    raise exception 'INSUFFICIENT_BALANCE';
  end if;

  update public.balances
  set available_amount = available_amount - p_amount,
      reserved_amount = reserved_amount + p_amount,
      updated_at = now()
  where user_id = auth.uid() and asset_symbol = 'USDT';

  insert into public.transactions
    (user_id, type, asset_symbol, network, amount, status, destination_address)
  values
    (auth.uid(), 'withdrawal', 'USDT', p_network, p_amount, 'pending', clean_address)
  returning * into tx;

  return to_jsonb(tx);
end;
$$;
revoke all on function public.madar_create_withdrawal(numeric, text, text)
  from public;
grant execute on function public.madar_create_withdrawal(numeric, text, text)
  to authenticated;

-- Internal transfer request to another user by username. The
-- recipient is verified first: a wrong or non-existent username (or
-- the sender themself) stops the transfer before any reservation or
-- deduction. Amount reserved at creation, pending until approval.
create or replace function public.madar_create_transfer(
  p_amount numeric,
  p_username text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  tx public.transactions%rowtype;
  bal public.balances%rowtype;
  recipient public.profiles%rowtype;
  wanted text := lower(trim(regexp_replace(coalesce(p_username, ''), '^@', '')));
begin
  if auth.uid() is null then raise exception 'SESSION_EXPIRED'; end if;

  -- Recipient first: nothing is reserved or deducted for a wrong,
  -- non-existent, or self username.
  if wanted = '' then raise exception 'USER_NOT_FOUND'; end if;
  select * into recipient from public.profiles
  where lower(username) = wanted and registration_complete;
  if not found then raise exception 'USER_NOT_FOUND'; end if;
  if recipient.id = auth.uid() then raise exception 'TRANSFER_TO_SELF'; end if;

  if p_amount is null or p_amount < 1 or p_amount > 100000 then
    raise exception 'INVALID_AMOUNT';
  end if;

  select * into bal from public.balances
  where user_id = auth.uid() and asset_symbol = 'USDT'
  for update;
  if not found or bal.available_amount < p_amount then
    raise exception 'INSUFFICIENT_BALANCE';
  end if;

  update public.balances
  set available_amount = available_amount - p_amount,
      reserved_amount = reserved_amount + p_amount,
      updated_at = now()
  where user_id = auth.uid() and asset_symbol = 'USDT';

  insert into public.transactions
    (user_id, type, asset_symbol, network, amount, status, counterparty_user_id)
  values
    (auth.uid(), 'transfer', 'USDT', '', p_amount, 'pending', recipient.id)
  returning * into tx;

  return to_jsonb(tx);
end;
$$;
revoke all on function public.madar_create_transfer(numeric, text) from public;
grant execute on function public.madar_create_transfer(numeric, text)
  to authenticated;

-- Decision: same as prepared, plus releasing the reserved amount on
-- either decision so reserved balances never stay stuck.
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
      -- Refund the reserved amount to the sender.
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
