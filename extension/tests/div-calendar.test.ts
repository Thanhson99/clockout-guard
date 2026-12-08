import { readFileSync } from 'node:fs';
import { JSDOM } from 'jsdom';
import { describe, expect, test, vi } from 'vitest';
import { parseCalendar } from '../src/providers/base/adapter';
import { CalendarChanges } from '../src/providers/base/changes';
import { observe } from '../src/providers/base/observer';
import type { Reading } from '../src/shared/protocol';

const fixture = readFileSync(new URL('../../tests/Fixtures/base-calendar-div.html', import.meta.url), 'utf8');
const document = (html = fixture) => new JSDOM(html).window.document;
const completeDay = '2015-11-17';
const pendingDay = '2015-11-19';
const complete = { day: completeDay, punches: [{ inMinute: 515, outMinute: 1046 }] };
const pending = { day: pendingDay, punches: [{ inMinute: 497 }] };

function setCalendarDay(label: Element, date: Date, month: number) {
  const actual = date.getUTCMonth() + 1;
  label.textContent = `${date.getUTCDate()}/${actual}`;
  const cell = label.closest('.cdate')!;
  cell.classList.remove('-past-month', '-current-month', '-next-month');
  const adjacent = (actual - month + 12) % 12;
  cell.classList.add(adjacent === 0 ? '-current-month' : adjacent === 1 ? '-next-month' : '-past-month');
}

function rows(page: Document) {
  const reading = parseCalendar(page);
  if (!('rows' in reading)) throw new Error('Expected verified calendar rows');
  return reading.rows;
}

