import { afterEach, expect, test, vi } from 'vitest';

type Event<T> = { listener?: T; addListener(listener: T): void };
function event<T>(): Event<T> {
  return { addListener(listener) { this.listener = listener; } };
}

function browser() {
  const url = 'https://checkin.base.vn/me';
  const state: Record<string, unknown> = {};
  const onInstalled = event<() => void>();
  const onAlarm = event<(alarm: { name: string }) => void>();
  const onMessage = event<(message: unknown, sender: object, response: (value: unknown) => void) => void>();
  const native = vi.fn(async (_host: string, message: Record<string, unknown>) => {
    if (message.kind === 'ping') {
      return { ok: true, type: 'PONG', requestId: message.requestId, schemaVersion: 1 };
    }
    return { ok: true };
  });
  const api = {
    runtime: {
      id: 'fixture',
      getManifest: () => ({ version: '0.1.0' }),
      getURL: (path: string) => 'chrome-extension://fixture/' + path,
      sendNativeMessage: native,
      onInstalled,
      onStartup: event<() => void>(),
      onMessage,
    },
    alarms: { onAlarm, get: vi.fn(async () => ({ name: 'clockout-guard-sync' })), create: vi.fn() },
    tabs: {
      onUpdated: event<(id: number, change: object, tab: object) => void>(),
      onRemoved: event<(id: number) => void>(),
      query: vi.fn(async (_query: object): Promise<Partial<chrome.tabs.Tab>[]> => [{ id: 4, url, status: 'complete' }]),
      get: vi.fn(async (_id: number): Promise<Partial<chrome.tabs.Tab>> => ({ id: 4, url })),
      sendMessage: vi.fn(async (_tab: number, _message: unknown): Promise<unknown> => ({ parser: 'parsed', sync: 'saved' })),
      reload: vi.fn(async () => {}),
    },
    permissions: {
      contains: vi.fn(async () => true),
      onAdded: event<(change: { origins: string[] }) => void>(),
      onRemoved: event<(change: { origins: string[] }) => void>(),
    },
    scripting: { executeScript: vi.fn(async () => []) },
    storage: {
      session: {
        get: async (key: string) => ({ [key]: state[key] }),
        set: async (values: Record<string, unknown>) => { Object.assign(state, values); },
      },
    },
  };
  const testConnection = () => new Promise<boolean>(resolve => onMessage.listener?.(
    'clockout-test-connection', { id: 'fixture', url: api.runtime.getURL('diagnostics.html') }, value => resolve(value === true),
  ));
  const fromContent = (message: unknown) => new Promise<unknown>(resolve => onMessage.listener?.(
    message, { id: 'fixture', frameId: 0, origin: 'https://checkin.base.vn', url, tab: { id: 4 } }, resolve,
  ));
  return { api, native, state, testConnection, fromContent };
}

afterEach(() => {
  vi.unstubAllGlobals();
  vi.resetModules();
});

test('PONG stays independent of the Base tab and survives a restarted worker', async () => {
  const chrome = browser();
  chrome.api.tabs.query.mockResolvedValue([]);
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ nativeAcknowledged: true, base: 'absent', parser: 'waiting' });

  vi.resetModules();
  await import('../src/background');
  chrome.api.alarms.onAlarm.listener?.({ name: 'clockout-guard-sync' });
  await vi.waitFor(() => expect(chrome.native.mock.calls.filter(([, request]) => request.kind === 'ping')).toHaveLength(2));
  expect(await chrome.testConnection()).toBe(true);
});

test('an old Base tab is sampled after one reinjection and a parser error stays separate', async () => {
  const chrome = browser();
  chrome.api.tabs.sendMessage.mockRejectedValueOnce(new Error('No receiving end'))
    .mockResolvedValueOnce({ parser: 'unsupportedDOM', sync: 'idle', calendarDiagnostic: 'month_header_missing' });
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.api.scripting.executeScript).toHaveBeenCalledExactlyOnceWith({ target: { tabId: 4 }, files: ['content.js'] });
  expect(chrome.state.bridgeCheck).toMatchObject({ nativeAcknowledged: true, base: 'active', parser: 'unsupportedDOM',
    calendarDiagnostic: 'month_header_missing' });
  const nativeReport = chrome.native.mock.calls.find(([, message]) => message.kind === 'diagnostics')?.[1].diagnostic;
  expect(nativeReport).toMatchObject({ parser: 'unsupportedDOM' });
  expect(nativeReport).not.toHaveProperty('calendarDiagnostic');
});

test('a denied injection remains distinguishable from storage failure after parsing', async () => {
  const chrome = browser();
  chrome.api.tabs.sendMessage.mockRejectedValueOnce(new Error('No receiver'));
  chrome.api.scripting.executeScript.mockRejectedValueOnce(new Error('Not allowed'));
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ nativeAcknowledged: true, base: 'contentUnavailable' });
  chrome.api.tabs.sendMessage.mockResolvedValueOnce({ parser: 'parsed', sync: 'failed', error: 'storageFailure' });
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ base: 'active', parser: 'parsed', sync: 'failed', error: 'storageFailure' });
});

