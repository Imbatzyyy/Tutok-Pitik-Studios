-- Add the server-side services first so the existing website can stay online.
begin;
set local lock_timeout='5s';
create table studio_private.form_checks (
 token_digest text primary key check(token_digest ~ '^[0-9a-f]{64}$'),
 actor uuid, session_id uuid, issued_at timestamptz not null default clock_timestamp(),
 consumed boolean not null default false
);
create index form_checks_recent on studio_private.form_checks(actor, session_id, issued_at desc) where not consumed;
create index form_checks_expiry on studio_private.form_checks(issued_at);
create table studio_private.protection_events (
 kind text not null, started timestamptz not null, hits integer not null default 1,
 last_seen timestamptz not null default now(), primary key(kind,started)
);
alter table studio_private.form_checks enable row level security;
alter table studio_private.protection_events enable row level security;
revoke all on studio_private.form_checks,studio_private.protection_events from public,anon,authenticated;

-- Used only after successful server-side Turnstile validation. The digest also
-- serializes concurrent redemption before upstream duplicate detection settles.
create function public.studio_accept_check(p_digest text,p_actor uuid,p_session uuid)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if (p_actor is null)<>(p_session is null) then return false; end if;
 if p_actor is not null and not exists (
  select from public.users u join auth.sessions s on s.user_id=u.id
  where u.id=p_actor and u.role='customer' and u.status='active' and s.id=p_session
   and (s.not_after is null or s.not_after>now())
 ) then return false;end if;
 insert into studio_private.form_checks(token_digest,actor,session_id,consumed)
 values(p_digest,p_actor,p_session,p_actor is null) on conflict do nothing;
 return found;
end $$;

create function studio_private.require_hold_check() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.customer is distinct from auth.uid() then raise exception 'Sign in to reserve a slot.';end if;
 update studio_private.form_checks set consumed=true where actor=new.customer and not consumed
 and session_id=(auth.jwt()->>'session_id')::uuid and issued_at>clock_timestamp()-interval '2 minutes'
 and exists(select from auth.sessions s where s.id=form_checks.session_id and s.user_id=new.customer
  and (s.not_after is null or s.not_after>now()));
 if not found then raise exception 'Refresh this page and complete verification before holding a time. If you already paid, contact the studio first.';end if;
 return new;
end $$;

create function public.studio_receipt_eligible(p_user uuid,p_subject uuid,p_session uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select from public.users u join auth.sessions s on s.user_id=u.id
  where u.id=p_user and u.role='customer' and u.status='active' and s.id=p_session
  and (s.not_after is null or s.not_after>now())) and
 (exists(select from studio_private.booking_holds where id=p_subject and customer=p_user and created_at>now()-interval '7 days')
 or exists(select from public.bookings where id=p_subject and user_id=p_user and status<>'cancelled' and archived_at is null))
$$;

-- Only coarse counts leave the fixed-window limiter. Never store a password,
-- CAPTCHA, raw address, email, receipt, or free-form request body in this log.
create function public.studio_protection_event(p_kind text) returns void
language plpgsql security definer set search_path='' as $$
declare threshold integer; caption text; total integer;
begin
 select n,title into threshold,caption from (values
 ('admin_failed',6,'Repeated unsuccessful team sign-ins'),
 ('admin_limited',1,'Team sign-in limit reached'),
 ('recovery_limited',1,'Team recovery limit reached'),
 ('inquiry_limited',3,'Repeated inquiry limits'),
 ('hold_limited',3,'Repeated reservation limits'),
 ('verification_failed',8,'Repeated form verification failures'),
 ('receipt_invalid',4,'Repeated invalid receipt uploads'),
 ('receipt_limited',2,'Receipt upload limits reached'),
 ('verification_unavailable',2,'Form verification service unavailable')
 ) t(k,n,title) where k=p_kind;
 if not found then raise exception 'Unknown category'; end if;
 insert into studio_private.protection_events as e(kind,started)
 values(p_kind,date_bin('15 minutes',now(),timestamptz '2000-01-01 00:00:00+00'))
 on conflict(kind,started) do update set hits=e.hits+1,last_seen=now() returning hits into total;
 if total=threshold then
  perform studio_private.notice('security_notice','guard:'||p_kind||':'||floor(extract(epoch from now())/3600),null,
   caption||'. Review Security and health in the studio workspace.');
 end if;
end $$;

create function public.studio_security_summary() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if not public.is_studio_admin() then raise exception 'Administrator access required' using errcode='42501';end if;
 return (select coalesce(jsonb_agg(to_jsonb(e) order by last_seen desc),'[]'::jsonb) from
 (select kind,sum(hits) hits,max(last_seen) last_seen from studio_private.protection_events
  where started>now()-interval '24 hours' group by kind) e);
end $$;

create function public.studio_record_site_health(p_web boolean,p_admin boolean,p_cert_until timestamptz)
returns void language plpgsql security definer set search_path='' as $$
declare d integer:=floor(extract(epoch from p_cert_until-now())/86400); status text; info text;
begin
 if p_web is not true or p_admin is not true then
  status='failed';
  info=case when p_web is not true then 'Customer site check failed. ' else '' end||
       case when p_admin is not true then 'Team login page check failed. ' else '' end||'Check the Netlify deployment and HTTPS.';
 elsif d is null or d<0 then status='failed';info='Could not verify the website certificate.';
 elsif d<15 then status='warning';info='HTTPS certificate expires in '||d||' days. Check renewal in Netlify.';
 else status='healthy';info='Customer website and team sign-in page responded over HTTPS.';end if;
 insert into public.studio_operations(key,state,detail,metadata) values('website-https',status,info,
  jsonb_build_object('customer',p_web,'admin',p_admin,'certificate_expires',p_cert_until))
 on conflict(key) do update set state=excluded.state,detail=excluded.detail,metadata=excluded.metadata,checked_at=now();
 if status='warning' then
  perform studio_private.notice('security_notice','tls-expiry:'||(now() at time zone 'Asia/Manila')::date,null,info);
 end if;
end $$;

insert into public.studio_operations(key,state,detail) values('website-https','pending','Waiting for the first scheduled website check.');
create function studio_private.guard_heartbeat() returns void language plpgsql security definer set search_path='' as $$
begin
 delete from studio_private.login_limits where window_start<now()-interval '1 day';
 delete from studio_private.form_checks where issued_at<now()-interval '15 minutes';
 delete from studio_private.protection_events where started<now()-interval '30 days';
 if exists(select from public.studio_operations where key='website-https' and checked_at<now()-interval '45 minutes') then
  perform studio_private.notice('security_notice','site-check-missing:'||(now() at time zone 'Asia/Manila')::date,null,
   'Website checks have stopped reporting. Check the website and Netlify scheduled functions.');
 end if;
end $$;
revoke all on function public.studio_accept_check(text,uuid,uuid),public.studio_receipt_eligible(uuid,uuid,uuid),
 public.studio_protection_event(text),public.studio_record_site_health(boolean,boolean,timestamptz),
 public.studio_security_summary(),studio_private.require_hold_check(),studio_private.guard_heartbeat() from public,anon,authenticated;
grant execute on function public.studio_accept_check(text,uuid,uuid),public.studio_receipt_eligible(uuid,uuid,uuid),
 public.studio_protection_event(text),public.studio_record_site_health(boolean,boolean,timestamptz) to service_role;
grant execute on function public.studio_security_summary() to authenticated;
select cron.schedule('studio-guard-heartbeat','8,23,38,53 * * * *','select studio_private.guard_heartbeat()');
notify pgrst,'reload schema';
commit;
