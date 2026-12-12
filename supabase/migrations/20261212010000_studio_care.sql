-- Forward-only, additive upgrade. No historical payments, dates or statuses are rewritten.
begin;
set local lock_timeout='5s';
revoke truncate, references, trigger on all tables in schema public from public, anon, authenticated;
drop policy if exists contact_insert_public on public.contact_messages;
do $$declare r record; begin
 for r in select oid::regprocedure as signature from pg_proc where pronamespace='public'::regnamespace
 and prorettype in ('trigger'::regtype,'event_trigger'::regtype) and pg_get_userbyid(proowner)=current_user loop
  execute format('revoke execute on function %s from public, anon, authenticated',r.signature);
 end loop;
 if to_regprocedure('public.update_updated_at_column()') is not null then
  alter function public.update_updated_at_column() set search_path='';
 end if;
end $$;
create index if not exists booking_assigned_idx on public.bookings(assigned_to);
create index if not exists booking_editor_idx on public.bookings(editor_id);
create index if not exists inquiry_owner_idx on public.contact_messages(owner_id);
create index if not exists payment_actor_idx on public.booking_payments(created_by);
create index if not exists notification_booking_idx on public.studio_notifications(booking_id);
create index if not exists admin_sessions_member_idx on studio_private.admin_sessions(user_id);

alter table public.bookings add column travel_decision text check(travel_decision in ('requested','approved','declined')),
 add column travel_decided_at timestamptz;
-- Only assigned studio users may publish gallery photographs to the client's private files.
alter table public.booking_files drop constraint booking_files_kind_check;
alter table public.booking_files add constraint booking_files_kind_check check(kind in ('reference','programme','brief','gallery'));
create function studio_private.gallery_guard() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.kind='gallery' and (not public.is_studio_team() or not public.studio_can_access_booking(new.booking_id)
 or not exists(select from public.bookings where id=new.booking_id and status='completed' and archived_at is null)
 or not exists(select from storage.objects where bucket_id='studio-files' and name=new.path and metadata->>'mimetype' in ('image/jpeg','image/png','image/webp')))
 then raise exception 'Choose an image for a completed shoot assigned to you.';end if;
 return new;
end $$;
create trigger authorize_gallery before insert on public.booking_files for each row execute function studio_private.gallery_guard();
create function studio_private.protect_quote() returns trigger language plpgsql security definer set search_path='' as $$
declare required numeric:=round(new.price*new.duration/2,2);
 net numeric:=coalesce(new.paid_amount,0)-coalesce(new.refunded_amount,0);
begin
 if new.transportation_fee is distinct from old.transportation_fee then
  new.travel_decision=case when new.transportation_fee>0 then 'requested' end;
  new.travel_decided_at=null;
 end if;
 if old.status in ('completed','cancelled') and new.transportation_fee is distinct from old.transportation_fee then raise exception 'Travel fees are locked for closed sessions.';end if;
 if new.status='completed' and old.status<>'completed' and new.travel_decision in ('requested','declined') then raise exception 'Resolve the travel quote with your client first.';end if;
 if new.status='confirmed' and (old.status<>'confirmed' or new.price*new.duration>old.price*old.duration) then
  if required is null or required<=0 or net<required or new.payment_state='refund_pending' then
    raise exception 'Verify the full 50%% session deposit and resolve outstanding refunds before confirmation.';
  end if;
  if new.travel_decision in ('requested','declined') then raise exception 'Obtain customer approval for the travel fee or remove it before confirming.';end if;
 end if;
 if new.payment_state in ('deposit_verified','partially_paid') and net>0 then
  if net<required then new.payment_state='partially_paid';
  elsif net=required then new.payment_state='deposit_verified'; end if;
 end if;
 if new.status='completed' and new.delivery_due is null and old.status<>'completed' then
  new.delivery_due=new.booking_date+(select delivery_days from public.studio_settings where id);
 end if;
 return new;
end $$;
create trigger protect_quote before update on public.bookings for each row execute function studio_private.protect_quote();

