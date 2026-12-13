begin;
set local lock_timeout='3s';
-- Closed reservations preserve their history, payment reconciliation and refund path.
create or replace function public.studio_request_change(p_booking uuid,p_kind text,p_data jsonb) returns public.booking_requests language plpgsql security definer set search_path='' as $$
declare b public.bookings;r public.booking_requests;begin
 b=studio_private.assert_booking_access(p_booking);
 if b.archived_at is not null then raise exception 'Archived bookings cannot receive requests';end if;
 if b.status='cancelled' and p_kind is distinct from 'refund' then raise exception 'Only refund requests are available after cancellation';end if;
 if length(trim(coalesce(p_data->>'reason','')))<5 or length(p_data->>'reason')>2000 then raise exception 'Please explain your request';end if;
 if p_kind in ('reschedule','cancellation') and b.status not in ('pending','confirmed') then raise exception 'This reservation is already closed';end if;
 if p_kind='reschedule' then perform studio_private.assert_schedule((p_data->>'date')::date,(p_data->>'start')::time,(p_data->>'end')::time,p_booking);end if;
 if p_kind='revision' and b.gallery_status not in ('ready','delivered','revision_requested') then raise exception 'A gallery must be available before requesting a revision';end if;
 if p_kind='refund' and ((p_data->>'amount') is null or (p_data->>'amount')::numeric<=0 or (p_data->>'amount')::numeric>b.paid_amount-b.refunded_amount) then raise exception 'Enter an amount within the recorded net payments';end if;
 insert into public.booking_requests(booking_id,kind,requested_date,start_time,end_time,reason,amount,created_by)
 values(p_booking,p_kind,(p_data->>'date')::date,(p_data->>'start')::time,(p_data->>'end')::time,trim(p_data->>'reason'),(p_data->>'amount')::numeric,auth.uid()) returning * into r;
 if p_kind='refund' then perform studio_private.refresh_payments(p_booking);else update public.bookings set updated_at=now() where id=p_booking;end if;return r;
end $$;

create or replace function public.studio_save_preparation(p_booking uuid,p_version bigint,p_details jsonb) returns public.bookings language plpgsql security definer set search_path='' as $$
declare b public.bookings;begin
 b=studio_private.assert_booking_access(p_booking);
 if b.status='cancelled' or b.archived_at is not null then raise exception 'Preparation is closed for this booking';end if;
 if b.version<>p_version then raise exception 'This booking changed. Reload before saving the brief' using errcode='40001';end if;
 if jsonb_typeof(p_details)<>'object' or p_details-array['style','programme','key_people','must_have','restrictions','venue_contact']<>'{}'::jsonb or length(p_details::text)>12000 then raise exception 'Keep the brief within the provided fields and length';end if;
 update public.bookings set preparation=p_details where id=p_booking returning * into b;return b;
end $$;

create or replace function public.studio_add_file(p_booking uuid,p_path text,p_name text,p_kind text) returns public.booking_files language plpgsql security definer set search_path='' as $$
declare b public.bookings;f public.booking_files;begin
 b=studio_private.assert_booking_access(p_booking);
 if b.status='cancelled' or b.archived_at is not null then raise exception 'Preparation is closed for this booking';end if;
 if split_part(p_path,'/',1)<>auth.uid()::text or not exists(select 1 from storage.objects where bucket_id='studio-files' and name=p_path) then raise exception 'Upload the file first';end if;
 if (select count(*) from public.booking_files where booking_id=p_booking)>=20 then raise exception 'A booking can have up to 20 reference files';end if;
 insert into public.booking_files(booking_id,path,name,kind,uploaded_by) values(p_booking,p_path,left(p_name,180),p_kind,auth.uid()) returning * into f;return f;
end $$;