describe('Base DIV calendar', () => {
  test('reads only #summary calendar cells with a unique detached header', () => {
    const page = document(fixture);
    page.body.insertAdjacentHTML('afterbegin', '<div class="calendar"><div class="body"><div class="week"><div class="cdate"></div></div></div></div>');
    const calendar = page.querySelector('#summary > .calendar')!;
    const header = page.querySelector('div.main > div.time-frame > div > b')!;
    expect(calendar.closest('.main')).toBeNull();
    expect(calendar.parentElement?.contains(header)).toBe(false);
    expect(rows(page)).toContainEqual(complete);
    expect(rows(page)).toHaveLength(42);

    header.closest('.main')?.remove();
    expect(parseCalendar(page)).toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'month_header_missing' });
  });

  test('reads complete, open, empty and multi-punch cells from the observed layout', () => {
    const result = rows(document());
    expect(result).toHaveLength(42);
    expect(result).toEqual(expect.arrayContaining([
      complete, pending,
      { day: '2015-11-18', punches: [{ inMinute: 529 }] },
      { day: '2015-11-20', punches: [] },
      { day: '2015-11-22', punches: [{ inMinute: 485 }] },
      { day: '2015-11-23', punches: [{ inMinute: 480, outMinute: 720 }, { inMinute: 780, outMinute: 1020 }] },
      { day: '2015-11-24', punches: [{ inMinute: 630, outMinute: 1005 }] },
      { day: '2015-11-25', punches: [{ inMinute: 483 }] },
    ]));
    expect(result[5]).toEqual({ day: '2015-10-31', punches: [] });
    expect(result[36]).toEqual({ day: '2015-12-01', punches: [] });
  });

  test('resolves December to January from the displayed year and day/month labels', () => {
    const page = document();
    page.querySelector('.time-frame b')!.textContent = 'Tháng 12 năm 2015';
    expect(parseCalendar(page)).toEqual({ issue: 'invalidData', calendarDiagnostic: 'date_sequence_invalid' });
    const labels = [...page.querySelectorAll('div.date-label')];
    labels.forEach((label, index) => setCalendarDay(label, new Date(Date.UTC(2015, 10, 30 + index)), 12));
    const result = rows(page);
    expect(result[0].day).toBe('2015-11-30');
    expect(result[32].day).toBe('2016-01-01');
    labels[32].textContent = '01/12';
    expect(parseCalendar(page)).toEqual({ issue: 'invalidData', calendarDiagnostic: 'date_sequence_invalid' });
  });

  test.each([
    { month: 2, year: 2021, weeks: 4, offset: 0, first: '2021-02-01', last: '2021-02-28' },
    { month: 12, year: 2015, weeks: 5, offset: 1, first: '2015-11-30', last: '2016-01-03' },
  ])('reads a complete $weeks-row calendar without requiring 42 cells', ({ month, year, weeks, offset, first, last }) => {
    const page = document();
    page.querySelector('.time-frame b')!.textContent = `${month}/${year}`;
    [...page.querySelectorAll('.week')].slice(weeks).forEach(week => week.remove());
    [...page.querySelectorAll('.date-label')].forEach((label, index) =>
      setCalendarDay(label, new Date(Date.UTC(year, month - 1, 1 - offset + index)), month));
    const result = rows(page);
    expect(result).toHaveLength(weeks * 7);
    expect(result[0].day).toBe(first);
    expect(result.at(-1)?.day).toBe(last);
  });

  test('does not verify a five-row calendar when the displayed month extends into its sixth row', () => {
    const page = document();
    page.querySelector('.week:last-child')!.remove();
    expect(parseCalendar(page)).toEqual({ loading: true, calendarDiagnostic: 'displayed_month_incomplete' });
  });

  test('does not treat incomplete markup or a loading calendar as empty attendance', () => {
    const page = document();
    page.querySelector('.week')!.lastElementChild!.remove();
    expect(parseCalendar(page)).toEqual({ loading: true, calendarDiagnostic: 'week_grid_incomplete' });
    const full = document();
    full.querySelector('.calendar')!.setAttribute('aria-busy', 'true');
    expect(parseCalendar(full)).toEqual({ loading: true, calendarDiagnostic: 'calendar_busy' });
    const blank = document();
    blank.querySelector('.date-label')!.textContent = '';
    expect(parseCalendar(blank)).toEqual({ loading: true, calendarDiagnostic: 'day_label_missing' });
    const empty = document();
    empty.querySelectorAll('.checkin-info').forEach(branch => { branch.outerHTML = '<span class="none"></span>'; });
    expect(rows(empty).every(row => row.punches.length === 0)).toBe(true);
  });

  test('publishes a full month mixing dated empty cells, empty checkout, and missing checkout', () => {
    const page = document(fixture.replaceAll('<span class="none"></span>', ''));
    expect(rows(page)).toHaveLength(42);
    expect(rows(page)).toEqual(expect.arrayContaining([
      complete, pending,
      { day: '2015-11-18', punches: [{ inMinute: 529 }] },
      { day: '2015-11-20', punches: [] },
      { day: '2015-12-01', punches: [] },
    ]));
    expect(rows(page).filter(row => row.punches.length === 0)).toHaveLength(35);
  });

  test('only an explicit busy marker makes a verified date cell wait for punches', () => {
    const page = document();
    const group = page.querySelector('.checkin-info')!;
    group.setAttribute('aria-busy', 'true');
    expect(parseCalendar(page)).toEqual({
      loading: true,
      calendarDiagnostic: 'punch_data_loading',
      punchDiagnostic: { rule: 'cell_busy', cellIndex: 22, hasCheckinInfo: true,
        hasFrom: true, checkout: 'present', hasNone: false, hasLoadingMarker: true },
    });
    group.removeAttribute('aria-busy');
    expect(rows(page)).toContainEqual(complete);
  });

  test.each([
    { html: '<div class="checkin-info" hidden></div>', rule: 'checkin_block_hidden', hasCheckinInfo: true },
    { html: '<div class="checkin-info"></div>', rule: 'visible_entries_missing', hasCheckinInfo: true },
    { html: '<div class="from">unexpected</div>', rule: 'unexpected_empty_cell_markup', hasCheckinInfo: false },
  ])('rejects stable malformed markup with rule $rule and no loading marker', ({ html, rule, hasCheckinInfo }) => {
    const page = document(fixture.replace('<span class="none"></span>', html));
    expect(parseCalendar(page)).toEqual({
      issue: 'invalidData', calendarDiagnostic: 'punch_structure_invalid',
      punchDiagnostic: { rule, cellIndex: 0, hasCheckinInfo, hasFrom: !hasCheckinInfo,
        checkout: 'missing', hasNone: false, hasLoadingMarker: false },
    });
  });

  test('waits during an explicitly busy month transition and revalidates the replacement grid', () => {
    const page = document();
    const calendar = page.querySelector('.calendar')!;
    calendar.setAttribute('aria-busy', 'true');
    page.querySelector('.time-frame b')!.textContent = '12/2015';
    expect(parseCalendar(page)).toEqual({ loading: true, calendarDiagnostic: 'calendar_busy' });
    calendar.removeAttribute('aria-busy');
    expect(parseCalendar(page)).toEqual({ issue: 'invalidData', calendarDiagnostic: 'date_sequence_invalid' });
    [...page.querySelectorAll('.date-label')].forEach((label, index) =>
      setCalendarDay(label, new Date(Date.UTC(2015, 10, 30 + index)), 12));
    expect(rows(page)[0]?.day).toBe('2015-11-30');
  });

  test('uses the explicit empty-day marker even when the marker has no visible content', () => {
    const page = document(fixture.replaceAll('class="none"', 'class="none" hidden'));
    expect(rows(page)).toContainEqual({ day: '2015-11-20', punches: [] });
  });

  test('rejects duplicate dates, contradictory markers and ambiguous root or month selection', () => {
    const duplicate = document();
    const labels = duplicate.querySelectorAll('.date-label');
    labels[5].textContent = labels[4].textContent;
    expect(parseCalendar(duplicate)).toEqual({ issue: 'invalidData', calendarDiagnostic: 'date_sequence_invalid' });
    expect(parseCalendar(document(fixture.replace('>31/10</div>', '>30/10</div>')))).toEqual({ issue: 'invalidData', calendarDiagnostic: 'date_sequence_invalid' });
    const marker = document();
    marker.querySelector('.week > div')!.classList.add('-current-month');
    expect(parseCalendar(marker)).toEqual({ issue: 'invalidData', calendarDiagnostic: 'month_marker_conflict' });
    expect(parseCalendar(document(fixture + fixture))).toEqual({ issue: 'invalidData', calendarDiagnostic: 'calendar_ambiguous' });
    const ambiguousHeader = document(fixture.replace('<b>11/2015</b>', '<b>11/2015</b><b>12/2015</b>'));
    expect(parseCalendar(ambiguousHeader)).toEqual({ issue: 'invalidData', calendarDiagnostic: 'month_header_ambiguous' });
    expect(parseCalendar(document(fixture.replace('<b>11/2015</b>', '<b>13/2015</b>'))))
      .toEqual({ issue: 'invalidData', calendarDiagnostic: 'month_header_invalid' });
    expect(parseCalendar(document(fixture.replace('class="time-frame"', 'class="unrelated"'))))
      .toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'month_header_missing' });
    expect(parseCalendar(document('<div class="calendar"><div class="body"><div class="week"></div></div></div>')))
      .toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
    expect(parseCalendar(document(fixture.replace('>31/10</div>', '>31</div>'))))
      .toEqual({ issue: 'invalidData', calendarDiagnostic: 'day_label_invalid' });
    expect(parseCalendar(document(fixture.replace('class="cdate -sat -past-month"', 'class="cdate -sat -next-month"'))))
      .toEqual({ issue: 'invalidData', calendarDiagnostic: 'month_marker_conflict' });
  });

  test('rejects invalid or conflicting punches and does not borrow a time from another cell', () => {
    expect(parseCalendar(document(fixture.replace('08:35', '26:51')))).toEqual({ issue: 'invalidData', calendarDiagnostic: 'punch_time_invalid' });
    expect(parseCalendar(document(fixture.replace('13:00', '11:59')))).toEqual({ issue: 'invalidData', calendarDiagnostic: 'attendance_record_invalid' });
    expect(parseCalendar(document(fixture.replace('<em>Vào</em>: 08:49', '<em>Vào</em>: '))))
      .toEqual({ issue: 'invalidData', calendarDiagnostic: 'punch_time_invalid' });
    expect(parseCalendar(document(fixture.replace('17:26', '17:26 (+1)'))))
      .toEqual({ issue: 'invalidData', calendarDiagnostic: 'punch_time_invalid' });
    expect(parseCalendar(document(fixture.replace('class="from"', 'class="detail"'))))
      .toEqual({ issue: 'invalidData', calendarDiagnostic: 'punch_structure_invalid' });
  });

  test('unchanged re-render sends no evidence and a new checkout sends only that date', async () => {
    vi.useFakeTimers();
    const page = document();
    const changes = new CalendarChanges();
    changes.acknowledge({ rows: rows(page) });
    let update: Reading | undefined;
    let count = 0;
    const stop = observe(page, () => {
      count++;
      update = changes.pending({ rows: rows(page) });
    });
    try {
      const original = page.querySelector('.calendar')!;
      original.replaceWith(original.cloneNode(true));
      await Promise.resolve();
      await vi.advanceTimersByTimeAsync(700);
      expect(count).toBe(1);
      expect(update).toBeUndefined();
      const label = [...page.querySelectorAll('.date-label')].find(node => node.textContent === '19/11')!;
      const entry = label.parentElement!.querySelector('.ccell > .inner')!;
      entry.insertAdjacentHTML('beforeend', '<div class="to"><em>Ra</em>: 17:53</div>');
      await Promise.resolve();
      await vi.advanceTimersByTimeAsync(700);
      expect(count).toBe(2);
      expect(update).toEqual({ rows: [{ day: pendingDay, punches: [{ inMinute: 497, outMinute: 1073 }] }] });
    } finally {
      stop();
      vi.useRealTimers();
    }
  });
});
