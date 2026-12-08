import { allowedPage, allowedSender, attendancePage, host, origin, provider, validateSnapshot } from './shared/protocol';
import { BridgeFailure, nativeError, requirePong, sampleFrom, uuid, withDeadline,
  type BridgeErrorCode, type Diagnostic, type Pong, type RefreshReceipt, type Sample } from './shared/bridge';

const alarmName = 'clockout-guard-sync';
const extensionVersion = chrome.runtime.getManifest().version;
const waiting: Sample = { parser: 'waiting', sync: 'idle' };
type TabDiscovery = {
  hostGranted: boolean;
  source?: 'filteredQuery' | 'unfilteredQuery' | 'validatedFrame';
  tabCount?: number;
  visibleUrls?: number;
  matchingBaseTabs?: number;
  metadataUnavailable?: boolean;
};
type LocalDiagnostic = Diagnostic & Pick<Sample, 'calendarDiagnostic' | 'punchDiagnostic'> & { tabDiscovery?: TabDiscovery };
let polling: Promise<LocalDiagnostic> | undefined;
let checkAgain = false;
function localLog(requestId: string, stage: string, outcome: string) {
  console.debug('[ClockOut Guard]', { requestId, stage, outcome });
}

type NativeAck = { ok?: boolean; error?: string };
async function sendWithLegacyFallback(message: object, legacy: object): Promise<NativeAck | undefined> {
  const receipt = await send(message) as NativeAck | undefined;
  return receipt?.error === 'invalidSchema' ? await send(legacy) as NativeAck | undefined : receipt;
}

function send(message: object): Promise<unknown> {
  return withDeadline(chrome.runtime.sendNativeMessage(host, message), 2500);
}

function errorCode(reason: unknown): BridgeErrorCode {
  return reason instanceof BridgeFailure ? reason.code : nativeError(reason);
}

async function ping(requestId: string): Promise<Pong> {
  const request = { kind: 'ping', version: 1, requestId };
  try {
    return requirePong(await send(request), requestId);
  } catch (reason) {
    if (!['timeout', 'hostExited', 'missingResponse'].includes(errorCode(reason))) throw reason;
    // A single delayed retry handles a cold or short-lived host process.
    await new Promise(resolve => setTimeout(resolve, 250));
    return requirePong(await send(request), requestId);
  }
}

function rankTabs(tabs: chrome.tabs.Tab[]): chrome.tabs.Tab | undefined {
  return tabs.filter(tab => tab.id !== undefined && allowedPage(tab.pendingUrl ?? tab.url))
    .sort((left, right) => Number(attendancePage(right.pendingUrl ?? right.url))
      - Number(attendancePage(left.pendingUrl ?? left.url))
      || Number(right.active) - Number(left.active)
      || (right.lastAccessed ?? 0) - (left.lastAccessed ?? 0))[0];
}

const baseHostPattern = `${origin}/*`;

function hasBaseAccess(): Promise<boolean> {
  return chrome.permissions.contains({ origins: [baseHostPattern] });
}

async function primaryTab(discovery?: TabDiscovery): Promise<chrome.tabs.Tab | undefined> {
  const filtered = rankTabs(await chrome.tabs.query({ url: baseHostPattern }));
  if (attendancePage(filtered?.pendingUrl ?? filtered?.url)) {
    if (discovery) discovery.source = 'filteredQuery';
    return filtered;
  }

  // An opaque tab cannot prove either presence or absence of the Base page.
  const tabs = await chrome.tabs.query({});
  const visible = rankTabs(tabs);
  if (discovery) {
    discovery.tabCount = tabs.length;
    discovery.visibleUrls = tabs.filter(tab => tab.url).length;
    discovery.matchingBaseTabs = tabs.filter(tab => attendancePage(tab.pendingUrl ?? tab.url)).length;
  }
  if (attendancePage(visible?.pendingUrl ?? visible?.url)) {
    if (discovery) discovery.source = 'unfilteredQuery';
    return visible;
  }
  const { readyBaseTab } = await chrome.storage.session.get('readyBaseTab') as { readyBaseTab?: number };
  if (readyBaseTab !== undefined) {
    const known = await chrome.tabs.get(readyBaseTab).catch(() => undefined);
    if (known && (!(known.pendingUrl ?? known.url) || attendancePage(known.pendingUrl ?? known.url))) {
      if (discovery) discovery.source = 'validatedFrame';
      return known;
    }
  }
  const tab = visible ?? filtered;
  if (discovery && tab) discovery.source = visible ? 'unfilteredQuery' : 'filteredQuery';
  if (discovery && !tab) discovery.metadataUnavailable = tabs.some(tab => !tab.pendingUrl && !tab.url);
  return tab;
}

