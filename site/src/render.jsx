import { renderToStaticMarkup } from 'react-dom/server';
import DocPage from './components/DocPage.jsx';
import Document from './components/Document.jsx';
import { parsePage } from './markdown.jsx';
import Home, { page as home, LEGACY_HASH_REDIRECT } from './pages/Home.jsx';
import NotFound, { page as notFound } from './pages/NotFound.jsx';
import { BASE, pageUrl, SITE_URL, SLUGS } from './site.js';

const absolute = (slug) => SITE_URL + pageUrl(slug).slice(BASE.length);

// Every generated file of the site as [path, content]. Pure: `sources` holds what was read from disk
// (scripts/sources.js), `assets` what esbuild bundled (scripts/build.js).
export function renderSite({ sources, assets }) {
  const { version, markdown, samples, llms } = sources;
  const pages = new Map(SLUGS.map((slug) => [slug, parsePage(slug, markdown[slug])]));
  const html = (page, body, props) =>
    '<!doctype html>' +
    renderToStaticMarkup(
      <Document page={page} pages={pages} assets={assets} version={version} {...props}>
        {body}
      </Document>,
    );

  return [
    ['index.html', html(home, <Home samples={samples} />, { headScript: LEGACY_HASH_REDIRECT })],
    // GitHub Pages answers any unknown path with this file
    ['404.html', html(notFound, <NotFound />)],
    ...[...pages.values()].flatMap((page) => [
      [`${page.slug}/index.html`, html(page, <DocPage page={page} pages={pages} />)],
      [`${page.slug}.md`, markdownCopy(page)],
    ]),
    [assets.searchIndex.slice(BASE.length + 1), searchIndex(pages)],
    ['sitemap.xml', sitemap()],
    ['llms.txt', llmsTxt(llms, pages)],
  ];
}

// The page source for coding agents: links lead to the other Markdown copies
function markdownCopy({ title, description, body }) {
  const linked = body
    .replace(/\]\(\/([\w/-]+)\/(#[\w-]+)?\)/g, `](${SITE_URL}/$1.md)`)
    .replaceAll('](/)', `](${SITE_URL}/)`);
  return `# ${title}\n\n> ${description}\n${linked}`;
}

function searchIndex(pages) {
  const entries = [...pages.values()].flatMap((page) => [
    { url: pageUrl(page.slug), page: page.title, title: '', text: page.description },
    ...page.sections.map(({ id, title, text }) => ({
      url: `${pageUrl(page.slug)}#${id}`,
      page: page.title,
      title,
      text,
    })),
  ]);
  return JSON.stringify(entries);
}

function sitemap() {
  const urls = ['', ...SLUGS].map((slug) => `  <url><loc>${absolute(slug)}</loc></url>`);
  return `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${urls.join('\n')}
</urlset>
`;
}

// The repository's llms.txt, plus where each page's Markdown is
function llmsTxt(llms, pages) {
  const links = [...pages.values()].map(
    ({ slug, title, description }) => `- [${title}](${SITE_URL}/${slug}.md): ${description}`,
  );
  return `${llms.trimEnd()}\n\n## Site pages as Markdown\n\n${links.join('\n')}\n`;
}
