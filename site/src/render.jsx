import { renderToStaticMarkup } from 'react-dom/server';
import DocPage from './components/DocPage.jsx';
import Document from './components/Document.jsx';
import { parsePage } from './markdown.jsx';
import Home, { page as home, LEGACY_HASH_REDIRECT } from './pages/Home.jsx';
import NotFound, { page as notFound } from './pages/NotFound.jsx';
import { BASE, MOVED, PAGES, pageUrl, SITE_URL, SLUGS } from './site.js';

const absolute = (slug) => SITE_URL + pageUrl(slug).slice(BASE.length);

// Every generated file of the site as [path, content]. Pure: `sources` holds what was read from disk
// (scripts/sources.js), `assets` what esbuild bundled (scripts/build.js).
export function renderSite({ sources, assets }) {
  const { version, markdown, samples, llms } = sources;
  const pages = new Map(PAGES.map((page) => [page.slug, parsePage(page, markdown[page.slug])]));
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
    ...Object.entries(MOVED).flatMap(([from, to]) => [
      [`${from}/index.html`, movedPage(`${SITE_URL}/${to}`)],
      [`${from}.md`, `This page has moved: ${SITE_URL}/${to.replace(/\/#.*/, '.md')}\n`],
    ]),
    [assets.searchIndex.slice(BASE.length + 1), searchIndex(pages)],
    ['sitemap.xml', sitemap()],
    ['llms.txt', llmsTxt(llms, pages)],
  ];
}

// The page for coding agents: links lead to the other Markdown copies
function markdownCopy({ title, body }) {
  const linked = body.replace(/\]\(\/([\w/-]+)\/(#[\w-]+)?\)/g, `](${SITE_URL}/$1.md)`);
  return `# ${title}\n${linked}`;
}

// GitHub Pages cannot answer with a redirect
function movedPage(url) {
  return (
    '<!doctype html>' +
    renderToStaticMarkup(
      <html lang="en">
        <head>
          <meta charSet="utf-8" />
          <title>This page has moved</title>
          <link rel="canonical" href={url} />
          <meta httpEquiv="refresh" content={`0; url=${url}`} />
        </head>
        <body>
          <a href={url}>This page has moved</a>
        </body>
      </html>,
    )
  );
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
