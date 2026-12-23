// The header menu is a <details>, so it works without this; closing it on Escape and after a jump does not
export function initMenu() {
  const menu = document.querySelector('.menu');

  menu.addEventListener('click', (event) => {
    if (event.target.closest('a')) menu.open = false;
  });
  menu.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    menu.open = false;
    menu.querySelector('summary').focus();
  });
}
