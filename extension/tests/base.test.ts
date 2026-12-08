import { readFileSync } from 'node:fs';
import { JSDOM } from 'jsdom';
import { describe, expect, it, vi } from 'vitest';
import { parseCalendar } from '../src/providers/base/adapter';
import { observe } from '../src/providers/base/observer';
import { allowedPage, allowedSender, validateSnapshot } from '../src/shared/protocol';

const fixture = readFileSync(new URL('../../tests/Fixtures/base-calendar.html', import.meta.url), 'utf8');
const divShape = readFileSync(new URL('../../tests/Fixtures/base-calendar-div-shape.html', import.meta.url), 'utf8');
const document = (html: string) => new JSDOM(html).window.document;
const cell = (text: string) => '<table><tr><td aria-label="19/11/2015">' + text + '</td></tr></table>';

describe('Base calendar', () => {
  it('keeps punches and dates associated with their own cells across months', () => {
    expect(parseCalendar(document(fixture))).toEqual({ rows: [
      { day: '2015-10-31', punches: [] },
      { day: '2015-11-17', punches: [{ inMinute: 515, outMinute: 1046 }] },
      { day: '2015-11-18', punches: [{ inMinute: 529 }] },
      { day: '2015-11-19', punches: [{ inMinute: 497 }] },
      { day: '2015-12-01', punches: [] },
    ] });
  });

  it('keeps multiple punches and reads an explicit empty checkout label', () => {
    expect(parseCalendar(document(cell('VÀO 08:17 RA 12:00 VÀO 13:00 RA')))).toEqual({ rows: [
      { day: '2015-11-19', punches: [{ inMinute: 497, outMinute: 720 }, { inMinute: 780 }] },
    ] });
  });

  it('keeps a dated check-in when the checkout element is missing', () => {
    expect(parseCalendar(document(cell('<b>VÀO</b><span>08:49</span>').replace('19/11/2015', '18/11/2015')))).toEqual({ rows: [
      { day: '2015-11-18', punches: [{ inMinute: 529 }] },
    ] });
    for (const incomplete of ['RA —', 'VÀO —', 'VÀO 08:49 RA 17:26 RA —']) {
      expect(parseCalendar(document(cell(incomplete)))).toEqual({ issue: 'invalidData' });
    }
  });

  it('recognizes an explicitly empty dated attendance cell without inventing punches', () => {
    expect(parseCalendar(document(cell('VÀO — RA —'))))
      .toEqual({ rows: [{ day: '2015-11-19', punches: [] }] });
  });

  it('keeps a semantically busy calendar separate from empty or unsupported DOM', () => {
    expect(parseCalendar(document(cell('VÀO — RA —').replace('<table>', '<table aria-busy="true">'))))
      .toEqual({ loading: true });
    expect(parseCalendar(document('<main aria-busy="true">Loading</main>')))
      .toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
  });

  it('rejects duplicate dates and an accessible label with conflicting dates', () => {
    expect(parseCalendar(document(cell('VÀO 08:49') + cell('VÀO 08:42')))).toEqual({ issue: 'invalidData' });
    expect(parseCalendar(document(cell('VÀO 08:49').replace('19/11/2015', '19/11/2015–20/11/2015'))))
      .toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
  });

  it('leaves an unverified div calendar unparsed with or without the synthetic month header', () => {
    const page = document(divShape);
    expect(parseCalendar(page)).toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
    page.querySelector('header')!.remove();
    expect(parseCalendar(page)).toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
  });

  it('requires an explicit next-day marker for an earlier wall-clock checkout', () => {
    expect(parseCalendar(document(cell('VÀO 22:00 RA 06:00 (+1)')))).toEqual({ rows: [
      { day: '2015-11-19', punches: [{ inMinute: 1320, outMinute: 1800 }] },
    ] });
    expect(parseCalendar(document(cell('VÀO 22:00 RA 06:00')))).toEqual({ issue: 'invalidData' });
  });

  it('rejects malformed time, checkout without check-in and competing dates', () => {
    expect(parseCalendar(document(cell('VÀO 25:00 RA —')))).toEqual({ issue: 'invalidData' });
    expect(parseCalendar(document(cell('VÀO — RA 18:03')))).toEqual({ issue: 'invalidData' });
    expect(parseCalendar(document(cell('<time datetime="2015-11-18">18</time> VÀO 08:17 RA —'))))
      .toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
  });

  it('does not infer empty punches from unknown markup, hidden content or bare day numbers', () => {
    expect(parseCalendar(document('<main>VÀO 08:17 RA 18:00</main>'))).toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
    expect(parseCalendar(document(cell('VÀO working RA pending')))).toEqual({ issue: 'invalidData' });
    expect(parseCalendar(document(cell('<span hidden>VÀO 08:17 RA 18:00</span>')))).toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
    expect(parseCalendar(document('<table><tr><td>19 VÀO 08:17 RA —</td></tr></table>'))).toEqual({ issue: 'unsupportedDOM', calendarDiagnostic: 'calendar_not_found' });
  });

  it('debounces asynchronous calendar changes', async () => {
    vi.useFakeTimers();
    const page = document('<main></main>');
    const read = vi.fn(() => parseCalendar(page));
    const stop = observe(page, read);
    try {
      const main = page.querySelector('main')!;
      main.innerHTML = cell('VÀO 08:17 RA —');
      await Promise.resolve();
      main.innerHTML = cell('VÀO 08:17 RA 17:26');
      await Promise.resolve();
      await vi.advanceTimersByTimeAsync(700);
      expect(read).toHaveBeenCalledTimes(1);
      expect(read.mock.results[0].value).toMatchObject({ rows: [{ punches: [{ outMinute: 1046 }] }] });
    } finally {
      stop();
      vi.useRealTimers();
    }
  });
});

