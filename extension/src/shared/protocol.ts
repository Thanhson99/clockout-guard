export const origin = 'https://checkin.base.vn';
export const provider = 'base.vn';
export const host = 'vn.clockout_guard.host';
export const issueCodes = ['unsupportedDOM', 'invalidData', 'sessionExpired', 'pageUnavailable'] as const;
export type Issue = typeof issueCodes[number];
export type Punch = { inMinute: number; outMinute?: number };
export type Row = { day: string; punches: Punch[] };
export type Reading = { rows: Row[] } | { issue: Issue };
export type Snapshot = Reading & { version: 1; provider: typeof provider; kind: 'snapshot'; observedAt: number };

export function dayKey(value: string): string | undefined {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  if (!match || Number(match[1]) < 1900) return;
  const date = new Date(`${value}T00:00:00Z`);
  if (!Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value) return value;
}

export function allowedPage(value: string | undefined): boolean {
  if (!value) return false;
  try {
    const url = new URL(value);
    return url.origin === origin && /^\/(me\/?|login\/?|signin\/?|)$/.test(url.pathname);
  } catch {
    return false;
  }
}

export function attendancePage(value: string | undefined): boolean {
  return !!value && allowedPage(value) && /^\/me\/?$/.test(new URL(value).pathname);
}

export function allowedSender(sender: chrome.runtime.MessageSender, extensionID: string):
  sender is chrome.runtime.MessageSender & { tab: { id: number } } {
  return sender.id === extensionID && sender.origin === origin && sender.frameId === 0
    && sender.tab?.id !== undefined && allowedPage(sender.url);
}

function object(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function onlyKeys(value: Record<string, unknown>, keys: string[]): boolean {
  return Object.keys(value).every(key => keys.includes(key));
}

function minute(value: unknown, from: number, until: number): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= from && value < until;
}

/** Reconstructs only the schema fields permitted to cross into the host. */
export function validateSnapshot(value: unknown, now = Date.now() / 1000): Snapshot | undefined {
  if (!object(value) || value.version !== 1 || value.provider !== provider || value.kind !== 'snapshot'
      || typeof value.observedAt !== 'number' || !Number.isFinite(value.observedAt)
      || value.observedAt < now - 300 || value.observedAt > now + 60) return;
  const base = { version: 1, provider, kind: 'snapshot', observedAt: value.observedAt } as const;
  const common = ['version', 'provider', 'kind', 'observedAt'];
  if ('issue' in value) {
    if (onlyKeys(value, [...common, 'issue']) && issueCodes.includes(value.issue as Issue)) {
      return { ...base, issue: value.issue as Issue };
    }
    return;
  }
  if (!onlyKeys(value, [...common, 'rows']) || !Array.isArray(value.rows)
      || value.rows.length > 62) return;

  const rows: Row[] = [];
  const days = new Set<string>();
  for (const row of value.rows) {
    if (!object(row) || !onlyKeys(row, ['day', 'punches']) || typeof row.day !== 'string'
        || !dayKey(row.day) || days.has(row.day) || !Array.isArray(row.punches) || row.punches.length > 12) return;
    const punches: Punch[] = [];
    for (const punch of row.punches) {
      if (!object(punch) || !onlyKeys(punch, ['inMinute', 'outMinute']) || !minute(punch.inMinute, 0, 1440)) return;
      if ('outMinute' in punch) {
        if (!minute(punch.outMinute, punch.inMinute, punch.inMinute + 1440)) return;
        punches.push({ inMinute: punch.inMinute, outMinute: punch.outMinute });
      } else {
        punches.push({ inMinute: punch.inMinute });
      }
    }
    days.add(row.day);
    rows.push({ day: row.day, punches });
  }
  return { ...base, rows };
}
