<?php
// Kaynak: https://github.com/oubrecht-com/Adminer-phpMyAdmin-Style (7ace47a), Apache License 2.0. BRAMPP için DEĞİŞTİRİLDİ: Türkçe eklendi, metinler İngilizceye düşer.

require_once __DIR__ . '/pma-lang.php';

/** Uprava hodnoty ve vypisu dat dvojklikem na policko - jako v phpMyAdmin.
* Dela presne to same jako Ctrl+klik v Admineru (vola jeho funkci selectClick),
* je to jen dalsi zpusob, jak upravu vyvolat. Ukladani, Esc i omezeni zustavaji podle Admineru.
* K upravovanemu policku (dvojklikem i Ctrl+klikem) prida male tlacitko pro ulozeni
* (stiskne tlacitko Ulozit pod tabulkou) a pro zruseni (posle do policka klavesu Esc).
* @license https://www.apache.org/licenses/LICENSE-2.0 Apache License, Version 2.0
* @license https://www.gnu.org/licenses/gpl-2.0.html GNU General Public License, version 2 (one or other)
*/
class AdminerDoubleClick extends Adminer\Plugin {
	use AdminerPmaLang;

	function head($dark = null) {
		if (isset($_GET["select"])) {
			// Jednoduchy klik v Admineru zaskrtava radek. Stav zaskrtnuti pred prvnim kliknutim
			// se zapamatuje a po zahajeni upravy vrati, aby dvojklik radek nezaskrtl ani neodskrtl.
			// Zachyceni (capture) probehne pred obsluhou Admineru, ta se pak uz nespusti.
			echo Adminer\script("(function () {
	var checkbox = null, checked = false;
	var saveTitle = '" . Adminer\js_escape($this->tr('Save')) . "';
	var cancelTitle = '" . Adminer\js_escape($this->tr('Cancel') . ' (Esc)') . "';
	function cellOf(target) {
		return target.closest ? target.closest('#table td[data-text]') : null;
	}
	function button(className, text, title, action) {
		var el = document.createElement('button');
		el.type = 'button';
		el.className = 'dblclick-button ' + className;
		el.textContent = text;
		el.title = title;
		el.addEventListener('click', function (event) {
			event.stopPropagation(); // jinak by Adminer klik bral jako oznaceni radku
			action();
		});
		return el;
	}
	// tlacitka k policku, ktere Adminer prave prepnul do upravy
	function addButtons(td) {
		var input = td.firstElementChild;
		if (!input || !input.matches('input, textarea') || td.querySelector('.dblclick-button')) return;
		var save = button('dblclick-save', '✔', saveTitle, function () {
			var submit = document.getElementById('save');
			if (submit) {
				submit.disabled = false;
				submit.click();
			}
		});
		var cancel = button('dblclick-cancel', '✖', cancelTitle, function () {
			// stejne jako Esc v policku - Adminer vrati puvodni obsah bunky (i bez tlacitek)
			input.dispatchEvent(new KeyboardEvent('keydown', {key: 'Escape', bubbles: true, cancelable: true}));
		});
		td.append(save, cancel);
	}
	addEventListener('mousedown', function (event) {
		var td = cellOf(event.target);
		if (td && event.detail == 1) {
			checkbox = td.parentNode.querySelector('input[type=\"checkbox\"]');
			checked = checkbox ? checkbox.checked : false;
		}
	}, true);
	addEventListener('dblclick', function (event) {
		var td = cellOf(event.target);
		if (!td || typeof selectClick != 'function') return;
		var ctrlEvent = {target: event.target, type: 'click', ctrlKey: true, metaKey: true, altKey: false, shiftKey: false};
		if (selectClick.call(td, ctrlEvent, +td.dataset.text, td.dataset.warning)) {
			event.preventDefault();
			event.stopPropagation();
			if (checkbox && checkbox.checked != checked && checkbox.closest('tr') == td.parentNode) {
				checkbox.click(); // pres click, aby Adminer prepocital zvyrazneni radku a pocty
			}
			addButtons(td);
		}
	}, true);
	// Ctrl+klik obslouzi Adminer sam; tady (na konci probublani) uz je policko v uprave
	addEventListener('click', function (event) {
		var td = cellOf(event.target);
		if (td) addButtons(td);
	});
})();");
		}
		return null; // null = pokracuji dalsi pluginy i vychozi head() Admineru
	}

	protected $translations = array(
		'tr' => array(
			'' => 'Hücreyi çift tıklayarak düzenleme',
			'Cancel' => 'Vazgeç',
		),
		'cs' => array(
			'' => 'Úprava hodnoty ve výpisu dat dvojklikem na políčko (stejně jako Ctrl+klik), s tlačítky Uložit a Zrušit',
			'Save' => 'Uložit', // pouzije se, jen kdyz adminer.php nema slovnik (jednojazycna verze)
			'Cancel' => 'Zrušit',
		),
		'en' => array(
			'' => 'Edit a value by double-clicking it',
			'Cancel' => 'Cancel',
		),
	);
}
