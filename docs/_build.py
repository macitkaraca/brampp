#!/usr/bin/env python3
"""Site üreteci: bütün sayfaları, site haritasını ve 404 sayfasını yazar, sonra bağlantıları denetler.

    python3 docs/_build.py            # her şeyi üret + denetle
    python3 docs/_build.py --check    # yalnız denetle

Kaynaklar (GitHub Pages "_" ile başlayanları yayınlamaz):
    _pages/<ad>.json                 başlık, açıklama, yol, tarihler. "modified" YALNIZ sayfanın metni değişince elle değişir.
    _pages/<ad>.en.html, .tr.html    alt sayfa gövdeleri
    _pages/home.html                 ana sayfa; iki dil {{Türkçe||English}} biçiminde yan yana
    _styles/site.css, home.css       ortak stil; yalnız ana sayfanın stili
    _scripts/nav.js, home.js         aynı ayrım
Sürüm numarası ve tarihi değişiklik günlüğünün ilk bölümünden okunur.
"""
import glob, html, json, os, re, sys

ROOT = os.path.dirname(os.path.abspath(__file__))
BASE = "https://macitkaraca.github.io/brampp"
REPO = "https://github.com/macitkaraca/brampp"

# Menü: (dil köküne göre yol, İngilizce, Türkçe)
NAV = [
    ("features/",  "Features",  "Özellikler"),
    ("install/",   "Install",   "Kurulum"),
    ("mcp/",       "MCP",       "MCP"),
    ("compare/",   "Compare",   "Karşılaştırma"),
    ("guides/",    "Guides",    "Rehberler"),
    ("changelog/", "Changelog", "Değişiklikler"),
    ("#faq",       "FAQ",       "SSS"),
]
GUIDES = [
    ("guides/phpmyadmin-large-sql/",  "Large SQL files in phpMyAdmin", "phpMyAdmin'de büyük SQL"),
    ("guides/php-versions/",          "Several PHP versions",          "Birden çok PHP sürümü"),
    ("guides/phpmyadmin-mac/",        "phpMyAdmin on a Mac",           "phpMyAdmin kurulumu"),
    ("guides/local-site-on-phone/",   "Local site on a phone",         "Yerel site telefonda"),
    ("guides/local-https/",           "Local HTTPS",                   "Yerel HTTPS"),
    ("guides/apache-nginx-together/", "Apache and Nginx together",     "Apache ve Nginx birlikte"),
    ("guides/mcp-local-dev/",         "MCP for MySQL",                 "MySQL için MCP"),
]
AY = "Ocak Şubat Mart Nisan Mayıs Haziran Temmuz Ağustos Eylül Ekim Kasım Aralık".split()
MONTH = "January February March April May June July August September October November December".split()

CABLE = '<svg class="drop" viewBox="0 0 24 52" aria-hidden="true"><path pathLength="100" d="M12 0c7 8 8 16 0 25S5 40 12 52"/></svg>'

# Üst çubuktaki simge: uygulama simgesinin çizimi. Renk geçişlerini ana sayfanın sonundaki büyük simge de kullanır.
MARK = ('<svg viewBox="0 0 206 206" aria-hidden="true"><defs><linearGradient id="mk-n" x2="0" y2="1"><stop stop-color="#18405c"/>'
        '<stop offset=".5" stop-color="#092a47"/><stop offset="1" stop-color="#061527"/></linearGradient><linearGradient id="mk-a">'
        '<stop stop-color="#c56a04"/><stop offset="1" stop-color="#f0a412"/></linearGradient></defs>'
        '<rect width="206" height="206" rx="46" fill="url(#mk-n)"/><path d="M156 13c7 6 7 11 1 18s-8 13-2 23" fill="none" '
        'stroke="#b98a2e" stroke-width="7" stroke-linecap="round"/>'
        + "".join(f'<rect x="28" y="{y}" width="150" height="33" rx="8" fill="url(#mk-a)"/><circle class="mk-lamp" cx="156" cy="{y + 16}" r="9"/>'
                  for y in (55, 97, 139)) + "</svg>")


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


