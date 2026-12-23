import { pageUrl } from '../site.js';

export const page = {
  slug: '404',
  title: 'Page not found',
  description: 'This page does not exist.',
  noindex: true,
};

export default function NotFound() {
  return (
    <main id="content" className="not-found" tabIndex={-1}>
      <h1>Page not found</h1>
      <p>Nothing is published at this address. The menu lists every page, or start here:</p>
      <ul>
        <li>
          <a href={pageUrl('')}>Home</a>
        </li>
        <li>
          <a href={pageUrl('getting-started')}>Getting started</a>
        </li>
        <li>
          <a href={pageUrl('configuration')}>Configuration</a>
        </li>
      </ul>
    </main>
  );
}