async function sampleTab(tabId: number, requestId: string): Promise<Sample | undefined> {
  const sample = async () => sampleFrom(await withDeadline(
    chrome.tabs.sendMessage(tabId, { kind: 'sample-calendar', requestId }, { frameId: 0 }), 6500,
  ));
  try {
    const result = await sample();
    if (result) return result;
  } catch (reason) {
    if (reason instanceof BridgeFailure) {
      localLog(requestId, 'content', reason.code);
      return;
    }
  }
  try {
    const tab = await chrome.tabs.get(tabId);
    const url = tab.pendingUrl ?? tab.url;
    if (url && !allowedPage(url)) return;
    // Chrome enforces the host grant. The content script checks the destination route again.
    await withDeadline(chrome.scripting.executeScript({ target: { tabId }, files: ['content.js'] }), 3500);
    localLog(requestId, 'content', 'injected');
    return await sample();
  } catch {
    localLog(requestId, 'content', 'unavailable');
    return undefined;
  }
}

type RefreshAttempt = {
  requestedAt: number;
  id?: string;
  startedAt: number;
  tabId?: number;
  outcome?: RefreshReceipt['outcome'];
};
type Collection = Pick<LocalDiagnostic, 'base' | 'parser' | 'sync' | 'error' | 'calendarDiagnostic' | 'punchDiagnostic' | 'refresh'>;

async function collect(pong: Pong, requestId: string, diagnostic: LocalDiagnostic): Promise<Collection> {
  const tabDiscovery: TabDiscovery = { hostGranted: await hasBaseAccess() };
  diagnostic.tabDiscovery = tabDiscovery;
  const requestedAt = pong.refreshRequestedAt;
  const id = typeof pong.refreshRequestID === 'string' && uuid.test(pong.refreshRequestID) ? pong.refreshRequestID : undefined;
  const { refreshAttempt } = await chrome.storage.session.get('refreshAttempt') as { refreshAttempt?: RefreshAttempt };
  const attempt = refreshAttempt?.requestedAt === requestedAt && refreshAttempt?.id === id ? refreshAttempt : undefined;
  const preferred = tabDiscovery.hostGranted ? await primaryTab(tabDiscovery) : undefined;
  const pinned = tabDiscovery.hostGranted && !attempt?.outcome && attempt?.tabId !== undefined
    ? await chrome.tabs.get(attempt.tabId).catch(() => undefined) : undefined;
  const pinnedURL = pinned?.pendingUrl ?? pinned?.url;
  const tab = pinned && (!pinnedURL || allowedPage(pinnedURL)) ? pinned : preferred;
  const base = tab?.id !== undefined ? 'active'
    : !tabDiscovery.hostGranted || tabDiscovery.metadataUnavailable ? 'contentUnavailable' : 'absent';
  localLog(requestId, 'tabs', base);
  const age = typeof requestedAt === 'number' ? Date.now() / 1000 - requestedAt : Infinity;
  const finish = async (report: Collection, outcome: RefreshReceipt['outcome']): Promise<Collection> => {
    if (typeof requestedAt !== 'number' || age < 0 || !id) return report;
    if (!attempt?.outcome) {
      await chrome.storage.session.set({ refreshAttempt: { ...attempt, id, requestedAt,
        startedAt: attempt?.startedAt ?? Date.now(), outcome } });
    }
    localLog(requestId, 'refresh', `${id}/${attempt?.outcome ?? outcome}`);
    return { ...report, refresh: { id, outcome: attempt?.outcome ?? outcome } };
  };

  if (tab?.id === undefined) {
    const error = !tabDiscovery.hostGranted ? 'siteAccessDenied'
      : tabDiscovery.metadataUnavailable ? 'contentUnavailable' : undefined;
    return finish({ base, ...waiting, ...(error ? { error } : {}) }, age >= 90 ? 'timeout' : 'failed');
  }

  if (age >= 0 && age < 90 && !attempt) {
    const url = tab.pendingUrl ?? tab.url;
    if (!url) return finish({ base: 'contentUnavailable', ...waiting, error: 'contentUnavailable' }, 'failed');
    await chrome.storage.session.set({ refreshAttempt: { id, requestedAt, startedAt: Date.now(), tabId: tab.id } });
    try {
      localLog(requestId, 'refresh', id ? `${id}/reload` : 'legacy/reload');
      await withDeadline(chrome.tabs.reload(tab.id, { bypassCache: true }), 3500);
      return { base: 'loading', ...waiting };
    } catch (reason) {
      return finish({ base: 'refreshFailed', ...waiting, error: 'refreshFailed' },
        errorCode(reason) === 'timeout' ? 'timeout' : 'failed');
    }
  }

  if (id && attempt?.tabId !== undefined && !attempt.outcome && tab.id !== attempt.tabId) {
    return finish({ base: 'refreshFailed', ...waiting, error: 'refreshFailed' }, 'failed');
  }
  let report: Collection = { base: 'loading', ...waiting };
  if (tab.status !== 'loading') {
    const sample = await sampleTab(tab.id, requestId);
    if (sample) {
      const { documentStartedAt, ...reading } = sample;
      if (!attempt || attempt.outcome || !id
          || (documentStartedAt !== undefined && documentStartedAt >= attempt.startedAt)) {
        report = { base: 'active', ...reading };
      }
    } else {
      report = { base: 'contentUnavailable', ...waiting, error: 'contentUnavailable' };
    }
  }
  localLog(requestId, 'sample', `${report.base}/${report.parser}/${report.sync}`);
  if (!id || age < 0) return report;
  if (attempt?.outcome) return { ...report, refresh: { id, outcome: attempt.outcome } };
  if (requestedAt !== undefined && Date.now() / 1000 - requestedAt >= 90) return finish(report, 'timeout');
  if (report.sync === 'saved') return finish(report, 'saved');
  if (report.sync === 'failed' || !['waiting', 'parsed'].includes(report.parser)) return finish(report, 'failed');
  return report;
}