def write(path, text):
    full = os.path.join(ROOT, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "w", encoding="utf-8") as f:
        f.write(text)
    print(f"  ✓ docs/{path}  {len(text.encode()) // 1024} KB")


def squeeze_css(css):
    css = re.sub(r"/\*.*?\*/", "", css, flags=re.S)
    return re.sub(r"\s*\n\s*", "\n", css).strip()


def newest(lang):
    """Son sürüm ve tarihi: değişiklik günlüğünün ilk bölümü. Başka yere yazılmaz."""
    m = re.search(r'<section[^>]*id="v\d+">.*?class="eyebrow">([^<]+)<.*?<h2>([\d.]+)</h2>', read(f"_pages/changelog.{lang}.html"), re.S)
    return m.group(2), m.group(1)


def long_date(iso, lang):
    y, m, d = map(int, iso.split("-"))
    return f"{d} {(AY if lang == 'tr' else MONTH)[m - 1]} {y}"


def pages():
    """Bütün sayfalar; ana sayfa ilk sırada."""
    out = []
    for f in sorted(glob.glob(os.path.join(ROOT, "_pages", "*.json"))):
        meta = json.load(open(f, encoding="utf-8"))
        meta["slug"] = os.path.basename(f)[:-5]
        out.append(meta)
    return sorted(out, key=lambda m: (m["path"] != "", m["path"]))


def urls(meta):
    tail = meta["path"] + "/" if meta["path"] else ""
    return tail, {"en": f"{BASE}/{tail}", "tr": f"{BASE}/tr/{tail}"}


# ── Ortak parçalar ────────────────────────────────────────────

def langs(lang, up, tail):
    def link(code, short, name):
        cur = ' aria-current="true"' if code == lang else ""
        href = (up + ("tr/" if code == "tr" else "") + tail) or "./"
        return f'<a href="{href}" hreflang="{code}" lang="{code}" aria-label="{short}, {name}"{cur}>{short}</a>'
    return f'<div class="langs">{link("en", "EN", "English")}{link("tr", "TR", "Türkçe")}</div>'


def topbar(lang, up, base, here, tail):
    links = "".join(f'<a href="{base + p}"{" aria-current=" + chr(34) + "true" + chr(34) if p == here else ""}>{tr if lang == "tr" else en}</a>'
                    for p, en, tr in NAV)
    tr = lang == "tr"
    return f"""<a class="skip" href="#main">{"İçeriğe geç" if tr else "Skip to content"}</a>
<nav class="topbar" aria-label="Site">
  <a class="brandmark" href="{base or './'}">{MARK}<b>BRAMPP</b></a>
  <button class="navtoggle" type="button" aria-label="{"Menü" if tr else "Menu"}" aria-expanded="false" aria-controls="sitenav"><span></span><span></span><span></span></button>
  <div class="navlinks" id="sitenav">{links}</div>
  <div class="barcta">
    {langs(lang, up, tail)}
    <a class="pill pill-dl" href="{REPO}/releases/latest">{"İndir" if tr else "Download"}</a>
  </div>
</nav>"""


