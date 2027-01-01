<?php
// Kaynak: https://github.com/oubrecht-com/Adminer-phpMyAdmin-Style (7ace47a), Apache License 2.0. BRAMPP için DEĞİŞTİRİLDİ: Türkçe eklendi, metinler İngilizceye düşer.

require_once __DIR__ . '/pma-lang.php';

/** Tlacitko "Zpet" ve formulari pro upravu / vlozeni zaznamu (vedle Ulozit a Smazat).
* Vede tam, kam by se Adminer vratil po ulozeni (skryte pole "referer" formulare),
* typicky na vypis tabulky vcetne filtru a stranky. Kdyz referer chybi nebo vede
* na tento formular (napr. po "Ulozit a pokracovat v upravach"), vede na vypis tabulky.
* Nic neuklada - neulozene zmeny se zahodi.
* @license https://www.apache.org/licenses/LICENSE-2.0 Apache License, Version 2.0
* @license https://www.gnu.org/licenses/gpl-2.0.html GNU General Public License, version 2 (one or other)
*/
class AdminerEditBack extends Adminer\Plugin {
	use AdminerPmaLang;

	function head($dark = null) {
		if (!isset($_GET["edit"]) || !is_string($_GET["edit"]) || $_GET["edit"] == "") {
			return null;
		}
		$selectUrl = Adminer\ME . "select=" . urlencode($_GET["edit"]);
		echo Adminer\script("document.addEventListener('DOMContentLoaded', function () {
	var form = document.getElementById('form');
	var save = form && form.querySelector('input[name=\"save\"]');
	var bar = save && save.closest('p');
	if (!bar) return;
	var target = new URL(" . json_encode($selectUrl, JSON_HEX_TAG | JSON_HEX_APOS | JSON_HEX_QUOT | JSON_HEX_AMP) . ", location.href).href;
	var referer = form.elements['referer'] && form.elements['referer'].value;
	if (referer) {
		try {
			var url = new URL(referer, location.href);
			if (url.origin == location.origin && url.pathname == location.pathname && !url.searchParams.has('edit')) {
				target = url.href;
			}
		} catch (e) {
		}
	}
	var button = document.createElement('input');
	button.type = 'button';
	button.value = '" . Adminer\js_escape($this->tr('Back')) . "';
	button.addEventListener('click', function () {
		location.href = target;
	});
	var submits = bar.querySelectorAll('input[type=\"submit\"]');
	var last = submits[submits.length - 1];
	if (last) {
		last.after(' ', button);
	} else {
		bar.prepend(button, ' ');
	}
});");
		return null; // null = pokracuji dalsi pluginy i vychozi head() Admineru
	}

	protected $translations = array(
		'tr' => array(
			'' => 'Kayıt formunda Geri düğmesi',
			'Back' => 'Geri',
		),
		'cs' => array(
			'' => 'Tlačítko Zpět ve formuláři pro úpravu záznamu',
			'Back' => 'Zpět',
		),
		'en' => array(
			'' => 'Back button in the row form',
			'Back' => 'Back',
		),
	);
}
