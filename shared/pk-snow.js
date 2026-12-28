/* Falling snow over the whole page (pure CSS animation; this file only adds the layer and its style).
   Based on the "CSS Falling Snow" snippet of Pure CSS (purecss.com/falling-snow), free to use.
   - A fixed layer over the page that never takes clicks (pointer-events: none) and is hidden from
     screen readers (aria-hidden).
   - Three depths (small and faint far away, big and bright near), ten columns, varied speeds and
     starting points, so the flakes never fall in step.
   - Hidden while a full-screen layer is open (report viewer, Humanizer Studio, the tour) so it never
     sits over a document; paused for people who ask their system for less motion.
   - Off: set PK_SNOW = false below (or window.PK_SNOW_OFF = true before this file loads). */
(function () {
  var PK_SNOW = true;
  if (!PK_SNOW || window.PK_SNOW_OFF || window.__pkSnow) return;
  window.__pkSnow = true;
  var N = 30;
  var css = ''
    + '.pk-snow{position:fixed;inset:0;z-index:60;pointer-events:none;overflow:hidden;}'
    + 'html.rv-lock .pk-snow,html.hzx-lock .pk-snow,html.pk-touring .pk-snow{display:none;}'
    + '.pk-snow .pk-flake{position:absolute;top:0;bottom:0;width:var(--size);'
    + 'animation:pk-fs-fall linear infinite;'
    + 'animation-duration:calc(var(--fall) * var(--speed) * var(--pace,1));'
    + 'animation-delay:calc(var(--fall) * var(--speed) * var(--pace,1) * var(--start) * -1);}'
    + '.pk-snow .pk-flake::before{content:"";position:absolute;bottom:100%;left:0;width:var(--size);height:var(--size);'
    + 'border-radius:50%;background:#fff;opacity:var(--glow,1);'
    + 'box-shadow:0 0 4px 1px rgba(96,132,184,.8),0 1px 2px rgba(40,70,120,.35);'
    + 'animation:pk-fs-sway ease-in-out infinite alternate;animation-duration:var(--sway);'
    + 'animation-delay:calc(var(--sway) * var(--start) * -2);}'
    // depth: far, middle, near
    + '.pk-snow .pk-flake:nth-child(3n+1){--size:3px;--glow:.6;--fall:15s;--sway:4.2s;}'
    + '.pk-snow .pk-flake:nth-child(3n+2){--size:5px;--glow:.85;--fall:10.5s;--sway:3.4s;}'
    + '.pk-snow .pk-flake:nth-child(3n){--size:8px;--glow:1;--fall:7.5s;--sway:2.7s;}'
    // columns
    + '.pk-snow .pk-flake:nth-child(10n+1){left:3%;}.pk-snow .pk-flake:nth-child(10n+2){left:13%;}'
    + '.pk-snow .pk-flake:nth-child(10n+3){left:22%;}.pk-snow .pk-flake:nth-child(10n+4){left:32%;}'
    + '.pk-snow .pk-flake:nth-child(10n+5){left:41%;}.pk-snow .pk-flake:nth-child(10n+6){left:51%;}'
    + '.pk-snow .pk-flake:nth-child(10n+7){left:60%;}.pk-snow .pk-flake:nth-child(10n+8){left:70%;}'
    + '.pk-snow .pk-flake:nth-child(10n+9){left:79%;}.pk-snow .pk-flake:nth-child(10n){left:89%;}'
    // speed and a small nudge
    + '.pk-snow .pk-flake:nth-child(4n+1){--speed:1;}'
    + '.pk-snow .pk-flake:nth-child(4n+2){--speed:1.17;margin-left:3%;}'
    + '.pk-snow .pk-flake:nth-child(4n+3){--speed:.88;margin-left:-2%;}'
    + '.pk-snow .pk-flake:nth-child(4n){--speed:1.08;margin-left:5%;}'
    // starting point in the fall
    + '.pk-snow .pk-flake:nth-child(7n+1){--start:.05;}.pk-snow .pk-flake:nth-child(7n+2){--start:.62;}'
    + '.pk-snow .pk-flake:nth-child(7n+3){--start:.31;}.pk-snow .pk-flake:nth-child(7n+4){--start:.87;}'
    + '.pk-snow .pk-flake:nth-child(7n+5){--start:.44;}.pk-snow .pk-flake:nth-child(7n+6){--start:.18;}'
    + '.pk-snow .pk-flake:nth-child(7n){--start:.73;}'
    + '@keyframes pk-fs-fall{from{transform:translateY(0);opacity:0;}10%{opacity:1;}88%{opacity:1;}'
    + 'to{transform:translateY(calc(100% + 12px));opacity:0;}}'
    + '@keyframes pk-fs-sway{from{transform:translateX(-160%);}to{transform:translateX(160%);}}'
    // phones: fewer flakes on a narrow screen
    + '@media (max-width:640px){.pk-snow .pk-flake:nth-child(n+19){display:none;}}'
    + '@media (prefers-reduced-motion:reduce){.pk-snow .pk-flake,.pk-snow .pk-flake::before{animation-play-state:paused;}}'
    + '@media print{.pk-snow{display:none;}}';
  function mount() {
    if (document.querySelector('.pk-snow')) return;
    var st = document.createElement('style'); st.id = 'pkSnowCss'; st.textContent = css;
    document.head.appendChild(st);
    var stage = document.createElement('div');
    stage.className = 'pk-snow'; stage.setAttribute('aria-hidden', 'true');
    var html = ''; for (var i = 0; i < N; i++) html += '<span class="pk-flake"></span>';
    stage.innerHTML = html;
    document.body.appendChild(stage);
  }
  if (document.body) mount(); else document.addEventListener('DOMContentLoaded', mount);
})();
