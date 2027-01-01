<?php
// Kaynak: https://github.com/oubrecht-com/Adminer-phpMyAdmin-Style (7ace47a), Apache License 2.0. BRAMPP için DEĞİŞTİRİLDİ: Türkçe eklendi, metinler İngilizceye düşer.

/** Spolecne preklady pluginu Adminer phpMyAdmin Style.
* Text se hleda podle anglickeho zneni:
* 1. v prekladech samotneho Admineru (adminer.php) pro aktualni jazyk,
* 2. ve vlastnich prekladech pluginu ($translations[jazyk]),
* 3. jinak anglicky text.
* adminer.php se nemeni - jeho slovnik se jen cte.
* Soubor obsahuje jen trait a funkci, Adminer z nej zadny plugin nevytvori.
* @license https://www.apache.org/licenses/LICENSE-2.0 Apache License, Version 2.0
* @license https://www.gnu.org/licenses/gpl-2.0.html GNU General Public License, version 2 (one or other)
*/
trait AdminerPmaLang {
	/** Text v aktualnim jazyce podle anglickeho zneni */
	protected function tr($en) {
		$index = adminer_pma_lang_index();
		if (isset($index[$en])) {
			return Adminer\lang($index[$en]);
		}
		$own = $this->translations;
		if (isset($own[Adminer\LANG][$en])) {
			return $own[Adminer\LANG][$en];
		}
		return $en;
	}
}

/** Anglicke texty Admineru => jejich cislo ve slovniku (zkompilovany adminer.php vola lang(cislo)).
* Kdyz Adminer slovnik v teto podobe nema (jina verze), vrati prazdne pole a pouziji se preklady pluginu.
*/
function adminer_pma_lang_index() {
	static $index = null;
	if ($index === null) {
		$index = array();
		if (function_exists('Adminer\get_compressed') && function_exists('Adminer\decompress_string')) {
			foreach (explode("\n", (string) Adminer\decompress_string(Adminer\get_compressed("en"))) as $i => $text) {
				if ($text != "" && strpos($text, "\t") === false && !isset($index[$text])) {
					$index[$text] = $i;
				}
			}
		}
	}
	return $index;
}
