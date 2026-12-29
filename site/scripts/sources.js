import { readFileSync } from 'node:fs';
import { PAGES } from '../src/site.js';

const read = (path) => readFileSync(path, 'utf8');

// What `bundle add` installs: the newest row of the changelog that is no prerelease (1.0.0.rc1)
function gemVersion() {
  const path = '../CHANGELOG.md';
  const match = read(path).match(/^\| \[(\d+\.\d+\.\d+)\]/m);
  if (!match) throw new Error(`No released version in ${path}`);
  return match[1];
}

// Everything the renderer needs from disk. Like npm scripts, it runs in site/.
export function readSources() {
  return {
    version: gemVersion(),
    llms: read('../llms.txt'),
    markdown: Object.fromEntries(PAGES.map(({ slug, file }) => [slug, read(`../docs/${file}`)])),
    samples: {
      pgDump: read('src/samples/pg_dump.sql'),
      gem: read('src/samples/better_structure_sql.sql'),
    },
  };
}