test('a host error remains visible and a queued refresh is picked up after reconnect', async () => {
  const chrome = browser();
  chrome.native.mockRejectedValueOnce(new Error('Specified native messaging host not found'));
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ nativeAcknowledged: false, error: 'hostNotFound' });
  const refresh = Date.now() / 1000;
  const pong = async (_host: string, request: Record<string, unknown>) => ({
    ok: true, type: 'PONG', requestId: request.requestId, schemaVersion: 1, refreshRequestedAt: refresh,
  });
  chrome.native.mockImplementationOnce(pong)
    .mockImplementationOnce(async () => ({ ok: true })).mockImplementationOnce(pong);
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ nativeAcknowledged: true, base: 'loading' });
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.api.tabs.reload).toHaveBeenCalledTimes(1);
  expect(chrome.state.bridgeCheck).toMatchObject({ base: 'active', parser: 'parsed', sync: 'saved' });
});


test('the unfiltered query finds an open calendar and prefers it to an active sign-in tab', async () => {
  const chrome = browser();
  chrome.api.tabs.query.mockImplementation(async filter => Object.keys(filter).length
    ? [{ id: 8, url: 'https://checkin.base.vn/login', active: true }]
    : [{ id: 8, url: 'https://checkin.base.vn/login', active: true },
      { id: 4, url: 'https://checkin.base.vn/me', status: 'complete' }]);
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.api.tabs.sendMessage).toHaveBeenCalledWith(4, expect.objectContaining({
    requestId: expect.any(String),
  }), { frameId: 0 });
  expect(chrome.state.bridgeCheck).toMatchObject({ base: 'active', parser: 'parsed', sync: 'saved' });
});

test('a verified sender can save when both queries miss and the ready tab survives worker restart', async () => {
  const chrome = browser();
  chrome.api.tabs.query.mockResolvedValue([]);
  chrome.api.tabs.get.mockResolvedValue({ id: 4, status: 'complete' });
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  const traceId = '432a5d96-172e-44e0-a04b-9667234a06c9';
  expect(await chrome.fromContent({
    kind: 'snapshot', version: 1, provider: 'base.vn', observedAt: Date.now() / 1000, rows: [], requestId: traceId,
  })).toBe(true);
  expect(chrome.native).toHaveBeenCalledWith(expect.any(String), expect.objectContaining({ requestId: traceId, rows: [] }));
  await vi.waitFor(() => expect(chrome.state.bridgeCheck).toMatchObject({
    base: 'active', tabDiscovery: { source: 'validatedFrame' },
  }));
  expect(chrome.state.readyBaseTab).toBe(4);
  vi.resetModules();
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ base: 'active', parser: 'parsed', sync: 'saved' });
});

test('a query rejection or withheld permission is reported as unavailable', async () => {
  const chrome = browser();
  chrome.api.tabs.query.mockRejectedValueOnce(new Error('query error')).mockResolvedValue([]);
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ base: 'contentUnavailable', error: 'tabDiscoveryFailed' });
  chrome.api.permissions.contains.mockResolvedValue(false);
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ base: 'contentUnavailable', error: 'siteAccessDenied' });
});

test('a matching refresh times out after restart without another reload', async () => {
  const chrome = browser();
  const id = '432a5d96-172e-44e0-a04b-9667234a06c9';
  const requestedAt = Date.now() / 1000 - 91;
  chrome.state.refreshAttempt = { id, requestedAt, startedAt: (requestedAt + 1) * 1000 };
  chrome.native.mockImplementation(async (_host, request) => request.kind === 'ping'
    ? { ok: true, type: 'PONG', requestId: request.requestId, schemaVersion: 1, refreshRequestedAt: requestedAt,
      refreshRequestID: id } : { ok: true });
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.api.tabs.reload).not.toHaveBeenCalled();
  expect(chrome.state.bridgeCheck).toMatchObject({ refresh: { id, outcome: 'timeout' } });
});

test('a refresh acknowledges only the reloaded document and never writes an absence snapshot', async () => {
  const chrome = browser();
  const id = '432a5d96-172e-44e0-a04b-9667234a06c9';
  const requestedAt = Date.now() / 1000;
  chrome.native.mockImplementation(async (_host, request) => request.kind === 'ping'
    ? { ok: true, type: 'PONG', requestId: request.requestId, schemaVersion: 1, refreshRequestedAt: requestedAt,
      refreshRequestID: id } : { ok: true });
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  chrome.api.tabs.sendMessage.mockResolvedValueOnce({
    parser: 'parsed', sync: 'saved', documentStartedAt: requestedAt * 1000 - 1000,
  });
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).not.toHaveProperty('refresh');
  chrome.api.tabs.sendMessage.mockResolvedValueOnce({ parser: 'parsed', sync: 'saved', documentStartedAt: Date.now() + 1 });
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ refresh: { id, outcome: 'saved' } });
  expect(chrome.api.tabs.reload).toHaveBeenCalledTimes(1);

  chrome.api.tabs.query.mockResolvedValue([]);
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.native.mock.calls.some(([, request]) => request.kind === 'snapshot')).toBe(false);
});


