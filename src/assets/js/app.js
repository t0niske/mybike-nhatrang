/* MYBIKE — фильтры, калькулятор, бронирование. Без зависимостей. */
(function () {
  'use strict';
  var CFG = window.MYBIKE || {};
  var $ = function (s, r) { return (r || document).querySelector(s); };
  var $$ = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };
  var NB = ' ';

  // ---------- деньги ----------
  function num(n) { return String(Math.round(n)).replace(/\B(?=(\d{3})+(?!\d))/g, NB); }
  function vnd(n) { return num(n) + NB + '₫'; }
  function rub(n) { return '≈' + NB + num(Math.ceil(n / (CFG.rub || 300) / 10) * 10) + NB + '₽'; }
  function dayWord(n) { var m = n % 100, k = n % 10; return m >= 11 && m <= 14 ? 'дней' : k === 1 ? 'день' : k >= 2 && k <= 4 ? 'дня' : 'дней'; }
  function days(n) { return n + NB + dayWord(n); }
  function modelWord(n) { var m = n % 100, k = n % 10; return m >= 11 && m <= 14 ? 'моделей' : k === 1 ? 'модель' : k >= 2 && k <= 4 ? 'модели' : 'моделей'; }
  // три ступени цены за день: 1–6 дней, от 7 дней, от 30 дней (цена месяца / 30); итог = цена за день × дни
  function rate(b, d) { return d >= 30 ? b.pm / 30 : d >= 7 ? b.p7 : b.p1; }
  function cost(b, d) { return rate(b, d) * d; }
  function r100(n) { return Math.round(n / 100) * 100; }
  function data(el) { return { p1: +el.dataset.p1, p7: +el.dataset.p7, pm: +el.dataset.pm }; }
  function rangeFill(r) { r.style.setProperty('--k', (r.value - r.min) / (r.max - r.min)); }

  // ---------- своя аналитика и заявки → база MYBIKE (Supabase); без базы — в браузер для демо-админки ----------
  var T = (function () {
    function store(k, d) { try { return JSON.parse(localStorage.getItem(k)) || d; } catch (e) { return d; } }
    var sid;
    try { sid = sessionStorage.getItem('mb_sid'); if (!sid) { sid = Math.random().toString(36).slice(2, 10); sessionStorage.setItem('mb_sid', sid); } } catch (e) { sid = Math.random().toString(36).slice(2, 10); }
    var q = new URLSearchParams(location.search), src = {}, ref = document.referrer, host = '';
    try { host = ref ? new URL(ref).host : ''; } catch (e) {}
    if (q.get('utm_source')) src = { source: q.get('utm_source'), medium: q.get('utm_medium') || 'utm', campaign: q.get('utm_campaign') || '' };
    else if (q.get('yclid')) src = { source: 'yandex', medium: 'cpc', campaign: q.get('utm_campaign') || '' };
    else if (q.get('gclid')) src = { source: 'google', medium: 'cpc', campaign: '' };
    else if (host && host !== location.host) src = {
      source: /yandex|ya\.ru/.test(host) ? 'yandex' : /google/.test(host) ? 'google' : /t\.me|telegram/.test(host) ? 'telegram' : /instagram/.test(host) ? 'instagram' : /vk\.com/.test(host) ? 'vk' : /2gis/.test(host) ? '2gis' : host.replace(/^www\./, ''),
      medium: /yandex|ya\.ru|google|bing|mail\.ru|duckduckgo/.test(host) ? 'organic' : 'referral', campaign: '', referrer: ref.slice(0, 300),
    };
    var saved = store('mb_src', null);
    if (src.source) { src.ts = Date.now(); try { localStorage.setItem('mb_src', JSON.stringify(src)); } catch (e) {} }
    else if (saved && Date.now() - saved.ts < 30 * 864e5) src = saved;   // источник помним 30 дней
    else src = { source: 'direct', medium: 'none', campaign: '' };
    var ua = navigator.userAgent, dev = /iPad|Tablet/i.test(ua) ? 'tablet' : /Mobi|Android|iPhone/i.test(ua) ? 'mobile' : 'desktop';
    var base = CFG.base || '', path = location.pathname.indexOf(base) === 0 ? location.pathname.slice(base.length) || '/' : location.pathname;
    function send(table, row) {
      if (CFG.sb) {
        return fetch(CFG.sb.url + '/rest/v1/' + table, { method: 'POST', keepalive: true, headers: { apikey: CFG.sb.key, Authorization: 'Bearer ' + CFG.sb.key, 'Content-Type': 'application/json', Prefer: 'return=minimal' }, body: JSON.stringify(row) }).then(function (r) { return r.ok; }, function () { return false; });
      } else {
        var k = table === 'leads' ? 'mybike_site_leads' : 'mybike_site_events', a = store(k, []);
        a.push(row); if (a.length > 3000) a = a.slice(-3000);
        try { localStorage.setItem(k, JSON.stringify(a)); } catch (e) {}
        return Promise.resolve(false);
      }
    }
    return {
      path: path,
      ev: function (type, extra) {
        send('events', Object.assign({ ts: new Date().toISOString(), sid: sid, type: type, path: path, bike_id: null, source: src.source, medium: src.medium, campaign: src.campaign || '', referrer: src.referrer || '', device: dev, data: null }, extra || {}));
      },
      lead: function (row) {
        return send('leads', Object.assign({ created_at: new Date().toISOString(), status: 'new', sid: sid, source: src.source, medium: src.medium, campaign: src.campaign || '', referrer: src.referrer || '', page: path, device: dev }, row));
      },
    };
  })();
  var prodEl = $('[data-product]');
  T.ev('page_view', prodEl ? { bike_id: prodEl.dataset.slug } : null);
  if (prodEl) T.ev('bike_view', { bike_id: prodEl.dataset.slug });

  // ---------- цели: Метрика / GA + своя аналитика ----------
  function goal(name) {
    try { if (window.ym && CFG.ym) window.ym(CFG.ym, 'reachGoal', name); } catch (e) {}
    try { if (window.gtag) window.gtag('event', name); } catch (e) {}
  }
  document.addEventListener('click', function (e) {
    var g = e.target.closest('[data-goal]');
    if (g) goal(g.dataset.goal);
    var a = e.target.closest('a[href]'); if (!a) return;
    var h = a.getAttribute('href');
    if (/^https:\/\/t\.me\//.test(h)) T.ev('tg_click');
    else if (/^https:\/\/wa\.me\//.test(h)) T.ev('wa_click');
    else if (/^tel:/.test(h)) T.ev('phone_click');
  });

  // ---------- шапка / меню ----------
  var header = $('[data-header]'), nav = $('[data-nav]'), burger = $('[data-burger]');
  function onScroll() {
    var y = window.scrollY;
    if (header) header.classList.toggle('is-scrolled', y > 20);
  }
  addEventListener('scroll', onScroll, { passive: true }); onScroll();
  if (burger) burger.addEventListener('click', function () {
    var open = nav.classList.toggle('is-open');
    burger.setAttribute('aria-expanded', open);
    document.body.style.overflow = open ? 'hidden' : '';
  });
  if (nav) nav.addEventListener('click', function (e) { if (e.target.closest('a') && nav.classList.contains('is-open')) burger.click(); });

  // ---------- кнопка «Каталог»: меню по клику (и по наведению — в CSS) ----------
  var hcat = $('[data-hcat]'), hcatBtn = $('[data-hcat-btn]');
  function hcatSet(open) { hcat.classList.toggle('is-open', open); hcatBtn.setAttribute('aria-expanded', open); }
  if (hcat) {
    hcatBtn.addEventListener('click', function () { hcatSet(!hcat.classList.contains('is-open')); });
    document.addEventListener('click', function (e) { if (!hcat.contains(e.target)) hcatSet(false); });
    document.addEventListener('keydown', function (e) { if (e.key === 'Escape' && hcat.classList.contains('is-open')) { hcatSet(false); hcatBtn.focus(); } });
  }

  // ---------- карточки: срок «− N дней +» (число можно ввести вручную), цена за день и итого ----------
  var MAX_DAYS = 365;
  function updateCard(card, d) {
    d = Math.max(1, Math.min(MAX_DAYS, Math.round(d) || 1));
    card.dataset.days = d;
    var b = data(card), t = cost(b, d), inp = $('[data-days-input]', card), tier = d >= 30 ? 30 : d >= 7 ? 7 : 1;
    if (+inp.value !== d) inp.value = d;
    inp.style.width = String(d).length + 'ch';   // ширина по числу — «N дней» стоит ровно по центру
    $('[data-days-word]', card).textContent = dayWord(d);
    $('[data-perday]', card).textContent = vnd(r100(rate(b, d)));
    var old = $('[data-pold]', card); if (old) old.hidden = r100(rate(b, d)) >= b.p1;   // страница байка: зачёркнутая цена 1–6 дней
    $$('[data-set-days]', card).forEach(function (p) { p.classList.toggle('is-on', +p.dataset.setDays === tier); });
    $('[data-sum-label]', card).textContent = 'Итого за ' + days(d);
    $('[data-total]', card).textContent = vnd(t);
    $$('[data-step]', card).forEach(function (s) { s.disabled = +s.dataset.step < 0 ? d <= 1 : d >= MAX_DAYS; });
  }
  $$('[data-bike]').forEach(function (card) { if ($('[data-perday]', card)) updateCard(card, +card.dataset.days || 7); });
  document.addEventListener('click', function (e) {
    var s = e.target.closest('[data-step]'), card = s && s.closest('[data-bike]');
    if (card) updateCard(card, +card.dataset.days + +s.dataset.step);
    var p = e.target.closest('[data-set-days]'), pc = p && p.closest('[data-bike]');   // клик по цене ступени ставит её срок
    if (pc) updateCard(pc, +p.dataset.setDays);
  });
  // ручной ввод: пересчёт на лету, пустое или неверное значение возвращается к последнему сроку
  document.addEventListener('input', function (e) {
    var inp = e.target.closest('[data-days-input]'), v = inp && parseInt(inp.value, 10);
    if (v >= 1) updateCard(inp.closest('[data-bike]'), v);
  });
  document.addEventListener('change', function (e) {
    var inp = e.target.closest('[data-days-input]');
    if (inp) { var card = inp.closest('[data-bike]'); updateCard(card, parseInt(inp.value, 10) || +card.dataset.days); }
  });
  document.addEventListener('keydown', function (e) { if (e.key === 'Enter' && e.target.matches('[data-days-input]')) e.target.blur(); });

  // ---------- каталог: фильтры ----------
  $$('[data-catalog]').forEach(function (cat) {
    var grid = $('[data-grid]', cat), empty = $('[data-empty]', cat);
    var cards = $$('[data-bike]', grid);
    var state = { lic: 'all', group: 'all', sort: 'rank', days: 3 };

    function apply() {
      var shown = 0;
      cards.forEach(function (c) {
        var ok = true;
        if (state.lic === 'none' && c.dataset.license !== 'none') ok = false;
        if (state.group !== 'all') {
          if (state.group === 'nolicense') { if (c.dataset.license !== 'none') ok = false; }
          else if (c.dataset.group !== state.group) ok = false;
        }
        c.hidden = !ok; if (ok) shown++;
      });
      var key = { rank: function (c) { return +c.dataset.rank * 1e7 + +c.dataset.p1; }, cheap: function (c) { return +c.dataset.p1; }, exp: function (c) { return -c.dataset.p1; }, cc: function (c) { return -(+c.dataset.cc || 0.5) * 1e7 - c.dataset.p1; } }[state.sort];
      cards.slice().sort(function (a, b) { return key(a) - key(b); }).forEach(function (c) { grid.appendChild(c); });
      if (empty) empty.hidden = shown > 0;
      $$('[data-shown]', cat).forEach(function (s) { s.textContent = shown + NB + modelWord(shown); });
      // чипы: блокируем классы, которых нет без прав
      $$('[data-group-btn]', cat).forEach(function (b) {
        var g = b.dataset.groupBtn;
        b.classList.toggle('is-active', g === state.group);
        var has = g === 'all' || cards.some(function (c) { return c.dataset.group === g && (state.lic !== 'none' || c.dataset.license === 'none'); });
        b.disabled = !has; b.style.opacity = has ? '' : '.4';
      });
      $$('[data-lic-btn]', cat).forEach(function (b) { b.classList.toggle('is-active', b.dataset.licBtn === state.lic); });
      marks();
    }
    // телефон: выбранные значения в строках фильтра и число изменённых параметров на кнопке
    function marks() {
      $$('[data-sort-btn]', cat).forEach(function (b) { var on = b.dataset.sortBtn === state.sort; b.classList.toggle('is-active', on); b.setAttribute('aria-pressed', on); });
      var r = $('[data-range-all]', cat), n = (state.lic !== 'all') + (state.group !== 'all') + (state.sort !== 'rank') + (r && +r.value !== +r.defaultValue ? 1 : 0);
      var c = $('[data-filters-count]', cat); if (c) { c.textContent = n; c.hidden = !n; }
      var x = $('[data-reset-all]', cat); if (x) x.hidden = !n;
      var label = function (sel) { var a = $(sel, cat); return a ? a.firstChild.textContent.trim() : ''; };
      var vals = { lic: [label('[data-lic-btn].is-active'), state.lic !== 'all'], group: [label('.chip.is-active') || 'Без прав', state.group !== 'all'],
        days: [r ? days(+r.value) : '', r && +r.value !== +r.defaultValue], sort: [label('[data-sort-btn].is-active'), state.sort !== 'rank'] };
      $$('[data-fval]', cat).forEach(function (v) { var x = vals[v.dataset.fval]; v.textContent = x[0]; v.classList.toggle('is-set', !!x[1]); });
    }
    function setDays(d) {
      state.days = d;
      var r = $('[data-range-all]', cat); if (r) { r.value = Math.min(d, +r.max); rangeFill(r); }
      var o = $('[data-days-all]', cat); if (o) o.textContent = days(d);
      cards.forEach(function (c) { updateCard(c, d); });
      marks();
    }

    cat.addEventListener('click', function (e) {
      var g = e.target.closest('[data-group-btn]'), l = e.target.closest('[data-lic-btn]');
      if (g) { state.group = g.dataset.groupBtn; apply(); }
      if (l) { state.lic = l.dataset.licBtn; if (state.lic === 'none' && state.group !== 'all' && state.group !== '50' && state.group !== 'e') state.group = 'all'; apply(); }
      if (e.target.closest('[data-reset]')) { state.lic = 'all'; state.group = 'all'; apply(); }
      var s = e.target.closest('[data-sort-btn]');
      if (s) { state.sort = s.dataset.sortBtn; if (sort) sort.value = state.sort; apply(); }
      if (e.target.closest('[data-reset-all]')) {
        state.lic = 'all'; state.group = 'all'; state.sort = 'rank'; if (sort) sort.value = 'rank';
        if (ra) setDays(+ra.defaultValue);
        apply();
      }
      if (g || l) T.ev('filter', { data: { group: state.group, lic: state.lic } });
    });
    var sort = $('[data-sort]', cat);
    if (sort) sort.addEventListener('change', function () { state.sort = sort.value; apply(); });
    var ra = $('[data-range-all]', cat);
    if (ra) { rangeFill(ra); ra.addEventListener('input', function () { setDays(+ra.value); }); }

    // телефон: «Фильтр» раскрывает список параметров на странице, каждая строка открывается отдельно
    var opener = $('[data-filters-open]', cat);
    if (opener) opener.addEventListener('click', function () { opener.setAttribute('aria-expanded', cat.classList.toggle('is-filtering')); });
    $$('[data-fgroup]', cat).forEach(function (h) {
      h.addEventListener('click', function () { h.setAttribute('aria-expanded', h.parentNode.classList.toggle('is-open')); });
    });

    cat._set = function (o) { if (o.group) state.group = o.group; if (o.lic) state.lic = o.lic; if (o.days) setDays(o.days); apply(); };

    // параметры из поиска (?from=&to=&type=)
    var q = new URLSearchParams(location.search);
    var d = diffDays(q.get('from'), q.get('to'));
    if (q.get('type')) state.group = q.get('type');
    if (q.get('type') === 'nolicense') state.lic = 'none';
    if (d) setDays(d);
    apply();
  });

  // ---------- шаги аренды: при прокрутке карточки по одной выезжают снизу и ложатся поверх предыдущей ----------
  (function () {
    var steps = $$('.step');
    var reduce = window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (!steps.length || reduce || !('IntersectionObserver' in window)) return;
    document.documentElement.classList.add('js-anim');
    var io = new IntersectionObserver(function (es) {
      es.forEach(function (e) {
        if (!e.isIntersecting) return;
        // карточки, попавшие в экран одновременно, появляются по очереди
        var i = steps.filter(function (s) { return !s.classList.contains('is-in') && s.dataset.q; }).length;
        e.target.dataset.q = 1;
        setTimeout(function () { e.target.classList.add('is-in'); }, i * 160);
        io.unobserve(e.target);
      });
    }, { rootMargin: '0px 0px -12% 0px', threshold: 0.2 });
    steps.forEach(function (s) { io.observe(s); });
  })();

  // ---------- первый экран: слайдер популярных моделей (точки, свайп/перетаскивание, колесо, автопрокрутка) ----------
  (function () {
    var box = $('[data-hits]'); if (!box) return;
    var track = $('[data-hits-track]', box), row = track.firstElementChild, slides = [].slice.call(row.children), n = slides.length, i = 0;
    if (n < 2) return;
    var dots = $$('[data-hits-dots] button', box);
    function show() {
      row.style.transform = 'translateX(' + (-i * 100) + '%)';
      slides.forEach(function (s, k) { s.setAttribute('aria-hidden', k === i ? 'false' : 'true'); s.tabIndex = k === i ? 0 : -1; });
      dots.forEach(function (d, k) { d.classList.toggle('is-on', k === i); d.setAttribute('aria-current', k === i ? 'true' : 'false'); });
    }
    var go = function (d) { i = (i + d + n) % n; show(); };
    var to = function (k) { i = k; show(); };
    show();
    dots.forEach(function (d, k) { d.addEventListener('click', function () { to(k); restart(); }); });
    // свайп пальцем и перетаскивание мышью; после перетаскивания клик по карточке не открывает страницу
    var x0 = null, moved = false;
    track.addEventListener('pointerdown', function (e) { if (e.button !== 0) return; x0 = e.clientX; moved = false; track.classList.add('is-drag'); });
    window.addEventListener('pointermove', function (e) { if (x0 !== null && Math.abs(e.clientX - x0) > 6) moved = true; });
    window.addEventListener('pointerup', function (e) {
      if (x0 === null) return; var dx = e.clientX - x0; x0 = null; track.classList.remove('is-drag');
      if (Math.abs(dx) > 40) { go(dx < 0 ? 1 : -1); restart(); }
    });
    track.addEventListener('click', function (e) { if (moved) { e.preventDefault(); moved = false; } }, true);
    track.addEventListener('dragstart', function (e) { e.preventDefault(); });
    // горизонтальная прокрутка тачпадом
    var wheelLock = 0;
    track.addEventListener('wheel', function (e) {
      if (Math.abs(e.deltaX) <= Math.abs(e.deltaY) || Math.abs(e.deltaX) < 12) return;
      e.preventDefault(); var now = Date.now(); if (now - wheelLock < 600) return; wheelLock = now;
      go(e.deltaX > 0 ? 1 : -1); restart();
    }, { passive: false });
    var reduce = window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches;
    var timer = null, paused = false;
    function restart() { clearInterval(timer); if (!reduce) timer = setInterval(function () { if (!paused && !document.hidden) go(1); }, 4500); }
    box.addEventListener('mouseenter', function () { paused = true; });
    box.addEventListener('mouseleave', function () { paused = false; });
    box.addEventListener('focusin', function () { paused = true; });
    box.addEventListener('focusout', function () { paused = false; });
    track.addEventListener('touchstart', function () { paused = true; }, { passive: true });
    track.addEventListener('touchend', function () { paused = false; restart(); }, { passive: true });
    restart();
  })();

  // ---------- блок заявки «Не знаете, какой байк выбрать?»: собираем сообщение и открываем мессенджер ----------
  $$('[data-lead]').forEach(function (lf) {
    lf.addEventListener('submit', function (e) {
      e.preventDefault();
      var el = lf.elements, via = (lf.querySelector('input[name=via]:checked') || {}).value || 'tg';
      var name = el.name.value.trim(), contact = el.contact.value.trim();
      var msg = 'Здравствуйте! Помогите подобрать байк.\n' +
        (name ? '👤 ' + name + '\n' : '') +
        (contact ? '📱 ' + contact + '\n' : '') +
        'Заявка с сайта ' + location.host;
      var url = via === 'wa' ? 'https://wa.me/' + CFG.wa + '?text=' + encodeURIComponent(msg)
                             : 'https://t.me/' + CFG.tg + '?text=' + encodeURIComponent(msg);
      if (via === 'tg') { try { if (navigator.clipboard && navigator.clipboard.writeText) navigator.clipboard.writeText(msg).then(function () { showToast('Текст заявки скопирован — если он не подставился, вставьте его в чат'); }, function () {}); } catch (err) {} }
      goal('lead_form');
      T.ev('lead_form', { data: { via: via } });
      window.open(url, '_blank', 'noopener');
    });
  });

  // ---------- лента «Популярные модели»: стрелки листают на одну карточку ----------
  $$('[data-rail]').forEach(function (rail) {
    var track = $('[data-rail-track]', rail), prev = $('[data-rail-prev]', rail), next = $('[data-rail-next]', rail);
    function step() { var c = track.firstElementChild; return c ? c.getBoundingClientRect().width + (parseFloat(getComputedStyle(track).columnGap) || 0) : track.clientWidth; }
    function upd() {
      var end = track.scrollWidth - track.clientWidth - 2;
      if (prev) prev.disabled = track.scrollLeft <= 2;
      if (next) next.disabled = track.scrollLeft >= end;
    }
    function go(dir) {   // к точной позиции соседней карточки — так прокрутка не спорит со scroll-snap
      var s = step(), i = Math.round(track.scrollLeft / s) + dir;
      track.scrollTo({ left: Math.max(0, i * s), behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
    }
    if (prev) prev.addEventListener('click', function () { go(-1); });
    if (next) next.addEventListener('click', function () { go(1); });
    track.addEventListener('scroll', upd, { passive: true });
    addEventListener('resize', upd);
    upd();
    // доводка до ближайшей карточки после свайпа: на iPhone scroll-snap иногда останавливает ленту посередине карточки
    var touching = false, settle = null;
    function snap() {
      var s = step(); if (!s) return;
      var target = Math.round(track.scrollLeft / s) * s, end = track.scrollWidth - track.clientWidth;
      if (track.scrollLeft >= end - 2) return;
      if (Math.abs(track.scrollLeft - target) > 2) track.scrollTo({ left: Math.min(target, end), behavior: 'smooth' });
    }
    track.addEventListener('touchstart', function () { touching = true; clearTimeout(settle); }, { passive: true });
    track.addEventListener('touchend', function () { touching = false; clearTimeout(settle); settle = setTimeout(snap, 160); }, { passive: true });
    track.addEventListener('scroll', function () { if (touching) return; clearTimeout(settle); settle = setTimeout(snap, 160); }, { passive: true });
  });

  function diffDays(a, b) {
    if (!a || !b) return 0;
    var d = Math.round((new Date(b) - new Date(a)) / 864e5);
    return d > 0 ? Math.min(d, 365) : 0;
  }
  function iso(d) { return d.toISOString().slice(0, 10); }
  function addDays(n) { var d = new Date(); return iso(new Date(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate() + n))); }   // по местной дате: утром во Вьетнаме по UTC ещё вчера

  // ---------- поиск в hero ----------
  var search = $('[data-search]');
  if (search) {
    var f = $('[data-from]', search), t = $('[data-to]', search);
    f.value = addDays(1); t.value = addDays(4); f.min = addDays(0); t.min = addDays(1);
    f.addEventListener('change', function () { if (t.value <= f.value) { var d = new Date(f.value); d.setDate(d.getDate() + 3); t.value = iso(d); } t.min = f.value; });
    search.addEventListener('submit', function (e) {
      var cat = $('#catalog [data-catalog]');
      if (!cat) return;
      e.preventDefault();
      var type = search.elements.type.value;
      cat._set({ group: type, lic: type === 'nolicense' ? 'none' : 'all', days: diffDays(f.value, t.value) || 1 });
      $('#catalog').scrollIntoView({ behavior: 'smooth' });
      goal('search');
      T.ev('search', { data: { type: type, days: diffDays(f.value, t.value) || 1 } });
    });
  }

  // ---------- страница байка ----------
  var prod = $('[data-product]');
  if (prod) {   // срок и цены считает общий код карточек (data-bike); здесь — галерея и вкладки
    // галерея: стрелки и миниатюры
    var gal = $('[data-gal]', prod), ph = gal ? gal.dataset.photos.split(' ') : [], cur = 0;
    var show = function (i) {
      cur = (i + ph.length) % ph.length;
      $('[data-gal-main]', prod).src = ph[cur];
      gal.classList.toggle('is-rear', cur === 1); gal.classList.toggle('is-fill', cur > 1);   // фон общий для всех фото; первые два — байк целиком на фоне названия, дальше крупные планы во всю рамку
      $$('[data-gal-thumb]', prod).forEach(function (t) { t.classList.toggle('is-on', +t.dataset.galThumb === cur); });
    };
    prod.addEventListener('click', function (e) {
      var tab = e.target.closest('[data-tab]'), st = e.target.closest('[data-gal-step]'), th = e.target.closest('[data-gal-thumb]');
      if (st) show(cur + +st.dataset.galStep);
      if (th) show(+th.dataset.galThumb);
      if (tab) {
        $$('[data-tab]', prod).forEach(function (t) { var on = t === tab; t.classList.toggle('is-on', on); t.setAttribute('aria-selected', on); });
        $$('[data-panel]', prod).forEach(function (p) { p.hidden = p.dataset.panel !== tab.dataset.tab; });
      }
    });
    // телефон: фото листаются пальцем
    if (gal && ph.length > 1) {
      var tx = 0, ty = 0;
      gal.addEventListener('touchstart', function (e) { tx = e.touches[0].clientX; ty = e.touches[0].clientY; }, { passive: true });
      gal.addEventListener('touchend', function (e) { var dx = e.changedTouches[0].clientX - tx, dy = e.changedTouches[0].clientY - ty; if (Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(dy)) show(cur + (dx < 0 ? 1 : -1)); });
    }
  }

  // ---------- модалка бронирования ----------
  var modal = $('[data-modal]'), form = $('[data-booking-form]'), toast = $('[data-toast]');
  var lastFocus;
  function showToast(msg) { toast.textContent = msg; toast.hidden = false; clearTimeout(toast._t); toast._t = setTimeout(function () { toast.hidden = true; }, 5000); }
  var MN = ['января', 'февраля', 'марта', 'апреля', 'мая', 'июня', 'июля', 'августа', 'сентября', 'октября', 'ноября', 'декабря'], MS = ['янв', 'фев', 'мар', 'апр', 'май', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'];
  function dayMonth(s) { var d = new Date(s); return d.getUTCDate() + NB + MN[d.getUTCMonth()]; }
  function plusDays(s, n) { var d = new Date(s); d.setUTCDate(d.getUTCDate() + n); return iso(d); }
  function monday(s) { return plusDays(s, -((new Date(s).getUTCDay() + 6) % 7)); }
  // окно бронирования: step — шаг 1–3, days — срок, view — первый понедельник в календаре, pick — дата получения выбрана, ждём дату возврата
  var bk = { step: 1, days: 7, view: '', pick: false, place: '' }, BK_PAGE = 28;
  function bkCal(focus) {
    var from = form.elements.from.value, back = bk.pick ? from : plusDays(from, bk.days), today = addDays(0), last = plusDays(today, MAX_DAYS), h = '', named = false;
    if (bk.pick) last = plusDays(from, MAX_DAYS);
    for (var i = 0; i < BK_PAGE; i++) {
      var d = plusDays(bk.view, i), dt = new Date(d), off = d < today || d > last, end = d === from || d === back;
      var month = !off && (end || !named || dt.getUTCDate() === 1), c = end ? 'is-end' : '';
      if (!off) named = true;
      if (from !== back) c += d === from ? ' is-a' : d === back ? ' is-b' : d > from && d < back ? ' is-in' : '';
      h += '<button type="button" class="' + c + '" data-d="' + d + '" aria-label="' + dayMonth(d) + '" aria-pressed="' + end + '"' + (off ? ' disabled' : '') + '><i>' + dt.getUTCDate() + (month ? '<small>' + MS[dt.getUTCMonth()] + '</small>' : '') + '</i></button>';
    }
    var cal = $('[data-bk-cal]', form); cal.innerHTML = h;
    $('[data-bk-page="-1"]', form).disabled = bk.view <= monday(today);
    $('[data-bk-page="1"]', form).disabled = plusDays(bk.view, BK_PAGE) > last;
    if (focus) { var f = $('[data-d="' + focus + '"]', cal); if (f) f.focus({ preventScroll: true }); }
  }
  function bkUpdate(d) {
    var el = form.elements, opt = el.bike.selectedOptions[0];
    if (d !== undefined) bk.days = Math.max(1, Math.min(MAX_DAYS, Math.round(d) || 1));
    if (!el.from.value || el.from.value < addDays(0)) el.from.value = addDays(1);
    var n = bk.days, b = data(opt), box = $('[data-bk-bike]', form), img = $('[data-bk-img]', form), word = $('[data-bk-word]', form);
    var tg = el.via.value !== 'wa', self = el.self.checked;   // в Telegram можно ответить и по нику
    el.contact.placeholder = tg ? 'Телефон или ник' : 'Номер телефона';
    el.contact.setAttribute('aria-label', tg ? 'Телефон или ник в Telegram' : 'Номер телефона в WhatsApp');
    el.contact.inputMode = tg ? 'text' : 'tel';
    if (self !== el.place.disabled) {   // «Заберу сам»: адрес не нужен, но введённый не теряем
      if (self) bk.place = el.place.value;
      el.place.disabled = self; el.place.value = self ? el.place.dataset.pickup + '\nТочный адрес пришлём в переписке' : bk.place;
      $('[data-bk-where]', form).textContent = self ? 'Где забрать байк' : 'Куда привезти байк';
    }
    if (img.getAttribute('src') !== opt.dataset.img) img.src = opt.dataset.img;
    box.classList.toggle('is-photo', opt.dataset.ph !== undefined);
    word.textContent = opt.dataset.word; word.style.fontSize = opt.dataset.fs + 'cqi';
    $('[data-bk-name]', form).textContent = opt.dataset.name;
    $('[data-bk-sub]', form).textContent = opt.dataset.sub;
    $('[data-bk-per]', form).textContent = vnd(r100(rate(b, n))) + ' в день';
    $('[data-bk-label]', form).textContent = bk.pick ? 'Выберите дату возврата' : days(n);
    $('[data-bk-range]', form).textContent = bk.pick ? 'Получение ' + dayMonth(el.from.value) : dayMonth(el.from.value) + ' – ' + dayMonth(plusDays(el.from.value, n));
    $('[data-bk-sum]', form).textContent = bk.pick ? '' : vnd(cost(b, n));
    $('.bk__go', form).disabled = bk.pick;
  }
  // смена шага; высота окна у всех шагов одна
  function bkStep(n, quiet) {
    bk.step = n; form.dataset.step = n;
    $$('[data-bk-pane]', form).forEach(function (p) { p.hidden = +p.dataset.bkPane !== n; });
    $$('.bk__prog li', form).forEach(function (li, i) { li.classList.toggle('is-on', i < n); if (i === n - 1) li.setAttribute('aria-current', 'step'); else li.removeAttribute('aria-current'); });
    $('.bk__go', form).textContent = n === 3 ? 'Забронировать' : 'Дальше';
    form.scrollTop = 0;
    if (quiet) return;
    var pane = $('[data-bk-pane="' + n + '"]', form), field = $('.bk__in:not(:disabled)', pane);   // на телефоне в поле сами не встаём: клавиатура закроет окно
    (field && matchMedia('(hover:hover) and (pointer:fine)').matches ? field : $('.bk__h p', pane)).focus({ preventScroll: true });
  }
  // телефон → +цифры (8 900… → +7 900…, вьетнамский 0… → +84…), ник → @nick; пусто, если не похоже ни на то ни на другое
  function cleanContact(v, tg) {
    v = v.trim();
    var nick = v.replace(/^(https?:\/\/)?t\.me\//i, '').replace(/^@/, '');
    if (tg && /^[a-z]\w{3,31}$/i.test(nick)) return '@' + nick;
    if (/[^\d\s()+.\-]/.test(v)) return '';
    var d = v.replace(/\D/g, '');
    if (v[0] !== '+') {
      if (d.length === 11 && d[0] === '8') d = '7' + d.slice(1);
      else if (d.length === 10 && d[0] === '9') d = '7' + d;
      else if (d.length === 10 && d[0] === '0') d = '84' + d.slice(1);
    }
    return d.length >= 10 && d.length <= 15 ? '+' + d : '';
  }
  function bkError(on) { var c = form.elements.contact; c.classList.toggle('is-bad', on); c.setAttribute('aria-invalid', on); }
  function bkAgree(bad) { var a = form.elements.agree; a.parentNode.classList.toggle('is-bad', bad); a.setAttribute('aria-invalid', bad); }
  function bkBusy(on) { var g = $('.bk__go', form); g.disabled = on; if (on) g.textContent = 'Отправляем'; }
  // последний экран: заявка дошла либо (база недоступна) её остаётся отправить готовым сообщением
  function bkDone(ok, via, chat, contact, sum, url) {
    var app = via === 'wa' ? 'WhatsApp' : 'Telegram', our = chat === 'wa' ? 'WhatsApp' : 'Telegram', a = $('[data-bk-chat]', form);
    $('[data-bk-dtitle]', form).textContent = ok ? 'Заявка отправлена' : 'Остался один шаг';
    $('[data-bk-dtext]', form).textContent = ok ? 'Напишем вам в ' + app + ' на ' + contact + ' и подтвердим бронь' : 'Заявка уже написана, отправьте её нам в ' + our + (our === app ? '' : ', а ответим в ' + app);
    $('[data-bk-dsum]', form).textContent = sum;
    a.href = url; a.className = 'btn ' + (chat === 'wa' ? 'btn--wa' : 'btn--tg');
    a.textContent = ok ? 'Написать нам в ' + our : 'Отправить в ' + our;
    var body = $('.bk__form', form); body.style.minHeight = body.offsetHeight + 'px';   // последний экран той же высоты, что и шаги
    form.classList.toggle('is-sent', ok); form.classList.add('is-done');
    var done = $('[data-bk-done]', form); done.hidden = false; form.scrollTop = 0; form.focus({ preventScroll: true });
  }
  function openModal(slug, cardDays) {
    lastFocus = document.activeElement;
    form.classList.remove('is-done', 'is-sent'); $('.bk__form', form).style.minHeight = ''; $('[data-bk-done]', form).hidden = true; bkBusy(false); bkError(false); bkAgree(false);
    if (slug) form.elements.bike.value = slug;
    modal.hidden = false; document.body.style.overflow = 'hidden';
    bk.pick = false; bkUpdate(cardDays || bk.days);
    bk.view = monday(form.elements.from.value); bkCal(); bkStep(1, true);
    T.ev('book_open', { bike_id: form.elements.bike.value });
    form.scrollTop = 0; form.focus({ preventScroll: true });   // не в поле: иначе на телефоне сразу выезжает клавиатура
  }
  function closeModal() { modal.hidden = true; document.body.style.overflow = ''; if (lastFocus) lastFocus.focus(); }
  document.addEventListener('click', function (e) {
    var b = e.target.closest('[data-book]');
    if (b) { var card = b.closest('[data-bike]'); e.preventDefault(); openModal(b.dataset.book, card && +card.dataset.days); }
    if (e.target.closest('[data-close]')) closeModal();
  });
  document.addEventListener('keydown', function (e) { 
    if (!modal || modal.hidden) return;
    if (e.key === 'Escape') closeModal();
    if (e.key === 'Tab') {   // фокус не уходит на страницу под окном
      var f = $$('a[href],button:not(:disabled),input,select,textarea', form).filter(function (x) { return x.getClientRects().length && getComputedStyle(x).visibility !== 'hidden'; }), a = document.activeElement;
      if (e.shiftKey && (a === f[0] || a === form)) { e.preventDefault(); f[f.length - 1].focus(); }
      else if (!e.shiftKey && a === f[f.length - 1]) { e.preventDefault(); f[0].focus(); }
    }
  });
  if (form) {
    form.elements.bike.addEventListener('change', function () { bkUpdate(); });
    form.elements.self.addEventListener('change', function () { bkUpdate(); });
    form.addEventListener('click', function (e) {
      var day = e.target.closest('[data-d]'), pg = e.target.closest('[data-bk-page]');
      if (day) {   // первое нажатие — получение, второе — возврат
        var from = form.elements.from, d = day.dataset.d;
        if (bk.pick && d > from.value) { bk.pick = false; bkUpdate(diffDays(from.value, d)); }
        else { from.value = d; bk.pick = true; bkUpdate(); }
        bkCal(d);
      }
      if (pg) { bk.view = plusDays(bk.view, BK_PAGE * pg.dataset.bkPage); if (bk.view < monday(addDays(0))) bk.view = monday(addDays(0)); bkCal(); }
      if (e.target.closest('[data-bk-prev]')) { bkError(false); bkStep(bk.step - 1); }
    });
    $('[data-bk-cal]', form).addEventListener('keydown', function (e) {
      var s = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 }[e.key], c = e.target.closest('[data-d]');
      if (!s || !c) return;
      e.preventDefault();
      var f = $('[data-d="' + plusDays(c.dataset.d, s) + '"]:not(:disabled)', this); if (f) f.focus();
    });
    $$('[name="via"]', form).forEach(function (r) { r.addEventListener('change', function () { bkUpdate(); bkError(false); }); });
    form.elements.contact.addEventListener('input', function () { bkError(false); });
    form.elements.agree.addEventListener('change', function () { bkAgree(false); });
    $('[data-bk-chat]', form).addEventListener('click', function () {   // Telegram не всегда подставляет текст, поэтому он ещё и в буфере
      if (bk.msg && /t\.me/.test(this.href)) try { navigator.clipboard.writeText(bk.msg).then(function () { showToast('Текст заявки скопирован — если он не подставился, вставьте его в чат'); }, function () {}); } catch (err) {}
      goal('book_chat');
    });
    form.addEventListener('keydown', function (e) { if (e.key === 'Enter' && e.target.matches('input,textarea')) { e.preventDefault(); e.target.blur(); } });   // Enter в поле не отправляет заявку
    form.addEventListener('submit', function (e) {
      e.preventDefault();
      if (bk.pick) return;
      if (bk.step < 3) { bkStep(bk.step + 1); goal('book_step' + bk.step); return; }
      var el = form.elements, via = el.via.value || 'tg', opt = el.bike.selectedOptions[0];
      bkUpdate();
      var contact = cleanContact(el.contact.value, via === 'tg');
      if (!contact) { bkError(true); showToast(via === 'tg' ? 'Укажите телефон или ник в Telegram, чтобы мы могли ответить' : 'Укажите номер телефона с кодом страны, чтобы мы могли ответить'); el.contact.focus(); return; }
      bkError(false);
      if (!el.agree.checked) { bkAgree(true); showToast('Отметьте согласие на обработку персональных данных'); el.agree.focus(); return; }
      var d = bk.days, back = plusDays(el.from.value, d), place = el.self.checked ? 'Заберу сам' : el.place.value.trim().replace(/\s*\n\s*/g, ', ');
      var name = opt.dataset.name, total = cost(data(opt), d);
      var msg = 'Здравствуйте! Хочу забронировать байк.\n' +
        '🛵 ' + name + '\n' +
        '📅 ' + el.from.value.split('-').reverse().join('.') + ' — ' + back.split('-').reverse().join('.') + ' (' + days(d).replace(NB, ' ') + ')\n' +
        '💰 ' + num(total) + ' ₫ (' + rub(total).replace(NB, ' ') + ')\n' +
        (place ? '📍 ' + place + '\n' : '') +
        '✉️ Ответить в ' + (via === 'wa' ? 'WhatsApp' : 'Telegram') + ': ' + contact + '\n' +
        'Заявка с сайта ' + location.host;
      var chat = via === 'wa' && !/0{6}/.test(CFG.wa) ? 'wa' : 'tg';   // пока вместо номера WhatsApp заглушка, чат открывается в Telegram
      var url = (chat === 'wa' ? 'https://wa.me/' + CFG.wa : 'https://t.me/' + CFG.tg) + '?text=' + encodeURIComponent(msg);
      bk.msg = msg;
      goal('book_' + via); goal('booking_sent');
      bkBusy(true);
      var saved = T.lead({ bike_id: el.bike.value, date_from: el.from.value, date_to: back, days: d, total: Math.round(total), price_final: Math.round(total), name: null, contact: contact, place: place || null, via: via, history: [{ ts: new Date().toISOString(), who: 'сайт', text: 'Заявка с сайта, согласие на обработку персональных данных дано' }] });
      T.ev('lead', { bike_id: el.bike.value, data: { via: via, days: d, total: Math.round(total) } });
      var late = new Promise(function (r) { setTimeout(function () { r(false); }, 7000); });   // база молчит — не держим человека
      Promise.race([saved, late]).then(function (ok) {
        bkDone(ok === true, via, chat, contact, name + '\n' + dayMonth(el.from.value) + ' — ' + dayMonth(back) + ', ' + vnd(total), url);
      });
    });
  }

  // «Как арендовать»: байк стоит в центре экрана, под ним едет дорога; прокрутка двигает только transform и clip-path
  var ride = $('[data-ride]');
  if (ride) {
    var rider = $('[data-rider]', ride), rimg = $('img', rider), trail = $('[data-trail]', ride), still = matchMedia('(prefers-reduced-motion:reduce)').matches, tick = false;
    var drive = function () {
      tick = false;
      var rr = ride.getBoundingClientRect(), br = rider.getBoundingClientRect();
      if (rr.bottom < -200) return;
      var y = br.top - rr.top, mid = y + rimg.offsetHeight / 2;
      trail.style.clipPath = 'inset(0 0 ' + Math.max(0, rr.height - mid) + 'px 0)';
      if (still) return;
      var gone = y - rider._y0, big = innerWidth > 1000 ? .6 : .25, k = Math.max(0, 1 - gone / (innerHeight * .7));   // в начале дрон ниже, байк крупнее
      var amp = rimg.offsetWidth * .1 * (1 - k), a = gone / 330;
      rimg.style.transform = 'translateX(' + (Math.sin(a) * amp).toFixed(1) + 'px) rotate(' + (-Math.cos(a) * 5 * (1 - k)).toFixed(2) + 'deg) scale(' + (1 + big * k * k).toFixed(3) + ')';
    };
    var start = function () { rider._y0 = innerWidth > 1000 ? rider.getBoundingClientRect().top - ride.getBoundingClientRect().top - Math.max(0, scrollY) : $('.ride__hero', ride).offsetHeight; drive(); };
    addEventListener('scroll', function () { if (!tick) { tick = true; requestAnimationFrame(drive); } }, { passive: true });
    addEventListener('resize', start); addEventListener('load', start); start();
    addEventListener("load", function () { $$(".stop__bg img", ride).forEach(function (i) { i.loading = "eager"; if (i.decode) i.decode().catch(function () {}); }); });   // кадры шагов догружаются заранее, чтобы при быстрой прокрутке не было пустот
    if (!still && 'IntersectionObserver' in window) {
      ride.classList.add('is-live');
      var see = new IntersectionObserver(function (es) { es.forEach(function (e) { if (e.isIntersecting) { e.target.classList.add('is-in'); see.unobserve(e.target); } }); }, { rootMargin: '0px 0px -18% 0px' });
      $$('.stop__c,.stop__tags,.stop__pin', ride).forEach(function (x) { see.observe(x); });
    }
  }
})();
