document.querySelectorAll('[data-copy]').forEach(button => {
  button.addEventListener('click', async () => {
    const field = document.getElementById(button.dataset.copy);
    const status = document.getElementById('copy-status');
    try {
      await navigator.clipboard.writeText(field.value);
      status.textContent = 'Pairing link copied.';
    } catch {
      field.focus();
      field.select();
      status.textContent = 'Select and copy the pairing link.';
    }
  });
});