create or replace function public.studio_update_booking(p_id uuid,p_version bigint,p_changes jsonb,p_reason text default '') returns public.bookings language plpgsql security definer set search_path='' as $$
declare b public.bookings;n public.bookings;target uuid;role_name text;v text;begin
 b=studio_private.assert_booking_access(p_id,true);
 if b.version<>p_version then raise exception 'This booking changed while you were editing. Review the latest version before saving' using errcode='40001';end if;
 if b.archived_at is not null then raise exception 'Restore this archived booking before editing';end if;
 if p_changes ?| array['assigned_to','editor_id','support_ids','transportation_fee','booking_date','start_time','end_time'] and not public.is_studio_admin() then raise exception 'An admin must approve assignments, prices and schedule changes' using errcode='42501';end if;
 if p_changes ?| array['booking_date','start_time','end_time'] then raise exception 'Use an approved reschedule request to change a reserved time';end if;
 n=b;
 if p_changes ? 'status' then n.status=p_changes->>'status';end if;
 if n.status not in ('pending','confirmed','completed','cancelled') then raise exception 'Invalid booking status';end if;
 if n.status<>b.status and n.status='confirmed' and b.paid_amount-b.refunded_amount<=0 then raise exception 'Verify a received payment before confirming this booking';end if;
 if n.status<>b.status and n.status='completed' and b.status<>'confirmed' then raise exception 'Only a confirmed shoot can be marked completed';end if;
 if b.status in ('cancelled','completed') and n.status<>b.status then raise exception 'Closed bookings cannot be reopened. Create a new reservation';end if;
 if n.status='cancelled' and n.status<>b.status and(not public.is_studio_admin() or length(trim(p_reason))<5) then raise exception 'An admin must provide a cancellation reason';end if;
 if p_changes ? 'transportation_fee' then
 n.transportation_fee=(p_changes->>'transportation_fee')::numeric;
 if n.transportation_fee<0 or n.transportation_fee>100000 then raise exception 'Enter a valid transportation fee';end if;
 if n.transportation_fee<>b.transportation_fee and length(trim(p_reason))<5 then raise exception 'Explain the price adjustment';end if;
 end if;
 if p_changes ? 'assigned_to' then n.assigned_to=nullif(p_changes->>'assigned_to','')::uuid;end if;
 if p_changes ? 'editor_id' then n.editor_id=nullif(p_changes->>'editor_id','')::uuid;end if;
 if p_changes ? 'support_ids' then select coalesce(array_agg(value::uuid),'{}') into n.support_ids from jsonb_array_elements_text(p_changes->'support_ids');end if;
 foreach target in array array_remove(array[n.assigned_to,n.editor_id]||n.support_ids,null) loop
 if not exists(select 1 from public.users where id=target and role in ('staff','admin','superadmin','super_admin') and status='active') then raise exception 'Assign an active studio team member';end if;end loop;
 if cardinality(n.support_ids)>6 then raise exception 'Assign at most six support members';end if;
 if p_changes ? 'delivery_due' then n.delivery_due=nullif(p_changes->>'delivery_due','')::date;end if;
 if n.delivery_due<b.booking_date then raise exception 'Delivery cannot be due before the shoot';end if;
 if p_changes ? 'checklist' then
 if jsonb_typeof(p_changes->'checklist')<>'object' or (p_changes->'checklist')-array['contact','venue','brief','equipment','shoot','delivery']<>'{}'::jsonb then raise exception 'Invalid checklist';end if;
 if exists(select 1 from jsonb_each(p_changes->'checklist') where jsonb_typeof(value)<>'boolean') then raise exception 'Checklist values must be true or false';end if;
 n.checklist=p_changes->'checklist';end if;
 if p_changes ? 'needs_information' then n.needs_information=(p_changes->>'needs_information')::boolean;end if;
 if p_changes ? 'client_note' then n.client_note=left(trim(p_changes->>'client_note'),2000);end if;
 if p_changes ? 'gallery_url' then n.gallery_url=trim(p_changes->>'gallery_url');end if;
 if n.gallery_url<>'' and(n.gallery_url !~ '^https://[^/[:space:]]+/' or length(n.gallery_url)>2048) then raise exception 'Use a valid HTTPS gallery link';end if;
 if p_changes ? 'gallery_status' then n.gallery_status=p_changes->>'gallery_status';end if;
 if n.gallery_url is distinct from b.gallery_url then n.gallery_checked_at=null;end if;
 if coalesce((p_changes->>'gallery_access_checked')::boolean,false) then n.gallery_checked_at=now();end if;
 if n.gallery_status in ('ready','delivered') and((n.gallery_url='' and not exists(select 1 from public.booking_files where booking_id=b.id and kind='gallery')) or n.gallery_checked_at is null) then raise exception 'Check the gallery opens for the intended client, then acknowledge the access check';end if;
 if n.status='completed' and n.delivery_due is null and b.status='completed' and b.delivery_due is not null then raise exception 'Set a new gallery due date before saving.';end if;
 if n.status='completed' and b.status<>'completed' then
 n.delivery_due=coalesce(n.delivery_due,b.booking_date+(select delivery_days from public.studio_settings where id));
 if n.gallery_status='not_started' then n.gallery_status='editing';end if;end if;
 update public.bookings set status=n.status,transportation_fee=n.transportation_fee,total_price=price*duration+n.transportation_fee,
 assigned_to=n.assigned_to,editor_id=n.editor_id,support_ids=n.support_ids,delivery_due=n.delivery_due,checklist=n.checklist,needs_information=n.needs_information,
 client_note=n.client_note,gallery_url=n.gallery_url,gallery_status=n.gallery_status,gallery_checked_at=n.gallery_checked_at where id=p_id returning * into n;
 if length(trim(p_reason))>0 then insert into public.booking_notes(booking_id,internal,body,author_id,author_name,author_role) select p_id,true,'Change reason: '||left(trim(p_reason),1000),id,full_name,role from public.users where id=auth.uid();end if;
 if n.total_price<b.paid_amount-b.refunded_amount then raise exception 'Resolve the overpayment before reducing the booking price';end if;
 if n.total_price<>b.total_price then perform studio_private.refresh_payments(p_id);select * into n from public.bookings where id=p_id;end if;
 return n;
