# Güvenlik

*[English](SECURITY.md)*

## Açık bildirimi

Herkese açık bir issue yerine özel olarak bildirin: [güvenlik danışmanlığı](https://github.com/macitkaraca/brampp/security/advisories/new) açın ya da **info@karacatechnology.com** adresine yazın.

Saldırganın ne kazandığını, adım adım nasıl üretildiğini ve BRAMPP sürümünü yazın. Çalışan bir kanıt kodu memnuniyetle karşılanır ama şart değil — mekanizmanın açık bir anlatımı başlamak için yeterli.

Bir hafta içinde ilk yanıtı alırsınız. Düzeltme gerekiyorsa bir sonraki sürümde çıkar ve değişiklik kaydı neyin bozuk olduğunu söyler. Düzeltme var olmadan hiçbir şey yayımlanmaz.

## Desteklenen sürümler

Yalnızca en son sürüm. BRAMPP tek geliştiricili, sık sürüm çıkan bir proje; geriye taşıma dalı yok. Düzeltme size güncelleyerek ulaşır — uygulama bunu artık yerinde yapabiliyor.

## BRAMPP makinenizde neye dokunur

Bir şeyin açık olup olmadığına karar verirken işinize yarar:

**Zaten kurulu servisleri sürer.** BRAMPP Homebrew formüllerini başlatır, durdurur ve yapılandırır — Apache, nginx, PHP-FPM, MariaDB, PostgreSQL, Redis. Homebrew ön eki altındaki yapılandırma dosyalarına ve `/etc/hosts`'a yazar. Hiçbirinin kendi kopyasını paketlemez; BRAMPP'ı kaldırınca hepsi çalışmaya devam eder.

**Yönetici hakkını iki yerde ister.** `/etc/hosts` düzenlemesi ve **Loglar** sekmesinde bir logu temizlemek bunu gerektirir. Uygulamada başka hiçbir şey gerektirmez — ne servis kurmak, ne uygulamanın kendini güncellemesi. İki istem daha görebilirsiniz, ikisi de BRAMPP'ın değildir: Homebrew kurulu değilse kendi kurucusu parolanızı Terminal'de ister; yerel sertifika otoritesine güvenirken de macOS yönetici parolasını değil, kendi hesabınızın parolasını sorar. Parolanızı başka bir yerde isteyen bir yapı bizim değildir.

**MCP sunucusu yalnızca loopback'e bağlanır** ve siz açana kadar kapalıdır. Beş izin alanında araç sunar; her alan ayrı ayrı **İzin yok**, **Okuma** ya da **Okuma + Yazma** olarak ayarlanır ve paylaşım alanının varsayılanı **İzin yok**'tur, çünkü o araçlar bir siteyi herkese açık internete koyar. İzin vermediğiniz araç listede görünmez, yine de çağrılırsa reddedilir.

**Paylaşım geçicidir ve asla kendiliğinden olmaz.** Cloudflare Quick Tunnel yalnızca siz isteyince açılır, diske hiç yazılmaz ve BRAMPP kapanınca hepsi kapanır. Arkasında bir şey çalışmayan site paylaşılamaz. Ziyaretçiden parola isterseniz parola bellekte kalır; web sunucusu onun özetini bir dosyadan okur. O dosya paylaşım bitince, BRAMPP paylaşım açıkken kapandıysa sonraki açılışta silinir. phpMyAdmin ve Adminer parolayla da ziyaretçiye açılmaz.

**Güncellemeler kurulmadan önce doğrulanır.** İndirilen dosya güncelleme manifestindeki sağlamayla karşılaştırılır, imzası ve yayıncı kimliği doğrulanır, Apple onayı denetlenir. Aynı denetimler gerçekten kurulan kopyanın üzerinde tekrarlanır — çünkü doğrulanan şeyle kurulan şeyin arasında bir kopyalama vardır.

## Kapsam dışı

"Zaten sizin olarak kod çalıştırabilen bir saldırgan, sizin yapabildiğinizi yapabilir" özetine inen bildirimler BRAMPP açığı değildir. Servislerin kendi zayıf varsayılanları için de aynısı geçerli: Homebrew'un PostgreSQL'i ve Redis'i yerel bağlantıları parolasız kabul eder. MariaDB'de `root`'u bu Mac'e parolasız açan ise BRAMPP'ın kurulum adımıdır; phpMyAdmin ve yerel projeler bağlanabilsin diye, geliştirme makinesi için bilerek yapılmış bir seçimdir ve 2.07'den beri var olan parola sorulmadan kaldırılmaz. Ama BRAMPP'ın parolasız bir veritabanını, daha önce **ulaşamayan** bir şey için ulaşılabilir kıldığı durumlarla ilgileniriz.
