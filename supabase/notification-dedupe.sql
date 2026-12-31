-- Madar notification dedupe (owner order 2026-12-31): a new money
-- request must appear once in the customer bell as «طلب تحويل» /
-- «طلب سحب» / «طلب إيداع» (the *_pending row). The *_new rows are
-- admin-only alerts: they exist so the push trigger can alert the
-- admin app externally, and their user_id is the admin-alerts
-- profile, so they leaked into that account's customer bell as a
-- duplicate «طلب تحويل جديد» next to «طلب تحويل». RLS now hides
-- admin-only rows from every customer session; the service-role
-- push sender is unaffected, so the admin external alert, the
-- recipient pending notice and the wallet history are unchanged.
drop policy if exists "own notifications read" on public.notifications;
create policy "own notifications read" on public.notifications
  for select to authenticated
  using (user_id = auth.uid()
         and type not in ('deposit_new', 'withdrawal_new', 'transfer_new'));
drop policy if exists "own notifications update" on public.notifications;
create policy "own notifications update" on public.notifications
  for update to authenticated
  using (user_id = auth.uid()
         and type not in ('deposit_new', 'withdrawal_new', 'transfer_new'))
  with check (user_id = auth.uid()
         and type not in ('deposit_new', 'withdrawal_new', 'transfer_new'));