end $$;

-- Travel consent belongs to the client and the exact version of their quote.
create function public.studio_travel_decision(p_id uuid,p_version bigint,p_accept boolean) returns void
language plpgsql security definer set search_path='' as $$
begin
 if not public.is_active_studio_user() or p_accept is null then raise exception 'Sign in to review this fee'; end if;
 update public.bookings set travel_decision=case when p_accept then 'approved' else 'declined' end,travel_decided_at=now()
 where id=p_id and user_id=auth.uid() and version=p_version and travel_decision='requested'
 and archived_at is null and status in ('pending','confirmed');
 if not found then raise exception 'This quote has changed. Refresh your booking.'; end if;
end $$;
create function studio_private.travel_notice() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.travel_decision is null then return new; end if;
 insert into public.booking_notes(booking_id,internal,body,author_id,author_name,author_role)
 select new.id,false,'Transportation fee PHP '||new.transportation_fee||' · '||new.travel_decision,id,full_name,role from public.users where id=auth.uid();
 return new;
end $$;
create trigger travel_notice after update on public.bookings for each row when (new.travel_decision is distinct from old.travel_decision or new.transportation_fee is distinct from old.transportation_fee) execute function studio_private.travel_notice();

-- A payment concern may exist without a booking. Use the same private retry queue.
alter table public.booking_email_outbox alter column booking_id drop not null;
alter table public.booking_email_outbox add constraint nonbooking_notice check(booking_id is not null or kind in ('payment_case','case_resolved','studio_digest','urgent_notice','waiting_open','security_notice'));
create unique index studio_notice_once on public.booking_email_outbox(event_key) where booking_id is null;
alter table public.contact_messages add column member_id uuid references auth.users(id) on delete set null,
 add column case_receipt text, add column resolution text, add column resolved_at timestamptz, add column purpose text not null default 'inquiry';
create index contact_member_idx on public.contact_messages(member_id,created_at desc);
create index open_cases_idx on public.contact_messages(purpose,inquiry_state,created_at desc);
create unique index unique_waiting on public.contact_messages(member_id,service,preferred_date) where purpose='waitlist' and inquiry_state not in ('closed','booked');
create function studio_private.notice(k text,ek text,ref uuid,body text,client uuid default null) returns void
language plpgsql security definer set search_path='' as $$
declare dest text:='tutokpitikstudios@gmail.com';job uuid;
begin
 if client is not null then select email into dest from auth.users where id=client;end if;
 if dest is null then return;end if;
 insert into public.booking_email_outbox(kind,event_key,recipient,payload)
 values(k,ek,dest,jsonb_build_object('id',ref,'notice',body,'studio',client is null))
 on conflict do nothing returning id into job;
 if job is not null and k<>'studio_digest' then
  insert into public.studio_notifications(user_id,title)
  select id,left(body,180) from public.users where status='active' and
  ((client is null and role in ('admin','superadmin','super_admin')) or id=client);
 end if;
end $$;
create function studio_private.check_customer_reference() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.source='customer' and (trim(coalesce(new.reference,'')) !~ '^[A-Za-z0-9 -]{6,40}$' or new.reference !~ '[0-9A-Za-z]') then
  raise exception 'Check the reference on your GCash receipt.';end if;
 if new.source='customer' then new.reference=trim(new.reference);end if;
 return new;