test('a Chrome reload error sends a terminal failed receipt and a retry does not reload again', async () => {
  const chrome = browser();
  const id = '432a5d96-172e-44e0-a04b-9667234a06c9';
  const requestedAt = Date.now() / 1000;
  chrome.api.tabs.reload.mockRejectedValueOnce(new Error('Tab disappeared'));
  chrome.native.mockImplementation(async (_host, request) => request.kind === 'ping'
    ? { ok: true, type: 'PONG', requestId: request.requestId, schemaVersion: 1, refreshRequestedAt: requestedAt,
      refreshRequestID: id } : { ok: true });
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ base: 'refreshFailed', refresh: { id, outcome: 'failed' } });
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.api.tabs.reload).toHaveBeenCalledTimes(1);
  expect(chrome.state.bridgeCheck).toMatchObject({ refresh: { id, outcome: 'failed' } });
});


test('37 opaque tabs with a Base grant report missing metadata without probing unrelated tabs', async () => {
  const chrome = browser();
  chrome.api.tabs.query.mockImplementation(async filter => Object.keys(filter).length
    ? [] : Array.from({ length: 37 }, (_, id) => ({ id })));
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({
    base: 'contentUnavailable', parser: 'waiting', sync: 'idle',
    tabDiscovery: { hostGranted: true, metadataUnavailable: true, tabCount: 37, visibleUrls: 0, matchingBaseTabs: 0 },
  });
  expect(chrome.api.tabs.sendMessage).not.toHaveBeenCalled();
  expect(chrome.api.scripting.executeScript).not.toHaveBeenCalled();
  const report = chrome.native.mock.calls.find(([, message]) => message.kind === 'diagnostics')?.[1].diagnostic;
  expect(report).not.toHaveProperty('tabDiscovery');
});

test('revoked Site access stops sampling and a grant event finds the calendar without a restart', async () => {
  const chrome = browser();
  const origins = ['https://checkin.base.vn/*'];
  chrome.api.permissions.contains.mockResolvedValue(false);
  chrome.state.readyBaseTab = 4;
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.api.tabs.sendMessage).not.toHaveBeenCalled();
  expect(await chrome.fromContent({
    kind: 'snapshot', version: 1, provider: 'base.vn', observedAt: Date.now() / 1000, rows: [],
  })).toEqual({ ok: false, error: 'hostForbidden' });

  chrome.api.permissions.contains.mockResolvedValue(true);
  chrome.api.permissions.onAdded.listener?.({ origins });
  await vi.waitFor(() => expect(chrome.state.bridgeCheck).toMatchObject({
    base: 'active', parser: 'parsed', sync: 'saved', tabDiscovery: { hostGranted: true, source: 'filteredQuery' },
  }));
  chrome.api.permissions.contains.mockResolvedValue(false);
  chrome.api.permissions.onRemoved.listener?.({ origins });
  await vi.waitFor(() => expect(chrome.state.bridgeCheck).toMatchObject({
    base: 'contentUnavailable', error: 'siteAccessDenied',
  }));
  expect(chrome.api.tabs.sendMessage).toHaveBeenCalledTimes(1);
});


test('punch loading metadata is sanitized for the Chrome popup and excluded from Native Messaging', async () => {
  const chrome = browser();
  const punchDiagnostic = { rule: 'cell_busy', cellIndex: 23, hasCheckinInfo: true, hasFrom: true,
    checkout: 'empty', hasNone: false, hasLoadingMarker: true };
  chrome.api.tabs.sendMessage.mockResolvedValueOnce({ parser: 'waiting', sync: 'idle',
    calendarDiagnostic: 'punch_data_loading', punchDiagnostic: { ...punchDiagnostic, rawText: 'private fixture' },
  });
  vi.stubGlobal('chrome', chrome.api);
  await import('../src/background');
  expect(await chrome.testConnection()).toBe(true);
  expect(chrome.state.bridgeCheck).toMatchObject({ parser: 'waiting', calendarDiagnostic: 'punch_data_loading' });
  expect((chrome.state.bridgeCheck as { punchDiagnostic: unknown }).punchDiagnostic).toEqual(punchDiagnostic);
  const nativeReport = chrome.native.mock.calls.find(([, message]) => message.kind === 'diagnostics')?.[1].diagnostic;
  expect(nativeReport).not.toHaveProperty('punchDiagnostic');
});
