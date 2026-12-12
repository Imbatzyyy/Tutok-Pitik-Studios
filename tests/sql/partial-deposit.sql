set local role authenticated;
do $$
declare b public.bookings; retry public.bookings; h jsonb; payload jsonb; p public.booking_payments; d date:=(now() at time zone 'Asia/Manila')::date+7;
begin
 perform pg_temp.claims(3,'aal1');
 perform pg_temp.check_hold();
 h:=public.studio_hold_slot('Birthday Photography',d,'10:00','14:00');
 perform pg_temp.assert((h->>'expires_at')::timestamptz-now()=interval '15 minutes','fifteen minute hold');
 payload:=jsonb_build_object('service','Birthday Photography','booking_date',d,'start_time','10:00','end_time','14:00','location','Quezon City fixture','phone','09000000000','message',E'Fictional birthday\n\n---BOOKING_META---\n'||jsonb_build_object('paymentReference','QA-TEST-ONLY','paymentReceiptPath','11111111-0000-4000-8000-000000000003/verified-1111111111111111111111111111111111111111111111111111111111111111.jpg')::text);
 b:=public.studio_submit_held_booking(payload,(h->>'id')::uuid);
 retry:=public.studio_submit_held_booking(payload,(h->>'id')::uuid);
 perform pg_temp.assert(retry.id=b.id and (select count(*)=1 from public.bookings),'one booking after retry');
 perform pg_temp.assert(b.total_price=4000 and b.status='pending','pending 4000');
 perform pg_temp.claims(1);
 perform public.studio_acknowledge_booking(b.id);
 select * into p from public.booking_payments where booking_id=b.id;
 perform pg_temp.assert(p.amount=2000 and p.status='pending','pending 2000 deposit');
 b:=public.studio_payment_action(b.id,b.version,'record','{"kind":"deposit","amount":1000,"method":"Cash","receipt_checked":true,"reason":"Partial fixture receipt"}');
 perform pg_temp.assert(b.payment_state='partially_paid','insufficient deposit marked partial');
 begin
  b:=public.studio_update_booking(b.id,b.version,'{"status":"confirmed"}');
  raise exception 'Unexpected confirmation';
 exception when others then if sqlerrm not like 'Verify the full%' then raise;end if;end;
 b:=public.studio_payment_action(b.id,b.version,'record','{"kind":"balance","amount":1000,"method":"Cash","receipt_checked":true,"reason":"Deposit remainder fixture"}');
 b:=public.studio_update_booking(b.id,b.version,'{"transportation_fee":200}','Approved quote to review');
 perform pg_temp.assert(b.travel_decision='requested','fee needs approval');
 perform pg_temp.claims(3,'aal1');
 perform public.studio_travel_decision(b.id,b.version,true);
 perform pg_temp.claims(1);
 select * into b from public.bookings where id=b.id;
 b:=public.studio_update_booking(b.id,b.version,'{"status":"confirmed"}');
 perform pg_temp.assert(b.status='confirmed' and b.total_price=4200,'exact base deposit eligible after fee approval');
end $$;
reset role;