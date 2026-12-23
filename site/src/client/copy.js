const FEEDBACK_MS = 2000;

export function initCopyButtons() {
  document.querySelectorAll('.copy').forEach((button) => {
    const label = button.textContent;
    const code = button.closest('.code').querySelector('code');

    button.addEventListener('click', async () => {
      const copied = await navigator.clipboard.writeText(code.textContent).then(
        () => true,
        () => false,
      );
      button.textContent = copied ? 'Copied' : 'Copy failed';
      setTimeout(() => (button.textContent = label), FEEDBACK_MS);
    });
    button.hidden = false;
  });
}
