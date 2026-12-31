import Foundation

// MARK: - MCPToolsSkill

/// "mcptools" becerisinin metni — hem Claude becerisi (~/.claude/skills/mcptools/SKILL.md)
/// hem de Codex talimat dosyası (~/.codex/AGENTS.md) bu tek kaynaktan yazılır.
///
/// `markdown` bir ŞABLONDUR: uç nokta portu `{{PORT}}` yer tutucusuyla yazılır ve kurulum
/// sırasında `rendered(port:)` ile GERÇEK portla değiştirilir. Yoksa kullanıcı portu
/// değiştirdiğinde ajana yanlış adres anlatılırdı.
///
/// İçerik depodaki `.claude/skills/mcptools/SKILL.md` ile BİREBİR aynıdır; ikisinin
/// ayrışmadığını `testMCPToolsSkill_MatchesRepositorySkillFile` doğrular.
enum MCPToolsSkill {

    /// Beceri adı — kurulum klasörünün adıyla ve ön maddedeki `name:` ile aynı olmalı.
    static let name = "mcptools"

    /// Şablondaki port yer tutucusu.
    static let portPlaceholder = "{{PORT}}"

    /// Port bilinmiyorsa kullanılacak varsayılan (AppSettings.mcpServerPort ile aynı olmalı).
    /// `nonisolated`: varsayılan argüman olarak (installSkill(port:)) çağıranın bağlamında
    /// değerlendirilir; MainActor'a bağlı kalırsa orada uyarı/derleme hatası olur.
    nonisolated static let defaultPort = 8765

    /// Şablonu gerçek portla doldurur — kurulan/yazılan metin budur.
    static func rendered(port: Int) -> String {
        markdown.replacingOccurrences(of: portPlaceholder, with: String(port))
    }