async function runCheck(): Promise<LocalDiagnostic> {
  const start = performance.now();
  const requestId = crypto.randomUUID();
  const report: LocalDiagnostic = { base: 'contentUnavailable', ...waiting, extensionVersion, latencyMs: 0,
    requestId, observedAt: Date.now() / 1000 };
  let acknowledged = false;
  try {
    const pong = await ping(requestId);
    localLog(requestId, 'native-ping', pong.ok ? 'acknowledged' : 'storageFailure');
    acknowledged = true;
    report.latencyMs = Math.round(performance.now() - start);
    if (!pong.ok) {
      report.error = 'storageFailure';
    } else {
      if (typeof pong.testID === 'string' && uuid.test(pong.testID)) report.testID = pong.testID;
      try { Object.assign(report, await collect(pong, requestId, report)); }
      catch { report.error = 'tabDiscoveryFailed'; localLog(requestId, 'tabs', 'discoveryFailed'); }

      const { calendarDiagnostic: _calendar, punchDiagnostic: _punch, tabDiscovery: _discovery, ...nativeReport } = report;
      const { requestId: _request, observedAt: _observation, refresh: _refresh, ...legacy } = nativeReport;
      if (legacy.error === 'siteAccessDenied' || legacy.error === 'tabDiscoveryFailed') legacy.error = 'contentUnavailable';
      const receipt = await sendWithLegacyFallback(
        { kind: 'diagnostics', version: 1, diagnostic: nativeReport },
        { kind: 'diagnostics', version: 1, diagnostic: legacy },
      );
      localLog(requestId, 'local-store', receipt?.ok === true ? 'acknowledged' : 'rejected');
      if (receipt?.ok !== true) report.error = receipt?.error === 'storageFailure' ? 'storageFailure' : 'hostRejected';
    }
  } catch (reason) {
    if (!acknowledged) report.latencyMs = Math.round(performance.now() - start);
    report.error = errorCode(reason);
    if (report.error === 'protocolMismatch' || report.error === 'missingResponse') {
      // Keep older installed hosts and their refresh flow usable during an upgrade.
      try {
        const old = await send({ kind: 'heartbeat', version: 1, provider }) as Pong | undefined;
        if (old?.ok === true) Object.assign(report, await collect(old, requestId, report), { error: report.error });
      } catch { /* The closed error code remains available in Chrome. */ }
    }
  }
  await chrome.storage.session.set({ bridgeCheck: {
    checkedAt: new Date().toISOString(),
    nativeAcknowledged: acknowledged,
    base: acknowledged ? report.base : 'unknown',
    requestId,
    ...(report.refresh ? { refresh: report.refresh } : {}),
    parser: report.parser,
    sync: report.sync,
    extensionVersion,
    latencyMs: report.latencyMs,
    ...(report.error ? { error: report.error } : {}),
    ...(report.calendarDiagnostic ? { calendarDiagnostic: report.calendarDiagnostic } : {}),
    ...(report.punchDiagnostic ? { punchDiagnostic: report.punchDiagnostic } : {}),
    ...(report.tabDiscovery ? { tabDiscovery: report.tabDiscovery } : {}),
  } });
  return report;
}

