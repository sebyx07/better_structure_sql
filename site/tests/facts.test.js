import { readdirSync, readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { documents, sources } from './site.js';

// The pages are compared with the gem's own source, so that they cannot describe options or tasks
// that do not exist

const LIB = '../lib/better_structure_sql';
const configuration = readFileSync(`${LIB}/configuration.rb`, 'utf8');
const readAll = (dir) =>
  readdirSync(dir)
    .map((file) => readFileSync(`${dir}/${file}`, 'utf8'))
    .join('\n');
const tasks = readAll('../lib/tasks');

// @output_path = 'db/structure.sql' in Configuration#initialize => output_path => 'db/structure.sql'
const initializer = configuration.match(/ {4}def initialize\n([\s\S]*?)\n {4}end/)[1];
const defaults = new Map(
  [...initializer.matchAll(/^ +@(\w+) = (.+)$/gm)].map(([, name, value]) => [name, value]),
);

// textContent would join neighbouring cells and captions into one word
const textOf = (document) => {
  const main = document.querySelector('main').cloneNode(true);
  main
    .querySelectorAll('td, th, li, p, dt, dd, figcaption, pre')
    .forEach((node) => node.append(' '));
  return main.textContent;
};
const pages = documents.map(([path, document]) => [path, textOf(document)]);
const allText = pages.map(([, text]) => text).join('\n');

it('reads the defaults of the gem', () => {
  expect(defaults.get('output_path')).toBe("'db/structure.sql'");
  expect(defaults.size).toBeGreaterThan(20);
});

// config.active_record... and config.to_prepare belong to the application
const RAILS_SETTINGS = ['active_record', 'to_prepare'];

describe.each(pages)('%s', (path, text) => {
  it('mentions only options that exist', () => {
    const mentioned = [...text.matchAll(/\bconfig\.(\w+)/g)].map((match) => match[1]);
    const unknown = mentioned.filter((option) => !defaults.has(option));
    expect(unknown.filter((option) => !RAILS_SETTINGS.includes(option))).toEqual([]);
  });

  it('mentions only toggles that exist', () => {
    const mentioned = [...text.matchAll(/\binclude_[a-z_]+/g)].map((match) => match[0]);
    expect(mentioned.filter((option) => option !== 'include_' && !defaults.has(option))).toEqual(
      [],
    );
  });

  // Tested versions live in ci.yml. Known limits is about what differs between versions
  it.skipIf(path === 'known-limits/index.html')('names no database version', () => {
    expect(text.match(/\b(PostgreSQL|MySQL|MariaDB|SQLite) \d+/g)).toBeNull();
  });
});

it('documents every option with its default', () => {
  const [, page] = documents.find(([path]) => path === 'configuration/index.html');
  const documented = [...page.querySelectorAll('tbody tr')].map((row) =>
    [...row.querySelectorAll('td')].slice(0, 2).map((cell) => cell.textContent),
  );
  expect(new Map(documented)).toEqual(defaults);
});

it('mentions only rake tasks that exist', () => {
  const RAILS_TASKS = ['dump', 'load'];
  const defined = [...tasks.matchAll(/^ *task[ (]:?(\w+)/gm)].map((match) => match[1]);
  const mentioned = [...allText.matchAll(/\bdb:schema:([a-z_]+)/g)].map((match) => match[1]);
  const unknown = mentioned.filter((task) => ![...defined, ...RAILS_TASKS].includes(task));
  expect([...new Set(unknown)]).toEqual([]);
});

it('uses only constants and methods of the gem that exist', () => {
  const source = [
    readAllRuby(LIB),
    readAllRuby('../app/controllers'),
    readFileSync('../lib/better_structure_sql.rb', 'utf8'),
  ].join('\n');
  const names = [...allText.matchAll(/\bBetterStructureSql((?:::[A-Z]\w+)+)(?:\.(\w+[!?]?))?/g)];
  const unknown = names.filter(([, constants, method]) => {
    const constant = constants.split('::').at(-1);
    const constantExists = new RegExp(`\\b(class|module) ${constant}\\b|\\b${constant} = `).test(
      source,
    );
    // Methods of ActiveRecord::Base and Class are not in the source
    const methodExists =
      !method ||
      ['new', 'class_eval'].includes(method) ||
      new RegExp(`def (self\\.)?${escape(method)}`).test(source);
    return !constantExists || !methodExists;
  });
  expect(unknown.map(([name]) => name)).toEqual([]);
});

it('shows the directories a dump has', () => {
  const writer = readFileSync(`${LIB}/file_writer.rb`, 'utf8');
  const constant = writer.match(/SECTION_DIRECTORIES = \{([\s\S]*?)\}/)[1];
  const directories = new Set([...constant.matchAll(/'(\d\d_\w+)'/g)].map((match) => match[1]));
  const page = documents.find(([path]) => path === 'multi-file/index.html')[1];
  const listed = [...page.querySelectorAll('td:first-child')]
    .map((cell) => cell.textContent.replace('/', ''))
    .filter((name) => /^\d\d_/.test(name));
  expect(listed).toEqual([...directories].sort());
});

it('shows complete dumps on the home page', () => {
  const home = documents.find(([path]) => path === 'index.html')[1];
  const shown = [...home.querySelectorAll('.pane code')].map((code) => code.textContent);
  expect(shown).toEqual([sources.samples.pgDump.trimEnd(), sources.samples.gem.trimEnd()]);
});

function readAllRuby(dir) {
  return readdirSync(dir, { recursive: true })
    .filter((file) => file.endsWith('.rb'))
    .map((file) => readFileSync(`${dir}/${file}`, 'utf8'))
    .join('\n');
}

function escape(text) {
  return text.replace(/[?!]/g, '\\$&');
}