def footer(lang, up, tail):
    tr, b = lang == "tr", up + ("tr/" if lang == "tr" else "")
    def column(title, items):
        return f"<div><h2>{title}</h2>" + "".join(f'<a href="{h}">{t}</a>' for h, t in items) + "</div>"
    pick = lambda en, turkish: turkish if tr else en
    site = [(b or "./", pick("Home", "Ana sayfa"))] + [(b + p, pick(en, t)) for p, en, t in NAV if p not in ("guides/", "#faq")]
    guides = [(b + "guides/", pick("All guides", "Bütün rehberler"))] + [(b + p, pick(en, t)) for p, en, t in GUIDES]
    project = [(REPO, pick("Repository", "Depo")), (f"{REPO}/releases/latest", pick("Latest release", "Son sürüm")),
               (f"{REPO}/issues", pick("Report a problem", "Sorun bildir")), (f"{REPO}/blob/main/LICENSE", pick("License", "Lisans"))]
    credit = pick('Built by <a href="https://github.com/macitkaraca"><b>Macit Karaca</b></a> at <a href="https://karacatechnology.com" rel="noopener"><b>Karaca Technology</b></a>',
                  '<a href="https://github.com/macitkaraca"><b>Macit Karaca</b></a> tarafından <a href="https://karacatechnology.com" rel="noopener"><b>Karaca Technology</b></a> bünyesinde geliştirildi')
    return f"""<footer class="sitefoot">
  <div class="wrap footgrid">
    {column(pick("Pages", "Sayfalar"), site)}
    {column(pick("Guides", "Rehberler"), guides)}
    {column(pick("Project", "Proje"), project)}
    <div><h2>{pick("Language", "Dil")}</h2>{langs(lang, up, tail)}</div>
  </div>
  <div class="wrap footbase">
    <p>{credit} · MIT © 2023–2026 Karaca Teknoloji</p>
    <p>{pick('Pronounced "bremp".', '"bremp" diye okunur.')}</p>
  </div>
</footer>"""


def label_tables(body):
    """Tabloyu kaydırma kutusuna alır; dar ekranda satırlar karta döndüğü için hücrelere sütun adını yazar.
    Roller, display:block verilen tablonun ekran okuyucuda tablo kalmasını sağlar."""
    def table(m):
        t = m.group(0)
        head = re.search(r"<thead.*?</thead>", t, re.S)
        names = [] if not head else [html.unescape(re.sub(r"<[^>]+>", "", c)).strip()
                                     for c in re.findall(r"<th[^>]*>(.*?)</th>", head.group(0), re.S)]
        def row(r):
            i = -1
            def cell(c):
                nonlocal i
                i += 1
                if c.group(1) == "th":
                    return f'<th role="rowheader"{c.group(2)}>'
                label = f' data-label="{html.escape(names[i])}"' if i < len(names) and names[i] else ""
                return f'<td role="cell"{label}{c.group(2)}>'
            return re.sub(r"<(th|td)((?:\s[^>]*)?)>", cell, r.group(0).replace("<tr", '<tr role="row"', 1))
        cut = head.end() if head else t.index(">") + 1
        first = t[:cut].replace("<table", '<table role="table"', 1).replace("<tr", '<tr role="row"').replace("<th ", '<th role="columnheader" ').replace("<th>", '<th role="columnheader">')
        return first + re.sub(r"<tr\b.*?</tr>", row, t[cut:], flags=re.S)
    body = re.sub(r"<table\b.*?</table>", table, body, flags=re.S)
    return re.sub(r'(?<!<div class="tscroll">)(\s*)(<table\b.*?</table>)',
                  lambda m: m.group(0) if body[:m.start()].rstrip().endswith('<div class="tscroll">') else f'{m.group(1)}<div class="tscroll">{m.group(2)}</div>',
                  body, flags=re.S)


# ── Yapılandırılmış veri ──────────────────────────────────────

def ld_page(meta, lang, canonical):
    m, tr = meta[lang], lang == "tr"
    crumb = [("BRAMPP", f"{BASE}/tr/" if tr else f"{BASE}/")]
    if meta["path"].startswith("guides/"):
        crumb.append(("Rehberler" if tr else "Guides", crumb[0][1] + "guides/"))
    here = next((t if tr else en for p, en, t in NAV if p == meta["path"] + "/"), m["title"])
    crumb.append((here, canonical))
    return [{
        "@context": "https://schema.org", "@type": meta["type"], ("headline" if meta["type"] == "TechArticle" else "name"): m["title"],
        "description": m["desc"], "inLanguage": lang, "datePublished": meta["published"], "dateModified": meta["modified"],
        "image": f"{BASE}/assets/og-{lang}.jpg", "mainEntityOfPage": canonical,
        "author": {"@type": "Person", "name": "Macit Karaca", "url": "https://github.com/macitkaraca"},
        "publisher": {"@type": "Organization", "name": "Karaca Teknoloji", "url": "https://karacatechnology.com"},
    }, {
        "@context": "https://schema.org", "@type": "BreadcrumbList",
        "itemListElement": [{"@type": "ListItem", "position": i + 1, "name": n, "item": u} for i, (n, u) in enumerate(crumb)],
    }]


