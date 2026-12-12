import { isDemoMode, supabase } from './supabase';
import { compressImage } from './images';

async function post(
  name: 'studio-hold-check' | 'studio-receipt',
  body: BodyInit,
  headers: Record<string, string>,
) {
  const {
    data: { session },
  } = await supabase.auth.getSession();
  if (!session) throw new Error('Please sign in again.');
  const response = await fetch('/.netlify/functions/' + name, {
    method: 'POST',
    headers: { ...headers, Authorization: 'Bearer ' + session.access_token },
    body,
    redirect: 'error',
    cache: 'no-store',
    signal: AbortSignal.timeout(25000),
  });
  const data = await response.json().catch(() => null);
  if (!response.ok || !data)
    throw new Error(data?.message || 'Could not confirm your request. Please retry or contact the studio.');
  return data;
}

export async function verifyHold(captchaToken?: string) {
  if (isDemoMode && import.meta.env.DEV) return;
  if (!captchaToken)
    throw new Error('Complete verification first. Refresh this page if the check did not load.');
  await post('studio-hold-check', JSON.stringify({ captchaToken }), { 'Content-Type': 'application/json' });
}

export async function sendReceipt(owner: string, subject: string, file: Blob) {
  if (!file.size || file.size > 4 * 1024 * 1024) throw new Error('Choose a smaller, clear receipt.');
  if (isDemoMode && import.meta.env.DEV) {
    const path = owner + '/' + subject + '.jpg';
    const { error } = await supabase.storage.from('payment-receipts').upload(path, file);
    if (error) throw error;
    return path;
  }
  const { path } = await post('studio-receipt', file, {
    'Content-Type': 'image/jpeg',
    'X-Studio-Reference': subject,
  });
  if (typeof path !== 'string' || !path.startsWith(owner + '/verified-'))
    throw new Error('Check your account and try again.');
  return path;
}

export async function receiptImage(file: File) {
  if (!file.size || file.size > 15 * 1024 * 1024) throw new Error('Choose a file under 15 MB.');
  if (file.type === 'application/pdf') {
    // Render on this device. Never store a PDF, embedded links or scripts as a receipt.
    const { pdfReceipt } = await import('./receipt-page');
    return pdfReceipt(file);
  }
  if (!['image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/heif'].includes(file.type))
    throw new Error('Choose a JPEG, PNG, WebP, HEIC or single-page PDF receipt.');
  const image = await compressImage(file, 1600, 0.88);
  if (Math.min(image.width, image.height) < 100) throw new Error('Choose a larger, readable screenshot.');
  return image;
}
