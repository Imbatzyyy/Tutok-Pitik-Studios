import { useEffect, useState } from 'react';
import { Activity, Download, FlaskConical, Mail, RefreshCw, Send } from 'lucide-react';
import { sampleBooking, testTemplates, type TestKind } from '../../../../supabase/functions/booking-emails/samples';
import { emailContent } from '../../../../supabase/functions/booking-emails/templates';
import { bookingActions, normalizeBooking, paymentLabel, statusLabel } from '../../../lib/bookings';
import { askConfirm } from '../../../lib/confirm';
import { formatStamp, label, money, rpc, useResource, type LiveState } from '../../../lib/studio';
import { ErrorBox, Loading, PageHead, StatusBadge } from './ui';

interface Health {
  at: string;
  hours: number;
  excluded: number;
  references: string[];
  receipts_private: boolean;
  owner_job: boolean;
  worker: boolean;
  checks: Record<string, { state: string; at: string }>;
  queued: number;
  issues: number;
  tests: { template: TestKind; created_at: string; state: string; delivery_state: string }[];
}

const services: [string, string, number][] = [
  ['website-https', 'Website & admin sign-in', 45],
  ['owner-reminders', 'Unopened booking checks', 45],
  ['reminders', 'Appointment reminders', 90],
  ['backup', 'Encrypted backup', 36 * 60],
  ['email-webhook', 'Last email delivery event', 0],
];
const stages: [TestKind, string][] = [
  ['customer_requested', 'Request submitted'],
  ['payment_rejected', 'Proof rejected'],
  ['booking_cancelled', 'Cancellation approved'],
  ['customer_confirmed', 'Separate example · verified deposit'],
];

function Indicator({ title, value, ok }: { title: string; value: string; ok: boolean }) {
  return (
    <div className="ops-entry-head">
      <span>{title}</span>
      <StatusBadge tone={ok ? 'success' : 'warning'}>{value}</StatusBadge>
    </div>
  );
}

