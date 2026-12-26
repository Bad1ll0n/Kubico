// Abre a app web compilada num Chromium a sério e confirma que arranca: o primeiro ecrã aparece (o indicador de
// carregamento sai), sem violações da CSP, sem erros na consola e sem pedidos a outros domínios antes de se entrar
// (nada de Google Fonts nem de CDN do motor). O CI corre-o depois de `flutter build web --wasm` (QO-06).
//
//   npm install --prefix <pasta> playwright && npx --prefix <pasta> playwright install chromium
//   NODE_PATH=<pasta>/node_modules node tool/web_smoke.cjs build/web
'use strict';

const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require('playwright');

const root = path.resolve(process.argv[2] || 'build/web');
const types = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript',
  '.mjs': 'text/javascript',
  '.wasm': 'application/wasm',
  '.json': 'application/json',
  '.css': 'text/css',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.svg': 'image/svg+xml',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.bin': 'application/octet-stream',
};

// Um servidor simples, como o alojamento: os ficheiros da pasta e, para o resto, o index.html.
const server = http.createServer((request, response) => {
  const url = new URL(request.url, 'http://localhost');
  let file = path.join(root, decodeURIComponent(url.pathname));
  if (!file.startsWith(root) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
    file = path.join(root, 'index.html');
  }
  response.writeHead(200, { 'Content-Type': types[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(response);
});

async function main() {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${server.address().port}`;
  const browser = await chromium.launch();
  const problems = [];
  try {
    const page = await browser.newPage();
    page.on('console', (m) => {
      if (m.type() === 'error') problems.push(`consola: ${m.text()}`);
    });
    page.on('pageerror', (e) => problems.push(`página: ${e.message}`));
    page.on('request', (r) => {
      const url = new URL(r.url());
      if (!['http:', 'https:'].includes(url.protocol)) return;
      if (url.origin !== origin) problems.push(`pedido a outro domínio: ${url.origin}`);
    });
    await page.addInitScript(() => {
      document.addEventListener('securitypolicyviolation', (e) =>
        console.error(`CSP: ${e.violatedDirective} bloqueou ${e.blockedURI}`),
      );
    });

    await page.goto(origin, { waitUntil: 'load' });
    // O flutter_bootstrap.js tira o indicador no primeiro ecrã (evento flutter-first-frame).
    await page.waitForFunction(() => !document.getElementById('kubico-loading'), null, { timeout: 60000 });
    await page.waitForTimeout(2000);
    const renderer = await page.evaluate(() =>
      performance.getEntriesByType('resource').some((e) => e.name.endsWith('.wasm')) ? 'WebAssembly' : 'JavaScript',
    );
    console.log(`Primeiro ecrã em ${origin} (${renderer}).`);
  } finally {
    await browser.close();
    server.close();
  }

  if (problems.length > 0) {
    console.error(problems.join('\n'));
    process.exit(1);
  }
  console.log('Sem erros, sem violações da CSP e sem pedidos a outros domínios.');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
