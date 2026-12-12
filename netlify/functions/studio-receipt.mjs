import jpeg from 'jpeg-js';
import { createHash } from 'node:crypto';
import {
  site,
  project,
  serviceHeaders,
  service,
  uuid,
  identity,
  withinLimit,
  record,
  reply,
} from '../lib/protection.mjs';

const max = 4 * 1024 * 1024;
const invalid = async () => {
  await record('receipt_invalid');
  return reply(422, 'Choose a clear receipt image. Keep your original receipt and do not pay again.');
};

export function sanitize(bytes) {
  if (
    bytes.length < 128 ||
    bytes.length > max ||
    bytes[0] !== 255 ||
    bytes[1] !== 216 ||
    bytes.at(-2) !== 255 ||
    bytes.at(-1) !== 217
  )
    throw Error('Invalid image');
  const { width, height, data } = jpeg.decode(bytes, {
    maxResolutionInMP: 4,
    maxMemoryUsageInMB: 128,
    tolerantDecoding: false,
    useTArray: true,
  });
  if (Math.min(width, height) < 100 || Math.max(width, height) > 2000)
    throw Error('Invalid receipt dimensions');
  // Discard all original metadata, embedded thumbnails, and unused bytes.
  const clean = jpeg.encode({ data, width, height }, 90).data;
  if (clean.length > max) throw Error('File too large');
  return clean;
}
export default async function receipt(req, ctx) {
  if (req.method !== 'POST') return reply(405, 'POST required.');
  if (req.headers.get('origin') !== site || !ctx.ip) return reply(403, 'Open the studio website.');
  if (req.headers.get('content-type') !== 'image/jpeg') return reply(415, 'Choose a receipt image.');
  if (Number(req.headers.get('content-length')) > max) return reply(413, 'Receipt too large.');
  const subject = req.headers.get('x-studio-reference');
  if (!uuid.test(subject)) return reply(400, 'Check your booking or payment hold.');
  try {
    if (!(await withinLimit('receipt-ip', ctx.ip, 40, 'receipt_limited')))
      return reply(429, 'Please wait 15 minutes or contact the studio. Do not pay again.');
    const user = await identity(req);
    if (!user) return reply(401, 'Sign in again to upload your receipt.');
    if (!(await withinLimit('receipt-user', user.id, 12, 'receipt_limited')))
      return reply(429, 'Please contact the studio or retry in 15 minutes. Do not pay again.');
    if (
      (await service('studio_receipt_eligible', {
        p_user: user.id,
        p_subject: subject,
        p_session: user.session,
      })) !== true
    )
      return reply(403, 'Check your booking or contact the studio before paying again.');
    const bytes = Buffer.from(await req.arrayBuffer());
    let clean;
    try {
      clean = sanitize(bytes);
    } catch {
      return await invalid();
    }
    const path = user.id + '/verified-' + createHash('sha256').update(clean).digest('hex') + '.jpg';
    const url = project + '/storage/v1/object/payment-receipts/' + path;
    const stored = await fetch(url, {
      method: 'POST',
      headers: {
        ...serviceHeaders(),
        'Content-Type': 'image/jpeg',
        'Cache-Control': 'max-age=0',
        'x-upsert': 'false',
      },
      body: clean,
      redirect: 'error',
      signal: AbortSignal.timeout(8000),
    });
    if (!stored.ok) {
      if (![400, 409].includes(stored.status)) throw Error();
      // A retry can reuse the immutable object only when its bytes match.
      const existing = await fetch(project + '/storage/v1/object/authenticated/payment-receipts/' + path, {
        headers: serviceHeaders(),
        signal: AbortSignal.timeout(5000),
        redirect: 'error',
      });
      if (!existing.ok || !Buffer.from(await existing.arrayBuffer()).equals(clean)) throw Error();
    }
    return reply(200, 'Image accepted for manual review.', { path });
  } catch {
    return reply(503, 'Keep your receipt. Retry the upload or contact the studio. Do not pay again.');
  }
}
