<?php
// BRAMPP bu dosyayı kendisi yazar, elle eklenen satır kalmaz.

// Başka bir siteden gelen istek Adminer'e ulaşmaz, boş giriş sayfasına döner.
if (in_array($_SERVER['HTTP_SEC_FETCH_SITE'] ?? '', ['cross-site', 'same-site'], true)
    && ($_SERVER['REQUEST_METHOD'] !== 'GET' || $_GET)) {
    header('Location: ./', true, 303);
    exit;
}

// Adminer burada yalnız PostgreSQL içindir; MariaDB'yi phpMyAdmin yönetir.
if (isset($_GET['username']) && !isset($_GET['pgsql'])) {
    header('Location: ./', true, 303);
    exit;
}

// libpq bağlanırken Kerberos'a bakar; macOS bunu PHP-FPM'in alt süreçlerinde çökertir ve sayfa 503 verir.
putenv('PGGSSENCMODE=disable');

/** Bu Mac'te kurulu veritabanı sunucularını listeler, onlara boş parolayla girilmesine izin verir. */
class AdminerBrampp
{
    private $servers;

    function description()
    {
        return Adminer\LANG === 'tr' ? "Bu Mac'te kurulu PostgreSQL sunucuları ve boş parolayla giriş" : 'PostgreSQL servers installed on this Mac and login with an empty password';
    }

    /** GÜVENLİK, gevşetilmemeli: nedeni `Adminer.swift`te. */
    function login($login, $password)
    {
        return $password === ''
            && Adminer\DRIVER === 'pgsql'
            && preg_match('~^(localhost|127\.0\.0\.1|\[::1])?(:(?!:)|$)~i', Adminer\SERVER)
            && $this->isLocalhost()
            && in_array($_SERVER['HTTP_SEC_FETCH_SITE'] ?? '', ['same-origin', 'none'], true) ? true : null;
    }

    function head($dark = null)
    {
        echo '<style>
#brampp { margin: 0; padding: .6em .8em; list-style: none; border-bottom: 1px solid rgba(128, 128, 128, .35); }
#brampp li, #brampp form { margin: 0; }
#brampp li > *, #brampp button.link { display: flex; align-items: center; gap: .5em; width: 100%; box-sizing: border-box; margin: 0; padding: .2em .3em;
  border: 0; background: none; box-shadow: none; font: inherit; color: inherit; text-align: start; text-shadow: none; }
#brampp form { padding: 0; }
#brampp button.link { cursor: pointer; }
#brampp button.link:hover, #brampp a:hover { text-decoration: underline; }
#brampp i { flex: none; width: .55em; height: .55em; border-radius: 50%; background: #3a9d4a; }
#brampp b { font-weight: bold; }
#brampp .off, #bramppin button:disabled { opacity: .5; }
#brampp .off i { background: #999; }
#brampp small { margin-inline-start: auto; opacity: .7; }
#bramppin { display: flex; flex-wrap: wrap; gap: .5em; margin: 0 0 1em; }
#bramppin button { padding: .45em 1em; }
</style>
';
    }

    /** Giriş ekranında menü, içeriğin formundan ayrıdır: düğmelerin bağlandığı formlar burada durur. */
    function navigation($missing)
    {
        if ($missing === 'auth') {
            foreach ($this->servers() as $i => $server) {
                echo "<form method='post' id='brampp$i' hidden>", $this->fields($server), "</form>\n";
            }
        }
    }

    function loginFormField($name, $heading, $value)
    {
        return $name === 'driver' ? "$heading<select name='auth[driver]'><option value='pgsql'>PostgreSQL</select>\n" : null;
    }

    /** PostgreSQL'in kendi kayıtları listeleri doldurmasın. */
    function databases($flush = true)
    {
        return array_values(array_diff(Adminer\get_databases($flush), ['template1']));
    }

    function schemas()
    {
        return array_values(array_filter(Adminer\schemas(), function ($name) {
            return $name === ($_GET['ns'] ?? '') || ($name !== 'information_schema' && strpos($name, 'pg_') !== 0);
        }));
    }

    function loginForm()
    {
        $buttons = '';
        foreach ($this->servers() as $i => $server) {
            $buttons .= "<button form='brampp$i'" . ($server['on'] ? '' : " disabled title='" . $this->off() . "'") . ">$server[name]</button>\n";
        }
        echo $buttons === '' ? '' : "<div id='bramppin'>\n$buttons</div>\n";
    }

    function databasesPrint($missing)
    {
        $items = '';
        foreach ($this->servers() as $server) {
            $label = "<i></i>$server[name]<small>$server[port]</small>";
            if ($server['driver'] === Adminer\DRIVER && $server['server'] === Adminer\SERVER) {
                $items .= "<li><b>$label</b>\n";
            } elseif (!$server['on']) {
                $items .= "<li class='off'><span title='" . $this->off() . "'>$label</span>\n";
            } elseif (($_SESSION['pwds'][$server['driver']][$server['server']][$server['user']] ?? null) !== null) {
                $items .= "<li><a href='" . Adminer\h(Adminer\auth_url($server['driver'], $server['server'], $server['user'])) . "'>$label</a>\n";
            } else {
                $items .= "<li><form method='post'>" . $this->fields($server) . "<button class='link'>$label</button></form>\n";
            }
        }
        echo $items === '' ? '' : "<ul id='brampp'>\n$items</ul>\n";
    }

    /** Liste her sayfada yeniden okunur: kurulan sunucu hemen görünür, kaldırılan hemen kalkar. */
    private function servers()
    {
        if ($this->servers === null) {
            $this->servers = [];
            $brew = dirname(__DIR__, 4);
            foreach ($this->isLocalhost() ? array_reverse(glob("$brew/opt/postgresql@[0-9]*") ?: []) : [] as $folder) {
                $version = substr(strrchr($folder, '@'), 1);
                // Birden çok sürüm ayrı portlarda çalışır. Son tanım geçerlidir.
                preg_match_all('~^\s*port\s*=?\s*(\d+)~m', (string) @file_get_contents("$brew/var/postgresql@$version/postgresql.conf"), $ports);
                $this->add('PostgreSQL ' . Adminer\h($version), 'pgsql', (int) (end($ports[1]) ?: 5432), 'postgres');
            }
        }
        return $this->servers;
    }

    private function add($name, $driver, $port, $user)
    {
        $server = "127.0.0.1:$port";
        $on = $server === Adminer\SERVER || ($socket = @fsockopen('127.0.0.1', $port, $code, $message, 0.3));
        if (!empty($socket)) {
            fclose($socket);
        }
        $this->servers[] = compact('name', 'driver', 'port', 'user', 'server', 'on');
    }

    private function fields($server)
    {
        $html = Adminer\input_token();
        // Parola alanı yazılmaz, Adminer yokluğunu boş parola sayar: temalar giriş ekranını o alandan tanıyor.
        foreach (['driver' => $server['driver'], 'server' => $server['server'], 'username' => $server['user'], 'db' => ''] as $key => $value) {
            $html .= "<input type='hidden' name='auth[$key]' value='$value'>";
        }
        return $html;
    }

    private function isLocalhost()
    {
        return (bool) preg_match('~^(localhost|127\.0\.0\.1|\[::1])(:\d+)?$~i', $_SERVER['HTTP_HOST'] ?? '');
    }

    private function off()
    {
        return $this->text("Kapalı. BRAMPP'ten başlatın.", 'Stopped. Start it from BRAMPP.');
    }

    private function text($tr, $en)
    {
        return Adminer\h(Adminer\LANG === 'tr' ? $tr : $en);
    }
}
