/* Bütün sayfalarda: dar ekrandaki menü paneli. */
(function () {
  var bar = document.querySelector('.topbar'), btn = document.querySelector('.navtoggle'), nav = document.getElementById('sitenav');
  function menu(open) { nav.classList.toggle('open', open); btn.setAttribute('aria-expanded', open); }
  btn.addEventListener('click', function () { menu(!nav.classList.contains('open')); });
  nav.addEventListener('click', function (e) { if (e.target.closest('a')) menu(false); });
  document.addEventListener('click', function (e) { if (!bar.contains(e.target)) menu(false); });
  bar.addEventListener('focusout', function (e) { if (e.relatedTarget && !bar.contains(e.relatedTarget)) menu(false); });
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape' && nav.classList.contains('open')) { menu(false); btn.focus(); }
  });
})();
