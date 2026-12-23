import { NAV, pageUrl } from '../site.js';

// Rendered twice: in the sidebar (wide screens) and in the header menu (narrow ones)
export default function Navigation({ pages, current, label }) {
  return (
    <nav className="nav" aria-label={label}>
      {NAV.map((group) => (
        <section key={group.title}>
          <p className="nav-group">{group.title}</p>
          <ul>
            {group.slugs.map((slug) => (
              <li key={slug} className={slug.includes('/') ? 'nested' : undefined}>
                <a href={pageUrl(slug)} aria-current={slug === current ? 'page' : undefined}>
                  {pages.get(slug).nav}
                </a>
                {slug === current && <PageSections sections={pages.get(slug).sections} />}
              </li>
            ))}
          </ul>
        </section>
      ))}
    </nav>
  );
}

function PageSections({ sections }) {
  return (
    <ul className="nav-sections">
      {sections
        .filter((section) => section.depth === 2)
        .map((section) => (
          <li key={section.id}>
            <a href={`#${section.id}`}>{section.title}</a>
          </li>
        ))}
    </ul>
  );
}
