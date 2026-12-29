import { createServer } from 'node:http';
import { existsSync, readFileSync, watch } from 'node:fs';
import { extname, join, normalize } from 'node:path';
import { BASE } from '../src/site.js';
import { build } from './build.js';

const PORT = 3000;
const TYPES = {
  '.css': 'text/css',
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript',
  '.json': 'application/json',
  '.md': 'text/markdown; charset=utf-8',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.txt': 'text/plain; charset=utf-8',
  '.woff2': 'font/woff2',
};

// Serves dist/ the way GitHub Pages does: under the base path, 404.html for anything unknown
function respond(request, response) {
  const { pathname } = new URL(request.url, 'http://localhost');
  if (pathname === '/') return response.writeHead(302, { location: `${BASE}/` }).end();

  const relative = normalize(pathname).replace(BASE, '');
  const file = join('dist', relative.endsWith('/') ? `${relative}index.html` : relative);
  const found = pathname.startsWith(`${BASE}/`) && extname(file) && existsSync(file);
  const served = found ? file : 'dist/404.html';
  response.writeHead(found ? 200 : 404, { 'content-type': TYPES[extname(served)] ?? '' });
  return response.end(readFileSync(served));
}

let rebuild;
function scheduleBuild() {
  clearTimeout(rebuild);
  rebuild = setTimeout(() => {
    build().then(
      () => console.log('Rebuilt'),
      (error) => console.error(error.message),
    );
  }, 100);
}

await build();
['src', 'public', '../docs'].forEach((dir) => watch(dir, { recursive: true }, scheduleBuild));
createServer(respond).listen(PORT, '127.0.0.1', () => {
  console.log(`http://127.0.0.1:${PORT}${BASE}/ (rebuilds on change, reload the page yourself)`);
});
