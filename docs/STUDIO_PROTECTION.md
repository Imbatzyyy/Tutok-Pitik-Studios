# Studio protection and availability

Keep registration, nameservers, hosting and email routing unchanged. The studio uses two separate Cloudflare Turnstile widgets on tutokpitikstudios.com. This release does not enable a DNS proxy.

## Studio workflow

- Start at [team sign-in](https://tutokpitikstudios.com/admin/login). Admins and super admins can open **Security and health** for 24 hours of activity, the latest home and team sign-in page checks, and certificate expiry. Use **Refresh checks** to read the latest report. Staff can manage their own sessions without viewing the security summary.
- Confirm every payment in the studio's GCash account. A valid upload never proves money was received. If the client already paid, ask them to keep the reference and report a transfer under their hold. Check Inquiries and existing bookings before requesting any further payment.
- Customers can choose an image or an unlocked single-page PDF of up to 15 MB. The browser prepares an image. The server decodes and re-encodes JPEGs and stores only private images of up to 4 MiB. If conversion fails, ask for a readable screenshot. Exact file reuse and previously verified GCash references with changed spaces, case or hyphens are checked. Modified images still require human review.

## Controls and alerts

The 15-minute request limits are 5 inquiries per IP and 4 per email, 30 hold checks per IP and 8 per customer, 40 receipt uploads per IP and 12 per customer. Existing per-hour booking and payment rules apply separately. Only a current customer session may acquire a hold. Verification must be redeemed within two minutes. A successful hold lasts 15 minutes.

The studio receives alerts through its existing notification and email queue. Security alerts are grouped by category and clock hour. Review team sign-in and recovery limits, repeated invalid receipts, form failures and large increases in blocked requests. An alert can reflect ordinary mistakes or a service outage. Verify context before taking account action. Aggregate event windows are retained for about 30 days. Short-lived verification and rate-limit identifiers use keyed hashes.

Netlify runs studio-site-health every 15 minutes with one retry on failure. It checks the public HTML on both pages and certificate validity. It does not log into an account, submit a form or move money. A warning is queued when fewer than 15 days of certificate validity remain. Supabase checks every 15 minutes for reports older than 45 minutes. Inspect Netlify function logs, HTTPS status and the studio email queue if reporting stops. Alerts depend on database and mail availability.

## Deployment and recovery

1. Configure production public widget IDs VITE_TURNSTILE_SITE_KEY for Auth and VITE_FORMS_TURNSTILE_SITE_KEY for reservation holds and inquiries. Store the forms verifier only in STUDIO_FORMS_TURNSTILE_SECRET in Netlify. Keep the Auth verifier in Supabase. Never copy credentials into this file, public variables, diagnostics or the repository.
2. Apply 20261212020000_studio_protection.sql once before publishing the site and functions. Verify that the public booking bundle uses the expected public widget and that the functions are present.
3. With no in-progress legacy holds, apply 20261212020100_studio_protection_enforce.sql once. Confirm the receipt bucket is private, direct creation is revoked, and the held-booking procedure remains available. Check the next website report.
4. Keep this build as the earliest compatible rollback for future deployments. If verification fails, keep protections enabled, correct the production widget or verifier configuration, and publish a compatible build. If uploading fails, preserve the hold reference and reconcile payments manually. Do not grant direct browser writes or make the receipt bucket public.
