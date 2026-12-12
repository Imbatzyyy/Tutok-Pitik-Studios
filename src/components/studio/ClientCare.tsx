import { useEffect, useState } from 'react';
import { rpc, formatDay, useResource, formatStamp } from '../../lib/studio';
import type { Row } from '../admin/operations/ui';
import { findService } from '../../content/site';
import { formatPeso } from '../../lib/format';

export function Interest({ service, booking, date }: { service: string; booking?: string; date?: string | null }) {
  const [day, setDay] = useState(date || '');
  const [notes, setNotes] = useState('');
  const [status, setStatus] = useState('');
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(false);
  useEffect(() => {
    setDay(date || '');
    setNotes('');
    setStatus('');
    setDone(false);
  }, [service, date, booking]);
  async function send() {
    if (busy || done) return;
    setBusy(true);
    try {
      await rpc('studio_interest', {
        p_kind: booking ? 'feedback' : 'waitlist',
        p_service: service,
        p_day: booking ? null : day,
        p_text: notes.trim(),
        p_booking: booking || null,
      });
      setDone(true);
      setStatus(
        booking
          ? 'Thanks. Your feedback is private to the studio.'
          : 'Added to the waiting list. We’ll email you when a reservation changes on that date.',
      );
    } catch (e) {
      setStatus(e instanceof Error ? e.message : 'Unable to save. Please try again.');
    } finally {
      setBusy(false);
    }
  }
  return (
    <details className="care-interest">
      <summary>{booking ? 'Share private feedback' : 'Need another date? Join the waiting list'}</summary>
      {!done && (
        <>
          {!booking && (
            <>
              <p>We’ll email you if a booking changes. Joining is free and does not reserve a time.</p>
              <label>
                Preferred date
                <input type="date" value={day} onChange={(e) => setDay(e.target.value)} />
              </label>
            </>
          )}
          <label>
            {booking ? 'What went well? What can we improve?' : 'Preferred hours or special requests (optional)'}
            <textarea maxLength={1000} value={notes} onChange={(e) => setNotes(e.target.value)} />
          </label>
          <button
            type="button"
            className="btn btn-secondary btn-sm"
            disabled={busy || (booking ? notes.trim().length < 5 : !day)}
            onClick={() => void send()}
          >
            {busy ? 'Saving…' : booking ? 'Send feedback' : 'Join waiting list'}
          </button>
        </>
      )}
      <p role="status">{status}</p>
    </details>
  );
}

export function ClientCases({ revision }: { revision: number }) {
  const [issue, setIssue] = useState('');
  const { data, error, refresh } = useResource<Row[]>(() => rpc('studio_my_cases'), [revision]);
  if (error)
    return (
      <p role="alert">
        Couldn’t check your payment concerns.{' '}
        <button className="btn-link" onClick={() => void refresh()}>
          Retry
        </button>
      </p>
    );
  const list = data?.filter((c) => c.purpose !== 'feedback');
  if (!list?.length) return null;
  return (
    <section className="ops-panel care-cases">
      <h3>Payment concerns and waiting list</h3>
      {issue && <p role="alert">{issue}</p>}
      {list.map((c) => (
        <article key={c.id} className="ops-entry">
          <strong>
            {c.purpose === 'payment' ? 'Payment review' : 'Waiting list'} · {String(c.id).slice(0, 8).toUpperCase()}
          </strong>
          <p>
            {c.service} · {formatDay(c.preferred_date)} ·{' '}
            {c.inquiry_state === 'working' ? 'Under review' : c.inquiry_state === 'new' ? 'Received' : c.inquiry_state}
          </p>
          {c.purpose === 'payment' && (
            <p>
              {c.resolved_at
                ? c.resolution
                : 'We have your report. Please do not pay again while the studio reviews it.'}
            </p>
          )}
          <small>Submitted {formatStamp(c.created_at)}</small>
          {c.purpose === 'waitlist' && !['booked', 'closed'].includes(c.inquiry_state) && (
            <button
              type="button"
              className="btn btn-ghost btn-sm"
              onClick={async () => {
                if (!window.confirm('Leave the waiting list for this date?')) return;
                try {
                  await rpc('studio_leave_waitlist', { p_id: c.id });
                  setIssue('');
                  await refresh();
                } catch {
                  setIssue('Could not remove the request. Please retry.');
                }
              }}
            >
              Leave waiting list
            </button>
          )}
        </article>
      ))}
    </section>
  );
}