create or replace function public.studio_resolve_request(p_id uuid,p_version bigint,p_decision text,p_response text,p_accept_price boolean default false) returns public.bookings language plpgsql security definer set search_path='' as $$
declare r public.booking_requests;b public.bookings;s public.studio_settings;hours numeric;begin
 select * into r from public.booking_requests where id=p_id;if not found then raise exception 'Request not found';end if;
 b=studio_private.assert_booking_access(r.booking_id);
 if b.version<>p_version then raise exception 'This booking changed. Refresh before responding' using errcode='40001';end if;
 select * into r from public.booking_requests where id=p_id for update;
 if r.status<>'pending' then raise exception 'This request has already been handled';end if;
 if p_decision='withdrawn' and r.created_by=auth.uid() then
 update public.booking_requests set status='withdrawn',reviewed_at=now() where id=p_id;
 else
 if not public.is_studio_admin() then raise exception 'An admin must approve or decline this request' using errcode='42501';end if;
 if p_decision not in ('approved','declined') or length(trim(p_response))<5 then raise exception 'Choose a decision and provide a response';end if;
 if p_decision='approved' then
 if (b.status='cancelled' and r.kind<>'refund') or b.archived_at is not null then raise exception 'This request is no longer available for a closed booking';end if;
 if r.kind='cancellation' and b.status not in ('pending','confirmed') then raise exception 'This reservation is already closed';end if;
 if r.kind='reschedule' then
 if b.status not in ('pending','confirmed') then raise exception 'Closed reservations cannot be rescheduled';end if;
 perform studio_private.assert_schedule(r.requested_date,r.start_time,r.end_time,b.id);
 hours=extract(epoch from(r.end_time-r.start_time))/3600;
 if hours<>b.duration and not p_accept_price then raise exception 'Review and acknowledge the revised session price';end if;
 if hours*b.price+b.transportation_fee<b.paid_amount-b.refunded_amount then raise exception 'Resolve the overpayment before approving a shorter session';end if;
 select * into s from public.studio_settings where id;
 update public.bookings set booking_date=r.requested_date,start_time=r.start_time,end_time=r.end_time,duration=hours,total_price=hours*price+transportation_fee,buffer_before=s.buffer_before,buffer_after=s.buffer_after,
 delivery_due=case when delivery_due is null then null else r.requested_date+s.delivery_days end where id=b.id;
 elsif r.kind='cancellation' then update public.bookings set status='cancelled' where id=b.id;
 elsif r.kind='refund' then
 if r.amount>b.paid_amount-greatest(b.refunded_amount,coalesce((select sum(amount) from public.booking_requests where booking_id=b.id and kind='refund' and status='approved'),0)) then raise exception 'This refund would exceed received funds after existing approvals';end if;
 elsif r.kind='revision' then update public.bookings set gallery_status='revision_requested' where id=b.id;
 end if;end if;
 update public.booking_requests set status=p_decision,response=left(p_response,2000),reviewed_by=auth.uid(),reviewed_at=now() where id=p_id;
 end if;
 perform studio_private.refresh_payments(b.id);select * into b from public.bookings where id=b.id;return b;
end $$;

