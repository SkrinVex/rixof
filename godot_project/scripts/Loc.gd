extends RefCounted
class_name Loc

# Full bidirectional EN <-> RU localization manager with automatic OS locale detection
# and instant live UI tree translation (zero restart required).

static var lang: String = "en" # "en" or "ru"
static var _rev_en_to_ru: Dictionary = {}
static var _rev_ru_to_en: Dictionary = {}
static var _rev_built: bool = false

static func _ensure_reverse_maps() -> void:
	if _rev_built:
		return
	_rev_built = true
	for ru_k in RU_TO_EN.keys():
		var en_v: String = RU_TO_EN[ru_k]
		if not EN_TO_RU.has(en_v) and not _rev_en_to_ru.has(en_v):
			_rev_en_to_ru[en_v] = ru_k
	for en_k in EN_TO_RU.keys():
		var ru_v: String = EN_TO_RU[en_k]
		if not RU_TO_EN.has(ru_v) and not _rev_ru_to_en.has(ru_v):
			_rev_ru_to_en[ru_v] = en_k

static func detect_system_language() -> String:
	var sys_lang := OS.get_locale_language().to_lower()
	if sys_lang.is_empty():
		sys_lang = OS.get_locale().to_lower()
	if sys_lang.begins_with("ru"):
		return "ru"
	return "en"

static func set_lang(code: String) -> void:
	lang = "ru" if code.to_lower().begins_with("ru") else "en"

static func is_ru() -> bool:
	return lang == "ru"

static func t(en_text: String, ru_text: String) -> String:
	return ru_text if lang == "ru" else en_text

# Russian plural form picker: ru_plural(1, "секция", "секции", "секций") -> "секция",
# 2..4 -> "секции", 5..20 / 11..14 -> "секций", 21 -> "секция", 22 -> "секции", 111 -> "секций".
static func ru_plural(n: int, one: String, few: String, many: String) -> String:
	var a := absi(n)
	var m100 := a % 100
	var m10 := a % 10
	if m100 >= 11 and m100 <= 14:
		return many
	if m10 == 1:
		return one
	if m10 >= 2 and m10 <= 4:
		return few
	return many

