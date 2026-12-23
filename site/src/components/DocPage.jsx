import { pageUrl, SLUGS, sourceUrl } from '../site.js';
import Navigation from './Navigation.jsx';

export default function DocPage({ page, pages }) {
  const position = SLUGS.indexOf(page.slug);
  const [previous, next] = [SLUGS[position - 1], SLUGS[position + 1]];

  return (
    <div className="docs">
      <aside className="sidebar">
        <Navigation pages={pages} current={page.slug} label="Documentation" />
      </aside>
      <main id="content" tabIndex={-1}>
        <article className="prose">
          <h1>{page.title}</h1>
          <p className="lead">{page.description}</p>
          <div dangerouslySetInnerHTML={{ __html: page.html }} />
        </article>
        <nav className="pager" aria-label="Previous and next page">
          {previous && (
            <a rel="prev" href={pageUrl(previous)}>
              <span>Previous</span> {pages.get(previous).nav}
            </a>
          )}
          {next && (
            <a rel="next" href={pageUrl(next)}>
              <span>Next</span> {pages.get(next).nav}
            </a>
          )}
        </nav>
        <p className="edit">
          <a href={sourceUrl(`site/src/pages/${page.slug}.md`)}>Edit this page on GitHub</a>
        </p>
      </main>
    </div>
  );
}