    /// SKILL.md şablonu (ön madde dahil). Yazmadan önce `rendered(port:)`'ten geçir.
    static let markdown = """
    ---
    name: mcptools
    description: Manage a local development environment through BRAMPP's MCP tools — domains, services, databases and logs; use whenever you are working with the BRAMPP MCP server
    ---

    # BRAMPP MCP Server

    BRAMPP (a Homebrew-based XAMPP alternative) publishes an MCP server from inside the
    running app. The tools call the app's LIVE managers — every change you make shows up in
    the BRAMPP window immediately.

    - **Endpoint:** `http://127.0.0.1:{{PORT}}/mcp` (loopback only; JSON-RPC 2.0 over `POST`)
    - **Enable it:** BRAMPP → Settings → MCP → turn the switch on
      (the port is configurable on that screen; default 8765)

    ## When you cannot connect

    If the tools do not respond there are two possibilities, and **the user resolves both**.
    Do not try to launch the app yourself, and do not fall back to another route (shell
    commands, editing files) to do the same job.

    1. **BRAMPP is closed.** Ask the user to open it. The MCP server runs *inside* the app;
       with BRAMPP closed there is no endpoint at all.
    2. **The server is off.** If BRAMPP is open, ask the user to enable **Settings → MCP**.

    If this keeps happening, tell them the permanent fix: **Settings → General → "Launch
    BRAMPP at login"**. The app then registers as a system login item, starts with the
    session and MCP is always ready. One mechanism, and it works for every client (Claude
    Code, Claude Desktop, ChatGPT Codex).

    ## Access permissions — check here first when a tool is missing

    Tools are grouped into five scopes: **Domains**, **Services**, **Databases**, **Logs**,
    **Sharing**.
    Each scope is set in Settings to **No access / Read / Read + write**.

    A tool that is not permitted **never appears** in the `tools/list` response; if it is
    called anyway the request is refused. So when a tool described here is missing from your
    list, or a call is refused on permission grounds, **the problem is not you — it is the
    settings**: ask the user to open **Settings → MCP → Access Permissions** and raise the
    relevant scope. Do not try to accomplish the same thing another way.

    | Scope | Read tools | Write tools |
    | --- | --- | --- |
    | Domains | `list_domains`, `health_check`, `app_status` | `create_domain`, `update_domain`, `set_domain_enabled`, `start_app`, `stop_app` |
    | Services | `service_status` | `start_service`, `stop_service`, `restart_service`, `install_service` |
    | Databases | `db_list`, `db_tables`, `db_describe`, `db_query` | `db_create`, `db_export`, `db_import` |
    | Logs | `read_log`, `read_domain_log` | — |
    | Sharing | `list_shares` | `start_share`, `stop_share` |

    **Sharing defaults to No access**, unlike the other scopes. Its tools put a local site
    on the public internet, so the user turns it on deliberately.

    Database work (queries, dumps, restores) has its own, more detailed skill:
    **`brampp_mysql`**. Read that one first for any task that touches a database — rules such
    as taking a backup before importing live there.

    ## Tools

    ### `list_domains`
    Returns every registered domain: name, platform, web server, port, site folder,
    enabled/running, SSL and HTTP/2. Settings that differ from the default are listed too
    (`maxRequestSize`, `memoryLimit`, `browserCache: false`…). Takes no arguments. — *Domains: read*

    > Example: "List the domains in BRAMPP" → `list_domains`

    ### `create_domain`
    Creates a domain: site folder, vhost, SSL certificate and `/etc/hosts` entries (`127.0.0.1` and `::1`).
    — *Domains: write*

    | Argument | Type | Description |
    | --- | --- | --- |
    | `name` | string | **Required.** e.g. `myapp.test` |
    | `platform` | string | `php` (default), `nodejs`, `python`, `dotnet`, `static` |
    | `web_server` | string | `apache` (default), `nginx` |
    | `port` | integer | Backend port (nodejs/python/dotnet); a free one is assigned if omitted |
    | `ssl` | boolean | Default `true` |
    | `http2` | boolean | Default `false`; see `update_domain` |

    > Example: `{"name": "api.test", "platform": "nodejs", "web_server": "nginx"}`

    ### `update_domain`
    Changes the settings of an existing domain. Only the fields you pass change.
    — *Domains: write*

    | Argument | Type | Description |
    | --- | --- | --- |
    | `name` | string | **Required.** Domain name |
    | `php_version` | string | PHP domains, e.g. `8.5` |
    | `port` | integer | Backend port (nodejs/python/dotnet) |
    | `ssl` | boolean | Turning it off also turns off the HTTPS redirect |
    | `redirect_to_https` | boolean | Send HTTP requests to HTTPS |
    | `http2` | boolean | Needs SSL |
    | `web_server` | string | `apache`, `nginx` |
    | `document_root` | string | Absolute path of the site folder |
    | `max_request_size` | string | e.g. `100M`; on a PHP domain this is the largest file upload. Empty string: no limit (PHP: the php.ini value) |
    | `memory_limit` | string | PHP domains, e.g. `512M`; `0` = unlimited; empty string: the php.ini value |
    | `max_execution_time` | integer | PHP domains, seconds 0–3600; `0` = unlimited, `-1` = the php.ini value |
    | `display_errors` | string | PHP domains: `on`, `off`, `default` (as in php.ini) |
    | `browser_cache` | boolean | `false`: the browser stores nothing, so CSS and JavaScript changes show on reload. Files it stored earlier need ⌘⇧R once (Safari: ⌥⌘R) |
    | `directory_listing` | boolean | `false`: a folder without an index file answers 403 (PHP and static) |
    | `service_dependencies` | array | Service ids to start first, e.g. `["mariadb","redis"]`; `[]` = none |

    The PHP settings affect that one domain. Every other site keeps using php.ini, so prefer
    them over editing php.ini when a single site needs a higher limit. Saving one of them
    reloads PHP, and requests running at that moment on any site using the same PHP version are
    cut off: ask first if a long import may be running. The same happens when such a site moves
    to another PHP version. Always write a unit; `100` is rejected, `100M` is not. A
    `.user.ini` in the project overrides `memory_limit`, `max_execution_time` and
    `display_errors`, so look there when a value seems to have no effect.

    **HTTP/2 on Apache:** the first time, Apache switches to its `event` mode and restarts once,
    which drops the open connections of every Apache site. Say so before the first one. To turn
    it on for many domains, call the tool once per domain: Apache restarts only for the first.
    Moving a domain that has HTTP/2 on from Nginx to Apache can cause the same restart.

    The answer comes back before the web server has checked the new configuration. If it is
    rejected the old settings return; `read_log` says why.

    > Example: `{"name": "shop.test", "http2": true, "max_request_size": "256M"}`

    ### `set_domain_enabled`
    Enables or disables a domain. While disabled the record and site files are kept; only the
    vhost and hosts entry are removed. — *Domains: write*

    | Argument | Type | Description |
    | --- | --- | --- |
    | `name` | string | **Required.** Domain name |
    | `enabled` | boolean | **Required.** `true`/`false` |

    > Example: `{"name": "api.test", "enabled": false}`

    ### `service_status`
    Returns the status of every service (`id`, name, state, port, version). No arguments.
    — *Services: read*

    > Example: "Is MariaDB running?" → `service_status`

    ### `start_service`
    Starts a brew service. — *Services: write*

    | Argument | Type | Description |
    | --- | --- | --- |
    | `id` | string | **Required.** e.g. `httpd`, `nginx`, `mariadb`, `php@8.5`, `redis` |

    > Example: `{"id": "mariadb"}`

    ### `install_service`
    Installs a service that is not present yet, through Homebrew. — *Services: write*

    | Argument | Type | Description |
    | --- | --- | --- |
    | `name` | string | **Required.** Service id from `service_status` |

    Only services in BRAMPP's own catalogue can be installed — an arbitrary formula name is
    refused, so this is not a way to run `brew install` on anything. So is a version Homebrew no
    longer installs, such as `php@8.1`; pick a newer one. The call returns as soon
    as the install starts; it can take minutes, progress shows in the BRAMPP window, and
    `service_status` tells you when it is done.

    Reach for this when a tool reports something missing: sharing needs `cloudflared`, catching
    mail needs `mailpit`.

    ### `stop_service`
    Stops a brew service. Same argument as `start_service`. — *Services: write*

    > Example: `{"id": "nginx"}`

    Note: start/stop are asynchronous — call `service_status` a few seconds later to confirm
    the result. Starting or restarting Apache or Nginx is the exception: the reply waits for the
    server. Its configuration is checked first; if it is broken the call fails with the file, the
    line and the reason, and a running server is left alone. Fix that line, then try again.

    ### `read_log`
    Returns the most recent lines from the BRAMPP console (for debugging). — *Logs: read*

    | Argument | Type | Description |
    | --- | --- | --- |
    | `lines` | integer | Default 50, max 500 |
    | `level` | string | `all` (default), `error`, `warning`. `warning` includes errors |
    | `search` | string | Keep only lines containing this text (case-insensitive) |
    | `since_minutes` | integer | Keep only the last N minutes. Omit it and the whole retained history on disk is searched |
    | `source` | string | `memory` (default) or `file` |

    > Example: `{"lines": 100}` · `{"level": "error", "since_minutes": 15}`

    `memory` is the live buffer — the last ~300 lines, which a noisy `brew install` can sweep
    away on its own. `file` reads the daily log on disk and is the only way to see anything
    older, including lines from before the app was last restarted. Reach for `file` whenever
    the question is "what happened earlier"; the buffer probably no longer holds it.

    If `file` reports an empty log, disk logging is switched off in
    **Settings → Console → Save the console to disk**.

    ### `read_domain_log`
    Reads a domain's web server error/access log, or (for nodejs/python/dotnet) its
    application log. — *Logs: read*

    | Argument | Type | Description |
    | --- | --- | --- |
    | `name` | string | **Required.** Domain name |

    ### `list_shares`
    Lists the Cloudflare tunnels that are open right now, with their public addresses.
    — *Sharing: read*

    ### `start_share`
    Opens a Cloudflare Quick Tunnel for a domain and returns a **public**
    `https://<random>.trycloudflare.com` address. — *Sharing: write*

    | Argument | Type | Description |
    | --- | --- | --- |
    | `name` | string | Domain name — required unless you pass `port` |
    | `port` | integer | Share a plain local HTTP port instead of a domain, e.g. `5173` for a `npm run dev` server that has no BRAMPP domain |
    | `password` | string | Optional. Visitors must enter it together with the user name. 4–64 ASCII characters, no spaces. Not available with `port` |
    | `username` | string | Optional, only with `password`. The user name visitors must enter; without it BRAMPP picks one (`misafir`, or `guest` when BRAMPP is in English) and the reply names it. 1–64 ASCII characters, no spaces, `:` or `#` |
    | `minutes` | integer | Optional, 1–1440. The share closes by itself after this many minutes; without it the share stays open until it is stopped. On a share that is already open it restarts the time from now |

    **The address does not open at once.** Cloudflare still has to publish it in DNS: usually
    seconds, at busy hours minutes. `list_shares` shows when that has happened. Do not request
    the address before then, because a failed lookup is remembered for a minute, and do not
    restart the share: the wait starts over.

    Database and cache ports (3306, 5432, 6379, 11211, 27017) are refused. A Quick Tunnel
    carries HTTP only, so a database client could not connect through it anyway — and these
    services usually run without a password on a development machine.

    If sharing reports that cloudflared is missing, install it with
    `install_service name="cloudflared"` and try again.

    **Do not call this unless the user asked for it.** It takes a site that was reachable only
    on this machine and puts it on the open internet: anyone holding the address can browse it,
    and if the site has no authentication — as local development sites usually do not — they
    can read its data too. Offer `password` when the site shows real data. It is asked only of
    visitors from the internet, not at the local address. API calls that send their own
    `Authorization` header fail while it is on. A site that already asks everyone for its own
    password is refused with `password`; share it without one. If the refusal says that the
    site's own setting exempts this Mac, do not share it without a password: visitors arrive
    through this Mac, so they would be exempt too.

    Before calling it, say plainly what will become public and get a yes. Afterwards, give the
    user the address and remind them it stays open until `stop_share`, or until BRAMPP quits.
    Pass `minutes` when they say how long they need it, and tell them when it will close: a share
    opened again gets a new address, so the link they sent stops working for good.
    If you set a password, give the user name with it: the browser asks for both.

    A site that is not currently serving cannot be shared, and the call is refused rather than
    handing back an address that returns nothing. The same applies to `port`: nothing listening
    on it means no tunnel. The refusal names the cause: the domain is
    disabled, its web server is stopped or has not loaded the site's latest settings (wait a few
    seconds; `read_log` says why if it stays), or — for a Node.js/Python/.NET domain — the app
    behind the reverse proxy is not running. Fix that first (`start_service`, `start_app`, or
    `set_domain_enabled`), then call `start_share` again.

    ### `stop_share`
    Closes the domain's tunnel. — *Sharing: write*

    It can fail: if cloudflared survives both signals the address stays public and the
    tool says so. Do NOT report the share as closed on an error — the site is still on
    the internet and the console line carries the PID needed to kill it by hand.

    | Argument | Type | Description |
    | --- | --- | --- |
    | `name` | string | **Required.** Domain name |

    ### Database tools
    `db_list`, `db_query`, `db_create`, `db_export`, `db_import` — see the **`brampp_mysql`**
    skill for full argument tables, safety rules and workflows.

    ## Testing sites: use HTTPS

    BRAMPP issues a local SSL certificate for every domain and installs it into the system
    trust store. When you check a site in a browser or with `curl`, use **the domain's HTTPS
    address**:

    - Right: `https://myapp.test` — Apache; `https://myapp.test:8443` — Nginx
    - Wrong: `http://127.0.0.1:3001` (the app's backend port — that is behind the reverse
      proxy and skips both the real request path and SSL)

    Hitting the backend port directly does not test what the user actually sees: vhost
    rewrites, headers and the certificate are all out of the picture. The correct URL for
    each domain is in the `url` field of the `list_domains` response — use that.

    ## Notes

    - If your tool list is shorter than this document, the missing tools were **filtered out
      by permissions**: point the user to **Settings → MCP → Access Permissions**.
    - `create_domain` and `set_domain_enabled` write to `/etc/hosts`; that step **may ask for
      an administrator password inside the app**. For `create_domain` the hosts step comes
      FIRST: if it is declined, **nothing is created** — tell the user to check the BRAMPP
      window and call the tool again. (`set_domain_enabled` still enables the domain; its
      reply then says the hosts entry is missing, and sending the same call again retries.)
    - Every change goes through the live managers; the BRAMPP window updates instantly.
    - If the database tools cannot reach MariaDB, start it first with `start_service`.
    - When something fails, the detailed reason is usually in the console: check `read_log`.
      (If the Logs scope is *No access*, that tool will not be visible either.)

    """
}
