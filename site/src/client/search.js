const MAX_RESULTS = 12;
const SNIPPET_LENGTH = 110;
const TITLE_WEIGHT = 10;
const MAX_COUNT = 5;

const words = (query) => query.toLowerCase().split(/\s+/).filter(Boolean);

// Every word must occur. A word in a heading beats any number in the text.
function score(entry, terms) {
  const title = `${entry.page} ${entry.title}`.toLowerCase();
  const text = entry.text.toLowerCase();
  let total = 0;
  for (const term of terms) {
    const count = text.split(term).length - 1;
    const inTitle = title.includes(term);
    if (count === 0 && !inTitle) return 0;
    total += Math.min(count, MAX_COUNT) + (inTitle ? TITLE_WEIGHT : 0);
  }
  return total;
}

export function search(entries, query) {
  const terms = words(query);
  if (terms.length === 0) return [];
  return entries
    .map((entry) => ({ entry, score: score(entry, terms) }))
    .filter((result) => result.score > 0)
    .sort((a, b) => b.score - a.score)
    .slice(0, MAX_RESULTS)
    .map((result) => result.entry);
}

function snippet({ text }, query) {
  const first = text.toLowerCase().indexOf(words(query)[0]);
  const start = first > 40 ? text.lastIndexOf(' ', first - 30) + 1 : 0;
  return (start ? '… ' : '') + text.slice(start, start + SNIPPET_LENGTH);
}

function resultItem(entry, query) {
  const item = document.createElement('li');
  const link = document.createElement('a');
  const title = document.createElement('strong');
  const excerpt = document.createElement('span');
  link.href = entry.url;
  title.textContent = entry.title ? `${entry.page}: ${entry.title}` : entry.page;
  excerpt.textContent = snippet(entry, query);
  link.append(title, excerpt);
  item.append(link);
  return item;
}

export function initSearch() {
  const dialog = document.getElementById('search');
  const openButton = document.getElementById('search-open');
  const input = dialog.querySelector('input');
  const status = dialog.querySelector('[role=status]');
  const list = dialog.querySelector('ul');
  let index;

  // The index is fetched when somebody searches, not with every page
  const loadIndex = () => {
    index ??= fetch(dialog.dataset.index).then((response) => {
      if (!response.ok) throw new Error(`${response.status} for ${dialog.dataset.index}`);
      return response.json();
    });
    return index;
  };

  const update = async () => {
    const query = input.value;
    try {
      const results = search(await loadIndex(), query);
      if (query !== input.value) return;
      list.replaceChildren(...results.map((entry) => resultItem(entry, query)));
      status.textContent =
        query.trim() && results.length === 0 ? `Nothing found for "${query}"` : '';
    } catch (error) {
      index = undefined;
      status.textContent = `Search is unavailable: ${error.message}`;
    }
  };

  const open = () => {
    dialog.showModal();
    input.select();
    update();
  };

  // Arrow keys walk from the input through the results, Enter in the input opens the first one
  const move = (step) => {
    const stops = [input, ...list.querySelectorAll('a')];
    const next = stops.indexOf(document.activeElement) + step;
    stops[Math.min(Math.max(next, 0), stops.length - 1)].focus();
  };

  openButton.addEventListener('click', open);
  input.addEventListener('input', update);
  dialog.addEventListener('keydown', (event) => {
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault();
      move(event.key === 'ArrowDown' ? 1 : -1);
    } else if (event.key === 'Enter' && event.target === input) {
      list.querySelector('a')?.click();
    }
  });
  // A click on the backdrop, on "Close", or on a result of the page that is already open
  dialog.addEventListener('click', (event) => {
    if (event.target === dialog || event.target.closest('a, button')) dialog.close();
  });
  document.addEventListener('keydown', (event) => {
    const typing = event.target.closest?.('input, textarea');
    const shortcut = event.key === '/' || (event.key === 'k' && (event.metaKey || event.ctrlKey));
    if (!shortcut || typing || dialog.open) return;
    event.preventDefault();
    open();
  });
  openButton.hidden = false;
}
