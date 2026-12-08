import { parseCalendar, type CalendarReading } from './providers/base/adapter';
import { CalendarChanges } from './providers/base/changes';
import { observe } from './providers/base/observer';
import { allowedPage, attendancePage, origin, provider, type Reading } from './shared/protocol';
import { sampleFrom, uuid, type BridgeErrorCode, type Sample } from './shared/bridge';

const calendarLoadTimeoutMs = 30_000;
const scope = globalThis as typeof globalThis & { clockOutContentRuntime?: typeof chrome.runtime };
if (location.origin === origin && window.top === window && allowedPage(location.href)
    && scope.clockOutContentRuntime !== chrome.runtime) {
  scope.clockOutContentRuntime = chrome.runtime;
  startContentScript();
}

function startContentScript() {
  const started = Date.now();
  const changes = new CalendarChanges();
  const waiting: Sample = { parser: 'waiting', sync: 'idle' };
  let inFlight: Promise<Sample> | undefined;
  let sampleAgain = false;
  let lastAccepted: Sample = waiting;
  let loadingSince: number | undefined;
  let loadingTimer: number | undefined;

  function read(): CalendarReading {
    const path = location.pathname.replace(/\/$/, '');
    if (path === '/login' || path === '/signin') return { issue: 'sessionExpired' };
    if (path !== '/me') return { issue: 'pageUnavailable' };
    return parseCalendar(document);
  }

  async function publish(requestId: string): Promise<Sample> {
    if (!allowedPage(location.href)) return waiting;
    const latest = read();
    let parsed: Exclude<CalendarReading, { loading: true }>;
    if ('loading' in latest) {
      const now = Date.now();
      if (loadingSince === undefined) {
        loadingSince = now;
        loadingTimer = window.setTimeout(() => void sample(), calendarLoadTimeoutMs);
      }
      if (now - loadingSince < calendarLoadTimeoutMs) {
        return { ...waiting,
          ...(latest.calendarDiagnostic ? { calendarDiagnostic: latest.calendarDiagnostic } : {}),
          ...(latest.punchDiagnostic ? { punchDiagnostic: latest.punchDiagnostic } : {}),
        };
      }
      parsed = { issue: 'invalidData', calendarDiagnostic: 'calendar_loading_timeout',
        punchDiagnostic: latest.punchDiagnostic };
    } else {
      window.clearTimeout(loadingTimer);
      loadingSince = undefined;
      parsed = latest;
    }
    const detail = {
      ...(parsed.calendarDiagnostic ? { calendarDiagnostic: parsed.calendarDiagnostic } : {}),
      ...(parsed.punchDiagnostic ? { punchDiagnostic: parsed.punchDiagnostic } : {}),
    };
    if ('issue' in parsed && parsed.issue === 'unsupportedDOM' && Date.now() - started < 5000) {
      return { ...waiting, ...detail };
    }
    // Calendar diagnostics stay in Chrome. Only validated attendance and its trace ID cross the bridge.
    const reading: Reading = 'issue' in parsed ? { issue: parsed.issue } : { rows: parsed.rows };
    const pending = changes.pending(reading);
    if (!pending) return { ...lastAccepted, ...detail };
    const parser = 'issue' in reading ? reading.issue : 'parsed';
    console.debug('[ClockOut Guard]', { requestId, stage: 'parser', outcome: parser });
    let error: BridgeErrorCode = 'missingResponse';
    try {
      const accepted: unknown = await chrome.runtime.sendMessage({
        ...pending, kind: 'snapshot', version: 1, provider, observedAt: Date.now() / 1000, requestId,
      });
      if (accepted === true) {
        changes.acknowledge(pending);
        lastAccepted = { parser, sync: 'issue' in reading ? 'idle' : 'saved' };
        return { ...lastAccepted, ...detail };
      }
      if (accepted && typeof accepted === 'object') {
        error = sampleFrom({ parser, sync: 'failed', error: (accepted as { error?: unknown }).error })?.error
          ?? 'hostRejected';
      }
    } catch {
      // The next sample retries after the worker or host is available.
    }
    return { parser, sync: 'failed', error, ...detail };
  }

  function sample(requestId: string = crypto.randomUUID()) {
    inFlight ??= publish(requestId).catch((): Sample => ({ parser: 'invalidData', sync: 'idle' })).finally(() => {
      inFlight = undefined;
      if (sampleAgain) {
        sampleAgain = false;
        void sample();
      }
    });
    return inFlight;
  }

  const stop = observe(document, () => {
    if (inFlight) sampleAgain = true;
    else void sample();
  });
  window.addEventListener('pagehide', event => {
    if (!event.persisted) {
      stop();
      window.clearTimeout(loadingTimer);
    }
  });
  window.setTimeout(() => void sample(), 5000);
  function announce() {
    if (attendancePage(location.href)) void chrome.runtime.sendMessage('clockout-base-ready').catch(() => {});
  }

  chrome.runtime.onMessage.addListener((message: unknown, sender, respond) => {
    if (sender.id !== chrome.runtime.id) return;
    if (message === 'sample-calendar') {
      void sample().then(respond);
      return true;
    }
    const command = message as { kind?: unknown; requestId?: unknown } | null;
    if (command?.kind === 'sample-calendar' && typeof command.requestId === 'string' && uuid.test(command.requestId)) {
      void sample(command.requestId).then(reading =>
        respond({ ...reading, documentStartedAt: performance.timeOrigin }));
      return true;
    }
  });
  window.addEventListener('pageshow', event => { if (event.persisted) announce(); });
  announce();
  void sample();
}
