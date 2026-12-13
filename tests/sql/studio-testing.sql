set local role authenticated;
do $$declare b public.bookings;p public.booking_payments;r public.booking_requests;d date;key uuid;payload jsonb;blocked boolean;n int;begin
 for n in 1..3 loop
   perform pg_temp.claims(n,case when n=2 then 'aal2' else 'aal1' end);
   blocked=false;begin perform public.studio_test_health();exception when insufficient_privilege then blocked=true;end;
   perform pg_temp.assert(blocked,'No health checks outside verified super admin session');
   blocked=false;begin perform public.studio_queue_test('studio_requested');exception when insufficient_privilege then blocked=true;end;
   perform pg_temp.assert(blocked,'No test mail outside verified super admin session');
 end loop;
 perform pg_temp.claims(1);
 perform pg_temp.assert((public.studio_test_health()->>'hours')::int=2,'Owner reminder setting');
 blocked=false;begin perform public.studio_queue_test('arbitrary');exception when raise_exception then blocked=true;end;
 perform pg_temp.assert(blocked,'Mail templates restricted');
 perform public.studio_queue_test('customer_requested');
 blocked=false;begin perform public.studio_queue_test('studio_requested');exception when raise_exception then blocked=true;end;
 perform pg_temp.assert(blocked,'Test mail rate limited');
 perform pg_temp.assert(jsonb_array_length(public.studio_test_health()->'tests')=1,'Single test in delivery history');
 perform pg_temp.assert((select count(*)=0 from public.bookings),'No booking created by test');
 select (now() at time zone 'Asia/Manila')::date+x into d from generate_series(10,80)x where not exists(select 1 from public.bookings where booking_date between(now() at time zone 'Asia/Manila')::date+x and(now() at time zone 'Asia/Manila')::date+x+2) and not exists(select 1 from public.blocked_dates where blocked_date between(now() at time zone 'Asia/Manila')::date+x and(now() at time zone 'Asia/Manila')::date+x+2) limit 1;
 perform pg_temp.claims(3,'aal1');
 payload=jsonb_build_object('service','Portrait Photography','booking_date',d,'start_time','10:00','end_time','12:00','location','Fixture studio venue','phone','09000000000','price',1,'total_price',1,'message',E'Fixture notes\n\n---BOOKING_META---\n'||jsonb_build_object('paymentReference','OPS-FIXTURE-0001','paymentReceiptPath','11111111-0000-4000-8000-000000000003/verified-1111111111111111111111111111111111111111111111111111111111111111.jpg','paymentReceiptName','fixture.jpg')::text);
 perform pg_temp.check_hold();
 key=(public.studio_hold_slot('Portrait Photography',d,'10:00','12:00')->>'id')::uuid;
 b=public.studio_submit_held_booking(payload,key);perform pg_temp.assert(b.total_price=5000 and b.status='pending','Server computes price and pending status');

 perform pg_temp.claims(1);
 select * into p from public.booking_payments where booking_id=b.id;
 b=public.studio_payment_action(b.id,b.version,'review',jsonb_build_object('id',p.id,'status','rejected','reason','Blurry proof','rejection_code','unclear'));
 perform pg_temp.assert(b.paid_amount=0,'Rejected proof has zero credit');
 perform pg_temp.claims(3,'aal1');
 r=public.studio_request_change(b.id,'cancellation','{"reason":"Cancel my appointment"}');
 perform pg_temp.claims(1);
 select * into b from public.bookings where id=r.booking_id;
 b=public.studio_resolve_request(r.id,b.version,'approved','Cancelled with no funds due');
 perform pg_temp.assert(b.status='cancelled','Cancelled');
 perform pg_temp.claims(3,'aal1');
 blocked=false;begin perform public.studio_request_change(b.id,'reschedule','{"reason":"Request new slot"}');exception when raise_exception then blocked=true;end;
 perform pg_temp.assert(blocked,'No new schedule after cancellation');
 blocked=false;begin perform public.studio_save_preparation(b.id,b.version,'{}');exception when raise_exception then blocked=true;end;
 perform pg_temp.assert(blocked,'Closed brief is read-only');
 blocked=false;begin perform public.studio_request_change(b.id,'refund','{"amount":5,"reason":"Request refund"}');exception when raise_exception then blocked=true;end;
 perform pg_temp.assert(blocked,'No refund of unverified deposit');
end $$;
reset role;
select pg_temp.assert((select count(*)=1 and bool_and(recipient='tutokpitikstudios@gmail.com' and booking_id is null) from public.booking_email_outbox where kind='studio_test'),'Fixed studio inbox only');
select pg_temp.assert((select count(*)=1 and bool_and(payload->>'rejection_code'='unclear') from public.booking_email_outbox where kind='payment_rejected'),'Proof guidance queued');
select pg_temp.assert((select count(*)=1 and bool_and(kind='booking_cancelled' and payload->>'approved'='true' and payload->>'notice'='Cancelled with no funds due') from public.booking_email_outbox where kind in ('booking_cancelled','request_resolved')),'One decision email with response');

-- A cancelled client appointment still counts. Only the expressly tagged unpaid
-- walkthrough is excluded, and a restore makes it visible again.
set local role authenticated;
select pg_temp.claims(1);
select pg_temp.assert((select count(*) filter(where item->>'kind'='studio_test')=0 and count(*) filter(where item->>'booking_id' is not null)=5 from jsonb_array_elements(public.studio_email_history()) as item),'Test delivery isolated from operational mail');
select pg_temp.assert((public.studio_finance_report(current_date,current_date+100)->>'bookings')::int=1,'Cancelled booking included by default');
select public.studio_archive_booking(id,version,'Fixture closure') is not null from public.bookings;
reset role;
insert into studio_private.walkthroughs(booking_id) select id from public.bookings where status='cancelled';
set local role authenticated;
select pg_temp.claims(1);
select pg_temp.assert((public.studio_test_health()->>'excluded')::int=1,'Walkthrough identified separately');
select pg_temp.assert((public.studio_finance_report(current_date,current_date+100)->>'bookings')::int=0,'Tagged unpaid archive omitted');
select pg_temp.assert((public.studio_client_experience()->'decision'->>'sample')::int=0,'Test decision excluded');
select pg_temp.assert(jsonb_array_length(public.studio_export_bookings('{"view":"archived"}'))=0,'Fixture omitted in exports');
select public.studio_archive_booking(id,version,'Fixture restore',true) is not null from public.bookings;
select pg_temp.assert((public.studio_finance_report(current_date,current_date+100)->>'bookings')::int=1,'Report includes restored records');
reset role;
