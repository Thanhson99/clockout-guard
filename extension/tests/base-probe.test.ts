import { readFileSync } from 'node:fs';
import { JSDOM } from 'jsdom';
import { expect, test } from 'vitest';
import { inspectBase } from '../tools/base-probe';

test('DOM probe emits only bounded structure on the exact Base route', () => {
  const html = `<table><tr><td data-date="2015-11-19">
    <time datetime="2015-11-19">19</time><span title="synthetic-private">VÀO 08:15</span><span>RA —</span>
    </td></tr></table>`;
  const base = new JSDOM(html, { url: 'https://checkin.base.vn/me?synthetic=private' }).window.document;
  const result = inspectBase(base);
  if (result.result === 'wrongPage') throw new Error('Expected the Base probe to run');
  expect(result).toMatchObject({
    result: 'parsed', parsedDayCount: 1, calendarCells: 1, hasDateTime: true, hasAriaLabel: false,
  });
  expect(result.labelPaths?.in[0].slice(0, 2)).toMatchObject([
    { tag: 'span', attributes: ['title'], siblingCount: 2, siblingIndex: 1 },
    { tag: 'td', attributes: ['data-date'], children: 3 },
  ]);
  expect(JSON.stringify(result)).not.toMatch(/2015|08:15|private/);
  const unrelated = new JSDOM(html, { url: 'https://example.test/me' }).window.document;
  expect(inspectBase(unrelated)).toEqual({ result: 'wrongPage' });
});

test('a div-calendar probe reports candidates, weekday order and punch branches without copying values', () => {
  const fixture = readFileSync(new URL('../../tests/Fixtures/base-calendar-div-shape.html', import.meta.url), 'utf8');
  const html = fixture.replace('class="day-cell"', 'class="day-cell employee-alice secret-123"');
  const page = new JSDOM(html, { url: 'https://checkin.base.vn/me' }).window.document;
  const result = inspectBase(page);
  if (result.result === 'wrongPage') throw new Error('Expected the Base probe to run');
  expect(result).toMatchObject({ result: 'unsupportedDOM', calendarCells: 0 });
  expect(result.weekRowCandidates?.[0]).toMatchObject({ datedChildren: 7, path: [{ classes: ['week-row'] }, {}, {}] });
  expect(result.calendarCandidates?.some(candidate => candidate.weekdayOrder?.join() === '1,2,3,4,5,6,0')).toBe(true);
  expect(result.monthYearCandidates).toEqual(expect.arrayContaining([
    expect.objectContaining({ kinds: ['month'], formats: ['viMonth'] }),
    expect.objectContaining({ kinds: ['year'], formats: ['year'] }),
  ]));
  expect(result.dayCellCandidates).toEqual(expect.arrayContaining([expect.objectContaining({
    separatePunchElements: true,
    branches: expect.arrayContaining([expect.objectContaining({ index: 0, kinds: ['dayNumber'] })]),
  })]));
  expect(JSON.stringify(result)).not.toMatch(/08:35|17:26|Tháng 11|2015|employee-alice|secret-123/);
});

test('the observed DIV report sends masked label and header formats', () => {
  const fixture = readFileSync(new URL('../../tests/Fixtures/base-calendar-div.html', import.meta.url), 'utf8');
  const page = new JSDOM(fixture, { url: 'https://checkin.base.vn/me' }).window.document;
  const result = inspectBase(page);
  if (result.result === 'wrongPage') throw new Error('Expected the Base probe to run');
  expect(result).toMatchObject({ result: 'parsed', parsedDayCount: 42, parsedAttendanceDayCount: 7, calendarCells: 0 });
  const report = result.observedDivCalendars[0];
  expect(report).toMatchObject({
    headers: [{ format: 'monthSlashYear', shape: 'DD/DDDD', insideCalendar: false, siblingOfCalendar: false }],
    dateSamples: expect.arrayContaining([expect.objectContaining({ format: 'partialDate', shape: 'DD/DD' })]),
    weekSizes: [7, 7, 7, 7, 7, 7], markedCells: 30,
    punchSamples: expect.arrayContaining([expect.objectContaining({ label: 'in', nextElement: null })]),
  });
  expect(JSON.stringify(report)).not.toMatch(/2015|08:35|17:26/);
  page.querySelector('.time-frame')!.remove();
  expect(inspectBase(page)).toMatchObject({ result: 'unsupportedDOM', calendarDiagnostic: 'month_header_missing' });
});
