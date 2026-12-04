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

// Revoking a phone or unlinking a Mac takes effect at once, so ask first.
document.querySelectorAll('form[data-confirm]').forEach(form => {
  form.addEventListener('submit', event => {
    if (!window.confirm(form.dataset.confirm)) event.preventDefault();
  });
});
