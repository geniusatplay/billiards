extends Node
## Global game state: settings, save data, stats, haptics.
## Autoloaded as `Game`.

signal settings_changed(key: String)
signal table_changed
signal progress_changed          # XP, level, owned items or unopened packages changed

## The game's name (Randy, 22 Nov: "lets do Emerald Online 8 Ball Pool AR and the icon can be Emerald 8 Ball Pool"; it was
## "Emerald Break: AR Pool Game"). Save files, the server's /eb/ address and the app id keep the old name: they are
## never shown, and changing them would lose players' progress.
const TITLE := "Emerald Online 8 Ball Pool AR"
const APP_NAME := "Emerald 8 Ball Pool"             # the name under the icon (project.godot config/name)
const TITLE_LINES := ["EMERALD ONLINE", "8 BALL POOL AR"]   # the title on two lines: the menu and the loading screen
const STUDIO := "Emerald Vortex Games"
const VERSION := "1.1.15"
const ALT_TITLES := ["Pocket Horizon", "Felt Realm", "Gemshot Billiards", "Cue Vortex"]
const SAVE_PATH := "user://emerald_break_save.json"

## Display name of a control scheme in the current language.
static func scheme_name(id: String) -> String:
	return L.t(SCHEME_NAMES.get(id, id))


## (30 Nov 2026: Phone Cue - the phone as the cue, aimed by pointing it - is gone: "phone cue should not be possible")
const SCHEMES := ["pro_dial", "orbit_ring", "trackpad", "crank", "ghost_target", "thumbstick", "slingshot"]
const SCHEME_NAMES := {"slingshot": "Slingshot", "phone_cue": "Phone Cue", "pro_dial": "Pro Dial",
	"orbit_ring": "Orbit Ring", "trackpad": "Trackpad", "crank": "Crank", "ghost_target": "Ghost Target",
	"thumbstick": "Thumbstick"}
const AI_NAMES := ["Easy", "Medium", "Hard"]

## Physics defaults (debug menu can change; "Reset physics" restores these).
const PHYS_DEFAULTS := {
	"mu_slide": 0.20, "mu_roll": 0.0125, "mu_spin": 0.014, "e_ball": 0.95, "mu_ball": 0.046,
	"e_cushion": 0.80, "mu_cushion": 0.20, "e_jaw": 0.55, "max_speed": 8.0, "break_scale": 2.0, "squirt_deg": 1.4,
	"substep_hz": 240.0, "e_table": 0.5, "cushion_top": 1.55,
}

const DEFAULTS := {
	# controls & assists
	"control_scheme": "pro_dial", "aim_guide": 0, "left_handed": false, "fine_aim_scale": 1.0,
	"phone_cue_tilt_elevation": false, "phone_cue_follow_phone": true,
	# feel
	"auto_sign_in": true,      # 26 Nov 2026: sign in with the phone's game account at the start (off after a sign-out)
	"haptics": true, "sfx_volume": 0.9, "music_volume": 0.8, "music_in_game": false, "last_song": "", "language": "auto", "reduced_motion": false,
	# looks
	"ball_set": "balls", "cue_skin": "cue_emerald_classic", "table_style": "emerald", "scene": "orbit",
	# AR
	"ar_mode": "auto", "surface": "desk", "eye_height_desk": 0.42, "eye_height_floor": 1.35,
	"ar_scale_desk": 0.28, "ar_scale_floor": 1.0, "camera_fov": 52.0, "feed_rotation": -1,
	"feed_mirror": false, "gyro_mapping": -1, "gravity_mapping": -1, "show_tracking_axes": false,
	# table (life-size metres)
	"table_length": 2.3368, "table_width": 1.1684, "table_height": 0.775, "table_height_desk": 0.26, "float_dist_desk": 0.8, "float_dist_floor": 2.2, "float_drop_desk": 0.3, "float_drop_floor": 0.45, "ar_float": false, "ar_background": false, "rail_height": 0.045,
	"pocket_scale": 1.0, "ball_radius": 0.028575, "show_legs": true,
	# match
	"time_bank_minutes": 8.0, "pass_curtain": true, "p1_name": "Player 1", "p2_name": "Player 2",
	"ai_level": 1,
	# debug
	# unlock_all is ON while the game is being tested (Randy, 11 Nov): every cue, table, ball set and scene can be
	# used straight away. Switch the default to false before the game goes to the stores.
	# fps_counter: only debug builds have it, and there it starts off (5 Dec 2026, Randy: "the fps should not be shown
	# except at the debug version & at the debug version it should be off by default"; see fps_allowed())
	"show_fps": false, "fps_counter": false, "unlock_all": true, "ad_standins": false, "ad_sample": false,
	# the stick rises over balls instead of passing through them (Randy, 11 Nov: a developer option, on by default)
	"cue_over_balls": true,
	# the gear drawer in matches (Randy, 11 Nov: a testing tool, gone mid-game once released; never online)
	"gear_drawer": true,
	# v1.1.15 developer tools: the camera's default distance in Play in place / the aim view (1 = as designed),
	# and where an AR table goes down: metres further from (+) or nearer to (-) the spot the phone points at
	"cam_zoom": 1.0, "ar_push": 0.0, "tut_version": -1,
	# v1.1.15: when the share popup was last shown (unix seconds); the tutorial was started by itself once
	"share_last": 0, "tutorial_offered": false, "last_match_day": "",
	"onboarded": {}, "first_run": true,
	# 27 Nov 2026: the player's answer about analytics and crash reports ("" not asked yet, "yes", "no"; Analytics)
	"analytics_consent": "",
}

