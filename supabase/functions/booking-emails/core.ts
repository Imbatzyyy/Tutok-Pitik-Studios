import { STUDIO_EMAIL } from "../_shared/email.ts";
import { emailContent } from "./templates.ts";
export { STUDIO_EMAIL, emailContent };
export function safeFailure(status: number) {
  return status === 429 || status >= 500
    ? "Email provider temporarily unavailable"
    : "Email provider rejected delivery; check sender and recipient";
}
export async function sendJob(
  job: any,
  config: { key: string; from: string },
  fetcher: typeof fetch = fetch,
) {
  const content = emailContent(job);
  const response = await fetcher("https://api.resend.com/emails", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${config.key}`,
      "Content-Type": "application/json",
      "Idempotency-Key": `tps-booking/${job.id}`,
    },
    body: JSON.stringify({
      from: config.from,
      to: [["studio_requested","owner_booking_unseen","studio_test"].includes(job.kind) || job.payload.studio===true ? STUDIO_EMAIL : job.recipient],
      reply_to: STUDIO_EMAIL,
      ...content,
    }),
    signal: AbortSignal.timeout(15000),
  });
  if (!response.ok) return { ok: false, error: safeFailure(response.status) };
  const body = await response.json();
  return typeof body.id === "string"
    ? { ok: true, id: body.id }
    : { ok: false, error: "Email provider returned no delivery identifier" };
}
export async function drain(
  db: any,
  config: { key: string; from: string },
  bookingId: string | null,
  fetcher: typeof fetch = fetch,
) {
  const { data: jobs, error } = await db.rpc("claim_booking_emails", {
    p_booking: bookingId,
    p_limit: 10,
  });
  if (error) throw new Error("Email queue unavailable");
  let sent = 0,
    failed = 0, skipped = 0;
  for (const job of jobs || []) {
    let result: any;
    try {
      if (job.kind === 'owner_booking_unseen') {
        const checked = await db.rpc('studio_prepare_owner_reminder', { p_job: job.id });
        if (checked.error) throw new Error('Could not recheck booking attention');
        if (checked.data !== true) { skipped++; continue; }
      }
      result = await sendJob(job, config, fetcher);
    } catch {
      result = { ok: false, error: "Email delivery temporarily unavailable" };
    }
    const patch = result.ok
      ? {
          state: "sent",
          provider_id: result.id,
          sent_at: new Date().toISOString(),
          last_error: null,
        }
      : {
          state: "failed",
          last_error: result.error,
          next_attempt_at: new Date(
            Date.now() + Math.min(3600, 30 * 2 ** job.attempts) * 1000,
          ).toISOString(),
        };
    const saved = await db
      .from("booking_email_outbox")
      .update(patch)
      .eq("id", job.id)
      .eq("state", "sending");
    if (saved.error) throw new Error("Could not record delivery result");
    if (result.ok) sent++;
    else failed++;
  }
  return { sent, failed, skipped };
}