export default function TestingView({ revision, live }: { revision: number; live: LiveState }) {
  const { data, error, refresh, loading } = useResource<Health>(() => rpc('studio_test_health'), [revision]);
  const [kind, setKind] = useState<TestKind>('customer_requested');
  const [stage, setStage] = useState(0);
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState('');
  const [failure, setFailure] = useState('');
  const pending = data?.tests.some(
    (job) =>
      ['pending', 'sending'].includes(job.state) ||
      (job.state === 'sent' &&
        ['queued', 'sent'].includes(job.delivery_state) &&
        Date.now() - Date.parse(job.created_at) < 300000),
  );
  useEffect(() => {
    const timer = window.setInterval(
      () => {
        if (!document.hidden) void refresh();
      },
      pending ? 15000 : 60000,
    );
    return () => window.clearInterval(timer);
  }, [pending, refresh]);

  if (!data || error)
    return (
      <section className="ops-panel">
        {loading ? (
          <Loading>Checking studio services…</Loading>
        ) : (
          <>
            <ErrorBox error={error || 'Health check unavailable'} />
            <button className="btn btn-secondary" onClick={() => void refresh()}>
              Try again
            </button>
          </>
        )}
      </section>
    );

  const sample = normalizeBooking(sampleBooking(stages[stage][0]));
  const actions = bookingActions(sample.raw);
  const preview = emailContent({ kind: 'studio_test', payload: { template: kind, hours: data.hours } });
  const send = async () => {
    if (
      busy ||
      !(await askConfirm({
        title: 'Send a test email?',
        message:
          'Send “' +
          testTemplates[kind] +
          '” to tutokpitikstudios@gmail.com using sample details. This uses one email from the studio allowance.',
        confirmLabel: 'Send test email',
      }))
    )
      return;
    setBusy(true);
    setFailure('');
    setFeedback('');
    try {
      await rpc('studio_queue_test', { p_template: kind });
      setFeedback('Queued for the next mail run. Check the delivery history below in about a minute.');
      await refresh();
    } catch (e) {
      setFailure(e instanceof Error ? e.message : 'Check delivery history before retrying.');
    } finally {
      setBusy(false);
    }
  };
  const pdf = async () => {
    setBusy(true);
    setFailure('');
    try {
      const { buildBookingReceipt } = await import('../../../lib/pdf');
      (await buildBookingReceipt(sample, true)).save('TPS-SAMPLE-' + sample.status + '.pdf');
    } catch {
      setFailure('Could not prepare the sample document. Please retry.');
    } finally {
      setBusy(false);
    }
  };
  return (
    <div className="studio-testing">
      <PageHead
        eyebrow="Super admin"
        title="System health & testing"
        description={'Last checked ' + formatStamp(data.at) + ' · Philippine time'}
        actions={
          <button className="btn btn-secondary btn-sm" onClick={() => void refresh()}>
            <RefreshCw size={15} /> Refresh checks
          </button>
        }
      />
      <div className="ops-grid">
        <section className="ops-panel">
          <h2>
            <Activity size={18} /> Live services
          </h2>
          <Indicator
            title="Database"
            ok={live !== 'Preview'}
            value={live === 'Preview' ? 'Local sample' : 'Connected'}
          />
          <Indicator title="Real-time updates" ok={live === 'Live'} value={live} />
          <Indicator
            title="Receipt storage"
            ok={data.receipts_private}
            value={data.receipts_private ? 'Private' : 'Check storage'}
          />
          <Indicator title="Email schedule" ok={data.worker} value={data.worker ? 'Enabled' : 'Check schedule'} />
          <Indicator
            title="Owner reminder schedule"
            ok={data.owner_job}
            value={data.owner_job ? 'After ' + data.hours + ' hours' : 'Check schedule'}
          />
          <p className="ops-muted">
            {data.queued} emails waiting · {data.issues} delivery issues in the past 24 hours
          </p>
        </section>
        <section className="ops-panel">
          <h2>Background checks</h2>
          {services.map(([key, title, limit]) => {
            const check = data.checks[key];
            const stale = check && limit > 0 && Date.parse(data.at) - Date.parse(check.at) > limit * 60000;
            const state = !check ? 'No report' : stale ? 'Overdue' : label(check.state);
            return (
              <div key={key}>
                <Indicator title={title} value={state} ok={!stale && check?.state === 'healthy'} />
                {check && <small>{formatStamp(check.at)}</small>}
              </div>
            );
          })}
        </section>
      </div>
      <section className="ops-panel">
        <h2>
          <FlaskConical size={18} /> Booking simulator
        </h2>
        <p className="ops-muted">
          Try a sample portrait session. No time is reserved, no payments or bookings are saved, and no emails are
          sent here.
        </p>
        <div className="ops-entry-actions">
          {stages.map(([key, text], i) => (
            <button
              key={key}
              aria-pressed={stage === i}
              className={'btn btn-sm ' + (stage === i ? 'btn-primary' : 'btn-secondary')}
              onClick={() => {
                setStage(i);
                setKind(key);
                setFeedback('');
                setFailure('');
              }}
            >
              {text}
            </button>
          ))}
        </div>
        <div className="test-summary" aria-live="polite">
          <div>
            <small>Sample booking</small>
            <strong>{statusLabel(sample.status)}</strong>
          </div>
          <div>
            <small>Proof status</small>
            <strong>{paymentLabel(sample.paymentStatus)}</strong>
          </div>
          <div>
            <small>Verified in sample</small>
            <strong>{money(sample.raw.paid_amount)}</strong>
          </div>
          <div>
            <small>Schedule</small>
            <strong>{sample.status === 'cancelled' ? 'Released' : 'Sample only'}</strong>
          </div>
          <button className="btn btn-secondary btn-sm" disabled={busy} onClick={() => void pdf()}>
            <Download size={15} /> Sample PDF
          </button>
        </div>
        <p aria-live="polite">
          Available to the sample customer ·{' '}
          {[
            ...(actions.scheduled ? ['Add to calendar'] : []),
            ...actions.available.map(label),
            'View history',
            'Contact studio',
          ].join(' · ')}
        </p>
        <p className="ops-muted">
          Simulations stay out of business reports. Archived walkthroughs excluded from reports · {data.excluded}{' '}
          {data.references?.join(', ')}
        </p>
      </section>
      <ErrorBox error={failure} />
      <div className="ops-grid">
        <section className="ops-panel">
          <h2>
            <Mail size={18} /> Email preview
          </h2>
          <label className="field">
            Template
            <select
              value={kind}
              disabled={busy}
              onChange={(e) => {
                setKind(e.target.value as TestKind);
                setFeedback('');
                setFailure('');
              }}
            >
              {Object.entries(testTemplates).map(([key, name]) => (
                <option key={key} value={key}>
                  {name}
                </option>
              ))}
            </select>
          </label>
          <p className="ops-muted">
            Only tutokpitikstudios@gmail.com receives tests. Allow one minute between sends, up to eight per hour.
          </p>
          <button disabled={busy} className="btn btn-primary btn-sm" onClick={() => void send()}>
            <Send size={15} /> Send test email
          </button>
          <div role="status">{feedback}</div>
          <strong>{preview.subject}</strong>
          <iframe sandbox="" title="Sample email preview" srcDoc={preview.html} />
        </section>
        <section className="ops-panel">
          <h2>Test delivery history</h2>
          <p className="ops-muted">
            The last eight tests appear here. Delivered means the receiving mail service accepted the message. Check
            Gmail for inbox placement.
          </p>
          {!data.tests.length && <p>No tests sent yet.</p>}
          {data.tests.map((job) => {
            const status =
              job.state === 'sent' ? (job.delivery_state === 'queued' ? 'sent' : job.delivery_state) : job.state;
            return (
              <article className="ops-entry" key={job.created_at}>
                <div className="ops-entry-head">
                  <strong>{testTemplates[job.template]}</strong>
                  <StatusBadge
                    tone={
                      status === 'delivered'
                        ? 'success'
                        : ['pending', 'sending', 'sent'].includes(status)
                          ? 'neutral'
                          : 'warning'
                    }
                  >
                    {label(status)}
                  </StatusBadge>
                </div>
                <small>{formatStamp(job.created_at)}</small>
              </article>
            );
          })}
        </section>
      </div>
    </div>
  );
}
