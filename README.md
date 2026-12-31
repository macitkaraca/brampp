<p align="center">
  <img src="artwork/brampp-icon-256.png" width="88" alt="BRAMPP icon: three amber server units on a navy background">
</p>

<h1 align="center">BRAMPP</h1>

<p align="center">
  <b>A free, open-source XAMPP / MAMP alternative for Mac that uses your own Homebrew installation.</b><br>
  Apache, Nginx, PHP 8.2–8.6, MariaDB, PostgreSQL and Redis in one native app.
</p>

<p align="center">
  <a href="https://github.com/macitkaraca/brampp/releases/latest"><b>Download for macOS</b></a> ·
  <a href="https://macitkaraca.github.io/brampp/">Website</a> ·
  <a href="README.tr.md">Türkçe</a>
</p>

<p align="center">Apple Silicon · macOS 14 or later · signed with a Developer ID, notarized by Apple · MIT license</p>

![BRAMPP's Domains tab: local sites with their PHP version, web server, HTTPS lock and running state](screenshots/en/domains.png)

BRAMPP is a free, open-source Mac app for web developers. It installs, starts and upgrades Apache, Nginx, PHP, MariaDB, PostgreSQL and Redis through [Homebrew](https://brew.sh), gives each project a `.test` address with trusted HTTPS, and can put a site on the internet for a while so that you can show it to a client or open it on your phone. It brings no servers of its own: the app, Terminal and `brew upgrade` work with the same packages.

## What it does

- **Services.** Start, stop and restart Apache, Nginx, PHP-FPM, MariaDB, PostgreSQL and Redis from a window or the menu bar. Newer versions are shown before anything is upgraded.
- **Local domains with HTTPS.** Type `myproject.test`; BRAMPP creates the site folder and a certificate your Mac trusts (mkcert), and writes the virtual host and the `/etc/hosts` lines.
- **A PHP version for each site.** PHP 8.2, 8.3, 8.4, 8.5 and 8.6 run side by side. Upload size, memory and running time can be set per site.
- **Databases.** Create, back up and restore MariaDB and PostgreSQL databases. phpMyAdmin and Adminer install from the app; phpMyAdmin accepts SQL files of up to 2 GB, Adminer up to 1 GB.
- **Node.js, Python and ASP.NET Core.** BRAMPP starts the services the app needs, runs the app behind Apache or Nginx and restarts it if it crashes.
- **Sharing.** BRAMPP opens a temporary public address through a Cloudflare quick tunnel, with a QR code and, if you want, a password and a time limit. No Cloudflare account is needed.
- **Checks before a restart.** If the configuration of Apache or Nginx has a mistake, the running server is left alone and BRAMPP names the file and the line.
- **AI assistants.** A built-in [MCP server](https://macitkaraca.github.io/brampp/mcp/) with 25 tools lets Claude Code, Claude Desktop or ChatGPT Codex create sites, start services, read logs and query databases, within the permissions you set.

The interface is in English and Turkish. [All features](https://macitkaraca.github.io/brampp/features/)

## Install

1. Download `BRAMPP-<version>.dmg` from [Releases](https://github.com/macitkaraca/brampp/releases/latest) and drag BRAMPP to the Applications folder.
2. Open it. The setup wizard shows which Homebrew packages are missing and installs only the ones you approve.
3. Press **New Domain**, enter a name such as `myproject.test`, and open `https://myproject.test`.

You need a Mac with Apple Silicon and macOS 14 or later. If Homebrew is missing, the wizard helps you install it. Intel Macs are not supported. To check the signature of the app:

```bash
spctl -a -vvv -t exec /Applications/BRAMPP.app
```

The output should contain `source=Notarized Developer ID`. [Requirements and troubleshooting](https://macitkaraca.github.io/brampp/install/)

![BRAMPP's Services tab: web servers, PHP versions, Node.js and Python with their state and ports](screenshots/en/services.png)

## Use it from an AI assistant

Turn the server on under **Settings → MCP**. It is off by default and answers only this Mac. Claude Code needs this `.mcp.json` in the project folder:

```json
{
  "mcpServers": {
    "brampp": { "type": "http", "url": "http://127.0.0.1:8765/mcp" }
  }
}
```

Setup for Claude Desktop and ChatGPT Codex, the list of all 25 tools and the permissions are on the [MCP page](https://macitkaraca.github.io/brampp/mcp/).

## What it does not do

- It does not set up production servers. It configures the Mac you develop on.
- It contains no web or database servers. What Homebrew cannot install, BRAMPP cannot manage.
- It does not manage containers.
- It does not run on Intel Macs, Windows or Linux.

## Questions

**Can I use it instead of XAMPP or MAMP on a Mac?** Yes. It does the same job with Apache, PHP, MariaDB and phpMyAdmin, and adds Nginx, PostgreSQL, Redis, Node.js, Python and ASP.NET Core. [How to switch](https://macitkaraca.github.io/brampp/compare/#switch)

**Will it change the Homebrew setup I already have?** It uses the packages you have and does not install a second copy, but it changes their configuration files. During setup it sets Apache to port 80 and gives each PHP version its own port. If you configure Nginx, it backs up `nginx.conf` and writes a new one. When you add a site, it writes that site's configuration for Apache or Nginx and undoes it if the server does not accept it.

**When does it ask for a password?** For changes to `/etc/hosts` and for clearing a log. macOS asks once for your own account password when the local certificate authority is set up. If Homebrew is missing, its installer asks for the administrator password in Terminal.

**How do I remove it?** Quit BRAMPP and delete the app; your Homebrew services and site folders stay. If you keep using Apache or Nginx, do not delete the `ssl` folder in `~/Library/Application Support/BRAMPP`: it holds the certificates of your sites. [Uninstalling step by step](https://macitkaraca.github.io/brampp/install/#uninstall)

## Guides

- [Import a large SQL file in phpMyAdmin on a Mac](https://macitkaraca.github.io/brampp/guides/phpmyadmin-large-sql/)
- [Open a local site on your phone, or share it](https://macitkaraca.github.io/brampp/guides/local-site-on-phone/)
- [Several PHP versions on one Mac, one per site](https://macitkaraca.github.io/brampp/guides/php-versions/)
- [Install phpMyAdmin on a Mac with Homebrew](https://macitkaraca.github.io/brampp/guides/phpmyadmin-mac/)
- [HTTPS on localhost for Mac](https://macitkaraca.github.io/brampp/guides/local-https/)
- [Apache and Nginx side by side](https://macitkaraca.github.io/brampp/guides/apache-nginx-together/)
- [MCP server for MySQL and local sites](https://macitkaraca.github.io/brampp/guides/mcp-local-dev/)

## Build from source

```bash
git clone https://github.com/macitkaraca/brampp.git
cd brampp
xcodebuild build -project macos/BRAMPP.xcodeproj -scheme BRAMPP -configuration Release
```

See [CONTRIBUTING.md](CONTRIBUTING.md) to take part, [SECURITY.md](SECURITY.md) to report a vulnerability, and the [changelog](https://macitkaraca.github.io/brampp/changelog/) for what each release changed.

## License

[MIT](LICENSE). Built by [Macit Karaca](https://github.com/macitkaraca) at [Karaca Technology](https://karacatechnology.com). The name stands for Brew, Redis, Apache, MySQL, PostgreSQL and PHP, and is pronounced "bremp".
