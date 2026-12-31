extends PanelContainer

# "About" screen with two tabs: project/authors and the full license notices
# (GPL "Appropriate Legal Notices" + every third-party license shipped in the build).

signal back_requested

const REPO_URL := "https://github.com/SkrinVex/rixof"
const UPSTREAM_URL := "https://github.com/RigsOfRods/rigs-of-rods"
const GPL_TEXT_PATH := "res://assets/LICENSE_CONTENT.txt"
## Shipped with the van; its author asks for the text to stay with the model.
const VAN_README := "res://assets/official/vehicles/furgon4x4/README.txt"
const SEVER_CREDITS := "res://assets/official/vehicles/sever107/CREDITS.txt"
const BURAN_CREDITS := "res://assets/official/vehicles/buran650/CREDITS.txt"
const Z130_CREDITS := "res://assets/official/vehicles/z130/CREDITS.txt"
const VLT2109_CREDITS := "res://assets/official/vehicles/vlt_2109/CREDITS.txt"
const VLT2110_CREDITS := "res://assets/official/vehicles/vlt_2110/CREDITS.txt"
const IMPULSE_CREDITS := "res://assets/official/vehicles/impulse12e/Impulse.txt"
const KOLOS_CREDITS := "res://assets/official/vehicles/kolos80/CREDITS.txt"
const GITHUB_ICON_PATH := "res://assets/ui/github_mark.png"

