import { useState } from 'react';
import { formatDayShort, formatTimeRange, rpc, useResource } from '../../../lib/studio';
import { type Row, type OpenBooking, ErrorBox } from './ui';

export default function DailyWork({
  revision,
  open,
  inbox,
}: {
  revision: number;
  open: OpenBooking;
  inbox: () => void;
}) {
  const { data, error, refresh } = useResource<Row>(() => rpc('studio_daily_work'), [revision]);
  const [filter, setFilter] = useState('');
  const [limit, setLimit] = useState(6);
  if (error)
    return (
      <section className="ops-panel">
        <ErrorBox error="Daily review could not load. Existing bookings remain available." />
        <button type="button" className="btn btn-secondary btn-sm" onClick={() => void refresh()}>
          Try again
        </button>
      </section>
    );
  if (!data) return null;
  const items: Row[] = data.items || [];
  const labels = Array.from(new Set<string>(items.flatMap((x) => x.reasons)));
  const rows = items.filter((x) => !filter || x.reasons.includes(filter));
  return (
    <section className="ops-panel care-work" aria-labelledby="daily-care">
      <div className="ops-entry-head">
        <h2 id="daily-care">Daily review</h2>
        <select
          aria-label="Choose review type"
          value={filter}
          onChange={(e) => {
            setFilter(e.target.value);
            setLimit(6);
          }}
        >
          <option value="">
            All open tasks ({items.length} {items.length === 1 ? 'booking' : 'bookings'})
          </option>
          {labels.map((x) => (
            <option key={x}>{x}</option>
          ))}
          {filter && !labels.includes(filter) && <option>{filter}</option>}
        </select>
      </div>
      {!!(data.cases || data.waiting) && (
        <button type="button" className="care-urgent" onClick={inbox}>
          Review inquiries · {data.cases} open payment concerns · {data.waiting} waiting list requests →
        </button>
      )}
      <p className="ops-muted">
        Check older entries against actual payments and delivery records. Opening a booking marks it as seen. Its
        outstanding tasks stay here.
      </p>
      {rows.slice(0, limit).map((b) => (
        <button type="button" key={b.id} className="care-task" onClick={() => open(b.id)}>
          <span>
            <strong>{b.full_name}</strong>
            <small>
              {formatDayShort(b.booking_date)} · {formatTimeRange(b.start_time, b.end_time)} · {b.service}
            </small>
          </span>
          <span className="care-tags">
            {b.reasons.map((x: string) => (
              <span key={x}>{x}</span>
            ))}
          </span>
        </button>
      ))}
      {!rows.length && <p>No open tasks in this view.</p>}
      {rows.length > limit && (
        <button type="button" className="btn btn-secondary btn-sm" onClick={() => setLimit((n) => n + 12)}>
          Show more ({rows.length - limit})
        </button>
      )}
    </section>
  );
}
