import { connect } from 'node:tls';
import { site, service } from './protection.mjs';

export function certificate() {
  const host = new URL(site).hostname;
  return new Promise((resolve, reject) => {
    const socket = connect({
      host,
      port: 443,
      servername: host,
      rejectUnauthorized: true,
      minVersion: 'TLSv1.2',
    });
    const timer = setTimeout(() => socket.destroy(Error('Timeout')), 6000);
    socket.once('error', reject);
    socket.once('close', () => clearTimeout(timer));
    socket.once('secureConnect', () => {
      const expiry = Date.parse(socket.getPeerCertificate().valid_to);
      socket.destroy();
      if (!Number.isFinite(expiry)) reject(Error('Unknown validity'));
      else resolve(new Date(expiry).toISOString());
    });
  });
}
async function checkPage(path) {
  const r = await fetch(site + path, {
    redirect: 'error',
    cache: 'no-store',
    signal: AbortSignal.timeout(5500),
  });
  if (r.status !== 200 || !r.headers.get('content-type')?.includes('text/html')) return false;
  const html = await r.text();
  return (
    html.includes('id="root"') &&
    html.includes('/assets/') &&
    /Tutok Pitik Studios/i.test(html) &&
    (path === '/' || /no-store/i.test(r.headers.get('cache-control') || ''))
  );
}
export async function checkSite(probe = checkPage, inspect = certificate, report = service) {
  const run = async () =>
    Promise.all([
      probe('/').catch(() => false),
      probe('/admin/login').catch(() => false),
      inspect().catch(() => null),
    ]);
  let result = await run();
  if (!result.every(Boolean)) result = await run();
  const [p_web, p_admin, p_cert_until] = result;
  await report('studio_record_site_health', { p_web, p_admin, p_cert_until });
  return { p_web, p_admin, p_cert_until };
}
