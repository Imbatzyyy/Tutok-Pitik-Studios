-- Apply after the customer bundle and upload handler are live.
begin;
set local lock_timeout='5s';
create trigger studio_check_hold before insert on studio_private.booking_holds
for each row execute function studio_private.require_hold_check();
-- Only studio_submit_held_booking may call the price/ledger writer.
revoke execute on function public.studio_create_booking(jsonb,uuid) from public,anon,authenticated;

-- The new handler decodes, bounds and re-encodes every receipt before storage.
-- The bucket stays private. Existing reads and unrelated uploads are unchanged.
drop policy if exists "Customers upload their own receipts" on storage.objects;
create policy "Server validates receipt uploads" on storage.objects as restrictive for insert
 to anon,authenticated with check(bucket_id<>'payment-receipts');
update storage.buckets set public=false,file_size_limit=4194304,allowed_mime_types=array['image/jpeg']
 where id='payment-receipts';
create or replace function studio_private.assert_receipt(p_path text) returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or p_path is null or p_path !~ ('^'||auth.uid()::text||'/verified-[a-f0-9]{64}[.]jpg$')
 or not exists(select from storage.objects where bucket_id='payment-receipts' and name=p_path
   and metadata->>'mimetype'='image/jpeg' and (metadata->>'size')::bigint between 128 and 4194304)
 then raise exception 'Upload a valid receipt through the current booking form. Keep your original receipt and do not pay again.';end if;
end $$;

-- Block exact proof reuse and punctuation-only reference variations across
-- verified GCash entries. Leave rejected and fully reversed items correctable.
create function studio_private.verify_payment_identity() returns trigger language plpgsql security definer set search_path='' as $$
declare ref text:=regexp_replace(lower(new.reference),'[ -]','','g');
begin
 if new.source='customer' and tg_op='INSERT' then
  if coalesce(length(ref),0)<6 then raise exception 'Enter at least six letters or digits from your transaction reference.';end if;
  perform pg_advisory_xact_lock(hashtextextended('proof:'||split_part(new.proof_path,'/',2),0));
  if exists(select from public.booking_payments x where split_part(x.proof_path,'/',2)=split_part(new.proof_path,'/',2)
    and x.status in ('pending','verified')
    and not exists(select from public.booking_payments r where r.reversal_of=x.id and r.status='verified'))
  then raise exception 'This receipt is already on file. Check your bookings or contact the studio before paying again.';end if;
 end if;
 if new.status='verified' and new.kind in ('deposit','balance') and lower(trim(new.method))='gcash' and ref<>'' then
  perform pg_advisory_xact_lock(hashtextextended('ref:gcash:'||ref,0));
  if exists(select from public.booking_payments x where x.id<>new.id and x.status='verified'
    and x.kind in ('deposit','balance') and lower(trim(x.method))='gcash'
    and regexp_replace(lower(x.reference),'[ -]','','g')=ref
    and not exists(select from public.booking_payments r where r.reversal_of=x.id and r.status='verified'))
  then raise exception 'This transaction has already been verified. Review the existing payment.';end if;
 end if;
 return new;
end $$;
revoke all on function studio_private.verify_payment_identity() from public,anon,authenticated;
create trigger studio_payment_identity before insert or update of status on public.booking_payments
 for each row execute function studio_private.verify_payment_identity();
notify pgrst,'reload schema';
commit;
