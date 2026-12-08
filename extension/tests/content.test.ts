import { readFileSync } from 'node:fs';
import { JSDOM } from 'jsdom';
import { afterEach, expect, test, vi } from 'vitest';
import type { Sample } from '../src/shared/bridge';

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.resetModules();
  Reflect.deleteProperty(globalThis, 'clockOutContentRuntime');
});

async function content(html = '<table><tr><td aria-label="19/11/2015">VÀO 08:17</td></tr></table>') {
  vi.useFakeTimers();
  const page = new JSDOM(html, {
    url: 'https://checkin.base.vn/me',
  }).window;
  const sendMessage = vi.fn(async (_message: unknown): Promise<boolean> => true);
  const announce = vi.fn(async (): Promise<boolean> => true);
  let listener: ((message: string, sender: { id: string }, respond: (value: Sample) => void) => void) | undefined;
  vi.stubGlobal('window', page);
  vi.stubGlobal('document', page.document);
  vi.stubGlobal('location', page.location);
  vi.stubGlobal('chrome', { runtime: {
    id: 'fixture',
    sendMessage: (message: unknown) => message === 'clockout-base-ready' ? announce() : sendMessage(message),
    onMessage: { addListener(handler: typeof listener) { listener = handler; } },
  } });
  return {
    page,
    sendMessage,
    start: () => import('../src/content'),
    sample: () => new Promise<Sample>(resolve => listener?.('sample-calendar', { id: 'fixture' }, resolve)),
  };
}

test('parser diagnostics change locally without adding fields or duplicate snapshots on the native path', async () => {
  const week = '<div class="week">' + '<div class="cdate"></div>'.repeat(7) + '</div>';
  const script = await content(`<div id="summary"><div class="calendar"><div class="body">${week.repeat(4)}</div></div></div>`);
  await script.start();
  await vi.advanceTimersByTimeAsync(5000);
  expect(await script.sample()).toEqual({ parser: 'unsupportedDOM', sync: 'idle', calendarDiagnostic: 'month_header_missing' });
  expect(script.sendMessage).toHaveBeenCalledExactlyOnceWith({
    kind: 'snapshot', version: 1, provider: 'base.vn', observedAt: Date.now() / 1000, issue: 'unsupportedDOM',
    requestId: expect.any(String),
  });
  script.page.document.querySelector('.calendar')!.remove();
  expect(await script.sample()).toEqual({ parser: 'unsupportedDOM', sync: 'idle', calendarDiagnostic: 'calendar_not_found' });
  expect(script.sendMessage).toHaveBeenCalledTimes(1);
  script.page.close();
});

test('loading and recovery leave previously acknowledged attendance timestamps alone', async () => {
  const script = await content();
  await script.start();
  expect(await script.sample()).toEqual({ parser: 'parsed', sync: 'saved' });

  const table = script.page.document.querySelector('table')!;
  table.setAttribute('aria-busy', 'true');
  expect(await script.sample()).toEqual({ parser: 'waiting', sync: 'idle' });
  table.removeAttribute('aria-busy');
  expect(await script.sample()).toEqual({ parser: 'parsed', sync: 'saved' });
  expect(script.sendMessage).toHaveBeenCalledTimes(1);
  script.page.close();
});

test('an update during native acknowledgement triggers one trailing sample', async () => {
  const script = await content();
  let acknowledge: (accepted: boolean) => void = () => {};
  script.sendMessage.mockImplementationOnce(() => new Promise(resolve => { acknowledge = resolve; }));
  await script.start();

  script.page.document.querySelector('td')!.textContent = 'VÀO 08:17 RA 17:26';
  await Promise.resolve();
  await vi.advanceTimersByTimeAsync(700);
  expect(script.sendMessage).toHaveBeenCalledTimes(1);

  acknowledge(true);
  await vi.advanceTimersByTimeAsync(0);
  expect(script.sendMessage).toHaveBeenCalledTimes(2);
  expect(script.sendMessage).toHaveBeenLastCalledWith(expect.objectContaining({
    rows: [{ day: '2015-11-19', punches: [{ inMinute: 497, outMinute: 1046 }] }],
  }));
  script.page.close();
});


test('persistent punch loading becomes an invalid diagnostic and recovers on the same page', async () => {
  const fixture = readFileSync(new URL('../../tests/Fixtures/base-calendar-div.html', import.meta.url), 'utf8');
  const script = await content(fixture);
  const cell = [...script.page.document.querySelectorAll('.body > .week > .cdate')][23];
  const checkout = cell.querySelector('.to')!;
  checkout.setAttribute('aria-busy', 'true');
  await script.start();
  const punchDiagnostic = { rule: 'cell_busy', cellIndex: 23, hasCheckinInfo: true, hasFrom: true,
    checkout: 'empty', hasNone: false, hasLoadingMarker: true };
  expect(await script.sample()).toEqual({
    parser: 'waiting', sync: 'idle', calendarDiagnostic: 'punch_data_loading', punchDiagnostic,
  });
  await vi.advanceTimersByTimeAsync(29_999);
  expect(script.sendMessage).not.toHaveBeenCalled();
  await vi.advanceTimersByTimeAsync(1);
  expect(await script.sample()).toEqual({
    parser: 'invalidData', sync: 'idle', calendarDiagnostic: 'calendar_loading_timeout', punchDiagnostic,
  });
  expect(script.sendMessage).toHaveBeenCalledExactlyOnceWith({
    kind: 'snapshot', version: 1, provider: 'base.vn', observedAt: Date.now() / 1000, issue: 'invalidData',
    requestId: expect.any(String),
  });

  checkout.removeAttribute('aria-busy');
  expect(await script.sample()).toEqual({ parser: 'parsed', sync: 'saved' });
  expect(script.sendMessage).toHaveBeenLastCalledWith(expect.objectContaining({
    rows: expect.arrayContaining([{ day: '2015-11-18', punches: [{ inMinute: 529 }] }]),
  }));
  script.page.close();
});
