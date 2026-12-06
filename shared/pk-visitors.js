/* Site counters: visitors and checked files (Supabase site_counters_get), shown as short icon badges.
   - Counts at most one visit per browser per day (localStorage 'pk-visit-day').
   - [data-pkv-num] shows the visitors, [data-pkv-files] the checked files. Both refresh every 20 seconds
     (only while the page is visible). Digits roll to the new value, and a green "+N" floats up when a number grows.
   - The icons move gently (the eye blinks, the check mark draws itself) and pop when a number grows.
   - Hovering (or tapping, on phones) a badge shows what it counts, in the page's language; screen readers read it with the number.
   - Loaded at the end of the page, after the page's supabaseClient is created. */
(function () {
  var DAY_KEY = 'pk-visit-day';
  var REFRESH_MS = 20000;
  var LABELS = {
    visitors: { ar: 'زوار الموقع', en: 'Site visitors' },
    files: { ar: 'ملفات فُحصت', en: 'File checked' }
  };
  var shown = { visitors: null, files: null };

  function injectStyle() {
    if (document.getElementById('pkv-style')) return;
    var s = document.createElement('style');
    s.id = 'pkv-style';
    s.textContent = [
      '.pkv-wrap{display:flex;justify-content:center;flex-wrap:wrap;gap:10px;width:100%;margin-top:14px;}',
      '.pkv-badge{position:relative;display:inline-flex;align-items:center;gap:7px;padding:7px 14px;border-radius:999px;',
      'background:linear-gradient(135deg,rgba(255,255,255,.62),rgba(255,255,255,.22));',
      'backdrop-filter:blur(14px) saturate(160%);-webkit-backdrop-filter:blur(14px) saturate(160%);',
      'border:1px solid rgba(255,255,255,.7);',
      'box-shadow:0 8px 24px -10px rgba(27,37,86,.38),inset 0 1px 0 rgba(255,255,255,.8);',
      'color:#1B2556;font-family:"Cairo",sans-serif;font-size:12.5px;font-weight:700;white-space:nowrap;cursor:default;',
      'transition:box-shadow .5s,border-color .5s;}',
      '.pkv-ic{width:16px;height:16px;flex:none;fill:none;stroke-width:2;stroke-linecap:round;stroke-linejoin:round;}',
      '.pkv-ic-v{stroke:#2563EB;}.pkv-ic-f{stroke:#0E9F6E;}',
      '.pkv-eye{transform-box:fill-box;transform-origin:center;animation:pkvBlink 4.5s ease-in-out infinite;}',
      '.pkv-pupil{animation:pkvLook 9s ease-in-out infinite;}',
      '@keyframes pkvBlink{0%,44%,52%,100%{transform:scaleY(1);}48%{transform:scaleY(.1);}}',
      '@keyframes pkvLook{0%,20%,100%{transform:translateX(0);}28%,40%{transform:translateX(-1.6px);}50%,62%{transform:translateX(1.6px);}70%{transform:translateX(0);}}',
      '.pkv-chk{stroke-dasharray:10;stroke-dashoffset:0;animation:pkvCheck 4.5s ease-in-out infinite;}',
      '@keyframes pkvCheck{0%,8%{stroke-dashoffset:10;}24%,88%{stroke-dashoffset:0;}100%{stroke-dashoffset:0;opacity:1;}}',
      '.pkv-ic-f{transform-origin:center;animation:pkvFile 4.5s ease-in-out infinite;}',
      '@keyframes pkvFile{0%,20%,100%{transform:rotate(0);}10%{transform:rotate(-8deg);}15%{transform:rotate(5deg);}}',
      '.pkv-bump .pkv-ic{animation:pkvPop .6s ease-out;}',
      '@keyframes pkvPop{0%{transform:scale(1);}40%{transform:scale(1.35);}100%{transform:scale(1);}}',
      '.pkv-num{display:inline-flex;direction:ltr;unicode-bidi:isolate;font-family:"Space Grotesk","Manrope",sans-serif;',
      'font-variant-numeric:tabular-nums;font-weight:800;font-size:13px;color:#1B2556;min-width:1ch;line-height:1.2;}',
      '.pkv-dg{display:inline-block;height:1.2em;overflow:hidden;}',
      '.pkv-reel{display:flex;flex-direction:column;transition:transform 1.1s cubic-bezier(.2,.8,.2,1);will-change:transform;}',
      '.pkv-reel i{font-style:normal;height:1.2em;line-height:1.2em;text-align:center;}',
      '.pkv-sep{display:inline-block;}',
      '.pkv-plus{position:absolute;top:-4px;inset-inline-end:10px;direction:ltr;font:800 12px "Space Grotesk","Manrope",sans-serif;',
      'color:#0E9F6E;text-shadow:0 1px 0 #fff;pointer-events:none;animation:pkvPlus 1.8s ease-out forwards;}',
      '@keyframes pkvPlus{0%{opacity:0;transform:translateY(8px) scale(.8);}15%{opacity:1;transform:translateY(0) scale(1.1);}',
      '70%{opacity:1;transform:translateY(-14px) scale(1);}100%{opacity:0;transform:translateY(-24px) scale(.95);}}',
      '.pkv-badge.pkv-bump{border-color:rgba(14,159,110,.55);box-shadow:0 0 0 4px rgba(14,159,110,.14),0 8px 24px -10px rgba(14,159,110,.55);}',
      '.pkv-badge::after{content:attr(data-tip);position:absolute;bottom:calc(100% + 9px);left:50%;transform:translate(-50%,4px);',
      'padding:5px 11px;border-radius:9px;background:#1B2556;color:#fff;font:700 12px "Cairo",sans-serif;white-space:nowrap;',
      'box-shadow:0 8px 20px -8px rgba(27,37,86,.6);opacity:0;pointer-events:none;transition:opacity .18s,transform .18s;z-index:5;}',
      '.pkv-badge::before{content:"";position:absolute;bottom:calc(100% + 3px);left:50%;transform:translate(-50%,4px);border:6px solid transparent;',
      'border-top-color:#1B2556;border-bottom-width:0;opacity:0;pointer-events:none;transition:opacity .18s,transform .18s;z-index:5;}',
      '.pkv-badge:hover::after,.pkv-badge:hover::before,.pkv-badge:focus-visible::after,.pkv-badge:focus-visible::before,',
      '.pkv-badge.pkv-tip::after,.pkv-badge.pkv-tip::before{opacity:1;transform:translate(-50%,0);}',
      '.pkv-badge:focus{outline:none;}.pkv-badge:focus-visible{outline:2px solid #2563EB;outline-offset:2px;}',
      '[data-theme="dark"] .pkv-badge::after{background:#e8eff5;color:#1B2556;}[data-theme="dark"] .pkv-badge::before{border-top-color:#e8eff5;}',
      '.pkv-copy{display:block;}',
      '.pkv-side{display:flex;justify-content:center;margin:0 0 10px;}',
      '.pkv-title{text-align:center;font-family:"Cairo",sans-serif;font-size:13.5px;font-weight:700;color:#1B2556;padding:4px 0 2px;}',
      '.pkv-title .pkv-code{color:#2563EB;font-weight:800;}',
      '.pkv-title b{color:#2563EB;font-weight:800;}',
      '.pkv-title .pkv-link{color:inherit;text-decoration:none;}',
      '[data-theme="dark"] .pkv-title{color:#e8eff5;}',
      '[data-theme="dark"] .pkv-title .pkv-code,[data-theme="dark"] .pkv-title b{color:#7fb0ff;}',
      '[data-theme="dark"] .pkv-badge{background:linear-gradient(135deg,rgba(255,255,255,.14),rgba(255,255,255,.04));color:#e8eff5;border-color:rgba(255,255,255,.2);}',
      '[data-theme="dark"] .pkv-num{color:#ffffff;}',
      '[data-theme="dark"] .pkv-ic-v{stroke:#7fb0ff;}[data-theme="dark"] .pkv-ic-f{stroke:#34d399;}',
      '[data-theme="dark"] .pkv-plus{color:#34d399;text-shadow:none;}',
      '@media (prefers-reduced-motion:reduce){.pkv-reel{transition:none;}.pkv-plus{animation-duration:.01s;}.pkv-eye,.pkv-pupil,.pkv-chk,.pkv-ic-f,.pkv-bump .pkv-ic{animation:none;}}'
    ].join('');
    document.head.appendChild(s);
  }

  function isAr() {
    var h = document.documentElement;
    return (h.getAttribute('dir') || '').toLowerCase() === 'rtl' || /^ar/i.test(h.getAttribute('lang') || '');
  }

  // Tooltip and screen-reader wording in the page's language.
  function label() {
    var lang = isAr() ? 'ar' : 'en';
    ['visitors', 'files'].forEach(function (k) {
      var sel = k === 'visitors' ? '[data-pkv-num]' : '[data-pkv-files]';
      document.querySelectorAll(sel).forEach(function (el) {
        var badge = el.closest('.pkv-badge') || el;
        var txt = LABELS[k][lang] + (shown[k] != null ? ': ' + Number(shown[k]).toLocaleString('en-US') : '');
        badge.removeAttribute('title');            // the styled tip below replaces the browser's slow tooltip
        badge.setAttribute('data-tip', LABELS[k][lang]);
        badge.setAttribute('aria-label', txt);
        if (!badge.hasAttribute('tabindex')) badge.setAttribute('tabindex', '0');
      });
    });
  }

  function reel() {
    var r = document.createElement('span');
    r.className = 'pkv-reel';
    for (var d = 0; d <= 9; d++) { var i = document.createElement('i'); i.textContent = d; r.appendChild(i); }
    return r;
  }

  // Rolling digits: each digit is a 0-9 reel moved to its value.
  function roll(el, value) {
    var txt = Number(value || 0).toLocaleString('en-US');
    var fresh = el.getAttribute('data-pkv-len') !== String(txt.length);
    if (fresh) {
      el.textContent = '';
      for (var c = 0; c < txt.length; c++) {
        if (/\d/.test(txt[c])) { var dg = document.createElement('span'); dg.className = 'pkv-dg'; dg.appendChild(reel()); el.appendChild(dg); }
        else { var sp = document.createElement('span'); sp.className = 'pkv-sep'; sp.textContent = txt[c]; el.appendChild(sp); }
      }
      el.setAttribute('data-pkv-len', String(txt.length));
      el.setAttribute('aria-hidden', 'true');
    }
    var reels = el.querySelectorAll('.pkv-reel'), k = 0;
    var apply = function () {
      k = 0;
      for (var c = 0; c < txt.length; c++) {
        if (!/\d/.test(txt[c])) continue;
        var r = reels[k++];
        r.style.transitionDelay = (k * 45) + 'ms';
        r.style.transform = 'translateY(' + (-1.2 * Number(txt[c])) + 'em)';
      }
    };
    // New reels start at 0, then roll to the value on the next frame.
    if (fresh) requestAnimationFrame(function () { requestAnimationFrame(apply); }); else apply();
  }

  function plus(el, n) {
    var badge = el.closest('.pkv-badge');
    if (!badge || n <= 0) return;
    var p = document.createElement('span');
    p.className = 'pkv-plus';
    p.textContent = '+' + Number(n).toLocaleString('en-US');
    badge.appendChild(p);
    badge.classList.add('pkv-bump');
    setTimeout(function () { badge.classList.remove('pkv-bump'); }, 1400);
    setTimeout(function () { p.remove(); }, 1900);
  }

  function show(kind, value) {
    if (value == null || isNaN(Number(value))) return;
    value = Number(value);
    var prev = shown[kind];
    if (prev === value) return;
    shown[kind] = value;
    document.querySelectorAll(kind === 'visitors' ? '[data-pkv-num]' : '[data-pkv-files]').forEach(function (el) {
      roll(el, value);
      if (prev != null && value > prev) plus(el, value - prev);
    });
    label();
  }

  function today() {
    var d = new Date();
    return d.getFullYear() + '-' + (d.getMonth() + 1) + '-' + d.getDate();
  }

  async function hitOncePerDay(client) {
    try {
      if (localStorage.getItem(DAY_KEY) === today()) return;
      if (new URLSearchParams(location.search).has('preview')) return; // admin heatmap preview
      var r = await client.rpc('visitor_count_hit');
      localStorage.setItem(DAY_KEY, today());
      if (!r.error && r.data != null) show('visitors', r.data);
    } catch (e) { /* the counter is optional: never break the page */ }
  }

  async function refresh(client) {
    try {
      var r = await client.rpc('site_counters_get');
      if (!r.error && r.data) { show('visitors', r.data.visitors); show('files', r.data.files); return; }
      var v = await client.rpc('visitor_count_get');
      if (!v.error && v.data != null) show('visitors', v.data);
    } catch (e) { /* keep the last shown value */ }
  }

  function mount(client) {
    if (!client || !document.querySelector('[data-pkv-num],[data-pkv-files]')) return;
    injectStyle();
    label();
    document.querySelectorAll('.pkv-badge').forEach(function (b) {
      b.addEventListener('click', function () {
        b.classList.add('pkv-tip');
        clearTimeout(b._pkvTip);
        b._pkvTip = setTimeout(function () { b.classList.remove('pkv-tip'); }, 2000);
      });
    });
    hitOncePerDay(client).then(function () { refresh(client); });
    setInterval(function () { if (!document.hidden) refresh(client); }, REFRESH_MS);
    document.addEventListener('visibilitychange', function () { if (!document.hidden) refresh(client); });
    // The page's language switch flips <html dir/lang>: the tooltips follow.
    try { new MutationObserver(label).observe(document.documentElement, { attributes: true, attributeFilter: ['dir', 'lang'] }); } catch (e) {}
  }

  if (typeof supabaseClient !== 'undefined') mount(supabaseClient);
  window.PKVisitors = { mount: mount, show: show };
})();
