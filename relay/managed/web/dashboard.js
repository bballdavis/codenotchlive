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

// Sheets close with Escape, their close button, or a click outside them.
document.querySelectorAll('dialog.sheet').forEach(dialog => {
  dialog.addEventListener('click', event => {
    if (event.target === dialog) dialog.close();
  });
});

// The info buttons open the matching how-to sheet, and the notch's button
// opens Settings.
document.querySelectorAll('[data-dialog]').forEach(button => {
  const dialog = document.getElementById(button.dataset.dialog);
  button.addEventListener('click', () => dialog.showModal());
});

// Settings opens again after a save (the relay sends #settings) or with the
// error from one that failed. The fragment is dropped so a reload doesn't.
(() => {
  const settings = document.getElementById('settings');
  if (!settings) return;
  if (location.hash === '#settings') history.replaceState(null, '', location.pathname);
  else if (!settings.hasAttribute('data-open')) return;
  settings.showModal();
})();

// The mark only moves while the notch is on screen and the page is visible.
(() => {
  const notch = document.querySelector('.notch');
  if (!notch || !('IntersectionObserver' in window)) return;
  new IntersectionObserver(([entry]) => notch.classList.toggle('still', !entry.isIntersecting)).observe(notch);
})();

// Revoking a phone or unlinking a Mac takes effect at once, so ask first.
document.querySelectorAll('form[data-confirm]').forEach(form => {
  form.addEventListener('submit', event => {
    if (!window.confirm(form.dataset.confirm)) event.preventDefault();
  });
});

// The plus button asks for a pairing code without leaving the page, so a
// reload never posts again. While the code is open, the page watches for the
// phone that uses it and reloads to list it.
(() => {
  const sheet = document.getElementById('invite-sheet');
  const form = document.querySelector('form[data-invite]');
  if (!sheet || !form) return;
  const qr = document.getElementById('invite-qr');
  const field = document.getElementById('invite');
  const expiry = document.getElementById('invite-expiry');
  const status = document.getElementById('invite-status');
  const copyStatus = document.getElementById('copy-status');
  const renew = document.getElementById('invite-renew');
  let deadline = 0;
  let revision = '';
  let ticker = 0;
  let watcher = 0;

  const remaining = () => Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
  const showExpiry = () => {
    const seconds = remaining();
    if (seconds > 0) {
      expiry.textContent = `It expires in ${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}.`;
      return;
    }
    clearInterval(ticker);
    sheet.dataset.expired = '';
    expiry.textContent = 'It has expired.';
    status.textContent = 'This code expired. Make a new one to pair an iPhone.';
    renew.hidden = false;
  };

  // A phone pairs within the code's lifetime; a little longer covers one that
  // was mid-enrollment when it ran out.
  const watch = async () => {
    if (Date.now() > deadline + 15000) {
      clearInterval(watcher);
      return;
    }
    try {
      const reply = await fetch('/admin/revision', { headers: { Accept: 'application/json' }, cache: 'no-store' });
      if (!reply.ok) return;
      const current = (await reply.json()).revision;
      if (current && revision && current !== revision) {
        clearInterval(watcher);
        window.location.reload();
      }
    } catch {
      // Offline or signed out for a moment. The next poll tries again.
    }
  };

  const request = async () => {
    form.querySelector('button').disabled = renew.disabled = true;
    try {
      const reply = await fetch(form.action, { method: 'POST', headers: { Accept: 'application/json' }, cache: 'no-store' });
      const body = await reply.json().catch(() => ({}));
      if (!reply.ok || !body.link) throw new Error(body.error || 'Could not make a pairing code.');
      qr.src = body.qr;
      revision = body.revision;
      field.value = body.link;
      deadline = Date.now() + body.expiresIn * 1000;
      delete sheet.dataset.expired;
      renew.hidden = true;
      copyStatus.textContent = '';
      status.textContent = 'Waiting for the iPhone. This page refreshes once it pairs.';
      clearInterval(ticker);
      clearInterval(watcher);
      showExpiry();
      ticker = setInterval(showExpiry, 1000);
      watcher = setInterval(watch, 2000);
      if (!sheet.open) sheet.showModal();
    } catch (error) {
      window.alert(error.message.charAt(0).toUpperCase() + error.message.slice(1));
    } finally {
      form.querySelector('button').disabled = renew.disabled = false;
    }
  };

  form.addEventListener('submit', event => {
    event.preventDefault();
    request();
  });
  renew.addEventListener('click', request);
})();