create or replace function studio_private.workflow_notifications() returns trigger language plpgsql security definer set search_path='' as $$
declare booking uuid;kind text;title text;customer boolean default true;msg text default '';begin
 if tg_table_name='booking_requests' then
 booking=new.booking_id;kind=case when tg_op='INSERT' then 'request_received' else 'request_resolved' end;title=case when tg_op='INSERT' then 'A booking request needs review' else 'Your booking request was updated' end;
 msg=replace(new.kind,'_',' ')||': '||new.status||case when tg_op='UPDATE' then '. '||new.response else '' end;
 -- The booking trigger already queued the cancellation in this transaction.
 -- Annotate only that new job. Do not overwrite a previous decision or re-send it.
 if tg_op='UPDATE' and new.kind='cancellation' and new.status='approved' then
   update public.booking_email_outbox o
      set payload=o.payload||jsonb_build_object('approved',true,'notice',left(new.response,2000),'refunded_amount',b.refunded_amount)
     from public.bookings b where b.id=booking and o.booking_id=b.id and o.kind='booking_cancelled'
       and o.event_key='cancelled:'||b.version and o.state='pending' and o.created_at=now();
   if found then return new;end if;
 end if;
 perform studio_private.enqueue_booking_email(booking,kind,kind||':'||new.id||':'||new.status,msg,tg_op='INSERT');
 elsif tg_table_name='booking_notes' then
 booking=new.booking_id;customer=not new.internal;title=case when new.internal then 'New internal team note' else 'New booking message' end;
 if not new.internal then perform studio_private.enqueue_booking_email(booking,'booking_message','message:'||new.id,'Open the booking to read and reply.',new.author_role='customer');end if;
 elsif tg_table_name='booking_payments' then
 booking=new.booking_id;title=case when tg_op='INSERT' then 'Payment entry added' else 'Payment review updated' end;
 if tg_op='UPDATE' and new.status='rejected' and new.reason<>'Replaced by customer with new proof' then perform studio_private.enqueue_booking_email(booking,'payment_rejected','payment:'||new.id||':rejected',new.reason);end if;
 elsif tg_table_name='bookings' then
 booking=new.id;
 if new.gallery_status is distinct from old.gallery_status and new.gallery_status in ('ready','delivered') then title='Your gallery is ready';perform studio_private.enqueue_booking_email(booking,'gallery_ready','gallery:'||new.id||':'||new.version);
 elsif new.assigned_to is distinct from old.assigned_to or new.editor_id is distinct from old.editor_id or new.support_ids is distinct from old.support_ids then title='Booking team assignment updated';customer=false;
 elsif new.client_note is distinct from old.client_note and new.client_note<>'' then title='A note from your studio';perform studio_private.enqueue_booking_email(booking,'booking_message','client-note:'||new.version,'Open the booking to read the studio note.');
 else return new;end if;
 end if;
 if title is not null then perform studio_private.notify_booking(booking,title,customer);end if;return new;
end $$;