## v1.1.15 "World": how the table appears this launch (never saved: after a restart the main menu offers
## "Place world" again). "" = not chosen yet, "ar" = put down in the room (in front of me), "studio" = Play in place.
var world_ready := ""
## World size (walk-around AR): Mini sits on a desk, 1.0 is a real 8-ft table on the floor.
const WORLD_MINI := 0.28
const WORLD_MIN := 0.12
const WORLD_MAX := 1.0
const WORLD_FLOOR_FROM := 0.55     # from this size up the table stands on the floor (life-size placing hints)


## Store builds (export feature "store") have no developer tools: no debug menu, no 7 taps on the version, no gear
## drawer in matches, no frame-rate counter, nothing unlocked for free. Every other build (the testing APK, the
## editor, the automated checks) keeps them.
static func dev_tools() -> bool:
	return not (_store_build or pretend_store)


static var _store_build := OS.has_feature("store")     # (asked once: get_s() asks dev_tools() all the time)
## a QA build with everything unlocked (2 Dec 2026, Randy: "a debug version with everything unlocked"; build_apk.py
## --unlock-all), whatever the save or the developer option says
static var _unlock_build := OS.has_feature("unlockall") and not OS.has_feature("store")
## (the automated checks look at the store build's screens with this)
static var pretend_store := false
## (and at the unlock-all build's Settings page with this)
static var pretend_unlock := false
## (and at a release testing build's frame-rate counter with this: the checks run in a debug build)
static var pretend_release := false


## The frame-rate counter is for debug builds only (5 Dec 2026, Randy: "the fps should not be shown except at the
## debug version & at the debug version it should be off by default"): Godot's debug export (build_gradle.py /
## build_apk.py --debug, e.g. the debug-unlocked APK) and the editor. Release builds - the store version, the testing
## APK, the advert preview, the iPhone builds - never show it, and its switch is not in their debug menu.
static func fps_allowed() -> bool:
	return dev_tools() and OS.is_debug_build() and not pretend_release


## The unlock-all QA build (2 Dec 2026). Its Settings page also has the switch for the gear menu in matches (Randy:
## "a toggle to choose the table / ball set / cue / scene in game ... an extension of the unlock all version. not
## release"). Never a store build.
static func unlock_build() -> bool:
	return (_unlock_build or pretend_unlock) and dev_tools()


func world_size() -> float:
	return float(get_s("ar_scale_floor")) if get_s("surface") == "floor" else float(get_s("ar_scale_desk"))


func set_world_size(v: float) -> void:
	v = clampf(v, WORLD_MIN, WORLD_MAX)
	var on_floor := v >= WORLD_FLOOR_FROM
	settings["ar_scale_floor" if on_floor else "ar_scale_desk"] = v
	if get_s("surface") != ("floor" if on_floor else "desk"):
		settings["surface"] = "floor" if on_floor else "desk"
	settings_changed.emit("surface")      # (the stage reads the size and the surface together)
	request_save()

