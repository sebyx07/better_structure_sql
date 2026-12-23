import { readFileSync } from 'node:fs';
import { SLUGS } from '../src/site.js';

const read = (path) => readFileSync(path, 'utf8');

// From the gem's source, so the site never shows a stale version
function gemVersion() {
  const path = '../lib/better_structure_sql/version.rb';
  const match = read(path).match(/VERSION = '([^']+)'/);
  if (!match) throw new Error(`No VERSION in ${path}`);
  return match[1];
}

// Everything the renderer needs from disk. Like npm scripts, it runs in site/.
export function readSources() {
  return {
    version: gemVersion(),
    llms: read('../llms.txt'),
    markdown: Object.fromEntries(SLUGS.map((slug) => [slug, read(`src/pages/${slug}.md`)])),
    samples: {
      pgDump: read('src/samples/pg_dump.sql'),
      gem: read('src/samples/better_structure_sql.sql'),
    },
  };
}