def ld_app(meta, lang, canonical):
    m = meta[lang]
    return [{
        "@context": "https://schema.org", "@type": "SoftwareApplication", "name": "BRAMPP", "url": canonical, "inLanguage": lang,
        "description": m["about"], "featureList": m["features"], "applicationCategory": "DeveloperApplication",
        "operatingSystem": "macOS 14+ (Apple Silicon)", "softwareVersion": newest(lang)[0], "dateModified": meta["modified"],
        "downloadUrl": f"{REPO}/releases/latest", "license": "https://opensource.org/licenses/MIT", "isAccessibleForFree": True,
        "offers": {"@type": "Offer", "price": "0", "priceCurrency": "USD"}, "image": f"{BASE}/assets/icon-1024.png",
        "screenshot": [f"{BASE}/assets/{lang}/{n}.webp" for n in ("domains", "services", "database", "phpExtensions")],
        "author": {"@type": "Organization", "name": "Karaca Teknoloji", "alternateName": "Karaca Technology", "url": "https://karacatechnology.com"},
        "creator": {"@type": "Person", "name": "Macit Karaca", "url": "https://github.com/macitkaraca"}, "sameAs": [REPO],
    }]


# ── Sayfa ─────────────────────────────────────────────────────

def bilingual(text, lang):
    return re.sub(r"\{\{((?:(?!\}\}).)*?)\|\|((?:(?!\}\}).)*?)\}\}", lambda m: m.group(1 if lang == "tr" else 2), text, flags=re.S)


def body_of(meta, lang, up, base):
    if meta["slug"] == "home":
        text = re.sub(r"<!--.*?-->\n?", "", read("_pages/home.html"), flags=re.S)
        version, released = newest(lang)
        text = text.replace("{{VERSION}}", version).replace("{{RELEASED}}", released)
        return bilingual(text.replace("{{CABLE}}", CABLE).replace("{{ROOT}}", up).replace("{{UP}}", base), lang)
    body = label_tables(read(f"_pages/{meta['slug']}.{lang}.html").replace("{{UP}}", base))
    if meta["type"] != "WebPage":        # rehberler düz metindir: ilk ara başlığa kadar olan kısım lacivert başlığa girer
        cut, hub = body.index("<h2"), "Rehberler" if lang == "tr" else "Guides"
        crumb = f'<p class="crumb"><a href="{base}">BRAMPP</a> → ' + (hub if meta["path"] == "guides" else f'<a href="{base}guides/">{hub}</a>') + "</p>"
        body = f'<div class="pagehead">\n{crumb}\n{body[:cut].strip()}\n</div>\n<div class="guide">\n{body[cut:]}</div>'
    if meta["slug"] == "changelog":      # onlarca sürüm: en üste atlama listesi
        jump = "".join(f'<a href="#{i}">{v}</a>' for i, v in re.findall(r'<section[^>]* id="(v\d+)">.*?<h2>([\d.]+)</h2>', body, re.S))
        name = "Sürüme git" if lang == "tr" else "Jump to a version"
        return body.replace("</div>\n", f'</div>\n<nav class="wrap" aria-label="{name}"><p class="ver">{jump}</p></nav>\n', 1)
    said = ("Son güncelleme: " if lang == "tr" else "Last updated: ") + long_date(meta["modified"], lang)
    by = '<a rel="author" href="https://github.com/macitkaraca">Macit Karaca</a> · ' if meta["type"] == "TechArticle" else ""
    head_end = body.index("</div>", body.index('class="pagehead"'))
    return body[:head_end] + f'  <p class="meta">{by}<time datetime="{meta["modified"]}">{said}</time></p>\n' + body[head_end:]