var settings: Dictionary = {}
var phys: Dictionary = {}
var stats: Dictionary = {"shots": 0, "pots": 0, "games": 0, "wins_vs_ai": [0, 0, 0], "games_vs_ai": [0, 0, 0]}
## The player's progress. Kept on this phone and copied to the server (see net.gd).
##   xp: total experience points;  owned: ["cue:cue_walnut", "table:marble", ...];  packages: the levels whose
##   package is still unopened, oldest first;  pk_time: {"<level>": when that package was earned (unix seconds)};
##   chest_at: when the XP chest is ready (0 = now);  chest_from: when it was last opened;  chest_cut: the
##   advert that shortens the wait has been used for this wait;  matches: finished matches;  curve: 2 = package
##   levels numbered for the 130-level curve of v1.1.7 (missing = the 100 levels before it; see migrate_levels_117).
var progress: Dictionary = fresh_progress()
## Seconds added to the clock (tests and the developer tools only).
var clock_shift := 0


static func fresh_progress() -> Dictionary:
	return {"xp": 0, "owned": [], "packages": [], "pk_time": {}, "chest_at": 0, "chest_from": 0, "chest_cut": false, "matches": 0, "curve": 2}


func now() -> int:
	return int(Time.get_unix_time_from_system()) + clock_shift
var _save_pending := false
var _save_timer := 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_load()


func _process(delta: float) -> void:
	if _save_pending:
		_save_timer -= delta
		if _save_timer <= 0.0:
			_save_pending = false
			_save_now()


# ------------------------------------------------------------------ settings
## Player i's name (0 / 1). The built-in "Player 1" / "Player 2" are shown in the current language.
const DEFAULT_NAMES := ["Player 1", "Player 2"]


func player_name(i: int) -> String:
	var n := str(get_s("p%d_name" % (i + 1)))
	# 24 Nov 2026: signed in, the first player is the account's username (unless a name was typed for local play)
	if i == 0 and n in DEFAULT_NAMES and str(progress.get("username", "")) != "":
		return str(progress["username"])
	return L.t(n) if n in DEFAULT_NAMES else n


func store_player_name(i: int, text: String) -> void:
	var t := text.strip_edges()
	set_s("p%d_name" % (i + 1), DEFAULT_NAMES[i] if t == "" or t == L.t(DEFAULT_NAMES[i]) else t)


## What the developer options are in a store build, whatever was saved (v1.1.15): nothing unlocked for free, no
## counters, no gear drawer, no advert stand-ins, no AR scene background or floating table, the camera as designed.
const RELEASE_VALUES := {"unlock_all": false, "ad_standins": false, "ad_sample": false, "fps_counter": false, "show_fps": false,
	"gear_drawer": false, "ar_background": false, "ar_float": false, "cam_zoom": 1.0, "ar_push": 0.0,
	"tut_version": -1}


func get_s(key: String, fallback = null):
	if key == "unlock_all" and _unlock_build:
		return true
	if key == "fps_counter" and not fps_allowed():
		return false
	if RELEASE_VALUES.has(key) and not dev_tools():
		return RELEASE_VALUES[key]
	if settings.has(key):
		return settings[key]
	return DEFAULTS.get(key, fallback)


func set_s(key: String, value) -> void:
	if settings.get(key) == value:
		return
	settings[key] = value
	settings_changed.emit(key)
	if key.begins_with("table_") or key in ["pocket_scale", "ball_radius", "rail_height", "show_legs"]:
		table_changed.emit()
	request_save()


func get_p(key: String) -> float:
	return float(phys.get(key, PHYS_DEFAULTS.get(key, 0.0)))


func set_p(key: String, value: float) -> void:
	phys[key] = value
	settings_changed.emit("phys_" + key)
	request_save()


func reset_physics() -> void:
	phys = PHYS_DEFAULTS.duplicate()
	settings_changed.emit("phys_all")
	request_save()


## keep_height: World height stays as the player set it (online matches reset only what the game plays on).
func reset_table(keep_height := false) -> void:
	for k in ["table_length", "table_width", "table_height", "table_height_desk", "rail_height", "pocket_scale", "ball_radius", "show_legs"]:
		if keep_height and k in ["table_height", "table_height_desk", "show_legs"]:
			continue
		settings[k] = DEFAULTS[k]
	table_changed.emit()
	request_save()


## Randy, 18 Nov 2026: "the pro dial should be the only aiming option". Players always get the Pro Dial (an older
## save's other choice is ignored). The other controls stay in the code only for the automated tour, which drives
## shots through them (it sets any_scheme).
static var any_scheme := false


func scheme() -> String:
	var s: String = get_s("control_scheme")
	return s if any_scheme and s in SCHEMES else "pro_dial"