create or replace function public.studio_payment_action(p_booking uuid,p_version bigint,p_action text,p_data jsonb) returns public.bookings language plpgsql security definer set search_path='' as $$
declare b public.bookings;p public.booking_payments;original public.booking_payments;v_reason text;ref text;amt numeric;k text;begin
 b=studio_private.assert_booking_access(p_booking);
 if b.version<>p_version then raise exception 'Payment details have changed. Refresh and review before saving' using errcode='40001';end if;
 if b.archived_at is not null then raise exception 'Archived bookings cannot receive payment changes';end if;
 v_reason=left(trim(coalesce(p_data->>'reason','')),1000);ref=left(trim(coalesce(p_data->>'reference','')),80);
 if p_action='submit_proof' then
 if b.user_id<>auth.uid() or b.status='cancelled' then raise exception 'This booking cannot accept new proof' using errcode='42501';end if;
 if (select count(*) from public.booking_payments where booking_id=p_booking and source='customer' and created_at>now()-interval '1 hour')>=5 then raise exception 'Please wait before submitting another payment proof';end if;
 perform studio_private.assert_receipt(p_data->>'proof_path');
 if length(ref)<6 then raise exception 'Provide the payment reference';end if;
 amt=(p_data->>'amount')::numeric;if amt<=0 or amt>greatest(b.total_price-(b.paid_amount-b.refunded_amount),0) then raise exception 'The payment amount must be positive and no more than the outstanding balance';end if;
 if p_data ? 'replaces' then
 update public.booking_payments set status='rejected',reason='Replaced by customer with new proof',reviewed_by=auth.uid(),reviewed_at=now() where id=(p_data->>'replaces')::uuid and booking_id=p_booking and status='pending' and created_by=auth.uid();
 if not found then raise exception 'This proof was already reviewed; refresh before replacing it';end if;end if;
 k=case when b.paid_amount=0 then 'deposit' else 'balance' end;
 insert into public.booking_payments(booking_id,kind,amount,reference,proof_path,proof_name,created_by,source) values(p_booking,k,amt,ref,p_data->>'proof_path',left(p_data->>'proof_name',180),auth.uid(),'customer');
 elsif p_action='review' then
 if not public.studio_can_verify_payment() then raise exception 'Payment approval permission is required' using errcode='42501';end if;
 select * into p from public.booking_payments where id=(p_data->>'id')::uuid and booking_id=p_booking for update;
 if not found or p.status<>'pending' then raise exception 'This payment has already been reviewed or is unavailable';end if;
 if p_data->>'status' not in ('verified','rejected') then raise exception 'Choose verified or rejected';end if;
 if p_data->>'status'='rejected' and length(v_reason)<5 then raise exception 'Explain why this proof was rejected';end if;
 if p_data->>'status'='rejected' and p_data ? 'rejection_code'
    and coalesce(p_data->>'rejection_code','') not in ('unclear','amount','reference','duplicate','missing','cancelling','administrative')
    then raise exception 'Choose a valid proof review reason';end if;
 if p_data->>'status'='verified' then
 if not coalesce((p_data->>'receipt_checked')::boolean,false) then raise exception 'Confirm you checked the payment against the money received';end if;
 perform pg_advisory_xact_lock(hashtextextended('payment:'||p.method||':'||lower(p.reference),0));
 if p.reference<>'' and exists(select 1 from public.booking_payments x where x.id<>p.id and x.status='verified' and x.method=p.method and lower(x.reference)=lower(p.reference) and x.kind in ('deposit','balance') and not exists(select 1 from public.booking_payments r where r.reversal_of=x.id and r.status='verified')) then raise exception 'This reference is already verified on another payment. Review it before proceeding';end if;
 if p.amount>greatest(b.total_price-(b.paid_amount-b.refunded_amount),0) then raise exception 'This payment exceeds the current balance';end if;end if;
 update public.booking_payments set status=p_data->>'status',reason=v_reason,reviewed_by=auth.uid(),reviewed_at=now() where id=p.id;
 if p_data->>'status'='rejected' and p_data ? 'rejection_code' then
   update public.booking_email_outbox
   set payload=payload||jsonb_build_object('rejection_code',p_data->>'rejection_code')
   where booking_id=p_booking and event_key='payment:'||p.id||':rejected' and state='pending' and created_at=now();
 end if;
 elsif p_action='record' then
 if not public.is_studio_admin() then raise exception 'Admin access required' using errcode='42501';end if;
 k=p_data->>'kind';amt=(p_data->>'amount')::numeric;
 if k not in ('deposit','balance','refund') or amt<=0 then raise exception 'Choose a valid payment amount and type';end if;
 if length(v_reason)<5 or not coalesce((p_data->>'receipt_checked')::boolean,false) then raise exception 'Record the v_reason and confirm the money was received or refunded';end if;
 if k='refund' and amt>b.paid_amount-b.refunded_amount then raise exception 'Refund cannot exceed the recorded net payments';end if;
 if k<>'refund' and amt>greatest(b.total_price-(b.paid_amount-b.refunded_amount),0) then raise exception 'Payment cannot exceed the outstanding balance';end if;
 if coalesce(p_data->>'method','')<>'Cash' and length(ref)<6 then raise exception 'Provide the transaction reference';end if;
 perform pg_advisory_xact_lock(hashtextextended('payment:'||(p_data->>'method')||':'||lower(ref),0));
 if coalesce((p_data->>'occurred_at')::timestamptz,now())>now()+interval '5 minutes' then raise exception 'A payment cannot be recorded in the future';end if;
 if ref<>'' and exists(select 1 from public.booking_payments x where lower(x.reference)=lower(ref) and x.method=p_data->>'method' and x.status='verified' and x.kind in ('deposit','balance') and not exists(select 1 from public.booking_payments r where r.reversal_of=x.id)) then raise exception 'This reference has already been verified';end if;
 insert into public.booking_payments(booking_id,kind,amount,method,reference,status,reason,created_by,reviewed_by,reviewed_at,occurred_at)
 values(p_booking,k,amt,p_data->>'method',ref,'verified',v_reason,auth.uid(),auth.uid(),now(),coalesce((p_data->>'occurred_at')::timestamptz,now()));
 elsif p_action='reverse' then
 if not public.is_studio_admin() or length(v_reason)<5 then raise exception 'An admin must explain this reversal' using errcode='42501';end if;
 select * into original from public.booking_payments where id=(p_data->>'id')::uuid and booking_id=p_booking for update;
 if not found or original.status<>'verified' or original.kind='reversal' or exists(select 1 from public.booking_payments where reversal_of=original.id) then raise exception 'This entry cannot be reversed';end if;
 if original.kind in ('deposit','balance') and b.paid_amount-original.amount<b.refunded_amount then raise exception 'Reverse the related refund before reversing this payment';end if;
 insert into public.booking_payments(booking_id,kind,amount,method,status,reason,reversal_of,created_by,reviewed_by,reviewed_at)
 values(p_booking,'reversal',original.amount,original.method,'verified',v_reason,original.id,auth.uid(),auth.uid(),now());
 else raise exception 'Unknown payment action';end if;
 perform studio_private.refresh_payments(p_booking);select * into b from public.bookings where id=p_booking;return b;