end $$;
create trigger check_customer_reference before insert on public.booking_payments for each row execute function studio_private.check_customer_reference();
create function studio_private.track_payment_case() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.hold_reference is null then return new;end if;
 if tg_op='UPDATE' and old.owner_id is not null and new.owner_id is distinct from old.owner_id and not public.is_studio_superadmin() then
  raise exception 'This payment case already has an owner.';end if;
 if tg_op='INSERT' then
  if exists(select from public.bookings where client_request_id=new.hold_reference and user_id=auth.uid()) then raise exception 'Your booking was received. View it in your account before reporting a transfer.';end if;
  select customer into strict new.member_id from studio_private.booking_holds where id=new.hold_reference;
  new.purpose='payment';
  perform studio_private.notice('payment_case','case:'||new.id,new.id,'A customer reported a GCash transfer. Check Payment resolution in Inquiries before requesting any further payment.');
 elsif new.inquiry_state in ('closed','booked') and old.inquiry_state not in ('closed','booked') then
  if nullif(trim(new.resolution),'') is null then raise exception 'Record a resolution for the client before closing this case.';end if;
  new.resolved_at=now();
  update studio_private.booking_holds set released=true where id=new.hold_reference;
  perform studio_private.notice('case_resolved','resolved:'||new.id,new.id,'The studio has reviewed your GCash concern. Sign in to view the outcome. Please do not send another payment.',new.member_id);
 elsif old.resolved_at is not null and new.inquiry_state<>old.inquiry_state then raise exception 'Resolved cases are read only.';
 end if;
 return new;
end $$;
create trigger track_payment_case before insert or update on public.contact_messages for each row execute function studio_private.track_payment_case();
create or replace function public.studio_report_paid_hold(p_hold uuid,p_reference text) returns uuid
language plpgsql security definer set search_path='' as $$
declare h studio_private.booking_holds; u public.users; case_id uuid;
begin
 select * into h from studio_private.booking_holds where id=p_hold and customer=auth.uid() for update;
 if not found or not public.is_active_studio_user() then raise exception 'Hold unavailable'; end if;
 select id into case_id from public.contact_messages where hold_reference=p_hold;
 if found then return case_id; end if;
 if p_reference is null or p_reference !~ '[A-Za-z0-9]' or trim(p_reference) !~ '^[0-9A-Za-z -]{6,40}$' then raise exception 'Check the GCash transaction reference'; end if;
 select * into strict u from public.users where id=auth.uid();
 insert into public.contact_messages(name,email,subject,message,service,preferred_date,hold_reference)
 values(coalesce(u.full_name,'Studio customer'),u.email,'GCash payment reconciliation',
 format('Client reported a GCash transfer. Verify it against the studio ledger before confirming a booking or processing a refund. Hold %s. Session %s, %s to %s. Transaction reference %s.',h.id,h.shoot_date,h.starts,h.ends,trim(p_reference)),
 h.service,h.shoot_date,h.id)
 on conflict(hold_reference) do update set hold_reference=excluded.hold_reference returning id into case_id;
 return case_id;
end $$;
create function public.studio_report_with_proof(p_hold uuid,p_reference text,p_proof text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare ref uuid;
begin
 if trim(coalesce(p_reference,'')) !~ '[A-Za-z0-9]' then raise exception 'Check the GCash reference';end if;
 if p_proof is not null then perform studio_private.assert_receipt(p_proof);end if;
 ref=public.studio_report_paid_hold(p_hold,p_reference);
 if p_proof is not null then
  update public.contact_messages set case_receipt=p_proof where id=ref and member_id=auth.uid() and case_receipt is null and resolved_at is null;
 end if;
 return ref;
end $$;
revoke all on function public.studio_report_with_proof(uuid,text,text) from public,anon;
grant execute on function public.studio_report_with_proof(uuid,text,text) to authenticated;
create policy "Admin reads case evidence" on storage.objects for select to authenticated using
 (bucket_id='payment-receipts' and public.is_studio_admin() and exists(select from public.contact_messages c where c.case_receipt=objects.name and c.purpose='payment'));
create index case_proof_idx on public.contact_messages(case_receipt) where case_receipt is not null;
create function public.studio_close_case(p_id uuid,p_resolution text) returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.is_studio_admin() or length(trim(coalesce(p_resolution,''))) not between 10 and 800 then raise exception 'An admin must provide a clear resolution for the customer.';end if;
 update public.contact_messages set resolution=trim(p_resolution),inquiry_state='closed',owner_id=auth.uid()
 where id=p_id and purpose='payment' and resolved_at is null and (owner_id is null or owner_id=auth.uid() or public.is_studio_superadmin());
 if not found then raise exception 'Check the current case owner and refresh.';end if;
end $$;
create function public.studio_my_cases() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(x)),'[]') from (
 select id,purpose,service,preferred_date,created_at,inquiry_state,resolution,resolved_at from public.contact_messages
 where member_id=auth.uid() and public.is_active_studio_user() order by created_at desc limit 50)x
