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
  // 'crystal' = six-armed snowflakes that turn as they drift (the page's last demo); 'dots' = round flakes.
  var PK_SNOW_STYLE = 'crystal';
  // How far down the screen the snow falls (0.25 = the top quarter); it fades out before that line.
  // The fall is quicker in a shorter band, so the flakes keep about the same speed. 1 = the whole screen.
  var PK_SNOW_ZONE = 0.25;
  if (!PK_SNOW || window.PK_SNOW_OFF || window.__pkSnow) return;
  window.__pkSnow = true;
  var N = 30;
  // Crystals: three bars (0, 60 and 120 degrees) and a centre dot, cut to a circle; each flake's size comes
  // from its layer's font-size; it drifts side to side (translate) and turns (rotate) while it falls.
  var bar = function (deg) { return 'linear-gradient(' + deg + 'deg,transparent calc(50% - .055em),#fff calc(50% - .055em) calc(50% + .055em),transparent calc(50% + .055em))'; };
  var crystal = ''
    + '.pk-snow .pk-flake{width:1em;}'
    + '.pk-snow .pk-flake:nth-child(3n+1){font-size:9px;--fall:16s;--sway:4.6s;--spin:11s;}'
    + '.pk-snow .pk-flake:nth-child(3n+2){font-size:13px;--fall:11.5s;--sway:3.8s;--spin:8s;}'
    + '.pk-snow .pk-flake:nth-child(3n){font-size:21px;--fall:8.5s;--sway:3s;--spin:6s;}'
    + '.pk-snow .pk-flake::before{width:1em;height:1em;border-radius:50%;box-shadow:none;'
    + 'background:radial-gradient(circle,#fff 0 .11em,transparent .12em),' + bar(90) + ',' + bar(30) + ',' + bar(150) + ';'
    + 'filter:drop-shadow(0 0 1.5px rgba(70,110,170,.9)) drop-shadow(0 1px 1px rgba(40,70,120,.35));'
    + 'animation:pk-fs-drift ease-in-out infinite alternate,pk-fs-spin linear infinite;'
    + 'animation-duration:var(--sway),var(--spin);'
    + 'animation-delay:calc(var(--sway) * var(--start) * -2),calc(var(--spin) * var(--start) * -1);}'
    + '.pk-snow .pk-flake:nth-child(2n)::before{animation-direction:alternate,reverse;}'
    + '@keyframes pk-fs-drift{from{translate:-100% 0;}to{translate:100% 0;}}'
    + '@keyframes pk-fs-spin{from{rotate:0deg;}to{rotate:360deg;}}';
  var css = ''
    + '.pk-snow{position:fixed;left:0;right:0;top:0;height:' + (PK_SNOW_ZONE * 100) + 'vh;z-index:60;pointer-events:none;overflow:hidden;'
    + (PK_SNOW_ZONE < 1 ? '-webkit-mask-image:linear-gradient(#000 55%,transparent);mask-image:linear-gradient(#000 55%,transparent);}'
                        + '.pk-snow .pk-flake{--pace:' + Math.max(0.3, PK_SNOW_ZONE * 1.6).toFixed(2) + ';}' : '}')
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
    + (PK_SNOW_STYLE === 'crystal' ? crystal : '')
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
