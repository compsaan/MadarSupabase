-- Madar identity verification (KYC), activated 2027-01-01 at owner's order.
-- Documents arrive at original quality (data URLs, capped below) and
-- stored in kyc_submissions. RLS exposes a submission only to its owner;
-- the admin reads images only through the token-checked RPCs below, on
-- demand per request, never in the list. Nothing is verified before the
-- admin approves: submission only sets status 'pending'.

alter table public.kyc_submissions
  add column if not exists doc_type text not null default 'id_card',
  add column if not exists front_image text not null default '',
  add column if not exists back_image text not null default '',
  add column if not exists rejection_reason text not null default '',
  add column if not exists decided_at timestamptz;

create index if not exists kyc_submissions_user_created_idx
  on public.kyc_submissions(user_id, created_at desc);
create index if not exists kyc_submissions_pending_idx
  on public.kyc_submissions(created_at desc) where status = 'pending';

-- Own submission status for the customer screen (no images needed there,
-- but the owner may read their own row under the existing RLS policy).
create or replace function public.madar_kyc_status()
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  uid uuid := auth.uid();
  sub public.kyc_submissions%rowtype;
  prof_status text;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  select kyc_status into prof_status from public.profiles where id = uid;
  select * into sub from public.kyc_submissions
   where user_id = uid order by created_at desc limit 1;
  return jsonb_build_object(
    'ok', true,
    'kyc_status', coalesce(prof_status, 'not_started'),
    'submission', case when sub.id is null then null else jsonb_build_object(
      'id', sub.id, 'doc_type', sub.doc_type, 'status', sub.status,
      'rejection_reason', sub.rejection_reason,
      'created_at', sub.created_at, 'decided_at', sub.decided_at) end);
end $$;
revoke all on function public.madar_kyc_status() from public, anon;
grant execute on function public.madar_kyc_status() to authenticated;

