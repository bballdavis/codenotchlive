document.querySelectorAll('[data-copy]').forEach(button => {
  button.addEventListener('click', async () => {
    const field = document.getElementById(button.dataset.copy);
    const status = document.getElementById('copy-status');
    try {
      await navigator.clipboard.writeText(field.value);
      status.dataset.state = 'copied';
      status.textContent = 'Pairing link copied.';
    } catch {
      field.focus();
      field.select();
      status.dataset.state = 'manual';
      status.textContent = 'Select and copy the pairing link.';
    }
  });
});

// The info buttons open the matching how-to sheet. Escape, the close button
// and a click outside the sheet all close it.
document.querySelectorAll('[data-dialog]').forEach(button => {
  const dialog = document.getElementById(button.dataset.dialog);
  button.addEventListener('click', () => dialog.showModal());
  dialog.addEventListener('click', event => {
    if (event.target === dialog) dialog.close();
  });
});

// Revoking a phone or unlinking a Mac takes effect at once, so ask first.
document.querySelectorAll('form[data-confirm]').forEach(form => {
  form.addEventListener('submit', event => {
    if (!window.confirm(form.dataset.confirm)) event.preventDefault();
  });
});