func table_style() -> Dictionary:
	return Catalog.table(get_s("table_style"))


func scene_style() -> Dictionary:
	return Catalog.scene(get_s("scene"))


## Build the table geometry from current settings.
func make_table() -> TableGeom:
	return TableGeom.new(float(get_s("table_length")), float(get_s("table_width")),
		float(get_s("ball_radius")), float(get_s("pocket_scale")))


## Push physics tunables into a simulator.
func configure_sim(sim: PoolSim) -> void:
	for k in PHYS_DEFAULTS.keys():
		if k == "substep_hz":
			sim.substep = 1.0 / clampf(get_p(k), 120.0, 960.0)
		else:
			sim.set(k, get_p(k))


# ------------------------------------------------------------------ levels, packages, gear
const GEAR_KEYS := {"cue": "cue_skin", "table": "table_style", "balls": "ball_set", "scene": "scene"}


func xp() -> int:
	return int(progress.get("xp", 0))


func level() -> int:
	return XP.level_of(xp())


## Adds XP. Every level gained puts one package (of that level's rarity) in the queue.
## Returns {"from": level before, "to": level after, "xp_from": ..., "xp_to": ...}.
func add_xp(amount: int) -> Dictionary:
	var before := xp()
	var l0 := XP.level_of(before)
	var after := mini(before + maxi(amount, 0), XP.total_for(XP.MAX_LEVEL))
	var l1 := XP.level_of(after)
	progress["xp"] = after
	if l1 > l0:
		var q: Array = progress.get("packages", [])
		var times: Dictionary = progress.get("pk_time", {})
		for l in range(l0 + 1, l1 + 1):
			q.append(l)
			times[str(l)] = now()
		progress["packages"] = q
		progress["pk_time"] = times
	if amount > 0:
		progress_changed.emit()
		request_save()
	return {"from": l0, "to": l1, "xp_from": before, "xp_to": after}


func packages() -> Array:
	return progress.get("packages", [])


## Rarity 0 items belong to everyone; the rest come out of packages. Every scene is everyone's (30 Nov 2026).
func owns(kind: String, id: String) -> bool:
	if bool(get_s("unlock_all")) or kind == "scene":
		return true
	if Catalog.rarity(Catalog.find(Catalog.kind_list(kind), id)) == 0:
		return true
	return (kind + ":" + id) in (progress.get("owned", []) as Array)


## Everything of one rarity the player does not have yet: [[kind, entry], ...].
func locked_items(rarity: int) -> Array:
	var out := []
	var have: Array = progress.get("owned", [])
	for kind in GEAR_KEYS.keys():
		if kind == "scene":
			continue           # (30 Nov 2026: scenes are everyone's from the start, never in a package)
		for e in Catalog.kind_list(kind):
			if Catalog.rarity(e) == rarity and not ((kind + ":" + str(e["id"])) in have):
				out.append([kind, e])
	return out


## Seconds until the package of `level` unlocks by itself (0 = it can be opened). A package from a save made
## before packages had waits counts as unlocked.
func package_left(level: int) -> int:
	var times: Dictionary = progress.get("pk_time", {})
	if not times.has(str(level)):
		return 0
	var wait: int = XP.PACKAGE_WAIT[XP.rarity_of_level(level)]
	return maxi(0, int(times[str(level)]) + wait - now())


## How many packages can be opened right now (they unlock in order, the oldest first).
func packages_ready() -> int:
	var n := 0
	for l in packages():
		if package_left(int(l)) > 0:
			break
		n += 1
	return n


## The advert for a package was watched to the end: the oldest package is unlocked now, ready for the player to open
## (v1.1.15, Randy 22 Nov: "when the ad is complete i want the button to say open chest and when they press it, the
## chests open ... i want to see the chest opening animation").
func unlock_package_now() -> void:
	var q: Array = progress.get("packages", [])
	if q.is_empty():
		return
	(progress.get("pk_time", {}) as Dictionary).erase(str(int(q[0])))
	progress_changed.emit()
	request_save()


