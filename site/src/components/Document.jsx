import { BASE, pageUrl, SITE_NAME, SITE_URL } from '../site.js';
import Footer from './Footer.jsx';
import Header from './Header.jsx';

// Before first paint, so a stored theme never flashes the other one
const APPLY_THEME = `try{const t=localStorage.getItem('theme');if(t)document.documentElement.dataset.theme=t}catch{}`;

// Hovering a link prerenders the page behind it (browsers without support ignore this)
const SPECULATION_RULES = JSON.stringify({
  prerender: [{ where: { href_matches: `${BASE}/*/` }, eagerness: 'moderate' }],
});

const Script = ({ code, ...props }) => (
  <script {...props} dangerouslySetInnerHTML={{ __html: code }} />
);

// One complete HTML document. The CSS is inlined: a page paints after a single request.
export default function Document({ page, pages, assets, version, headScript, children }) {
  const url = SITE_URL + pageUrl(page.slug).slice(BASE.length);
  const title = page.slug === '' ? page.title : `${page.title} | ${SITE_NAME}`;

  return (
    <html lang="en">
      <head>
        <meta charSet="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{title}</title>
        <meta name="description" content={page.description} />
        {page.noindex ? (
          <meta name="robots" content="noindex" />
        ) : (
          <>
            <link rel="canonical" href={url} />
            <meta property="og:url" content={url} />
          </>
        )}
        <meta property="og:type" content="website" />
        <meta property="og:site_name" content={SITE_NAME} />
        <meta property="og:title" content={page.title} />
        <meta property="og:description" content={page.description} />
        <meta property="og:image" content={`${SITE_URL}/og.png`} />
        <meta property="og:image:width" content="1200" />
        <meta property="og:image:height" content="630" />
        <meta
          property="og:image:alt"
          content="Schema dumps that only change when your schema does"
        />
        <meta name="twitter:card" content="summary_large_image" />
        <meta name="color-scheme" content="light dark" />
        <link rel="icon" href={`${BASE}/favicon.ico`} sizes="32x32" />
        <link rel="icon" href={`${BASE}/favicon.svg`} type="image/svg+xml" />
        <link rel="apple-touch-icon" href={`${BASE}/apple-touch-icon.png`} />
        {page.body && (
          <link rel="alternate" type="text/markdown" href={`${BASE}/${page.slug}.md`} />
        )}
        {assets.fonts.map((href) => (
          <link key={href} rel="preload" href={href} as="font" type="font/woff2" crossOrigin="" />
        ))}
        <Script code={(headScript ?? '') + APPLY_THEME} />
        <style dangerouslySetInnerHTML={{ __html: assets.css }} />
        <script type="module" src={assets.script} />
        <Script type="speculationrules" code={SPECULATION_RULES} />
      </head>
      <body>
        <a className="skip" href="#content">
          Skip to content
        </a>
        <Header pages={pages} current={page.slug} />
        {children}
        <Footer version={version} />
        <dialog id="search" aria-label="Search the documentation" data-index={assets.searchIndex}>
          <div className="search-bar">
            <input type="search" aria-label="Search" placeholder="Search options, tasks, errors" />
            <button type="button">Close</button>
          </div>
          <p role="status" />
          <ul />
        </dialog>
      </body>
    </html>
  );
}
