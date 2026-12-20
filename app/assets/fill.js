// Runs inside a company's application page, only when you ask for it. Reads the visible questions, fills in answers and
// attaches your resume. It never presses Submit, ticks consent boxes or touches passwords and CAPTCHAs.
(() => {
  const clean = (s) => (s || '').replace(/\s+/g, ' ').trim();
  const shown = (el) => {
    const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    return r.width > 4 && r.height > 4 && r.right > 0 && r.bottom + scrollY > 0 && s.visibility !== 'hidden' && s.display !== 'none' && +s.opacity > 0.05;
  };
  const byIds = (ids) => clean((ids || '').split(/\s+/).map((i) => document.getElementById(i)?.innerText || '').join(' '));
  // A control's own text, without the text of controls and menus nested in its label.
  const own = (label, el) => {
    const part = label.querySelector('.application-label, [class*=label i], legend');
    const text = clean((part && !part.contains(el) ? part : label).innerText);
    return text.slice(0, 600);
  };
  const around = (el) => {
    for (let box = el.parentElement, n = 0; box && n < 6; box = box.parentElement, n++) {
      const label = [...box.querySelectorAll('label, legend, [class*=label i], [class*=question i]')].find((l) => !l.contains(el) && !l.control && clean(l.innerText));
      if (label) return clean(label.innerText).slice(0, 600);
      if (box.querySelectorAll('input:not([type=hidden]), textarea, select').length > 1) break;
    }
    return '';
  };
  const name = (el) => byIds(el.getAttribute('aria-labelledby')) || (el.labels?.length ? own(el.labels[0], el) : '') || clean(el.getAttribute('aria-label')) ||
    around(el) || clean(el.placeholder) || clean(el.name);
  // Google Forms draws its own buttons instead of using the browser's.
  const drawn = (el) => el.tagName !== 'INPUT';
  const on = (el) => drawn(el) ? el.getAttribute('aria-checked') === 'true' : el.checked;
  const choiceName = (el) => drawn(el) ? clean(el.getAttribute('data-value') || el.getAttribute('data-answer-value') || el.getAttribute('aria-label') || el.innerText) : clean(el.labels?.[0]?.innerText) || clean(el.getAttribute('aria-label')) || clean(el.value);
  const groupName = (els) => {
    const set = els[0].closest('fieldset, [role=group], [role=radiogroup]');
    const named = set && (byIds(set.getAttribute('aria-labelledby')) || clean(set.querySelector('legend')?.innerText) || clean(set.getAttribute('aria-label')));
    if (named) return named;
    let box = els[0].parentElement;
    while (box && !els.every((e) => box.contains(e))) box = box.parentElement;
    for (let n = 0; box && n < 4; box = box.parentElement, n++) {
      let text = clean(box.innerText);
      const first = choiceName(els[0]);
      const at = first ? text.indexOf(first) : -1;
      if (at > 2) return text.slice(0, at).trim().slice(0, 600);
    }
    return '';
  };
  const groupTitle = (el) => clean(el.closest('[role=listitem]')?.querySelector('[role=heading]')?.innerText);
  const star = /\*|✱|\(required\)/i;
  let found = [];

  const scan = () => {
    found = [];
    const groups = new Map();
    for (const el of document.querySelectorAll('input, textarea, select, [role=radio], [role=checkbox], [role=listbox]')) {
      const role = el.getAttribute('role');
      const type = el.tagName === 'INPUT' ? el.type : /^(radio|checkbox)$/.test(role) ? role : role === 'listbox' ? 'listbox' : el.tagName.toLowerCase();
      if (['hidden', 'submit', 'button', 'reset', 'image', 'password', 'search', 'range', 'color'].includes(type) || el.disabled || el.readOnly) continue;
      if (type === 'radio' || type === 'checkbox') {
        if (!shown(el) && !(el.labels?.[0] && shown(el.labels[0]))) continue;
        const set = drawn(el) && (type === 'radio' ? el.closest('[role=radiogroup]') : el.closest('[role=list], [role=group]'));
        if (drawn(el) && (el.closest('label')?.control || el.querySelector('input') || el.getAttribute('aria-disabled') === 'true')) continue;
        const key = set || type + (el.name || choiceName(el));
        groups.has(key) ? groups.get(key).els.push(el) : groups.set(key, found[found.push({kind: type, els: [el]}) - 1]);
      } else if (type === 'listbox') {
        if (shown(el) && el.closest('[role=listitem]')) found.push({kind: 'combo', els: [el], label: byIds(el.getAttribute('aria-labelledby')) || groupTitle(el)});
      } else if (type === 'file') {
        const near = clean(name(el) + ' ' + around(el) + ' ' + el.name + ' ' + el.id);
        found.push({kind: 'file', els: [el], label: near});
      } else if (shown(el)) {
        const combo = el.getAttribute('role') === 'combobox' || el.getAttribute('aria-autocomplete') === 'list';
        found.push({kind: combo ? 'combo' : type === 'select' ? 'select' : type === 'textarea' ? 'long' : 'text', els: [el], label: name(el)});
      }
    }
    return found.map((f, id) => {
      const el = f.els[0], many = f.kind === 'radio' || f.kind === 'checkbox';
      if (many) f.label = (drawn(el) && groupTitle(el)) || groupName(f.els);
      const label = f.label || '';
      return {
        id, kind: f.kind, label: label.replace(star, '').trim().slice(0, 600),
        required: f.els.some((e) => e.required || e.getAttribute('aria-required') === 'true') || star.test(label),
        filled: many ? f.els.some(on) : f.kind === 'file' ? el.files.length > 0 : f.kind === 'select' ? el.selectedIndex > 0 && !!el.value : !!el.value,
        options: many ? f.els.map(choiceName).slice(0, 60) : f.kind === 'select' ? [...el.options].map((o) => clean(o.text)).filter(Boolean).slice(0, 300) : [],
      };
    });
  };

  const mark = (el, good) => {
    const at = shown(el) ? el : el.labels?.[0] || el.parentElement;
    if (at) at.style.outline = good ? '2px solid #4f9d83' : '2px solid #d9a441';
  };
  const tell = (el, ...events) => events.forEach((e) => el.dispatchEvent(new Event(e, {bubbles: true})));
  const set = (el, value) => {
    // React ignores a plain assignment, so this goes through the browser's own setter.
    const proto = {TEXTAREA: HTMLTextAreaElement, SELECT: HTMLSelectElement}[el.tagName] || HTMLInputElement;
    el.focus();
    Object.getOwnPropertyDescriptor(proto.prototype, 'value').set.call(el, value);
    tell(el, 'input', 'change');
    el.blur();
  };

  const fill = (answers) => {
    const done = [];
    for (const {id, value} of answers) {
      const f = found[id], el = f?.els[0];
      if (!el || !el.isConnected) continue;
      const wanted = [].concat(value).map((v) => clean(String(v)).toLowerCase());
      if (f.kind === 'text' || f.kind === 'long') {
        if (el.value) continue; // never overwrites what's there
        const limit = el.maxLength > 0 ? el.maxLength : Infinity;
        if (String(value).length > limit) continue;
        set(el, String(value));
        if (!el.value) continue;
      } else if (f.kind === 'select') {
        const option = [...el.options].find((o) => clean(o.text).toLowerCase() === wanted[0]);
        if (!option) continue;
        set(el, option.value);
      } else if (f.kind === 'radio' || f.kind === 'checkbox') {
        const picks = f.els.filter((e) => wanted.includes(choiceName(e).toLowerCase()));
        if (!picks.length || f.els.some(on)) continue;
        picks.forEach((e) => e.click());
        if (!picks.some(on)) continue;
      } else continue;
      mark(el, true);
      done.push(id);
    }
    return done;
  };

  const attach = (data, filename) => {
    const files = found.filter((f) => f.kind === 'file' && f.els[0].isConnected);
    const f = files.find((x) => /resume|\bcv\b|curriculum/i.test(x.label) && !/cover/i.test(x.label)) || (files.length === 1 && !/cover|photo|image/i.test(files[0].label) ? files[0] : null);
    if (!f || f.els[0].files.length) return false;
    const bytes = Uint8Array.from(atob(data), (c) => c.charCodeAt(0)), box = new DataTransfer();
    box.items.add(new File([bytes], filename, {type: 'application/pdf'}));
    f.els[0].files = box.files;
    tell(f.els[0], 'input', 'change');
    return true;
  };

  // Marks what's still yours to do and goes to the first of them.
  const leave = (ids) => {
    const els = ids.map((i) => found[i]?.els[0]).filter((e) => e?.isConnected);
    els.forEach((e) => mark(e, false));
    els[0]?.scrollIntoView({block: 'center', behavior: 'smooth'});
  };

  const submitted = () => {
    if ([...document.querySelectorAll('input[type=email], input[name*=email i]')].some(shown)) return false;
    return /thank(s| you) for (applying|your (application|interest)|submitting)|application (has been |was )?(successfully )?(submitted|received|sent)|successfully (submitted|applied)|your response has been recorded/i
      .test((document.body?.innerText || '').slice(0, 20000));
  };

  // Some careers pages show the real form in a frame from another site, which has to be opened by itself.
  const inner = () => [...document.querySelectorAll('iframe')].map((f) => f.src)
    .find((s) => /^https:\/\/([\w-]+\.)?(greenhouse\.io|lever\.co|ashbyhq\.com)\//.test(s) && /embed|apply|application|job/.test(s)) || '';

  window.__jm = {scan, fill, attach, leave, submitted, inner};
})();
