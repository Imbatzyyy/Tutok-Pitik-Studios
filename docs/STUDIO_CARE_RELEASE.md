# Studio care release

## Daily operations

- Open `/admin/login` with a team account. Start in Daily review. Check upcoming sessions, past appointments and missing gallery dates. Assign the photographer and editor. Opening an item acknowledges it. Resolve each issue separately.
- Check received funds against GCash or the cash record before verifying them. A reference or an uploaded image alone does not prove receipt. Confirmation requires a net verified deposit of at least half the session price. A separate travel quote requires client approval. Keep corrections and refunds in the ledger.
- For a transfer without a booking, claim the payment case in Inquiries. Review any private proof, check the transaction, and record a clear resolution for the client. Closing a case does not itself move money or create a booking.
- Review legacy payments, deadlines and gallery delivery with the owner before making changes. The migration preserves existing records. Do not infer transactions from old notes.
- The morning summary runs at 08:10 Manila time. Check Security & health for delayed or failed email and backup activity. Check the delivery provider before retrying an uncertain send.
- Waitlist notices invite customers to check availability. They do not reserve slots. Keep feedback private until the client gives separate publication permission.

## Deployment and recovery

1. Run the Netlify build command, including `npm run test:database` with disposable data. The local runner simulates Auth, Storage and scheduling. It sends no email.
2. Record current booking and payment counts and verify a recoverable backup. Deploy the booking-emails worker with its existing internal authorization. Rehearse the single studio care SQL transaction with rollback. Apply `20261212010000_studio_care.sql` once to the matching existing schema. Never replay an unbaselined migration history on production.
3. Compare the original booking fields and payments, verify the daily job and privileges, then publish the website. Set only the public widget ID as `VITE_TURNSTILE_SITE_KEY` in the production build. Store the verification secret only with the matching Supabase Auth CAPTCHA provider.
4. Check the published customer login, registration, recovery and team login forms on the allowed hostname before enabling provider enforcement. When testing use a separate controlled account and mailbox. Avoid live customer records and transfers.
5. If reverting to a build without Turnstile, first disable the Supabase CAPTCHA requirement to prevent lockout. Retain the compatible email worker, data and payment rules. Prefer a forward database fix. For data recovery follow [the recovery guide](STUDIO_OPERATIONS_RECOVERY.md) in isolation before touching production.
