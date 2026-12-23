# site/ (docs site)

The user-facing docs site: static HTML rendered at build time from Markdown and JSX with esbuild
(`scripts/build.js`), deployed to GitHub Pages at https://sebyx07.github.io/better_structure_sql/.
Layout of the source, and how to add a page: `README.md`.

## Run it

- Node version from `.nvmrc`. `npm ci && npm run lint && npm test && npm run build`; `npm run dev` for a local server.
- Lint is ESLint and Prettier, tests are Vitest (`tests/`), output is `dist/` (gitignored).
- `bin/check` does **not** cover the site. The `site` job of `.github/workflows/ci.yml` runs lint, test and build
  behind `CI OK`; `.github/workflows/deploy-docs.yml` deploys from `main`.

## Rules

- Documentation is Markdown under `src/pages/`; `src/site.js` lists the pages in menu order.
- React renders at build time only. Code for the browser is plain JavaScript in `src/client/`, and a page
  must be complete without it.
- A change to options, tasks or output updates the matching page here alongside `README.md`, `docs/` and `llms.txt`.
  `tests/facts.test.js` compares the pages with `lib/`; fix the page, not the test.
- PostgreSQL output changed: run `scripts/samples.rb` (see its header), the home page shows a real dump.
- Never restate the tested Ruby, Rails or database versions; link to `.github/workflows/ci.yml`.
- No emoji, no claims about speed without a source. Say what the gem does not do.