const _RU_NUM_FEM := ["ноль", "одна", "две", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять", "десять"]
const _RU_NUM_MASC := ["ноль", "один", "два", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять", "десять"]

# "две секции" / "пять секций" / "21 секция" (small numbers spelled out, gender-aware).
static func ru_count(n: int, one: String, few: String, many: String, feminine: bool = true, spell_out: bool = true) -> String:
	var num := str(n)
	if spell_out and n >= 0 and n <= 10:
		num = _RU_NUM_FEM[n] if feminine else _RU_NUM_MASC[n]
	return "%s %s" % [num, ru_plural(n, one, few, many)]

# Language-aware counted noun: count_text(2, "section", "sections", ["секция","секции","секций"]) -> "2 sections" / "две секции"
static func count_text(n: int, en_one: String, en_many: String, ru_forms: Array, feminine: bool = true) -> String:
	if lang == "ru" and ru_forms.size() >= 3:
		return ru_count(n, str(ru_forms[0]), str(ru_forms[1]), str(ru_forms[2]), feminine)
	return "%d %s" % [n, en_one if n == 1 else en_many]

# Format-string helper for Russian-authored modules (ModHub, Multiplayer, Downloads):
# returns exact Russian template in RU mode, or translated English template in EN mode!
static func rf(ru_template: String) -> String:
	if lang == "ru":
		return ru_template
	if RU_TO_EN.has(ru_template):
		return RU_TO_EN[ru_template]
	return ru_template

# Exact EN -> RU dictionary (Main Menu, Settings, HUD, Garage, Maps, Pause, Radial Menu, Configurator, Photo Mode, Sandbox)
const EN_TO_RU := {
	"HANDLING": "УПРАВЛЯЕМОСТЬ",
	"Axle grip multiplies tyre grip. A higher final drive shortens every gear.": "Сцепление оси умножается на общее сцепление шин. Чем выше число главной передачи, тем короче передачи.",
	"Front tyre grip": "Сцепление передних шин",
	"Rear tyre grip": "Сцепление задних шин",
	"Steering lock": "Выворот колёс",
	"Steering return speed": "Скорость возврата руля",
	"Brake balance · front / rear": "Тормоза · перед / зад",
	"Final drive ratio": "Главная передача",
	# Main menu & navigation
	"PLAY": "ИГРАТЬ",
	"GARAGE": "ГАРАЖ",
	"MULTIPLAYER": "МУЛЬТИПЛЕЕР",
	"MODS": "МОДЫ",
	"MOD HUB": "МОДЫ",
	"SETTINGS": "НАСТРОЙКИ",
	"EXIT": "ВЫХОД",
	"ABOUT": "О ПРОЕКТЕ",
	"BACK": "НАЗАД",
	"CLOSE": "ЗАКРЫТЬ",
	"CANCEL": "ОТМЕНА",
	"DONE": "ГОТОВО",
	"OK": "ОК",

	# Map & Vehicle Selectors
	"FREEROAM  •  SELECT MAP": "СВОБОДНАЯ ЕЗДА  •  ВЫБОР КАРТЫ",
	"Select a map to load": "Выберите карту для загрузки",
	"LOAD & DRIVE": "ЗАГРУЗИТЬ И ЕХАТЬ",
	"VEHICLES  |  GARAGE": "ТРАНСПОРТ  |  ГАРАЖ",
	"REPLACE": "ЗАМЕНИТЬ",
	"SPAWN NEW": "ДОБАВИТЬ НОВОЕ",
	"ALL": "ВСЕ",
	"CARS": "АВТО",
	"TRUCKS": "ГРУЗОВИКИ",
	"TRAILERS": "ПРИЦЕПЫ",
	"PROPS": "ПРОПЫ",
	"MY BUILDS": "МОИ СБОРКИ",
	"LOADS": "ГРУЗЫ",
	"USER MODS": "МОДЫ",

	# Pause Menu
	"PAUSED": "ПАУЗА",
	"MY WORLDS": "МОИ МИРЫ",
	"WORLDS": "МИРЫ",
	"EDITOR": "РЕДАКТОР",
	"TRAFFIC": "ТРАФИК",
	"VEHICLE AI": "ИИ МАШИН",
	"SIGNALS": "ПОВОРОТЫ",
	"RADIO FM": "РАДИО FM",
	"WIPERS": "ДВОРНИКИ",
	"WIPERS: INT": "ДВОРНИКИ: ПАУЗА",
	"REPLAY": "ПОВТОР",
	"MOVE CAR": "ПЕРЕНЕСТИ",
	"PARKING": "ПАРКТРОНИК",
	"MISSIONS": "ЗАДАНИЯ",
	"SAVE / LOAD WORLD": "СОХРАНИТЬ / ЗАГРУЗИТЬ МИР",
	"RESUME": "ПРОДОЛЖИТЬ",
	"RESET VEHICLE": "СБРОСИТЬ АВТО",
	"CHANGE VEHICLE": "СМЕНИТЬ АВТО",
	"CHANGE MAP": "СМЕНИТЬ КАРТУ",
	"MAIN MENU": "ГЛАВНОЕ МЕНЮ",

	# Settings Tabs & Labels
	"GAMEPLAY": "ИГРА",
	"CAMERA": "КАМЕРА",
	"GRAPHICS": "ГРАФИКА",
	"AUDIO": "ЗВУК",
	"GAMEPAD": "ГЕЙМПАД",
	"PC CONTROLS": "КЛАВИАТУРА",
	"FIELD OF VIEW (LIVE)": "ПОЛЕ ЗРЕНИЯ (FOV — В РЕАЛЬНОМ ВРЕМЕНИ)",
	"RESET DEFAULT FOV (65° / 76°)": "СБРОСИТЬ FOV ПО УМОЛЧАНИЮ (65° / 76°)",
	"CAMERA BEHAVIOR & PHOTO": "ПОВЕДЕНИЕ КАМЕРЫ И ФОТО",
	"HUD & INDICATORS": "ИНТЕРФЕЙС (HUD)",
	"ADVANCED LIGHTING": "РАСШИРЕННОЕ ОСВЕЩЕНИЕ",
	"FUEL STATION": "АЗС • ЗАПРАВКА",
	"REFUEL 100% [G]": "ЗАПРАВИТЬ 100% [G]",
	"PAUSE PHYSICS": "ПАУЗА ФИЗИКИ",
	"PAUSE PHYSICS (0x)": "ПАУЗА ФИЗИКИ (0x)",
	"RESUME PHYSICS": "ПРОДОЛЖИТЬ ФИЗИКУ",
	"STEERING SENSITIVITY": "ЧУВСТВИТЕЛЬНОСТЬ РУЛЯ",
	"UI SCALE": "МАСШТАБ ИНТЕРФЕЙСА",
	"SOUND VOLUME": "ГРОМКОСТЬ ЗВУКА",
	"PHYSICS": "ФИЗИКА",
	"FULL": "ПОЛНАЯ",
	"LITE": "УПРОЩ.",
	"Full 2000 Hz soft-body physics and crash deformation.": "Полная мягкотелая физика 2000 Гц и деформации при авариях.",
	"Fast 120 Hz rigid-body physics for low-end mobile devices.": "Быстрая 120 Гц физика для слабых мобильных устройств.",
	"ADJUST GAUGE POSITION & SIZE": "НАСТРОИТЬ ПОЗИЦИЮ И РАЗМЕР ПРИБОРОВ",
	"STICK DEADZONE": "МЁРТВАЯ ЗОНА СТИКА",
	"STEER RESPONSE CURVE": "КРИВАЯ ОТКЛИКА РУЛЯ",
	"CONTROLLER BINDINGS": "РАСКЛАДКА ГЕЙМПАДА",
	"LANGUAGE: ENGLISH": "ЯЗЫК: РУССКИЙ",
	"LANGUAGE: RUSSIAN": "ЯЗЫК: РУССКИЙ",

	# HUD TopBar & Controls
	"ORBIT": "ОРБИТА",
	"CHASE": "КАМЕРА",
	"FPV": "САЛОН",
	"RAIL": "РЕЛЬС",
	"FREE CAM": "СВОБ. КАМЕРА",
	"FROZEN": "ЗАМОРОЖ.",
	"SLO": "ЗАМ",
	"LIGHTS": "СВЕТ",
	"LOW BEAM": "БЛИЖНИЙ",
	"HIGH BEAM": "ДАЛЬНИЙ",
	"FOG": "ПТФ",
	"FOG / AUX": "ПТФ / ДОП",
	"BEACONS": "МАЯЧКИ",
	"HAZARDS": "АВАРИЙКА",
	"IGNITION & ENGINE": "ЗАЖИГАНИЕ И ДВИГАТЕЛЬ",
	"POWER OFF": "ВЫКЛ. ПИТАНИЕ",
	"POWER ON": "ВКЛ. ПИТАНИЕ",
	"STOP ENGINE": "ЗАГЛУШИТЬ",
	"START ENGINE": "ЗАВЕСТИ МОТОР",
	"VEHICLE COMMANDS": "КОМАНДЫ АВТО",
	"OPEN ALL": "ОТКРЫТЬ ВСЁ",
	"CLOSE ALL": "ЗАКРЫТЬ ВСЁ",
	"COUPLERS & HITCHES": "СЦЕПКИ И ФАРКОПЫ",
	"TILT STEER": "НАКЛОН",

	# Photo Mode
	"CAPTURE PHOTO": "СНЯТЬ ФОТО",
	"WATERMARK: ON": "ВОДЯНОЙ ЗНАК: ВКЛ",
	"WATERMARK: OFF": "ВОДЯНОЙ ЗНАК: ВЫКЛ",
	"FRAME: ON": "ВОДЯНОЙ ЗНАК: ВКЛ",
	"FRAME: OFF": "ВОДЯНОЙ ЗНАК: ВЫКЛ",
	"PHOTO": "ФОТО",
	"HIDE HUD": "СКРЫТЬ HUD",
	"SHOW HUD": "ВЕРНУТЬ HUD",
	"PHOTO MODE": "ФОТОРЕЖИМ",
	"PHOTO SAVE FAILED": "ОШИБКА СОХРАНЕНИЯ ФОТО",
	"MAP SCRIPTS ARE NOT SUPPORTED YET": "СКРИПТЫ КАРТЫ ПОКА НЕ ПОДДЕРЖИВАЮТСЯ",

	# Free Cam / Lift Car / Walk Mode
	"TP CAR": "АВТО СЮДА",
	"TO CAR": "К АВТО",
	"TO VEHICLE": "К МАШИНЕ",
	"UP": "ВВЕРХ",
	"DOWN": "ВНИЗ",
	"DROP HERE": "ПОСТАВИТЬ",
	"LEVEL": "ВЫРОВНЯТЬ",
	"FINE": "ТОЧНО",
	"FAST": "БЫСТРО",
	"ENTER CAR (F)": "СЕСТЬ В АВТО (F)",
	"RETURN TO CAR (F)": "К МАШИНЕ (F)",
	"JUMP": "ПРЫЖОК",
	"SPRINT": "БЕГ",

	# Radial Menu Slices
	"RESPAWN": "РЕСПАВН",
	"VEHICLE": "МАШИНА",
	"CONFIGURATOR": "КОНФИГУРАТОР",
	"DUMMIES": "МАНЕКЕНЫ",
	"SAFETY GEAR": "СНАРЯЖЕНИЕ",
	"CHARACTER": "ПЕРСОНАЖ",
	"CUSTOMIZE HUD & BUTTONS": "НАСТРОЙКА КНОПОК И HUD",
	"SCREEN EDGE MARGIN": "ОТСТУП ОТ КРАЁВ ЭКРАНА",
	"DUMMY": "МАНЕКЕН",
	"VEHICLES": "ГАРАЖ",
	"WALK / EXIT": "ПЕШКОМ",
	"LIFT CAR": "ПОДНЯТЬ",
	"SWITCH CAR": "СМЕНИТЬ",
	"DELETE CAR": "УДАЛИТЬ",
	"MAPS": "КАРТЫ",
	"MAP": "КАРТА",
	"WEATHER": "ПОГОДА",
	"SHOW MAP": "ПОКАЗАТЬ КАРТУ",
	"HIDE MAP": "СКРЫТЬ КАРТУ",
	"MAP SHOWN": "КАРТА ПОКАЗАНА",
	"MAP HIDDEN": "КАРТА СКРЫТА",
	"TELEPORT HERE": "ТЕЛЕПОРТ СЮДА",
	"PLACE MARKER": "ПОСТАВИТЬ МЕТКУ",
	"DELETE MARKER": "УДАЛИТЬ МЕТКУ",
	"TELEPORTED": "ТЕЛЕПОРТ ВЫПОЛНЕН",
	"HOLD ON THE MAP: TELEPORT OR MARKER  •  TAP A MARKER FOR OPTIONS": "УДЕРЖИВАЙТЕ НА КАРТЕ: ТЕЛЕПОРТ ИЛИ МЕТКА  •  ТАП ПО МЕТКЕ — ДЕЙСТВИЯ",
	"MAP: OFF": "КАРТА: ВЫКЛ",
	"MAP: SMALL": "КАРТА: МИНИ",
	"MAP: BIG": "КАРТА: ОБЗОР",
	"EFFECTS": "ЭФФЕКТЫ",
	"FX: ON": "ЭФФЕКТЫ: ВКЛ",
	"EFFECTS ON": "ЭФФЕКТЫ ВКЛ",
	"EFFECTS OFF": "ЭФФЕКТЫ ВЫКЛ",
	"DRIVE": "ЕЗДА",
	"BODY & TOW": "КУЗОВ / ТРОС",
	"REPAIR/FUN": "РЕМОНТ / ФАН",
	"WORLD": "МИР",
	"ENGINE": "МОТОР",
	"DRIVETRAIN": "ПРИВОД",
	"CRUISE": "КРУИЗ",
	"RADIO": "РАДИО",
	"COMMANDS": "КОМАНДЫ",
	"COUPLERS": "СЦЕПКИ",
	"AI": "ИИ",
	"TOW / TIES": "ТРОС / РЕМНИ",
	"GRAB NODE": "ЗАХВАТ УЗЛА",
	"REPAIR": "РЕМОНТ",
	"DISASSEMBLE": "РАЗОБРАТЬ",
	"EXPLODE": "ВЗОРВАТЬ",
	"FAULTS": "ПОЛОМКИ",
	"SLOW-MO": "ЗАМЕДЛЕНИЕ",
	"MOVE CAR HERE": "АВТО СЮДА",
	"SET SPAWN": "ТОЧКА СПАВНА",
	"SPAWN HERE": "СПАВН ЗДЕСЬ",
	"BACK / CLOSE": "НАЗАД / ЗАКРЫТЬ",
	"CENTER": "ЦЕНТР",

	# ConfiguratorUI
	"TRIMS": "КОМПЛЕКТ.",
	"CONFIGS": "ВЕРСИИ",
	"PAINT": "ПОКРАСКА",
	"STYLING": "СТАЙЛИНГ",
	"PARTS": "ДЕТАЛИ",
	"TUNING": "ТЮНИНГ",
	"INTERIOR": "САЛОН",
	"SUSPENSION": "ПОДВЕСКА",
	"NUMBER PLATES": "НОМЕРА",
	"SAVE TO GARAGE": "СОХРАНИТЬ В ГАРАЖ",
	"DIGITAL SPEEDOMETER": "ЦИФРОВОЙ СПИДОМЕТР",
	"Angle of view": "Угол обзора",
	"Camera tilt": "Наклон камеры",
	"Camera turn": "Поворот камеры",
	"Back": "Назад",
	"Up": "Вверх",
	"To the side": "Вбок",
	"Drag the camera with a finger or set it with the sliders.": "Тащите камеру пальцем или двигайте ползунками.",
	"FROM BEHIND": "СЗАДИ",
	"DRIVER": "НА ВОДИТЕЛЯ",
	"ROAD": "НА ДОРОГУ",
	"A camera of your own anywhere in the cabin. It joins the list of cameras and works in replays.": "Своя камера в любом месте салона. Появляется в списке камер, работает и в повторах.",
	"DASHCAM": "ВИДЕОРЕГИСТРАТОР",
	"Speed, gear and shift lights on the dash.": "Скорость, передача и лампы оборотов на панели.",
	"INSTALL": "УСТАНОВИТЬ",
	"REMOVE": "СНЯТЬ",
	"Drag the display along the dash or set it with the sliders. Drag elsewhere to look around.": "Тяни дисплей пальцем по панели или двигай ползунками. Веди мимо него, чтобы осмотреться.",
	"DISPLAY COLOUR": "ЦВЕТ ДИСПЛЕЯ",
	"Display size": "Размер",
	"Display height": "Высота",
	"Display tilt": "Наклон",
	"Display turn": "Поворот",
	"PUT BACK BY THE WHEEL": "ВЕРНУТЬ К РУЛЮ",
	"This vehicle has no driver's view to mount it in.": "В этой машине нет вида из салона, ставить некуда.",
	"Select trim / configuration for instant hot-swap:": "Выберите комплектацию для мгновенной замены:",
	"BROWSE ALL VEHICLES": "ОТКРЫТЬ ВЕСЬ ГАРАЖ",
	"QUICK PAINT PRESETS": "БЫСТРЫЕ ЦВЕТА",
	"PAINT FINISH": "ТИП ПОКРАСКИ",
	"CUSTOM COLOR": "СВОЙ ЦВЕТ",
	"RESET FACTORY PAINT": "СБРОСИТЬ ЗАВОДСКОЙ ЦВЕТ",
	"STRIP PANELS": "СНЯТЬ ПАНЕЛИ",
	"RESTORE ALL": "ВЕРНУТЬ ВСЁ",
	"RESET TUNING": "СБРОСИТЬ ТЮНИНГ",
	"INSTALLED": "УСТАНОВЛЕНО",
	"REMOVED": "СНЯТО",
	"This vehicle has no separate FlexBody panels.": "У этого транспорта нет отдельных съёмных панелей.",
	"GLOSS": "ГЛЯНЕЦ",
	"METALLIC": "МЕТАЛЛИК",
	"MATTE": "МАТОВЫЙ",
	"CHROME": "ХРОМ",
	"ENGINE POWER": "МОЩНОСТЬ МОТОРА",
	"TYRE GRIP": "СЦЕПЛЕНИЕ ШИН",
	"SUSPENSION STIFFNESS": "ЖЁСТКОСТЬ ПОДВЕСКИ",
	"RIDE HEIGHT": "КЛИРЕНС",
	"TYRE PRESSURE": "ДАВЛЕНИЕ В ШИНАХ",

	# HUD Toasts & Overlays
	"ENGINE SEIZED!": "ДВИГАТЕЛЬ ЗАКЛИНИЛ!",
	"VEHICLE MOVED TO CROSSHAIR": "МАШИНА ПЕРЕМЕЩЕНА К ПРИЦЕЛУ",
	"VEHICLE REPAIRED IN PLACE": "АВТО ОТРЕМОНТИРОВАНО",
	"VEHICLE SPAWNED AT CROSSHAIR": "АВТО СОЗДАНО У ПРИЦЕЛА",
	"VEHICLE UPRIGHTED (NO REPAIR)": "АВТО ПЕРЕВЁРНУТО НА КОЛЁСА",
	"TP CAR  •  MOVED HERE (NO REPAIR)": "АВТО ПЕРЕМЕЩЕНО СЮДА",
	"LIVE REPAIRING IN PLACE...": "РЕМОНТ НА МЕСТЕ...",
	"Enable LIVE REPAIR in Settings -> Gameplay": "Включите ЖИВОЙ РЕМОНТ в Настройках -> Игра",
	"Live Repair is OFF (enable in Settings -> Gameplay)": "Живой ремонт выключен (Настройки -> Игра)",
	"NODE GRABBER: ON (Drag car to pull)": "ЗАХВАТ УЗЛА: ВКЛ (тяните за кузов)",
	"NODE GRABBER: OFF": "ЗАХВАТ УЗЛА: ВЫКЛ",
	"REVERSE GEAR (R)": "ЗАДНИЙ ХОД (R)",
	"DRIVE GEAR (D)": "ДВИЖЕНИЕ ВПЕРЁД (D)",
	"B or Z (Auto)": "B или Z (Авто)",
	"Toggle reverse in automatic": "Переключить задний ход (Авто)",
	"Tow rope / cargo ties": "Трос / грузовые ремни",
	"Horn": "Сигнал",
	"Cruise control": "Круиз-контроль",
	"Live repair (hold)": "Живой ремонт (удерживать)",
	"NODE PINNED TO WORLD": "УЗЕЛ ЗАКРЕПЛЁН В МИРЕ",
	"CRUISE CONTROL: OFF": "КРУИЗ-КОНТРОЛЬ: ВЫКЛ",
	"COUPLERS ARMED / LOCKED": "СЦЕПКИ АКТИВНЫ / ЗАКРЫТЫ",
	"COUPLERS UNLOCKED": "СЦЕПКИ ОТКРЫТЫ",
	"TOW ROPE ATTACHED": "ТРОС ПРИЦЕПЛЕН",
	"TOW ROPE DETACHED": "ТРОС ОТЦЕПЛЕН",
	"NO NEARBY VEHICLE FOR TOW ROPE (<18m)": "НЕТ АВТО РЯДОМ ДЛЯ ТРОСА (<18м)",
	"PLACEMENT CANCELLED": "РАЗМЕЩЕНИЕ ОТМЕНЕНО",
	"ENTERED VEHICLE": "ВЫ СЕЛИ В АВТО",
	"FREE CAM  •  Radial Menu: Move / Spawn / Set Spawn": "СВОБ. КАМЕРА  •  Меню: Перенести / Спавн / Точка спавна",
	"LIFT / PLACE MODE  •  Drag screen to orbit camera": "РЕЖИМ ПОДЪЁМА  •  Тяните экран для вращения камеры",
	"WALK MODE  •  Tap doors/hood to open  •  F to enter car": "РЕЖИМ ХОДЬБЫ  •  Нажмите на дверь/капот  •  F — сесть",
	"VEHICLES  |  SELECT MODEL": "ТРАНСПОРТ  |  ВЫБОР МОДЕЛИ",
	"MODELS": "МОДЕЛИ",
	"KEYBOARD & MOUSE": "КЛАВИАТУРА И МЫШЬ",
	"Headlights": "Фары",
	"LOW: ON": "БЛИЖНИЙ: ВКЛ",
	"HIGH: ON": "ДАЛЬНИЙ: ВКЛ",
	"FOG: ON": "ПТФ: ВКЛ",
	"BEACON: ON": "МАЯЧКИ: ВКЛ",
	"SIREN": "СИРЕНА",
	"CABIN: AUTO": "САЛОН: АВТО",
	"CABIN: ON": "САЛОН: ВКЛ",
	"CABIN: OFF": "САЛОН: ВЫКЛ",
	"PARKING: ON": "ПАРКТРОНИК: ВКЛ",
	"PARKING: OFF": "ПАРКТРОНИК: ВЫКЛ",
	"BELTS: ON": "РЕМНИ: ПРИСТЁГНУТЫ",
	"BELTS: OFF": "РЕМНИ: ОТСТЁГНУТЫ",
	"BELTS: SOME": "РЕМНИ: НЕ У ВСЕХ",
	"SIREN: WAIL": "СИРЕНА: WAIL",
	"MODE: WAIL": "РЕЖИМ: WAIL",
	"SIREN: YELP": "СИРЕНА: YELP",
	"MODE: YELP": "РЕЖИМ: YELP",
	"SIREN: HI-LO": "СИРЕНА: HI-LO",
	"MODE: HI-LO": "РЕЖИМ: HI-LO",
	"HAZARD: ON": "АВАРИЙКА: ВКЛ",
	"WIPERS: OFF": "ДВОРНИКИ: ВЫКЛ",
	"WIPERS: PAUSES": "ДВОРНИКИ: ПАУЗЫ",
	"WIPERS: SLOW": "ДВОРНИКИ: МЕДЛ.",
	"WIPERS: FAST": "ДВОРНИКИ: БЫСТРО",
	"WASHER": "ОМЫВАТЕЛЬ",
	"BCN": "МАЯК",
	"HIGH": "ДАЛЬН.",
	"UPRIGHT": "НА КОЛЁСА",
	"TURN OFF": "ВЫКЛЮЧИТЬ",
	"LOCK": "СЦЕПИТЬ",
	"UNLOCK": "ОТЦЕПИТЬ",
	"LOCK / ARM ALL": "СЦЕПИТЬ ВСЁ",
	"UNLOCK ALL": "ОТЦЕПИТЬ ВСЁ",
	"ARM LOCK": "ЗАХВАТ",
	"DISARM": "СНЯТЬ",
	"CRANKING...": "СТАРТЕР...",
	"NO POWER": "НЕТ ПИТАНИЯ",
	"TRAILER  •  NO ENGINE": "ПРИЦЕП  •  БЕЗ МОТОРА",
	"ENGINE: CRANKING...": "ДВИГАТЕЛЬ: СТАРТЕР...",
	"ENGINE: NO POWER": "ДВИГАТЕЛЬ: НЕТ ПИТАНИЯ",
	"ENGINE: NONE (TOWED)": "ДВИГАТЕЛЬ: НЕТ (ПРИЦЕП)",
	"ENGINE: OFF": "ДВИГАТЕЛЬ: ВЫКЛ",
	"Glowing markers show hitches & lock pins in 3D": "Светящиеся маркеры показывают сцепки и точки троса в 3D",
	"No hitches / couplers on current vehicles": "Нет сцепок и фаркопов на текущем транспорте",
	"HEADLIGHT": "ФАРА",
	"CUT AIR INTAKE (STOP RUNAWAY)": "ПЕРЕКРЫТЬ ВПУСК (СТОП РАЗНОС)",
	"AIR INTAKE BLOCKED — RUNAWAY STOPPED": "ВПУСК ПЕРЕКРЫТ — РАЗНОС ОСТАНОВЛЕН",
	"NO POWER (BATTERY DEAD)": "НЕТ ПИТАНИЯ (АКБ РАЗРЯЖЕН)",
	"No interactive commands on this vehicle": "У этого транспорта нет интерактивных команд",
	"LAYOUT: STANDARD (B/X GEARS • LB CLUTCH)": "РАСКЛАДКА: СТАНДАРТ (B/X ПЕРЕДАЧИ • LB СЦЕПЛ.)",
	"LAYOUT: BUMPERS (LB/RB GEARS • X CLUTCH)": "РАСКЛАДКА: БАМПЕРЫ (LB/RB ПЕРЕДАЧИ • X СЦЕПЛ.)",
	"L-Stick: Steer   |   R-Stick: Camera Orbit / Look\nRT / LT: Analog Gas & Brake   |   A: Handbrake (P)\nB / X: Shift + / -   |   LB: Analog Clutch\nY: Switch Camera   |   Select / L3: Radial Menu\nD-Pad L/R/Up: Turn Signals & Hazards   |   D-Pad Down: Ignition\nStart: Pause   |   Touch screen anytime to restore touch HUD": "L-Стик: Руль   |   R-Стик: Камера\nRT / LT: Газ и Тормоз   |   A: Ручник (P)\nB / X: Передачи + / -   |   LB: Сцепление\nY: Смена камеры   |   Select / L3: Круговое меню\nD-Pad: Поворотники, Аварийка, Зажигание\nStart: Пауза   |   Коснитесь экрана для возврата сенсора",
	"GAUGE LAYOUT EDITOR": "НАСТРОЙКА ПРИБОРОВ",
	"Drag gauges to move  •  Adjust size below": "Перетащите приборы  •  Размер ниже",
	"GAUGE SIZE": "РАЗМЕР ПРИБОРОВ",
	"RESET DEFAULT": "СБРОСИТЬ",
	"SAVE & CLOSE": "СОХРАНИТЬ",
}

# Exact RU -> EN dictionary (ModHub, ModDownloadManager, ModHubClient, MultiplayerUI, MultiplayerClient, Main.gd RU toasts)
const RU_TO_EN := {
	# Main.gd Russian strings
	"1 АВТО В MP": "1 CAR IN MP",
	"ZIP ЗАПРЕЩЁН": "ZIP BLOCKED",
	"ZIP ЗАПРЕЩЁН В КОМНАТЕ": "ZIP BLOCKED IN ROOM",
	"В комнате запрещены локальные ZIP-моды — выбрана базовая машина": "Local ZIP mods are disabled in this room — using stock vehicle",
	"В мультиплеере используйте ЗАМЕНИТЬ для смены машины": "In multiplayer, use REPLACE to switch your vehicle",
	"СИРЕНА: %s": "SIREN: %s",
	"СТРОПЫ ЗАЦЕПЛЕНЫ (%d)": "SLINGS ATTACHED (%d)",
	"ГРУЗ ЗАКРЕПЛЁН: СТЯЖЕК %d": "CARGO SECURED: %d TIES",
	"СТРОПЫ ОТЦЕПЛЕНЫ": "SLINGS RELEASED",
	"СТЯЖКИ СНЯТЫ": "TIES RELEASED",
	"НЕТ ГРУЗА В ЗОНЕ СТРОП": "NO TARGET WITHIN SLING REACH",
	"НА ПЛАТФОРМЕ НЕТ ГРУЗА ДЛЯ СТЯЖЕК": "NO CARGO ON THE BED TO TIE DOWN",
	"Крановые стропы (O)": "Crane slings (O)",
	"Стяжки груза прицепа": "Trailer cargo ties",
	"Стяжки груза (O)": "Cargo ties (O)",
	"ОТПУСТИТЬ": "RELEASE",
	"ЗАЦЕПИТЬ": "ATTACH",
	"ЗАКРЕПИТЬ": "SECURE",
	"В папках Download/RixofMods и user://mods_inbox не найдено .zip файлов.": "No .zip files found in Download/RixofMods or user://mods_inbox.",
	"Импортировано %d / %d архив(ов) — транспорт доступен в гараже!": "Imported %d / %d archive(s) — vehicles ready in Garage!",
	"Карта изменена (%s): %s": "Map changed (%s): %s",
	"Комната: %s [%s]": "Room: %s [%s]",
	"Локальные ZIP-моды запрещены в этой комнате": "Local ZIP mods are disabled in this room",
	"Локальный ZIP  |  Недоступно в комнате": "Local ZIP  |  Disabled in room",
	"Некорректный архив модификации": "Invalid mod archive",
	"ОШИБКА: ": "ERROR: ",
	"Установлено '%s' (%d конф.) — доступно в гараже без перезапуска!": "Installed '%s' (%d cfg) — ready in Garage!",
	"Пакет ресурсов '%s' установлен. Карты, которым он нужен, импортируйте после него.": "Asset pack '%s' installed. Import maps that need it after this pack.",
	"Карта '%s' установлена, но не найдены пакеты ресурсов: %s. Установите их и импортируйте карту заново.": "Map '%s' installed, but asset packs are missing: %s. Install them and import the map again.",

	# ModHubUI
	"  •  Обновлено: ": "  •  Updated: ",
	"%.0f Н·м": "%.0f N·m",
	"%.1f КБ": "%.1f KB",
	"%.1f МБ": "%.1f MB",
	"%d Б": "%d B",
	"%d кг": "%d kg",
	"%d конф.": "%d cfg",
	"*.zip ; Архив модификации Rixof / RoR": "*.zip ; Rixof / RoR Mod Archive",
	"\nЛицензионные уведомления:\n": "\nLicense notices:\n",
	"~%d км/ч": "~%d km/h",
	"В очереди": "Queued",
	"ВЫБРАТЬ .ZIP ФАЙЛ": "CHOOSE .ZIP FILE",
	"Все категории": "All categories",
	"Официальные": "Official",
	"ОФИЦИАЛЬНЫЙ": "OFFICIAL",
	"ОФИЦИАЛЬНЫЙ КОНТЕНТ RIXOF": "OFFICIAL RIXOF CONTENT",
	"Официальный дополнительный контент от команды Rixof": "Official additional content by the Rixof team",
	"Официальных модификаций в этой категории пока нет.": "No official content in this category yet.",
	"Все установленные модификации актуальны!": "All installed mods are up to date!",
	"Выберите архив модификации (.zip)": "Select mod archive (.zip)",
	"Выберите .zip архив с транспортом или картой Rigs of Rods. Установка выполняется в фоне — можно сразу вернуться в игру.": "Select a Rigs of Rods vehicle or map .zip archive. Installation runs in the background so you can keep playing.",
	"ИМПОРТ ИЗ .ZIP АРХИВА": "IMPORT FROM .ZIP ARCHIVE",
	"Подготовка архива...": "Preparing archive...",
	"Обработка архива...": "Processing archive...",
	"Установка «%s» запущена в фоне...": "Installing '%s' in the background...",
	"Установка «%s»... %d%%": "Installing '%s'... %d%%",
	"Карта «%s» установлена!": "Map '%s' installed!",
	"Мод «%s» установлен!": "Mod '%s' installed!",
	"Галерея (%d фото) — нажмите для просмотра": "Gallery (%d photos) — tap to view",
	"ДОСТУПНЫЕ КОНФИГУРАЦИИ (%d)": "AVAILABLE CONFIGURATIONS (%d)",
	"Двигатель": "Engine",
	"Дополнительных изображений нет": "No additional screenshots",
	"Дополнительных команд (commands/rotators): %d": "Interactive commands/rotators: %d",
	"Доступна новая версия модификации.": "A newer version of this mod is available.",
	"Доступно": "Available",
	"Доступно обновление": "Update available",
	"ЗАГРУЗИТЬ ЕЩЁ": "LOAD MORE",
	"ЗАГРУЗКИ": "DOWNLOADS",
	"ЗАГРУЗКИ (%d)": "DOWNLOADS (%d)",
	"Загрузка изображений (%d / %d)...": "Loading screenshots (%d / %d)...",
	"Загрузка изображений (0 / %d)...": "Loading screenshots (0 / %d)...",
	"Загрузка каталога модификаций...": "Loading mod catalog...",
	"Загрузка подробностей и галереи...": "Loading details and gallery...",
	"Загрузка фото...": "Loading photo...",
	"ИМПОРТ ZIP": "IMPORT ZIP",
	"Издатель каталога: %s": "Catalog publisher: %s",
	"КАТАЛОГ": "CATALOG",
	"Колёса / оси": "Wheels / axles",
	"Крутящий момент": "Torque",
	"Лицензия: %s": "License: %s",
	"Масса": "Mass",
	"Модификация": "Mod",
	"НАЗАД": "BACK",
	"НАЙТИ": "SEARCH",
	"Нет модификаций из Mod Hub для проверки обновлений.": "No Mod Hub mods installed to check for updates.",
	"ОБНОВИТЬ": "REFRESH",
	"ОБНОВЛЕНИЕ v%s -> v%s": "UPDATE v%s -> v%s",
	"ОБНОВЛЕНИЯ": "UPDATES",
	"ОБНОВЛЕНИЯ (%d)": "UPDATES (%d)",
	"ОТМЕНА": "CANCEL",
	"Онлайн-каталог недоступен без интернета.\nПерейдите в «Установленные» или «Импорт ZIP».": "Online catalog unavailable offline.\nSwitch to Installed or Import ZIP.",
	"Опубликовано: %s%s": "Published: %s%s",
	"Оригинальный автор: %s": "Original author: %s",
	"Офлайн-режим: ": "Offline mode: ",
	"Офлайн-режим: %s Установленные моды и ручной импорт ZIP доступны во вкладках выше.": "Offline mode: %s Installed mods and manual ZIP import remain available above.",
	"Офлайн-режим: невозможно проверить обновления без соединения с сервером.": "Offline mode: cannot check for updates without a server connection.",
	"Ошибка": "Error",
	"ПОВТОРИТЬ": "RETRY",
	"ПОДРОБНЕЕ": "DETAILS",
	"ПРОВЕРИТЬ СОЕДИНЕНИЕ": "CHECK CONNECTION",
	"Передачи": "Gears",
	"По вашему запросу модификаций пока не найдено.": "No mods found matching your search.",
	"По названию": "By name",
	"По популярности": "By popularity",
	"По размеру (больше)": "By size (largest)",
	"По размеру (меньше)": "By size (smallest)",
	"Поиск по названию и описанию...": "Search by name or description...",
	"Пользовательские модификации ещё не установлены.\nУстановите транспорт из «Каталога» или через «Импорт ZIP».": "No user mods installed yet.\nInstall vehicles from Catalog or Import ZIP.",
	"Привод": "Drivetrain",
	"Проверка SHA-256...": "Verifying SHA-256...",
	"Проверка обновлений недоступна в офлайн-режиме.": "Update checks are unavailable offline.",
	"Проверка обновлений...": "Checking for updates...",
	"РЕЖИМ РАЗРАБОТЧИКА: ВКЛ": "DEVELOPER MODE: ON",
	"РЕЖИМ РАЗРАБОТЧИКА: ВЫКЛ": "DEVELOPER MODE: OFF",
	"Расч. скорость": "Est. top speed",
	"Режим разработчика": "Developer Mode",
	"Включает панель нагрузки и профилировщик во время игры.": "Shows the in-game performance profiler and telemetry overlay.",
	"Скачивание %d%%": "Downloading %d%%",
	"Скачиваний: %d": "Downloads: %d",
	"Сначала новые": "Newest first",
	"Технические параметры движка и лицензия": "Technical details & license",
	"Транспортная модификация Rigs of Rods": "Rigs of Rods Vehicle Mod",
	"УДАЛЕНИЕ МОДИФИКАЦИИ": "DELETE MOD",
	"УДАЛИТЬ": "DELETE",
	"УСТАНОВИТЬ": "INSTALL",
	"УСТАНОВЛЕННЫЕ": "INSTALLED",
	"УСТАНОВЛЕНО": "INSTALLED",
	"Удалить «%s» с устройства?\nВсе файлы модификации будут безвозвратно удалены.": "Delete '%s' from device?\nAll mod files will be permanently removed.",
	"Установка...": "Installing...",
	"Установлено": "Installed",
	"Физических балок (beams): %d": "Physics beams: %d",
	"Физических узлов (nodes): %d": "Physics nodes: %d",
	"ХАРАКТЕРИСТИКИ": "SPECIFICATIONS",
	"нет связи с сервером.": "server unreachable.",
	"▸ Технические параметры движка и лицензия": "▸ Technical details & license",

	# ModDownloadManager
	"%.1f / %.1f МБ": "%.1f / %.1f MB",
	"%.2f МБ/с": "%.2f MB/s",
	"Активных загрузок нет.": "No active downloads.",
	"ЗАГРУЗКИ  (%d активн. / %d всего)": "DOWNLOADS  (%d active / %d total)",
	"ЗАКРЫТЬ": "CLOSE",
	"Загрузка отменена": "Download cancelled",
	"Загрузка прервалась (%d / %d байт). Нажмите «Повторить» для докачки.": "Download interrupted (%d / %d bytes). Tap Retry to resume.",
	"Контрольная сумма SHA-256 не совпала. Повторите загрузку.": "SHA-256 checksum mismatch. Please retry download.",
	"Не удалось подключиться к серверу загрузки.": "Failed to connect to download server.",
	"Недостаточно прав или места для записи файла.": "Insufficient storage space or write permissions.",
	"ОЧИСТИТЬ": "CLEAR",
	"Отмена": "Cancel",
	"Отменено": "Cancelled",
	"Ошибка отправки запроса скачивания.": "Failed to start download request.",
	"Ошибка установки модификации": "Mod installation failed",
	"Повторить": "Retry",
	"Проверка": "Verifying",
	"Сервер вернул ошибку загрузки (%d).": "Server returned download error (%d).",
	"Сервер не вернул ответ.": "No response from server.",
	"Скачивание": "Downloading",
	"Соединение прервано во время скачивания.": "Connection lost during download.",
	"Соединение с сервером не установлено.": "Not connected to server.",
	"Таймаут подключения к серверу.": "Server connection timed out.",
	"Установка": "Installing",
	"осталось ~%d сек": "~%d sec left",

	# ModHubClient
	"Запрошенная модификация не найдена на сервере.": "Requested mod was not found on the server.",
	"Не удалось выполнить сетевой запрос.": "Network request failed.",
	"Некорректный ответ сервера каталога.": "Invalid response from catalog server.",
	"Нет подключения к серверу Mod Hub. Проверьте интернет или повторите позже.": "Cannot reach Mod Hub server. Check your internet connection.",
	"Ошибка запроса к каталогу (%d).": "Catalog request error (%d).",
	"Ошибка защищённого соединения (TLS) с сервером.": "Secure TLS connection error.",
	"Превышено время ожидания ответа сервера.": "Server response timed out.",
	"Сервер Mod Hub временно недоступен.": "Mod Hub server is temporarily unavailable.",
	"Сетевая ошибка при обращении к Mod Hub.": "Network error contacting Mod Hub.",
	"Слишком много запросов. Подождите немного.": "Too many requests. Please wait a moment.",

	# MultiplayerUI & MultiplayerClient
	"   • ПАРОЛЬ": "   • PASSWORD",
	"  • ХОСТ": "  • HOST",
	"%d ИГР.": "%d PLR",
	"%d/10 (мин. 3)": "%d/10 (min. 3)",
	"%s  (Вы)%s": "%s  (You)%s",
	"3–10 букв/цифр": "3–10 letters/digits",
	"3–10 символов": "3–10 chars",
	"ZIP-моды: ДА": "ZIP mods: ON",
	"Активных публичных комнат пока нет.\nНажмите «СОЗДАТЬ КОМНАТУ», чтобы начать сессию до 5 игроков!": "No active public rooms yet.\nTap CREATE ROOM to start a session for up to 5 players!",
	"ВАШ НИКНЕЙМ В МУЛЬТИПЛЕЕРЕ": "YOUR MULTIPLAYER NICKNAME",
	"ВКЛ": "ON",
	"ВОЙТИ": "JOIN",
	"ВОЙТИ ПО КОДУ": "JOIN BY CODE",
	"ВЫБОР КАРТЫ": "SELECT MAP",
	"ВЫЙТИ": "LEAVE",
	"ВЫКЛ": "OFF",
	"Введите пароль": "Enter password",
	"Вы покинули комнату.": "You left the room.",
	"ИГРОКИ": "PLAYERS",
	"КИК": "KICK",
	"КОД": "CODE",
	"КОМНАТЫ": "ROOMS",
	"Карта: %s   •   Хост: %s   •   %s": "Map: %s   •   Host: %s   •   %s",
	"Код (RX-XXXX)": "Code (RX-XXXX)",
	"Код скопирован: %s": "Code copied: %s",
	"ЛОКАЛЬНЫЕ ZIP-МОДЫ": "LOCAL ZIP MODS",
	"МАКС. ИГРОКОВ": "MAX PLAYERS",
	"МУЛЬТИПЛЕЕР": "MULTIPLAYER",
	"Моды из Rixof Mod Hub синхронизируются автоматически в фоне. При выходе хоста права автоматически передаются следующему игроку.": "Rixof Mod Hub mods sync automatically in the background. If the host leaves, host rights transfer automatically.",
	"НАЗВАНИЕ КОМНАТЫ": "ROOM NAME",
	"НИК:": "NICK:",
	"Название комнаты (например: Rixof Drift)": "Room name (e.g. Rixof Drift)",
	"Например: Racer77": "e.g. Racer77",
	"Необязательно — оставьте пустым для открытой комнаты": "Optional — leave blank for an open room",
	"Нет подключения к серверу. Нажмите «ОБНОВИТЬ».": "Not connected to server. Tap REFRESH.",
	"ОНЛАЙН • %d игр. • %d комн.": "ONLINE • %d plr • %d rooms",
	"ОТПР.": "SEND",
	"ОФЛАЙН": "OFFLINE",
	"От 3 до 10 символов. Только буквы и цифры — без пробелов и спецсимволов.": "3 to 10 characters. Letters and digits only — no spaces or symbols.",
	"ПАРОЛЬ КОМНАТЫ": "ROOM PASSWORD",
	"ПАРОЛЬ: %s": "PASSWORD: %s",
	"ПЕРЕПОДКЛ...": "RECONNECT...",
	"ПОЛНАЯ": "FULL",
	"ПРИВАТНАЯ КОМНАТА": "PRIVATE ROOM",
	"ПРОВЕРКА...": "CHECKING...",
	"ПРОДОЛЖИТЬ": "CONTINUE",
	"СМЕНА КАРТЫ (ХОСТ)": "CHANGE MAP (HOST)",
	"СОЗДАТЬ И ВОЙТИ": "CREATE & JOIN",
	"СОЗДАТЬ КОМНАТУ": "CREATE ROOM",
	"Скрыта из списка, вход только по коду": "Hidden from list, join by code only",
	"Сообщение...": "Message...",
	"Спецсимволы и пробелы запрещены — только буквы и цифры.": "Special characters and spaces are not allowed — letters and digits only.",
	"Только Mod Hub": "Mod Hub only",
	"У других игроков прокси или свой архив": "Other players see proxy or own ZIP",
	"УЧАСТНИКИ КОМНАТЫ": "ROOM PLAYERS",
	"ХОСТ": "HOST",
	"ЧАТ": "CHAT",
	"ЧАТ (%d)": "CHAT (%d)",
	" [Вы хост]": " [Host]",
	"%s вошёл в комнату": "%s joined the room",
	"%s покинул комнату.": "%s left the room.",
	"%s присоединился к комнате.": "%s joined the room.",
	"%s прицепил трос": "%s attached a tow rope",
	"%s сменил карту на «%s».": "%s changed map to '%s'.",
	"Введите код комнаты.": "Enter a room code.",
	"Вы были исключены из комнаты хостом.": "You were kicked from the room by the host.",
	"Вы вошли в комнату «%s» (%s)%s.": "Joined room '%s' (%s)%s.",
	"Вы стали новым хостом комнаты!": "You are now the room host!",
	"Высокий пинг": "High ping",
	"Загрузка мода игрока: %s": "Downloading peer mod: %s",
	"Загрузка...": "Loading...",
	"Игрок": "Player",
	"Мод %d%%": "Mod %d%%",
	"Мод синхронизирован: %s": "Mod synced: %s",
	"Не удалось подключиться.": "Connection failed.",
	"Некорректный ответ сервера.": "Invalid server response.",
	"Нет подключения к интернету или сервер недоступен.": "No internet connection or server unavailable.",
	"Нет подключения к серверу мультиплеера.": "No connection to multiplayer server.",
	"Нет подключения к серверу.": "No connection to server.",
	"Никнейм должен быть не длиннее %d символов.": "Nickname must be at most %d characters.",
	"Никнейм должен быть не короче %d символов (от %d до %d).": "Nickname must be at least %d characters (%d–%d).",
	"Никнейм может содержать только буквы и цифры (без пробелов и спецсимволов).": "Nickname can contain only letters and digits.",
	"Новый хост комнаты: %s.": "New room host: %s.",
	"Ошибка сервера (%d).": "Server error (%d).",
	"Ошибка сервера.": "Server error.",
	"Переподключение (%d/3)...": "Reconnecting (%d/3)...",
	"Подключение к комнате восстановлено.": "Reconnected to room.",
	"Потеря связи с сервером (таймаут).": "Lost server connection (timeout).",
	"Превышено время ожидания сервера (слабая сеть).": "Server timed out (weak network).",
	"Связь потеряна": "Connection lost",
	"Связь с сервером прервалась.": "Server connection dropped.",
	"Сервер не отвечает. Проверьте интернет-соединение.": "Server not responding. Check your internet connection.",
	"Слабая сеть...": "Weak network...",
	"Соединение с комнатой потеряно (проверьте интернет).": "Disconnected from room (check internet).",
	"Таймаут подключения.": "Connection timed out.",
	"Хост": "Host",

	# ModHub Server API Categories
	"Легковые автомобили": "Passenger Cars",
	"Спортивные автомобили": "Sports Cars",
	"Внедорожники": "SUVs & Off-Road",
	"Грузовики": "Trucks",
	"Автобусы": "Buses",
	"Спецтехника": "Heavy Machinery",
	"Прицепы": "Trailers",
	"Прочий транспорт": "Other Vehicles",
	"ЛЕГКОВЫЕ АВТОМОБИЛИ": "PASSENGER CARS",
	"СПОРТИВНЫЕ АВТОМОБИЛИ": "SPORTS CARS",
	"ВНЕДОРОЖНИКИ": "SUVS & OFF-ROAD",
	"ГРУЗОВИКИ": "TRUCKS",
	"АВТОБУСЫ": "BUSES",
	"СПЕЦТЕХНИКА": "HEAVY MACHINERY",
	"ПРИЦЕПЫ": "TRAILERS",
	"ПРОЧИЙ ТРАНСПОРТ": "OTHER VEHICLES",

	# ModHub Mirror / Download Server Selector
	"Настройки Mod Hub": "Mod Hub Settings",
	"СЕРВЕР ЗАГРУЗКИ (РЕГИОН)": "DOWNLOAD SERVER (REGION)",
	"АВТО (ПО РЕГИОНУ)": "AUTO (BY REGION)",
	"YANDEX CLOUD (СНГ / KZ)": "YANDEX CLOUD (CIS / KZ)",
	"ОСНОВНОЙ (ЕВРОПА)": "PRIMARY (EUROPE)",
	"Основной (Европа)": "Primary (Europe)",
	"Европа": "Europe",
	"При обрыве связи клиент автоматически докачивает файл с резервного зеркала (Yandex Cloud KZ / Европа).": "If a download drops, the client automatically resumes from the backup mirror (Yandex Cloud KZ / Europe).",
	"Доступно зеркало Yandex Cloud KZ. При обрыве связи скачивание автоматически продолжится с резервного сервера.": "Yandex Cloud KZ mirror is active. Interrupted downloads automatically resume from the backup server.",
	"При обрыве связи клиент автоматически докачивает файл и переключается на резервное зеркало, как только оно активно на сервере.": "Interrupted downloads automatically resume and fail over to the backup mirror whenever it is active on the server.",
	"Некорректный URL загрузки.": "Invalid download URL.",
	"Сервер вернул некорректное перенаправление.": "Server returned an invalid redirect.",
	"Загрузка зависла (таймаут потока данных).": "Download stalled (data stream timeout).",
	"Не удалось скачать модификацию.": "Failed to download modification.",
}

const KEY_PREFIX_EN_TO_RU := {
	"LANGUAGE": "ЯЗЫК",
	"GEARBOX": "КОРОБКА",
	"AUTO-START ENGINE": "АВТОЗАПУСК МОТОРА",
	"ANALOG GAS & BRAKE": "АНАЛОГОВЫЕ ПЕДАЛИ",
	"CAMERA": "КАМЕРА",
	"CAMERA AUTO-RETURN": "АВТО-ВОЗВРАТ КАМЕРЫ",
	"REVERSE LOOK CAMERA": "ОБЗОР ПРИ ЗАДНЕМ ХОДЕ",
	"NODE GRABBER MESH": "СЕТКА ЗАХВАТА УЗЛОВ",
	"LIVE REPAIR": "ЖИВОЙ РЕМОНТ",
	"STEERING": "РУЛЕНИЕ",
	"VEHICLE FIRE & EXPLOSIONS": "ПОЖАР И ВЗРЫВЫ АВТО",
	"COCKPIT HUD GAUGES": "ПРИБОРЫ В САЛОНЕ",
	"PHOTO WATERMARK": "ВОДЯНОЙ ЗНАК ФОТО",
	"WATERMARK": "ВОДЯНОЙ ЗНАК",
	"TRACKS & FLUIDS LIFETIME": "ВРЕМЯ СЛЕДОВ И ЛУЖ",
	"TIME OF DAY": "ВРЕМЯ СУТОК",
	"CLOCK": "ЧАСЫ",
	"TIME FLOW": "ХОД ВРЕМЕНИ",
	"REFLECTIONS": "ОТРАЖЕНИЯ",
	"MIRRORS": "ЗЕРКАЛА",
	"FPS LIMIT": "ЛИМИТ FPS",
	"QUALITY PRESET": "ПРЕСЕТ ГРАФИКИ",
	"DYNAMIC RESOLUTION": "ДИНАМИЧЕСКОЕ РАЗРЕШЕНИЕ",
	"RENDER SCALE": "МАСШТАБ РЕНДЕРА",
	"SHADOWS": "ТЕНИ",
	"VIEW DISTANCE": "ДАЛЬНОСТЬ ПРОРИСОВКИ",
	"SKELETON": "КАРКАС БАЛОК",
	"TIRE SMOKE": "ДЫМ ИЗ-ПОД ШИН",
	"SKIDMARKS": "СЛЕДЫ ОТ ШИН",
	"ON-SCREEN TOUCH BUTTONS (PC)": "ЭКРАННЫЕ КНОПКИ (ПК)",
	"CONNECTED": "ПОДКЛЮЧЁН",
	"LAYOUT": "РАСКЛАДКА",
	"AUTO-HIDE TOUCH HUD": "СКРЫВАТЬ СЕНСОР",
	"VIBRATION / RUMBLE": "ВИБРАЦИЯ",
	"POWER": "ПИТАНИЕ",
	"ENGINE": "ДВИГАТЕЛЬ",
	"ACTIVE VEHICLES": "АКТИВНЫХ АВТО",
	"SKY": "НЕБО",
	"DRIVE": "ПРИВОД",
	"RANGE": "РЯД",
	"WHEEL DIFF": "ДИФФ. КОЛЁС",
	"CENTER DIFF": "МЕЖОСЕВОЙ",
	"PHOTO SAVED TO GALLERY": "ФОТО В ГАЛЕРЕЕ",
	"CRUISE CONTROL": "КРУИЗ-КОНТРОЛЬ",
	"TYRE PRESSURE": "ДАВЛЕНИЕ ШИН",
	"EXTERIOR FOV": "ВНЕШНИЙ FOV",
	"COCKPIT (FPV) FOV": "FOV В САЛОНЕ (FPV)",
	"FPS COUNTER": "СЧЁТЧИК FPS",
	"VEHICLE NAME HUD": "НАЗВАНИЕ АВТО В HUD",
	"DAMAGE COUNTER": "СЧЁТЧИК ПОВРЕЖДЕНИЙ",
	"SHADOW DISTANCE": "ДАЛЬНОСТЬ ТЕНЕЙ",
	"ANTI-ALIASING": "СГЛАЖИВАНИЕ",
	"DYNAMIC HEADLIGHTS": "ДИНАМИЧЕСКИЕ ФАРЫ",
	"BLOOM / GLOW": "СВЕЧЕНИЕ (BLOOM)",
	"UNIVERSAL SCRATCHES": "УНИВЕРСАЛЬНЫЕ ЦАРАПИНЫ",
	"EXPOSURE / BRIGHTNESS": "ЯРКОСТЬ / ЭКСПОЗИЦИЯ",
	"3D CABIN & DISTANCE ACOUSTICS": "3D АКУСТИКА (САЛОН / ДИСТАНЦИЯ)",
	"FUEL": "ТОПЛИВО",
}

const VAL_EN_TO_RU := {
	"ON": "ВКЛ",
	"OFF": "ВЫКЛ",
	"AUTO": "АВТО",
	"NEAR (40m)": "БЛИЗКО (40м)",
	"MEDIUM (75m)": "СРЕДНЕ (75м)",
	"FAR (130m)": "ДАЛЕКО (130м)",
	"OFF (AUTO-HIDDEN)": "ВЫКЛ (АВТО)",
	"AUTOMATIC": "АВТОМАТ",
	"SEMI-AUTO": "ПОЛУАВТОМАТ",
	"MANUAL + CLUTCH": "МЕХАНИКА + СЦЕПЛ.",
	"STATIC": "СТАТИЧНАЯ",
	"DYNAMIC": "ДИНАМИЧНАЯ",
	"BUTTONS": "КНОПКИ",
	"WHEEL": "РУЛЬ",
	"TILT": "НАКЛОН",
	"DAY": "ДЕНЬ",
	"SUNSET": "ЗАКАТ",
	"NIGHT": "НОЧЬ",
	"VERY LOW": "ОЧЕНЬ НИЗК.",
	"LOW": "НИЗКИЕ",
	"MEDIUM": "СРЕДНИЕ",
	"HIGH": "ВЫСОКИЕ",
	"ULTRA": "УЛЬТРА",
	"CUSTOM": "СВОИ",
	"VERY NEAR": "ОЧЕНЬ БЛИЗКО",
	"NEAR": "БЛИЗКО",
	"FAR": "ДАЛЕКО",
	"Hidden": "Скрыт",
	"Deformed": "Деформ.",
	"Stress": "Нагрузка",
	"Full": "Полный",
	"STANDARD": "СТАНДАРТ",
	"BUMPERS": "БАМПЕРЫ",
	"RUNNING": "РАБОТАЕТ",
	"STOPPED": "ЗАГЛУШЕН",
	"CRANKING": "СТАРТЕР",
	"INF": "БЕСК.",
	"3m": "3м",
	"60s": "60с",
	"30s": "30с",
	"ENGLISH": "АНГЛИЙСКИЙ",
	"RUSSIAN": "РУССКИЙ",
	"None": "Нет",
	"Controller": "Геймпад",
	"No Controller": "Нет геймпада",
}

static func tr_text(raw: String) -> String:
	if raw.is_empty():
		return raw
	_ensure_reverse_maps()
	if lang == "ru":
		if EN_TO_RU.has(raw):
			return EN_TO_RU[raw]
		if _rev_en_to_ru.has(raw):
			return _rev_en_to_ru[raw]
		if raw.begins_with("TIME SCALE  |  "):
			return "ВРЕМЯ  |  " + raw.substr(15)
		if raw.begins_with("CAR ") and raw.find("/") != -1:
			return "АВТО " + raw.substr(4)
		if raw.begins_with("ACTIVE CAR "):
			return "АКТИВНОЕ АВТО " + raw.substr(11)
		if raw.begins_with("CAM "):
			return "КАМ " + raw.substr(4)
		if raw.begins_with("SPEED "):
			return "СКОР. " + raw.substr(6)
		if raw.begins_with("TYRES "):
			return "ШИНЫ " + raw.substr(6)
		if raw.begins_with("AUTO ("):
			return "АВТО (" + raw.substr(6)
		if raw.begins_with("SWITCH ("):
			return "СМЕНА (" + raw.substr(8)
		if raw.begins_with("SPAWN POINT SAVED  •  CAR "):
			return "ТОЧКА СПАВНА СОХРАНЕНА  •  АВТО " + raw.substr(26)
		if raw.begins_with("CARGO TIES LOCKED ("):
			return "РЕМНИ ЗАКРЕПЛЕНЫ (" + raw.substr(19)
		if raw.begins_with("LOCKGROUPS LOCKED ("):
			return "ЗАМКИ ЗАКРЫТЫ (" + raw.substr(19)
		if raw.begins_with("IN RANGE ("):
			return "В ЗОНЕ (" + raw.substr(10)
		if raw.begins_with("LOCKED  ->  "):
			return "СЦЕПЛЕНО  ->  " + raw.substr(12)
		if raw.ends_with(" TOGGLED"):
			return raw.substr(0, raw.length() - 8) + " ПЕРЕКЛ."
		if raw.find("  |  ") != -1 and raw.ends_with(" CONFIGS"):
			return raw.replace(" CONFIGS", " КОНФ.")
		var colon := raw.find(": ")
		if colon > 0:
			var k := raw.substr(0, colon)
			var v := raw.substr(colon + 2)
			if KEY_PREFIX_EN_TO_RU.has(k):
				var rk: String = KEY_PREFIX_EN_TO_RU[k]
				var rv: String = VAL_EN_TO_RU.get(v, v)
				var sp := v.find(" ")
				if rv == v and sp > 0 and VAL_EN_TO_RU.has(v.substr(0, sp)):
					rv = str(VAL_EN_TO_RU[v.substr(0, sp)]) + v.substr(sp) # e.g. "DAY 13:00"
				return rk + ": " + rv
		return raw
	else:
		if RU_TO_EN.has(raw):
			return RU_TO_EN[raw]
		if _rev_ru_to_en.has(raw):
			return _rev_ru_to_en[raw]
		if raw.begins_with("ОШИБКА: "):
			return "ERROR: " + raw.substr(8)
		if raw.find("Масса ") != -1 or raw.find(" конф.") != -1 or raw.find("Груз / Объект") != -1:
			return raw.replace("Масса ", "Mass ").replace(" кг", " kg").replace("Груз / Объект", "Cargo / Prop").replace("Дизель", "Diesel").replace("Бензин", "Petrol").replace("Электро", "Electric").replace(" конф.", " cfg")
		return raw

static func apply_tree(node: Node) -> void:
	if node == null:
		return
	if node is OptionButton:
		var ob := node as OptionButton
		for i in range(ob.item_count):
			var key := "_loc_opt_%d" % i
			var akey := "_loc_opta_%d" % i
			var cur := ob.get_item_text(i)
			var src := cur
			if ob.has_meta(key) and ob.has_meta(akey) and cur == str(ob.get_meta(akey)):
				src = str(ob.get_meta(key))
			elif not cur.is_empty():
				ob.set_meta(key, cur)
			if not src.is_empty():
				var tr := tr_text(src)
				if tr != cur:
					ob.set_item_text(i, tr)
				ob.set_meta(akey, tr)
	elif node is Button:
		var b := node as Button
		if b.has_meta("_loc_en") and b.has_meta("_loc_ru"):
			b.text = str(b.get_meta("_loc_ru")) if is_ru() else str(b.get_meta("_loc_en"))
		else:
			var cur := b.text
			var src := cur
			if b.has_meta("_loc_src") and b.has_meta("_loc_applied") and cur == str(b.get_meta("_loc_applied")):
				src = str(b.get_meta("_loc_src"))
			elif not cur.is_empty():
				b.set_meta("_loc_src", cur)
			if not src.is_empty():
				var tr := tr_text(src)
				if tr != cur:
					b.text = tr
				b.set_meta("_loc_applied", tr)
	elif node is Label:
		var l := node as Label
		if l.has_meta("_loc_en") and l.has_meta("_loc_ru"):
			l.text = str(l.get_meta("_loc_ru")) if is_ru() else str(l.get_meta("_loc_en"))
		else:
			var cur := l.text
			var src := cur
			if l.has_meta("_loc_src") and l.has_meta("_loc_applied") and cur == str(l.get_meta("_loc_applied")):
				src = str(l.get_meta("_loc_src"))
			elif not cur.is_empty():
				l.set_meta("_loc_src", cur)
			if not src.is_empty():
				var tr := tr_text(src)
				if tr != cur:
					l.text = tr
				l.set_meta("_loc_applied", tr)
	elif node is LineEdit:
		var le := node as LineEdit
		var cur := le.placeholder_text
		var src := cur
		if le.has_meta("_loc_ph") and le.has_meta("_loc_pha") and cur == str(le.get_meta("_loc_pha")):
			src = str(le.get_meta("_loc_ph"))
		elif not cur.is_empty():
			le.set_meta("_loc_ph", cur)
		if not src.is_empty():
			var tr := tr_text(src)
			if tr != cur:
				le.placeholder_text = tr
			le.set_meta("_loc_pha", tr)

	for child in node.get_children():
		apply_tree(child)
