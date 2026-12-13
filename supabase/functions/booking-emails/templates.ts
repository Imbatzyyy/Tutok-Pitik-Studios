import { STUDIO_EMAIL, SITE, renderEmail, detailRows, escapeHtml } from '../_shared/email.ts';
import { reviewReasons, sampleBooking, type TestKind } from './samples.ts';
const money = (value: unknown) =>
  new Intl.NumberFormat('en-PH', { style: 'currency', currency: 'PHP' }).format(Number(value) || 0);
export function emailContent(job: any): { subject: string; text: string; html: string } {
  if (job.kind === 'studio_test') {
    const kind: TestKind = job.payload.template;
    const sample = emailContent({ kind, payload: sampleBooking(kind, job.payload.hours) });
    const label = 'Studio test only. No appointment, payment or incident was created.';
    const url = SITE + '/admin/testing';
    return {
      subject: '[TEST] ' + sample.subject,
      text: label + '\n\n' + sample.text.replace(/https:\/\/tutokpitikstudios\.com\/[^\s]+/g, url),
      html: sample.html
        .replace(/href="https:\/\/tutokpitikstudios\.com\/[^"]*"/g, 'href="' + url + '"')
        .replace(
          /<body[^>]*>/i,
          (match) => match + '<p style="text-align:center;font-weight:bold;color:#96382c">TEST · ' + label + '</p>',
        ),
    };
  }
  const b = job.payload;
  const notices: Record<string, string> = {
    payment_case: 'A GCash payment needs review',
    case_resolved: 'Your payment concern was reviewed',
    studio_digest: 'Your studio day',
    security_notice: 'Studio access and service alert',
    urgent_notice: 'A booking needs attention',
    waiting_open: 'A schedule changed on your preferred date',
  };
  if (Object.hasOwn(notices, job.kind)) {
    const heading = notices[job.kind];
    const message = String(b.notice || 'Sign in to review the update.');
    const path: Record<string, string> = {
      payment_case: '/admin/inbox',
      case_resolved: '/account/bookings',
      studio_digest: '/admin',
      security_notice: '/admin/security',
      urgent_notice: '/admin',
      waiting_open: '/#contact',
    };
    const actionUrl = SITE + path[job.kind];
    const shortId = b.id ? ' · ' + String(b.id).slice(0, 8).toUpperCase() : '';
    const html = renderEmail({
      heading,
      preheader: message,
      contentHtml: '<p>' + escapeHtml(message) + '</p>',
      actionUrl,
      action: b.studio ? 'Open studio workspace' : 'View update',
      footnote: 'Keep your payment references and login codes private. We never request your password by email.',
    });
    return { html, subject: heading + shortId, text: [heading, message, actionUrl].join('\n\n') };
  }
  const ownerReminder = job.kind === 'owner_booking_unseen';
  const studio = ownerReminder || job.kind === 'studio_requested' || b.studio === true;
  const confirmed = job.kind === 'customer_confirmed';
  const reference = `TPS-${String(b.id).slice(0, 6).toUpperCase()}`;
  const headings: Record<string, string> = {
    delivery_soon: 'A gallery is due soon',
    owner_booking_unseen: 'A booking has not been opened yet',
    booking_cancelled: 'Your booking was cancelled',
    request_received: 'A booking request needs review',
    request_resolved: 'Your booking request was updated',
    booking_message: 'You have a new booking message',
    payment_rejected: 'Your payment proof needs attention',
    gallery_ready: 'Your gallery is ready',
    shoot_reminder: 'Your photography session is coming up',
    delivery_overdue: 'A gallery delivery needs attention',
  };
  const cancellation = job.kind === 'booking_cancelled';
  const rejection = job.kind === 'payment_rejected';
  if (cancellation && b.approved) headings.booking_cancelled = 'Your cancellation has been approved';
  const heading =
    headings[job.kind] ||
    (studio
      ? b.urgent
        ? 'Urgent · upcoming booking request'
        : 'New booking request'
      : confirmed
        ? 'Your booking is confirmed'
        : 'We received your booking request');
  const messages: Record<string, string> = {
    delivery_soon: 'Check editing progress and the gallery deadline. Update your client in the booking workspace.',
    owner_booking_unseen:
      'No admin has opened this booking in the studio workspace. Please review the request. Opening it marks it as seen; it does not confirm the reservation or payment.',
    booking_cancelled:
      'This reservation is now cancelled. Open your booking for the decision and any refund request status.',
    request_received:
      'Review the requested change in the studio workspace. The existing reservation remains in place until an approved change is saved.',
    request_resolved: 'Open your booking to see the studio response and your current schedule.',
    booking_message: 'There is a new message about your booking. Sign in to read and reply securely.',
    payment_rejected: 'The submitted proof could not be verified.',
    gallery_ready:
      'Your photographs are ready to view. Open your booking to access the gallery and share any revision request.',
    shoot_reminder:
      'Your session is within the next 24 hours. Review your schedule, venue and preparation details.',
    delivery_overdue:
      'The delivery due date has passed. Review the gallery progress and contact the client with an update.',
  };
  if (cancellation) {
    messages.booking_cancelled =
      'The appointment has been cancelled and its time released. No further payment is required. ' +
      (Number(b.paid_amount) > 0
        ? 'Check the payment record and any refund decisions in your booking. Cancellation does not transfer funds.'
        : 'If you already sent a payment, contact the studio with your original reference.');
  }
  if (rejection) {
    const reason = b.rejection_code as keyof typeof reviewReasons;
    const guidance = Object.hasOwn(reviewReasons, reason)
      ? reviewReasons[reason][1]
      : 'Review the studio note below and contact us if you need help.';
    messages.payment_rejected =
      (b.status === 'cancelled' ? 'This appointment is cancelled.' : guidance) +
      ' Do not send another payment for this transaction.';
  }
  const message =
    messages[job.kind] ||
    (studio
      ? 'A new booking is ready for review in your studio dashboard. Check the submitted GCash receipt before approving it.'
      : confirmed
        ? 'The studio has approved your booking. Your confirmed session details are below.'
        : 'Your booking request and GCash receipt have been submitted. The studio will review your payment and availability, then send a separate confirmation. This acknowledgment does not confirm payment.');
  const rows: [string, unknown][] = [
    ['Reference', reference],
    ['Client', b.full_name],
    ['Service', b.service],
    ['Date', b.booking_date],
    ['Time (Philippines)', `${String(b.start_time).slice(0, 5)} – ${String(b.end_time).slice(0, 5)}`],
    ['Location', b.location],
    ['Session total', money(b.total_price)],
    ['Transportation included', money(b.transportation_fee)],
  ];
  if (b.notice) rows.push([cancellation ? 'Studio decision' : 'Update', b.notice]);
  if (cancellation) {
    rows.push(['Verified payments', money(b.paid_amount)]);
    if (b.refunded_amount != null) rows.push(['Recorded refunds', money(b.refunded_amount)]);
  }
  if (['customer_requested', 'studio_requested'].includes(job.kind) && b.total_price != null) {
    const deposit = Math.max(0, Number(b.total_price) - Number(b.transportation_fee || 0)) / 2;
    rows.push(
      ['Deposit submitted for review', money(deposit)],
      ['Balance if deposit is verified', money(Number(b.total_price) - deposit)],
    );
  } else if (
    !rejection &&
    job.kind !== 'booking_cancelled' &&
    b.status !== 'cancelled' &&
    b.remaining_balance !== undefined
  )
    rows.push(['Outstanding balance', money(b.remaining_balance)]);
  if (!cancellation && b.delivery_due) rows.push(['Delivery due', b.delivery_due]);
  if (ownerReminder) {
    rows.splice(5); // Keep repeat alerts brief; private notes and contact details stay in the workspace.
    if (b.waiting_hours !== undefined) rows.push(['Waiting for attention', `${b.waiting_hours} hours`]);
  }
  if (studio && !ownerReminder) rows.push(['Customer email', b.email], ['Phone', b.phone], ['Notes', b.message]);
  const text = [
    heading,
    message,
    ...rows.map(([k, v]) => `${k}: ${String(v ?? '')}`),
    `Open ${studio ? 'the admin dashboard' : 'Profile → Bookings'}: ${studio ? `${SITE}/admin/bookings/${b.id}` : `${SITE}/account/bookings?booking=${encodeURIComponent(b.id)}`}`,
    `Questions? ${STUDIO_EMAIL}`,
  ].join('\n\n');
  const html = renderEmail({
    heading,
    preheader: message,
    contentHtml: `<p style="margin:0">${escapeHtml(message)}</p>${detailRows(rows)}`,
    actionUrl: studio
      ? `${SITE}/admin/bookings/${b.id}`
      : `${SITE}/account/bookings?booking=${encodeURIComponent(b.id)}`,
    action: studio ? 'Open studio dashboard' : 'View my bookings',
    footnote: `Sign in ${studio ? 'through the studio workspace' : 'to your account'} to view this booking. Payment receipts are available only through your authenticated account.`,
  });
  return { subject: `${heading} · ${reference}`, html, text };
}
