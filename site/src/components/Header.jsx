import { pageUrl, REPO_URL } from '../site.js';
import Navigation from './Navigation.jsx';

const Icon = ({ path, children }) => (
  <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true">
    <path d={path} />
    {children}
  </svg>
);

const SEARCH = 'M10.5 4a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13ZM15.5 15.5 21 21';
const THEME = 'M12 3a9 9 0 1 0 0 18V3Z';
const MENU = 'M3 6h18M3 12h18M3 18h18';

// Search and theme need JavaScript: hidden until the client script shows them
export default function Header({ pages, current }) {
  return (
    <header className="header">
      <a className="brand" href={pageUrl('')}>
        <span aria-hidden="true">+</span>better_structure_sql
      </a>
      <div className="header-actions">
        <button
          type="button"
          id="search-open"
          className="search-open"
          aria-label="Search"
          aria-keyshortcuts="/ Control+K Meta+K"
          hidden
        >
          <Icon path={SEARCH} />
          <span>Search</span>
          <kbd>/</kbd>
        </button>
        <button
          type="button"
          id="theme-toggle"
          aria-label="Switch between light and dark theme"
          hidden
        >
          <Icon path={THEME}>
            <circle cx="12" cy="12" r="9" />
          </Icon>
        </button>
        <a className="github" href={REPO_URL}>
          GitHub
        </a>
        <details className="menu">
          <summary aria-label="Menu">
            <Icon path={MENU} />
          </summary>
          <Navigation pages={pages} current={current} label="Menu" />
        </details>
      </div>
    </header>
  );
}
