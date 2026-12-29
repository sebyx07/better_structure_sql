import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path/posix';
import { describe, expect, it, vi } from 'vitest';
import { BASE, MOVED, PAGES, REPO_URL, SITE_URL, SLUGS } from '../src/site.js';
import { parsePage } from '../src/markdown.jsx';
import { LEGACY_HASH_REDIRECT } from '../src/pages/Home.jsx';
import { documents, files, parse, sources } from './site.js';

const documentAt = new Map(documents);

// /better_structure_sql/ci/ => ci/index.html
const fileOf = (path) => path.slice(BASE.length + 1).replace(/(^|\/)$/, '$1index.html');

// The anchors GitHub gives the headings of a Markdown file. The # of a comment in a code block is none
const headingsOf = (file) => {
  const seen = new Map();
  const prose = readFileSync(file, 'utf8').replace(/^ *```[\s\S]*?^ *```/gm, '');
  return [...prose.matchAll(/^#+ (.+)$/gm)].map(([, title]) => {
    const anchor = title
      .toLowerCase()
      .replace(/[^\w\s-]/g, '')
      .replaceAll(' ', '-');
    const count = seen.get(anchor) ?? 0;
    seen.set(anchor, count + 1);
    return count ? `${anchor}-${count}` : anchor;
  });
};

describe.each(documents)('%s', (path, document) => {
  it('has one heading, a title and a description', () => {
    expect(document.querySelectorAll('h1')).toHaveLength(1);
    expect(document.querySelector('main').textContent.length).toBeGreaterThan(100);
    expect(document.title).not.toBe('');
    expect(document.querySelector('meta[name=description]').content).not.toBe('');
  });

  it('never skips a heading level', () => {
    const levels = [...document.querySelectorAll('h1, h2, h3')].map(({ tagName }) =>
      Number(tagName[1]),
    );
    levels.slice(1).forEach((level, index) => expect(level - levels[index]).toBeLessThan(2));
  });

  // A phone hides the text next to the icons
  it('names every button of the header', () => {
    const buttons = [...document.querySelectorAll('header :is(button, summary)')];
    expect(buttons).toHaveLength(3);
    buttons.forEach((button) => expect(button.getAttribute('aria-label')).toBeTruthy());
  });

  it('links only to pages, headings and files that exist', () => {
    const links = [...document.querySelectorAll('a[href]')].map((link) =>
      link.getAttribute('href'),
    );
    const broken = links.filter((href) => {
      const [target, anchor] = href.split('#');
      if (target.startsWith(`${REPO_URL}/blob/main/`)) {
        const file = `../${target.slice(`${REPO_URL}/blob/main/`.length)}`;
        return !existsSync(file) || (Boolean(anchor) && !headingsOf(file).includes(anchor));
      }
      if (href.startsWith('https://')) return false;

      // A relative address resolves below the open page, not to the page it names
      if (target !== '' && !target.startsWith(`${BASE}/`)) return true;
      const file = target === '' ? path : fileOf(target);
      if (!files.has(file)) return true;
      return Boolean(anchor) && !documentAt.get(file).getElementById(anchor);
    });
    expect(broken).toEqual([]);
  });
});

// What the site had when it was written apart from docs/
const FORMER_ADDRESSES = [
  '',
  'getting-started/',
  'compare/',
  'upgrading/',
  'multi-file/',
  'ci/',
  'schema-versions/',
  'web-ui/',
  'configuration/',
  'tasks/',
  'databases/',
  'databases/postgresql/',
  'databases/mysql/',
  'databases/sqlite/',
  'troubleshooting/',
];

it.each(FORMER_ADDRESSES)('still answers at /%s', (address) => {
  expect(files.has(`${address}index.html`)).toBe(true);
  if (address) expect(files.has(`${address.slice(0, -1)}.md`)).toBe(true);
});

it.each(Object.entries(MOVED))('leads /%s/ to %s', (from, to) => {
  const [page, anchor] = to.split('/#');
  expect(documentAt.get(`${page}/index.html`).getElementById(anchor)).not.toBeNull();

  const moved = parse(files.get(`${from}/index.html`));
  expect(moved.querySelector('meta[http-equiv=refresh]').content).toBe(`0; url=${SITE_URL}/${to}`);
  expect(moved.querySelector('link[rel=canonical]').href).toBe(`${SITE_URL}/${to}`);
  expect(moved.querySelector('a').href).toBe(`${SITE_URL}/${to}`);
  expect(files.get(`${from}.md`)).toContain(`${SITE_URL}/${page}.md`);
});

