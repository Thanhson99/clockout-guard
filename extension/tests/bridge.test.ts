import { afterEach, expect, test, vi } from 'vitest';
import { nativeError, requirePong, sampleFrom, withDeadline } from '../src/shared/bridge';

afterEach(() => vi.useRealTimers());

test('only a correlated, versioned native response acknowledges a ping', () => {
  const id = '1bf4fd89-ed00-4363-b89d-6e59c309f112';
  const response = { ok: true, type: 'PONG', requestId: id.toUpperCase(), schemaVersion: 1 };
  expect(requirePong(response, id)).toEqual(response);
  expect(() => requirePong(undefined, id)).toThrow('missingResponse');
  expect(() => requirePong({ ...response, requestId: 'other' }, id)).toThrow('protocolMismatch');
  expect(() => requirePong({ ...response, schemaVersion: 2 }, id)).toThrow('protocolMismatch');
});

test('a request which never resolves has a bounded timeout', async () => {
  vi.useFakeTimers();
  const pending = expect(withDeadline(new Promise(() => {}), 2500)).rejects.toThrow('timeout');
  await vi.advanceTimersByTimeAsync(2500);
  await pending;
});

test('forwarded samples and native errors exclude arbitrary values and messages', () => {
  const sample = { parser: 'parsed', sync: 'failed', error: 'storageFailure' };
  expect(sampleFrom({ ...sample, confidential: 'fixture' })).toEqual(sample);
  expect(sampleFrom({ ...sample, error: 'confidential fixture' })).toEqual({ parser: 'parsed', sync: 'failed' });
  expect(sampleFrom(true)).toBeUndefined();
  expect(nativeError(new Error('Specified native messaging host not found'))).toBe('hostNotFound');
  expect(nativeError(new Error('Native host has exited'))).toBe('hostExited');
});
