# System health and testing

Open [System health & testing](https://tutokpitikstudios.com/admin/testing) with a verified super admin session. The existing Security & health page remains available according to each team member's role.

## Checking the site

- Refresh checks reads the database and the most recent background reports. Real-time updates show the status of this browser's private subscription. A missing or overdue report needs investigation. The email webhook timestamp reflects the last delivery event and may be old during quiet periods.
- Select a booking example to see how its status, available customer actions, verified amount, email preview and sample PDF change. The verified deposit is a separate illustrative branch. The simulator never holds a date, submits a receipt, credits funds or inserts a booking.
- Choose one of seven email templates. The preview uses the same renderer as the server. Sending a test requires confirmation and uses the normal delivery queue and provider allowance. The only destination is tutokpitikstudios@gmail.com. Each subject starts with [TEST]. The database accepts one per minute and up to eight per rolling hour across the team. Tests have no customer or booking ID. A test reminder or alert previews the email without manufacturing a real incident or waiting two hours.
- Check the last eight deliveries. Sent means the provider accepted the job. Delivered records a provider delivery event. Confirm inbox placement in Gmail. Check the previous outcome before retrying.
- The separate registry identifies the one archived, cancelled, unpaid walkthrough by its exact identifier. Financial summaries, booking CSV and decision timing exclude that record while it remains eligible. A restored or paid record counts again. Archived history and the original payment ledger stay intact.

## Release and recovery

Use the full build command in netlify.toml. The isolated database test exercises the real request, payment, approval and email triggers. The template tests have no network access. Deploy the compatible booking-emails worker before the single transaction in 20261213010000_studio_testing_and_closure.sql. Keep its existing worker token and sign-in checks. Publish the website last. Compare the original bookings, requests, payments and pending holds on both sides of deployment.

If the site needs to roll back, restore the previous compatible Netlify deploy. Keep the updated mail worker while test jobs exist. Avoid replaying pending jobs or rebuilding booking history. The database continues to support clients with the earlier free-text review form.
