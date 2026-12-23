import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { dirname, join } from 'node:path';
import { pathToFileURL } from 'node:url';
import * as esbuild from 'esbuild';
import { BASE } from '../src/site.js';
import { readSources } from './sources.js';

const OUT_DIR = 'dist';
const RENDERER = 'node_modules/.cache/site/render.mjs';
// The browser downloads these with every page, so they must travel with their licence
const FONT_LICENSES = ['@fontsource-variable/ibm-plex-sans', '@fontsource/ibm-plex-mono'];

// The browser side: the client script, and the stylesheet with its fonts
async function bundleAssets() {
  const { outputFiles } = await esbuild.build({
    entryPoints: ['src/client/main.js', 'src/styles/main.css'],
    bundle: true,
    minify: true,
    format: 'esm',
    target: 'es2022',
    outdir: join(OUT_DIR, 'assets'),
    entryNames: '[name]-[hash]',
    assetNames: '[name]-[hash]',
    publicPath: `${BASE}/assets`,
    loader: { '.woff2': 'file' },
    write: false,
  });
  const files = outputFiles.map(({ path, contents, text }) => ({
    name: path.slice(path.lastIndexOf('/') + 1),
    contents,
    text,
  }));
  const named = (extension) => files.filter(({ name }) => name.endsWith(extension));

  const [css] = named('.css');
  return {
    bundled: files
      .filter((file) => file !== css)
      .map(({ name, contents }) => [`assets/${name}`, contents]),
    assets: {
      css: css.text.trim(),
      script: `${BASE}/assets/${named('.js')[0].name}`,
      fonts: named('.woff2').map(({ name }) => `${BASE}/assets/${name}`),
    },
  };
}

// The pages are JSX, which Node cannot import: bundle the renderer first
async function loadRenderer() {
  await esbuild.build({
    entryPoints: ['src/render.jsx'],
    bundle: true,
    platform: 'node',
    format: 'esm',
    packages: 'external',
    jsx: 'automatic',
    outfile: RENDERER,
  });
  return import(`${pathToFileURL(RENDERER)}?${Date.now()}`);
}

function write(path, content) {
  const target = join(OUT_DIR, path);
  mkdirSync(dirname(target), { recursive: true });
  writeFileSync(target, content);
}

export async function build() {
  const sources = readSources();
  const digest = createHash('sha256').update(JSON.stringify(sources)).digest('hex').slice(0, 8);
  const { bundled, assets } = await bundleAssets();
  const { renderSite } = await loadRenderer();
  const searchIndex = `${BASE}/assets/search-${digest}.json`;
  const files = renderSite({ sources, assets: { ...assets, searchIndex } });

  // Last, and without a pause: a page with a mistake leaves the site that is there, which the
  // development server goes on serving
  rmSync(OUT_DIR, { recursive: true, force: true });
  [...bundled, ...files].forEach(([path, content]) => write(path, content));

  cpSync('public', OUT_DIR, { recursive: true });
  FONT_LICENSES.forEach((name) => {
    write(
      `assets/LICENSE-${name.split('/')[1]}.txt`,
      readFileSync(`node_modules/${name}/LICENSE`, 'utf8'),
    );
  });
  // GitHub Pages must not run the output through Jekyll
  write('.nojekyll', '');

  return files.length;
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  console.log(`Wrote ${await build()} generated files to ${OUT_DIR}/`);
}