end $$;

-- Only the known archived, unpaid walkthrough is excluded from the legacy report.
-- Never classify a real customer by a name, note, or email pattern.
create table studio_private.walkthroughs(
 booking_id uuid primary key references public.bookings(id) on delete cascade
);
revoke all on studio_private.walkthroughs from public,anon,authenticated;
insert into studio_private.walkthroughs(booking_id)
select id from public.bookings where md5(id::text)='a69c181d34bcd570d33bbabc18168407'
 and status='cancelled' and archived_at is not null and paid_amount=0 and refunded_amount=0;
create view studio_private.excluded_bookings as
 select w.booking_id from studio_private.walkthroughs w join public.bookings b on b.id=w.booking_id
 where b.status='cancelled' and b.archived_at is not null and b.paid_amount=0 and b.refunded_amount=0
 and not exists(select from public.booking_payments p where p.booking_id=b.id and p.status='verified');
revoke all on studio_private.excluded_bookings from public,anon,authenticated;
create or replace function public.studio_finance_report(p_from date,p_to date,p_service text default '') returns jsonb language plpgsql stable security definer set search_path='' as $$declare result jsonb;begin
 if not public.is_studio_admin() then raise exception 'Admin access required' using errcode='42501';end if;
 if p_from is null or p_to is null or p_to<p_from or p_to-p_from>1096 then raise exception 'Choose a report period of up to three years';end if;
 with scoped as(select b.* from public.bookings b where not exists(select 1 from studio_private.excluded_bookings w where w.booking_id=b.id)
   and booking_date between p_from and p_to and(p_service='' or service=p_service)),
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


-- Test deliveries are separate from the operational inbox and manual retries.
create or replace function public.studio_email_history(p_booking uuid default null,p_page integer default 0) returns jsonb language plpgsql stable security definer set search_path='' as $$declare result jsonb;begin
 if not public.is_studio_team() or(p_booking is not null and not public.studio_can_access_booking(p_booking)) or(p_booking is null and not public.is_studio_admin()) then raise exception 'Studio access required' using errcode='42501';end if;
 select coalesce(jsonb_agg(x),'[]') into result from(select id,booking_id,kind,state,delivery_state,attempts,created_at,sent_at,last_error from public.booking_email_outbox where kind<>'studio_test' and (p_booking is null or booking_id=p_booking) order by created_at desc limit 50 offset greatest(p_page,0)*50)x;return result;end $$;