describe('docs/ on GitHub', () => {
  const docs = readdirSync('../docs', { recursive: true }).filter((file) => file.endsWith('.md'));

  it.each([...docs.map((file) => `docs/${file}`), 'README.md'])('%s has no dead link', (file) => {
    const text = readFileSync(`../${file}`, 'utf8').replace(/^ *```[\s\S]*?^ *```/gm, '');
    const links = [...text.matchAll(/\]\((?!https?:|mailto:)([^)#\s]*)(?:#([^)\s]+))?\)/g)];
    const broken = links.filter(([, target, anchor]) => {
      const path = target ? join('..', dirname(file), target) : `../${file}`;
      return !existsSync(path) || (Boolean(anchor) && !headingsOf(path).includes(anchor));
    });
    expect(broken.map(([link]) => link)).toEqual([]);
  });

  it.each(PAGES)('$file has nothing that only the site understands', ({ file }) => {
    const text = readFileSync(`../docs/${file}`, 'utf8');
    expect(text).toMatch(/^# /);
    expect(text).not.toContain('<!--');
    // Links from the root of the site, and captions behind the language of a code block
    expect(text).not.toMatch(/\]\(\//);
    expect(text).not.toMatch(/^ *```\w+ \S/m);
  });

  it('has the same anchors as the site', () => {
    PAGES.forEach(({ slug, file }) => {
      const headings = [...documentAt.get(`${slug}/index.html`).querySelectorAll('h2, h3')];
      expect(headings.map(({ id }) => id)).toEqual(headingsOf(`../docs/${file}`).slice(1));
    });
  });
});

it('marks the open page in the navigation', () => {
  const current = documentAt.get('ci/index.html').querySelectorAll('[aria-current=page]');
  expect([...current].map((link) => link.getAttribute('href'))).toEqual([
    `${BASE}/ci/`,
    `${BASE}/ci/`,
  ]);
});

it('gives every page its own title, description and canonical address', () => {
  const pages = documents.filter(([path]) => path !== '404.html').map(([, document]) => document);
  const canonical = pages.map((document) => document.querySelector('link[rel=canonical]').href);

  expect(new Set(pages.map((document) => document.title)).size).toBe(SLUGS.length + 1);
  expect(
    new Set(pages.map((document) => document.querySelector('meta[name=description]').content)).size,
  ).toBe(SLUGS.length + 1);
  expect(canonical).toEqual(
    ['', ...SLUGS].map((slug) => (slug ? `${SITE_URL}/${slug}/` : `${SITE_URL}/`)),
  );
});

it('keeps the not-found page out of search engines', () => {
  const document = documentAt.get('404.html');
  expect(document.querySelector('meta[name=robots]').content).toBe('noindex');
  expect(document.querySelector('link[rel=canonical]')).toBeNull();
});

it('lists every page in the sitemap', () => {
  const sitemap = files.get('sitemap.xml');
  const locations = [...sitemap.matchAll(/<loc>(.+?)<\/loc>/g)].map((match) => match[1]);
  expect(locations).toEqual(
    ['', ...SLUGS].map((slug) => (slug ? `${SITE_URL}/${slug}/` : `${SITE_URL}/`)),
  );
});

it('serves the llms.txt of the repository with a link to every Markdown page', () => {
  const llms = files.get('llms.txt');
  expect(llms.startsWith(sources.llms.trimEnd())).toBe(true);
  SLUGS.forEach((slug) => expect(llms).toContain(`](${SITE_URL}/${slug}.md)`));
});

it('links Markdown copies to each other', () => {
  const copy = files.get('getting-started.md');
  expect(copy).toMatch(/^# Getting started\n/);
  expect(copy).toContain(`](${SITE_URL}/configuration.md)`);
  files.forEach((content, path) => {
    if (path.endsWith('.md')) expect(content).not.toContain('](/');
  });
});

it('shows HTML in a page as text', () => {
  const page = parsePage({ slug: 'page', file: 'page.md' }, '# T\n\ndb/<name>.sql\n\n<b>x</b>\n');
  expect(page.html).toContain('db/&lt;name&gt;.sql');
  expect(page.html).toContain('&lt;b&gt;x&lt;/b&gt;');
});

// They were behind #/ on the one page that the site had
it.each([
  ['#/', '/'],
  ['#/install', '/getting-started/'],
  ['#/quick-start/', '/getting-started/'],
  ['#/features', '/databases/'],
  ['#/databases/mysql', '/databases/mysql/'],
])('leads the old address %s to %s', (hash, path) => {
  const replace = vi.fn();
  expect(files.get('index.html')).toContain(LEGACY_HASH_REDIRECT);
  new Function('location', LEGACY_HASH_REDIRECT)({ hash, replace });
  expect(replace).toHaveBeenCalledWith(BASE + path);
  expect(files.has(fileOf(BASE + path))).toBe(true);
});

it('shows the version of the gem, and no prerelease', () => {
  const [, inSource] = readFileSync('../lib/better_structure_sql/version.rb', 'utf8').match(
    /VERSION = '([^']+)'/,
  );
  expect(sources.version).toMatch(/^\d+\.\d+\.\d+$/);
  if (!/[a-z]/.test(inSource)) expect(sources.version).toBe(inSource);
  expect(documentAt.get('index.html').querySelector('footer').textContent).toContain(
    `better_structure_sql ${sources.version}`,
  );
});
