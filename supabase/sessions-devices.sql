-- Madar sessions & devices (owner-approved 2027-01-02).
-- Real sessions from Supabase Auth (auth.sessions): the customer sees
-- every signed-in device, can sign out any other session, or all other
-- devices at once. Deleting the session row revokes its refresh token;
-- the platform also polls madar_my_sessions, which raises
-- SESSION_EXPIRED when the caller's own session row is gone, so a
-- revoked device is signed out on its next check / reopen instead of
-- living on its access token until expiry.
-- The current session is identified by the session_id claim in the
-- caller's JWT, never by anything the client sends.

create or replace function public.madar_my_sessions()
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $$
declare
  me uuid := auth.uid();
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  rows jsonb;
begin
  if me is null then raise exception 'SESSION_EXPIRED'; end if;
  if current_id is not null and not exists (
    select 1 from auth.sessions where id = current_id and user_id = me
  ) then
    raise exception 'SESSION_EXPIRED';
  end if;
  select coalesce(jsonb_agg(item order by item_is_current desc, item_updated desc), '[]'::jsonb)
  into rows
  from (
    select
      jsonb_build_object(
        'id', s.id,
        'user_agent', coalesce(s.user_agent, ''),
        'created_at', s.created_at,
        'updated_at', s.updated_at,
        'is_current', s.id = current_id
      ) as item,
      (s.id = current_id) as item_is_current,
      s.updated_at as item_updated
    from auth.sessions s
    where s.user_id = me
      and (s.not_after is null or s.not_after > now())
    order by (s.id = current_id) desc, s.updated_at desc
    limit 50
  ) q;
  return jsonb_build_object('ok', true, 'sessions', rows);
end;
$$;
revoke all on function public.madar_my_sessions() from public;
grant execute on function public.madar_my_sessions() to authenticated;

-- Sign out one other session. The current session can never be
-- revoked from here (that is the normal logout button).
create or replace function public.madar_revoke_session(p_session_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  removed int;
begin
  if me is null then raise exception 'SESSION_EXPIRED'; end if;
  delete from auth.sessions
  where id = p_session_id and user_id = me
    and (current_id is null or id <> current_id);
  get diagnostics removed = row_count;
  return jsonb_build_object('ok', true, 'revoked', removed > 0);
end;
$$;
revoke all on function public.madar_revoke_session(uuid) from public;
grant execute on function public.madar_revoke_session(uuid) to authenticated;

-- Sign out every other device at once, keeping this one.
create or replace function public.madar_revoke_other_sessions()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  current_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  removed int;
begin
  if me is null then raise exception 'SESSION_EXPIRED'; end if;
  if current_id is null then raise exception 'SESSION_EXPIRED'; end if;
  delete from auth.sessions
  where user_id = me and id <> current_id;
  get diagnostics removed = row_count;
  return jsonb_build_object('ok', true, 'revoked_count', removed);
end;
$$;
revoke all on function public.madar_revoke_other_sessions() from public;
grant execute on function public.madar_revoke_other_sessions() to authenticated;
