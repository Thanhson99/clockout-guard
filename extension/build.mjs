import { build } from 'esbuild';
import { copyFile } from 'node:fs/promises';

await build({
  entryPoints: ['src/background.ts', 'src/content.ts', 'src/diagnostics.ts'],
  outdir: 'dist',
  bundle: true,
  target: 'chrome120',
  format: 'iife',
});
await copyFile('manifest.json', 'dist/manifest.json');
await copyFile('diagnostics.html', 'dist/diagnostics.html');
