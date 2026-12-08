import { build } from 'esbuild';
import { mkdir, writeFile } from 'node:fs/promises';

const { outputFiles } = await build({
  entryPoints: ['tools/base-probe.ts'],
  bundle: true,
  format: 'iife',
  globalName: 'ClockOutBaseProbe',
  write: false,
  target: 'chrome120',
});
await mkdir('../build', { recursive: true });
await writeFile('../build/base-dom-probe.js',
  `(() => { ${outputFiles[0].text}\nreturn JSON.stringify(ClockOutBaseProbe.inspectBase()); })();\n`);
