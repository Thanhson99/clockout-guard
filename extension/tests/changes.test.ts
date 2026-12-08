import { expect, test } from 'vitest';
import { CalendarChanges } from '../src/providers/base/changes';
import type { Reading } from '../src/shared/protocol';

const checkIn = { day: '2015-11-19', punches: [{ inMinute: 497 }] };
const otherDay = { day: '2015-11-18', punches: [{ inMinute: 527 }] };

test('only changed dates get new observations', () => {
  const changes = new CalendarChanges();
  const first = { rows: [otherDay, checkIn] };
  expect(changes.pending(first)).toEqual(first);
  changes.acknowledge(first);
  const changed = { ...otherDay, punches: [{ inMinute: 527, outMinute: 1100 }] };
  expect(changes.pending({ rows: [changed, checkIn] })).toEqual({ rows: [changed] });
  expect(changes.pending({ rows: [checkIn] })).toBeUndefined();
  expect(changes.pending(first)).toBeUndefined();
});

test('retries an unacknowledged sample and reports recovery without re-observing punches', () => {
  const changes = new CalendarChanges();
  const reading = { rows: [checkIn] };
  const issue: Reading = { issue: 'unsupportedDOM' };
  expect(changes.pending(reading)).toEqual(reading);
  expect(changes.pending(reading)).toEqual(reading);
  changes.acknowledge(reading);
  changes.acknowledge(issue);
  expect(changes.pending(issue)).toBeUndefined();
  expect(changes.pending(reading)).toEqual({ rows: [] });
  changes.acknowledge({ rows: [] });
  expect(changes.pending(reading)).toBeUndefined();
});
