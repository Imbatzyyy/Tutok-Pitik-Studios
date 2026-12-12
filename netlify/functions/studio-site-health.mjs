import { checkSite } from '../lib/site-health.mjs';

// Production only. A separate database schedule checks for missed reports.
export const config = { schedule: '*/15 * * * *' };
export default async function monitor() {
  try {
    const result = await checkSite();
    return new Response(null, { status: result.p_web && result.p_admin && result.p_cert_until ? 204 : 503 });
  } catch {
    return new Response(null, { status: 503 });
  }
}
