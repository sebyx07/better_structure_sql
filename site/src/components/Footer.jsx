import { GEM_URL, pageUrl, REPO_URL, sourceUrl } from '../site.js';

export default function Footer({ version }) {
  return (
    <footer className="footer">
      <p>
        better_structure_sql {version}, <a href={sourceUrl('LICENSE')}>MIT</a>. Maintained by{' '}
        <a href="https://developerz.ai">developerz.ai</a>.
      </p>
      <ul>
        <li>
          <a href={REPO_URL}>GitHub</a>
        </li>
        <li>
          <a href={GEM_URL}>RubyGems</a>
        </li>
        <li>
          <a href={sourceUrl('CHANGELOG.md')}>Changelog</a>
        </li>
        <li>
          <a href={`${REPO_URL}/issues`}>Issues</a>
        </li>
        <li>
          <a href={`${pageUrl('')}llms.txt`}>llms.txt</a>
        </li>
        <li>
          <a href="https://sebyx07.com/projects/better-structure-sql">sebyx07.com</a>
        </li>
      </ul>
    </footer>
  );
}