describe('Extension boundary', () => {
  it('limits accepted URLs to exact Base origins and supported routes', () => {
    expect(allowedPage('https://checkin.base.vn/me')).toBe(true);
    expect(allowedPage('https://checkin.base.vn/me?view=month')).toBe(true);
    for (const url of ['https://checkin.base.vn.evil/me', 'http://checkin.base.vn/me', 'https://checkin.base.vn/admin']) {
      expect(allowedPage(url)).toBe(false);
    }
  });

  it('accepts only the extension identity and top-level Base sender', () => {
    const sender = {
      id: 'synthetic-id', origin: 'https://checkin.base.vn', url: 'https://checkin.base.vn/me',
      frameId: 0, tab: { id: 9 } as chrome.tabs.Tab,
    };
    expect(allowedSender(sender, 'synthetic-id')).toBe(true);
    expect(allowedSender({ ...sender, origin: 'https://foreign.example' }, 'synthetic-id')).toBe(false);
    expect(allowedSender({ ...sender, frameId: 4 }, 'synthetic-id')).toBe(false);
    expect(allowedSender(sender, 'different')).toBe(false);
    expect(allowedSender({ ...sender, tab: undefined }, 'synthetic-id')).toBe(false);
  });

  it('rejects duplicate, broken, stale and unexpected payload fields', () => {
    const reading = parseCalendar(document(fixture));
    const snapshot = { ...reading, kind: 'snapshot', provider: 'base.vn', version: 1, observedAt: 1000 };
    expect(validateSnapshot(snapshot, 1000)).toEqual(snapshot);
    expect(validateSnapshot({ ...snapshot, cookie: 'synthetic' }, 1000)).toBeUndefined();
    expect(validateSnapshot({ ...snapshot, observedAt: 0 }, 1000)).toBeUndefined();
    expect(validateSnapshot({ ...snapshot, rows: [{ day: '2015-02-30', punches: [] }] }, 1000)).toBeUndefined();
    const row = { day: '2015-11-18', punches: [] };
    expect(validateSnapshot({ ...snapshot, rows: [row, row] }, 1000)).toBeUndefined();
    expect(validateSnapshot({ ...snapshot, rows: [{ ...row, punches: [{ inMinute: 1270, outMinute: 300 }] }] }, 1000))
      .toBeUndefined();
  });
});
