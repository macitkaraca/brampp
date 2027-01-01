<p align="center">
  <img src="artwork/brampp-icon-256.png" width="88" alt="BRAMPP simgesi: lacivert zemin üzerinde üç kehribar sunucu birimi">
</p>

<h1 align="center">BRAMPP</h1>

<p align="center">
  <b>Mac için ücretsiz, açık kaynak XAMPP / MAMP alternatifi. Kendi Homebrew kurulumunuzla çalışır.</b><br>
  Apache, Nginx, PHP 8.2–8.6, MariaDB, PostgreSQL ve Redis tek pencerede.
</p>

<p align="center">
  <a href="https://github.com/macitkaraca/brampp/releases/latest"><b>macOS için indir</b></a> ·
  <a href="https://macitkaraca.github.io/brampp/tr/">Web sitesi</a> ·
  <a href="README.md">English</a>
</p>

<p align="center">Apple Silicon · macOS 14 ve üstü · imzalı ve Apple noter onaylı · MIT lisansı</p>

![BRAMPP'in Alan Adları sekmesi: yerel siteler, PHP sürümleri, web sunucusu, HTTPS kilidi ve çalışma durumu](screenshots/tr/domains.png)

BRAMPP, Mac'te web geliştirenler için ücretsiz ve açık kaynak bir uygulamadır. Apache, Nginx, PHP, MariaDB, PostgreSQL ve Redis'i [Homebrew](https://brew.sh) üzerinden kurar, başlatır ve günceller; her projeye güvenilir HTTPS'li bir `.test` adresi verir. Bir siteyi müşterinize göstermeniz ya da telefonunuzda açmanız için bir süreliğine internete de açabilir. Kendi sunucularını getirmez: uygulama, Terminal ve `brew upgrade` aynı paketlerle çalışır.

## Neler yapar

- **Servisler.** Apache, Nginx, PHP-FPM, MariaDB, PostgreSQL ve Redis'i pencereden ya da menü çubuğundan başlatır, durdurur, yeniden başlatırsınız. Yeni sürüm çıktığında önce hangi paketlerin değişeceğini görür, sonra güncellersiniz.
- **HTTPS'li yerel alan adları.** `projem.test` yazarsınız; BRAMPP sanal sunucuyu, `/etc/hosts` satırlarını ve site klasörünü hazırlar, Mac'inizin güvendiği sertifikayı oluşturur (mkcert).
- **Her siteye ayrı PHP sürümü.** PHP 8.2, 8.3, 8.4, 8.5 ve 8.6 yan yana çalışır. Yükleme boyutu, bellek ve çalışma süresi siteye özel ayarlanır.
- **Veritabanları.** MariaDB ve PostgreSQL veritabanı oluşturur, yedekler, geri yüklersiniz. phpMyAdmin (MariaDB) ve Adminer (PostgreSQL) uygulamadan kurulur; ikisi de 2 GB'a kadar SQL dosyası alır.
- **Node.js, Python ve ASP.NET Core.** BRAMPP uygulamayı Apache ya da Nginx'in arkasında çalıştırır, çökerse yeniden başlatır, ihtiyaç duyduğu servisleri önce açar.
- **Paylaşım.** BRAMPP, Cloudflare tüneli üzerinden geçici bir internet adresi açar ve karekodunu gösterir; isterseniz kullanıcı adı, parola ve süre sınırı koyarsınız. Cloudflare hesabı gerekmez.
- **Yeniden başlatmadan önce denetim.** Apache ya da Nginx'in ayarında hata varsa çalışan sunucuya dokunulmaz; BRAMPP hatanın dosyasını ve satırını söyler.
- **Yapay zekâ yardımcıları.** 25 araçlı yerleşik [MCP sunucusu](https://macitkaraca.github.io/brampp/tr/mcp/) ile Claude Code, Claude Desktop ya da ChatGPT Codex site oluşturur, servis başlatır, logları okur, veritabanını sorgular. Neye izin vereceğinizi siz seçersiniz.

Arayüz Türkçe ve İngilizcedir. [Özelliklerin tamamı](https://macitkaraca.github.io/brampp/tr/features/)

## Kurulum

1. [Releases](https://github.com/macitkaraca/brampp/releases/latest) sayfasından `BRAMPP-<sürüm>.dmg` dosyasını indirin, BRAMPP'i Uygulamalar klasörüne sürükleyin.
2. Açın. Kurulum sihirbazı eksik Homebrew paketlerini gösterir, yalnızca onayladıklarınızı kurar.
3. **Yeni Alan Adı**'na basın, `projem.test` gibi bir ad yazın ve `https://projem.test` adresini açın.

Apple Silicon işlemcili bir Mac ve macOS 14 ya da üstü gerekir. Homebrew yoksa sihirbaz kurmanıza yardım eder. Intel Mac'ler desteklenmez. Uygulamanın imzasını denetlemek için:

```bash
spctl -a -vvv -t exec /Applications/BRAMPP.app
```

Yanıtta `source=Notarized Developer ID` yazmalı. [Gereksinimler ve sorun giderme](https://macitkaraca.github.io/brampp/tr/install/)

![BRAMPP'in Servisler sekmesi: web sunucuları, PHP sürümleri, Node.js ve Python, durumları ve portlarıyla](screenshots/tr/services.png)

## Yapay zekâ yardımcısıyla kullanmak

**Ayarlar → MCP**'de sunucuyu açın. Kapalı gelir ve yalnızca bu Mac'e yanıt verir. Claude Code için proje klasörüne şu `.mcp.json` dosyasını koyun:

```json
{
  "mcpServers": {
    "brampp": { "type": "http", "url": "http://127.0.0.1:8765/mcp" }
  }
}
```

Claude Desktop ve ChatGPT Codex kurulumu, 25 aracın listesi ve izinler [MCP sayfasında](https://macitkaraca.github.io/brampp/tr/mcp/).

## Yapmadıkları

- Canlı sunucu kurmaz. Yalnızca geliştirme yaptığınız Mac'i ayarlar.
- İçinde web ya da veritabanı sunucusu yoktur. Homebrew'un kurmadığı bir şeyi yönetemez.
- Konteyner yönetmez.
- Intel Mac'te, Windows'ta ve Linux'ta çalışmaz.

## Sorular

**Mac'te XAMPP ya da MAMP yerine kullanabilir miyim?** Evet. BRAMPP de Apache, PHP, MariaDB ve phpMyAdmin'i çalıştırır; ek olarak Nginx, PostgreSQL, Redis, Node.js, Python ve ASP.NET Core'u yönetir. [Geçiş adımları](https://macitkaraca.github.io/brampp/tr/compare/#switch)

**Mevcut Homebrew kurulumumu değiştirir mi?** Kurulu paketlerinizi kullanır, ikinci bir kopya kurmaz; ayar dosyalarını ise değiştirir. Kurulumda Apache'nin portunu 80 yapar, PHP sürümlerine kendi portlarını verir. Nginx'i ayarlarsanız `nginx.conf` dosyasını yedekleyip baştan yazar. Site ekleyince o sitenin ayarını Apache'ye ya da Nginx'e yazar, sunucu kabul etmezse geri alır.

**Ne zaman parola ister?** `/etc/hosts` değişirken ve bir log temizlenirken. Yerel sertifika otoritesi kurulurken macOS bir kez kendi hesabınızın parolasını sorar. Homebrew yoksa yükleyicisi Terminal'de yönetici parolasını ister.

**Nasıl kaldırırım?** BRAMPP'ten çıkın ve uygulamayı silin; Homebrew servisleriniz ve site klasörleriniz kalır. Apache'yi ya da Nginx'i kullanmayı sürdürecekseniz `~/Library/Application Support/BRAMPP` içindeki `ssl` klasörünü silmeyin, sitelerin sertifikaları oradadır. [Adım adım kaldırma](https://macitkaraca.github.io/brampp/tr/install/#uninstall)

## Rehberler

- [phpMyAdmin'de büyük SQL dosyası yükleme](https://macitkaraca.github.io/brampp/tr/guides/phpmyadmin-large-sql/)
- [Localhost'a telefondan bağlanma ve siteyi paylaşma](https://macitkaraca.github.io/brampp/tr/guides/local-site-on-phone/)
- [Mac'te birden çok PHP sürümü, her siteye ayrı sürüm](https://macitkaraca.github.io/brampp/tr/guides/php-versions/)
- [Mac'e phpMyAdmin kurulumu](https://macitkaraca.github.io/brampp/tr/guides/phpmyadmin-mac/)
- [Mac'te localhost HTTPS](https://macitkaraca.github.io/brampp/tr/guides/local-https/)
- [Apache ve Nginx'i birlikte çalıştırmak](https://macitkaraca.github.io/brampp/tr/guides/apache-nginx-together/)
- [MySQL ve yerel siteler için MCP sunucusu](https://macitkaraca.github.io/brampp/tr/guides/mcp-local-dev/)

## Kaynaktan derleme

```bash
git clone https://github.com/macitkaraca/brampp.git
cd brampp
xcodebuild build -project macos/BRAMPP.xcodeproj -scheme BRAMPP -configuration Release
```

Katkıda bulunmak için [CONTRIBUTING.tr.md](CONTRIBUTING.tr.md), güvenlik açığı bildirmek için [SECURITY.tr.md](SECURITY.tr.md), sürümlerdeki değişiklikler için [değişiklik günlüğü](https://macitkaraca.github.io/brampp/tr/changelog/) sayfasına bakın.

## Lisans

[MIT](LICENSE). [Macit Karaca](https://github.com/macitkaraca) tarafından [Karaca Technology](https://karacatechnology.com) bünyesinde geliştirilir. Adı Brew, Redis, Apache, MySQL, PostgreSQL ve PHP'nin baş harflerinden gelir, "bremp" diye okunur.
