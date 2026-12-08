import { issueCodes, type Issue } from './protocol';
import { calendarDiagnosticCodes, sanitizePunchDiagnostic, type CalendarDiagnostic, type PunchDiagnostic } from './calendar-diagnostics';

export type BasePageStage = 'absent' | 'loading' | 'active' | 'contentUnavailable' | 'refreshFailed';
export type ParserStage = 'waiting' | 'parsed' | Issue;
export type BridgeSyncStage = 'idle' | 'saved' | 'failed';
export type BridgeErrorCode = 'hostNotFound' | 'hostForbidden' | 'hostStartFailed' | 'hostExited'
  | 'nativeMessagingFailed' | 'timeout' | 'missingResponse' | 'protocolMismatch'
  | 'hostRejected' | 'storageFailure' | 'contentUnavailable' | 'refreshFailed' | 'siteAccessDenied' | 'tabDiscoveryFailed';
export type Sample = { parser: ParserStage; sync: BridgeSyncStage; error?: BridgeErrorCode; calendarDiagnostic?: CalendarDiagnostic; punchDiagnostic?: PunchDiagnostic; documentStartedAt?: number };
export type Diagnostic = Omit<Sample, 'calendarDiagnostic' | 'punchDiagnostic' | 'documentStartedAt'> & { base: BasePageStage; extensionVersion: string; latencyMs: number; testID?: string; requestId: string; observedAt: number; refresh?: RefreshReceipt };
export type RefreshReceipt = { id: string; outcome: 'saved' | 'failed' | 'timeout' };

export const uuid = /^[\da-f]{8}-[\da-f]{4}-[\da-f]{4}-[\da-f]{4}-[\da-f]{12}$/i;
const samples = new Set(['waiting', 'parsed', ...issueCodes]);
const sampleErrors = new Set<BridgeErrorCode>([
  'hostNotFound', 'hostForbidden', 'hostStartFailed', 'hostExited', 'nativeMessagingFailed',
  'timeout', 'missingResponse', 'protocolMismatch', 'hostRejected', 'storageFailure',
]);

export function sampleFrom(value: unknown): Sample | undefined {
  if (typeof value !== 'object' || value === null) return;
  const sample = value as Sample;
  if (!samples.has(sample.parser) || !['idle', 'saved', 'failed'].includes(sample.sync)) return;
  const punchDiagnostic = sanitizePunchDiagnostic(sample.punchDiagnostic);
  return {
    parser: sample.parser,
    sync: sample.sync,
    ...(punchDiagnostic ? { punchDiagnostic } : {}),
    ...(sampleErrors.has(sample.error as BridgeErrorCode) ? { error: sample.error } : {}),
    ...(typeof sample.documentStartedAt === 'number' && Number.isFinite(sample.documentStartedAt)
      ? { documentStartedAt: sample.documentStartedAt } : {}),
    ...(sample.calendarDiagnostic && calendarDiagnosticCodes.includes(sample.calendarDiagnostic)
      ? { calendarDiagnostic: sample.calendarDiagnostic } : {}),
  };
}

export function nativeError(reason: unknown): BridgeErrorCode {
  const message = reason instanceof Error ? reason.message : '';
  if (/not found/i.test(message)) return 'hostNotFound';
  if (/forbidden|not allowed/i.test(message)) return 'hostForbidden';
  if (/failed to start/i.test(message)) return 'hostStartFailed';
  if (/exited|pipe.*closed|disconnected/i.test(message)) return 'hostExited';
  return 'nativeMessagingFailed';
}

export function withDeadline<T>(operation: Promise<T>, duration: number): Promise<T> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new BridgeFailure('timeout')), duration);
    void operation.then(
      value => { clearTimeout(timer); resolve(value); },
      error => { clearTimeout(timer); reject(error); },
    );
  });
}

export class BridgeFailure extends Error {
  constructor(readonly code: BridgeErrorCode) { super(code); }
}

export interface Pong {
  ok: boolean;
  type: 'PONG';
  requestId: string;
  schemaVersion: 1;
  error?: 'storageFailure';
  refreshRequestedAt?: number;
  refreshRequestID?: string;
  testID?: string;
}

export function requirePong(reply: unknown, id: string): Pong {
  if (reply == null) throw new BridgeFailure('missingResponse');
  if (typeof reply !== 'object') throw new BridgeFailure('protocolMismatch');
  const pong = reply as Pong;
  if (pong.type !== 'PONG' || typeof pong.requestId !== 'string' || pong.requestId.toLowerCase() !== id.toLowerCase()
      || pong.schemaVersion !== 1 || (pong.ok !== true && (pong.ok !== false || pong.error !== 'storageFailure'))) {
    throw new BridgeFailure('protocolMismatch');
  }
  return pong;
}