## Opens the oldest package: a random item of its rarity that the player does not own yet. It must have
## unlocked, unless `now_anyway` (the player watched an advert for it).
## Returns {"kind", "id", "name", "rarity", "level"}; or {"xp": n} in the (theoretical) case that nothing is left.
func open_package(rng: RandomNumberGenerator = null, now_anyway := false) -> Dictionary:
	var q: Array = progress.get("packages", [])
	if q.is_empty():
		return {}
	if not now_anyway and package_left(int(q[0])) > 0:
		return {}
	var lvl := int(q.pop_front())
	progress["packages"] = q
	(progress.get("pk_time", {}) as Dictionary).erase(str(lvl))
	var rar := XP.rarity_of_level(lvl)
	var pool := locked_items(rar)
	var step := 1
	while pool.is_empty() and step <= 4:      # that rarity is complete: the nearest one that is not
		for r2 in [rar - step, rar + step]:
			if pool.is_empty() and r2 >= 1 and r2 <= 5:
				pool = locked_items(r2)
		step += 1
	var out := {"level": lvl, "rarity": rar}
	if pool.is_empty():
		out["xp"] = 150
		add_xp(150)
	else:
		var r := rng if rng else RandomNumberGenerator.new()
		if rng == null:
			r.randomize()
		var pick: Array = pool[r.randi() % pool.size()]
		var owned: Array = progress.get("owned", [])
		owned.append(str(pick[0]) + ":" + str(pick[1]["id"]))
		progress["owned"] = owned
		out["kind"] = pick[0]
		out["id"] = pick[1]["id"]
		out["name"] = pick[1]["name"]
		out["rarity"] = Catalog.rarity(pick[1])
	progress_changed.emit()
	request_save()
	return out


# ------------------------------------------------------------------ the XP chest
## Seconds until the XP chest is ready (0 = ready).
func chest_left() -> int:
	var left := int(progress.get("chest_at", 0)) - now()
	if left > XP.CHEST_WAIT:
		# the phone's clock was turned back: never wait longer than a whole wait
		progress["chest_at"] = now() + XP.CHEST_WAIT
		left = XP.CHEST_WAIT
	return maxi(0, left)


func chest_ready() -> bool:
	return chest_left() == 0


## What the chest holds right now.
func chest_xp() -> int:
	return XP.chest_xp(level())


## The advert that turns this wait into 2 hours (it "saves 4 hours"; the button: "Open 4 Hours Faster With Ad"):
## once per wait, and only while there is something to shorten.
func can_cut_chest() -> bool:
	return not chest_ready() and progress.get("chest_cut", false) != true


## After the advert: the chest is ready 2 hours after it was last opened (at once if that time has passed).
func cut_chest() -> void:
	if not can_cut_chest():
		return
	progress["chest_cut"] = true
	progress["chest_at"] = mini(int(progress.get("chest_at", 0)), int(progress.get("chest_from", 0)) + XP.CHEST_WAIT_AD)
	progress_changed.emit()
	request_save()


# ------------------------------------------------------------------ gift chests (v1.1.15)
## XP chests given for finishing the tutorial or for sharing the game: they open at once, with no timer and no
## advert, and leave the 6-hour chest alone. progress["gifts"]: why each one waiting was given ("tutorial", "share").
func gift_chests() -> Array:
	return progress.get("gifts", [])


func give_gift_chest(reason: String) -> void:
	var g: Array = gift_chests().duplicate()
	if g.size() >= 5:
		return
	g.append(reason)
	progress["gifts"] = g
	progress_changed.emit()
	request_save()


## Opens the first gift chest: {"xp": amount, "gain": add_xp's answer, "reason": why it was given}, or {}.
func open_gift_chest() -> Dictionary:
	var g: Array = gift_chests().duplicate()
	if g.is_empty() or level() >= XP.MAX_LEVEL:
		return {}
	var why := str(g.pop_front())
	progress["gifts"] = g
	var amount := chest_xp()
	var gain := add_xp(amount)
	progress_changed.emit()
	request_save()
	return {"xp": amount, "gain": gain, "reason": why}


## The tutorial was played to the end (kept with the account, so it pays once per player).
func tutorial_done() -> bool:
	return progress.get("tutorial", false) == true


func finish_tutorial() -> bool:
	if tutorial_done():
		return false
	progress["tutorial"] = true
	give_gift_chest("tutorial")
	return true


## Sharing the game gives a gift chest once a day (Randy: "a share with friends incentive to receive a free chest";
## the stores allow a reward for sharing, never for a friend installing, so nothing about the friend is tracked).
func today() -> String:
	return Time.get_date_string_from_unix_time(now() + int(Time.get_time_zone_from_system().get("bias", 0)) * 60)


