import hljs from 'highlight.js/lib/core';
import bash from 'highlight.js/lib/languages/bash';
import diff from 'highlight.js/lib/languages/diff';
import json from 'highlight.js/lib/languages/json';
import pgsql from 'highlight.js/lib/languages/pgsql';
import ruby from 'highlight.js/lib/languages/ruby';
import yaml from 'highlight.js/lib/languages/yaml';

// db:schema:verify marks a risky change with "!", which the grammar takes for an added line
function schemaDiff(library) {
  const grammar = diff(library);
  const risk = grammar.contains.find(({ begin }) => String(begin) === '/^!/');
  risk.className = 'deletion';
  return grammar;
}

// pgsql also colours function bodies, which the plain SQL grammar treats as one string
const LANGUAGES = { bash, diff: schemaDiff, json, ruby, sql: pgsql, yaml };

Object.entries(LANGUAGES).forEach(([name, grammar]) => hljs.registerLanguage(name, grammar));

export function escapeHtml(text) {
  return text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

// Runs at build time only: the browser gets coloured markup, not a highlighter
export function highlight(code, language) {
  if (language === 'text') return escapeHtml(code);
  if (!LANGUAGES[language]) throw new Error(`No highlighting for language "${language}"`);
  return hljs.highlight(code, { language }).value;
}