def render(meta, lang):
    tail, both = urls(meta)
    depth = len([s for s in meta["path"].split("/") if s]) + (lang == "tr")
    up = "../" * depth                              # site kökü: dile bağlı olmayan dosyalar
    base = up + ("tr/" if lang == "tr" else "")     # dil kökü: sayfa bağlantıları
    if meta["path"] == "" and lang == "tr":
        base = ""                                   # Türkçe ana sayfa zaten kendi kökünde
    home = meta["slug"] == "home"
    title, desc = html.escape(meta[lang]["title"]), html.escape(meta[lang]["desc"])
    ld = "\n".join(f'<script type="application/ld+json">{json.dumps(x, ensure_ascii=False, separators=(",", ":"))}</script>'
                   for x in (ld_app if home else ld_page)(meta, lang, both[lang]))
    css = squeeze_css(read("_styles/site.css") + (read("_styles/home.css") if home else ""))
    js = read("_scripts/nav.js") + (read("_scripts/home.js") if home else "")
    verify = '<meta name="google-site-verification" content="Dr_pnPKU4C_cQ7uToJkgdmhoa7GJ_3wBqu1x2vewY8c">\n' if home else ""
    cls = ' class="page"' if meta["type"] == "WebPage" else ""
    return f"""<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>{title}</title>
<meta name="description" content="{desc}">
{verify}<link rel="canonical" href="{both[lang]}">
<link rel="alternate" hreflang="en" href="{both["en"]}">
<link rel="alternate" hreflang="tr" href="{both["tr"]}">
<link rel="alternate" hreflang="x-default" href="{both["en"]}">
<link rel="icon" type="image/png" href="{up}assets/icon-256.png">
<link rel="apple-touch-icon" href="{up}assets/apple-touch-icon.png">
<link rel="manifest" href="{up}site.webmanifest">
<meta name="theme-color" content="#092a47">
<meta property="og:site_name" content="BRAMPP">
<meta property="og:type" content="{"article" if meta["type"] == "TechArticle" else "website"}">
<meta property="og:locale" content="{"tr_TR" if lang == "tr" else "en_US"}">
<meta property="og:locale:alternate" content="{"en_US" if lang == "tr" else "tr_TR"}">
<meta property="og:title" content="{title}">
<meta property="og:description" content="{desc}">
<meta property="og:url" content="{both[lang]}">
<meta property="og:image" content="{BASE}/assets/og-{lang}.jpg">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="{"BRAMPP: üç raf birimi açık, yerel site HTTPS ile çalışıyor" if lang == "tr" else "BRAMPP: three rack units switched on, a local site running over HTTPS"}">
<meta name="twitter:card" content="summary_large_image">
{ld}
<style>
{css}
</style>
</head>
<body>
{topbar(lang, up, base, meta.get("nav", ""), tail)}
<main id="main"{cls}>
{body_of(meta, lang, up, base).strip()}
</main>
{footer(lang, up, tail)}
<script>
{js.strip()}
</script>
</body>
</html>
"""


def sitemap(all_pages):
    out = ['<?xml version="1.0" encoding="UTF-8"?>',
           '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">']
    for meta in all_pages:
        _, both = urls(meta)
        alt = "".join(f'<xhtml:link rel="alternate" hreflang="{h}" href="{both[l]}"/>' for h, l in (("en", "en"), ("tr", "tr"), ("x-default", "en")))
        out += [f"<url><loc>{both[lang]}</loc><lastmod>{meta['modified']}</lastmod>{alt}</url>" for lang in ("en", "tr")]
    write("sitemap.xml", "\n".join(out + ["</urlset>", ""]))


