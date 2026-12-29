// @vitest-environment happy-dom
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { files } from './site.js';
import { initCopyButtons } from '../src/client/copy.js';
import { initMenu } from '../src/client/menu.js';
import { initSearch, search } from '../src/client/search.js';
import { initTheme } from '../src/client/theme.js';

const index = JSON.parse(files.get('assets/search.json'));
const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

beforeEach(() => {
  const [, body] = files.get('ci/index.html').match(/<body>([\s\S]*)<\/body>/);
  document.body.innerHTML = body;
  delete document.documentElement.dataset.theme;
  localStorage.clear();
});

describe('without JavaScript', () => {
  it('hides the controls that would do nothing', () => {
    ['#search-open', '#theme-toggle', '.copy'].forEach((selector) => {
      expect(document.querySelector(selector).hidden).toBe(true);
    });
  });
});

describe('theme', () => {
  it('switches and remembers the choice', () => {
    vi.stubGlobal('matchMedia', () => ({ matches: false }));
    initTheme();
    const button = document.getElementById('theme-toggle');
    expect(button.hidden).toBe(false);

    button.click();
    expect(document.documentElement.dataset.theme).toBe('dark');
    expect(localStorage.getItem('theme')).toBe('dark');

    button.click();
    expect(document.documentElement.dataset.theme).toBe('light');
  });

  it('shows the last choice on a page that the browser kept or prerendered', () => {
    initTheme();
    localStorage.setItem('theme', 'dark');
    window.dispatchEvent(new Event('pageshow'));
    expect(document.documentElement.dataset.theme).toBe('dark');

    localStorage.setItem('theme', 'light');
    document.dispatchEvent(new Event('prerenderingchange'));
    expect(document.documentElement.dataset.theme).toBe('light');
  });
});

describe('copy buttons', () => {
  const clickCopy = async (writeText) => {
    vi.stubGlobal('navigator', { clipboard: { writeText } });
    initCopyButtons();
    const button = document.querySelector('.copy');
    button.click();
    await flush();
    return button;
  };

  it('copies the code without the caption', async () => {
    const writeText = vi.fn().mockResolvedValue();
    const button = await clickCopy(writeText);
    expect(writeText).toHaveBeenCalledWith(document.querySelector('.code code').textContent);
    expect(button.textContent).toBe('Copied');
  });

  it('says so when the browser refuses', async () => {
    const button = await clickCopy(vi.fn().mockRejectedValue(new Error('denied')));
    expect(button.textContent).toBe('Copy failed');
  });
});

describe('search', () => {
  const first = (query) => search(index, query)[0]?.url;

  it.each([
    ['output_path', '/better_structure_sql/configuration/#output'],
    ['403', '/better_structure_sql/troubleshooting/#the-web-ui-answers-403-forbidden'],
    ['delimiter', '/better_structure_sql/databases/#loading-a-mysql-dump'],
    ['restore', '/better_structure_sql/schema-versions/#restoring'],
    ['row level security', '/better_structure_sql/databases/#row-level-security-and-roles'],
  ])('finds "%s"', (query, url) => {
    expect(first(query)).toBe(url);
  });

  it('needs every word and ignores case', () => {
    expect(search(index, 'GitHub Actions').length).toBeGreaterThan(0);
    expect(search(index, 'github zebra')).toEqual([]);
    expect(search(index, '  ')).toEqual([]);
  });

  it('opens on "/", loads the index once and lists links', async () => {
    const fetch = vi.fn().mockResolvedValue({ ok: true, json: () => Promise.resolve(index) });
    vi.stubGlobal('fetch', fetch);
    initSearch();
    expect(fetch).not.toHaveBeenCalled();

    document.dispatchEvent(new KeyboardEvent('keydown', { key: '/' }));
    const dialog = document.getElementById('search');
    expect(dialog.open).toBe(true);

    const input = dialog.querySelector('input');
    for (const query of ['doctor', 'zebra']) {
      input.value = query;
      input.dispatchEvent(new Event('input'));
      await flush();
    }
    expect(dialog.querySelector('[role=status]').textContent).toBe('Nothing found for "zebra"');
    expect(fetch).toHaveBeenCalledTimes(1);

    dialog.querySelector('button').click();
    expect(dialog.open).toBe(false);
  });
});

describe('menu', () => {
  it('closes on Escape and after a jump within the page', () => {
    initMenu();
    const menu = document.querySelector('.menu');

    menu.open = true;
    menu.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
    expect(menu.open).toBe(false);

    menu.open = true;
    menu.querySelector('.nav-sections a').click();
    expect(menu.open).toBe(false);
  });
});
