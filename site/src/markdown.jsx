import { dirname, join } from 'node:path/posix';
import { Marked } from 'marked';
import { renderToStaticMarkup } from 'react-dom/server';
import CodeBlock from './components/CodeBlock.jsx';
import { escapeHtml } from './highlight.js';
import { BASE, PAGES, sourceUrl } from './site.js';

const TITLE = /^# .+\n/;
// Columns with more text than this do not fit a phone side by side
const LONGEST_CELL = 40;
const CALLOUT = /^<p>\[!(NOTE|WARNING)\]\n?/;

// The anchors that GitHub gives the headings of the same file
export const slugify = (text) =>
  text
    .toLowerCase()
    .replace(/[^\w\s-]/g, '')
    .trim()
    .replace(/\s/g, '-');

const decode = (html) =>
  html
    .replace(/<[^>]+>/g, '')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&amp;', '&');

const FILES = new Map(PAGES.map(({ slug, file }) => [`docs/${file}`, slug]));

// A link to another page of the site leads there, one to any other file to the repository
function resolveLinks(markdown, file) {
  return markdown.replace(
    /\]\((?![a-z]+:|#)([^)#\s]+)(#[^)\s]*)?\)/g,
    (_link, target, anchor = '') => {
      const path = join('docs', dirname(file), target);
      const slug = FILES.get(path);
      return `](${slug ? `/${slug}/` : sourceUrl(path)}${anchor})`;
    },
  );
}

const withBase = (href) => (href.startsWith('/') ? BASE + href : href);

function renderer(sections) {
  return {
    heading({ tokens, depth }) {
      const html = this.parser.parseInline(tokens);
      const title = decode(html);
      const id = slugify(title);
      if (sections.some((section) => section.id === id))
        throw new Error(`Duplicate heading: ${title}`);
      sections.push({ id, title, depth });
      return `<h${depth} id="${id}">${html} <a class="anchor" href="#${id}" aria-label="Link to this section">#</a></h${depth}>\n`;
    },
    link({ href, tokens }) {
      return `<a href="${escapeHtml(withBase(href))}">${this.parser.parseInline(tokens)}</a>`;
    },
    // The pages are Markdown only: <name> in a sentence is text, not a tag that vanishes
    html({ text }) {
      return escapeHtml(text);
    },
    // ```ruby config/routes.rb: the word after the language is the caption
    code({ text, lang }) {
      const [language, ...title] = (lang || 'text').split(' ');
      return renderToStaticMarkup(
        <CodeBlock code={text} language={language} title={title.join(' ') || undefined} />,
      );
    },
    table({ header, rows }) {
      const labels = header.map((cell) => decode(this.parser.parseInline(cell.tokens)));
      // Stacked on a phone, a cell shows the name of its column, unless there is only one to name.
      // The <div> makes such a cell two boxes: the name and the content.
      const named = (tag, column) => tag === 'td' && column > 0 && header.length > 2;
      const cells = (row, tag) =>
        row.map(({ text, tokens }, column) => {
          const label = named(tag, column) ? ` data-label="${escapeHtml(labels[column])}"` : '';
          const content = text && `<div>${this.parser.parseInline(tokens)}</div>`;
          // The empty corner of a table heads no column
          const element = content ? tag : 'td';
          return `<${element}${label}>${content}</${element}>`;
        });
      const line = (row, tag) => `<tr>${cells(row, tag).join('')}</tr>`;
      const long = rows.some((row) => row.slice(1).some(({ text }) => text.length > LONGEST_CELL));
      const stack = long ? ' stack' : '';
      return `<div class="table${stack}" tabindex="0" role="group" aria-label="Table: ${escapeHtml(labels.filter(Boolean).join(', '))}"><table><thead>${line(header, 'th')}</thead><tbody>${rows.map((row) => line(row, 'td')).join('')}</tbody></table></div>`;
    },
    blockquote({ tokens }) {
      const html = this.parser.parse(tokens);
      const kind = html.match(CALLOUT)?.[1].toLowerCase();
      if (!kind) return `<blockquote>${html}</blockquote>`;
      const label = kind === 'note' ? 'Note' : 'Careful';
      return `<div class="callout ${kind}"><p><strong>${label}.</strong> ${html.replace(CALLOUT, '')}</div>`;
    },
  };
}

// The text under each heading, for the search index
function withText(sections, html) {
  const parts = html.split(/<h[23] id="[^"]+">.*?<\/h[23]>/);
  return sections.map((section, index) => ({
    ...section,
    text: decode(parts[index + 1].replace(/<\/(p|li|td|th|tr|pre|figcaption)>/g, ' '))
      .replace(/\bCopy\b/g, '')
      .replace(/\s+/g, ' ')
      .trim(),
  }));
}

export function parsePage(page, source) {
  if (!TITLE.test(source)) throw new Error(`docs/${page.file}: must start with "# Title"`);

  const body = resolveLinks(source.replace(TITLE, ''), page.file);
  const headings = [];
  const html = new Marked({ renderer: renderer(headings) }).parse(body);
  return { nav: page.title, ...page, body, html, sections: withText(headings, html) };
}
