<?php
// Kaynak: https://github.com/oubrecht-com/Adminer-phpMyAdmin-Style (7ace47a), Apache License 2.0. BRAMPP için DEĞİŞTİRİLDİ: Türkçe eklendi, metinler İngilizceye düşer.

require_once __DIR__ . '/pma-lang.php';

/** Horni lista zalozek na kazde strance - jako v phpMyAdmin.
* Na zacatek pridava odkazy z leveho panelu (SQL prikaz, Import, Export, Vytvorit tabulku).
* Na strankach, kde Adminer listu nema, ji vytvori s odkazy dane urovne:
* server (Vytvorit databazi, Opravneni, ...), databaze (Pozmenit databazi, Schema, ...)
* nebo tabulka (Vypsat data, Zobrazit strukturu, ...). Odkazy dava Adminer sam
* (homepage(), selectLinks()), plugin je jen zobrazi i na ostatnich strankach.
* @license https://www.apache.org/licenses/LICENSE-2.0 Apache License, Version 2.0
* @license https://www.gnu.org/licenses/gpl-2.0.html GNU General Public License, version 2 (one or other)
*/
class AdminerTopLinks extends Adminer\Plugin {
	use AdminerPmaLang;

	function head($dark = null) {
		$level = "";
		if (isset($_GET["username"]) && Adminer\connection()) { // giriş başarısızsa bağlantı yoktur
			$buffers = ob_get_level();
			try {
				$level = $this->levelLinks();
			} catch (\Throwable $e) {
				while (ob_get_level() > $buffers) {
					ob_end_clean();
				}
			}
		}
		echo Adminer\script("document.addEventListener('DOMContentLoaded', function () {
	var source = document.querySelector('#menu p.links');
	var content = document.getElementById('content');
	var h2 = content && content.querySelector(':scope > h2');
	if (!source || !h2) return;
	// existujici lista hned pod nadpisem (mezi nimi smi byt jen stav ajaxu, hlasky a skripty);
	// odkazy dole na strance (napr. Trvaly odkaz u schematu databaze) listou nejsou
	var bar = null;
	for (var el = h2.nextElementSibling; el; el = el.nextElementSibling) {
		if (el.matches('p.links')) {
			bar = el;
			break;
		}
		if (!(el.id == 'ajaxstatus' || el.matches('.message, .error, script, noscript'))) break;
	}
	if (!bar) {
		bar = document.createElement('p'); // stranka listu nema - vytvorit ji
		bar.className = 'links';
		h2.after(bar);
	}
	// poradi: odkazy z leveho panelu, odkazy urovne (server / databaze / tabulka),
	// pak vlastni odkazy stranky (napr. Vytvorit uzivatele); co uz v liste je, se nepridava
	var present = {};
	bar.querySelectorAll('a').forEach(function (link) {
		present[link.textContent.trim()] = true;
	});
	var first = bar.firstChild;
	source.querySelectorAll('a').forEach(function (link) {
		var copy = link.cloneNode(true);
		copy.removeAttribute('id');
		copy.classList.add('toplink');
		bar.insertBefore(copy, first);
	});
	var level = document.createElement('div');
	level.innerHTML = " . json_encode($level, JSON_HEX_TAG | JSON_HEX_APOS | JSON_HEX_QUOT | JSON_HEX_AMP) . ";
	level.querySelectorAll('a').forEach(function (link) {
		if (present[link.textContent.trim()]) return;
		var url = new URL(link.href, location.href);
		if (url.pathname == location.pathname && url.search == location.search && !url.hash) {
			link.classList.add('active'); // aktualni stranka
		}
		link.classList.add('levellink');
		bar.insertBefore(link, first);
	});
});");
		return null; // null = pokracuji dalsi pluginy i vychozi head() Admineru
	}

	/** Odkazy dane urovne (HTML) - stejne, jake Adminer ukazuje na hlavni strance teto urovne */
	private function levelLinks() {
		$table = $this->currentTable();
		ob_start();
		if (Adminer\DB != "" && $table != "") {
			$status = Adminer\table_status1($table, true);
			if ($status) {
				Adminer\adminer()->selectLinks($status);
			}
		} elseif (Adminer\DB != "") {
			Adminer\adminer()->homepage();
		}
		$html = ob_get_clean();
		if (Adminer\DB == "") {
			$links = array(
				'database' => 'Create database',
				'privileges' => 'Privileges',
				'processlist' => 'Process list',
				'variables' => 'Variables',
				'status' => 'Status',
			);
			foreach ($links as $key => $title) {
				if (Adminer\support($key)) {
					$html .= "<a href='" . Adminer\h(Adminer\ME) . "$key='>" . Adminer\h($this->tr($title)) . "</a>\n";
				}
			}
		}
		$html = preg_replace('~^\s*<p class=["\']links["\']>~', '', $html);
		// odkazy na casti hlavni stranky databaze (#routines, #events, ...) vedou na tu stranku
		$dbPage = Adminer\h(substr(Adminer\ME, 0, -1));
		return preg_replace('~href=([\'"])#~', 'href=${1}' . $dbPage . '#', $html);
	}

	/** Nazev tabulky, se kterou stranka pracuje (vypis, struktura, uprava, indexy, ...) */
	private function currentTable() {
		foreach (array('select', 'table', 'edit', 'indexes', 'foreign', 'trigger', 'check', 'create', 'view') as $key) {
			if (isset($_GET[$key]) && is_string($_GET[$key]) && $_GET[$key] != "") {
				return $_GET[$key];
			}
		}
		return "";
	}

	protected $translations = array(
		'en' => array(
			'' => 'Tabs at the top of every page',
		),
		'tr' => array(
			'' => 'Her sayfanın üstünde sekmeler',
		),
		'cs' => array(
			'' => 'Horní lišta záložek na každé stránce s odkazy SQL příkaz, Import, Export a Vytvořit tabulku',
			'Create database' => 'Vytvořit databázi', // pouzije se, jen kdyz adminer.php nema slovnik (jednojazycna verze)
			'Privileges' => 'Oprávnění',
			'Process list' => 'Seznam procesů',
			'Variables' => 'Proměnné',
			'Status' => 'Stav',
		),
	);
}