$$;

-- Customer opt-in requests. Feedback stays private until separate publishing approval.
create function public.studio_interest(p_kind text,p_service text,p_day date,p_text text,p_booking uuid default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare u public.users; ref uuid; d date:=(now() at time zone 'Asia/Manila')::date;
begin
 select * into u from public.users where id=auth.uid() and role='customer' and status='active';
 if not found or p_kind is null or p_kind not in ('waitlist','feedback') or p_service is null or p_service not in
 ('Birthday Photography','Portrait Photography','Commercial Photography','Event Coverage','Landscape & Architecture') then raise exception 'Sign in with a customer account and select a service';end if;
 perform pg_advisory_xact_lock(hashtext(u.id::text));
 if p_kind='waitlist' then
  if p_day is null or p_day<=d or p_day>(d+interval '6 months')::date then raise exception 'Select an upcoming date within six months.';end if;
  select id into ref from public.contact_messages where member_id=u.id and purpose=p_kind and preferred_date=p_day and service=p_service and inquiry_state not in ('closed','booked');
  if found then return ref;end if;
 else
  if length(trim(coalesce(p_text,'')))<5 or not exists(select from public.bookings where id=p_booking and user_id=u.id and service=p_service and status='completed') then raise exception 'Provide feedback for a completed booking.';end if;
  p_day=null;
 end if;
 if (select count(*) from public.contact_messages where member_id=u.id and created_at>now()-interval '24 hours' and purpose<>'payment')>=5 then raise exception 'Please contact the studio directly for further requests today.';end if;
 insert into public.contact_messages(name,email,subject,message,service,preferred_date,member_id,purpose)
 values(u.full_name,u.email,p_kind,case when p_kind='feedback' then 'Private feedback for '||p_booking||' · ' else 'Waitlist · ' end||left(trim(coalesce(p_text,'')),1000),p_service,p_day,u.id,p_kind)
 returning id into ref;
 return ref;
end $$;
create function public.studio_daily_work() returns jsonb language plpgsql security definer stable set search_path='' as $$
declare d date:=(now() at time zone 'Asia/Manila')::date; result jsonb;
begin
 if not public.is_studio_team() then raise exception 'Team access required';end if;
 with todo as (
 select b.id,b.service,b.booking_date,b.start_time,b.full_name,b.delivery_due,
 array_remove(array[
 case when b.status in ('pending','confirmed') and b.booking_date<d then 'Past appointment' end,
 case when b.status='pending' and b.booking_date between d and d+1 then 'Urgent decision' end,
 case when b.status='pending' and a.opened_at is null then 'Unopened' end,
 case when b.status='pending' and b.created_at<now()-s.review_hours*interval '1 hour' then 'Review overdue' end,
 case when b.status='confirmed' and b.booking_date=d then 'Today' when b.status='confirmed' and b.booking_date=d+1 then 'Tomorrow' end,
 case when b.status='confirmed' and b.assigned_to is null then 'Assign photographer' end,
 case when b.status='completed' and b.gallery_status not in ('ready','delivered') and b.editor_id is null then 'Assign editor' end,
 case when b.status='completed' and b.gallery_status not in ('ready','delivered') then case when b.delivery_due is null then 'Missing gallery deadline' when b.delivery_due<d then 'Gallery overdue' when b.delivery_due<=d+2 then 'Gallery due soon' end end,
 case when b.travel_decision='requested' then 'Travel approval pending' when b.travel_decision='declined' then 'Travel fee declined' end,
 case when b.status in ('confirmed','completed') and b.paid_amount-b.refunded_amount<b.total_price then 'Check balance' end,
 case when exists(select from public.booking_payments p where p.booking_id=b.id and p.status='pending') then 'Review receipt' end,
 case when b.payment_state='partially_paid' and b.paid_amount-b.refunded_amount<b.price*b.duration/2 then 'Short deposit' end,
 case when exists(select from public.booking_requests r where r.booking_id=b.id and r.status='pending') then 'Client request' end,
 case when exists(select from public.booking_email_outbox o where o.booking_id=b.id and (o.state in ('failed','review') or o.delivery_state in ('failed','bounced','suppressed'))) then 'Email needs attention' end
 ],null) reasons from public.bookings b cross join public.studio_settings s left join studio_private.booking_attention a on a.booking_id=b.id
 where s.id and b.archived_at is null and b.status<>'cancelled' and public.studio_can_access_booking(b.id)
 ) select jsonb_build_object('items',coalesce(jsonb_agg(to_jsonb(t) order by ('Urgent decision'=any(reasons)) desc, booking_date,start_time),'[]'),
 'cases',case when public.is_studio_admin() then (select count(*) from public.contact_messages where purpose='payment' and resolved_at is null) else 0 end,
 'waiting',case when public.is_studio_admin() then (select count(*) from public.contact_messages where purpose='waitlist' and inquiry_state not in ('closed','booked')) else 0 end)
 into result from todo t where cardinality(reasons)>0;
 return result;
end $$;

-- Keep the server clock and recovery reference together, including on another device.
create or replace function public.studio_current_hold() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('id',h.id,'expires_at',h.expires_at,'service',h.service,'date',h.shoot_date,'start',h.starts,'end',h.ends,
 'server_now',now(),'case_id',c.id)
 from studio_private.booking_holds h left join public.contact_messages c on c.hold_reference=h.id and c.resolved_at is null
 where h.customer=auth.uid() and not h.released and h.created_at>now()-interval '7 days' order by h.created_at desc limit 1;
$$;
-- Show one session hold only. On retry return the same reference and server time.

create or replace function public.studio_hold_slot(p_service text,p_date date,p_start time,p_end time)
returns jsonb language plpgsql security definer set search_path='' as $$
declare h studio_private.booking_holds; uid uuid:=auth.uid(); customer_window tsrange;
begin
 if not public.is_active_studio_user() or not exists(select from public.users where id=uid and role='customer') then raise exception 'Sign in with a customer account'; end if;
 perform pg_advisory_xact_lock(1730123);
 if exists(select from public.contact_messages where member_id=uid and purpose='payment' and resolved_at is null and service=p_service and preferred_date=p_date)
 then raise exception 'Your transfer for this shoot is being reviewed. Do not pay again.';end if;
 if p_service is null or p_service not in ('Birthday Photography','Portrait Photography','Commercial Photography','Event Coverage','Landscape & Architecture') then raise exception 'Choose a valid service'; end if;
 if (select count(*) from public.bookings where user_id=uid and status in ('pending','confirmed') and archived_at is null)>=3 then raise exception 'You already have three active bookings. Please contact the studio.'; end if;
 if (select count(*) from public.bookings where user_id=uid and created_at>now()-interval '1 hour')>=5 then raise exception 'Please wait before placing another reservation'; end if;
 select * into h from studio_private.booking_holds where customer=uid and not released and expires_at>clock_timestamp() order by created_at desc limit 1;
 if found then
   if (h.service,h.shoot_date,h.starts,h.ends) is distinct from (p_service,p_date,p_start,p_end) then raise exception 'Finish or release your existing hold before choosing another time.'; end if;
 else
   if (select count(*) from studio_private.booking_holds where customer=uid and created_at>now()-interval '1 hour')>=4 then raise exception 'Too many recent holds. Please contact the studio.'; end if;
   perform studio_private.assert_schedule(p_date,p_start,p_end);
   select tsrange(p_date+p_start-buffer_before*interval '1 minute',p_date+p_end+buffer_after*interval '1 minute','[)') into customer_window from public.studio_settings where id;
   insert into studio_private.booking_holds(customer,service,shoot_date,starts,ends,reserved) values(uid,p_service,p_date,p_start,p_end,customer_window) returning * into h;
 end if;
 return jsonb_build_object('server_now',clock_timestamp(),'id',h.id,'expires_at',h.expires_at,'service',h.service,'date',h.shoot_date,'start',h.starts,'end',h.ends);
end $$;


create function studio_private.studio_followups() returns void language plpgsql security definer set search_path='' as $$
declare d date:=(now() at time zone 'Asia/Manila')::date; b record; counts text;
begin
 if extract(hour from now() at time zone 'Asia/Manila')=8 then
 select format('Today %s shoots. Tomorrow %s. Awaiting review %s. Open payment cases %s. Galleries needing dates %s.',
 count(*) filter(where status='confirmed' and booking_date=d),count(*) filter(where status='confirmed' and booking_date=d+1),
 count(*) filter(where status='pending'),(select count(*) from public.contact_messages where purpose='payment' and resolved_at is null),
 count(*) filter(where status='completed' and delivery_due is null and gallery_status not in ('ready','delivered')))
 into counts from public.bookings where archived_at is null;
 perform studio_private.notice('studio_digest','digest:'||d,null,counts);
 end if;
 for b in select id,delivery_due from public.bookings where archived_at is null and status='completed'
 and gallery_status not in ('delivered','ready') and delivery_due<=d+2 loop
  if b.delivery_due>=d or b.delivery_due<d-1 then
   perform studio_private.enqueue_booking_email(b.id,case when b.delivery_due<d then 'delivery_overdue' else 'delivery_soon' end,
    'gallery-check:'||case when b.delivery_due<d then d else b.delivery_due end,
    'Check the gallery deadline and update the client.',true);
  end if;
 end loop;
end $$;
select cron.schedule('tps-daily-care','10 0 * * *','select studio_private.studio_followups()');
-- Time-sensitive decisions use the immediate studio request and an in-app priority.
create function studio_private.studio_urgent() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.status='pending' and new.booking_date<=(now() at time zone 'Asia/Manila')::date+1 then
  insert into public.studio_notifications(user_id,booking_id,title)
  select id,new.id,'Urgent · review this upcoming shoot now' from public.users where status='active' and role in ('admin','superadmin','super_admin');
  update public.booking_email_outbox set payload=payload||'{"urgent":true}'::jsonb where booking_id=new.id and kind='studio_requested';
 end if;
 return new;
end $$;
create trigger urgent_shoot after insert on public.bookings for each row execute function studio_private.studio_urgent();
create function studio_private.watch_availability() returns trigger language plpgsql security definer set search_path='' as $$
declare r record;
begin
 if new.status='cancelled' or new.booking_date is distinct from old.booking_date or new.start_time is distinct from old.start_time then
  for r in select id,member_id from public.contact_messages where purpose='waitlist' and preferred_date=old.booking_date and member_id is not null and inquiry_state in ('new','working') and preferred_date>(now() at time zone 'Asia/Manila')::date loop
   perform studio_private.notice('waiting_open','wait:'||r.id,r.id,'A schedule changed on your preferred date. Check the live calendar. A slot is only reserved when you hold it.',r.member_id);
  end loop;
 end if;return new;
end $$;
create trigger waiting_change after update on public.bookings for each row when (old.status in ('pending','confirmed')) execute function studio_private.watch_availability();

create function studio_private.delivery_notice() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.state='review' or new.delivery_state in ('failed','bounced','suppressed','complained') then
  if new.kind not in ('security_notice','studio_digest') and new.recipient<>'tutokpitikstudios@gmail.com' then
   perform studio_private.notice('security_notice','mail:'||new.id,null,'A client email needs attention. Check the delivery history in the workspace.');
  end if;
 end if;
 return new;
end $$;
create trigger delivery_attention after update of state,delivery_state,provider_id on public.booking_email_outbox for each row execute function studio_private.delivery_notice();
create function studio_private.health_notice() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.state in ('failed','error','critical') then
  perform studio_private.notice('security_notice','health:'||new.key||':'||current_date,null,'A studio service requires attention. Open Security and health to check the latest status.');
 end if;
 return new;
end $$;
create trigger health_failure after insert or update on public.studio_operations for each row execute function studio_private.health_notice();
create function studio_private.role_notice() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if (new.role,new.status) is distinct from (old.role,old.status) and (old.role<>'customer' or new.role<>'customer') then
  perform studio_private.notice('security_notice','access:'||new.id||':'||txid_current(),null,'A studio team role or account status changed. Review the activity log and team access.');
 end if;return new;
end $$;
create trigger role_changed_notice after update of role,status on public.users for each row execute function studio_private.role_notice();

revoke all on all functions in schema studio_private from public,anon,authenticated;
revoke all on function public.studio_travel_decision(uuid,bigint,boolean),public.studio_close_case(uuid,text),public.studio_my_cases(),public.studio_interest(text,text,date,text,uuid),public.studio_daily_work() from public,anon;
grant execute on function public.studio_travel_decision(uuid,bigint,boolean),public.studio_close_case(uuid,text),public.studio_my_cases(),public.studio_interest(text,text,date,text,uuid),public.studio_daily_work() to authenticated;
create or replace function public.studio_finance_report(p_from date,p_to date,p_service text default '') returns jsonb language plpgsql stable security definer set search_path='' as $$declare result jsonb;begin
 if not public.is_studio_admin() then raise exception 'Admin access required' using errcode='42501';end if;
 if p_from is null or p_to is null or p_to<p_from or p_to-p_from>1096 then raise exception 'Choose a report period of up to three years';end if;
 with scoped as(select * from public.bookings where booking_date between p_from and p_to and(p_service='' or service=p_service)),
 payments as(select p.*,r.kind as original_kind from public.booking_payments p join scoped b on b.id=p.booking_id left join public.booking_payments r on r.id=p.reversal_of where p.status='verified')
 select jsonb_build_object('bookings',(select count(*) from scoped),'cancelled',(select count(*) from scoped where status='cancelled'),
 'booked_value',coalesce((select sum(total_price) from scoped where status<>'cancelled'),0),
 'deposits',coalesce((select sum(case when kind='deposit' then amount when kind='reversal' and original_kind='deposit' then -amount else 0 end) from payments),0),
 'final_payments',coalesce((select sum(case when kind='balance' then amount when kind='reversal' and original_kind='balance' then -amount else 0 end) from payments),0),
 'refunds',coalesce((select sum(case when kind='refund' then amount when kind='reversal' and original_kind='refund' then -amount else 0 end) from payments),0),
 'outstanding',coalesce((select sum(greatest(total_price-paid_amount+refunded_amount,0)) from scoped where status<>'cancelled'),0),
 'repeat_clients',(select count(*) from(select user_id from scoped group by user_id having count(*)>1)x),
 'avg_review_hours',(select round(avg(extract(epoch from(p.reviewed_at-p.created_at))/3600)::numeric,1) from public.booking_payments p join scoped b on b.id=p.booking_id where p.reviewed_at is not null),
 'by_service',coalesce((select jsonb_agg(x) from(select service,count(*) as bookings,sum(paid_amount-refunded_amount) as net,sum(total_price) filter(where status<>'cancelled') as booked_value from scoped group by service)x),'[]'),
 'workload',coalesce((select jsonb_agg(x) from(select u.full_name,count(*) filter(where b.assigned_to=u.id) as shoots,count(*) filter(where b.editor_id=u.id) as editing,count(*) filter(where b.delivery_due<(now() at time zone 'Asia/Manila')::date and b.gallery_status not in ('ready','delivered')) as overdue from public.users u join scoped b on b.assigned_to=u.id or b.editor_id=u.id where b.status<>'cancelled' group by u.id,u.full_name)x),'[]'),
 'monthly',coalesce((select jsonb_agg(x) from(select to_char(booking_date,'YYYY-MM') as month,count(*) as bookings,sum(paid_amount-refunded_amount) as net from scoped group by 1 order by 1)x),'[]')) into result;return result;end $$;
-- One calendar overlay for holidays, time off and other private studio events.
create function public.studio_calendar_blocks(p_from date,p_to date) returns jsonb language plpgsql security definer stable set search_path='' as $$
begin
 if not public.is_studio_team() or p_to-p_from not between 0 and 42 then raise exception 'Choose a valid studio calendar period';end if;
 return (select coalesce(jsonb_agg(x),'[]') from (
 select block_date as day,start_time as starts,end_time as ends,case when public.is_studio_admin() then reason end as note from public.studio_time_blocks where block_date between p_from and p_to
 union all select blocked_date,null::time,null::time,'Unavailable' from public.blocked_dates where blocked_date between p_from and p_to)x);
end $$;
revoke all on function public.studio_calendar_blocks(date,date) from public,anon;
grant execute on function public.studio_calendar_blocks(date,date) to authenticated;
create function public.studio_leave_waitlist(p_id uuid) returns void language plpgsql security definer set search_path='' as $$
begin
 update public.contact_messages set inquiry_state='closed',resolved_at=now() where id=p_id and member_id=auth.uid() and public.is_active_studio_user() and purpose='waitlist' and inquiry_state not in ('booked','closed');
 if not found then raise exception 'Request already closed or unavailable';end if;
 update public.booking_email_outbox set state='cancelled',delivery_state='cancelled' where event_key='wait:'||p_id and state in ('pending','failed');
end $$;
revoke all on function public.studio_leave_waitlist(uuid) from public,anon;
grant execute on function public.studio_leave_waitlist(uuid) to authenticated;
notify pgrst,'reload schema';
commit;