create or replace function public.studio_retry_email(p_id uuid) returns void language plpgsql security definer set search_path='' as $$begin
 if not public.is_studio_admin() then raise exception 'Admin access required' using errcode='42501';end if;
 -- Ambiguous delivery beyond the provider deduplication window stays in manual review.
 update public.booking_email_outbox set next_attempt_at=now() where kind<>'studio_test' and id=p_id and state='failed' and attempts<8 and first_attempt_at>now()-interval '23 hours' and delivery_state not in ('bounced','complained','suppressed');
 if not found then raise exception 'This notification needs delivery review and cannot be safely retried automatically';end if;end $$;
create or replace function public.studio_client_experience() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not public.is_studio_admin() then raise exception 'Studio admin required'; end if;
 return jsonb_build_object(
 'opened_pending',(select count(*) from public.bookings b join studio_private.booking_attention a on a.booking_id=b.id where a.opened_at is not null and b.status='pending' and b.archived_at is null),
 'oldest_proof',(select min(p.created_at) from public.booking_payments p join public.bookings b on b.id=p.booking_id where p.status='pending' and b.archived_at is null and b.status<>'cancelled'),
 'follow_up',coalesce((select jsonb_agg(to_jsonb(q)) from (select b.id,b.service,b.created_at,a.opened_at,coalesce(u.full_name,'Unassigned') as owner from public.bookings b join studio_private.booking_attention a on a.booking_id=b.id left join public.users u on u.id=b.assigned_to where a.opened_at is not null and b.status='pending' and b.archived_at is null order by b.created_at limit 8) q),'[]'::jsonb),
 'visits',coalesce((select jsonb_agg(to_jsonb(x)) from (select service,stage,device,source,sum(total) as total from studio_private.funnel_counts where day>=(now() at time zone 'Asia/Manila')::date-29 group by service,stage,device,source order by service,stage) x),'[]'::jsonb),
 'inquiries',coalesce((select jsonb_agg(to_jsonb(c)) from (select service,visit_device device,visit_source source,count(*) total,count(*) filter(where inquiry_state in ('working','replied','booked')) qualified,count(*) filter(where inquiry_state='booked') booked from public.contact_messages where hold_reference is null and request_key is not null and created_at>=now()-interval '30 days' group by service,visit_device,visit_source)c),'[]'::jsonb),
 'payment_cases',(select count(*) from public.contact_messages where hold_reference is not null and inquiry_state not in ('closed','booked')),
 'confirmed',coalesce((select jsonb_agg(to_jsonb(z)) from (select b.service,h.visit_device device,h.visit_source source,count(*) as total from public.bookings b left join studio_private.booking_holds h on h.id=b.client_request_id where b.created_at>=now()-interval '30 days' and b.status in ('confirmed','completed') group by b.service,h.visit_device,h.visit_source)z),'[]'::jsonb),
 'decision', (select jsonb_build_object('sample',count(*),'median',percentile_cont(.5) within group(order by hours),'p90',percentile_cont(.9) within group(order by hours)) from (
 select extract(epoch from(min(a.occurred_at)-b.created_at))/3600 as hours from public.bookings b join public.studio_activity a on a.record_id=b.id::text and a.resource='bookings' where b.created_at>=now()-interval '30 days' and a.actor_role in ('admin','superadmin','staff') and a.status_after in ('confirmed','cancelled')
 and not exists(select from studio_private.excluded_bookings x where x.booking_id=b.id) group by b.id,b.created_at) d));