-- Submit identity documents. Passport needs one image; ID card and
-- driving licence need front and back. Images are JPEG/PNG data URLs,
-- Original quality, no client compression: each photo up to
-- 5 MB (about 7.1M base64 characters), 10 MB for both.
create or replace function public.madar_submit_kyc(
  p_doc_type text, p_front text, p_back text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  uid uuid := auth.uid();
  prof public.profiles%rowtype;
  sub public.kyc_submissions%rowtype;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  if p_doc_type not in ('id_card', 'passport', 'driving_licence', 'residence_permit') then
    raise exception 'INVALID_DOC_TYPE';
  end if;
  if p_front is null or p_front !~ '^data:image/(jpeg|png|webp|heic|heif);base64,[A-Za-z0-9+/=]+$'
     or length(p_front) > 7100000 then
    raise exception 'INVALID_IMAGE';
  end if;
  if p_doc_type = 'passport' then
    p_back := '';
  elsif p_back is null or p_back !~ '^data:image/(jpeg|png|webp|heic|heif);base64,[A-Za-z0-9+/=]+$'
     or length(p_back) > 7100000 then
    raise exception 'INVALID_IMAGE';
  end if;

  select * into prof from public.profiles where id = uid for update;
  if not found then raise exception 'SESSION_EXPIRED'; end if;
  if prof.kyc_status in ('verified', 'approved', 'completed') then
    raise exception 'ALREADY_VERIFIED';
  end if;
  if exists (select 1 from public.kyc_submissions
              where user_id = uid and status = 'pending') then
    raise exception 'KYC_ALREADY_PENDING';
  end if;

  insert into public.kyc_submissions
    (user_id, doc_type, front_image, back_image, status)
  values (uid, p_doc_type, p_front, coalesce(p_back, ''), 'pending')
  returning * into sub;

  update public.profiles
     set kyc_status = 'pending', updated_at = now()
   where id = uid;

  -- One bell row for the user, converting to the result at decision
  -- time (same pattern as money requests), plus an admin-only alert
  -- row that never shows in the customer bell.
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (uid, 'kyc_pending', 'طلب تحقق من الهوية', 'kyc:' || sub.doc_type,
          'kyc', 'kyc-pending:' || sub.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (uid, 'kyc_new', 'طلب تحقق هوية جديد',
          coalesce(prof.username, ''), 'admin', 'kyc-new:' || sub.id)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;

  return jsonb_build_object('ok', true, 'kyc_status', 'pending',
    'submission', jsonb_build_object('id', sub.id, 'doc_type', sub.doc_type,
      'status', sub.status, 'created_at', sub.created_at));
end $$;
revoke all on function public.madar_submit_kyc(text, text, text) from public, anon;
grant execute on function public.madar_submit_kyc(text, text, text) to authenticated;

-- Admin: verification requests list (metadata only, no images).
create or replace function public.madar_admin_kyc_requests(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result from (
    select k.id, k.user_id, p.username, p.email, p.full_name,
           k.doc_type, k.status, k.rejection_reason,
           (k.back_image <> '') as has_back,
           k.created_at, k.decided_at
    from public.kyc_submissions k
    join public.profiles p on p.id = k.user_id
    order by (k.status = 'pending') desc, k.created_at desc
    limit 100) d;
  return jsonb_build_object('ok', true, 'requests', result);
end $$;
revoke all on function public.madar_admin_kyc_requests(text) from public;
grant execute on function public.madar_admin_kyc_requests(text) to anon, authenticated;

-- Admin: document images for one request, fetched only when the admin
-- opens that request.
create or replace function public.madar_admin_kyc_document(p_token text, p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare sub public.kyc_submissions%rowtype;
begin
  perform public.madar_require_admin_token(p_token);
  select * into sub from public.kyc_submissions where id = p_id;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  return jsonb_build_object('ok', true, 'id', sub.id, 'doc_type', sub.doc_type,
    'front_image', sub.front_image, 'back_image', sub.back_image);
end $$;
revoke all on function public.madar_admin_kyc_document(text, uuid) from public;
grant execute on function public.madar_admin_kyc_document(text, uuid) to anon, authenticated;

-- Admin decision: atomic and once-only. Approval marks the profile
-- verified; rejection stores the reason and lets the user resubmit.
-- The user's pending bell row converts to the result in the same row
-- and pushes externally (trigger below).
create or replace function public.madar_admin_decide_kyc(
  p_token text, p_id uuid, p_approve boolean, p_reason text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare sub public.kyc_submissions%rowtype;
begin
  perform public.madar_require_admin_token(p_token);
  select * into sub from public.kyc_submissions where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if sub.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;

  update public.kyc_submissions
     set status = case when p_approve then 'approved' else 'rejected' end,
         rejection_reason = case when p_approve then ''
                                 else left(coalesce(p_reason, ''), 300) end,
         decided_at = now(), updated_at = now()
   where id = sub.id
   returning * into sub;

  update public.profiles
     set kyc_status = case when p_approve then 'verified' else 'rejected' end,
         updated_at = now()
   where id = sub.user_id;

  insert into public.notifications (user_id, type, title_ar, body_ar, link, dedupe_key)
  values (sub.user_id,
          case when p_approve then 'kyc_approved' else 'kyc_rejected' end,
          case when p_approve then 'تم التحقق من الهوية' else 'لم يُقبل التحقق' end,
          case when p_approve then 'kyc:' || sub.doc_type
               else 'kyc:' || sub.doc_type || '|' ||
                    left(coalesce(p_reason, ''), 120) end,
          'kyc', 'kyc-pending:' || sub.id)
  on conflict (dedupe_key) where dedupe_key is not null do update
    set type = excluded.type, title_ar = excluded.title_ar,
        body_ar = excluded.body_ar, link = excluded.link,
        is_read = false, read_at = null, created_at = now(),
        push_claimed_at = null, push_sent_at = null, push_result = null,
        push_attempts = 0,
        push_generation = public.notifications.push_generation + 1
    where public.notifications.user_id = excluded.user_id;

  return jsonb_build_object('ok', true, 'request', jsonb_build_object(
    'id', sub.id, 'status', sub.status, 'decided_at', sub.decided_at));
end $$;
revoke all on function public.madar_admin_decide_kyc(text, uuid, boolean, text) from public;
grant execute on function public.madar_admin_decide_kyc(text, uuid, boolean, text)
  to anon, authenticated;

-- External push for KYC events through the same exactly-once claim
-- path: kyc_new alerts the admin app only (send-push routes it),
-- kyc_approved/kyc_rejected reach the user. The full type list is
-- restated so earlier types keep firing.
drop trigger if exists on_deposit_notification_push on public.notifications;
create trigger on_deposit_notification_push
  after insert on public.notifications
  for each row
  when (new.type = any (array['deposit_new','deposit_approved','deposit_rejected',
    'withdrawal_new','withdrawal_approved','withdrawal_rejected',
    'transfer_new','transfer_approved','transfer_rejected',
    'transfer_pending_in','transfer_rejected_in','admin_message',
    'reward_gift_new','reward_gift_approved','reward_gift_rejected',
    'referral_reward','kyc_new','kyc_approved','kyc_rejected']))
  execute function public.madar_fire_deposit_push();
drop trigger if exists on_money_notification_result_push on public.notifications;
create trigger on_money_notification_result_push
  after update of type on public.notifications
  for each row
  when ((old.type is distinct from new.type)
    and (new.push_sent_at is null)
    and (new.type = any (array['deposit_approved','deposit_rejected',
      'withdrawal_approved','withdrawal_rejected','transfer_approved',
      'transfer_rejected','transfer_rejected_in',
      'reward_gift_approved','reward_gift_rejected',
      'kyc_approved','kyc_rejected'])))
  execute function public.madar_fire_deposit_push();

-- Admin: delete KYC document images after download + approval, so
-- images do not accumulate in the database. Only the image data is
-- cleared; the submission stays 'approved' and the profile stays
-- 'verified' — deleting the image never changes the user's status.
alter table public.kyc_submissions
  add column if not exists images_deleted_at timestamptz;

create or replace function public.madar_admin_kyc_requests(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result from (
    select k.id, k.user_id, p.username, p.email, p.full_name,
           k.doc_type, k.status, k.rejection_reason,
           (k.front_image <> '') as has_front,
           (k.back_image <> '') as has_back,
           k.images_deleted_at,
           k.created_at, k.decided_at
    from public.kyc_submissions k
    join public.profiles p on p.id = k.user_id
    order by (k.status = 'pending') desc, k.created_at desc
    limit 100) d;
  return jsonb_build_object('ok', true, 'requests', result);
end $$;
revoke all on function public.madar_admin_kyc_requests(text) from public;
grant execute on function public.madar_admin_kyc_requests(text) to anon, authenticated;

create or replace function public.madar_admin_delete_kyc_images(p_token text, p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare sub public.kyc_submissions%rowtype;
begin
  perform public.madar_require_admin_token(p_token);
  select * into sub from public.kyc_submissions where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if sub.status <> 'approved' then raise exception 'KYC_NOT_APPROVED'; end if;
  update public.kyc_submissions
     set front_image = '', back_image = '',
         images_deleted_at = coalesce(images_deleted_at, now()),
         updated_at = now()
   where id = sub.id
   returning * into sub;
  -- Deliberately no change to profiles.kyc_status or submission
  -- status: the user remains verified after image deletion.
  return jsonb_build_object('ok', true, 'id', sub.id, 'status', sub.status,
    'images_deleted_at', sub.images_deleted_at);
end $$;
revoke all on function public.madar_admin_delete_kyc_images(text, uuid) from public;
grant execute on function public.madar_admin_delete_kyc_images(text, uuid)
  to anon, authenticated;

-- Notification detail fix (2027-01-01): KYC bell rows store a structured
-- body "kyc:<doc_type>" (plus "|<rejection reason>" when rejected) so the
-- client renders the detail text and document type once, in the user's
-- language, instead of repeating the stored Arabic short text. Convert
-- existing rows in place; the rejection reason is preserved.
update public.notifications n
   set body_ar = 'kyc:' || k.doc_type ||
       case when n.type = 'kyc_rejected'
              and coalesce(n.body_ar, '') <> ''
              and n.body_ar <> 'راجع سبب الرفض وأعد الإرسال'
            then '|' || left(n.body_ar, 120) else '' end
  from public.kyc_submissions k
 where n.dedupe_key = 'kyc-pending:' || k.id
   and n.type in ('kyc_pending', 'kyc_approved', 'kyc_rejected')
   and n.body_ar not like 'kyc:%';

-- KYC status screens (2027-01-01, owner-approved previews): verified
-- screen shows document details with birth date and national number
-- masked. Only the birth YEAR and the last 4 of the national number
-- are stored; the full values the admin types are never kept.
-- Rejection note is optional: empty note rejects with no reason text.
alter table public.kyc_submissions
  add column if not exists verified_name text not null default '',
  add column if not exists verified_country text not null default '',
  add column if not exists verified_birth_year int,
  add column if not exists verified_national_last4 text not null default '';

create or replace function public.madar_kyc_status()
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare
  uid uuid := auth.uid();
  sub public.kyc_submissions%rowtype;
  prof_status text;
begin
  if uid is null then raise exception 'SESSION_EXPIRED'; end if;
  select kyc_status into prof_status from public.profiles where id = uid;
  select * into sub from public.kyc_submissions
   where user_id = uid order by created_at desc limit 1;
  return jsonb_build_object(
    'ok', true,
    'kyc_status', coalesce(prof_status, 'not_started'),
    'submission', case when sub.id is null then null else jsonb_build_object(
      'id', sub.id, 'doc_type', sub.doc_type, 'status', sub.status,
      'rejection_reason', sub.rejection_reason,
      'verified_name', sub.verified_name,
      'verified_country', sub.verified_country,
      'verified_birth_year', sub.verified_birth_year,
      'verified_national_last4', sub.verified_national_last4,
      'created_at', sub.created_at, 'decided_at', sub.decided_at) end);
end $$;
revoke all on function public.madar_kyc_status() from public, anon;
grant execute on function public.madar_kyc_status() to authenticated;

create or replace function public.madar_admin_kyc_requests(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
stable
as $$
declare result jsonb;
begin
  perform public.madar_require_admin_token(p_token);
  select coalesce(jsonb_agg(row_to_json(d) order by d.created_at desc), '[]'::jsonb)
  into result from (
    select k.id, k.user_id, p.username, p.email, p.full_name,
           k.doc_type, k.status, k.rejection_reason,
           k.verified_name, k.verified_country,
           k.verified_birth_year, k.verified_national_last4,
           (k.front_image <> '') as has_front,
           (k.back_image <> '') as has_back,
           k.images_deleted_at,
           k.created_at, k.decided_at
    from public.kyc_submissions k
    join public.profiles p on p.id = k.user_id
    order by (k.status = 'pending') desc, k.created_at desc
    limit 100) d;
  return jsonb_build_object('ok', true, 'requests', result);
end $$;
revoke all on function public.madar_admin_kyc_requests(text) from public;
grant execute on function public.madar_admin_kyc_requests(text) to anon, authenticated;

-- Admin saves document details for a pending or approved request.
-- Blank fields keep what is stored. Birth date: only the year is kept.
-- National number: only the last 4 characters are kept.
create or replace function public.madar_admin_save_kyc_details(
  p_token text, p_id uuid, p_name text default '', p_country text default '',
  p_birth text default '', p_national text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  sub public.kyc_submissions%rowtype;
  birth_year int;
  national_clean text;
begin
  perform public.madar_require_admin_token(p_token);
  select * into sub from public.kyc_submissions where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if sub.status = 'rejected' then raise exception 'KYC_REJECTED'; end if;

  if coalesce(trim(p_birth), '') <> '' then
    birth_year := (regexp_match(trim(p_birth), '(\d{4})\s*$'))[1]::int;
    if birth_year is null or birth_year < 1900
       or birth_year > extract(year from now())::int then
      raise exception 'INVALID_BIRTH_DATE';
    end if;
  end if;
  national_clean := regexp_replace(coalesce(p_national, ''), '[^A-Za-z0-9]', '', 'g');
  if national_clean <> '' and length(national_clean) < 4 then
    raise exception 'INVALID_NATIONAL_NUMBER';
  end if;

  update public.kyc_submissions set
    verified_name = case when coalesce(trim(p_name), '') <> ''
                         then left(trim(p_name), 120) else verified_name end,
    verified_country = case when coalesce(trim(p_country), '') <> ''
                            then left(trim(p_country), 80) else verified_country end,
    verified_birth_year = coalesce(birth_year, verified_birth_year),
    verified_national_last4 = case when national_clean <> ''
                                   then right(national_clean, 4)
                                   else verified_national_last4 end,
    updated_at = now()
  where id = sub.id
  returning * into sub;

  return jsonb_build_object('ok', true, 'id', sub.id,
    'verified_name', sub.verified_name,
    'verified_country', sub.verified_country,
    'verified_birth_year', sub.verified_birth_year,
    'verified_national_last4', sub.verified_national_last4);
end $$;
revoke all on function public.madar_admin_save_kyc_details(text, uuid, text, text, text, text) from public;
grant execute on function public.madar_admin_save_kyc_details(text, uuid, text, text, text, text)
  to anon, authenticated;
