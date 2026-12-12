import { createHmac } from 'node:crypto';

export const site = 'https://tutokpitikstudios.com';
export const project = 'https://dhqxzrzjvgcmjjkmxlfs.supabase.co';
export const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
export const reply = (status, message, fields = {}) =>
  Response.json(
    { message, ...fields },
    {
      status,
      headers: { 'Cache-Control': 'no-store', ...(status === 429 ? { 'Retry-After': '900' } : {}) },
    },
  );
export function serviceHeaders() {
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!key || process.env.VITE_SUPABASE_URL?.replace(/\/$/, '') !== project)
    throw Error('Configuration unavailable');
  return { apikey: key, Authorization: 'Bearer ' + key };
}
export async function service(name, args) {
  const response = await fetch(project + '/rest/v1/rpc/' + name, {
    method: 'POST',
    headers: { ...serviceHeaders(), 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(4500),
    redirect: 'error',
  });
  if (!response.ok) throw Error('Service unavailable');
  return response.status === 204 ? null : response.json();
}
export const digest = (scope, value) =>
  createHmac('sha256', serviceHeaders().apikey)
    .update('studio:' + scope + ':' + value)
    .digest('hex');
export async function record(kind) {
  // A logging outage must never authorize a request or expose internal errors.
  await service('studio_protection_event', { p_kind: kind }).catch(() => {});
}
export async function withinLimit(scope, value, maximum, kind) {
  const ok = await service('studio_login_limit', { p_key: digest(scope, value), p_max: maximum });
  if (ok !== true && kind) await record(kind);
  return ok === true;
}
export async function identity(request) {
  const authorization = request.headers.get('authorization') || '';
  if (authorization.length > 10000 || !/^Bearer [\w-]+\.[\w-]+\.[\w-]+$/.test(authorization)) return;
  const result = await fetch(project + '/auth/v1/user', {
    headers: { apikey: process.env.VITE_SUPABASE_ANON_KEY, Authorization: authorization },
    signal: AbortSignal.timeout(4500),
    redirect: 'error',
  });
  if (!result.ok) return;
  const { id } = await result.json();
  const claims = JSON.parse(Buffer.from(authorization.split('.')[1], 'base64url').toString());
  if (claims.sub === id && uuid.test(id) && uuid.test(claims.session_id))
    return { id, session: claims.session_id };
}
export async function verify(token, action, ip, user) {
  const secret = process.env.STUDIO_FORMS_TURNSTILE_SECRET;
  if (!secret) throw Error('Verification not configured');
  if (typeof token !== 'string' || !token.trim() || token.length > 2048) return false;
  let data;
  try {
    const res = await fetch('https://challenges.cloudflare.com/turnstile/v0/siteverify', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ secret, response: token, remoteip: ip }),
      redirect: 'error',
      signal: AbortSignal.timeout(5500),
    });
    if (!res.ok) throw Error();
    data = await res.json();
    if (
      data['error-codes']?.some((x) =>
        ['invalid-input-secret', 'missing-input-secret', 'internal-error'].includes(x),
      )
    )
      throw Error();
  } catch {
    await record('verification_unavailable');
    throw Error('Temporary verification error');
  }
  const age = Date.now() - Date.parse(data.challenge_ts);
  if (
    data.success !== true ||
    data.hostname !== new URL(site).hostname ||
    data.action !== action ||
    !Number.isFinite(age) ||
    age > 300000 ||
    age < -30000
  ) {
    await record('verification_failed');
    return false;
  }
  return (
    (await service('studio_accept_check', {
      p_digest: digest('turnstile', token),
      p_actor: user?.id ?? null,
      p_session: user?.session ?? null,
    })) === true
  );
}
