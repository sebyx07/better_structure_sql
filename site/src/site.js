export const BASE = '/better_structure_sql';
export const SITE_URL = `https://sebyx07.github.io${BASE}`;
export const SITE_NAME = 'BetterStructureSql';
export const REPO_URL = 'https://github.com/sebyx07/better_structure_sql';
export const GEM_URL = 'https://rubygems.org/gems/better_structure_sql';

// Menu order. A page has the address /<slug>/ and shows one file of docs/, which GitHub shows as
// well: edit it there. What only the site needs is here.
export const NAV = [
  {
    title: 'Start',
    pages: [
      {
        slug: 'getting-started',
        file: 'installation.md',
        title: 'Getting started',
        description:
          'Install the gem, let Rails write its schema dump with it, and commit the result.',
      },
      {
        slug: 'compare',
        file: 'compare.md',
        title: 'Compared with pg_dump and schema.rb',
        nav: 'Compare',
        description: 'What changes when you switch, and when you should not.',
      },
      {
        slug: 'from-schema-rb',
        file: 'migration-guides/from-schema-rb-to-structure-sql.md',
        title: 'From schema.rb to structure.sql',
        nav: 'From schema.rb',
        description: 'Move a Rails app from schema.rb to a SQL dump, and back.',
      },
      {
        slug: 'upgrading',
        file: 'upgrading.md',
        title: 'Upgrading',
        description: 'What to expect in your dump and your settings when you update the gem.',
      },
    ],
  },
  {
    title: 'Guides',
    pages: [
      {
        slug: 'ci',
        file: 'guides/drift-check.md',
        title: 'Drift check in CI',
        description: 'Fail the build when the committed dump and the migrations disagree.',
      },
      {
        slug: 'multi-file',
        file: 'features/multi-file-output.md',
        title: 'Multi-file layouts',
        description: 'Write the dump as a directory: files of a fixed size, or one per object.',
      },
      {
        slug: 'merging',
        file: 'guides/large-schemas.md',
        title: 'Large schemas and merge conflicts',
        nav: 'Merge conflicts',
        description:
          'What the conflict in a schema dump is for, how to resolve it, a git merge driver for one file, and one file per object.',
      },
      {
        slug: 'schema-versions',
        file: 'schema_versions.md',
        title: 'Schema versions',
        description:
          'Keep a history of the schema in the database, and compare any two points of it.',
      },
      {
        slug: 'web-ui',
        file: 'features/web-ui.md',
        title: 'Web UI',
        description: 'Browse, compare and download stored schema versions in the browser.',
      },
    ],
  },
  {
    title: 'Reference',
    pages: [
      {
        slug: 'configuration',
        file: 'configuration.md',
        title: 'Configuration',
        description: 'Every option, its default and what it changes.',
      },
      {
        slug: 'tasks',
        file: 'usage.md',
        title: 'Tasks, Ruby API and events',
        nav: 'Tasks and Ruby API',
        description: 'What each rake task does, what it needs and how it exits.',
      },
      {
        slug: 'databases',
        file: 'features/multi-database.md',
        title: 'What is dumped',
        description: 'Every object type on PostgreSQL, MySQL, MariaDB and SQLite.',
      },
      {
        slug: 'known-limits',
        file: 'known-limits.md',
        title: 'Known limits',
        description: 'What a dump leaves out on purpose, and the few cases that do not work.',
      },
      {
        slug: 'versioning',
        file: 'versioning.md',
        title: 'Versioning',
        description: 'What a version number promises, and what can change at any time.',
      },
    ],
  },
  {
    title: 'Help',
    pages: [
      {
        slug: 'troubleshooting',
        file: 'troubleshooting.md',
        title: 'Troubleshooting',
        description: 'Messages you may see, what causes them and what to do.',
      },
    ],
  },
];

export const PAGES = NAV.flatMap((group) => group.pages);
export const SLUGS = PAGES.map(({ slug }) => slug);

// Addresses that pages had before, and where their content is now
export const MOVED = {
  'databases/postgresql': 'databases/#postgresql',
  'databases/mysql': 'databases/#mysql-and-mariadb',
  'databases/sqlite': 'databases/#sqlite',
};

export const pageUrl = (slug) => (slug ? `${BASE}/${slug}/` : `${BASE}/`);
export const sourceUrl = (path) => `${REPO_URL}/blob/main/${path}`;
