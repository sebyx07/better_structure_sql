import CodeBlock from '../components/CodeBlock.jsx';
import { highlight } from '../highlight.js';
import { BASE, pageUrl, sourceUrl } from '../site.js';

export const page = {
  slug: '',
  title: 'BetterStructureSql: clean, deterministic structure.sql for Rails',
  description:
    'A Ruby gem that dumps a Rails database schema to clean SQL without pg_dump or mysqldump. The same schema gives the same bytes on every run and every machine. PostgreSQL, MySQL, MariaDB and SQLite.',
};

// Up to 0.3 the site was one page with routes behind #/. Links to them still exist.
const LEGACY_PAGES = {
  install: 'getting-started',
  'quick-start': 'getting-started',
  examples: 'getting-started',
  features: 'databases',
};
export const LEGACY_HASH_REDIRECT = `if(location.hash.startsWith('#/')){const p=location.hash.slice(2).replace(/\\/$/,'');location.replace('${BASE}/'+((${JSON.stringify(LEGACY_PAGES)})[p]??p)+(p?'/':''))};`;

const NEWER_CLIENT = ` SET idle_in_transaction_session_timeout = 0;
+SET transaction_timeout = 0;
 SET client_encoding = 'UTF8';`;

const WORKFLOW = `- run: bin/rails db:create db:schema:load
- run: bin/rails db:abort_if_pending_migrations db:schema:verify`;

const DIRECTORY = `db/schema/
  _header.sql
  _manifest.json
  04_sequences/
    accounts_id_seq.sql
    invoices_id_seq.sql
  05_tables/
    accounts.sql
    invoices.sql
  06_indexes/
    accounts.sql
    invoices.sql
  07_foreign_keys/
    invoices.sql`;

// "137 lines, 85 of them comments or blank"
function describeLines(sql) {
  const lines = sql.trimEnd().split('\n');
  const noise = lines.filter((line) => line.trim() === '' || line.startsWith('--'));
  return `${lines.length} lines, ${noise.length} of them comments or blank`;
}

function Pane({ sign, title, code }) {
  const sql = code.trimEnd();
  return (
    <figure className={`pane ${sign === '+' ? 'plus' : 'minus'}`}>
      <figcaption>
        <strong>{title}</strong> <span>{describeLines(sql)}</span>
      </figcaption>
      {/* Focusable so a keyboard can scroll it */}
      {/* eslint-disable-next-line jsx-a11y/no-noninteractive-tabindex */}
      <pre tabIndex={0}>
        <span className="gutter" aria-hidden="true">
          {`${sign}\n`.repeat(sql.split('\n').length)}
        </span>
        <code dangerouslySetInnerHTML={{ __html: highlight(sql, 'sql') }} />
      </pre>
    </figure>
  );
}

const Reason = ({ title, children, example }) => (
  <section className="reason">
    <div>
      <h3>{title}</h3>
      {children}
    </div>
    {example}
  </section>
);

const Fact = ({ slug, term, children }) => (
  <div>
    <dt>
      <a href={pageUrl(slug)}>{term}</a>
    </dt>
    <dd>{children}</dd>
  </div>
);

export default function Home({ samples }) {
  return (
    <main id="content" className="home" tabIndex={-1}>
      <section className="hero">
        <h1>Schema dumps that only change when your schema does</h1>
        <p>
          BetterStructureSql writes <code>structure.sql</code> for Rails in pure Ruby. It reads the
          catalog over the database connection you already have, so there is no <code>pg_dump</code>{' '}
          or <code>mysqldump</code> to install, and the same schema gives the same bytes on every
          machine.
        </p>
        <div className="start">
          <a className="button" href={pageUrl('getting-started')}>
            Get started
          </a>
          <code>bundle add better_structure_sql</code>
        </div>
      </section>

      <section>
        <h2>One small schema, dumped twice</h2>
        <p>
          Two tables from a Rails migration, one PostgreSQL database. Both files are complete and
          unedited. Load either one and you get the same tables.
        </p>
        <div className="compare">
          <Pane sign="-" title="Rails with pg_dump" code={samples.pgDump} />
          <Pane sign="+" title="BetterStructureSql" code={samples.gem} />
        </div>
      </section>

      <section>
        <h2>Three reasons to use it</h2>
        <Reason
          title="A diff means the schema changed"
          example={
            <CodeBlock
              code={NEWER_CLIENT}
              language="diff"
              title="Same database, newer pg_dump: db/structure.sql"
            />
          }
        >
          <p>
            What <code>pg_dump</code> writes depends on which <code>pg_dump</code> ran. This line
            appears when one developer upgrades, and an older server refuses to load it.
          </p>
          <p>
            The gem writes no version comments and sorts every list, so a teammate on another
            machine commits the same file. Only between two major versions of the server can{' '}
            <a href={sourceUrl('docs/known-limits.md#between-server-versions')}>a few spellings</a>{' '}
            differ. CI dumps, loads and dumps again on every supported server, and fails unless both
            files are byte-identical (
            <a href={sourceUrl('.github/workflows/ci.yml')}>the versions tested</a>).
          </p>
        </Reason>
        <Reason
          title="Nothing to install besides the gem"
          example={
            <CodeBlock code={WORKFLOW} language="yaml" title="A drift check, no client package" />
          }
        >
          <p>
            No PostgreSQL client in the Docker image, and no client that has to be at least as new
            as the server. If Rails can connect, the gem can dump.
          </p>
          <p>
            That makes it cheap to <a href={pageUrl('ci')}>check in CI</a> that the committed dump
            matches the migrations.
          </p>
        </Reason>
        <Reason
          title="Files a reviewer can read"
          example={
            <CodeBlock code={DIRECTORY} language="text" title="config.file_layout = :per_object" />
          }
        >
          <p>
            Set <code>output_path</code> to a directory and the dump is{' '}
            <a href={pageUrl('multi-file')}>split into small files</a>, one per table if you like. A
            pull request shows the files that changed, and <code>git log</code> on one of them is
            the history of that table.
          </p>
        </Reason>
      </section>

      <section>
        <h2>Also in the gem</h2>
        <dl className="facts">
          <Fact slug="databases" term="More than tables">
            Functions, triggers, views, partitions, policies, events: see what is dumped on
            PostgreSQL, MySQL, MariaDB and SQLite.
          </Fact>
          <Fact slug="ci" term="Drift check">
            <code>db:schema:verify</code> compares the committed dump with the database, object by
            object.
          </Fact>
          <Fact slug="tasks" term="Doctor">
            <code>db:schema:doctor</code> lists what your dump leaves out before you find out.
          </Fact>
          <Fact slug="multi-file" term="Merge driver">
            Two branches that each add a table merge without a conflict.
          </Fact>
          <Fact slug="schema-versions" term="Schema versions">
            Store the schema at each deploy, then compare any two versions in the terminal or a{' '}
            <a href={pageUrl('web-ui')}>web page</a>.
          </Fact>
          <Fact slug="tasks" term="Schema map">
            <code>db:schema:map</code> prints the tables and relations as short Markdown, for people
            and coding agents.
          </Fact>
        </dl>
      </section>

      <section>
        <h2>When not to use it</h2>
        <p>
          If your schema is only tables and indexes, <code>schema.rb</code> does the job. If you use
          PostgreSQL schemas other than <code>public</code>, or need a backup with data, stay with{' '}
          <code>pg_dump</code>. The <a href={pageUrl('compare')}>comparison</a> has the details.
        </p>
      </section>
    </main>
  );
}