end $$;
create or replace function public.studio_export_bookings(p_filters jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare page jsonb;result jsonb:='[]';n integer:=0;begin
 if not public.is_studio_admin() then raise exception 'Admin export access required' using errcode='42501';end if;
 loop page=public.studio_booking_page(p_filters,n,100);
 if (page->>'total')::integer>5000 then raise exception 'Narrow the filters to export up to 5,000 bookings';end if;
 result=result||(page->'rows');exit when jsonb_array_length(result)>=(page->>'total')::integer;n=n+1;end loop;
 return (select coalesce(jsonb_agg(e.item order by e.ord),'[]'::jsonb)
 from jsonb_array_elements(result) with ordinality e(item,ord)
 where not exists(select from studio_private.excluded_bookings x where x.booking_id::text=e.item->>'id'));
end $$;

-- Test messages have no customer, booking, charge, hold or customer-controlled payload.
alter table public.booking_email_outbox drop constraint nonbooking_notice;
alter table public.booking_email_outbox add constraint nonbooking_notice check(
  (booking_id is not null and kind<>'studio_test') or
  (booking_id is null and (kind in ('payment_case','case_resolved','studio_digest','urgent_notice','waiting_open','security_notice')
    or (kind='studio_test' and recipient='tutokpitikstudios@gmail.com'))));
create index studio_test_recent on public.booking_email_outbox(created_at desc) where kind='studio_test';

create function public.studio_queue_test(p_template text) returns uuid
language plpgsql security definer set search_path='' as $$
declare job uuid;
begin
  if not coalesce(public.is_studio_superadmin(),false) then
    raise exception 'Super admin sign-in required' using errcode='42501';
  end if;
  if p_template is null or p_template not in ('customer_requested','studio_requested','owner_booking_unseen',
      'security_notice','payment_rejected','booking_cancelled','customer_confirmed') then
    raise exception 'Choose a test template';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('studio-test-email',0));
  if exists(select from public.booking_email_outbox where kind='studio_test' and created_at>now()-interval '1 minute')
    or (select count(*) from public.booking_email_outbox where kind='studio_test' and created_at>now()-interval '1 hour')>=8 then
    raise exception 'Wait a minute between tests. Up to eight messages per hour.';
  end if;
  insert into public.booking_email_outbox(kind,event_key,recipient,payload)
  values('studio_test','studio-test:'||gen_random_uuid(),'tutokpitikstudios@gmail.com',
    jsonb_build_object('template',p_template,'hours',(select owner_notice_hours from public.studio_settings where id),'studio',true,'operator',auth.uid())) returning id into job;
  return job;
end $$;

create function public.studio_test_health() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
  if not coalesce(public.is_studio_superadmin(),false) then
    raise exception 'Super admin sign-in required' using errcode='42501';
  end if;
  return jsonb_build_object(
    'at',now(),
    'hours',(select owner_notice_hours from public.studio_settings where id),
    'receipts_private',exists(select from storage.buckets where id='payment-receipts' and not public),
    'worker',exists(select from cron.job where jobname='tps-booking-email-retry' and active),
    'owner_job',exists(select from cron.job where jobname='tps-owner-booking-reminders' and active),
    'checks',coalesce((select jsonb_object_agg(key,jsonb_build_object('state',state,'at',checked_at)) from public.studio_operations
      where key in ('website-https','email-webhook','backup','reminders','owner-reminders')),'{}'),
    'queued',(select count(*) from public.booking_email_outbox where state in ('pending','sending')),
    'issues',(select count(*) from public.booking_email_outbox where created_at>now()-interval '24 hours'
      and (state in ('failed','review') or delivery_state in ('bounced','failed','suppressed','complained','delayed'))),
    'tests',coalesce((select jsonb_agg(t order by t.created_at desc) from
      (select payload->>'template' as template,created_at,state,delivery_state,delivery_updated_at
       from public.booking_email_outbox where kind='studio_test' order by created_at desc limit 8)t),'[]'),
    'excluded',(select count(*) from studio_private.excluded_bookings),
    'references',coalesce((select jsonb_agg('TPS-'||upper(left(booking_id::text,6))) from studio_private.excluded_bookings),'[]')
  );
end $$;
revoke all on function public.studio_test_health(),public.studio_queue_test(text) from public,anon,authenticated;
grant execute on function public.studio_test_health(),public.studio_queue_test(text) to authenticated;
commit;
