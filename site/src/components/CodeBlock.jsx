import { highlight } from '../highlight.js';

const LABELS = {
  bash: 'Shell',
  diff: 'Diff',
  json: 'JSON',
  ruby: 'Ruby',
  sql: 'SQL',
  text: 'Text',
  yaml: 'YAML',
};

// The copy button does nothing without JavaScript, so it stays hidden until the client script shows it
export default function CodeBlock({ code, language = 'text', title = LABELS[language] }) {
  return (
    <figure className="code">
      <figcaption>
        <span>{title}</span>
        <button type="button" className="copy" aria-live="polite" hidden>
          Copy
        </button>
      </figcaption>
      {/* Focusable so a keyboard can scroll long lines */}
      {/* eslint-disable-next-line jsx-a11y/no-noninteractive-tabindex */}
      <pre tabIndex={0}>
        <code dangerouslySetInnerHTML={{ __html: highlight(code, language) }} />
      </pre>
    </figure>
  );
}
