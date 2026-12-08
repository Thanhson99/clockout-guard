import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { chmod, copyFile, cp, mkdir, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

const [chromium, nativeHost, ...options] = process.argv.slice(2);
if (!chromium || !nativeHost) {
  throw new Error('Usage: node tests/Integration/chromium_fixture.mjs BROWSER DEBUG_NATIVE_HOST [--cdp-install] [--div-calendar] [--site-access]');
}
const cdpInstall = options.includes('--cdp-install');
const divCalendar = options.includes('--div-calendar');
const testSiteAccess = options.includes('--site-access');
const temp = await mkdtemp(join(tmpdir(), 'clockout-browser-'));
const profile = join(temp, 'profile');
const storage = join(temp, 'storage');
const dist = join(temp, 'extension');
await cp(resolve('extension/dist'), dist, { recursive: true });
const extensionArgs = cdpInstall ? [] : [`--disable-extensions-except=${dist}`, `--load-extension=${dist}`];
const chrome = spawn(resolve(chromium), [
  '--headless=new', '--no-first-run', '--no-default-browser-check', '--disable-background-networking',
  '--disable-sync', '--disable-component-update', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
  ...extensionArgs, 'about:blank'
], { env: { ...process.env, CLOCKOUT_TEST_SUPPORT: storage }, stdio: ['ignore', 'ignore', 'pipe'] });
let diagnostics = '';
chrome.stderr.on('data', data => diagnostics = (diagnostics + data).slice(-2400));

async function waitFor(getValue, timeout = 15000) {
  const end = Date.now() + timeout;
  while (Date.now() < end) {
    try {
      const value = await getValue();
      if (value) return value;
    } catch { /* Probe again while Chrome starts and handles the fixture. */ }
    if (chrome.exitCode !== null) throw new Error('Chromium exited');
    await delay(200);
  }
  throw new Error('Chromium smoke check timed out.');
}

let socket;
try {
  const endpoint = await waitFor(async () => (await readFile(join(profile, 'DevToolsActivePort'), 'utf8')).trim().split('\n'));
  socket = new WebSocket(`ws://127.0.0.1:${endpoint[0]}${endpoint[1]}`);
  await new Promise((resolve, reject) => {
    socket.addEventListener('open', resolve, { once: true });
    socket.addEventListener('error', reject, { once: true });
  });
  let id = 0;
  const pending = new Map();
  const callbacks = new Map();
  socket.addEventListener('message', event => {
    const data = JSON.parse(event.data);
    const response = pending.get(data.id);
    if (response) {
      pending.delete(data.id);
      if (data.error) response.reject(new Error(data.error.message));
      else response.resolve(data.result);
    }
    callbacks.get(data.method)?.(data.params, data.sessionId);
  });
  const call = (method, params = {}, sessionId) => new Promise((resolve, reject) => {
    pending.set(++id, { resolve, reject });
    socket.send(JSON.stringify({ id, method, params, sessionId }));
  });
  const browser = await call('Browser.getVersion');
  const extensionID = cdpInstall ? (await call('Extensions.loadUnpacked', { path: dist })).id
    : await waitFor(async () => {
      const worker = (await call('Target.getTargets')).targetInfos
        .find(info => info.type === 'service_worker' && /chrome-extension:\/\//.test(info.url));
      return worker && new URL(worker.url).hostname;
    });
  const host = join(temp, 'clockout-native-host');
  await copyFile(resolve(nativeHost), host);
  await chmod(host, 0o700);
  const origin = `chrome-extension://${extensionID}/`;
  await writeFile(join(temp, 'allowed-origin'), origin);
  const manifests = join(profile, 'NativeMessagingHosts');
  await mkdir(manifests, { recursive: true });
  await writeFile(join(manifests, 'vn.clockout_guard.host.json'), JSON.stringify({
    name: 'vn.clockout_guard.host', description: 'Fixture bridge', path: host, type: 'stdio', allowed_origins: [origin],
  }));
  const snapshotPath = join(storage, 'attendance-v1.json');
  const readSnapshot = async () => JSON.parse(await readFile(snapshotPath, 'utf8'));
  const initial = await waitFor(async () => {
    const latest = await readSnapshot();
    const diagnostic = latest.bridgeReceipt?.diagnostic;
    return diagnostic && ['absent', 'contentUnavailable'].includes(diagnostic.base) && latest;
  }, 38000);
  if (initial.issue || Object.keys(initial.records).length !== 0) {
    throw new Error('Tab discovery wrote attendance state.');
  }

  let siteAccessSession;
  async function evaluate(sessionId, expression) {
    const result = await call('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? 'Chrome evaluation failed.');
    return result.result.value;
  }
  async function setSiteAccess(access) {
    await evaluate(siteAccessSession, `new Promise((resolve, reject) => {
      chrome.developerPrivate.updateExtensionConfiguration({
        extensionId: ${JSON.stringify(extensionID)}, hostAccess: chrome.developerPrivate.HostAccess.${access}
      }, () => chrome.runtime.lastError ? reject(new Error(chrome.runtime.lastError.message)) : resolve());
    })`);
  }
  async function workerVisibility() {
    const worker = (await call('Target.getTargets')).targetInfos
      .find(info => info.type === 'service_worker' && info.url === `chrome-extension://${extensionID}/background.js`);
    if (!worker) return;
    const { sessionId } = await call('Target.attachToTarget', { targetId: worker.targetId, flatten: true });
    try {
      return await evaluate(sessionId, `(async () => {
        const tabs = await chrome.tabs.query({});
        const base = await chrome.tabs.query({ url: 'https://checkin.base.vn/*' });
        return {
          explicit: chrome.runtime.getManifest().host_permissions.includes('https://checkin.base.vn/*'),
          granted: await chrome.permissions.contains({ origins: ['https://checkin.base.vn/*'] }),
          tabCount: tabs.length,
          visibleUrls: tabs.filter(tab => tab.url).length,
          matchingBaseTabs: base.filter(tab => tab.url === 'https://checkin.base.vn/me').length,
        };
      })()`);
    } finally {
      await call('Target.detachFromTarget', { sessionId });
    }
  }
  const page = (await call('Target.getTargets')).targetInfos.find(info => info.type === 'page');
  const { sessionId } = await call('Target.attachToTarget', { targetId: page.targetId, flatten: true });
  await call('Fetch.enable', { patterns: [{ urlPattern: 'https://checkin.base.vn/*', resourceType: 'Document' }] }, sessionId);
  const fixture = divCalendar ? 'base-calendar-div.html' : 'base-calendar.html';
  let body = (await readFile(join('tests/Fixtures', fixture), 'utf8'));
  if (divCalendar) body = body.replace('20/11</div><span class="none"></span>', '20/11</div>');
  callbacks.set('Fetch.requestPaused', (params, session) => {
    void call('Fetch.fulfillRequest', {
      requestId: params.requestId,
      responseCode: 200,
      responseHeaders: [{ name: 'Content-Type', value: 'text/html; charset=utf-8' }],
      body: Buffer.from(body).toString('base64'),
    }, session);
  });
  if (testSiteAccess) {
    const unopened = await waitFor(workerVisibility);
    if (!unopened.explicit || !unopened.granted || unopened.visibleUrls !== 0 || unopened.matchingBaseTabs !== 0) {
      throw new Error(`Unexpected metadata before opening Base: ${JSON.stringify(unopened)}`);
    }
    console.log('Base grant with no Base tab:', unopened);
    const settings = await call('Target.createTarget', { url: 'chrome://extensions/' });
    ({ sessionId: siteAccessSession } = await call('Target.attachToTarget', { targetId: settings.targetId, flatten: true }));
    await waitFor(() => evaluate(siteAccessSession, '!!chrome.developerPrivate?.updateExtensionConfiguration'));
    await setSiteAccess('ON_CLICK');
  }
  await call('Page.navigate', { url: 'https://checkin.base.vn/me' }, sessionId);
  if (testSiteAccess) {
    await waitFor(() => evaluate(sessionId, "location.pathname === '/me' && document.readyState === 'complete'"));
    const withheld = await waitFor(async () => {
      const state = await readSnapshot();
      return state.bridgeReceipt?.diagnostic?.error === 'siteAccessDenied' && !state.lastSuccess && await workerVisibility();
    }, 38000);
    if (!withheld.explicit || withheld.granted || withheld.matchingBaseTabs !== 0 || withheld.visibleUrls !== 0) {
      throw new Error(`Unexpected metadata with Site access withheld: ${JSON.stringify(withheld)}`);
    }
    console.log('Site access On click:', withheld);
    await setSiteAccess('ON_ALL_SITES');
  }
  const snapshot = await waitFor(async () => {
    const json = await readFile(snapshotPath, 'utf8');
    return json.includes('2015-11-19') && JSON.parse(json);
  }, 38000);
  if (!snapshot.lastSuccess) throw new Error('Missing Base verification timestamp.');
  if (testSiteAccess) {
    const granted = await waitFor(async () => {
      const visibility = await workerVisibility();
      return visibility?.granted && visibility.matchingBaseTabs === 1 && visibility;
    });
    console.log('Site access granted without navigating again:', granted);
  }

  const record = (state, day) => Object.values(state.records).find(value => value?.day === day);
  // Swift JSONEncoder stores Date as seconds from 2001.
  const swiftEpoch = Date.parse('2001-01-01T00:00:00Z') / 1000;
  if (record(snapshot, '2015-11-17')?.punches[0].checkOut !== Date.parse('2015-11-17T17:26:00+07:00') / 1000 - swiftEpoch
      || record(snapshot, '2015-11-18')?.punches[0].checkIn !== Date.parse('2015-11-18T08:49:00+07:00') / 1000 - swiftEpoch
      || record(snapshot, '2015-11-18')?.punches[0].checkOut !== undefined) {
    throw new Error('The complete and open fixture records did not preserve their dates and times.');
  }
  if (divCalendar && (
    record(snapshot, '2015-11-17')?.punches[0]?.checkIn !== Date.parse('2015-11-17T08:35:00+07:00') / 1000 - swiftEpoch
    || record(snapshot, '2015-11-19')?.punches[0]?.checkIn !== Date.parse('2015-11-19T08:17:00+07:00') / 1000 - swiftEpoch
    || record(snapshot, '2015-11-19')?.punches[0]?.checkOut !== undefined
    || record(snapshot, '2015-11-20')?.punches.length !== 0
  )) throw new Error('The DIV calendar did not preserve checkout and empty-day semantics.');
  await waitFor(async () => {
    const diagnostic = (await readSnapshot()).bridgeReceipt?.diagnostic;
    return diagnostic?.base === 'active' && diagnostic.parser === 'parsed' && diagnostic.sync === 'saved';
  }, 38000);
  const originalToday = record(snapshot, '2015-11-19')?.verifiedAt;
  if (typeof originalToday !== 'number') throw new Error('Missing fixture verification timestamp.');

  const mutation = await call('Runtime.evaluate', {
    expression: divCalendar ? `[...document.querySelectorAll('#summary > .calendar > .body > .week > .cdate')].find(
      cell => cell.querySelector('.date-label').textContent === '18/11'
    ).querySelector('.checkin-info .to').innerHTML = '<em>Ra</em>: 17:45'`
      : `[...document.querySelectorAll('td')].find(
      cell => cell.querySelector('time')?.dateTime === '2015-11-18'
    ).lastElementChild.textContent = 'RA 17:45'`,
  }, sessionId);
  if (mutation.exceptionDetails) throw new Error('Could not update the synthetic prior day.');
  const updated = await waitFor(async () => {
    const latest = await readSnapshot();
    return record(latest, '2015-11-18')?.punches[0].checkOut && latest;
  });
  if (record(updated, '2015-11-19')?.verifiedAt !== originalToday) {
    throw new Error('An unrelated calendar change renewed the unchanged day.');
  }

  body = divCalendar
    ? body.replace('<div class="from"><em>Vào</em>: 08:17</div>', '$&<div class="to"><em>Ra</em>: 17:53</div>')
    : body.replace('VÀO 08:17</div><div>RA —', 'VÀO 08:17</div><div>RA 17:53');
  const staged = join(storage, 'refresh.json');
  const testID = randomUUID();
  const refreshID = randomUUID();
  const requestedAt = Date.now() / 1000 - swiftEpoch;
  await writeFile(staged, JSON.stringify({
    ...updated, refreshRequestedAt: requestedAt, refreshRequestID: refreshID, bridgeTest: { id: testID, requestedAt },
  }), { mode: 0o600 });
  await rename(staged, snapshotPath);
  const expected = Date.parse('2015-11-19T17:53:00+07:00') / 1000 - swiftEpoch;
  await waitFor(async () => {
    const latest = JSON.parse(await readFile(snapshotPath, 'utf8'));
    return latest.bridgeTestReceipt?.diagnostic?.testID?.toLowerCase() === testID
      && latest.refreshReceipt?.id?.toLowerCase() === refreshID
      && latest.refreshReceipt?.outcome === 'saved'
      && typeof latest.lastAttendanceRequestID === 'string'
      && Object.values(latest.records).some(record => record?.punches?.some(punch => punch.checkOut === expected));
  }, 42000);
  const browserExited = new Promise(resolve => chrome.once('exit', resolve));
  socket.close();
  chrome.kill('SIGTERM');
  await Promise.race([browserExited, delay(5000)]);
  if (chrome.exitCode === null && chrome.signalCode === null) throw new Error('Chromium did not stop.');
  const stopped = await readSnapshot();
  await delay(32_000);
  const offline = await readSnapshot();
  if (offline.lastContact !== stopped.lastContact || offline.lastSuccess !== stopped.lastSuccess) {
    throw new Error('The stopped browser advanced local verification.');
  }
  console.log(`${browser.product} ${fixture} passed: PONG without Base, PONG receipt, page sync, freshness, refresh and browser closure.`);
} catch (error) {
  console.error(String(error));
  console.error(diagnostics);
  process.exitCode = 1;
} finally {
  socket?.close();
  if (chrome.exitCode === null && chrome.signalCode === null) {
    const browserExited = new Promise(resolve => chrome.once('exit', resolve));
    chrome.kill('SIGTERM');
    await Promise.race([browserExited, delay(2000)]);
  }
  await rm(temp, { recursive: true, force: true });
}
