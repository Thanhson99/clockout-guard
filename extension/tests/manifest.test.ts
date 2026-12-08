import { readFile } from 'node:fs/promises';
import { expect, test } from 'vitest';

test('the Base origin has an explicit, narrowly scoped host permission', async () => {
  const manifest = JSON.parse(await readFile(new URL('../manifest.json', import.meta.url), 'utf8'));
  expect(manifest.host_permissions).toEqual(['https://checkin.base.vn/*']);
  expect(manifest.permissions).toEqual(['alarms', 'nativeMessaging', 'storage', 'scripting']);
  expect(manifest.optional_permissions ?? []).not.toContain('tabs');
  expect(manifest.optional_host_permissions ?? []).toEqual([]);
  expect(manifest.content_scripts[0].matches).toContain('https://checkin.base.vn/me*');
});
