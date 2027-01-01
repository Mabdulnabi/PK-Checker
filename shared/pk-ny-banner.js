/* New Year 2027 banner: a slim animated card at the top of every dashboard tab.
   - Background: the Cairo skyline with the Sphinx (assets/ny/egypt-skyline-sphinx.png) used as a mask, so its colour follows the scene.
   - Day scene: sun, drifting clouds and fireworks. Night scene (evening hours, or the dark theme): moon, stars and fireworks.
   - Fireworks: fireworks-js (MIT, loaded from jsdelivr): real rockets, trails and glowing bursts, drawn on the
     banner's own canvas, paused while the banner is off screen or the tab is hidden, off for people who ask for less motion.
   - Arabic / English follow the page direction; the customer's name comes from the dashboard's currentUser.
   - The close button hides it for the rest of the season (localStorage). Shown until PKNY_END; ?ny=1 previews it any time.
   - Off: set window.PK_NY_OFF = true before this file loads. */
(function () {
  var PKNY_END = new Date('2027-01-16T00:00:00+02:00');
  var KEY = 'pkny2027_closed';
  var preview = /[?&]ny=1\b/.test(location.search);
  if (window.PK_NY_OFF || window.__pkNy || window.__pkOcc) return;   // another occasion banner (e.g. Isra and Mi'raj) has the slot
  if (!preview && (Date.now() >= PKNY_END.getTime() || localStorage.getItem(KEY) === '1')) return;
  window.__pkNy = true;

  var T = {
    ar: { pill: 'عام جديد سعيد 2027', hi: 'أهلاً بك مجدداً', thanks: 'شكرًا لكونك جزءًا من رحلتنا خلال العام الماضي.', close: 'إغلاق' },
    en: { pill: 'Happy New Year 2027', hi: 'Welcome back', thanks: 'Thanks for being part of our journey last year.', close: 'Close' }
  };
  var SKY = '/assets/ny/egypt-skyline-sphinx.png', SKY_FAR = '/assets/ny/egypt-skyline-base.png';
  var reduce = window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches;

  var css = ''
  + '.pkny-wrap{width:100%;max-width:1180px;box-sizing:border-box;flex-shrink:0;container:pkny/inline-size;margin:0 auto;padding:16px 24px 0;}'
  + '@media (max-width:700px){.pkny-wrap{padding:12px 14px 0;}}'
  + '.pkny{position:relative;height:112px;border-radius:20px;overflow:hidden;isolation:isolate;font-family:"Cairo",system-ui,sans-serif;'
  +   'box-shadow:0 14px 34px -22px rgba(15,23,80,.75),0 0 0 1px rgba(255,255,255,.06) inset;animation:pkny-in .7s cubic-bezier(.2,.8,.2,1) both;}'
  + '.pkny.out{animation:pkny-out .35s ease forwards;}'
  + '@keyframes pkny-in{from{opacity:0;transform:translateY(-10px) scale(.985);}to{opacity:1;transform:none;}}'
  + '@keyframes pkny-out{to{opacity:0;transform:translateY(-8px);height:0;margin:0;}}'
  + '.pkny > *{position:absolute;}'
  + '.pkny-sky{inset:0;z-index:0;transition:background .6s;}'
  + '.pkny[data-mode="night"] .pkny-sky{background:radial-gradient(120% 140% at 88% 10%,rgba(255,196,77,.20),transparent 45%),radial-gradient(70% 90% at 62% 120%,rgba(120,110,255,.35),transparent 70%),linear-gradient(180deg,#070b2b 0%,#15206a 58%,#34409e 100%);}'
  + '.pkny[data-mode="day"] .pkny-sky{background:radial-gradient(90% 120% at 50% -10%,rgba(255,236,160,.55),transparent 55%),linear-gradient(180deg,#4aa6ff 0%,#9bd3ff 58%,#ffe3b0 100%);}'
  /* stars + moon (night) */
  + '.pkny-stars{inset:0;z-index:1;pointer-events:none;}'
  + '.pkny-stars i{position:absolute;border-radius:50%;background:#fff;opacity:.2;animation:pkny-tw var(--d) ease-in-out infinite;animation-delay:var(--dl);}'
  + '.pkny-stars b{position:absolute;color:#ffd36b;font-size:var(--s);line-height:1;font-weight:400;animation:pkny-tw var(--d) ease-in-out infinite;animation-delay:var(--dl);text-shadow:0 0 6px rgba(255,211,107,.9);}'
  + '@keyframes pkny-tw{0%,100%{opacity:.15;transform:scale(.7);}50%{opacity:1;transform:scale(1.15);}}'
  + '.pkny-moon{z-index:1;top:16px;inset-inline-end:656px;width:30px;height:30px;border-radius:50%;box-shadow:9px -4px 0 0 #fde9a8;'
  +   'filter:drop-shadow(0 0 10px rgba(253,233,168,.75));transform:rotate(-18deg);animation:pkny-float 6s ease-in-out infinite;}'
  + '.pkny[data-mode="day"] .pkny-stars,.pkny[data-mode="day"] .pkny-moon{display:none;}'
  /* sun + clouds (day) */
  + '.pkny-sun{z-index:1;top:-14px;inset-inline-end:640px;width:58px;height:58px;}'
  + '.pkny-sun .r{position:absolute;inset:-16px;border-radius:50%;background:repeating-conic-gradient(from 0deg,rgba(255,214,102,.55) 0 7deg,transparent 7deg 22deg);'
  +   '-webkit-mask:radial-gradient(circle,transparent 38%,#000 40%,transparent 72%);mask:radial-gradient(circle,transparent 38%,#000 40%,transparent 72%);animation:pkny-spin 26s linear infinite;}'
  + '.pkny-sun .c{position:absolute;inset:11px;border-radius:50%;background:radial-gradient(circle at 40% 38%,#fffbe0,#ffd84d 55%,#ffb21e);'
  +   'box-shadow:0 0 30px 10px rgba(255,205,70,.55);animation:pkny-pulse 4s ease-in-out infinite;}'
  + '@keyframes pkny-spin{to{transform:rotate(360deg);}}'
  + '@keyframes pkny-pulse{0%,100%{box-shadow:0 0 26px 8px rgba(255,205,70,.5);}50%{box-shadow:0 0 38px 14px rgba(255,205,70,.7);}}'
  + '.pkny-clouds{inset:0;z-index:1;pointer-events:none;}'
  + '.pkny-clouds i{position:absolute;display:block;width:var(--w);height:calc(var(--w)*.32);top:var(--t);left:-20%;border-radius:999px;background:#fff;opacity:var(--o);'
  +   'filter:drop-shadow(0 4px 6px rgba(40,90,160,.18));animation:pkny-drift var(--d) linear infinite;animation-delay:var(--dl);}'
  + '.pkny-clouds i::before,.pkny-clouds i::after{content:"";position:absolute;background:#fff;border-radius:50%;}'
  + '.pkny-clouds i::before{width:48%;height:150%;left:16%;bottom:20%;}'
  + '.pkny-clouds i::after{width:34%;height:120%;left:50%;bottom:25%;}'
  + '@keyframes pkny-drift{from{transform:translateX(0);}to{transform:translateX(calc(1180px + 140%));}}'
  + '.pkny[data-mode="night"] .pkny-sun,.pkny[data-mode="night"] .pkny-clouds{display:none;}'
  + '@keyframes pkny-float{0%,100%{translate:0 0;}50%{translate:0 -3px;}}'
  /* fireworks + skyline */
  + '.pkny-fx{inset:0;z-index:2;pointer-events:none;}.pkny-fx canvas{display:block;width:100%;height:100%;}.pkny[data-mode="night"] .pkny-fx{filter:drop-shadow(0 0 4px rgba(255,255,255,.35));}'
  + '.pkny-city{z-index:3;bottom:0;inset-inline-end:228px;width:370px;height:116px;pointer-events:none;'
  +   '-webkit-mask:url(' + SKY + ') no-repeat bottom center/contain;mask:url(' + SKY + ') no-repeat bottom center/contain;}'
  + '.pkny-ground{z-index:3;left:0;right:0;bottom:0;height:4px;}'
  // Distant city: the skyline repeated across the whole banner, lighter, so the background is a full panorama.
  + '.pkny-far{z-index:2;left:0;right:0;bottom:0;height:84px;pointer-events:none;'
  +   '-webkit-mask:url(' + SKY_FAR + ') repeat-x left bottom/auto 100%,linear-gradient(var(--fd),transparent 8%,#000 46%);-webkit-mask-composite:source-in;'
  +   'mask:url(' + SKY_FAR + ') repeat-x left bottom/auto 100%,linear-gradient(var(--fd),transparent 8%,#000 46%);mask-composite:intersect;}'
  + '.pkny{--fd:to right;}[dir="rtl"] .pkny{--fd:to left;}'
  + '.pkny[data-mode="night"] .pkny-far{background:#ffffff;opacity:.16;}'
  + '.pkny[data-mode="day"] .pkny-far{background:linear-gradient(180deg,#a9c9f0,#8fb3e4);opacity:.8;}'
  + '.pkny[data-mode="night"] .pkny-city,.pkny[data-mode="night"] .pkny-ground{background:linear-gradient(180deg,#ffffff,#e4e9ff);}'
  + '.pkny[data-mode="night"] .pkny-city{filter:drop-shadow(0 0 6px rgba(190,205,255,.45));}'
  + '.pkny[data-mode="day"] .pkny-city,.pkny[data-mode="day"] .pkny-ground{background:linear-gradient(180deg,#2b4fa8,#182f72 70%);}'
  /* text */
  + '.pkny-txt{z-index:4;inset-inline-start:26px;top:13px;max-width:calc(100% - 740px);display:flex;flex-direction:column;align-items:flex-start;gap:3px;}'
  + '.pkny-pill{display:inline-flex;align-items:center;gap:6px;font-size:12px;font-weight:800;padding:2px 12px;border-radius:999px;white-space:nowrap;}'
  + '.pkny-pill em{font-style:normal;font-size:10px;}'
  + '.pkny-hi{margin:0;font-size:21px;font-weight:900;line-height:1.35;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:100%;}'
  + '.pkny-th{margin:0;font-size:13px;font-weight:600;line-height:1.5;}'
  + '.pkny[data-mode="night"] .pkny-pill{color:#ffd36b;background:rgba(255,211,107,.08);border:1px solid rgba(255,211,107,.45);}'
  + '.pkny[data-mode="night"] .pkny-hi{color:#fff;text-shadow:0 2px 10px rgba(0,0,0,.35);}'
  + '.pkny[data-mode="night"] .pkny-th{color:rgba(226,232,255,.85);}'
  + '.pkny[data-mode="day"] .pkny-pill{color:#9a5b00;background:rgba(255,255,255,.75);border:1px solid #E8A020;}'
  + '.pkny[data-mode="day"] .pkny-hi{color:#0b1d4d;text-shadow:0 1px 0 rgba(255,255,255,.6);}'
  + '.pkny[data-mode="day"] .pkny-th{color:#1e3a78;}'
  /* gold 2027 */
  + '.pkny-yr{z-index:4;inset-inline-end:62px;top:50%;transform:translateY(-54%);display:flex;gap:1px;}'
  + '[dir="rtl"] .pkny-yr{flex-direction:row-reverse;}'
  + '.pkny-yr span{display:block;font-size:56px;font-weight:900;line-height:1;letter-spacing:-1px;font-family:"Cairo",system-ui,sans-serif;'
  +   'background:linear-gradient(100deg,#fff3c4 0%,#ffd45a 22%,#f2a900 45%,#fff1b8 52%,#e69b00 62%,#ffcf4d 100%);background-size:220% 100%;'
  +   '-webkit-background-clip:text;background-clip:text;color:transparent;-webkit-text-stroke:1px rgba(140,80,0,.55);'
  +   'filter:drop-shadow(0 3px 0 #a3600a) drop-shadow(0 8px 14px rgba(255,180,40,.40));'
  +   'animation:pkny-bob 3.2s ease-in-out infinite,pkny-shine 5s linear infinite;}'
  + '.pkny-yr span:nth-child(2){animation-delay:.2s,0s;}.pkny-yr span:nth-child(3){animation-delay:.4s,0s;}.pkny-yr span:nth-child(4){animation-delay:.6s,0s;}'
  + '.pkny-yr::before,.pkny-yr::after{content:"✦";position:absolute;color:#ffd36b;font-size:14px;text-shadow:0 0 8px #ffd36b;animation:pkny-tw 2.4s ease-in-out infinite;}'
  + '.pkny-yr::before{left:-14px;top:2px;}.pkny-yr::after{right:-12px;top:-4px;animation-delay:1.1s;}'
  + '@keyframes pkny-bob{0%,100%{transform:translateY(0);}50%{transform:translateY(-4px);}}'
  + '@keyframes pkny-shine{from{background-position:120% 0;}to{background-position:-100% 0;}}'
  /* close */
  + '.pkny-x{z-index:5;top:10px;inset-inline-end:10px;width:30px;height:30px;border-radius:10px;display:flex;align-items:center;justify-content:center;cursor:pointer;'
  +   'font-size:18px;line-height:1;border:1px solid rgba(255,255,255,.25);background:rgba(255,255,255,.12);color:#fff;backdrop-filter:blur(4px);transition:background .2s,transform .2s;}'
  + '.pkny-x:hover{background:rgba(255,255,255,.24);transform:scale(1.06);}'
  + '.pkny[data-mode="day"] .pkny-x{color:#0b1d4d;border-color:rgba(11,29,77,.18);background:rgba(255,255,255,.55);}'
  /* narrower screens */
  // Sizes follow the banner's own width (the sidebar changes it), not the screen's.
  + '@container pkny (max-width:1000px){.pkny-city{inset-inline-end:180px;width:200px;height:62px;}.pkny-yr span{font-size:44px;}.pkny-yr{inset-inline-end:52px;}.pkny-txt{max-width:calc(100% - 516px);}.pkny-sun{inset-inline-end:408px;}.pkny-moon{inset-inline-end:414px;}}'
  + '@container pkny (max-width:820px){.pkny{height:128px;border-radius:16px;}.pkny-txt{inset-inline-start:14px;max-width:calc(100% - 86px);top:10px;}'
  +   '.pkny-hi{font-size:17px;}.pkny-th{font-size:11.5px;max-width:100%;}.pkny-pill{font-size:11px;}'
  +   '.pkny-city{inset-inline-end:-10px;width:170px;height:48px;opacity:.6;}.pkny-far{height:64px;}.pkny-yr{top:10px;transform:none;inset-inline-end:48px;}.pkny-yr span{font-size:26px;-webkit-text-stroke:.6px rgba(140,80,0,.55);filter:drop-shadow(0 2px 0 #a3600a);}'
  +   '.pkny-yr::before,.pkny-yr::after{display:none;}.pkny-x{top:8px;inset-inline-end:8px;width:28px;height:28px;}.pkny-moon{top:46px;inset-inline-end:24px;width:24px;height:24px;box-shadow:7px -3px 0 0 #fde9a8;}.pkny-sun{top:44px;inset-inline-end:16px;width:34px;height:34px;}.pkny-sun .r{display:none;}.pkny-sun .c{inset:0;}}'
  + '@media (prefers-reduced-motion:reduce){.pkny,.pkny *{animation:none !important;}}';

  function lang() { return document.documentElement.dir === 'rtl' ? 'ar' : 'en'; }
  function isNight() {
    if (document.documentElement.getAttribute('data-theme') === 'dark') return true;
    var h = new Date().getHours(); return h >= 18 || h < 6;
  }
  function userName() {
    try { if (typeof currentUser !== 'undefined' && currentUser && currentUser.name) return String(currentUser.name).trim(); } catch (e) {}
    return (localStorage.getItem('prokeys-user-name') || '').trim();
  }

  var root, fx = null, visible = true, built = false;

  function texts() {
    var L = T[lang()], n = userName();
    root.querySelector('.pkny-pill span').textContent = L.pill;
    var hi = root.querySelector('.pkny-hi');
    hi.textContent = '';
    hi.append(L.hi + (n ? (lang() === 'ar' ? '، ' : ', ') : ''));
    if (n) { var b = document.createElement('bdi'); b.textContent = n; hi.append(b); }
    hi.append('!');
    hi.title = hi.textContent;
    root.querySelector('.pkny-th').textContent = L.thanks;
    var x = root.querySelector('.pkny-x'); x.setAttribute('aria-label', L.close); x.title = L.close;
    root.setAttribute('aria-label', L.pill);
  }
  function mode() { root.setAttribute('data-mode', isNight() ? 'night' : 'day'); }

  function sky() {
    var s = root.querySelector('.pkny-stars'), h = '';
    for (var i = 0; i < 46; i++) {
      var z = (Math.random() * 1.8 + .8).toFixed(1);
      h += '<i style="left:' + (Math.random() * 100).toFixed(1) + '%;top:' + (Math.random() * 78).toFixed(1) + '%;width:' + z + 'px;height:' + z + 'px;--d:' + (2 + Math.random() * 3).toFixed(1) + 's;--dl:-' + (Math.random() * 4).toFixed(1) + 's"></i>';
    }
    for (var j = 0; j < 6; j++) {
      h += '<b style="left:' + (8 + Math.random() * 84).toFixed(1) + '%;top:' + (6 + Math.random() * 50).toFixed(1) + '%;--s:' + (8 + Math.random() * 6).toFixed(0) + 'px;--d:' + (2.2 + Math.random() * 2).toFixed(1) + 's;--dl:-' + (Math.random() * 3).toFixed(1) + 's">✦</b>';
    }
    s.innerHTML = h;
    var c = root.querySelector('.pkny-clouds'), ch = '';
    [[52, '14%', .95, 46, 0], [36, '36%', .8, 62, -20], [64, '6%', .9, 75, -48], [40, '46%', .7, 54, -34]].forEach(function (k) {
      ch += '<i style="--w:' + k[0] + 'px;--t:' + k[1] + ';--o:' + k[2] + ';--d:' + k[3] + 's;--dl:' + k[4] + 's"></i>';
    });
    c.innerHTML = ch;
  }

  // Fireworks: fireworks-js (MIT, https://fireworks.js.org): real rockets with trails, glowing bursts and flicker.
  function loadFw(cb) {
    if (window.Fireworks && (window.Fireworks.Fireworks || window.Fireworks.default)) return cb();
    var s = document.createElement('script');
    s.src = 'https://cdn.jsdelivr.net/npm/fireworks-js@2.10.8/dist/index.umd.js';
    s.onload = cb; document.head.appendChild(s);
  }
  function fwOpts() {
    var night = root.getAttribute('data-mode') === 'night', rtl = lang() === 'ar', narrow = root.clientWidth < 700;
    // Launch over the open sky (the middle and the skyline side), not over the text.
    var pt = narrow ? { min: 15, max: 85 } : (rtl ? { min: 8, max: 60 } : { min: 40, max: 92 });
    return {
      autoresize: true, opacity: night ? .35 : .45, acceleration: 1.03, friction: .96, gravity: 1.35,
      particles: night ? 64 : 52, traceLength: 3, traceSpeed: 6, explosion: night ? 5 : 4, intensity: night ? 16 : 11, flickering: night ? 55 : 35,
      lineStyle: 'round', hue: { min: 0, max: 360 }, delay: { min: 40, max: 75 }, rocketsPoint: pt,
      lineWidth: { explosion: { min: 1, max: night ? 2.6 : 3 }, trace: { min: .8, max: 1.6 } },
      brightness: night ? { min: 55, max: 80 } : { min: 42, max: 55 }, decay: { min: .016, max: .028 },
      mouse: { click: false, move: false, max: 1 }
    };
  }
  function fxSync() {
    if (!fx) return;
    var run = visible && !document.hidden && root.isConnected;
    if (run && !fx.isRunning) fx.start(); else if (!run && fx.isRunning) fx.stop();
  }
  function startFx() {
    if (reduce) return;
    loadFw(function () {
      var F = window.Fireworks && (window.Fireworks.Fireworks || window.Fireworks.default);
      if (!F || !root.isConnected) return;
      fx = new F(root.querySelector('.pkny-fx'), fwOpts());
      fxSync();
      document.addEventListener('visibilitychange', fxSync);
    });
  }

  function close() {
    try { localStorage.setItem(KEY, '1'); } catch (e) {}
        var wrap = root.parentNode;
    root.classList.add('out');
    setTimeout(function () { wrap.style.display = 'none'; try { fx && fx.stop(true); } catch (e) {} }, 360);
  }

  function build() {
    if (built) return; built = true;
    var st = document.createElement('style'); st.id = 'pkny-css'; st.textContent = css; document.head.appendChild(st);
    var wrap = document.createElement('div'); wrap.className = 'pkny-wrap';
    wrap.innerHTML = '<section class="pkny" role="region">'
      + '<div class="pkny-sky"></div><div class="pkny-stars" aria-hidden="true"></div><div class="pkny-moon" aria-hidden="true"></div>'
      + '<div class="pkny-sun" aria-hidden="true"><i class="r"></i><i class="c"></i></div><div class="pkny-clouds" aria-hidden="true"></div>'
      + '<div class="pkny-fx" aria-hidden="true"></div>'
      + '<div class="pkny-far" aria-hidden="true"></div><div class="pkny-city" aria-hidden="true"></div><div class="pkny-ground" aria-hidden="true"></div>'
      + '<div class="pkny-txt"><span class="pkny-pill"><em>✦</em><span></span></span><h3 class="pkny-hi"></h3><p class="pkny-th"></p></div>'
      + '<div class="pkny-yr" aria-hidden="true"><span>2</span><span>0</span><span>2</span><span>7</span></div>'
      + '<button type="button" class="pkny-x">×</button></section>';
    // Dashboard: above every tab's content. Other pages can place <div id="pkNyMount"></div> where it should go.
    var mount = document.getElementById('pkNyMount'), anchor = document.getElementById('broadcastBannerWrap');
    if (mount) mount.appendChild(wrap);
    else if (anchor) anchor.parentNode.insertBefore(wrap, anchor);
    else return;
    root = wrap.firstChild;
    root.querySelector('.pkny-x').onclick = close;
    sky(); mode(); texts();
    // Language and theme switches re-render in place.
    new MutationObserver(function () { mode(); texts(); if (fx) fx.updateOptions(fwOpts()); }).observe(document.documentElement, { attributes: true, attributeFilter: ['dir', 'data-theme', 'lang'] });
    setInterval(mode, 60000);
    // The name arrives after the profile loads.
    var tries = 0, t = setInterval(function () { texts(); if (userName() || ++tries > 30) clearInterval(t); }, 1000);
    if ('IntersectionObserver' in window) new IntersectionObserver(function (e) { visible = e[0].isIntersecting; fxSync(); }).observe(root);
    startFx();
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', build); else build();
})();
