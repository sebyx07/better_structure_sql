# Documentation site

The source of <https://sebyx07.github.io/better_structure_sql/>. A build script turns the user pages of [`docs/`](../docs) and a few JSX components into static HTML: every page is complete without JavaScript.

```bash
npm ci          # Node version: .nvmrc
npm run dev     # http://127.0.0.1:3000/better_structure_sql/, rebuilds on change
npm run lint    # ESLint and Prettier
npm test
npm run build   # writes dist/
```

| Path | Holds |
|---|---|
| `src/site.js` | The pages in menu order: file in `docs/`, address, title, description. Also where former addresses lead |
| `src/pages/Home.jsx`, `NotFound.jsx` | The two pages that are not documentation |
| `src/components/` | Page shell, navigation, code blocks. They run at build time only |
| `src/client/` | What runs in the browser: theme, copy buttons, search, menu |
| `src/samples/` | The two dumps on the home page, written by `scripts/samples.rb` |
| `src/render.jsx`, `src/markdown.jsx` | Sources in, files out |
| `scripts/` | Build, dev server |
| `public/` | Files copied as they are |

## Change or add a page

Change the text in `docs/`. To show another file of `docs/`, add it to `NAV` in `src/site.js`; every page there is a user page, so internals stay on GitHub.

`docs/` is written for a reader on GitHub: relative links, no front matter, no HTML. The build turns a link to another page of the site into its address, and any other link into one to GitHub. `> [!NOTE]` and `> [!WARNING]` make callouts on both.

## What the tests hold the pages to

- Every option and default in `configuration.rb` is on the configuration page. No page names an option, a rake task, a class or a method that the gem does not have.
- No page but "Known limits" names a database version: those are in `.github/workflows/ci.yml`.
- No link or anchor is dead, on the site or in `docs/`, and every address the site ever had still answers.

## Deployment

`.github/workflows/ci.yml` (job `site`) runs lint, tests and build on every pull request. `.github/workflows/deploy-docs.yml` publishes `dist/` from `main`. The version in the footer is the newest one in `CHANGELOG.md` that is no prerelease.
