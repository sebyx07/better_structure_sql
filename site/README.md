# Documentation site

The source of <https://sebyx07.github.io/better_structure_sql/>. A build script turns Markdown and a few JSX components into static HTML: every page is complete without JavaScript.

```bash
npm ci          # Node version: .nvmrc
npm run dev     # http://127.0.0.1:3000/better_structure_sql/, rebuilds on change
npm run lint    # ESLint and Prettier
npm test
npm run build   # writes dist/
```

| Path | Holds |
|---|---|
| `src/pages/*.md` | The documentation, one file per page |
| `src/pages/Home.jsx`, `NotFound.jsx` | The two pages that are not documentation |
| `src/site.js` | Addresses, and the pages in menu order |
| `src/components/` | Page shell, navigation, code blocks. They run at build time only |
| `src/client/` | What runs in the browser: theme, copy buttons, search, menu |
| `src/samples/` | The two dumps on the home page, written by `scripts/samples.rb` |
| `src/render.jsx`, `src/markdown.jsx` | Sources in, files out |
| `scripts/` | Build, dev server |
| `public/` | Files copied as they are |

## Add a page

1. Write `src/pages/<slug>.md`. It starts with `title`, `description` and, if the menu needs a shorter name, `nav`.
2. Add the slug to `NAV` in `src/site.js`.

Link from the site root, `/configuration/#output`: the build adds the base path, and a test fails on a link that leads nowhere. After the language of a code block you can write a caption: ` ```ruby config/routes.rb `. `> [!NOTE]` and `> [!WARNING]` make callouts.

## What the tests hold the pages to

Every option and default in `configuration.rb` is on the configuration page. No page names an option, a rake task, a class or a method that the gem does not have. No page names a database version: those are in `.github/workflows/ci.yml`.

## Deployment

`.github/workflows/ci.yml` (job `site`) runs lint, tests and build on every pull request. `.github/workflows/deploy-docs.yml` publishes `dist/` from `main`.
