import { PGlite } from '@electric-sql/pglite';
import { uuid_ossp } from '@electric-sql/pglite/contrib/uuid_ossp';
import fs from 'node:fs';
const sql = (path) => fs.readFileSync(path, 'utf8');
const db = new PGlite({ extensions: { uuid_ossp } });
let step = 'provider shims';
try {
  await db.exec(`
create role anon;
create role authenticated;
create role service_role bypassrls;
create schema auth;
create schema storage;
create schema realtime;
create schema extensions;
create schema cron;
grant usage on schema auth,storage,realtime,public to anon,authenticated,service_role;
alter default privileges in schema public grant all on tables to anon,authenticated,service_role;
alter default privileges in schema public grant usage on sequences to authenticated,service_role;
create table auth.users (id uuid primary key,email text, raw_user_meta_data jsonb default '{}', encrypted_password text, created_at timestamptz,updated_at timestamptz);
create table auth.mfa_factors (id uuid primary key,user_id uuid, factor_type text,status text,created_at timestamptz,updated_at timestamptz);
create table auth.sessions (id uuid primary key,user_id uuid,aal text, factor_id uuid,created_at timestamptz,updated_at timestamptz, not_after timestamptz);
create function auth.jwt() returns jsonb stable language sql as $$ select nullif(current_setting('request.jwt.claims',true),'')::jsonb $$;
create function auth.uid() returns uuid stable language sql as $$ select (auth.jwt()->>'sub')::uuid $$;
create function auth.role() returns text stable language sql as $$ select auth.jwt()->>'role' $$;
create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text,name text, metadata jsonb,owner uuid,owner_id text,created_at timestamptz default now(), unique(bucket_id,name));
alter table storage.objects enable row level security;
grant all on storage.objects to authenticated,service_role;
grant select on storage.buckets to authenticated,anon;
create function storage.foldername(text) returns text[] immutable language sql as $$select string_to_array($1,'/')$$;
create table realtime.messages(extension text);
create function realtime.topic() returns text language sql as $$select null::text$$;
create function realtime.send(jsonb,text,text,boolean) returns void language sql as $$select null::void$$;
create table cron.job(jobname text,schedule text,active boolean default true);
create function cron.schedule(text,text,text) returns bigint language sql as $$insert into cron.job(jobname,schedule) values ($1,$2);select 1::bigint$$;`);
  step = 'local schema';
  await db.exec(sql('src/database/supabase-schema.sql'));
  for (const name of fs.readdirSync('supabase/migrations').sort()) {
    if (!name.endsWith('.sql') || name.includes('booking_email_schedule')) continue;
    step = name;
    await db.exec(sql('supabase/migrations/' + name));
  }
  console.log('Local migration sequence complete, hosted schedule integration omitted.');
  const ops = sql('tests/sql/studio-operations.sql');
  const setup = ops.slice(0, ops.indexOf('set local role authenticated;'));
  const run = async (label, source) => {
    step = label;
    await db.exec('begin');
    try {
      const results = await db.exec(source);
      console.log(
        label,
        'passed',
        results.at(-1)?.rows[0]?.result || '',
        (source.match(/(?:perform|select) pg_temp\.assert\(/gi) || []).length,
        'assert statements',
      );
    } catch (e) {
      console.error('FAILED', label, e.message, e.where?.slice(0, 400));
      process.exitCode = 1;
    } finally {
      await db.exec('rollback');
    }
  };
  await run('operations', ops);
  for (const name of ['booking-holds', 'checkout', 'partial-deposit', 'protection', 'studio-testing'])
    await run(name, setup + sql('tests/sql/' + name + '.sql'));
  await run('owner reminders', sql('tests/sql/owner-booking-reminders.sql'));
  await run('team reset', sql('tests/sql/studio-password-reset.sql'));
} catch (e) {
  console.log(
    'SETUP STOP',
    step,
    e.message,
    e.hint,
    e.where?.slice(0, 240),
    e.position ? e.query?.slice(Math.max(0, Number(e.position) - 80), Number(e.position) + 80) : '',
  );
  process.exitCode = 1;
} finally {
  await db.close();
}
