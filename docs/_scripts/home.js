/* Ana sayfanın canlandırmaları. Kitaplık yok. Her sahne HTML'de SON hâliyle durur; burada başa alınır, ekrana girince bir kez oynar.
   "Hareketi azalt" açıksa ya da IntersectionObserver yoksa hiçbir şey başa alınmaz. */
(function () {
  var doc = document, TR = doc.documentElement.lang === 'tr';
  var still = matchMedia('(prefers-reduced-motion:reduce)').matches || !('IntersectionObserver' in window);
  function all(q, el) { return [].slice.call((el || doc).querySelectorAll(q)); }
  function say(tr, en) { return TR ? tr : en; }

  /* Ekrana girince bir kez: uzun sahnelerde üst kenar ekranın dörtte üçüne gelince. */
  function onceSeen(el, run) {
    var io = new IntersectionObserver(function (e) {
      if (!e.some(function (x) { return x.isIntersecting; })) return;
      io.disconnect(); run();
    }, { rootMargin: '0px 0px -28% 0px' });
    io.observe(el);
  }

  /* ── Adım adım sahneler ── */
  function Scene(el) {
    var times = el.dataset.scene.split(',').map(Number), last = times.length, timers = [], now = last;
    var parts = all('[data-in],[data-out],[data-on],[data-type]', el).map(function (p) {
      var d = p.dataset;
      return { el: p, from: +d.in || 0, to: +d.out || 0, on: +d.on || 0, type: +d.type || 0, text: d.type ? p.textContent : '' };
    });
    function clear() { timers.forEach(clearTimeout); timers = []; }
    /* Yazılmamış kısım görünmez ama yerini tutar: yazı uzadıkça altındakiler kaymaz. */
    function typed(p, n) {
      var a = doc.createElement('span'), b = doc.createElement('span');
      a.className = 'typing'; b.className = 'rest';
      a.textContent = p.text.slice(0, n); b.textContent = p.text.slice(n);
      p.el.textContent = '';
      if (n) p.el.appendChild(a);
      p.el.appendChild(b);
    }
    function type(p) {
      var i = 0, step = Math.max(18, Math.min(60, 1000 / p.text.length));
      (function next() {
        if (++i > p.text.length) { p.el.textContent = p.text; return; }
        typed(p, i); timers.push(setTimeout(next, step));
      })();
    }
    function show(n, moving) {
      now = n;
      parts.forEach(function (p) {
        if (p.to) p.el.classList.toggle('show', n >= p.from && n < p.to);
        else if (p.from) p.el.classList.toggle('no-yet', n < p.from);
        if (p.on) p.el.classList.toggle('on', n >= p.on);
        if (!p.type) return;
        if (n === p.type && moving) type(p);
        else if (n < p.type) typed(p, 0);
        else if (!moving) p.el.textContent = p.text;
      });
    }
    var self = this;
    this.playing = function () { return now < last; };
    this.reset = function () { clear(); show(0); };
    this.finish = function () { clear(); show(last); self.changed(); };
    this.play = function () {
      self.reset(); self.changed();
      times.forEach(function (t, i) { timers.push(setTimeout(function () { show(i + 1, true); if (i + 1 === last) self.changed(); }, t)); });
    };
    this.changed = function () {};
  }

  /* Oynarken "Sona geç", bitince "Yeniden oynat". */
  function control(scene, after) {
    var b = doc.createElement('button');
    b.type = 'button'; b.className = 'replay';
    scene.changed = function () {
      var p = scene.playing();
      b.innerHTML = '<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
        (p ? '<path d="M5 4l8 6-8 6zM16 4v12"/>' : '<path d="M4 10a6 6 0 1 0 2-4.500M4 3v4h4"/>') + '</svg>' +
        (p ? say('Sona geç', 'Skip to the end') : say('Yeniden oynat', 'Play again'));
    };
    b.addEventListener('click', function () { scene.playing() ? scene.finish() : scene.play(); });
    after.insertAdjacentElement('afterend', b);
    scene.changed();
  }

  all('[data-scene]').forEach(function (el) {
    if (still) return;
    var s = new Scene(el);
    control(s, el);
    s.reset(); s.changed();
    onceSeen(el, s.play);
  });

  /* ── Giriş: üç servis, bir site ── */
  (function () {
    var bench = doc.querySelector('.bench'), units = all('.unit', bench), order = ['apache', 'php', 'db'], timers = [];
    function set(u, on) {
      u.setAttribute('aria-pressed', on);
      var w = bench.querySelector('[data-wire="' + u.dataset.unit + '"]');
      w.classList.toggle('on', on); w.classList.remove('go');
    }
    function update(pulse) {
      var off = order.filter(function (k, i) { return units[i].getAttribute('aria-pressed') !== 'true'; });
      var state = off[0] || 'ok', main = bench.querySelector('[data-wire="all"]');
      bench.dataset.state = state;
      all('.screen', bench).forEach(function (s) { s.hidden = s.dataset.for !== state; });
      main.classList.toggle('on', !off.length);
      all('.wire', bench).forEach(function (w) { w.classList.remove('go'); });
      if (pulse && !off.length && !still) {
        void bench.offsetWidth;
        all('.wire', bench).forEach(function (w) { w.classList.add('go'); });
      }
    }
    units.forEach(function (u) {
      u.addEventListener('click', function () {
        if (timers.length) { timers.forEach(clearTimeout); timers = []; units.forEach(function (x) { set(x, true); }); }
        set(u, u.getAttribute('aria-pressed') !== 'true'); update(true);
      });
    });
    units.forEach(function (u) { set(u, still); });
    update();
    if (still) return;
    units.forEach(function (u, i) {
      timers.push(setTimeout(function () { set(u, true); update(true); if (i === 2) timers = []; }, 500 + i * 620));
    });
  })();

  /* ── PHP yama paneli: kablo, sitenin bağlı olduğu sürümün yuvasına gider ── */
  (function () {
    var box = doc.querySelector('.patch'), svg = box.querySelector('svg'), sites = all('.jack', box), bars = all('.patch-bar button', box);
    var note = doc.querySelector('.patch-say'), raf = 0;
    var wires = sites.map(function (s) {
      var p = doc.createElementNS('http://www.w3.org/2000/svg', 'path');
      svg.appendChild(p);
      return { site: s, path: p, x: null, y: null };
    });
    function spot(el, bottom) {
      var a = box.getBoundingClientRect(), r = el.getBoundingClientRect();
      return { x: r.left - a.left + r.width / 2, y: bottom ? r.bottom - a.top + 4 : r.top - a.top + r.height / 2 };
    }
    function goal(w) {
      var b = bars.filter(function (b) { return b.dataset.v === w.site.dataset.v; })[0], p = spot(b.querySelector('.socket'));
      /* Aynı yuvada birden çok kablo varsa üst üste binmesin. */
      var same = wires.filter(function (o) { return o.site.dataset.v === w.site.dataset.v; });
      p.x += (same.indexOf(w) - (same.length - 1) / 2) * 7;
      return p;
    }
    function draw(w) {
      var a = spot(w.site, true), sag = Math.max(34, (w.y - a.y) * .62);
      w.path.setAttribute('d', 'M' + a.x + ' ' + a.y + 'C' + a.x + ' ' + (a.y + sag) + ' ' + w.x + ' ' + (w.y - sag) + ' ' + w.x + ' ' + w.y);
      w.path.setAttribute('class', w.site.getAttribute('aria-pressed') === 'true' ? 'sel' : '');
    }
    function settle(ms) {
      cancelAnimationFrame(raf);
      var start = performance.now(), from = wires.map(function (w) { return { x: w.x, y: w.y }; });
      (function frame(t) {
        var k = ms ? Math.min(1, Math.max(0, (t - start) / ms)) : 1, e = 1 - Math.pow(1 - k, 3), lift = Math.sin(Math.PI * k);
        wires.forEach(function (w, i) {
          var g = goal(w), f = from[i].x === null ? g : from[i], far = Math.abs(g.x - f.x) > 2;
          w.x = f.x + (g.x - f.x) * e; w.y = f.y + (g.y - f.y) * e - (far ? lift * 46 : 0);
          draw(w);
        });
        if (k < 1) raf = requestAnimationFrame(frame);
      })(start);
    }
    function plug(site, v, tell) {
      site.dataset.v = v;
      site.querySelector('span').textContent = 'PHP ' + v;
      if (tell) note.textContent = box.dataset.said.replace('%s', site.querySelector('b').textContent).replace('%v', v);
      settle(still ? 0 : 520);
    }
    function pick(site) {
      sites.forEach(function (s) { s.setAttribute('aria-pressed', s === site); });
      wires.forEach(draw);
    }
    var touched = false;
    sites.forEach(function (s) { s.addEventListener('click', function () { touched = true; pick(s); }); });
    bars.forEach(function (b) {
      b.addEventListener('click', function () {
        touched = true;
        plug(sites.filter(function (s) { return s.getAttribute('aria-pressed') === 'true'; })[0], b.dataset.v, true);
      });
    });
    if (!still) { sites[2].dataset.v = '8.5'; sites[2].querySelector('span').textContent = 'PHP 8.5'; }
    settle(0);
    if ('ResizeObserver' in window) new ResizeObserver(function () { settle(0); }).observe(box);
    if (!still) onceSeen(box, function () { setTimeout(function () { if (!touched) plug(sites[2], '8.6'); }, 900); });
  })();

  /* ── Paylaşım: süre seçilir, adres yayına girer, telefonda açılır ── */
  (function () {
    var box = doc.querySelector('.share'), btn = box.querySelector('.ss-b'), end = box.querySelector('.ss-e'), off = box.querySelector('.ph-off'), rows = all('.ss-d li', box), timers = [];
    var times = all('input', box), ready = off.textContent;
    function ends() {
      var h = +times.filter(function (i) { return i.checked; })[0].value;
      if (!h) { end.textContent = end.dataset.never; return; }
      var t = new Date(Date.now() + h * 36e5), other = t.getDate() !== new Date().getDate();
      end.textContent = end.dataset.ends + ' ' + (other ? box.dataset.tomorrow : box.dataset.today) + ' ' +
        t.toLocaleTimeString(TR ? 'tr-TR' : 'en-US', { hour: 'numeric', minute: '2-digit' });
    }
    function state(s) {
      box.classList.toggle('waiting', s === 'waiting'); box.classList.toggle('live', s === 'live');
      btn.textContent = s ? btn.dataset.stop : btn.dataset.start;
      rows.forEach(function (r) { r.classList.toggle('yes', s === 'live' && still); });
    }
    function stop() { timers.forEach(clearTimeout); timers = []; state(''); }
    function start() {
      stop(); ends(); off.textContent = ready;
      if (still) { state('live'); return; }
      state('waiting');
      /* Uygulamadaki sıra: adres yayımlanınca rozet değişir, öbür çözümleyiciler ondan sonra sorulur. */
      timers.push(setTimeout(function () { state('live'); }, 1800));
      rows.forEach(function (r, i) { timers.push(setTimeout(function () { r.classList.add('yes'); }, 2350 + i * 450)); });
    }
    btn.hidden = false;
    btn.addEventListener('click', function () { if (box.matches('.live')) off.textContent = off.dataset.ended; box.matches('.live,.waiting') ? stop() : start(); });
    times.forEach(function (i) { i.addEventListener('change', ends); });
    ends();
    if (still) { state('live'); return; }
    state('');
    onceSeen(box, function () { timers.push(setTimeout(start, 700)); });
  })();

  /* ── Sondaki simge: birimler yerine oturur, kablo takılır, ışıklar yanar ── */
  if (!still) (function () {
    var m = doc.querySelector('.mark-big');
    m.classList.add('apart');
    onceSeen(m, function () { m.classList.remove('apart'); });
  })();

  /* ── Üst çubuktaki küçük simge: sayfa okundukça üç ışığı sırayla yanar ── */
  (function () {
    var lamps = all('.brandmark .mk-lamp'), parts = all('main > section');
    if (still || lamps.length < 3) return;
    var marks = [2, Math.round(parts.length * .5), parts.length - 2];
    lamps.forEach(function (l, i) {
      l.classList.add('dim');
      onceSeen(parts[marks[i]], function () { l.classList.remove('dim'); });
    });
  })();

  /* ── Komutu kopyala ── */
  if (navigator.clipboard) all('.cmd button').forEach(function (b) {
    var name = b.textContent;
    b.hidden = false;
    b.addEventListener('click', function () {
      navigator.clipboard.writeText(b.previousElementSibling.textContent).then(function () {
        b.textContent = b.dataset.done;
        setTimeout(function () { b.textContent = name; }, 2200);
      }, function () {});
    });
  });
})();