const GODOT_CPP_LICENSE := """MIT License

Copyright (c) 2017-present Godot Engine contributors.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""

var current_tab := "about"
var tab_buttons: Dictionary = {}
var about_scroll: ScrollContainer = null
var licenses_scroll: ScrollContainer = null
var _about_vb: VBoxContainer = null
var _licenses_vb: VBoxContainer = null
var _title_lbl: Label = null
var _back_btn: Button = null
var _built_lang := ""

func _ready() -> void:
	name = "AboutPanel"
	visible = false
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_apply_safe_area_margins()
	if get_viewport() != null and not get_viewport().size_changed.is_connected(_apply_safe_area_margins):
		get_viewport().size_changed.connect(_apply_safe_area_margins)
	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 24, 24, 18, 18))

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 14)
	add_child(root_vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	root_vb.add_child(hdr)
	var bar := ColorRect.new()
	bar.custom_minimum_size = Vector2(4, 24)
	bar.visible = false
	hdr.add_child(bar)
	_title_lbl = Label.new()
	_title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 24)
	_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr.add_child(_title_lbl)
	var tabs := HBoxContainer.new()
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.alignment = BoxContainer.ALIGNMENT_CENTER
	tabs.add_theme_constant_override("separation", 8)
	hdr.add_child(tabs)
	for id in ["about", "licenses"]:
		var tb := Button.new()
		tb.name = "BtnAboutTab_" + id
		tb.custom_minimum_size = Vector2(150, 42)
		tb.add_theme_font_size_override("font_size", 14)
		tb.pressed.connect(switch_tab.bind(id))
		tabs.add_child(tb)
		tab_buttons[id] = tb
	_back_btn = Button.new()
	_back_btn.name = "BtnAboutBack"
	_back_btn.custom_minimum_size = Vector2(120, 42)
	_back_btn.add_theme_font_size_override("font_size", 14)
	RixofUI.style_button(_back_btn, RixofUI.COL_CARD, RixofUI.COL_ASPHALT_HOVER, 12)
	_back_btn.pressed.connect(func(): back_requested.emit())
	hdr.add_child(_back_btn)

	about_scroll = _make_scroll()
	root_vb.add_child(about_scroll)
	_about_vb = _scroll_column(about_scroll)
	licenses_scroll = _make_scroll()
	root_vb.add_child(licenses_scroll)
	_licenses_vb = _scroll_column(licenses_scroll)

	refresh_localization()
	switch_tab("about")

func on_opened() -> void:
	if _built_lang != Loc.lang:
		refresh_localization()
	switch_tab("about")

func get_active_scroll() -> ScrollContainer:
	return about_scroll if current_tab == "about" else licenses_scroll

func switch_tab(id: String) -> void:
	current_tab = id
	about_scroll.visible = (id == "about")
	licenses_scroll.visible = (id == "licenses")
	for k in tab_buttons.keys():
		var b: Button = tab_buttons[k]
		RixofUI.style_pill_tab(b, k == id, 12, 16, 8)
	get_active_scroll().scroll_vertical = 0

func refresh_localization() -> void:
	_built_lang = Loc.lang
	_title_lbl.text = Loc.t("INFORMATION", "ИНФОРМАЦИЯ")
	(tab_buttons["about"] as Button).text = Loc.t("ABOUT", "О ПРОЕКТЕ")
	(tab_buttons["licenses"] as Button).text = Loc.t("LICENSES", "ЛИЦЕНЗИИ")
	_back_btn.text = Loc.t("BACK", "НАЗАД")
	_build_about()
	_build_licenses()

# ---------------------------------------------------------------------------------------------
# About tab
# ---------------------------------------------------------------------------------------------

func _build_about() -> void:
	_clear(_about_vb)
	var version := str(ProjectSettings.get_setting("application/config/version", ""))

	var brand := Label.new()
	brand.text = "RIXOF"
	brand.add_theme_font_size_override("font_size", 46)
	brand.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	_about_vb.add_child(brand)
	var ver := Label.new()
	var gv := Engine.get_version_info()
	ver.text = Loc.t("Version %s  ·  Godot Engine %s", "Версия %s  ·  Godot Engine %s") % [version, str(gv.get("string", ""))]
	ver.add_theme_font_size_override("font_size", 13)
	ver.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	RixofUI.apply_mono(ver)
	_about_vb.add_child(ver)
	_spacer(_about_vb, 6)

	_para(_about_vb, Loc.t(
		"Rixof is a soft-body driving simulator for phones and PCs. Every vehicle is a frame of nodes and beams calculated two thousand times per second, so metal bends, suspension works through its full travel and a load in the bed actually shifts the truck.",
		"Rixof — симулятор вождения с мягкотелой физикой для телефонов и ПК. Каждая машина собрана из узлов и балок, которые рассчитываются две тысячи раз в секунду: кузов мнётся, подвеска отрабатывает весь ход, а груз в кузове действительно раскачивает машину."))
	_para(_about_vb, Loc.t(
		"The physics comes from Rigs of Rods, the open-source simulator its community has been building since 2005. Rixof runs that core inside Godot Engine and adds touch and gamepad controls, a new interface, online sessions and a mod hub for vehicles and maps, including maps made for Rigs of Rods.",
		"Физика взята из Rigs of Rods — открытого симулятора, который сообщество развивает с 2005 года. Rixof запускает это ядро внутри Godot Engine и добавляет сенсорное управление и геймпад, новый интерфейс, сетевую игру и хаб модов для машин и карт, в том числе карт от Rigs of Rods."))

	_section(_about_vb, Loc.t("DEVELOPMENT", "РАЗРАБОТКА"))
	_credit(_about_vb, "SkrinVex", Loc.t("Author of Rixof: game code, physics port, vehicles, maps and interface", "Автор Rixof: код игры, порт физики, машины, карты и интерфейс"))

	_section(_about_vb, Loc.t("BUILT ON", "ОСНОВА"))
	_credit(_about_vb, "Rigs of Rods", Loc.t(
		"Pierre-Michel Ricordel (pricorde), Thomas Fischer (tdev), Petr Ohlidal and all Rigs of Rods contributors",
		"Pierre-Michel Ricordel (pricorde), Thomas Fischer (tdev), Petr Ohlidal и все участники Rigs of Rods"))
	_credit(_about_vb, "Godot Engine", Loc.t(
		"Juan Linietsky, Ariel Manzur and the Godot Engine contributors",
		"Juan Linietsky, Ariel Manzur и участники Godot Engine"))

	_section(_about_vb, Loc.t("VEHICLES & SOUND", "МАШИНЫ И ЗВУК"))
	_credit(_about_vb, "Martin Trafas", Loc.t("Original body models of the Kurogane S86 and E36 (CC BY 4.0, modified)", "Исходные модели кузовов Kurogane S86 и E36 (CC BY 4.0, с изменениями)"))
	_credit(_about_vb, "IVA (W1ZZERZ)", Loc.t("Original body model of the Kurogane S13 (CC BY 4.0, modified)", "Исходная модель кузова Kurogane S13 (CC BY 4.0, с изменениями)"))
	_credit(_about_vb, "3D Cars Studio", Loc.t("Original model of the Kurogane F82 (CC BY 4.0, modified)", "Исходная модель Kurogane F82 (CC BY 4.0, с изменениями)"))
	_credit(_about_vb, "SixSong, konst_cain, Socksthecat, the_86_guy, Oppenheimer, corych, Gaby4545, alexanderlyreo, Serjogasan, Lexyc16, bordres, flathat3d, jonver87", Loc.t("Wheels, wings, exhaust and roll cage of the Kurogane S13 (Sketchfab, CC BY 4.0, modified)", "Диски, спойлеры, выхлоп и каркас Kurogane S13 (Sketchfab, CC BY 4.0, с изменениями)"))
	if FileAccess.file_exists(SEVER_CREDITS):
		_credit(_about_vb, "Arkady Gribachev (prephonat)", Loc.t("Original body model of the Sever 107 (CC BY 4.0, modified)", "Исходная модель кузова Север 107 (CC BY 4.0, с изменениями)"))
	if FileAccess.file_exists(VAN_README):
		_credit(_about_vb, "free3dart, Masa", Loc.t("Furgon III 4x4: 3D model; truck, textures and off-road tyre", "Фургон III 4×4: 3D-модель; трак, текстуры и внедорожная шина"))
	if FileAccess.file_exists(BURAN_CREDITS):
		_credit(_about_vb, "ПГГПУ (vrpspu), Noizemaker, thisisjoewells, 13FPanska_Mikova_Adela, Mihacappy", Loc.t("Original Ural motorcycle model (Sketchfab, CC BY 4.0, modified) and sound recordings for Buran 650 (Freesound, CC0 1.0)", "Исходная модель мотоцикла «Урал» (Sketchfab, CC BY 4.0, с изменениями) и записи звуков для «Буран 650» (Freesound, CC0 1.0)"))
	if FileAccess.file_exists(Z130_CREDITS):
		_credit(_about_vb, "romunql", Loc.t("Original body model of the Z-130 (Sketchfab, CC BY 4.0, modified)", "Исходная модель кузова З-130 (Sketchfab, CC BY 4.0, с изменениями)"))
		_credit(_about_vb, "jerry.berumen, InspectorJ, ikbenraar", Loc.t("Engine, air brake and horn recordings of the Z-130 (Freesound, CC BY 4.0, CC0 1.0)", "Записи двигателя, пневматики и сигнала З-130 (Freesound, CC BY 4.0, CC0 1.0)"))
	if FileAccess.file_exists(VLT2109_CREDITS):
		_credit(_about_vb, "mamont nikita", Loc.t("Original model of the VLT 2109 (Sketchfab, CC BY 4.0, modified)", "Исходная модель ВЛТ 2109 (Sketchfab, CC BY 4.0, с изменениями)"))
	if FileAccess.file_exists(VLT2110_CREDITS):
		_credit(_about_vb, "nyranarod", Loc.t("Original model of the VLT 2110 (Sketchfab Free Standard, modified)", "Исходная модель ВЛТ 2110 (Sketchfab Free Standard, с изменениями)"))
	if FileAccess.file_exists(IMPULSE_CREDITS):
		_credit(_about_vb, "IENBA, bsumusictech", Loc.t("Electric hub-motor and bike bell recordings for Impulse 12E (Freesound, CC0 1.0)", "Записи мотор-колеса и велосипедного звонка для «Импульс 12E» (Freesound, CC0 1.0)"))
	if FileAccess.file_exists(KOLOS_CREDITS):
		_credit(_about_vb, "roboroo, lucasfuchs, jmagiera, mickyman5000, radwoc, Mihacappy, ipears1, chainsaw_dinner_party", Loc.t("Kolos 80 & SV-420 tractor/hoist sound recordings (Freesound, CC0 1.0)", "Записи звуков трактора и подъёмника «Колос 80 и SV-420» (Freesound, CC0 1.0)"))
	_credit(_about_vb, "Andreabarata, ikbenraar, Adam Vrtílka, EvanBoyerman", Loc.t("Engine recordings of the Kurogane F82, E36, S13 and K-250 (CC0, CC BY 4.0, CC BY 3.0, CC BY 4.0; cut into loops)", "Записи двигателей Kurogane F82, E36, S13 и K-250 (CC0, CC BY 4.0, CC BY 3.0, CC BY 4.0; нарезаны на петли)"))
	_credit(_about_vb, "qopsinonstudios", Loc.t("Engine recording of the Kurogane S86, starters", "Запись двигателя Kurogane S86, стартеры"))
	_credit(_about_vb, "Joseph SARDIN, BigSoundBank.com", Loc.t("Recordings of rain, wind, thunder, wipers and snow", "Записи дождя, ветра, грома, дворников и снега"))

	_section(_about_vb, Loc.t("SOURCE CODE", "ИСХОДНЫЙ КОД"))
	_para(_about_vb, Loc.t(
		"Rixof is open source. The code, issue tracker and releases live on GitHub.",
		"У Rixof открытый исходный код. Код, баг-трекер и релизы — на GitHub."))
	var gh := Button.new()
	gh.name = "BtnGitHub"
	gh.text = "github.com/SkrinVex/rixof"
	gh.custom_minimum_size = Vector2(0, 48)
	gh.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	gh.add_theme_font_size_override("font_size", 15)
	gh.add_theme_constant_override("h_separation", 12)
	gh.alignment = HORIZONTAL_ALIGNMENT_LEFT
	gh.expand_icon = false
	var icon_tex := _load_icon(GITHUB_ICON_PATH, 26)
	if icon_tex != null:
		gh.icon = icon_tex
	RixofUI.style_button(gh, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 2, 16, 10)
	gh.tooltip_text = REPO_URL
	gh.pressed.connect(func(): OS.shell_open(REPO_URL))
	_about_vb.add_child(gh)

	_spacer(_about_vb, 10)
	var legal := Label.new()
	legal.text = Loc.t(
		"© 2026 SkrinVex. Rixof is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License, version 3. It is distributed WITHOUT ANY WARRANTY. Third-party components are covered by their own licenses.",
		"© 2026 SkrinVex. Rixof — свободное программное обеспечение: его можно распространять и изменять на условиях GNU General Public License версии 3. Программа поставляется БЕЗ КАКИХ-ЛИБО ГАРАНТИЙ. Сторонние компоненты распространяются по собственным лицензиям.")
	legal.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	legal.add_theme_font_size_override("font_size", 12)
	legal.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_about_vb.add_child(legal)
	var lic_btn := Button.new()
	lic_btn.name = "BtnOpenLicenses"
	lic_btn.text = Loc.t("VIEW LICENSES", "ПОКАЗАТЬ ЛИЦЕНЗИИ")
	lic_btn.custom_minimum_size = Vector2(0, 42)
	lic_btn.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	lic_btn.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(lic_btn, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 2, 16, 8)
	lic_btn.pressed.connect(switch_tab.bind("licenses"))
	_about_vb.add_child(lic_btn)
	_spacer(_about_vb, 12)

# ---------------------------------------------------------------------------------------------
# Licenses tab
# ---------------------------------------------------------------------------------------------

func _build_licenses() -> void:
	_clear(_licenses_vb)
	_para(_licenses_vb, Loc.t(
		"Rixof includes the following software and content. Each entry lists its authors, what it covers in this build and the license it is distributed under. Use \"Show license text\" to read the full terms.",
		"В состав Rixof входят перечисленные ниже программы и материалы. Для каждого указаны авторы, к чему он относится в этой сборке и лицензия. Полный текст открывается кнопкой «Показать текст лицензии»."))

	var godot_lic := Engine.get_license_info()
	var gpl := ""
	if FileAccess.file_exists(GPL_TEXT_PATH):
		gpl = FileAccess.get_file_as_string(GPL_TEXT_PATH)

	_license_card(
		"Rixof",
		["Copyright © 2026 SkrinVex"],
		Loc.t("Game code: Godot scripts and the native simulation library", "Код игры: скрипты Godot и нативная библиотека симуляции"),
		"GNU General Public License v3.0",
		gpl,
		REPO_URL)
	_license_card(
		"Rigs of Rods",
		[
			"Copyright © 2005–2012 Pierre-Michel Ricordel",
			"Copyright © 2007–2012 Thomas Fischer",
			"Copyright © 2013–2024 Petr Ohlidal",
			Loc.t("and the Rigs of Rods contributors", "и участники Rigs of Rods"),
		],
		Loc.t("Soft-body physics core, ground models, shared meshes, textures, particle textures and the turn-signal sound",
			"Ядро мягкотелой физики, модели грунтов, общие меши и текстуры, текстуры частиц и звук поворотника"),
		"GNU General Public License v3.0",
		gpl,
		UPSTREAM_URL)
	_license_card(
		"Kurogane S86",
		[
			Loc.t("Body model: Martin Trafas, modified by SkrinVex (debadged, new plates, separated doors and lamps, engine bay and underbody)",
				"Модель кузова: Martin Trafas, изменена SkrinVex (убраны эмблемы, новые номера, отделены двери и фары, добавлены моторный отсек и днище)"),
			Loc.t("Engine sound: qopsinonstudios", "Звук двигателя: qopsinonstudios"),
			Loc.t("Chassis, suspension, lighting and configurations: SkrinVex", "Шасси, подвеска, свет и комплектации: SkrinVex"),
		],
		Loc.t("Vehicle", "Автомобиль"),
		"Creative Commons Attribution 4.0 International",
		str(godot_lic.get("CC-BY-4.0", "")),
		"https://creativecommons.org/licenses/by/4.0/")
	_license_card(
		"Kurogane S13",
		[
			Loc.t("Body and wheel model: \"Nissan Silvia S13\" by IVA (W1ZZERZ on Sketchfab), modified by SkrinVex (badge removed, opening panels and lamps separated, paintable body)",
				"Модель кузова и дисков: «Nissan Silvia S13», автор IVA (W1ZZERZ на Sketchfab), изменена SkrinVex (убрана эмблема, отделены открывающиеся панели и фонари, окрашиваемый кузов)"),
			Loc.t("Tuning parts: wheels, wings, exhaust and roll cage by the authors listed in LICENSE.txt of the vehicle and in CREDITS.md, modified by SkrinVex", "Детали тюнинга: диски, спойлеры, выхлоп и каркас, авторы указаны в LICENSE.txt машины и в CREDITS.md, изменены SkrinVex"),
			Loc.t("Interior: from the Kurogane S86, based on a model by Martin Trafas", "Салон: от Kurogane S86, на основе модели Martin Trafas"),
			Loc.t("Engine sound: \"SR20DET 200SX S13 - Straight pipe sound\" by Adam Vrtílka (Wikimedia Commons, CC BY 3.0), cut into loops; starter: qopsinonstudios", "Звук двигателя: «SR20DET 200SX S13 - Straight pipe sound», автор Adam Vrtílka (Wikimedia Commons, CC BY 3.0), нарезан на петли; стартер: qopsinonstudios"),
			Loc.t("Chassis, suspension, lighting and configurations: SkrinVex", "Шасси, подвеска, свет и комплектации: SkrinVex"),
		],
		Loc.t("Vehicle", "Автомобиль"),
		"Creative Commons Attribution 4.0 International",
		str(godot_lic.get("CC-BY-4.0", "")),
		"https://creativecommons.org/licenses/by/4.0/")
	_license_card(
		"Kurogane E36",
		[
			Loc.t("Body and wheel model: \"BMW E36 M3\" by Martin Trafas (TinoD2 on Sketchfab), modified by SkrinVex (badges removed, opening panels and lamps separated, own fog lamps, grille and engine bay, paintable body)",
				"Модель кузова и дисков: «BMW E36 M3», автор Martin Trafas (TinoD2 на Sketchfab), изменена SkrinVex (убраны эмблемы, отделены открывающиеся панели и фонари, свои противотуманки, решётка и моторный отсек, окрашиваемый кузов)"),
			Loc.t("Interior: from the Kurogane S86, based on a model by Martin Trafas", "Салон: от Kurogane S86, на основе модели Martin Trafas"),
			Loc.t("Engine sound: \"BMWM3_01.wav\" by ikbenraar (freesound.org, CC BY 4.0), idle by Andreabarata (freesound.org, CC0), cut into loops; starter: qopsinonstudios", "Звук двигателя: «BMWM3_01.wav», автор ikbenraar (freesound.org, CC BY 4.0), холостой ход: Andreabarata (freesound.org, CC0), нарезаны на петли; стартер: qopsinonstudios"),
			Loc.t("Chassis, suspension, lighting and configurations: SkrinVex", "Шасси, подвеска, свет и комплектации: SkrinVex"),
		],
		Loc.t("Vehicle", "Автомобиль"),
		"Creative Commons Attribution 4.0 International",
		str(godot_lic.get("CC-BY-4.0", "")),
		"https://creativecommons.org/licenses/by/4.0/")
	_license_card(
		"Kurogane F82",
		[
			Loc.t("Body, interior and wheel model: \"BMW M4 F82\" by 3D Cars Studio on Sketchfab, modified by SkrinVex (badges removed, simplified, opening panels and lamps separated, own screens, gauges, engine bay, boot and spoilers, paintable body)",
				"Модель кузова, салона и дисков: «BMW M4 F82», автор 3D Cars Studio на Sketchfab, изменена SkrinVex (убраны эмблемы, сетка облегчена, отделены открывающиеся панели и фонари, свои экраны, приборы, моторный отсек, багажник и спойлеры, окрашиваемый кузов)"),
			Loc.t("Optional wheels: from the Kurogane S13, based on a model by IVA", "Сменные диски: от Kurogane S13, на основе модели IVA"),
			Loc.t("Engine sound: \"AUDIO M4 WAV.wav\" by Andreabarata (freesound.org, CC0), high revs from \"BMWM3_01.wav\" by ikbenraar (freesound.org, CC BY 4.0), cut into loops, equalized; starter: qopsinonstudios", "Звук двигателя: «AUDIO M4 WAV.wav», автор Andreabarata (freesound.org, CC0), высокие обороты из «BMWM3_01.wav», автор ikbenraar (freesound.org, CC BY 4.0), нарезаны на петли, выровнены по тембру; стартер: qopsinonstudios"),
			Loc.t("Chassis, suspension, lighting and configurations: SkrinVex", "Шасси, подвеска, свет и комплектации: SkrinVex"),
		],
		Loc.t("Vehicle", "Автомобиль"),
		"Creative Commons Attribution 4.0 International",
		str(godot_lic.get("CC-BY-4.0", "")),
		"https://creativecommons.org/licenses/by/4.0/")
	if FileAccess.file_exists(SEVER_CREDITS):
		_license_card(
			Loc.t("Sever 107", "Север 107"),
			[
				Loc.t("Body model: \"Old Car - VAZ 2107\" by Arkady Gribachev (prephonat), CC BY 4.0, modified by SkrinVex", "Модель кузова: «Old Car - VAZ 2107», автор Arkady Gribachev (prephonat), CC BY 4.0, изменена SkrinVex"),
				Loc.t("Engine sounds: Beeld en Geluid (CC BY-SA 3.0), Adrian _ (CC BY 3.0), adapted by SkrinVex", "Звуки двигателя: Beeld en Geluid (CC BY-SA 3.0), Adrian _ (CC BY 3.0), адаптация SkrinVex"),
			],
			Loc.t("Vehicle", "Автомобиль"),
			Loc.t("Sources and licenses", "Источники и лицензии"),
			FileAccess.get_file_as_string(SEVER_CREDITS),
			"https://sketchfab.com/3d-models/old-car-vaz-2107-91270dab9d1a47c7ba7ffaaf8c8b0beb")
	if FileAccess.file_exists(VAN_README):
		_license_card(
			"Furgon III 4x4",
			[
				Loc.t("3D model: free3dart. Truck, textures and tyre: Masa", "3D-модель: free3dart. Трак, текстуры и шина: Masa"),
				Loc.t("Sounds: victormalloy, Bansemer, joedeshon, FreqMan, themfish", "Звуки: victormalloy, Bansemer, joedeshon, FreqMan, themfish"),
			],
			Loc.t("Vehicle, free of charge only", "Автомобиль, только бесплатное распространение"),
			Loc.t("Author's terms (readme)", "Условия авторов (readme)"),
			FileAccess.get_file_as_string(VAN_README),
			"http://gfx-3d-model.blogspot.com/")
	if FileAccess.file_exists(BURAN_CREDITS):
		_license_card(
			Loc.t("Buran 650", "Буран 650"),
			[
				Loc.t("Original motorcycle model: \"Ural\" by PGGPU (vrpspu on Sketchfab, CC BY 4.0), modified by SkrinVex (scale, geometry, parts, materials, gauges, mirrors, grab handles, Sputnik & Cargo sidecars, chassis, lights and physics)", "Исходная модель мотоцикла: «Урал» — ПГГПУ (vrpspu на Sketchfab, CC BY 4.0), изменена SkrinVex (масштаб, геометрия, разбиение деталей, материалы, приборы, зеркала, поручни, коляски Sputnik и Cargo, шасси, освещение и физика)"),
				Loc.t("Engine, starter, shift and horn recordings: Noizemaker, thisisjoewells, 13FPanska_Mikova_Adela, Mihacappy (Freesound, CC0 1.0)", "Записи двигателя, стартера, КПП и сигнала: Noizemaker, thisisjoewells, 13FPanska_Mikova_Adela, Mihacappy (Freesound, CC0 1.0)"),
			],
			Loc.t("Motorcycle (Solo, Sputnik & Cargo sidecars)", "Мотоцикл (Solo, коляски Sputnik и Cargo)"),
			"Creative Commons Attribution 4.0 International",
			FileAccess.get_file_as_string(BURAN_CREDITS),
			"https://sketchfab.com/3d-models/3eb88a618e2a4b1b82bdd120b959c833")
	if FileAccess.file_exists(Z130_CREDITS):
		_license_card(
			Loc.t("Z-130", "З-130"),
			[
				Loc.t("Body model: \"ZIL 130 (body) / Lowpoly\" by romunql, CC BY 4.0, modified by SkrinVex (separated parts, chassis, gauges, lights, materials, physics)", "Модель кузова: «ZIL 130 (body) / Lowpoly», автор romunql, CC BY 4.0, изменена SkrinVex (разделение деталей, ходовая часть, приборы, свет, материалы, физика)"),
				Loc.t("Sounds: jerry.berumen, InspectorJ (CC BY 4.0), ikbenraar (CC0 1.0), Freesound", "Звуки: jerry.berumen, InspectorJ (CC BY 4.0), ikbenraar (CC0 1.0), Freesound"),
			],
			Loc.t("Vehicle", "Автомобиль"),
			"Creative Commons Attribution 4.0 International",
			FileAccess.get_file_as_string(Z130_CREDITS),
			"https://sketchfab.com/3d-models/zil-130-body-lowpoly-48c2d4c7691c411396a0c22aca853518")
	if FileAccess.file_exists(VLT2109_CREDITS):
		_license_card(
			Loc.t("VLT 2109", "ВЛТ 2109"),
			[
				Loc.t("3D model: \"VAZ 2109\" by mamont nikita, CC BY 4.0, modified by VLT", "3D-модель: «VAZ 2109», автор mamont nikita, CC BY 4.0, изменена VLT"),
				Loc.t("Engine sound: qopsinonstudios. Node-and-beam base: SkrinVex / Rixof", "Звук двигателя: qopsinonstudios. Основа физической сетки: SkrinVex / Rixof"),
			],
			Loc.t("Vehicle", "Автомобиль"),
			"Creative Commons Attribution 4.0 International",
			FileAccess.get_file_as_string(VLT2109_CREDITS),
			"https://sketchfab.com/3d-models/vaz-2109-cae567b477284a0c978da6e68d660200")
	if FileAccess.file_exists(VLT2110_CREDITS):
		_license_card(
			Loc.t("VLT 2110", "ВЛТ 2110"),
			[
				Loc.t("3D model: \"Lada (VAZ) 2110\" by nyranarod, Sketchfab Free Standard, modified by VLT", "3D-модель: «Lada (VAZ) 2110», автор nyranarod, Sketchfab Free Standard, изменена VLT"),
				Loc.t("Engine sound: qopsinonstudios. Node-and-beam base: SkrinVex / Rixof", "Звук двигателя: qopsinonstudios. Основа физической сетки: SkrinVex / Rixof"),
			],
			Loc.t("Vehicle", "Автомобиль"),
			"Sketchfab Free Standard",
			FileAccess.get_file_as_string(VLT2110_CREDITS),
			"https://sketchfab.com/3d-models/lada-vaz-2110-6622502050b548ef85796886f319dc99")
	if FileAccess.file_exists(IMPULSE_CREDITS):
		_license_card(
			Loc.t("Impulse 12E", "Импульс 12E"),
			[
				Loc.t("Electric scooter model, configs (Yard, Courier, Night Shift) and physics: SkrinVex", "Модель электросамоката, комплектации (Yard, Courier, Night Shift) и физика: SkrinVex"),
				Loc.t("Hub-motor and bell recordings: IENBA, bsumusictech (Freesound, CC0 1.0)", "Записи мотор-колеса и звонка: IENBA, bsumusictech (Freesound, CC0 1.0)"),
			],
			Loc.t("Electric scooter (Yard, Courier & Night Shift)", "Электросамокат (Yard, Courier и Night Shift)"),
			Loc.t("Credits (CC0 1.0 audio)", "Источники и лицензии (звук CC0 1.0)"),
			FileAccess.get_file_as_string(IMPULSE_CREDITS),
			"https://creativecommons.org/publicdomain/zero/1.0/")
	if FileAccess.file_exists(KOLOS_CREDITS):
		_license_card(
			Loc.t("Kolos 80 & SV-420", "Колос 80 и SV-420"),
			[
				Loc.t("Tractor, SV-420 tipper trailers, cargo models and physics adaptation: SkrinVex", "Трактор, прицепы-самосвалы SV-420, модели грузов и адаптация физики: SkrinVex"),
				Loc.t("Engine, starter, shift, horn and hoist recordings: Freesound CC0 1.0 contributors", "Записи двигателя, стартера, КПП, сигнала и подъёмника: авторы Freesound (CC0 1.0)"),
			],
			Loc.t("Tractor, trailers & cargo pack", "Трактор, прицепы и грузы"),
			Loc.t("Credits (CC0 1.0 audio)", "Источники и лицензии (звук CC0 1.0)"),
			FileAccess.get_file_as_string(KOLOS_CREDITS),
			"https://creativecommons.org/publicdomain/zero/1.0/")
	_license_card(
		"Kurogane K-250",
		[
			Loc.t("Body model: \"lowpoly Nissan Frontier 2016\" by car-bag (CGTrader, Royalty Free License), adapted by SkrinVex (debadged, separated lamps, paintable body, working hood, doors, tailgate and controls)",
				"Модель кузова: «lowpoly Nissan Frontier 2016», автор car-bag (CGTrader, Royalty Free License), адаптирована SkrinVex (убраны эмблемы, отделены фары, окрашиваемый кузов, открывающиеся капот, двери и борт, анимированные органы управления)"),
			Loc.t("Engine sound: recordings 754775 and 754777 by EvanBoyerman (freesound.org, CC BY 4.0), cut into loops; effects: qopsinonstudios, SkrinVex", "Звук двигателя: записи 754775 и 754777, автор EvanBoyerman (freesound.org, CC BY 4.0), нарезаны на петли; эффекты: qopsinonstudios, SkrinVex"),
			Loc.t("Frame, suspension, lighting and configurations: SkrinVex", "Рама, подвеска, свет и комплектации: SkrinVex"),
		],
		Loc.t("Vehicle. CC BY 4.0 covers the Rixof work on it; the body model is used under the CGTrader Royalty Free License", "Автомобиль. CC BY 4.0 относится к работе Rixof; модель кузова используется по лицензии CGTrader Royalty Free"),
		"Creative Commons Attribution 4.0 International",
		str(godot_lic.get("CC-BY-4.0", "")),
		"https://creativecommons.org/licenses/by/4.0/")
	_license_card(
		Loc.t("Crash test dummy", "Краш-тест манекен"),
		[Loc.t("\"Mannequin\" from the Universal Animation Library by Quaternius", "«Mannequin» из Universal Animation Library, автор Quaternius")],
		Loc.t("3D model", "3D-модель"),
		"CC0 1.0 Universal",
		str(godot_lic.get("CC0-1.0", "")),
		"https://creativecommons.org/publicdomain/zero/1.0/")
	_license_card(
		Loc.t("Engine seizure sound", "Звук заклинивания двигателя"),
		[Loc.t("Public domain dedication", "Передан в общественное достояние")],
		Loc.t("Sound effect", "Звуковой эффект"),
		"CC0 1.0 Universal",
		str(godot_lic.get("CC0-1.0", "")),
		"https://creativecommons.org/publicdomain/zero/1.0/")
	_license_card(
		Loc.t("Weather and wiper sounds", "Звуки погоды и дворников"),
		[Loc.t("Recordings by Joseph SARDIN, BigSoundBank.com, cut and looped", "Записи Joseph SARDIN, BigSoundBank.com, обрезаны и зациклены")],
		Loc.t("Sound effects", "Звуковые эффекты"),
		"CC0 1.0 Universal",
		str(godot_lic.get("CC0-1.0", "")),
		"https://creativecommons.org/publicdomain/zero/1.0/")
	_license_card(
		"Noto Sans Mono",
		["Copyright 2022 The Noto Project Authors (github.com/notofonts/latin-greek-cyrillic)"],
		Loc.t("Interface font", "Шрифт интерфейса"),
		"SIL Open Font License 1.1",
		str(godot_lic.get("OFL-1.1", "")),
		"https://openfontlicense.org")
	_license_card(
		"Sofia Sans Condensed",
		["Copyright 2019 The Sofia Sans Project Authors (github.com/lettersoup/Sofia-Sans)"],
		Loc.t("Lettering of the number plates", "Надписи на номерных знаках"),
		"SIL Open Font License 1.1",
		str(godot_lic.get("OFL-1.1", "")),
		"https://openfontlicense.org")
	_license_card(
		"Godot Engine",
		["Copyright © 2014-present Godot Engine contributors", "Copyright © 2007-2014 Juan Linietsky, Ariel Manzur"],
		Loc.t("Game engine", "Игровой движок"),
		"MIT License",
		Engine.get_license_text(),
		"https://godotengine.org/license")
	_license_card(
		"godot-cpp",
		["Copyright © 2017-present Godot Engine contributors"],
		Loc.t("C++ bindings used by the native simulation library", "C++-привязки, через которые работает нативная библиотека симуляции"),
		"MIT License",
		GODOT_CPP_LICENSE,
		"https://github.com/godotengine/godot-cpp")
	_license_card(
		"SkrinVex",
		[Loc.t("Rixof Proving Grounds map (built by hand), logo, splash screen and interface artwork", "Карта Rixof Proving Grounds (собрана вручную), логотип, заставка и графика интерфейса"),
		Loc.t("Caldera Island map (generated by a script); lettering on its signs: PT Sans Narrow by ParaType, Neucha and Russo One by Jovanny Lemonad", "Карта «Остров Кальдера» (создана скриптом); надписи на её указателях: PT Sans Narrow — ParaType, Neucha и Russo One — Jovanny Lemonad")],
		Loc.t("Original Rixof content", "Собственные материалы Rixof"),
		"© 2026 SkrinVex",
		"",
		"")

	_section(_licenses_vb, Loc.t("GODOT ENGINE THIRD-PARTY COMPONENTS", "СТОРОННИЕ КОМПОНЕНТЫ GODOT ENGINE"))
	_para(_licenses_vb, Loc.t(
		"Godot Engine is built from the components below. Their full license texts follow the list.",
		"Godot Engine включает перечисленные ниже компоненты. Полные тексты их лицензий приведены после списка."))
	var comp_lines := PackedStringArray()
	for comp in Engine.get_copyright_info():
		var lic_ids := PackedStringArray()
		var holders := PackedStringArray()
		for part in comp.get("parts", []):
			var lid := str(part.get("license", ""))
			if not lid.is_empty() and not lic_ids.has(lid):
				lic_ids.append(lid)
			for h in part.get("copyright", []):
				if not holders.has("© " + str(h)):
					holders.append("© " + str(h))
		comp_lines.append("%s — %s\n    %s" % [str(comp.get("name", "")), ", ".join(lic_ids), "\n    ".join(holders)])
	var comp_lbl := _mono_text("\n\n".join(comp_lines))
	_licenses_vb.add_child(comp_lbl)
	var ids: Array = godot_lic.keys()
	ids.sort()
	for lid in ids:
		_license_card(str(lid), [], Loc.t("License text used by Godot Engine components", "Текст лицензии компонентов Godot Engine"), str(lid), str(godot_lic[lid]), "")
	_spacer(_licenses_vb, 12)

func _license_card(title: String, holders: Array, covers: String, license_name: String, full_text: String, url: String) -> void:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 14, 16, 16, 12, 12))
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 4)
	card.add_child(vb)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 10)
	vb.add_child(head)
	var t := Label.new()
	t.text = title
	t.add_theme_font_size_override("font_size", 17)
	t.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	head.add_child(t)
	var lic := Label.new()
	lic.text = license_name
	lic.add_theme_font_size_override("font_size", 12)
	lic.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	lic.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lic.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	RixofUI.apply_mono(lic, true)
	head.add_child(lic)

	if not covers.is_empty():
		var c := Label.new()
		c.text = covers
		c.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		c.add_theme_font_size_override("font_size", 13)
		c.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		vb.add_child(c)
	for h in holders:
		var hl := Label.new()
		hl.text = str(h)
		hl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		hl.add_theme_font_size_override("font_size", 13)
		hl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		vb.add_child(hl)

	if full_text.is_empty() and url.is_empty():
		_licenses_vb.add_child(card)
		return
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 8)
	vb.add_child(actions)
	var body_holder := VBoxContainer.new()
	if not full_text.is_empty():
		var toggle := Button.new()
		toggle.text = Loc.t("SHOW LICENSE TEXT", "ПОКАЗАТЬ ТЕКСТ ЛИЦЕНЗИИ")
		toggle.custom_minimum_size = Vector2(0, 38)
		toggle.add_theme_font_size_override("font_size", 12)
		RixofUI.style_button(toggle, RixofUI.graphite(0.9), RixofUI.COL_ASPHALT_HOVER, 2, 12, 6)
		var text_copy := full_text
		toggle.pressed.connect(func():
			if body_holder.get_child_count() == 0:
				# Built lazily: the GPL alone is ~35 KB of wrapped text, too heavy to lay out up front on phones.
				body_holder.add_child(_mono_text(text_copy))
				toggle.text = Loc.t("HIDE LICENSE TEXT", "СКРЫТЬ ТЕКСТ ЛИЦЕНЗИИ")
			else:
				for ch in body_holder.get_children():
					ch.queue_free()
				toggle.text = Loc.t("SHOW LICENSE TEXT", "ПОКАЗАТЬ ТЕКСТ ЛИЦЕНЗИИ")
		)
		actions.add_child(toggle)
	if not url.is_empty():
		var link := Button.new()
		link.text = url.replace("https://", "")
		link.custom_minimum_size = Vector2(0, 38)
		link.add_theme_font_size_override("font_size", 12)
		RixofUI.style_button(link, RixofUI.graphite(0.9), RixofUI.COL_ASPHALT_HOVER, 2, 12, 6)
		link.pressed.connect(func(): OS.shell_open(url))
		actions.add_child(link)
	vb.add_child(body_holder)
	_licenses_vb.add_child(card)

# ---------------------------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------------------------

func _make_scroll() -> ScrollContainer:
	var sc := ScrollContainer.new()
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	return sc

func _scroll_column(sc: ScrollContainer) -> VBoxContainer:
	# Centered reading column: long lines are hard to read on wide screens.
	var center := HBoxContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.alignment = BoxContainer.ALIGNMENT_CENTER
	sc.add_child(center)
	var vb := VBoxContainer.new()
	vb.custom_minimum_size = Vector2(0, 0)
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 10)
	center.add_child(vb)
	var fit := func():
		var w := sc.size.x - 8.0
		vb.custom_minimum_size.x = clampf(w, 280.0, 860.0)
		vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL if w <= 860.0 else Control.SIZE_SHRINK_CENTER
	sc.resized.connect(fit)
	return vb

func _clear(c: Node) -> void:
	for ch in c.get_children():
		c.remove_child(ch)
		ch.queue_free()

func _spacer(parent: Control, h: float) -> void:
	var s := Control.new()
	s.custom_minimum_size = Vector2(0, h)
	parent.add_child(s)

func _para(parent: Control, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", 16)
	l.add_theme_color_override("font_color", Color(RixofUI.COL_TEXT, 0.88))
	l.add_theme_constant_override("line_spacing", 4)
	parent.add_child(l)

func _section(parent: Control, text: String) -> void:
	_spacer(parent, 8)
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	parent.add_child(l)
	var line := ColorRect.new()
	line.custom_minimum_size = Vector2(0, 1)
	line.color = RixofUI.COL_DIVIDER
	parent.add_child(line)

func _credit(parent: Control, who: String, what: String) -> void:
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 1)
	var n := Label.new()
	n.text = who
	n.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	n.add_theme_font_size_override("font_size", 17)
	n.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	vb.add_child(n)
	var d := Label.new()
	d.text = what
	d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	d.add_theme_font_size_override("font_size", 14)
	d.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(d)
	parent.add_child(vb)

func _mono_text(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", 12)
	l.add_theme_color_override("font_color", Color(RixofUI.COL_TEXT, 0.8))
	RixofUI.apply_mono(l)
	return l

func _load_icon(path: String, px: int) -> Texture2D:
	var img: Image = null
	if ResourceLoader.exists(path):
		var tex := load(path) as Texture2D
		if tex != null:
			img = tex.get_image()
	if img == null:
		img = Image.load_from_file(path)
	if img == null or img.is_empty():
		return null
	if img.is_compressed():
		img.decompress()
	img.resize(px, px, Image.INTERPOLATE_LANCZOS)
	return ImageTexture.create_from_image(img)

func _apply_safe_area_margins() -> void:
	var left := 24.0; var right := 24.0; var top := 18.0; var bottom := 18.0
	var vp := get_viewport()
	if vp != null:
		var win_sz := DisplayServer.window_get_size()
		var safe := DisplayServer.get_display_safe_area()
		var vp_sz := vp.get_visible_rect().size
		if win_sz.x > 0 and win_sz.y > 0 and safe.size.x > 0 and safe.size.y > 0:
			var sx := vp_sz.x / float(win_sz.x)
			var sy := vp_sz.y / float(win_sz.y)
			left = maxf(left, float(safe.position.x) * sx + 12.0)
			top = maxf(top, float(safe.position.y) * sy + 12.0)
			right = maxf(right, float(maxi(0, win_sz.x - (safe.position.x + safe.size.x))) * sx + 12.0)
			bottom = maxf(bottom, float(maxi(0, win_sz.y - (safe.position.y + safe.size.y))) * sy + 12.0)
	offset_left = left; offset_right = -right; offset_top = top; offset_bottom = -bottom