export function Journey({
  b,
  files,
  open,
  review,
  busy,
}: {
  b: Row;
  files: Row[];
  open: (f: Row) => void;
  review: (a: boolean) => void;
  busy: boolean;
}) {
  const accepted = ['confirmed', 'completed'].includes(b.status);
  const completed = b.status === 'completed';
  const service = findService(b.service);
  const ready = ['ready', 'delivered'].includes(b.gallery_status);
  const stages: [string, boolean][] = [
    ['Requested', true],
    ['Deposit verified', b.paid_amount - b.refunded_amount >= (b.price * b.duration) / 2],
    ['Confirmed', accepted],
    ['Photographer assigned', !!b.assigned_to],
    ['Shoot complete', completed],
    ['Editing started', completed && b.gallery_status !== 'not_started'],
    ['Gallery ready', ready],
    ['Delivered', b.gallery_status === 'delivered'],
  ];
  const gallery = files.filter((f) => f.kind === 'gallery');
  const url = '/?service=' + encodeURIComponent(service?.id || '') + '&hours=' + b.duration + '#contact';
  return (
    <section className="ops-panel care-journey">
      {b.status !== 'cancelled' && (
        <>
          <h3>Your session timeline</h3>
          <ol className="care-steps">
            {stages.map(([label, done]) => (
              <li key={label} className={done ? 'done' : ''}>
                <span aria-hidden="true">{done ? '✓' : '○'}</span>
                <span className="sr-only">{done ? 'Done' : 'Pending'}</span> {label}
              </li>
            ))}
          </ol>
          {b.delivery_due && !ready && <p>Gallery target · {formatDay(b.delivery_due)}</p>}
          {b.travel_decision === 'requested' && (
            <div className="notice">
              <div>
                <strong>Travel quote · {formatPeso(Number(b.transportation_fee))}</strong>
                <p>
                  Included in the displayed total. Approve this fee or ask the studio to review it before the session.
                </p>
                <button type="button" className="btn btn-primary btn-sm" disabled={busy} onClick={() => review(true)}>
                  Approve fee
                </button>{' '}
                <button
                  type="button"
                  className="btn btn-secondary btn-sm"
                  disabled={busy}
                  onClick={() => review(false)}
                >
                  Decline fee
                </button>
              </div>
            </div>
          )}
          {b.travel_decision && b.travel_decision !== 'requested' && <p>Travel quote · {b.travel_decision}</p>}
          {!completed && (
            <details className="care-interest">
              <summary>Prepare for your shoot</summary>
              <p>
                Confirm the exact venue and arrival instructions. In Preparation, add your preferred style, important
                people, programme and must-have shots. Pack outfits and any props, and check the remaining balance
                before shoot day.
              </p>
            </details>
          )}
          {gallery.length > 0 && (
            <>
              <h3>Private gallery</h3>
              <div className="care-gallery">
                {gallery.map((f) => (
                  <button key={f.id} type="button" className="btn btn-secondary btn-sm" onClick={() => open(f)}>
                    View · {f.name}
                  </button>
                ))}
              </div>
            </>
          )}
          {completed && <Interest service={b.service} booking={b.id} />}
        </>
      )}
      {service && (
        <div className="care-actions">
          <a href={url} className="btn btn-secondary btn-sm">
            Book this service again
          </a>{' '}
          <a
            className="btn btn-ghost btn-sm"
            href={
              'mailto:?subject=Tutok%20Pitik%20Studios&body=' +
              encodeURIComponent('Explore this photography package at ' + location.origin + url)
            }
          >
            Recommend this service
          </a>
        </div>
      )}
    </section>
  );
}
