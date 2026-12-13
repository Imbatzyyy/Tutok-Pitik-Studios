// Shared by the super admin preview and the server's fixed-recipient email test.
// Never copy a reservation, a payment proof, or a client address into these fixtures.
export const testTemplates = {
  customer_requested: 'Customer acknowledgment',
  studio_requested: 'New booking notification',
  payment_rejected: 'Payment proof review',
  booking_cancelled: 'Approved cancellation',
  customer_confirmed: 'Booking confirmation',
  owner_booking_unseen: 'Unopened booking reminder',
  security_notice: 'Security alert',
};
export type TestKind = keyof typeof testTemplates;

export const reviewReasons = {
  unclear: [
    'Unclear screenshot',
    'Upload a clearer copy of the original receipt showing the amount and reference.',
  ],
  amount: [
    'Amount mismatch',
    'Compare the receipt amount with the requested deposit. Contact the studio to reconcile any difference.',
  ],
  reference: [
    'Incorrect reference',
    'Check the reference on your original receipt and correct it in your booking.',
  ],
  duplicate: [
    'Duplicate submission',
    'We may already have this transaction. Contact the studio with the original reference.',
  ],
  missing: ['Payment not located', 'Contact the studio with your original reference so we can trace the transfer.'],
  cancelling: [
    'Cancellation in progress',
    'Wait for the cancellation decision in your booking. No new proof is needed.',
  ],
  administrative: ['Administrative review', 'No payment or further action is needed.'],
} as const;

export function sampleBooking(kind: TestKind, hours = 2) {
  if (!Object.hasOwn(testTemplates, kind)) throw new Error('Unknown test template');
  const cancelled = kind === 'booking_cancelled';
  const confirmed = kind === 'customer_confirmed';
  const rejected = kind === 'payment_rejected';
  return {
    id: 'sample',
    full_name: 'Sample client',
    email: 'sample@example.invalid',
    phone: 'Sample only',
    service: 'Portrait Photography',
    price: 2500,
    duration: 1,
    total_price: 2500,
    transportation_fee: 0,
    paid_amount: confirmed ? 1250 : 0,
    refunded_amount: 0,
    location: 'Sample studio',
    booking_date: '2030-06-08',
    start_time: '14:00:00',
    end_time: '15:00:00',
    status: cancelled ? 'cancelled' : confirmed ? 'confirmed' : 'pending',
    payment_state: confirmed ? 'deposit_verified' : rejected || cancelled ? 'rejected' : 'under_review',
    gallery_status: 'not_started',
    remaining_balance: confirmed ? 1250 : 2500,
    approved: cancelled,
    waiting_hours: hours,
    rejection_code: 'unclear',
    studio: ['studio_requested', 'security_notice', 'owner_booking_unseen'].includes(kind),
    notice: cancelled
      ? 'Your sample cancellation has been approved.'
      : rejected
        ? 'The reference is unreadable.'
        : kind === 'security_notice'
          ? 'This is a scheduled alert example. No security incident occurred.'
          : '',
    message: 'Simulation only',
    created_at: '2030-06-01T02:00:00Z',
  };
}
