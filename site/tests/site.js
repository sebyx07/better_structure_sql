import { Window } from 'happy-dom';
import { readSources } from '../scripts/sources.js';
import { renderSite } from '../src/render.jsx';
import { BASE } from '../src/site.js';

// What scripts/build.js gets from esbuild, without running it
const assets = {
  css: '',
  script: `${BASE}/assets/main.js`,
  fonts: [],
  searchIndex: `${BASE}/assets/search.json`,
};

export const sources = readSources();
export const files = new Map(renderSite({ sources, assets }));

const isPage = ([path, content]) =>
  path.endsWith('.html') && !content.includes('http-equiv="refresh"');

export function parse(html) {
  const window = new Window();
  return new window.DOMParser().parseFromString(html, 'text/html');
}

// [path, document] of every HTML page, without the ones that only say where a page has moved
export const documents = [...files].filter(isPage).map(([path, html]) => [path, parse(html)]);
