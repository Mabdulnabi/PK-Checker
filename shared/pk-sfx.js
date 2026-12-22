/* PK Checker sounds (customer and admin dashboards).
   Every sound is drawn live with the Web Audio API: no audio files to load, nothing to license.
   PKSfx.play(name, { key, skipIf }) — key: played once per key; skipIf: { otherName: ms } skips this sound
   when that one played within ms (e.g. the top-up notice right after a purchase).
   localStorage 'pk-sfx' = 'off' silences everything. */
(function () {
  'use strict';
  let ctx = null, master = null;
  const last = {}, keys = new Set();
  let lastAny = 0, waiting = null;

  function ac() {
    if (ctx) return ctx;
    const C = window.AudioContext || window.webkitAudioContext;
    if (!C) return null;
    ctx = new C();
    const comp = ctx.createDynamicsCompressor();
    comp.threshold.value = -14; comp.ratio.value = 4;
    master = ctx.createGain(); master.gain.value = 0.9;
    master.connect(comp); comp.connect(ctx.destination);
    return ctx;
  }
  // Browsers keep audio locked until the first tap or key press on the page.
  const unlock = () => { const c = ac(); if (c && c.state === 'suspended') c.resume(); };
  ['pointerdown', 'keydown', 'touchstart'].forEach(ev => window.addEventListener(ev, unlock, { capture: true, passive: true }));

  // One note: frequency (optionally gliding), envelope, optional overtone.
  function tone(f, at, dur, o) {
    o = o || {};
    const t = ctx.currentTime + at;
    const osc = ctx.createOscillator(), g = ctx.createGain();
    osc.type = o.type || 'sine';
    osc.frequency.setValueAtTime(f, t);
    if (o.to) osc.frequency.exponentialRampToValueAtTime(o.to, t + (o.glide || dur));
    const v = o.vol == null ? 0.22 : o.vol, a = o.attack || 0.008;
    g.gain.setValueAtTime(0.0001, t);
    g.gain.exponentialRampToValueAtTime(v, t + a);
    g.gain.exponentialRampToValueAtTime(0.0001, t + dur);
    osc.connect(g); g.connect(master);
    osc.start(t); osc.stop(t + dur + 0.03);
    if (o.harm) tone(f * o.harm, at, dur * 0.7, { type: 'sine', vol: v * (o.harmVol || 0.25), to: o.to ? o.to * o.harm : 0, glide: o.glide, attack: a });
  }
  // Filtered noise: whooshes, clicks, knocks.
  function noise(at, dur, o) {
    o = o || {};
    const t = ctx.currentTime + at, n = Math.max(1, Math.floor(ctx.sampleRate * dur));
    const buf = ctx.createBuffer(1, n, ctx.sampleRate), d = buf.getChannelData(0);
    for (let i = 0; i < n; i++) d[i] = Math.random() * 2 - 1;
    const src = ctx.createBufferSource(); src.buffer = buf;
    const flt = ctx.createBiquadFilter(); flt.type = o.filter || 'bandpass'; flt.Q.value = o.q || 1.2;
    flt.frequency.setValueAtTime(o.f || 1500, t);
    if (o.to) flt.frequency.exponentialRampToValueAtTime(o.to, t + dur);
    const g = ctx.createGain(), v = o.vol == null ? 0.2 : o.vol;
    g.gain.setValueAtTime(0.0001, t);
    g.gain.exponentialRampToValueAtTime(v, t + (o.attack || dur * 0.35));
    g.gain.exponentialRampToValueAtTime(0.0001, t + dur);
    src.connect(flt); flt.connect(g); g.connect(master);
    src.start(t); src.stop(t + dur + 0.02);
  }

  const S = {
    // File sent for checking: a rising whoosh.
    submit() { noise(0, 0.42, { f: 350, to: 3200, q: 1.4, vol: 0.18, attack: 0.2 }); tone(320, 0.04, 0.38, { to: 960, vol: 0.09, glide: 0.34 }); },
    // Accepted by the check service: a crisp two-step "confirmed".
    accepted() { tone(1046.5, 0, 0.14, { type: 'triangle', vol: 0.16 }); tone(1568, 0.085, 0.24, { type: 'triangle', vol: 0.16, harm: 2 }); },
    // Reports received: a bright rising arpeggio (success).
    reports() { [523.25, 659.25, 783.99, 1046.5].forEach((f, i) => tone(f, i * 0.075, i === 3 ? 0.75 : 0.3, { vol: 0.17, harm: 2, harmVol: 0.3 })); },
    // AI Highlights ready: a quick high sparkle.
    highlights() { [1760, 2349.3, 2093, 2793.8, 2637, 3520].forEach((f, i) => tone(f, i * 0.045, 0.32 - i * 0.02, { vol: 0.1 - i * 0.008, harm: 1.5, harmVol: 0.2 })); noise(0, 0.35, { filter: 'highpass', f: 6000, vol: 0.03, attack: 0.05 }); },
    // Check failed / rejected: two soft falling notes.
    fail() { tone(440, 0, 0.22, { type: 'triangle', vol: 0.18, to: 415, glide: 0.2 }); tone(349.2, 0.17, 0.42, { type: 'triangle', vol: 0.18, to: 311, glide: 0.4 }); },
    // Cancelled: one low falling tone with a soft thump.
    cancel() { tone(330, 0, 0.36, { vol: 0.2, to: 150, glide: 0.34 }); noise(0, 0.12, { filter: 'lowpass', f: 500, vol: 0.12, attack: 0.01 }); },
    // Live chat message received: a double bubble pop.
    chat_in() { tone(620, 0, 0.1, { vol: 0.2, to: 1250, glide: 0.07 }); tone(840, 0.11, 0.14, { vol: 0.17, to: 1600, glide: 0.08 }); },
    // Message sent: a short airy swoosh.
    chat_out() { noise(0, 0.16, { filter: 'highpass', f: 1800, to: 5500, vol: 0.08, attack: 0.05 }); tone(990, 0.05, 0.08, { vol: 0.05 }); },
    // Generic notification: the soft two-note chime used before.
    notify() { tone(880, 0, 0.22, { vol: 0.22, harm: 2, harmVol: 0.3 }); tone(1318.5, 0.13, 0.34, { vol: 0.22, harm: 2, harmVol: 0.3 }); },
    // Broadcast from the admin: a slower three-note announcement chime.
    broadcast() { [659.25, 783.99, 1046.5].forEach((f, i) => tone(f, i * 0.2, 0.9, { vol: 0.16, harm: 3, harmVol: 0.18, attack: 0.012 })); },
    // Ticket (new ticket or reply): knock-knock.
    ticket() { [0, 0.15].forEach(at => { tone(190, at, 0.09, { vol: 0.28, to: 120, glide: 0.08 }); noise(at, 0.05, { f: 1100, q: 3, vol: 0.12, attack: 0.004 }); }); },
    // Ticket status changed: one clear bell.
    ticket_status() { tone(1318.5, 0, 0.6, { vol: 0.17, harm: 2.76, harmVol: 0.2 }); },
    // Purchase / payment succeeded: "ka-ching".
    purchase() { noise(0, 0.06, { filter: 'highpass', f: 3000, vol: 0.12, attack: 0.004 }); tone(1567.98, 0.05, 0.22, { type: 'triangle', vol: 0.14, harm: 2 }); tone(2093, 0.13, 0.6, { type: 'triangle', vol: 0.14, harm: 2, harmVol: 0.3 }); },
    // Wallet topped up / payment confirmed: falling coins.
    topup() { [1975.5, 2637, 2349.3, 3136].forEach((f, i) => tone(f, i * 0.07, 0.2, { type: 'triangle', vol: 0.1, harm: 1.5, harmVol: 0.2 })); },
    // Wallet deduction: a small falling blip.
    deduct() { tone(660, 0, 0.16, { type: 'triangle', vol: 0.12, to: 440, glide: 0.14 }); },
    // Humanized text ready: a soft rising glide ending in a twinkle.
    humanize() { tone(523.25, 0, 0.45, { vol: 0.12, to: 1046.5, glide: 0.38 }); tone(1568, 0.36, 0.3, { vol: 0.08, harm: 2 }); tone(2093, 0.44, 0.4, { vol: 0.07 }); },
    // Store item delivered: a little four-note gift motif.
    delivery() { [783.99, 987.77, 1174.66, 1567.98].forEach((f, i) => tone(f, i * 0.09, i === 3 ? 0.5 : 0.18, { type: 'triangle', vol: 0.13 })); },
    // Subscription ended: a soft falling pair.
    expired() { tone(880, 0, 0.25, { vol: 0.13, to: 830, glide: 0.2 }); tone(659.25, 0.18, 0.45, { vol: 0.13, to: 587, glide: 0.4 }); },
    // Review answered / review status: a light marimba pair.
    review() { tone(783.99, 0, 0.15, { type: 'triangle', vol: 0.15 }); tone(1046.5, 0.1, 0.3, { type: 'triangle', vol: 0.15 }); },
    // Admin: a customer submitted a file: a quick drop-in pluck.
    incoming() { tone(1250, 0, 0.12, { vol: 0.16, to: 620, glide: 0.1 }); tone(930, 0.1, 0.22, { type: 'triangle', vol: 0.13 }); },
    // Admin: needs your action (manual payment, manual highlights): two firm pings.
    attention() { [0, 0.16].forEach(at => tone(1318.5, at, 0.16, { type: 'square', vol: 0.06, harm: 2, harmVol: 0.15 })); tone(1760, 0.32, 0.3, { vol: 0.12 }); },
    // Admin: a new customer signed up: a welcoming rise.
    welcome() { [523.25, 659.25, 783.99].forEach((f, i) => tone(f, i * 0.1, i === 2 ? 0.5 : 0.2, { type: 'triangle', vol: 0.13 })); },
    // Admin: a customer came online: a very soft blip.
    online() { tone(1567.98, 0, 0.12, { vol: 0.05 }); },
  };

  function play(name, opt) {
    try {
      if (localStorage.getItem('pk-sfx') === 'off') return;
      const fn = S[name]; if (!fn) return;
      opt = opt || {};
      if (opt.key && keys.has(opt.key)) return;
      const now = Date.now();
      if (opt.skipIf) for (const k in opt.skipIf) if (last[k] && now - last[k] < opt.skipIf[k]) return;
      // Two events at once: the second one waits a moment (at most one waits; more are dropped).
      if (now - lastAny < 650) {
        if (!waiting) waiting = setTimeout(() => { waiting = null; play(name, opt); }, 650 - (now - lastAny) + 20);
        return;
      }
      if (opt.key) keys.add(opt.key);
      const c = ac(); if (!c) return;
      if (c.state === 'suspended') c.resume();
      lastAny = now; last[name] = now;
      fn();
    } catch (e) { /* sound is never allowed to break the page */ }
  }
  window.PKSfx = { play, names: Object.keys(S) };
})();
