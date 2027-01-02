/* Occasion banner: Isra and Mi'raj (27 Rajab). Same place as the New Year banner (above every dashboard tab).
   - Shown from 17:00 on the eve (26 Rajab) until midnight at the end of 27 Rajab, local time. The Hijri date comes from
     the browser's Umm al-Qura calendar, so it lands on the right day every year.
   - While it is shown, the New Year banner stays hidden (this file runs first and sets window.__pkOcc).
   - Background: assets/ny/isra-night.jpg (the supplied night-journey artwork, its printed text removed); the
     calligraphy sits where that text was. Stars twinkle, a shooting star crosses now and then, the moon glows.
   - LIVE = false: only ?occ=isra previews it, until the calligraphy file and the texts are approved.
   - The close button hides it until the next year's occasion. */
(function () {
  var LIVE = false;
  // Test accounts see it any day while this is on (off since 2 Jan 2027 at the owner's request).
  var TESTER_PREVIEW = false;
  var preview = /[?&]occ=isra\b/.test(location.search);
  var BG = '/assets/ny/isra-night.jpg';
  var CALLI = '';   // e.g. '/assets/ny/isra-calligraphy.png' once the clean file is supplied

  function rajab27() {
    try {
      var f = new Intl.DateTimeFormat('en-u-ca-islamic-umalqura', { day: 'numeric', month: 'numeric', year: 'numeric' });
      var now = new Date();
      for (var k = -1; k <= 1; k++) {
        var d = new Date(now.getFullYear(), now.getMonth(), now.getDate() + k);
        var p = f.formatToParts(d), m = 0, dd = 0, y = 0;
        p.forEach(function (x) { if (x.type === 'month') m = +x.value; if (x.type === 'day') dd = +x.value; if (x.type === 'year') y = parseInt(x.value, 10); });
        if (m === 7 && dd === 27) return { day: d, hy: y };
      }
    } catch (e) {}
    return null;
  }
  var occ = rajab27(), active = false, key = '';
  if (occ) {
    var from = new Date(occ.day.getFullYear(), occ.day.getMonth(), occ.day.getDate() - 1, 17, 0, 0);
    var to = new Date(occ.day.getFullYear(), occ.day.getMonth(), occ.day.getDate() + 1, 0, 0, 0);
    key = 'pkisra' + occ.hy + '_closed';
    active = Date.now() >= from.getTime() && Date.now() < to.getTime() && localStorage.getItem(key) !== '1';
  }
  var on = preview || (LIVE && active), started = false;
  /* Test accounts (PK_TESTER) see it any day: the dashboard calls window.pkIsraTester() once the tester flag is known.
     Their close button hides it for that page load only. */
  window.pkIsraTester = function () { if (TESTER_PREVIEW && !started) { key = ''; start(); } };
  if (!on) {
    if (!TESTER_PREVIEW) return;
    // The tester flag can be set before this file loads, so also look for it here for up to 30 s.
    var tries = 0, poll = setInterval(function () {
      if (window.PK_TESTER === true) { clearInterval(poll); window.pkIsraTester(); }
      else if (++tries > 60) clearInterval(poll);
    }, 500);
    return;
  }
  window.__pkOcc = 'isra';

  var T = {
    ar: { pre: '', title: 'ذكرى الإسراء والمعراج', wish: 'كل عام وأنتم بخير', close: 'إغلاق' },
    en: { pre: '', title: "Al-Isra' wal-Mi'raj", wish: 'The Night Journey', close: 'Close' }
  };
  var reduce = window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches;

  var css = ''
  /* Title font: Cairo (OFL). AMoshref Thulth (OFL 1.1, /assets/fonts) kept loaded as a tried alternative */
  + '@import url("https://fonts.googleapis.com/css2?family=Cairo:wght@600;700;800&display=swap");@font-face{font-family:"AMoshref Thulth";src:url(/assets/fonts/amoshref-thulth.woff2) format("woff2");font-display:swap;}'
  + '.pkis-wrap{width:100%;max-width:1180px;box-sizing:border-box;flex-shrink:0;margin:0 auto;padding:16px 24px 0;container:pkis/inline-size;}'
  + '@media (max-width:700px){.pkis-wrap{padding:12px 14px 0;}}'
  + '.pkis{position:relative;height:172px;border-radius:20px;overflow:hidden;isolation:isolate;direction:ltr;'
  +   'background:#0b2247 url(' + BG + ') 100% 82%/cover no-repeat;box-shadow:0 16px 36px -22px rgba(8,23,53,.85);animation:pkis-in .8s cubic-bezier(.2,.8,.2,1) both;}'
  + '.pkis.out{animation:pkis-out .35s ease forwards;}'
  + '@keyframes pkis-in{from{opacity:0;transform:translateY(-10px) scale(.985);}to{opacity:1;transform:none;}}'
  + '@keyframes pkis-out{to{opacity:0;transform:translateY(-8px);}}'
  + '.pkis > *{position:absolute;}'
  /* moon glow: the moon sits at about 70% across, above the top edge */
  + '.pkis-glow{left:70%;top:-40px;width:520px;height:520px;margin-left:-260px;margin-top:-140px;border-radius:50%;pointer-events:none;'
  +   'background:radial-gradient(circle,rgba(210,232,255,.0) 30%,rgba(190,220,255,.22) 42%,rgba(160,200,255,.0) 66%);animation:pkis-glow 5s ease-in-out infinite;}'
  + '@keyframes pkis-glow{0%,100%{opacity:.55;transform:scale(1);}50%{opacity:1;transform:scale(1.04);}}'
  + '.pkis-stars{inset:0;pointer-events:none;}'
  + '.pkis-stars i{position:absolute;border-radius:50%;background:#fff;box-shadow:0 0 4px rgba(255,255,255,.8);animation:pkis-tw var(--d) ease-in-out infinite;animation-delay:var(--dl);}'
  + '@keyframes pkis-tw{0%,100%{opacity:.15;transform:scale(.6);}50%{opacity:1;transform:scale(1.2);}}'
  + '.pkis-shoot{top:18px;left:30%;width:120px;height:2px;border-radius:2px;pointer-events:none;opacity:0;'
  +   'background:linear-gradient(90deg,rgba(255,255,255,0),rgba(255,255,255,.95));transform:rotate(-18deg);}'
  + '.pkis-shoot.go{animation:pkis-shoot 1.1s ease-out forwards;}'
  + '@keyframes pkis-shoot{0%{opacity:0;translate:0 0;}15%{opacity:1;}100%{opacity:0;translate:260px 80px;}}'
  /* calligraphy on the left, where the artwork's own title was */
  + '.pkis-cal{left:34px;top:50%;transform:translateY(-50%);display:flex;flex-direction:column;align-items:center;text-align:center;gap:0;}'
  + '.pkis-cal img{display:block;height:146px;width:auto;filter:drop-shadow(0 2px 8px rgba(0,0,0,.35));}'
  + '.pkis-pre{display:none;}'
  + '.pkis .pkis-ttl{font-family:"Cairo",sans-serif !important;font-weight:800;font-size:44px;line-height:1.4;color:#fff;white-space:nowrap;'
  +   'text-shadow:0 2px 12px rgba(0,20,60,.5),0 0 18px rgba(200,225,255,.35);}'
  + '.pkis[data-l="en"] .pkis-ttl{font-family:Georgia,"Times New Roman",serif !important;font-style:italic;font-size:38px;}'
  + '.pkis .pkis-wish{font-family:"Cairo",sans-serif !important;font-weight:600;font-size:17px;line-height:1.4;color:#fff;opacity:.95;}'
  + '.pkis[data-l="en"] .pkis-wish{font-family:"Cairo",sans-serif !important;font-weight:700;font-size:12px;text-transform:uppercase;letter-spacing:3px;color:#e9eefc;}'
  + '.pkis-x{top:10px;right:10px;width:30px;height:30px;border-radius:10px;display:flex;align-items:center;justify-content:center;cursor:pointer;'
  +   'font-size:18px;line-height:1;border:1px solid rgba(255,255,255,.25);background:rgba(255,255,255,.12);color:#fff;backdrop-filter:blur(4px);}'
  + '.pkis-x:hover{background:rgba(255,255,255,.24);}'
  + '@container pkis (max-width:820px){.pkis{height:140px;background-position:78% 84%;}.pkis-cal{left:16px;}.pkis .pkis-ttl{font-size:30px;}.pkis[data-l="en"] .pkis-ttl{font-size:26px;}'
  +   '.pkis .pkis-wish{font-size:14px;}.pkis[data-l="en"] .pkis-wish{font-size:10px;}.pkis-cal img{height:118px;}.pkis-x{width:28px;height:28px;top:8px;right:8px;}}'
  + '@container pkis (max-width:560px){.pkis{background-position:left 15px center;}.pkis-cal{left:12px;}.pkis .pkis-ttl{font-size:18px;}.pkis[data-l="en"] .pkis-ttl{font-size:19px;}.pkis .pkis-wish{font-size:11px;}.pkis[data-l="en"] .pkis-wish{font-size:8px;letter-spacing:2px;}}'
  + '@media (prefers-reduced-motion:reduce){.pkis,.pkis *{animation:none !important;}}';

  function lang() { return document.documentElement.dir === 'rtl' ? 'ar' : 'en'; }
  var root;
  function texts() {
    var L = T[lang()];
    root.setAttribute('data-l', lang());
    var cal = root.querySelector('.pkis-cal');
    if (CALLI) cal.innerHTML = '<img src="' + CALLI + '" alt="' + T.ar.title + '">';
    else cal.innerHTML = (L.pre ? '<span class="pkis-pre"></span>' : '') + '<span class="pkis-ttl"></span><span class="pkis-wish"></span>';
    if (!CALLI) {
      if (L.pre) cal.querySelector('.pkis-pre').textContent = L.pre;
      cal.querySelector('.pkis-ttl').textContent = L.title;
      cal.querySelector('.pkis-wish').textContent = L.wish;
    }
    var x = root.querySelector('.pkis-x'); x.setAttribute('aria-label', L.close); x.title = L.close;
    root.setAttribute('aria-label', T.ar.title);
  }
  function stars() {
    var h = '';
    for (var i = 0; i < 26; i++) {
      var z = (Math.random() * 1.6 + .8).toFixed(1);
      h += '<i style="left:' + (Math.random() * 46).toFixed(1) + '%;top:' + (Math.random() * 55).toFixed(1) + '%;width:' + z + 'px;height:' + z + 'px;--d:' + (2 + Math.random() * 3).toFixed(1) + 's;--dl:-' + (Math.random() * 4).toFixed(1) + 's"></i>';
    }
    root.querySelector('.pkis-stars').innerHTML = h;
  }
  function shoot() {
    if (reduce || document.hidden) return;
    var all = root.querySelectorAll('.pkis-shoot'), s = all[0];
    if (s.classList.contains('go') && Date.now() - (s._t || 0) < 1200) s = all[1];
    s._t = Date.now();
    s.style.left = (6 + Math.random() * 50) + '%'; s.style.top = (8 + Math.random() * 28) + 'px';
    s.classList.remove('go'); void s.offsetWidth; s.classList.add('go');
  }
  function build() {
    var st = document.createElement('style'); st.textContent = css; document.head.appendChild(st);
    var wrap = document.createElement('div'); wrap.className = 'pkis-wrap';
    wrap.innerHTML = '<section class="pkis" role="region"><div class="pkis-glow" aria-hidden="true"></div><div class="pkis-stars" aria-hidden="true"></div>'
      + '<i class="pkis-shoot" aria-hidden="true"></i><i class="pkis-shoot" aria-hidden="true"></i><div class="pkis-cal"></div><button type="button" class="pkis-x">×</button></section>';
    var mount = document.getElementById('pkNyMount'), anchor = document.getElementById('broadcastBannerWrap');
    if (mount) mount.appendChild(wrap); else if (anchor) anchor.parentNode.insertBefore(wrap, anchor); else return;
    root = wrap.firstChild;
    stars(); texts();
    new MutationObserver(texts).observe(document.documentElement, { attributes: true, attributeFilter: ['dir', 'lang'] });
    root.querySelector('.pkis-x').onclick = function () {
      if (key) try { localStorage.setItem(key, '1'); } catch (e) {}
      root.classList.add('out'); setTimeout(function () { wrap.style.display = 'none'; }, 360);
    };
    setTimeout(shoot, 1200); setInterval(function () { shoot(); if (Math.random() < .4) setTimeout(shoot, 900); }, 4500);
  }
  function start() {
    if (started) return; started = true; window.__pkOcc = 'isra';
    document.querySelectorAll('.pkny-wrap').forEach(function (w) { w.style.display = 'none'; });   // the New Year banner steps aside
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', build); else build();
  }
  if (preview && !active) key = '';
  start();
})();
