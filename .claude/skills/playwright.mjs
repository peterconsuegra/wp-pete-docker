// Playwright for the skills' browser tools: from PLAYWRIGHT_DIR if it is set, else wherever Node
// finds it for the current folder or for this one.
import { createRequire } from 'node:module';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

function folder() {
  if (process.env.PLAYWRIGHT_DIR) return process.env.PLAYWRIGHT_DIR;
  for (const from of [path.join(process.cwd(), 'here.js'), import.meta.url]) {
    try { return path.dirname(createRequire(from).resolve('playwright/package.json')); } catch { /* try the next one */ }
  }
  console.error('Playwright is not installed. Install it in this folder:\n'
    + '  npm install playwright && npx playwright install chromium\n'
    + 'or set PLAYWRIGHT_DIR to an existing node_modules/playwright folder.');
  process.exit(1);
}

export const { chromium } = await import(pathToFileURL(path.join(folder(), 'index.mjs')));
