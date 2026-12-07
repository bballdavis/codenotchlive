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

// Revoking a phone or unlinking a computer takes effect at once, so ask first.
document.querySelectorAll('form[data-confirm]').forEach(form => {
  form.addEventListener('submit', event => {
    if (!window.confirm(form.dataset.confirm)) event.preventDefault();
  });
});

// Linking a computer waits for it to answer, for up to eight seconds, so the
// button says it's working. A link that fails opens the sheet again with why.
(() => {
  const sheet = document.getElementById('link-computer');
  const form = sheet?.querySelector('form[data-link]');
  if (!form) return;
  const button = form.querySelector('button');
  const label = button.querySelector('span');
  const ready = () => {
    button.disabled = false;
    label.textContent = 'Link';
  };
  form.addEventListener('submit', () => {
    button.disabled = true;
    label.textContent = 'Linking…';
  });
  // Coming back to the page from history finds the button as it was left.
  window.addEventListener('pageshow', ready);
  if (sheet.hasAttribute('data-open')) sheet.showModal();
})();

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

// Times show in the zone Settings picks, or each computer's own. The page
// carries every time as a UTC instant, and the relay's text is a stand-in
// until this runs. A time in a zone other than this computer's says which
// zone it's in, and pointing at it shows this computer's time.
(() => {
  const here = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
  const form = document.getElementById('zone-form');
  const select = document.getElementById('zone');
  const badge = document.getElementById('zone-badge');
  const compare = document.getElementById('zone-compare');
  let zone = document.body.dataset.zone || '';

  const city = name => name.slice(name.lastIndexOf('/') + 1).replaceAll('_', ' ');
  const formats = new Map();
  const format = (timeZone, options) => {
    const key = timeZone + JSON.stringify(options);
    if (!formats.has(key)) formats.set(key, new Intl.DateTimeFormat(undefined, { timeZone, ...options }));
    return formats.get(key);
  };
  // The wall clock in a zone at an instant, as numbers.
  const walls = new Map();
  const wall = (timeZone, date) => {
    if (!walls.has(timeZone)) walls.set(timeZone, new Intl.DateTimeFormat('en-US', {
      timeZone, hourCycle: 'h23', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric',
    }));
    const parts = walls.get(timeZone).formatToParts(date);
    const part = type => Number(parts.find(piece => piece.type === type).value);
    return { year: part('year'), day: Date.UTC(part('year'), part('month') - 1, part('day')) / 864e5,
      minutes: Date.UTC(part('year'), part('month') - 1, part('day'), part('hour'), part('minute')) / 6e4 };
  };
  // Minutes a zone is ahead of UTC at an instant.
  const offset = (timeZone, date = new Date()) => Math.round(wall(timeZone, date).minutes - Math.floor(date / 6e4));
  const utc = minutes => {
    if (!minutes) return 'UTC';
    const size = Math.abs(minutes);
    return `UTC${minutes < 0 ? '−' : '+'}${Math.floor(size / 60)}${size % 60 ? `:${String(size % 60).padStart(2, '0')}` : ''}`;
  };
  const span = minutes => {
    const hours = Math.floor(Math.abs(minutes) / 60);
    const rest = Math.abs(minutes) % 60;
    return [hours && `${hours} ${hours === 1 ? 'hour' : 'hours'}`, rest && `${rest} minutes`].filter(Boolean).join(' ');
  };
  const days = new Intl.RelativeTimeFormat(undefined, { numeric: 'auto' });

  // "Today · 4:15 PM", "Dec 2 · 9:03 AM", "Dec 2, 2025 · 9:03 AM", with the
  // zone's name after the clock when it isn't this computer's.
  const label = (date, timeZone, named) => {
    const then = wall(timeZone, date);
    const now = wall(timeZone, new Date());
    const ago = now.day - then.day;
    let day;
    if (Math.abs(ago) <= 1) {
      day = days.format(-ago, 'day');
      day = day.charAt(0).toUpperCase() + day.slice(1);
    } else {
      day = format(timeZone, { month: 'short', day: 'numeric', ...(then.year === now.year ? {} : { year: 'numeric' }) }).format(date);
    }
    const clock = format(timeZone, { hour: 'numeric', minute: '2-digit', ...(named ? { timeZoneName: 'short' } : {}) }).format(date);
    return `${day} · ${clock}`;
  };

  const refresh = () => {
    const shown = zone || here;
    document.querySelectorAll('time[data-when]').forEach(time => {
      const date = new Date(time.dateTime);
      if (Number.isNaN(date.getTime())) return;
      try {
        const elsewhere = offset(shown, date) !== offset(here, date);
        time.textContent = label(date, shown, elsewhere);
        if (elsewhere) time.title = `${label(date, here, true)} on this computer`;
        else time.removeAttribute('title');
      } catch {
        // A zone this browser doesn't know. The relay's text is in it already.
      }
    });
    if (badge) badge.textContent = zone ? city(zone) : 'Automatic';
    if (!compare) return;
    delete compare.dataset.state;
    compare.hidden = false;
    try {
      const gap = offset(here) - offset(shown);
      if (!zone) compare.textContent = `This computer is on ${city(here)} time, ${utc(offset(here))}.`;
      else if (zone === here) compare.textContent = `This computer is on ${city(here)} time too.`;
      else if (!gap) compare.textContent = `This computer is on ${city(here)} time, the same as ${city(zone)} right now.`;
      else compare.textContent = `This computer is on ${city(here)} time, ${span(gap)} ${gap > 0 ? 'ahead of' : 'behind'} ${city(zone)}. `
        + (matchMedia('(hover: hover)').matches ? 'Times here say which zone they’re in; point at one to see this computer’s time.'
          : 'Times here say which zone they’re in.');
    } catch {
      compare.hidden = true;
    }
  };

  // Every zone this browser knows, by region, each with its offset now. The
  // saved zone stays listed even if this browser names it differently.
  const list = () => {
    let names = [];
    try { names = Intl.supportedValuesOf('timeZone'); } catch { /* older browsers: the saved zone and this computer's */ }
    names = [...new Set(['UTC', ...names, here, zone].filter(Boolean))];
    const groups = new Map();
    for (const name of names) {
      const slash = name.indexOf('/');
      const region = slash > 0 && !name.startsWith('Etc/') ? name.slice(0, slash) : 'Other';
      let minutes;
      try { minutes = offset(name); } catch { continue; }
      const place = slash > 0 ? name.slice(slash + 1).replaceAll('_', ' ').replaceAll('/', ' / ') : name;
      if (!groups.has(region)) groups.set(region, []);
      groups.get(region).push({ name, minutes, text: `${place} · ${utc(minutes)}${name === here ? ' · this computer' : ''}` });
    }
    const automatic = new Option(`Automatic: this computer’s (${city(here)})`, '');
    select.replaceChildren(automatic);
    for (const region of [...groups.keys()].sort((a, b) => (a === 'Other') - (b === 'Other') || a.localeCompare(b))) {
      const group = document.createElement('optgroup');
      group.label = region;
      for (const entry of groups.get(region).sort((a, b) => a.text.localeCompare(b.text))) {
        group.append(new Option(entry.text, entry.name));
      }
      select.append(group);
    }
    select.value = zone;
  };

  refresh();
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
  if (!form || !select) return;
  list();
  document.getElementById('zone-save').hidden = true;

  // Picking a zone saves it at once; the times change in place.
  let latest = 0;
  select.addEventListener('change', async () => {
    const ask = ++latest;
    const chosen = select.value;
    try {
      const reply = await fetch(form.action, {
        method: 'POST', cache: 'no-store', headers: { Accept: 'application/json' },
        body: new URLSearchParams({ zone: chosen }),
      });
      const body = await reply.json().catch(() => ({}));
      if (!reply.ok) throw new Error(body.error || 'Could not save the time zone.');
      if (ask !== latest) return;
      zone = body.zone || '';
      document.body.dataset.zone = zone;
      refresh();
    } catch (error) {
      if (ask !== latest) return;
      select.value = zone;
      compare.hidden = false;
      compare.dataset.state = 'error';
      compare.textContent = error instanceof TypeError ? 'Could not reach the relay. The time zone didn’t change.' : error.message;
    }
  });
})();
