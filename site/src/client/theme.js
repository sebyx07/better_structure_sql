const root = document.documentElement;

const isDark = () =>
  root.dataset.theme
    ? root.dataset.theme === 'dark'
    : matchMedia('(prefers-color-scheme: dark)').matches;

function applyStored() {
  const stored = localStorage.getItem('theme');
  if (stored) root.dataset.theme = stored;
}

export function initTheme() {
  const button = document.getElementById('theme-toggle');

  button.addEventListener('click', () => {
    root.dataset.theme = isDark() ? 'light' : 'dark';
    localStorage.setItem('theme', root.dataset.theme);
  });
  // A page that the browser kept (Back) or prerendered may be older than the last click
  window.addEventListener('pageshow', applyStored);
  document.addEventListener('prerenderingchange', applyStored);
  button.hidden = false;
}