function poll(): Promise<LocalDiagnostic> {
  polling ??= runCheck().finally(() => {
    polling = undefined;
    if (checkAgain) {
      checkAgain = false;
      runScheduled();
    }
  });
  return polling;
}

function runScheduled() { void poll().catch(() => {}); }

function tabChanged() {
  if (polling) checkAgain = true;
  else runScheduled();
}

async function ensureAlarm() {
  if (!(await chrome.alarms.get(alarmName))) {
    await chrome.alarms.create(alarmName, { periodInMinutes: 0.5 });
  }
}

chrome.runtime.onInstalled.addListener(runScheduled);
chrome.runtime.onStartup.addListener(runScheduled);
chrome.alarms.onAlarm.addListener(alarm => { if (alarm.name === alarmName) runScheduled(); });

chrome.permissions.onAdded.addListener(change => { if (change.origins?.length) tabChanged(); });
chrome.permissions.onRemoved.addListener(change => { if (change.origins?.length) tabChanged(); });

chrome.tabs.onUpdated.addListener((_id, change, tab) => {
  if (allowedPage(change.url ?? tab.pendingUrl ?? tab.url) && (change.url || change.status === 'complete')) tabChanged();
});
chrome.tabs.onRemoved.addListener(id => {
  void chrome.storage.session.get('readyBaseTab').then(({ readyBaseTab }) => {
    if (readyBaseTab === id) tabChanged();
  }).catch(() => {});
});

chrome.runtime.onMessage.addListener((incoming: unknown, sender, respond) => {
  if (incoming === 'clockout-test-connection' && sender.id === chrome.runtime.id
      && sender.url === chrome.runtime.getURL('diagnostics.html')) {
    void poll().then(() => respond(true), () => respond(false));
    return true;
  }
  if (!allowedSender(sender, chrome.runtime.id)) return;
  if (incoming === 'clockout-base-ready' && attendancePage(sender.url)) {
    void chrome.storage.session.set({ readyBaseTab: sender.tab.id }).then(() => {
      tabChanged();
      respond(true);
    }, () => respond(false));
    return true;
  }
  if (!incoming || typeof incoming !== 'object') return;
  const { requestId, ...fields } = incoming as Record<string, unknown>;
  if (requestId !== undefined && (typeof requestId !== 'string' || !uuid.test(requestId))) return;
  const traceID = typeof requestId === 'string' ? requestId : crypto.randomUUID();
  const snapshot = validateSnapshot(fields);
  if (!snapshot) return;
  void (async () => {
    try {
      if (!(await hasBaseAccess())) {
        respond({ ok: false, error: 'hostForbidden' });
        return;
      }
      const preferred = await primaryTab().catch(() => undefined);
      if (preferred?.id !== undefined && preferred.id !== sender.tab.id
          && (!attendancePage(sender.url) || attendancePage(preferred.pendingUrl ?? preferred.url))) {
        respond({ ok: false, error: 'hostRejected' }); return;
      }
      const reply = await sendWithLegacyFallback({ ...snapshot, requestId: traceID }, snapshot);
      localLog(traceID, 'attendance-store', reply?.ok === true ? 'acknowledged' : 'rejected');
      respond(reply?.ok === true ? true
        : { ok: false, error: reply?.error === 'storageFailure' ? 'storageFailure' : 'hostRejected' });
      // A valid snapshot can establish the top-frame identity even if the ready message was missed.
      if (reply?.ok === true && preferred?.id !== sender.tab.id && attendancePage(sender.url)) {
        void chrome.storage.session.set({ readyBaseTab: sender.tab.id }).then(tabChanged).catch(() => {});
      }
    } catch (reason) {
      respond({ ok: false, error: errorCode(reason) });
    }
  })();
  return true;
});

void ensureAlarm().catch(() => {});