def not_found():
    """GitHub Pages bunu her derinlikteki yanlış adreste gösterir; bu yüzden bütün bağlantılar tam yoldur."""
    def block(lang, title, text, links):
        return f'<section class="nf" lang="{lang}"><h1>{title}</h1><p class="lede">{text}</p><p>' + " · ".join(f'<a href="/brampp/{h}">{t}</a>' for h, t in links) + "</p></section>"
    en = block("en", "This page does not exist", "The address may have changed.", [("", "Home"), ("features/", "Features"), ("install/", "Install"), ("guides/", "Guides")])
    tr = block("tr", "Böyle bir sayfa yok", "Adres değişmiş olabilir.", [("tr/", "Ana sayfa"), ("tr/features/", "Özellikler"), ("tr/install/", "Kurulum"), ("tr/guides/", "Rehberler")])
    write("404.html", f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>404 · BRAMPP</title>
<meta name="robots" content="noindex">
<link rel="icon" type="image/png" href="/brampp/assets/icon-256.png">
<style>
{squeeze_css(read("_styles/site.css"))}
main{{max-width:640px;margin:0 auto;padding:12vh 24px;display:flex;flex-direction:column;gap:56px}}
.nf p{{margin-top:12px}}
.tr-first .nf:last-child{{order:-1}}
</style>
</head>
<body>
<main>{en}{tr}</main>
<script>if (location.pathname.indexOf('/brampp/tr/') === 0) document.querySelector('main').className = 'tr-first';</script>
</body>
</html>
""")


def check():
    """İç bağlantılar açılıyor mu ve sayfanın kendi dilinde mi kalıyor? (Türkçe sayfanın menüsü bir kez İngilizceye gitmişti.)
    Dil düğmesi bilerek karşı dile gider. #çapalar da aranır."""
    bad = ok = 0
    for f in sorted(glob.glob(os.path.join(ROOT, "**", "index.html"), recursive=True)):
        rel = os.path.relpath(f, ROOT)
        text = open(f, encoding="utf-8").read()
        lang = "tr" if rel.split(os.sep)[0] == "tr" else "en"
        skip = [m.span() for m in re.finditer(r'<div class="langs">.*?</div>', text, re.S)]
        for m in re.finditer(r'(?:href|src)="((?!https?:|mailto:|data:)[^"]*)"', text):
            path, _, anchor = m.group(1).partition("#")
            target = os.path.normpath(os.path.join(ROOT, os.path.dirname(rel), path)) if path else f
            page = os.path.join(target, "index.html") if os.path.isdir(target) else target
            where = os.path.relpath(page, ROOT)
            problem = None
            if not os.path.isfile(page):
                problem = "hedef yok"
            elif anchor and f'id="{anchor}"' not in open(page, encoding="utf-8").read():
                problem = "çapa yok"
            elif page.endswith(".html") and ("tr" if where.split(os.sep)[0] == "tr" else "en") != lang and not any(a <= m.start() < b for a, b in skip):
                problem = "yanlış dil"
            if problem:
                print(f"  ! {rel}: {problem} → {m.group(1)}")
                bad += 1
            else:
                ok += 1
        if "{{" in text or "||" in re.sub(r"<script>.*?</script>", "", text, flags=re.S):
            print(f"  ! {rel}: çözülmemiş yer tutucu")
            bad += 1
    print(f"  ✓ {ok} bağlantı sağlam" if not bad else f"  {bad} sorun")
    return bad == 0


if __name__ == "__main__":
    if "--check" not in sys.argv[1:]:
        found = pages()
        for page in found:
            for language in ("en", "tr"):
                write(os.path.join("" if language == "en" else "tr", page["path"], "index.html"), render(page, language))
        sitemap(found)
        not_found()
    sys.exit(0 if check() else 1)
