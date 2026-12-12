import { test } from 'node:test';
import assert from 'node:assert/strict';
import jpeg from 'jpeg-js';
import { site, project } from '../netlify/lib/protection.mjs';
import hold from '../netlify/functions/studio-hold-check.mjs';
import receipt, { sanitize } from '../netlify/functions/studio-receipt.mjs';
import { checkSite } from '../netlify/lib/site-health.mjs';

process.env.VITE_SUPABASE_URL = project;
process.env.SUPABASE_SERVICE_ROLE_KEY = 'server-fixture';
process.env.VITE_SUPABASE_ANON_KEY = 'public-fixture';
process.env.STUDIO_FORMS_TURNSTILE_SECRET = 'test-verifier';
const id = '11111111-1111-4111-8111-111111111111';
const session = '22222222-2222-4222-8222-222222222222';
const subject = '33333333-3333-4333-8333-333333333333';
const jwt =
  'header.' +
  Buffer.from(JSON.stringify({ sub: id, session_id: session })).toString('base64url') +
  '.fixture';
const context = { ip: '192.0.2.1' };
const request = (body = JSON.stringify({ captchaToken: 'unique-test-token' }), headers = {}) =>
  new Request(site, {
    method: 'POST',
    body,
    headers: {
      origin: site,
      authorization: 'Bearer ' + jwt,
      'Content-Type': typeof body === 'string' ? 'application/json' : 'image/jpeg',
      'x-studio-reference': subject,
      ...headers,
    },
  });
function setup(t) {
  const state = {
    calls: [],
    storage: null,
    allowed: true,
    active: true,
    eligible: true,
    accepted: true,
    check: {
      success: true,
      action: 'reserve',
      hostname: new URL(site).hostname,
      challenge_ts: new Date().toISOString(),
    },
  };
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const body = typeof options.body === 'string' ? JSON.parse(options.body) : options.body;
    state.calls.push({ url, body, headers: options.headers });
    if (url === project + '/auth/v1/user') return Response.json({ id }, { status: state.active ? 200 : 401 });
    if (url === 'https://challenges.cloudflare.com/turnstile/v0/siteverify')
      return Response.json(state.check);
    if (url.endsWith('/studio_login_limit')) return Response.json(state.allowed);
    if (url.endsWith('/studio_accept_check')) return Response.json(state.accepted);
    if (url.endsWith('/studio_protection_event')) return new Response(null, { status: 204 });
    if (url.endsWith('/studio_receipt_eligible')) return Response.json(state.eligible);
    if (url.includes('/object/authenticated/payment-receipts/')) return new Response(state.storage);
    if (url.includes('/object/payment-receipts/')) {
      if (state.storage) return new Response('', { status: 409 });
      state.storage = body;
      return Response.json({});
    }
    throw Error('Unexpected service');
  });
  return state;
}
test('Hold binds a single verified challenge to the current authenticated session', async (t) => {
  const state = setup(t);
  const result = await hold(request(), context);
  assert.equal(result.status, 200);
  assert.equal(result.headers.get('cache-control'), 'no-store');
  assert.doesNotMatch(await result.text(), /token|fixture/);
  const approvals = state.calls.filter((c) => c.url.endsWith('studio_accept_check'));
  assert.equal(approvals.length, 1);
  assert.equal(approvals[0].body.p_session, session);
  assert.equal(approvals[0].body.p_actor, id);
  assert.match(approvals[0].body.p_digest, /^[a-f0-9]{64}$/);
  for (const c of state.calls.filter((c) => !c.url.endsWith('/siteverify')))
    assert.doesNotMatch(JSON.stringify(c.body || {}), /unique-test-token|test-verifier|192\.0\.2\.1/);
  state.accepted = false;
  assert.equal((await hold(request(), context)).status, 403);
});
test('Missing, expired, wrong site, wrong action, provider error and inactive session stop before authorization', async (t) => {
  const state = setup(t);
  assert.equal((await hold(request('{}'), context)).status, 403);
  const check = state.check;
  for (const invalid of [
    { action: 'inquiry' },
    { hostname: 'example.invalid' },
    { challenge_ts: new Date(Date.now() - 310000).toISOString() },
    { success: false },
  ]) {
    state.check = { ...check, ...invalid };
    assert.equal((await hold(request(), context)).status, 403);
  }
  state.check = { 'error-codes': ['internal-error'] };
  assert.equal((await hold(request(), context)).status, 503);
  state.active = false;
  assert.equal((await hold(request(), context)).status, 401);
  assert.equal((await hold(request(undefined, { authorization: '' }), context)).status, 401);
  state.allowed = false;
  assert.equal((await hold(request(), context)).status, 429);
  assert(!state.calls.some((c) => c.url.endsWith('studio_accept_check')));
});
const image = (width = 160, height = 160) =>
  jpeg.encode({ width, height, data: Buffer.alloc(width * height * 4, 255), comments: ['do-not-retain'] }, 85)
    .data;
test('Receipts must decode, have readable dimensions and fit the upload limits', () => {
  const valid = image();
  assert(valid.includes('do-not-retain'));
  assert(!sanitize(valid).includes('do-not-retain'));
  for (const invalid of [
    image(40, 140),
    Buffer.from('invalid'),
    valid.subarray(0, -6),
    Buffer.alloc(4194305),
    Buffer.concat([valid, Buffer.from('suffix')]),
  ])
    assert.throws(() => sanitize(invalid));
});
test('Receipts are private and immutable, retries check the stored bytes and ownership is checked first', async (t) => {
  const state = setup(t);
  const submit = (body = image(), headers) => receipt(request(body, headers), context);
  assert.equal((await submit(undefined, { origin: 'https://example.invalid' })).status, 403);
  assert.equal((await submit(undefined, { 'Content-Type': 'application/pdf' })).status, 415);
  assert.equal((await submit(undefined, { authorization: '' })).status, 401);
  state.eligible = false;
  assert.equal((await submit()).status, 403);
  state.eligible = true;
  assert.equal((await submit(Buffer.from('invalid'))).status, 422);
  assert.equal(state.storage, null);
  const res = await submit();
  assert.equal(res.status, 200);
  const { path } = await res.json();
  assert.match(path, new RegExp('^' + id + '/verified-[a-f0-9]{64}[.]jpg$'));
  assert(!state.storage.includes('do-not-retain'));
  assert.equal(state.calls.at(-1).headers['x-upsert'], 'false');
  assert.equal((await (await submit()).json()).path, path);
  state.storage = Buffer.from('mismatch');
  assert.equal((await submit()).status, 503);
});
test('Health monitor retries transient failures once and reports only final results', async () => {
  const reports = [];
  const report = async (name, data) => reports.push({ name, data });
  let attempts = 0;
  const probe = async (path) => path === '/' || ++attempts > 1;
  const until = '2027-01-01T00:00:00Z';
  await checkSite(probe, async () => until, report);
  assert.deepEqual(reports, [
    { name: 'studio_record_site_health', data: { p_web: true, p_admin: true, p_cert_until: until } },
  ]);
  assert.equal(attempts, 2);
  await checkSite(
    async (path) => path === '/admin/login',
    async () => {
      throw Error('TLS error');
    },
    report,
  );
  assert.deepEqual(reports[1].data, { p_web: false, p_admin: true, p_cert_until: null });
});