func share_chest_waiting() -> bool:
	return str(progress.get("share_day", "")) != today()


func claim_share_chest() -> bool:
	if not share_chest_waiting():
		return false
	progress["share_day"] = today()
	give_gift_chest("share")
	return true


## Opens the XP chest: {"xp": amount, "gain": add_xp's answer}, or {} while it is not ready.
func open_chest() -> Dictionary:
	if not chest_ready() or level() >= XP.MAX_LEVEL:
		return {}
	var amount := chest_xp()
	progress["chest_from"] = now()
	progress["chest_at"] = now() + XP.CHEST_WAIT
	progress["chest_cut"] = false
	var gain := add_xp(amount)
	progress_changed.emit()
	request_save()
	return {"xp": amount, "gain": gain}


## Counts a finished match. Every score screen is followed by the between-matches advert (once adverts are
## on), so the first match of a session never has one before it.
func count_match() -> void:
	progress["matches"] = int(progress.get("matches", 0)) + 1
	settings["last_match_day"] = today()      # (24 Nov 2026: the share popup waits for a match today)
	request_save()


## A cue, table, ball set or scene that is no longer owned (or no longer exists) falls back to the starter one.
func _fix_gear() -> void:
	for kind in GEAR_KEYS.keys():
		var key: String = GEAR_KEYS[kind]
		var id := str(get_s(key))
		var e := Catalog.find(Catalog.kind_list(kind), id)
		if str(e.get("id", "")) != id or not owns(kind, id):
			settings[key] = DEFAULTS[key]


# ------------------------------------------------------------------ stats
func bump_stat(key: String, amount := 1) -> void:
	stats[key] = int(stats.get(key, 0)) + amount
	request_save()


func record_ai_game(level: int, won: bool) -> void:
	var g: Array = stats.get("games_vs_ai", [0, 0, 0])
	var w: Array = stats.get("wins_vs_ai", [0, 0, 0])
	g[level] = int(g[level]) + 1
	if won:
		w[level] = int(w[level]) + 1
	stats["games_vs_ai"] = g
	stats["wins_vs_ai"] = w
	request_save()


func reset_stats() -> void:
	stats = {"shots": 0, "pots": 0, "games": 0, "wins_vs_ai": [0, 0, 0], "games_vs_ai": [0, 0, 0]}
	request_save()


func is_onboarded(key: String) -> bool:
	return bool((get_s("onboarded") as Dictionary).get(key, false))


func mark_onboarded(key: String) -> void:
	var d: Dictionary = (get_s("onboarded") as Dictionary).duplicate()
	d[key] = true
	set_s("onboarded", d)


# ------------------------------------------------------------------ haptics
var _buzz_until := 0     # (msec) when the buzz running now ends


func vibrate(ms: int, amplitude := -1.0) -> void:
	if not get_s("haptics"):
		return
	if OS.has_feature("mobile"):
		# A buzz that would end before the one already running is left out: the phone would only cut the running
		# one short. (The break sends a dozen in a few frames; each is a call into Android that holds up the frame.)
		var now := Time.get_ticks_msec()
		if now + ms <= _buzz_until:
			return
		_buzz_until = now + ms
		FpsCounter.mark("buzz")
		Input.vibrate_handheld(ms, amplitude)


# ------------------------------------------------------------------ persistence
func request_save() -> void:
	_save_pending = true
	_save_timer = 0.6


func _save_now() -> void:
	FpsCounter.mark("save")
	var data := {"version": VERSION, "settings": settings, "phys": phys, "stats": stats, "progress": progress}
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(data))


func flush() -> void:
	if _save_pending:
		_save_pending = false
		_save_now()


