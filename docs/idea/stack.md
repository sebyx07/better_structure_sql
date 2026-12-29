# Stack

- **Gem:** Ruby, on Rails (ActiveRecord, Railtie, a mountable engine). Runtime dependencies are
  in `better_structure_sql.gemspec`: the parts of Rails it uses, and `rubyzip`. The database driver
  (`pg`, `mysql2`, `trilogy`, `sqlite3`) is the host app's choice, required lazily by
  `lib/better_structure_sql/adapters/registry.rb`.
- **Versions:** the dev Ruby is `.ruby-version` (read by `mise.toml` and CI); the Ruby and Rails
  floors are in the gemspec; the tested Ruby, Rails and database versions are the matrices in
  `.github/workflows/ci.yml` and nowhere else.
- **Tests:** RSpec (`spec/`), with FactoryBot and DatabaseCleaner. Unit specs need no database;
  the rest run on a real PostgreSQL, and again on in-memory SQLite in CI. Three Rails apps
  (`integration/`, `integration_mysql/`, `integration_sqlite/`) dump and load through the gem in
  CI.
- **Lint:** RuboCop with the rspec, rails and performance plugins (`.rubocop.yml`). There is no
  type checker.
- **Docs site:** `site/` renders the user pages of `docs/` with React and esbuild at build time;
  ESLint and Vitest; Node from `site/.nvmrc`.

The gate and the local database: `CLAUDE.md` § Commands. Exact versions are in `Gemfile.lock` and `site/package-lock.json`; Dependabot keeps them current
(`.github/dependabot.yml`).
