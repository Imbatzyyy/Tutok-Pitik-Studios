import { site, identity, verify, withinLimit, reply } from '../lib/protection.mjs';

export default async function holdCheck(request, context) {
  if (request.method !== 'POST') return reply(405, 'POST required.');
  if (request.headers.get('origin') !== site || !context.ip) return reply(403, 'Use the studio website.');
  if (request.headers.get('content-type')?.split(';')[0] !== 'application/json')
    return reply(415, 'JSON required.');
  if (Number(request.headers.get('content-length')) > 3000)
    return reply(413, 'Please refresh your verification.');
  try {
    const text = await request.text();
    if (text.length > 3000) return reply(413, 'Please refresh your verification.');
    let data;
    try {
      data = JSON.parse(text);
    } catch {
      return reply(400, 'Invalid verification.');
    }
    if (!(await withinLimit('hold-ip', context.ip, 30, 'hold_limited')))
      return reply(429, 'Please wait 15 minutes or contact the studio.');
    const user = await identity(request);
    if (!user) return reply(401, 'Please sign in again to hold a time.');
    if (!(await withinLimit('hold-account', user.id, 8, 'hold_limited')))
      return reply(429, 'Please wait 15 minutes before another hold.');
    if (!(await verify(data?.captchaToken, 'reserve', context.ip, user)))
      return reply(403, 'Complete verification again before reserving a time.');
    return reply(200, 'Verified.');
  } catch {
    return reply(503, 'Verification is temporarily unavailable. Retry before paying.');
  }
}