func _load() -> void:
	phys = PHYS_DEFAULTS.duplicate()
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var f := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if f == null:
		return
	var parsed = JSON.parse_string(f.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	if typeof(parsed.get("settings")) == TYPE_DICTIONARY:
		settings = parsed["settings"]
		# older versions had a gyro-only "camera" AR choice: AR is walk-around (ARCore) only now
		if settings.get("ar_mode", "auto") not in ["auto", "studio"]:
			settings["ar_mode"] = "auto"
		# 5 Dec 2026: the frame-rate counter starts off (it used to start on while testing): a choice saved before
		# is dropped once, so every phone starts with it off
		if not settings.has("fps_off_1205"):
			settings.erase("fps_counter")
			settings["fps_off_1205"] = true
			request_save()
		# a save from before v1.1.1: music at the new 80%, and "unlock everything" on as the new default has it
		if _older(str(parsed.get("version", "")), "1.1.1"):
			settings["music_volume"] = DEFAULTS["music_volume"]
			settings.erase("unlock_all")
			request_save()
		# a save from before v1.1.5: the table now has the WPA sizes and the time bank is 8 minutes. Values still on
		# the old defaults move to the new ones; a size or time the player chose stays.
		if _older(str(parsed.get("version", "")), "1.1.5"):
			for old_new in [["table_length", 2.24], ["table_width", 1.12], ["table_height", 0.79], ["time_bank_minutes", 5.0]]:
				if settings.has(old_new[0]) and is_equal_approx(float(settings[old_new[0]]), float(old_new[1])):
					settings[old_new[0]] = DEFAULTS[old_new[0]]
			request_save()
	if typeof(parsed.get("phys")) == TYPE_DICTIONARY:
		for k in parsed["phys"].keys():
			if PHYS_DEFAULTS.has(k):
				phys[k] = float(parsed["phys"][k])
	if typeof(parsed.get("stats")) == TYPE_DICTIONARY:
		for k in parsed["stats"].keys():
			stats[k] = parsed["stats"][k]
	if typeof(parsed.get("progress")) == TYPE_DICTIONARY:
		progress.erase("curve")       # a save from before v1.1.7 has none (see migrate_levels_117)
		for k in parsed["progress"].keys():
			if parsed["progress"][k] == null:        # (a copy that never had it: the default)
				if fresh_progress().has(k):
					progress[k] = fresh_progress()[k]
				else:
					progress.erase(k)
			else:
				progress[k] = parsed["progress"][k]
		progress.erase("daily")       # the daily gift was replaced by the XP chest (v1.1.2)
		if typeof(progress.get("pk_time")) != TYPE_DICTIONARY:
			progress["pk_time"] = {}
		progress["xp"] = int(progress.get("xp", 0))
		if int(progress.get("curve", 1)) < 2:
			migrate_levels_117()
	_fix_gear()


## v1.1.7: 130 levels instead of 100 for the same XP, so a save's XP stands at a higher level now. Every package the
## player has received keeps its rarity; the ones still waiting are moved to the new level numbers of that rarity
## (their timers kept), and each level the player now stands on that has no package yet brings one, which starts
## unlocking now. Nothing the player has is ever taken away (the new count of each rarity is never below the old one).
func migrate_levels_117() -> void:
	var x := xp()
	var l_old := XP.old_level_of(x)
	var l_new := XP.level_of(x)
	var q_old: Array = progress.get("packages", [])
	var t_old: Dictionary = progress.get("pk_time", {})
	var queued := {1: [], 2: [], 3: [], 4: [], 5: []}       # rarity -> waiting packages' start times (oldest first)
	for l in q_old:
		var r := clampi(int(ceil(float(l) / 20.0)), 1, 5)
		(queued[r] as Array).append(t_old.get(str(l), -1))
	var q_new: Array = []
	var t_new := {}
	for r in range(1, 6):
		var got := clampi(l_old - 20 * (r - 1), 0, 20)          # packages of this rarity received before
		var opened := maxi(0, got - (queued[r] as Array).size())
		var levels: Array = []
		for l in range(XP.PER_RARITY * (r - 1) + 1, mini(XP.PER_RARITY * r if r < 5 else XP.MAX_LEVEL, l_new) + 1):
			levels.append(l)
		var waiting := levels.slice(mini(opened, levels.size()))
		for i in waiting.size():
			var l: int = waiting[i]
			q_new.append(l)
			if i < (queued[r] as Array).size():
				if int(queued[r][i]) >= 0:
					t_new[str(l)] = int(queued[r][i])
			else:
				t_new[str(l)] = now()
	q_new.sort()
	progress["packages"] = q_new
	progress["pk_time"] = t_new
	progress["curve"] = 2


## True when version string `v` ("1.0.9") comes before `than` ("1.1.1"); an empty or odd `v` counts as older.
static func _older(v: String, than: String) -> bool:
	var a := v.split(".")
	var b := than.split(".")
	for i in b.size():
		var x := int(a[i]) if i < a.size() and a[i].is_valid_int() else -1
		var y := int(b[i])
		if x != y:
			return x < y
	return false


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_APPLICATION_PAUSED:
		flush()


func _exit_tree() -> void:
	flush()
