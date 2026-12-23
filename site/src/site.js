export const BASE = '/better_structure_sql';
export const SITE_URL = `https://sebyx07.github.io${BASE}`;
export const SITE_NAME = 'BetterStructureSql';
export const REPO_URL = 'https://github.com/sebyx07/better_structure_sql';
export const GEM_URL = 'https://rubygems.org/gems/better_structure_sql';

// Sidebar order. A slug is the URL (/<slug>/) and the source file (src/pages/<slug>.md).
export const NAV = [
  { title: 'Start', slugs: ['getting-started', 'compare', 'upgrading'] },
  { title: 'Guides', slugs: ['multi-file', 'ci', 'schema-versions', 'web-ui'] },
  {
    title: 'Reference',
    slugs: [
      'configuration',
      'tasks',
      'databases',
      'databases/postgresql',
      'databases/mysql',
      'databases/sqlite',
    ],
  },
  { title: 'Help', slugs: ['troubleshooting'] },
];

export const SLUGS = NAV.flatMap((group) => group.slugs);

export const pageUrl = (slug) => (slug ? `${BASE}/${slug}/` : `${BASE}/`);
export const sourceUrl = (path) => `${REPO_URL}/blob/main/${path}`;
