extends Node
## App root: owns the 3D Stage, the UI layer, screen navigation and the active match.

var stage: Stage
var ui_layer: CanvasLayer
var ui_root: Control
var screen_host: Control
var overlay_host: Control
var hud: HUD
var game: PoolGame
var _stack: Array[String] = []
var _screen: Control
var _debug: Control
var _pause: Control
var _results: Control
var _ad_due := false   # in memory only, never saved: a game closed on the score screen skips that advert (showing it at the next launch would be an advert at app launch, which the store rules forbid)
var _last_cfg: Dictionary = {}
var _touch_count := 0
var _toast_lbl: Label
var _toast_wrap: CenterContainer
var _toast_tw: Tween
## Gear whose shaders are already built (drawn once behind a cover): "cue:<id>", "balls:<id>", "table:<id>".
var _warmed := {}
var warm_enabled := true     # (the automated tour runs without the warm-up unless it is given --warmup)
var _first_match := true
var _tour_dir := ""          # (the automated tour opens the share popup itself)     # the first match of a launch also starts behind the short cover (see _cover_and_warm)


## 26 Nov 2026 (Randy: "I kind of like among us's sign in which auto logs in the player with their apple or google play
## account"): the phone's game account signs the player in by itself at the start. 30 Nov 2026 (Randy: "there should
## not be any account similar to how among us does it... there shouldnt be any sign up / sign in screen shown... both
## on apple & google play versions" + "please prompt users to create a username still"): no sign-in screen at all;
## only a new account is asked for its username, once (Settings can change it later). See Net.auto_sign_in.
func _auto_sign_in() -> void:
	var before := Net.platform_account()
	if not await Net.auto_sign_in(true):
		return
	if Net.need_name():
		if game == null and not (_screen is AccountScreen):
			go("account_name")
	elif not before and Net.username() != "":
		toast(L.t("Signed in as %s") % Net.username())     # (only when it has just signed in, not at every start)


func _ready() -> void:
	print("[boot] engine ready at %d ms" % Time.get_ticks_msec())
	# The first frame with the 3D table in it takes seconds on a phone (shaders are compiled on first use).
	# So a plain loading screen goes up first and is drawn before the table is even created.
	var loading := _make_loading()
	add_child(loading)
	add_child(FpsCounter.new())
	await get_tree().process_frame
	if DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw   # (never fires without a screen)
	print("[boot] loading screen shown at %d ms" % Time.get_ticks_msec())
	stage = Stage.new()
	stage.name = "Stage"
	add_child(stage)
	print("[boot] 3D stage built at %d ms" % Time.get_ticks_msec())
	_boot(0.15)
	ui_layer = CanvasLayer.new()
	ui_layer.layer = 10
	ui_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(ui_layer)
	ui_root = UIKit.fullrect(Control.new())
	ui_root.theme = UIKit.theme()
	print("[boot] theme + fonts at %d ms" % Time.get_ticks_msec())
	_boot(0.22)
	ui_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_layer.add_child(ui_root)
	screen_host = UIKit.fullrect(Control.new())
	screen_host.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_root.add_child(screen_host)
	overlay_host = UIKit.fullrect(Control.new())
	overlay_host.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_root.add_child(overlay_host)
	# v1.1.13: short messages sit on a dark pill (bare text was hard to read over the table and ran across the
	# XP chest card); the strip centres the pill, whatever the text's length
	_toast_wrap = CenterContainer.new()
	_toast_wrap.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	_toast_wrap.offset_top = -175
	_toast_wrap.offset_bottom = -80
	_toast_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast_wrap.modulate.a = 0.0
	var pill := PanelContainer.new()
	pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pill.add_theme_stylebox_override("panel", UIKit.box(UIKit.GLASS_HI, 40, 1, UIKit.LINE, Vector4(34, 14, 34, 14), 12))
	_toast_lbl = UIKit.label("", "H3Label", HORIZONTAL_ALIGNMENT_CENTER)
	pill.add_child(_toast_lbl)
	_toast_wrap.add_child(pill)
	ui_root.add_child(_toast_wrap)
	stage.set_idle_spin(true)
	Sfx.music(true)
	get_viewport().size_changed.connect(_on_resize)
	Net.update_required.connect(_show_update)
	_fit_safe_area()
	get_tree().create_timer(0.5).timeout.connect(_fit_safe_area)   # iOS knows the final safe area only once shown
	Loc.language_changed.connect(_on_language_changed)
	var tour := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--tour="):
			tour = a.substr(7)
	if tour != "":
		warm_enabled = "--warmup" in OS.get_cmdline_user_args()
		if warm_enabled:
			await _warm_up()
		loading.queue_free()
		stage.watch_frame_rate = false
		_run_tour(tour)
	else:
		await _warm_up()
		_boot(0.95)
		go("menu")
		if not OS.get_cmdline_user_args().has("--offline"):
			_auto_sign_in()      # the phone's game account, by itself and without a screen (30 Nov 2026)
		Net.name_needed.connect(func():
			# the server says this account has no username (made before usernames, or a moderator took it away)
			if game == null and not (_screen is AccountScreen):
				go("account_name"))
		print("[boot] menu built at %d ms" % Time.get_ticks_msec())
		await RenderingServer.frame_post_draw
		print("[boot] first frame drawn at %d ms" % Time.get_ticks_msec())
		await RenderingServer.frame_post_draw
		print("[boot] second frame drawn at %d ms" % Time.get_ticks_msec())
		_boot(1.0)
		var cover: Control = loading.get_child(0)
		var tw := create_tween()
		tw.tween_property(cover, "modulate:a", 0.0, 0.35)
		tw.tween_callback(loading.queue_free)


## Behind the loading screen, everything a first match shows is drawn once with the real lights (the player's
## balls and cue, the aim guide, the ball-in-hand ring, the pocket sparkle, a control's own marker; and on phones
## with walk-around AR the same again the way AR shows it). The phone builds those shaders now, while "Loading…" is
## up, instead of stalling the first shot (Randy, 11 Nov 2026: "compiling shaders on load"). Gear not known yet
## (the CPU's cue, an online opponent's cue, table and balls) is drawn under a short cover when a match starts.
## (The CPU's six cues were tried here too: on the emulator they made loading 21 s instead of about 8.)
func _warm_up() -> void:
	var t0 := Time.get_ticks_msec()
	FpsCounter.phase = "loading: preparing shaders"
	# the match's own screen too (its buttons, pads, the turn banner growing in, the hint line): the first match of
	# a launch used to stall for about a second while all of it was drawn for the first time
	var h := HUD.new()
	h.name = "WarmupHud"
	ui_root.add_child(h)
	var layer: Control = UIKit.fullrect(Control.new())
	layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	h.add_child(layer)
	var g := PoolGame.new()
	g.name = "Warmup"
	add_child(g)
	g.setup(stage, layer, {"mode": "practice", "warmup": true})
	h.setup(g, stage)
	g.begin()
	_boot(0.35)
	await g.warm_draw(2)
	_boot(0.7)
	if stage.auto_mode() != Stage.Mode.STUDIO:
		stage.warm_ar_look(true)
		await g.warm_draw(2)
		stage.warm_ar_look(false)
	_boot(0.85)
	var t_banner := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_banner < 450 and DisplayServer.get_name() != "headless":
		await get_tree().process_frame     # the banner's grow-in, frame by frame
	_mark_warm(g)      # (a practice match: both seats hold the player's own cue)
	g.queue_free()
	h.queue_free()
	print("[boot] shaders prepared in %d ms" % (Time.get_ticks_msec() - t0))


func _mark_warm(g: PoolGame) -> void:
	for c in g.cue_skins:
		_warmed["cue:" + str(c)] = true
	_warmed["balls:" + g.ball_set] = true
	_warmed["table:" + str(stage.table_style().get("id", ""))] = true


## True when the match on now uses gear not drawn yet (another player's, or gear just chosen).
func _needs_warm(g: PoolGame) -> bool:
	for c in g.cue_skins:
		if not _warmed.has("cue:" + str(c)):
			return true
	return not _warmed.has("balls:" + g.ball_set) or not _warmed.has("table:" + str(stage.table_style().get("id", "")))


## A match with gear the phone has not drawn yet (an online opponent's cue, table or balls; a cue or ball set just
## picked) starts behind a short fade from the menu's dark colour, while that gear is drawn once. So does the first
## match of a launch: on the emulator its second frame took most of a second although everything in it had been drawn
## on the loading screen (the graphics driver finishing its own work), so the cover stays until a frame comes in
## quick (at most 3 s). The match itself waits meanwhile (no clock runs).
func _cover_and_warm() -> void:
	var g := game
	var layer := CanvasLayer.new()
	layer.layer = 90
	var cover := ColorRect.new()
	cover.color = UIKit.INK
	UIKit.fullrect(cover)
	layer.add_child(cover)
	var lbl := UIKit.label("Loading…", "MutedLabel", HORIZONTAL_ALIGNMENT_CENTER)
	lbl.theme = UIKit.theme()
	UIKit.fullrect(lbl)
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	cover.add_child(lbl)
	add_child(layer)
	FpsCounter.phase = "match start: preparing"
	await g.warm_draw(2)
	if is_instance_valid(g) and g.is_inside_tree():
		_mark_warm(g)
		g.set("_warming", true)
		var t0 := Time.get_ticks_msec()
		var last := Time.get_ticks_usec()
		while is_instance_valid(g) and Time.get_ticks_msec() - t0 < 3000 and DisplayServer.get_name() != "headless":
			await RenderingServer.frame_post_draw
			var now := Time.get_ticks_usec()
			var quick := now - last < 50000
			last = now
			if quick and Time.get_ticks_msec() - t0 > 150:
				break
		if is_instance_valid(g):
			g.set("_warming", false)
	var tw := create_tween()
	tw.tween_property(cover, "modulate:a", 0.0, 0.25)
	tw.tween_callback(layer.queue_free)


## The loading screen (v1.1.15: the animated one Randy picks, LoadingScreen.STYLE_NAMES; "Emerald Vortex Games" and
## the name, "Emerald Online" / "8 Ball Pool AR"), above everything else, with how far loading has got. Randy, 22 Nov: "could we
## do d with the balls breaking on the table?" -> D, AR scan, with a break on the table.
const LOADING_STYLE := 3
var _boot_ls: LoadingScreen


func _make_loading() -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.layer = 100
	var cover := UIKit.fullrect(Control.new())
	cover.theme = UIKit.theme()
	layer.add_child(cover)
	var bg := ColorRect.new()
	bg.color = UIKit.INK
	UIKit.fullrect(bg)
	cover.add_child(bg)
	_boot_ls = LoadingScreen.new(LOADING_STYLE)
	_boot_ls.name = "LoadingScreen"
	_boot_ls.progress = 0.04
	cover.add_child(_boot_ls)
	return layer


## How far loading has got (0..1), for the loading screen's line.
func _boot(p: float) -> void:
	if _boot_ls and is_instance_valid(_boot_ls):
		_boot_ls.progress = maxf(_boot_ls.progress, p)


func _on_resize() -> void:
	_fit_safe_area()


## iPhone / iPad (v1.1.12): keep the controls clear of the notch / Dynamic Island and the home bar. Only the
## controls move in: the 3D view and the AR camera picture still fill the whole screen.
## Android too (4 Dec 2026): from Android 15 a game targeting SDK 35+ is drawn edge to edge, under the camera hole
## or notch as well (Godot's template turns edge-to-edge on), so the controls keep clear of it there the same way.
## Turning the phone round (landscape <-> the other landscape) moves the hole to the other side without changing
## the window size, so phones look again every second (cheap: only a changed area is applied). Desktop: no change.
func _fit_safe_area() -> void:
	if not uses_safe_area(OS.get_name()):
		return
	var win := DisplayServer.window_get_size()
	var safe := DisplayServer.get_display_safe_area()
	if safe == _safe_seen and win == _safe_win:
		return
	_safe_seen = safe
	_safe_win = win
	print("[safe] screen %s, safe area %s" % [win, safe])
	apply_safe_area(safe, win)
	if _safe_timer == null:
		_safe_timer = Timer.new()
		_safe_timer.wait_time = 1.0
		_safe_timer.timeout.connect(_fit_safe_area)
		add_child(_safe_timer)
		_safe_timer.start()


var _safe_seen := Rect2i()
var _safe_win := Vector2i()
var _safe_timer: Timer = null


## The platforms whose screens can have a notch, camera hole or home bar over the game.
static func uses_safe_area(os_name: String) -> bool:
	return os_name == "iOS" or os_name == "Android"


## safe: the part of the screen free of the notch and home bar, in screen pixels; win: the screen size in pixels.
func apply_safe_area(safe: Rect2i, win: Vector2i) -> void:
	if ui_root == null or win.x <= 0 or win.y <= 0 or safe.size.x <= 0 or safe.size.y <= 0:
		return
	var k := get_viewport().get_visible_rect().size / Vector2(win)   # screen pixels -> UI units
	ui_root.offset_left = maxf(0.0, safe.position.x) * k.x
	ui_root.offset_top = maxf(0.0, safe.position.y) * k.y
	ui_root.offset_right = -maxf(0.0, win.x - safe.end.x) * k.x
	ui_root.offset_bottom = -maxf(0.0, win.y - safe.end.y) * k.y


## Labels and buttons translate themselves; anything put together in code is rebuilt here.
func _on_language_changed() -> void:
	if hud:
		hud.on_language_changed()
	if game == null and _screen and not _stack.is_empty():
		_reshow_top.call_deferred()
	elif _pause is MenuScreens.Screen:
		_pause.queue_free()
		pause_and_open.call_deferred("settings")


## Rebuilds the menu screen that is open now (looked up when it runs, not when it was asked for).
func _reshow_top() -> void:
	if game == null and not _stack.is_empty():
		_show(_stack.back())


# ================================================================== navigation
func go(name: String, replace := false) -> void:
	if replace and not _stack.is_empty():
		_stack.pop_back()
	if _stack.is_empty() or _stack.back() != name:
		_stack.append(name)
	_show(name)
	Analytics.log_event("screen_view", {"screen_name": name, "screen_class": "menu"})


func back() -> void:
	if game != null:
		# Settings opened from the pause menu: Back returns to the pause menu, the match stays as it is
		if _pause and is_instance_valid(_pause):
			_pause.queue_free()
		_pause = null
		pause()
		return
	if _stack.size() > 1:
		_stack.pop_back()
	_show(_stack.back())


func _show(name: String) -> void:
	if _screen:
		_screen.queue_free()
		_screen = null
	var s: Control
	match name:
		"menu": s = MenuScreens.MainMenu.new(self)
		"vs_ai": s = MenuScreens.MatchSetup.new(self, true)
		"pass_play": s = MenuScreens.MatchSetup.new(self, false)
		"online": s = MenuScreens.OnlineScreen.new(self)
		"gear": s = GearScreens.GearScreen.new(self)
		"packages": s = RewardScreens.PackageScreen.new(self)
		"chest": s = RewardScreens.ChestScreen.new(self)
		"controls": s = MenuScreens.ControlsScreen.new(self)
		"settings": s = SettingsScreens.SettingsScreen.new(self)
		"help": s = MenuScreens.HelpScreen.new(self)
		"account_name": s = AccountScreen.new(self)     # (the username: a new account's, or Settings -> Change; 30 Nov 2026: no sign-in screen)
		"place_world": s = WorldScreens.PlaceWorldScreen.new(self)
		_: s = MenuScreens.MainMenu.new(self)
	_screen = s
	FpsCounter.phase = "screen " + name
	screen_host.add_child(s)
	if game == null:
		Sfx.music_context(false)
		# v1.1.15: a table put down in the room stays there behind the menus, ready for the next match
		if not world_kept():
			if Game.world_ready == "ar":
				Game.world_ready = ""      # its table is no longer in the room: the menu offers Place world again
			stage.set_mode(Stage.Mode.STUDIO)
		stage.set_view(Stage.View.OVERVIEW)
		stage.set_idle_spin(true)


# ================================================================== the world (v1.1.15)
## Randy: "when clicking a play option, if they havnt placed the world yet, they must do this before starting".
## Every way into a match from the menus comes through here: "online", "pass_play", "vs_ai" or "practice".
var _after_world := ""


func play(target: String) -> void:
	if Game.world_ready == "":
		_after_world = target
		go("place_world")
		return
	_open_play(target, false)


## The tutorial version Randy picks (Tutorial.VERSIONS). Randy, 22 Nov: "tutorial E" -> 4, the mini match with a coach.
const TUTORIAL_VERSION := 4


## Testing builds: Debug → Tutorial can play any of the five versions (the store build always plays the one picked).
func tutorial_version() -> int:
	var v := int(Game.get_s("tut_version"))
	return v if v >= 0 and v < Tutorial.VERSIONS.size() and Game.dev_tools() else TUTORIAL_VERSION


## Debug → Tutorial → Play it now: from wherever the debug menu was opened.
func debug_play_tutorial() -> void:
	close_debug()
	if game:
		quit_to("menu")
	play("tutorial")


func _open_play(target: String, replace: bool) -> void:
	if target == "practice":
		start_match({"mode": "practice"})
	elif target == "tutorial":
		start_match({"mode": "practice", "tutorial": tutorial_version()})
	elif target in ["online", "pass_play", "vs_ai"]:
		go(target, replace)
	elif replace:
		back()


## The world is ready (placed in the room, or Play in place): on to where the player was going, or back.
func world_done() -> void:
	var t := _after_world
	_after_world = ""
	_open_play(t, true)


## The "Place world" button on the screens before a match (and on the main menu): choose again.
func place_world_again() -> void:
	var top := str(_stack.back()) if not _stack.is_empty() else ""
	_after_world = top if top in ["online", "pass_play", "vs_ai"] else ""
	go("place_world")      # (Back returns to the screen it was opened from)


## Is a table standing in the room right now, put down from the menus or in a match?
func world_kept() -> bool:
	return Game.world_ready == "ar" and stage.mode == Stage.Mode.WORLD_AR and stage.placed


func toast(text: String) -> void:
	_toast_lbl.text = text
	ui_root.move_child(_toast_wrap, -1)       # above the match HUD too
	_toast_wrap.modulate.a = 1.0
	if _toast_tw:
		_toast_tw.kill()                       # an older message's fade must not cut this one short
	_toast_tw = create_tween()
	_toast_tw.tween_interval(1.6)
	_toast_tw.tween_property(_toast_wrap, "modulate:a", 0.0, 0.4)


# ================================================================== matches
func start_match(cfg: Dictionary) -> void:
	_close_overlays()
	_end_match()
	if cfg.get("online", false):
		# both phones must play on exactly the same table with the same physics: the standard ones (how high the
		# table stands is the player's own: World height)
		Game.reset_physics()
		Game.reset_table(true)
	_last_cfg = cfg
	if _screen:
		_screen.queue_free()
		_screen = null
	get_tree().paused = false
	stage.set_idle_spin(false)
	stage.set_view(Stage.View.OVERVIEW)
	# v1.1.15: the table the player put down in the room from the menus is played on where it stands
	if not world_kept():
		stage.set_mode(stage.auto_mode())
	# Play in place starts in the aim view (the target button; Randy, 22 Nov: "the target should be the default view
	# for play in place... this is the play in place aiming mode")
	if stage.mode == Stage.Mode.STUDIO:
		stage.set_view(Stage.View.AIM)
	for k in ["aim_after_place", "restore_aim_view"]:
		if stage.has_meta(k):
			stage.remove_meta(k)       # (left by a match that ended while placing or rolling)
	# 30 Nov 2026 (Randy: "the online scenes should be random"): an online match (or its stand-in) is in a random scene,
	# the same on both phones (from the match's number); the other modes in the player's own (Choose Gear)
	if (cfg.get("online", false) or cfg.has("fill_in")) and not cfg.get("keep_scene", false):    # (keep_scene: the PvP pictures)
		var net_m = cfg.get("net", null)
		stage.set_match_scene(Catalog.online_scene(int(net_m.match_id) if net_m != null else -1))
	stage.new_match_scene()   # (only shows with "Scene background in AR" on, once the table is placed)
	Sfx.music_context(true)
	game = PoolGame.new()
	game.name = "Match"
	add_child(game)
	hud = HUD.new()
	ui_root.add_child(hud)
	ui_root.move_child(hud, 1)
	hud_setup(cfg)
	if cfg.has("tutorial"):
		hud.add_child(Tutorial.new(self, int(cfg["tutorial"])))
	_log_match_start(cfg)
	if _tour_dir != "" and _tour_autoplace:
		_tour_place_first.call_deferred(game)


## Analytics (27 Nov 2026): what kind of match starts. mode: "solo" (CPU), "online" (a player, or the stand-in: opponent
## "bot"), "local" (pass and play), "practice"; the tutorial is its own event.
func _log_match_start(cfg: Dictionary) -> void:
	if game == null:
		return
	if cfg.has("tutorial"):
		Analytics.log_event("tutorial_begin", {"version": int(cfg["tutorial"])})
		return
	var m := match_kind()
	var extra := {"level": Game.level()}
	if m[1] == "cpu":
		extra["ai_level"] = game.ai_level
	Analytics.match_start(m[0], stage.mode != Stage.Mode.STUDIO, m[1], extra)


## [mode, opponent] of the match being played, as analytics names them.
func match_kind() -> Array:
	if game == null or game.mode != "versus":
		return ["practice", "none"]
	if game.online:
		return ["online", "human"]
	if not game.fill_in.is_empty():
		return ["online", "bot"]
	if game.vs_ai:
		return ["solo", "cpu"]
	return ["local", "local"]


## Tours: Play in place starts the break by placing the cue ball (22 Nov). Steps about other things go on as a
## player does after it: "Place cue ball" where the ball starts. (The steps about placing see it themselves.)
var _tour_autoplace := true


func _tour_place_first(g: PoolGame) -> void:
	for k in 30:
		await get_tree().process_frame
		if not is_instance_valid(g) or g != game:
			return
		if g.state == PoolGame.State.BALL_IN_HAND and g.is_human_turn() and g.break_pending():
			g.confirm_cue_placement()
			return


func hud_setup(cfg: Dictionary) -> void:
	# HUD needs the game for layout, the game needs the HUD's control layer for widgets
	var layer := UIKit.fullrect(Control.new())
	layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(layer)
	game.setup(stage, layer, cfg)
	hud.setup(game, stage)
	hud.move_child(layer, hud.get_child_count() - 1)
	hud.pause_requested.connect(pause)
	game.game_over.connect(_on_game_over)
	game.match_void.connect(_on_match_void)
	game.rack_cleared.connect(_on_rack_cleared)
	game.begin()
	FpsCounter.mark("match built")
	if warm_enabled and (_needs_warm(game) or _first_match):
		_cover_and_warm()
	_first_match = false


func _end_match() -> void:
	stage.match_table = ""     # (the menu shows the player's own table again once it is rebuilt)
	stage.set_match_scene({})  # (and the player's own scene)
	if game:
		game.queue_free()
		game = null
	if hud:
		hud.queue_free()
		hud = null


func restart() -> void:
	if _last_cfg.is_empty() or _last_cfg.get("online", false):
		return
	start_match(_last_cfg.duplicate())


## Pause menu / score screen -> "Report or block": the other player's card (24 Nov 2026).
func player_card() -> void:
	if game == null:
		return
	var o: Array = game.opponent()
	overlay_host.add_child(Overlays.PlayerCard.new(self, str(o[0]), str(o[1])))


## A "Leave the match?" question still open (the match ended under it): gone.
func _close_confirm() -> void:
	for c in overlay_host.get_children():
		if c is Overlays.Confirm:
			c.queue_free()



## Pause menu -> Main menu. A match that pays XP (online, a stand-in opponent, against the CPU) asks first: leaving
## gives no XP for it, and online the other player gets the win (24 Nov, Randy).
func quit_match() -> void:
	if not leave_needs_asking():
		quit_to("menu")
		return
	var text := "You're in a match. If you leave now, you won't get any XP for this match."
	if game.looks_online():
		text = "You're in a match. If you leave now, you won't get any XP for this match, and your opponent gets the win."
	overlay_host.add_child(Overlays.Confirm.new("Leave the match?", text, "Leave match", "Keep playing",
		func(): quit_to("menu")))


func leave_needs_asking() -> bool:
	return game != null and game.mode == "versus" and not game.tutorial and game.state != PoolGame.State.OVER \
		and game.xp_mode() in ["online", "cpu"]


## Leaving the score screen: "restart", "rerack", "menu", "packages" or "online". The between-matches advert comes first
## (only once adverts are switched on, see ads.gd).
func after_results(action: String) -> void:
	var due := _ad_due
	_ad_due = false
	var carry_on := func():
		match action:
			"restart":
				Analytics.log_event("rematch_accepted", {"mode": match_kind()[0]})
				restart()
			"rerack":
				_close_overlays()
				if game:
					game.reset_rack()
					Analytics.match_start("practice", stage.mode != Stage.Mode.STUDIO, "none", {"level": Game.level()})
			"packages":
				quit_to("menu")
				go("packages")
			"online":
				quit_to("menu")
				go("online")
			_:
				quit_to("menu")
	if due:
		Ads.show("after_match", carry_on)
	else:
		carry_on.call()


## Online: the other player left the ready-up just as this phone started the match (no shot played): no match, no
## XP; back to Play Online, looking for another opponent (as when they leave during the ready-up).
func _on_match_void() -> void:
	(func():
		quit_to("menu")
		go("online")
		if _screen is MenuScreens.OnlineScreen:
			_screen.set("_note", "Your opponent left before the match. Looking for another opponent…")
			_screen.call("_search")).call_deferred()


func quit_to(where: String) -> void:
	if game != null and game.state != PoolGame.State.OVER and Analytics.in_match():
		var me := game.local_seat()
		Analytics.match_quit({"balls_potted": game.stat_pots[me], "opp_potted": game.stat_pots[1 - me], "shots": game.shots_total})
	_close_overlays()
	get_tree().paused = false
	_end_match()
	stage.rebuild_table()
	_stack.clear()
	go(where)


func is_online() -> bool:
	return game != null and game.looks_online()


func pause() -> void:
	if game == null or _pause:
		return
	get_tree().paused = not game.looks_online()       # an online match goes on: the other player is waiting
	FpsCounter.phase = "pause menu"
	_pause = Overlays.PauseMenu.new(self)
	overlay_host.add_child(_pause)


func resume() -> void:
	if _pause:
		_pause.queue_free()
		_pause = null
	get_tree().paused = false


## Pause menu -> "Move / raise / lower table" (AR only, once the table is placed).
func can_move_table() -> bool:
	return game != null and stage.is_ar() and stage.placed


func move_table() -> void:
	resume()
	if hud:
		hud.open_table_adjust()


## Pause menu -> "Place the table again" (AR): start over with finding a spot for it.
func replace_table() -> void:
	resume()
	if hud:
		hud.replace_table()


func view_is_ar() -> bool:
	return game != null and stage.is_ar()


## Pause menu -> View: walk-around AR ("auto") or the Studio view ("studio"), switched in the middle of the match.
## Going to AR closes the pause menu, because the room has to be seen to put the table down.
func switch_view(to: String) -> void:
	if str(Game.get_s("ar_mode")) != to:
		Analytics.ar_mode_set(to != "studio", "player_choice")
		if to == "studio" and stage.mode == Stage.Mode.WORLD_AR and not stage.placed:
			Analytics.ar_placement(false, "switched_off")
	Game.set_s("ar_mode", to)
	if to == "studio":
		Game.world_ready = "studio"     # (back to "ar" once the table is put down in the room again)
	if game == null:
		return
	var want: int = stage.auto_mode()
	if to != "studio" and want == Stage.Mode.STUDIO:
		toast(L.t("Walk-around AR isn't included in this build of the game."))
		return
	if want == stage.mode:
		return
	if want != Stage.Mode.STUDIO and game.state == PoolGame.State.BALL_IN_HAND and game.break_pending() and not game.rules.ball_in_hand:
		# Play in place's break starts by placing the cue ball; AR aims the break straight away: the ball stays put
		game.confirm_cue_placement()
	stage.switch_mode(want)
	if want != Stage.Mode.STUDIO:
		stage.set_view(Stage.View.OVERVIEW)    # (the camera's own view)
		resume()
	else:
		stage.set_view(Stage.View.AIM)      # (Play in place's own view)


## Pause menu -> Scene: the scenes that can be shown right now (round an AR table only the ones with a sky).
func pause_scenes() -> Array:
	var ar := view_is_ar()
	return Catalog.SCENES.filter(func(e): return e.get("ready", true) and Game.owns("scene", str(e["id"])) and (not ar or int(e.get("sky", 0)) != 0))


func pause_scene_id() -> String:
	return stage.ar_scene_id() if view_is_ar() else str(Game.get_s("scene"))


func set_pause_scene(id: String) -> void:
	if view_is_ar():
		stage.set_ar_scene(id)
	else:
		Game.set_s("scene", id)


func settings() -> void:
	resume()
	pause_and_open("settings")


func pause_and_open(name: String) -> void:
	# settings over a live match: show as an overlay screen, return with Back
	get_tree().paused = not is_online()
	var s: Control = SettingsScreens.SettingsScreen.new(self)
	s.process_mode = Node.PROCESS_MODE_ALWAYS
	overlay_host.add_child(s)
	_pause = s


func _on_game_over(res: Dictionary) -> void:
	_close_confirm()          # (the match is over: "Leave the match?" no longer applies)
	var kind := match_kind()
	var w := int(res.get("winner", 0))
	var result := ("p1_win" if w == 0 else "p2_win") if kind[0] == "local" else ("win" if w == int(res.get("seat", 0)) else "loss")
	Analytics.match_end(result, {"shots": int(res.get("shots", 0)), "balls_potted": int(res.get("pots", 0)),
		"opp_potted": int(res.get("opp_pots", 0)), "fouls": int(res.get("fouls", 0)), "end": str(res.get("why", ""))})
	if kind[0] in ["solo", "local"]:
		Analytics.log_event("rematch_offered", {"mode": kind[0]})
	if res.has("xp"):
		# the XP is banked at once (so quitting during the score screen loses nothing); the screen animates it
		res["gain"] = Game.add_xp(int(res["xp"]["total"]))
		if int(res["gain"].get("to", 0)) > int(res["gain"].get("from", 0)):
			Analytics.log_event("level_up", {"level": int(res["gain"]["to"])})
	Game.count_match()
	matches_this_launch += 1
	# the between-matches advert plays as the player leaves the score screen (never at the start of a match)
	_ad_due = true
	await get_tree().create_timer(0.9).timeout
	if game == null:
		return
	FpsCounter.phase = "score screen"
	_results = Overlays.Results.new(self, res)
	overlay_host.add_child(_results)


## Practice: the whole rack is down. Its own little score screen; the advert follows it like any score screen.
func _on_rack_cleared(info: Dictionary) -> void:
	_ad_due = true
	if game:
		Analytics.match_end("cleared", {"shots": int(info.get("shots", game.shots_total)), "balls_potted": game.stat_pots[0]})
	await get_tree().create_timer(0.7).timeout
	if game == null:
		return
	_results = Overlays.RackCleared.new(self, info)
	overlay_host.add_child(_results)


func _close_overlays() -> void:
	_close_confirm()
	for c in overlay_host.get_children():
		if c is Overlays.PlayerCard:
			c.queue_free()
	for n in [_pause, _results]:
		if n and is_instance_valid(n):
			n.queue_free()
	_pause = null
	_results = null
	close_debug()


## v1.1.15 share popup: on the main menu after the first match, then every 30 minutes (never during a match). The time
## it was last shown is kept, so restarting the game doesn't bring it straight back.
## 24 Nov 2026 (Randy: "the share button to get the xp chest should not appear until someone has played at least 1 match
## in the day and never on game start"): only once a match has been played today, in this launch of the game - so
## never when the game starts, whatever happened earlier.
const SHARE_EVERY := 30 * 60
var matches_this_launch := 0


func share_due() -> bool:
	if game != null or _stack.is_empty() or _stack.back() != "menu" or Net.update_needed:
		return false
	if matches_this_launch < 1 or str(Game.get_s("last_match_day")) != Game.today():
		return false
	if overlay_host.get_node_or_null("SharePopup") or overlay_host.get_node_or_null("LanguagePicker"):
		return false
	return Game.now() - int(Game.get_s("share_last")) >= SHARE_EVERY


## The analytics question (27 Nov 2026): on the main menu at the first launch, where consent is asked for first.
func consent_due() -> bool:
	return Analytics.needs_asking() and game == null and not _stack.is_empty() and _stack.back() == "menu" \
		and not Net.update_needed and overlay_host.get_node_or_null("LanguagePicker") == null


func open_consent() -> void:
	if overlay_host.get_node_or_null("ConsentPopup"):
		return
	overlay_host.add_child(StoreScreens.ConsentPopup.new(self))


func open_share() -> void:
	if overlay_host.get_node_or_null("SharePopup"):
		return
	Game.set_s("share_last", Game.now())
	overlay_host.add_child(StoreScreens.SharePopup.new(self))


func _process(_delta: float) -> void:
	# (overlay_host only exists once the menu's UI is built, a few frames after the start: a call on it before then
	# isn't caught in an exported game, it crashes the engine - 27 Nov 2026, the first Firebase test builds)
	if overlay_host == null:
		return
	if Engine.get_process_frames() % 30 == 0 and _tour_dir == "":
		if overlay_host.get_node_or_null("ConsentPopup"):
			return       # (the analytics question first: the tutorial and the share popup wait for the answer)
		if consent_due():
			open_consent()
		elif tutorial_due():
			Game.set_s("tutorial_offered", true)
			play("tutorial")
		elif share_due():
			open_share()


## The first time the main menu is free (after the account screen), the tutorial starts by itself, once, for a new
## player (no match played, no XP: someone updating from an older version is not pulled into it). Skipped, it stays at
## the top of the main menu until it has been played to the end.
func tutorial_due() -> bool:
	return game == null and not _stack.is_empty() and _stack.back() == "menu" and not Net.update_needed \
		and not Game.tutorial_done() and not bool(Game.get_s("tutorial_offered")) \
		and int(Game.stats.get("games", 0)) == 0 and Game.xp() == 0 \
		and overlay_host.get_node_or_null("LanguagePicker") == null


## Main menu → the language button; Settings → Language.
func open_language() -> void:
	if overlay_host.get_node_or_null("LanguagePicker"):
		return
	Sfx.ui("tap")
	overlay_host.add_child(WorldScreens.LanguagePicker.new())


# ================================================================== debug hooks
func open_debug() -> void:
	if _debug or not Game.dev_tools():
		return
	_debug = SettingsScreens.DebugMenu.new(self)
	overlay_host.add_child(_debug)


func close_debug() -> void:
	if _debug and is_instance_valid(_debug):
		_debug.queue_free()
	_debug = null


func tracking_status() -> String:
	return stage.tracking_status()


func recalibrate() -> void:
	stage.tracker.reset()
	toast("Sensors recalibrating — move the phone around gently")


# ================================================================== input
func _unhandled_input(ev: InputEvent) -> void:
	if ev is InputEventScreenTouch:
		_touch_count = _touch_count + 1 if ev.pressed else maxi(_touch_count - 1, 0)
		if ev.pressed and _touch_count == 3 and Game.dev_tools():
			if _debug:
				close_debug()
			else:
				open_debug()
			get_viewport().set_input_as_handled()
			return
	if ev is InputEventKey and ev.pressed and not ev.echo:
		match ev.keycode:
			KEY_F3:
				if _debug: close_debug()
				elif Game.dev_tools(): open_debug()
			KEY_ESCAPE:
				if _pause: resume()
				elif game: pause()
				elif _stack.size() > 1: back()
	if game == null and not get_tree().paused and stage.previewing() and stage.handle_gesture(ev):
		get_viewport().set_input_as_handled()      # (Place world from the menu: pinch / twist the table being placed)
		return
	if game == null or get_tree().paused:
		return
	# 2-finger camera / AR gestures take priority unless the cue control is mid-stroke
	var ctl_busy := game.control != null and game.control.power > 0.0
	if not ctl_busy and stage.handle_gesture(ev):
		if game.control and game.control.has_method("cancel_touch"):
			game.control.call("cancel_touch")
		get_viewport().set_input_as_handled()
		return
	if game.handle_input(ev):
		get_viewport().set_input_as_handled()


## v1.1.15: the server says this version is too old: nothing but "Update needed" until the store has updated it.
func _show_update() -> void:
	if get_node_or_null("UpdateScreen") == null:
		add_child(StoreScreens.UpdateScreen.new())


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_RESUMED and game == null and stage != null:
		Net.check_version()          # (back after a while: a version may have become too old meanwhile)
		if not Net.platform_account() and not OS.get_cmdline_user_args().has("--offline"):
			Net.auto_sign_in()       # (30 Nov 2026: e.g. back from signing in to Game Center in the phone's Settings)
	if what == NOTIFICATION_APPLICATION_PAUSED and game and not get_tree().paused:
		# Nothing to pause while AR is still starting or the table isn't placed yet - and the camera
		# permission dialog, the Play Store and Android Settings all send the app to the background.
		if not (stage.is_ar() and not stage.placed):
			pause()


# ================================================================== automated screenshot tour (QA)
## Looks at every visible Label / Button: English left in a non-Latin language, or text wider than its box.
const _AUDIT_OK := ["AR", "AI", "IA", "KI", "Emerald Online 8 Ball Pool AR", "Emerald 8 Ball Pool", "EMERALD ONLINE", "8 BALL POOL AR", "8 Ball Pool", "EMERALD VORTEX GAMES", "Play", "Google", "ARCore", "Apple", "ARKit", "Store", "Outfit", "Noto Sans",
	"SIL Open Font License", "Pool And Billiards SFX", "Suraj Kispotta", "CC0", "Emerald Vortex Games LLC", "cm", "Services for", "Emerald", "Classic",
	"Obsidian Gold", "Neon Pulse", "Vortex Spiral", "Midnight Blue", "Crimson Club", "Vortex Violet", "Graphite", "Lounge", "Neon Night", "Sunset Deck", "Desert Dusk", "Firefly Grove", "Aurora Lake", "Coral Deep", "Neon Skyline", "Sky Temple", "Crystal Cavern", "Magma Forge", "Synth Horizon", "Orbit Station",
	"Aurora", "Player", "English", "Español", "Français", "Deutsch", "Português", "Italiano", "8-ball", "8-BALL", "Pro", "CPU", "online", "Online", "ONLINE", "Nederlands", "Svenska", "Polski", "Čeština", "Română", "Türkçe", "Bahasa Indonesia", "Bahasa Melayu", "Tiếng Việt", "fps", "EMERALD BREAK", "tap", "for developer tools", "AR POOL GAME", "Google Play Games", "Game Center", "Google Play", "App Store", "AR Pool Game"]


## Language audit: every button of the open pause menu must be on the screen (1 problem if one is not).
func _pause_fits(code: String, where: String) -> int:
	if _pause == null:
		return 0
	var vr := get_viewport().get_visible_rect().grow(1.0)
	for pb in _pause.find_children("*", "Button", true, false):
		var rr: Rect2 = (pb as Control).get_global_rect()
		if (pb as Control).is_visible_in_tree() and not vr.encloses(rr):
			print("  OFF SCREEN [%s/%s] the pause menu does not fit: %s ends at y %d" % [code, where, (pb as Button).text.substr(0, 30), rr.end.y])
			return 1
	return 0


## (tour) Is there a visible label showing exactly `text` on `root`?
func cbtn_text_on(root: Node, text: String) -> bool:
	for l in root.find_children("*", "Label", true, false):
		if (l as Label).is_visible_in_tree() and (l as Label).text == text:
			return true
	return false


## (tour, 26 Nov 2026) The two Place world cards fit inside the screen, under the title: as first seen, and with
## "Now: …" on the chosen card (the Place world button before a match). Returns the number of problems.
func _place_world_fits(tag: String) -> int:
	var bad := 0
	var keep: String = Game.world_ready
	for wr in ["", "studio"]:
		Game.world_ready = wr
		_stack.clear()
		go("place_world")
		await _wait(0.5)
		var pw := _screen as WorldScreens.PlaceWorldScreen
		if pw == null:
			bad += 1
			print("  PLACE WORLD [%s] the screen did not open" % tag)
			continue
		var cr: Rect2 = pw.cards_rect()
		var rr: Rect2 = pw.room_rect()
		var vp := get_viewport().get_visible_rect()
		var inside := cr.size.y > 0.0 and cr.position.y >= rr.position.y - 1.0 and cr.end.y <= minf(rr.end.y, vp.end.y) + 1.0 \
			and cr.position.x >= vp.position.x - 1.0 and cr.end.x <= vp.end.x + 1.0
		print("  place world [%s%s] cards y %d-%d, room %d-%d, screen %dx%d%s" % [tag, " now" if wr != "" else "", cr.position.y,
			cr.end.y, rr.position.y, rr.end.y, vp.size.x, vp.size.y, "" if inside else "  OFF SCREEN"])
		if not inside:
			bad += 1
	Game.world_ready = keep
	return bad


func _audit_text(code: String, where: String, root: Node = null) -> int:
	var bad := 0
	var latin := RegEx.create_from_string("[A-Za-z]{3,}")
	var vp := get_viewport().get_visible_rect()
	for n in (root if root else ui_root).find_children("*", "Control", true, false):
		var c := n as Control
		if not c.is_visible_in_tree() or not (c is Label or c is Button):
			continue
		var raw: String = c.get("text")
		if raw.strip_edges() == "" or c.modulate.a < 0.05:
			continue
		var shown := c.tr(raw) if c.auto_translate_mode != Node.AUTO_TRANSLATE_MODE_DISABLED else raw
		if code in ["ru", "uk", "el", "ja", "ko", "zh", "zh_TW", "ar", "he", "ur", "hi", "mr", "bn", "pa", "ta", "te", "th"] and c.auto_translate_mode != Node.AUTO_TRANSLATE_MODE_DISABLED:
			var rest := shown
			var okws := _AUDIT_OK + ["simulated"]
			# item names (translated since 30 Nov 2026; a few are the same word, e.g. "Apollo")
			for list in [Catalog.CUES, Catalog.TABLES, Catalog.BALLS, Catalog.SCENES]:
				okws.append_array(Catalog.names(list))
			okws.sort_custom(func(x, y): return x.length() > y.length())
			for okw in okws:
				rest = rest.replace(okw, "")
			if latin.search(rest):
				bad += 1
				print("  UNTRANSLATED [%s/%s] %s" % [code, where, shown.substr(0, 70)])
		var font := c.get_theme_font("font")
		var fs := c.get_theme_font_size("font_size")
		if c is Button:
			var sb := c.get_theme_stylebox("normal")
			var room := c.size.x - sb.get_margin(SIDE_LEFT) - sb.get_margin(SIDE_RIGHT)
			var w := font.get_string_size(shown, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
			if w > room + 2.0:
				bad += 1
				print("  TOO WIDE [%s/%s] button %.0f > %.0f px: %s" % [code, where, w, room, shown.substr(0, 50)])
		elif c is Label:
			var l := c as Label
			if l.autowrap_mode == TextServer.AUTOWRAP_OFF and not l.clip_text:
				var w2 := font.get_multiline_string_size(shown, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
				if w2 > l.size.x + 2.0:
					bad += 1
					print("  TOO WIDE [%s/%s] label %.0f > %.0f px: %s" % [code, where, w2, l.size.x, shown.substr(0, 50)])
			elif l.autowrap_mode != TextServer.AUTOWRAP_OFF and l.get_line_count() > l.get_visible_line_count() and l.max_lines_visible < 0:
				bad += 1
				print("  CUT OFF [%s/%s] label shows %d of %d lines: %s" % [code, where, l.get_visible_line_count(), l.get_line_count(), shown.substr(0, 50)])
		var r := c.get_global_rect()
		if r.position.x < -2.0 or r.end.x > vp.size.x + 2.0:   # sideways only: screens scroll up and down
			bad += 1
			print("  OFF SCREEN [%s/%s] %s" % [code, where, shown.substr(0, 50)])
	return bad


## Measuring (--only=perf --perf): first-time stalls along a player's first minutes, then the steady cost of
## every scene (aiming, the aim view, balls rolling). The software renderer of the test machine runs the shaders
## on the processor, so its milliseconds compare one scene / one change with another, not with a phone.
func _perf_tour(dir: String) -> void:
	var args := OS.get_cmdline_user_args()
	Game.set_s("ar_mode", "studio")
	Game.set_s("control_scheme", "pro_dial")
	var cold := not ("--warm-only" in args)
	if cold:
		FpsCounter.hitches.clear()
		var step := func(label: String, t: float) -> void:
			FpsCounter.phase = label
			await _wait(t)
		await step.call("menu", 2.0)
		go("menu")
		await step.call("menu", 1.5)
		start_match({"mode": "practice"})
		await step.call("practice start", 2.5)
		stage.set_view(Stage.View.AIM)
		await step.call("aim view", 1.5)
		game.fire(0.0, 1.0, Vector2.ZERO, 0.0)
		FpsCounter.phase = "break shot"
		var t_roll := 0.0
		while game.state == PoolGame.State.ROLLING and t_roll < 9.0:
			await _wait(0.1)
			t_roll += 0.1
		await step.call("after the break", 1.5)
		start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
		await step.call("vs cpu start", 2.5)
		if game.state == PoolGame.State.BALL_IN_HAND:
			game.confirm_cue_placement()
		if game.state == PoolGame.State.AIM:
			game.fire(PI * 0.5, 0.15, Vector2.ZERO, 0.0)     # a soft miss: the CPU's turn
		var t_ai := 0.0
		while t_ai < 12.0 and game and not (game.state == PoolGame.State.AIM and game.is_human_turn() and t_ai > 2.0):
			FpsCounter.phase = "cpu turn" if not game.is_human_turn() else "rolling"
			await _wait(0.1)
			t_ai += 0.1
		if game:
			game._finish(0, "Sank the 8!")
		await step.call("score screen", 3.0)
		quit_to("menu")
		await step.call("menu again", 1.0)
		for scr in ["packages", "gear", "chest"]:
			go(scr)
			await step.call("screen " + scr, 2.0)
		go("menu")
		await step.call("menu again", 1.0)
		var total := 0.0
		print("PERF hitches (frames over %d ms): %d" % [int(FpsCounter.HITCH_MS), FpsCounter.hitches.size()])
		for h in FpsCounter.hitches:
			total += float(h[0])
			print("PERF   %6.0f ms (usual %4.0f)  %s" % [float(h[0]), float(h[2]), h[1]])
		print("PERF hitch total %.0f ms" % total)
	# steady cost, scene by scene
	var only_scene := ""
	for a in args:
		if a.begins_with("--scene="):
			only_scene = a.substr(8)
	var measure := func(n: int) -> Dictionary:
		var r := {"ms": 0.0, "draws": 0.0, "objs": 0.0, "prims": 0.0, "proc": 0.0, "phys": 0.0}
		await get_tree().process_frame
		var t0 := Time.get_ticks_usec()
		for k in n:
			await get_tree().process_frame
			r["draws"] += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
			r["objs"] += Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)
			r["prims"] += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
			r["proc"] += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
			r["phys"] += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
		r["ms"] = (Time.get_ticks_usec() - t0) / 1000.0
		for k in r.keys():
			r[k] = float(r[k]) / n
		return r
	var frames := 20
	for a in args:
		if a.begins_with("--frames="):
			frames = int(a.substr(9))
	print("PERF scene            view     ms/frame  draws  objects  triangles  process ms  physics ms")
	var keep_scene: String = Game.get_s("scene")
	for e in Catalog.SCENES:
		if only_scene != "" and not (str(e["id"]) in only_scene.split(",")):
			continue
		Game.set_s("scene", e["id"])
		start_match({"mode": "practice"})
		hud.visible = not ("--no-hud" in args)
		await _wait(1.2)
		stage.set_view(Stage.View.OVERVIEW)
		await _wait(1.0)
		if "--census" in args:
			_census()
		# what-if switches, to see what each part of the picture costs (measuring only)
		for a in args:
			if a.begins_with("--x-floorsub="):
				var fpm3 := (stage.get("_floor") as MeshInstance3D).mesh as PlaneMesh
				fpm3.subdivide_width = int(a.substr(13))
				fpm3.subdivide_depth = int(a.substr(13))
			match a:
				"--x-nosun": (stage.get("_sun") as Light3D).shadow_enabled = false
				"--x-nospot": (stage.get("_key_light") as Light3D).shadow_enabled = false
				"--x-nolamp": (stage.get("_key_light") as Light3D).visible = false
				"--x-noglow": stage.env.glow_enabled = false
				"--x-nomsaa": get_viewport().msaa_3d = Viewport.MSAA_DISABLED
				"--x-pssm2": (stage.get("_sun") as DirectionalLight3D).directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
				"--x-ortho": (stage.get("_sun") as DirectionalLight3D).directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
				"--x-floorcast":
					(stage.get("_floor") as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
					(stage.get("_floor_far") as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
				"--x-farlit": (stage.get("_floor_far") as VisualInstance3D).layers = 1
				"--x-allshadows":
					TableView.debug_all_shadows = true
					stage.table_view.set("_built_key", "")
					stage.rebuild_table()
				"--x-onefloor":
					((stage.get("_floor") as MeshInstance3D).mesh as PlaneMesh).size = Vector2(18, 18)
					(stage.get("_floor_far") as Node3D).visible = false
				"--x-subdiv":
					var fpm := (stage.get("_floor") as MeshInstance3D).mesh as PlaneMesh
					fpm.size = Vector2(18, 18)
					fpm.subdivide_width = 60
					fpm.subdivide_depth = 60
					(stage.get("_floor_far") as Node3D).visible = false
				"--x-subnear":
					var fpm2 := (stage.get("_floor") as MeshInstance3D).mesh as PlaneMesh
					fpm2.subdivide_width = 40
					fpm2.subdivide_depth = 40
				"--x-nofar":
					(stage.get("_floor_far") as Node3D).visible = false
				"--x-noprio":
					(stage.get("_floor") as GeometryInstance3D).material_override.render_priority = 0
					var dm = (stage.get("_dome") as GeometryInstance3D).material_override
					if dm:
						dm.render_priority = 0
		var rows := []
		rows.append(["overview", await measure.call(frames)])
		stage.set_view(Stage.View.AIM)
		await _wait(1.2)
		rows.append(["aim", await measure.call(frames)])
		stage.set_view(Stage.View.OVERVIEW)
		await _wait(1.0)
		game.fire(0.0, 1.0, Vector2.ZERO, 0.0)
		rows.append(["rolling", await measure.call(frames)])
		for rw in rows:
			var m: Dictionary = rw[1]
			print("PERF %-16s %-8s %8.1f %6.0f %8.0f %10.0f %10.2f %10.2f" % [e["id"], rw[0], m["ms"], m["draws"], m["objs"], m["prims"], m["proc"], m["phys"]])
		if "--shots" in args:
			# the same pictures before and after a change (compare them pixel by pixel): no HUD, no counter,
			# no breathing cue, the camera parked
			Game.settings["fps_counter"] = false     # (not saved: the counter comes back after the tour)
			Game.settings_changed.emit("fps_counter")
			Game.set_s("reduced_motion", true)
			hud.visible = false
			while game.state == PoolGame.State.ROLLING:
				game.fast_forward()
				await _wait(0.2)
			seed(4242)     # the same rack every time
			game.reset_rack()
			await _wait(0.5)
			var views := [["over", 42.0, 2.9, 0.6], ["low", 9.0, 2.9, 2.2], ["aim", -1.0, 0.0, 0.0]]
			for v in views:
				if float(v[1]) < 0.0:
					stage.reset_manual()
					stage.set_view(Stage.View.AIM)
				else:
					stage.set("_manual", true)
					stage.set("_want_pitch", deg_to_rad(float(v[1])))
					stage.set("_want_dist", float(v[2]))
					stage.set("_want_yaw", float(v[3]))
					stage.set("_want_target", Vector3.ZERO)
				stage.call("_snap_orbit")
				await _wait(0.6)
				stage.call("_snap_orbit")
				await _shot(dir, "perf_%s_%s" % [e["id"], v[0]])
			stage.reset_manual()
			Game.set_s("reduced_motion", false)
	Game.set_s("scene", keep_scene)
	_end_match()
	Game.set_s("ar_mode", "auto")
	Game.set_s("control_scheme", "slingshot")


## Everything 3D that is drawn: how many objects of each kind, and how many of them cast shadows.
func _census() -> void:
	var groups := {}
	for n in stage.find_children("*", "GeometryInstance3D", true, false):
		var gi := n as GeometryInstance3D
		if not gi.is_visible_in_tree():
			continue
		var key := "%s/%s" % [gi.get_parent().get_class() if gi.get_parent() else "", gi.get_class()]
		if gi is MeshInstance3D and (gi as MeshInstance3D).mesh:
			key += " " + (gi as MeshInstance3D).mesh.get_class()
		var e: Array = groups.get(key, [0, 0, 0])
		e[0] += 1
		if gi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			e[1] += 1
		if gi is MeshInstance3D and (gi as MeshInstance3D).mesh:
			e[2] += (gi as MeshInstance3D).mesh.get_surface_count()
		groups[key] = e
	var total := [0, 0, 0]
	for k in groups.keys():
		print("CENSUS %-60s %4d shown  %4d cast shadows  %4d surfaces" % [k, groups[k][0], groups[k][1], groups[k][2]])
		for i in 3:
			total[i] += groups[k][i]
	print("CENSUS total %d shown, %d cast shadows, %d surfaces" % total)


## Is a button with this (untranslated) text showing anywhere under root?
func mbtn_text(root: Node, txt: String) -> bool:
	if root == null:
		return false
	for n in root.find_children("*", "Button", true, false):
		if (n as Button).text == txt and (n as Control).is_visible_in_tree():
			return true
	return false


func _shot(dir: String, name: String) -> void:
	if "--noshots" in OS.get_cmdline_user_args() or DisplayServer.get_name() == "headless":
		return
	await get_tree().process_frame
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(dir.path_join(name + ".png"))
	print("TOUR shot ", name, " ", img.get_size())


func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout


# ================================================================== store screenshots (v1.1.15)
## Twenty pictures for Google Play and the App Store, drawn by the game itself: `--only=store [--shots=01,05]`, run
## once per size (--resolution 2560x1440 Google Play, 2868x1320 iPhone 6.9", 2752x2064 iPad 13"). The game is
## shown as a store build shows it (no developer tools), with a player who owns the gear in the pictures.
func _store_shots(dir: String) -> void:
	var only: Array = []
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots="):
			only = Array(a.substr(8).split(","))
		elif a.begins_with("--pick="):
			_store_pick = Array(a.substr(7).split("__"))
	var keep := _store_begin()
	# (26 Nov 2026, evening) Randy: "the images dont show the updated breaks". Racks a and b were made before the
	# 17 Nov break fix. --laycands=yaw,yaw,... breaks the rack once per aim with today's physics and writes every
	# result to <dir>/lay_cands.json (no pictures), so the best-spread tables can be picked into the --lays file.
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--laycands="):
			var cands := {}
			for ys in a.substr(11).split(","):
				var lay := await _store_break_layout(float(ys))
				cands[ys] = _store_lay_to(lay)
				print("STORE laycand %s: %d balls on, cue ball %s" % [ys, lay.size(), "on" if lay.has(0) else "POTTED"])
			var cf := FileAccess.open(dir.path_join("lay_cands.json"), FileAccess.WRITE)
			cf.store_string(JSON.stringify(cands))
			cf.close()
			only = ["none"]
	# two real breaks give the mid-game tables
	var lay_a := {}
	var lay_b := {}
	var need_layouts := only.is_empty()
	for sid in only:
		need_layouts = need_layouts or not (sid in ["02", "12", "13", "15", "16", "18", "19", "20", "24", "32", "40"])
	if need_layouts:
		# the two broken racks: kept in a file (--lays=path) so every picture size gets the same tables
		var lay_path := ""
		for a in OS.get_cmdline_user_args():
			if a.begins_with("--lays="):
				lay_path = a.substr(7)
		var saved: Variant = null
		if lay_path != "" and FileAccess.file_exists(lay_path):
			saved = JSON.parse_string(FileAccess.get_file_as_string(lay_path))
		if saved is Dictionary:
			lay_a = _store_lay_from(saved["a"])
			lay_b = _store_lay_from(saved["b"])
		else:
			lay_a = await _store_break_layout(0.0)
			lay_b = await _store_break_layout(0.012)
		# (26 Nov 2026) two more broken racks for the action pictures, kept in the same file
		var have_cd: bool = saved is Dictionary and (saved as Dictionary).has("c")
		if have_cd:
			_store_lays["c"] = _store_lay_from(saved["c"])
			_store_lays["d"] = _store_lay_from(saved["d"])
		else:
			_store_lays["c"] = await _store_break_layout(-0.009)
			_store_lays["d"] = await _store_break_layout(0.021)
		if lay_path != "" and not have_cd:
			var f := FileAccess.open(lay_path, FileAccess.WRITE)
			f.store_string(JSON.stringify({"a": _store_lay_to(lay_a), "b": _store_lay_to(lay_b),
				"c": _store_lay_to(_store_lays["c"]), "d": _store_lay_to(_store_lays["d"])}))
			f.close()
		_store_lays["a"] = lay_a
		_store_lays["b"] = lay_b
	var shots := ["01", "02", "03", "04", "05", "06", "07", "08", "09", "10", "11", "12", "13", "14", "15", "16", "17", "18", "19", "20"]
	for k in range(21, 81):
		shots.append(str(k))      # (26 Nov 2026) the 30 action pictures, the game's buttons showing; 51-80 (28 Nov)
	for id in shots:
		if not only.is_empty() and not (id in only):
			continue
		await _store_one(dir, id, lay_a, lay_b)
	_store_end(keep)
	print("STORE done")


## The game as a store build shows it, with a player who owns every cue, table, ball set and scene (the store tours).
## Returns what to put back afterwards (_store_end).
func _store_begin() -> Dictionary:
	var keep := {"prog": Game.progress.duplicate(true), "stats": Game.stats.duplicate(true), "gear": {},
		"scheme": Game.get_s("control_scheme")}
	for gk in Game.GEAR_KEYS.values():
		keep["gear"][gk] = Game.get_s(gk)
	var owned: Array = []
	for kind in Game.GEAR_KEYS.keys():
		for e in Catalog.kind_list(kind):
			owned.append(kind + ":" + str(e["id"]))
	Game.progress = {"xp": XP.total_for(27) + 140, "owned": owned, "packages": [], "pk_time": {}, "chest_at": 0,
		"chest_from": 0, "chest_cut": false, "matches": 64, "curve": 2, "tutorial": true}
	Game.stats = {"shots": 1840, "pots": 690, "games": 64, "wins_vs_ai": [9, 14, 6], "games_vs_ai": [10, 21, 13]}
	Game.pretend_store = true
	Game.settings_changed.emit("fps_counter")
	Game.set_s("ar_mode", "studio")
	Game.set_s("control_scheme", "pro_dial")     # (the only cue control players have)
	Game.set_s("surface", "floor")
	Game.progress_changed.emit()
	return keep


func _store_end(keep: Dictionary) -> void:
	_end_match()
	stage.reset_manual()
	Game.pretend_store = false
	Game.progress = keep["prog"]
	Game.stats = keep["stats"]
	for gk in (keep["gear"] as Dictionary).keys():
		Game.set_s(gk, keep["gear"][gk])
	Game.set_s("control_scheme", keep["scheme"])
	Game.set_s("ar_mode", "auto")
	Game.progress_changed.emit()
	_stack.clear()
	go("menu")


# ------------------------------------------------------------------ every table in every scene (27 Nov 2026)
# Randy: "please create a nice way to re-create every scene there with each table and each background en bulk fast yet
# perfect and give me a new screenshot lineup" (he chose: all 273, then pick). One run draws every table (21) in every
# scene (13) the same way: the showcase look (a mid-game table from a real break with today's physics, the cue lined up
# on a pot, no buttons), the camera where that scene looks best (COMBO_CAM). Scenes are the outer loop, so each scene's
# shaders are compiled once.
#   --only=combos [--scenes=a,b] [--tables=a,b] [--lays=<json>] [--lay=a|b|c|d] [--cue=<id>] [--balls=<id>]
#   [--resume] (skip pictures already in the folder)   [--sweep] (each scene from 8 sides, first table only)
# Files: combo_<scene>__<table>.png. Run at any size: 1280x720 for the gallery, the store sizes for the picks.
const COMBO_CAM := {
	# scene: [yaw, pitch°, distance m, look-at height m] (the showcase pictures' cameras; lounge, neon, sunset, skyline and
	# synth chosen from --sweep on 27 Nov: synth looks down the table into its sun)
	"lounge": [0.785, 18.0, 2.5, -0.1], "neon": [0.785, 18.0, 2.5, -0.1], "sunset": [0.785, 18.0, 2.5, -0.1],
	"desert": [-0.785, 12.0, 2.7, -0.1], "grove": [0.785, 18.0, 2.5, -0.1], "aurora": [2.356, 18.0, 2.5, -0.1],
	"reef": [0.785, 18.0, 2.5, -0.1], "skyline": [0.785, 18.0, 2.5, -0.1], "temple": [2.356, 18.0, 2.5, -0.1],
	"cavern": [-2.356, 18.0, 2.5, -0.1], "forge": [1.571, 18.0, 2.5, -0.1], "synth": [-1.571, 18.0, 2.5, -0.1],
	"orbit": [0.785, 18.0, 2.5, -0.1],
}


func _store_combos(dir: String) -> void:
	var scenes: Array = []
	var tables: Array = []
	for e in Catalog.SCENES:
		scenes.append(str(e["id"]))
	for e in Catalog.TABLES:
		tables.append(str(e["id"]))
	var lay_key := "a"
	var cue := "cue_emerald_classic"
	var balls := "balls"
	var lay_path := ""
	var resume := false
	var sweep := false
	var pairs: Array = []      # --pairs=scene__table,...: exactly these (the picks from the gallery), in this order
	var cam_over: Array = []
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--pairs="):
			pairs = Array(a.substr(8).split(","))
		elif a.begins_with("--scenes="):
			scenes = Array(a.substr(9).split(","))
		elif a.begins_with("--tables="):
			tables = Array(a.substr(9).split(","))
		elif a.begins_with("--lay="):
			lay_key = a.substr(6)
		elif a.begins_with("--lays="):
			lay_path = a.substr(7)
		elif a.begins_with("--cue="):
			cue = a.substr(6)
		elif a.begins_with("--balls="):
			balls = a.substr(8)
		elif a == "--resume":
			resume = true
		elif a == "--sweep":
			sweep = true
		elif a.begins_with("--cam="):      # yaw,pitch°,distance,height: this camera instead of the scene's (1 Dec 2026)
			var cv := a.substr(6).split(",")
			if cv.size() == 4:
				cam_over = [float(cv[0]), float(cv[1]), float(cv[2]), float(cv[3])]
	var keep := _store_begin()
	var lay := {}
	if lay_path != "" and FileAccess.file_exists(lay_path):
		var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(lay_path))
		if saved is Dictionary and (saved as Dictionary).has(lay_key):
			lay = _store_lay_from(saved[lay_key])
	if lay.is_empty():
		lay = await _store_break_layout(0.0)
	var made := 0
	var t_all := Time.get_ticks_msec()
	var todo: Array = []
	if not pairs.is_empty():
		for p in pairs:
			var two := str(p).split("__")
			if two.size() == 2:
				todo.append([two[0], two[1]])
	else:
		for sc in scenes:
			for tb in (tables.slice(0, 1) if sweep else tables):
				todo.append([sc, tb])
	for st in todo:
		var sc: String = st[0]
		var tb: String = st[1]
		var cam: Array = cam_over if not cam_over.is_empty() else COMBO_CAM.get(sc, [0.785, 18.0, 2.5, -0.1])
		var name := "combo_%s__%s" % [sc, tb]
		if resume and FileAccess.file_exists(dir.path_join(name + ".png")):
			continue
		var t0 := Time.get_ticks_msec()
		_store_gear(sc, tb, cue, balls)
		await _store_versus(lay)
		hud.visible = false
		var yaws: Array = [float(cam[0])]
		if sweep:
			yaws = []
			for k in 8:
				yaws.append(-PI + k * PI / 4.0)
		for y in yaws:
			_store_cam(Vector3(0, float(cam[3]), 0), float(cam[2]), float(cam[1]), float(y))
			await _wait(1.2 if sweep else 2.5)
			stage.call("_snap_orbit")
			await _wait(0.3)
			await _shot(dir, ("sweep_%s_%+.2f" % [sc, y]) if sweep else name)
		hud.visible = true
		stage.reset_manual()
		made += 1
		print("COMBO %s %s %.1f s" % [sc, tb, (Time.get_ticks_msec() - t0) / 1000.0])
	_store_end(keep)
	print("COMBOS done: %d pictures in %.0f s" % [made, (Time.get_ticks_msec() - t_all) / 1000.0])


func _store_gear(scene: String, table: String, cue: String, balls: String) -> void:
	if _store_pick.size() == 2:
		scene = str(_store_pick[0])
		table = str(_store_pick[1])
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--storecue="):
			cue = a.substr(11)      # (29 Nov 2026) another cue in the picture (Randy: Magma Core on upload 03)
	Game.set_s("scene", scene)
	Game.set_s("table_style", table)
	Game.set_s("cue_skin", cue)
	Game.set_s("ball_set", balls)


## Where a real break leaves the balls (number -> table point; the potted ones are left out).
func _store_break_layout(yaw: float) -> Dictionary:
	_end_match()
	start_match({"mode": "practice"})
	await _wait(0.6)
	game.fire(yaw, 0.95, Vector2.ZERO, 0.0)
	await _wait(0.4)
	game.fast_forward()
	var t0 := Time.get_ticks_msec()
	while game.state != PoolGame.State.AIM and Time.get_ticks_msec() - t0 < 120000:
		await _wait(0.2)
	var lay := {}
	for i in game.sim.n:
		if game.sim.st[i] != PoolSim.ST_POCKETED:
			lay[int(game.sim.num[i])] = game.sim.pos[i]
	_end_match()
	return lay


func _opaque_count(img: Image) -> int:
	var n := 0
	for y in range(0, img.get_height(), 4):
		for x in range(0, img.get_width(), 4):
			if img.get_pixel(x, y).a > 0.5:
				n += 1
	return n


func _store_lay_to(lay: Dictionary) -> Dictionary:
	var out := {}
	for k in lay:
		out[str(k)] = [lay[k].x, lay[k].y]
	return out


func _store_lay_from(d: Dictionary) -> Dictionary:
	var out := {}
	for k in d:
		out[int(k)] = Vector2(float(d[k][0]), float(d[k][1]))
	return out


func _store_place(layout: Dictionary) -> void:
	var sim := game.sim
	for i in sim.n:
		var nb: int = sim.num[i]
		sim.vel[i] = Vector2.ZERO
		sim.spin[i] = Vector3.ZERO
		sim.hz[i] = 0.0
		sim.vz[i] = 0.0
		sim.pocket_of[i] = -1
		if layout.has(nb):
			sim.st[i] = PoolSim.ST_REST
			sim.pos[i] = layout[nb]
			game.views[i].visible = true
			game.views[i].scale = Vector3.ONE
			game.views[i].place(sim.pos[i])
		else:
			sim.st[i] = PoolSim.ST_POCKETED
			game.views[i].visible = false


## Nothing in the way between a and b (other than the balls in skip)?
func _store_clear(a: Vector2, b: Vector2, skip: Array) -> bool:
	var sim := game.sim
	for j in sim.n:
		if j in skip or sim.st[j] == PoolSim.ST_POCKETED:
			continue
		var p: Vector2 = sim.pos[j]
		var ab := b - a
		var t := clampf((p - a).dot(ab) / maxf(ab.length_squared(), 1e-9), 0.0, 1.0)
		if (a + ab * t).distance_to(p) < 2.05 * sim.R:
			return false
	return true


## The easiest clear pot for a group (0 solids, 1 stripes, -1 any): [ball number, cue yaw] or [-1, yaw now].
func _store_best(group: int) -> Array:
	var sim := game.sim
	var ci := game.cue_index()
	var c := game.cue_ball_pos()
	var best := [-1, game.control.yaw, INF]
	for i in sim.n:
		var nb: int = sim.num[i]
		if sim.st[i] == PoolSim.ST_POCKETED or nb == 0 or nb == 8:
			continue
		if group >= 0 and (nb < 8) != (group == 0):
			continue
		var o: Vector2 = sim.pos[i]
		for pk in sim.table.pockets:
			var mouth: Vector2 = pk["mid"]
			var d := (mouth - o).normalized()
			var ghost := o - d * 2.0 * sim.R
			var shot := ghost - c
			var cut := absf(shot.angle_to(d))
			if cut > deg_to_rad(42.0) or shot.length() < 0.3 or shot.length() > 1.5:
				continue
			if not _store_clear(c, ghost, [i, ci]) or not _store_clear(o, mouth, [i, ci]):
				continue
			var score := cut + 0.2 * shot.length()
			if score < best[2]:
				best = [nb, shot.angle(), score]
	return best


## Puts the white ball where a player would like it: a clear, gentle cut (about 0.6 m) on one of the group's balls,
## preferring a ball near the middle of the table. Returns the cue yaw, or NAN when nothing fits.
func _store_line_up(group: int) -> float:
	_sl_ball = -1
	var sim := game.sim
	var ci := game.cue_index()
	var g: TableGeom = sim.table
	var best_score := INF
	var best_pos := Vector2.ZERO
	var best_yaw := NAN
	for i in sim.n:
		var nb: int = sim.num[i]
		if sim.st[i] == PoolSim.ST_POCKETED or nb == 0 or nb == 8 or (group >= 0 and (nb < 8) != (group == 0)):
			continue
		var o: Vector2 = sim.pos[i]
		for pk in g.pockets:
			var mouth: Vector2 = pk["mid"]
			if o.distance_to(mouth) > 1.1 or not _store_clear(o, mouth, [i, ci]):
				continue
			var d := (mouth - o).normalized()
			var ghost := o - d * 2.0 * sim.R
			for cut_deg in [12.0, -12.0, 20.0, -20.0, 5.0, -5.0, 28.0, -28.0]:
				var back := (-d).rotated(deg_to_rad(cut_deg))
				var c := ghost + back * 0.62
				if absf(c.x) > g.a - 0.12 or absf(c.y) > g.b - 0.12:
					continue
				var free := true
				for j in sim.n:
					if j != ci and sim.st[j] != PoolSim.ST_POCKETED and sim.pos[j].distance_to(c) < 3.0 * sim.R:
						free = false
				if not free or not _store_clear(c, ghost, [i, ci]):
					continue
				var score := o.length() + absf(cut_deg) * 0.01
				if score < best_score:
					best_score = score
					best_pos = c
					best_yaw = (ghost - c).angle()
					_sl_ball = i
					_sl_mouth = mouth
	if not is_nan(best_yaw):
		sim.pos[ci] = best_pos
		sim.st[ci] = PoolSim.ST_REST
		game.views[ci].visible = true
		game.views[ci].place(best_pos)
	return best_yaw


## A match against the CPU in the middle of the game: the balls where a real break left them, the player on solids,
## the cue on the easiest pot.
func _store_versus(layout: Dictionary, group := 0) -> void:
	_end_match()
	start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
	await _wait(0.8)
	_store_place(layout)
	game.call("_set_break", false)
	game.rules.is_break = false
	game.rules.ball_in_hand = false
	game.rules.groups = [group, 1 - group]
	game.groups_set.emit()
	var yaw := _store_line_up(group)
	game.call("_start_turn")
	await _wait(0.3)
	if is_nan(yaw):
		yaw = float(_store_best(group)[1])
	game.control.reset_for_turn(yaw)


## The game's own camera, put where a photographer would stand: target in table space (metres, y up from the cloth).
func _store_cam(target: Vector3, dist: float, pitch_deg: float, yaw: float) -> void:
	stage.set("_idle_spin", false)
	stage.set("_manual", true)
	stage.set("_want_target", stage.table_root.to_global(target))
	stage.set("_want_dist", dist)
	stage.set("_want_pitch", deg_to_rad(pitch_deg))
	stage.set("_want_yaw", yaw)
	stage.call("_snap_orbit")


## One table, lit and staged for a showcase picture (no buttons): a mid-game table, the cue lined up on a pot.
func _store_showcase(dir: String, id: String, gear: Array, layout: Dictionary, cam: Array) -> void:
	_store_gear(gear[0], gear[1], gear[2], gear[3])
	await _store_versus(layout)
	hud.visible = false
	if "--sweep" in OS.get_cmdline_user_args():
		# composing: the same table from eight sides
		for k in 8:
			_store_cam(cam[0], cam[1], cam[2], -PI + k * PI / 4.0)
			await _wait(1.0)
			await _shot(dir, "sweep_%s_%d" % [id, k])
		hud.visible = true
		stage.reset_manual()
		return
	if _store_pick.size() == 2 and COMBO_CAM.has(str(_store_pick[0])):
		var cc: Array = COMBO_CAM[str(_store_pick[0])]
		cam = [Vector3(0, float(cc[3]), 0), float(cc[2]), float(cc[1]), float(cc[0])]
	_store_cam(cam[0], cam[1], cam[2], cam[3])
	await _wait(2.5)
	stage.call("_snap_orbit")
	await _wait(0.3)
	await _shot(dir, "store_" + id)
	hud.visible = true
	stage.reset_manual()


func _store_one(dir: String, id: String, lay_a: Dictionary, lay_b: Dictionary) -> void:
	match id:
		"01":
			# the hero: aiming on a mid-game table, buttons and all
			# (--scene01=, --lay01=b, --cam01=pitch,dist try other looks)
			var scene01 := "skyline"
			var lay01 := lay_b
			var cam01 := [27.0, 1.3]
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--scene01="):
					scene01 = a.substr(10)
				elif a == "--lay01=a":
					lay01 = lay_a
				elif a.begins_with("--cam01="):
					var parts := a.substr(8).split(",")
					cam01 = [float(parts[0]), float(parts[1])]
			_store_gear(scene01, "emerald", "cue_galaxy", "balls")
			await _store_versus(lay01)
			game.guide_override = 0      # the game's own aim: the cue stick alone, no line (28 Nov 2026)
			game.call("_apply_assist")
			stage.set_view(Stage.View.AIM)
			await _wait(3.0)
			stage.call("_snap_orbit")
			# the aiming view, lifted a little so more of the table shows
			stage.set("_idle_spin", false)
			stage.set("_manual", true)
			stage.set("_want_pitch", deg_to_rad(float(cam01[0])))
			stage.set("_want_dist", float(cam01[1]))
			stage.call("_snap_orbit")
			await _wait(0.5)
			await _shot(dir, "store_01")
			stage.reset_manual()
		"02":
			# the break, frozen as the rack explodes
			_store_gear("skyline", "emerald", "cue_emerald_classic", "balls")
			_end_match()
			start_match({"mode": "practice"})
			# (26 Nov 2026) the break now starts by placing the cue ball (Round 38): the tour confirms it, which turns
			# the view to the aim view, so the camera is set after the stroke, as the action pictures' break does
			await _wait(2.5)
			hud.visible = false
			var foot := Rack.foot_spot(game.sim)
			var start_pos := {}
			for i in game.sim.n:
				start_pos[i] = game.sim.pos[i]
			# frozen once enough balls have left their places (--freeze02=balls,metres)
			var fz := [10, 0.1]
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--freeze02="):
					var parts := a.substr(11).split(",")
					fz = [int(parts[0]), float(parts[1])]
			game.fire(0.0, 0.95, Vector2.ZERO, 0.0)
			_store_cam(Vector3(foot.x + 0.05, 0.02, foot.y), 0.95, 13.0, 0.25)
			hud.visible = false
			var t0 := Time.get_ticks_msec()
			while Time.get_ticks_msec() - t0 < 60000:
				await get_tree().physics_frame
				var moved := 0
				for i in game.sim.n:
					if game.sim.num[i] != 0 and game.sim.pos[i].distance_to(start_pos[i]) > float(fz[1]):
						moved += 1
				if moved >= int(fz[0]):
					break
			game.process_mode = Node.PROCESS_MODE_DISABLED
			await _wait(0.5)
			await _shot(dir, "store_02")
			game.process_mode = Node.PROCESS_MODE_INHERIT
			hud.visible = true
			stage.reset_manual()
		"03":
			await _store_showcase(dir, id, ["orbit", "galaxy", "cue_galaxy", "planets"], lay_b, [Vector3(0, -0.1, 0), 2.5, 18.0, 0.785])
		"04":
			await _store_showcase(dir, id, ["forge", "dragon", "cue_dragon_b", "molten"], lay_a, [Vector3(0, -0.1, 0), 2.5, 18.0, 1.571])
		"05":
			await _store_showcase(dir, id, ["aurora", "ice", "cue_dragon_c", "snowglobe"], lay_b, [Vector3(0, -0.1, 0), 2.5, 18.0, 2.356])
		"06":
			await _store_showcase(dir, id, ["reef", "sea", "cue_trident", "abyss"], lay_a, [Vector3(0, -0.1, 0), 2.5, 18.0, 0.785])
		"07":
			await _store_showcase(dir, id, ["temple", "sakura", "cue_seraph", "opal"], lay_b, [Vector3(0, -0.1, 0), 2.5, 18.0, 2.356])
		"08":
			await _store_showcase(dir, id, ["desert", "gold", "cue_pharaoh_c", "gold_enamel"], lay_a, [Vector3(0, -0.1, 0), 2.7, 12.0, -0.785])
		"09":
			await _store_showcase(dir, id, ["cavern", "holo", "cue_crystal_c", "gemstone"], lay_b, [Vector3(0, -0.1, 0), 2.5, 18.0, -2.356])
		"10":
			await _store_showcase(dir, id, ["grove", "walnut", "cue_rosewood", "vintage"], lay_a, [Vector3(0, -0.1, 0), 2.5, 18.0, 0.785])
		"11":
			# a legendary cue, close: the stick lined up on the white ball
			var cue_list := ["cue_dragon_c"]
			var scene11 := "sunset"
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--scene11="):
					scene11 = a.substr(10)
				if a.begins_with("--cues="):
					cue_list = Array(a.substr(7).split(","))
			for cue_id in cue_list:
				_store_gear(scene11, "emerald", cue_id, "balls")
				await _store_versus(lay_a)
				hud.visible = false
				await _wait(0.5)
				var cx: Transform3D = game.cue_view.global_transform
				var d := -cx.basis.z.normalized()
				var perp := Vector3(-d.z, 0.0, d.x)
				# behind the stick and a little to the side: the butt big in front (--cam11=side,back,dist,pitch,along)
				var c := [0.5, 0.85, 0.5, 16.0, 0.75]
				for a in OS.get_cmdline_user_args():
					if a.begins_with("--cam11="):
						var parts := a.substr(8).split(",")
						for k in mini(parts.size(), c.size()):
							c[k] = float(parts[k])
				var off := (perp * float(c[0]) - d * float(c[1])).normalized()
				stage.set("_idle_spin", false)
				stage.set("_manual", true)
				stage.set("_want_target", cx * Vector3(0.0, 0.0, float(c[4])))
				stage.set("_want_dist", float(c[2]))
				stage.set("_want_pitch", deg_to_rad(float(c[3])))
				stage.set("_want_yaw", atan2(off.x, off.z))
				stage.call("_snap_orbit")
				await _wait(2.0)
				await _shot(dir, "store_11" + ("" if cue_list.size() == 1 else "_" + cue_id))
				hud.visible = true
				stage.reset_manual()
		"12", "13":
			# a ball set, close (--sweep tries many sets for 12; --balls12=a,b picks)
			var sets := ["lavalamp" if id == "12" else "galaxy"]
			if "--sweep" in OS.get_cmdline_user_args() and id == "12":
				sets = ["lavalamp", "fireworks", "galaxy", "planets", "molten", "snowglobe", "chrome", "opal", "gemstone", "hologram", "disco", "cathedral", "scales", "kintsugi"]
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--balls" + id + "="):
					sets = Array(a.substr(10).split(","))
			for bs in sets:
				await _store_balls(dir, id, str(bs), sets.size() > 1)
		"14":
			# spin and a raised cue: backspin, the dot low on the spin pad
			_store_gear("forge", "crimson", "cue_lava", "balls")
			await _store_versus(lay_b, 1)      # stripes: a different shot from the hero's
			game.guide_override = 0      # the game's own aim: the cue stick alone, no line (28 Nov 2026)
			game.call("_apply_assist")
			game.control.offset = Vector2(0.0, -0.32)
			(hud.get("_spin") as Widgets.SpinPad).set_spin(game.control.offset)
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--elev14="):
					# (29 Nov 2026) the stick raised for the picture, in degrees (Randy: 20 and 30)
					game.control.elevation = float(a.substr(9))
					(hud.get("_elev") as Widgets.ElevationSlider).set_value(game.control.elevation)
			stage.set_view(Stage.View.AIM)
			await _wait(3.0)
			stage.call("_snap_orbit")
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--cam14="):
					# (29 Nov 2026) --cam14=angle,dist,pitch[,back,height]: the camera turned `angle` degrees off the line of
					# aim (0 behind the stick, 90 from the side), so a raised stick shows its slope instead of end-on
					var c14 := a.substr(8).split(",")
					var aim14 := Vector2.from_angle(game.control.yaw)
					var back14 := float(c14[3]) if c14.size() > 3 else 0.45
					var up14 := float(c14[4]) if c14.size() > 4 else 0.0
					_store_cam_along(game.cue_ball_pos() - aim14 * back14, aim14.rotated(deg_to_rad(float(c14[0]))), float(c14[1]), float(c14[2]), up14)
			await _wait(0.5)
			await _shot(dir, "store_14")
		"15":
			# Place your world: in front of you with the camera, or in its own world (as on a phone with AR)
			_end_match()
			_store_gear("aurora", "ice", "cue_dragon_c", "snowglobe")
			_stack.clear()
			go("menu")
			await _wait(0.8)
			Game.world_ready = ""
			var sim_was: bool = stage.arcore.simulate
			stage.arcore.simulate = true
			go("place_world")
			await _wait(2.0)
			await _shot(dir, "store_15")
			stage.arcore.simulate = sim_was
			Game.world_ready = "studio"
			_stack.clear()
			go("menu")
		"16":
			# a legendary package opening (the Phoenix cue; --revealcue=<cue id> for another legendary cue, 28 Nov 2026)
			_end_match()
			_store_gear("forge", "dragon", "cue_dragon_b", "molten")
			var rcue := "cue_phoenix"
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--revealcue="):
					rcue = arg.substr(12)
			Game.progress["owned"] = (Game.progress["owned"] as Array).filter(func(o): return o != "cue:" + rcue)
			Game.progress["packages"] = [105]
			Game.progress_changed.emit()
			_stack.clear()
			go("menu")
			await _wait(1.0)
			go("packages")
			await _wait(1.4)
			_screen.call("_open", false, false)
			await _wait(2.2)
			await _shot(dir, "store_16")
			for n in _screen.find_children("*", "", true, false):
				if n is RewardScreens.Reveal:
					n.closed.emit(false)
					n.queue_free()
			Game.progress["packages"] = []
			if not (("cue:" + rcue) in Game.progress["owned"]):
				(Game.progress["owned"] as Array).append("cue:" + rcue)
			_stack.clear()
			go("menu")
			await _wait(0.5)
		"17":
			# a win against the CPU that takes the player up a level
			_store_gear("synth", "neon", "cue_neon", "balls")
			await _store_versus(lay_a)
			var tk := XP.Tracker.new()
			for i in 3:
				tk.shot(1)
				tk.shot(1)
				tk.turn_over()
			tk.shot(2)
			tk.shot(0, true)
			tk.won = true
			var xs: Dictionary = tk.summary("cpu")
			var x_from := XP.total_for(28) - 40
			_results = Overlays.Results.new(self, {"mode": "versus", "winner": 0, "winner_name": Game.player_name(0), "reason": "Sank the 8!", "shots": 19,
				"vs_ai": true, "ai_level": 1, "xp": xs, "gain": {"from": 27, "to": 28, "xp_from": x_from, "xp_to": x_from + 40 + 60}})
			overlay_host.add_child(_results)
			await _wait(5.0)
			await _shot(dir, "store_17")
			_results.queue_free()
			_results = null
			_end_match()
		"18":
			_end_match()
			_store_gear("cavern", "holo", "cue_crystal_c", "gemstone")
			_stack.clear()
			go("menu")
			await _wait(0.8)
			go("gear")
			await _wait(1.2)
			await _shot(dir, "store_18")
			_stack.clear()
			go("menu")
		"19":
			_end_match()
			_store_gear("synth", "neon", "cue_neon", "balls")
			# two packages ready to open in the corner, beside the ready XP chest (v1.1.15: the tile is labelled)
			Game.progress["packages"] = [26, 27]
			Game.progress["pk_time"] = {}
			Game.progress_changed.emit()
			_stack.clear()
			go("menu")
			await _wait(3.0)
			await _shot(dir, "store_19")
			Game.progress["packages"] = []
			Game.progress_changed.emit()
		"20":
			# the tutorial: an objective on the table, the ball it's about ringed in gold
			_end_match()
			_store_gear("lounge", "emerald", "cue_emerald_classic", "balls")
			start_match({"mode": "practice", "tutorial": TUTORIAL_VERSION})
			await _wait(1.5)
			var tut: Tutorial = hud.get_node_or_null("Tutorial")
			# (22 Nov: the game's tutorial is the mini match with a coach: its last objective, the 8, ringed in gold)
			tut.step = maxi(0, (Tutorial.VERSIONS[TUTORIAL_VERSION]["steps"] as Array).find("eight"))
			tut.phase = 0
			tut.call("_begin_step")
			await _wait(2.5)
			await _shot(dir, "store_20")
			_end_match()
		_:
			if STORE_ACTION.has(id):
				await _store_action(dir, id)


# ------------------------------------------------------------------ the 30 action pictures (26 Nov 2026)
# Randy: "please create 30 more action screen shots, gui visible, scenes etc". Mid-match moments with the game's
# buttons showing: the stick striking, balls on their way to a pocket, a ball dropping (its card in the pot feed), the
# break, placing the cue ball, the top view, spin. Every scene, and tables / cues / ball sets from across the levels.
# kind, scene, table, cue, ball set, layout (a-d, the broken racks), group (0 solids, 1 stripes), camera
const STORE_ACTION := {
	"21": ["strike", "synth", "neon", "cue_neon", "neon_grid", "a", 0, "aim"],
	"22": ["pot", "orbit", "galaxy", "cue_galaxy", "planets", "b", 0, "pocket"],
	"23": ["roll", "forge", "molten", "cue_molten_a", "molten", "c", 1, "chase"],
	"24": ["break", "skyline", "vortex", "cue_vortex", "vortex", "", 0, "low"],
	"25": ["aim", "aurora", "arctic", "cue_arctic", "snowglobe", "d", 0, "aim"],
	"26": ["pot", "reef", "sea", "cue_kraken", "abyss", "a", 1, "over"],
	"27": ["hand", "temple", "sakura", "cue_sakura", "opal", "b", 0, "top"],
	"28": ["strike", "desert", "gold", "cue_pharaoh_b", "gold_enamel", "c", 0, "aim"],
	"29": ["roll", "cavern", "holo", "cue_holo", "hologram", "d", 1, "side"],
	"30": ["spin", "neon", "carbon", "cue_carbon", "carbon", "a", 0, "aim"],
	"31": ["pot", "grove", "walnut", "cue_bamboo", "wood", "b", 1, "pocket"],
	"32": ["break", "sunset", "crimson", "cue_sunset", "candy", "", 0, "over"],
	"33": ["top", "lounge", "emerald", "cue_emerald_classic", "balls", "c", 0, "top"],
	"34": ["roll", "orbit", "storm", "cue_thunder", "storm", "d", 0, "chase"],
	"35": ["strike", "forge", "dragon", "cue_dragon_b", "scales", "a", 1, "aim"],
	"36": ["pot", "synth", "tournament", "cue_lightning_b", "circuit", "b", 0, "low"],
	"37": ["aim", "skyline", "midnight", "cue_midnight", "midnight", "c", 1, "aim"],
	"38": ["roll", "temple", "marble", "cue_marble", "marble", "d", 0, "pocket"],
	"39": ["hand", "reef", "violet", "cue_serpent_c", "ink", "a", 0, "top"],
	"40": ["break", "cavern", "ice", "cue_crystal_c", "gemstone", "", 0, "low"],
	"41": ["pot", "aurora", "slate", "cue_dragon_c", "fireworks", "c", 0, "pocket"],
	"42": ["strike", "lounge", "walnut", "cue_rosewood", "vintage", "d", 1, "aim"],
	"43": ["roll", "sunset", "gold", "cue_royal", "kintsugi", "a", 0, "side"],
	"44": ["pot", "desert", "dragon", "cue_phoenix", "lavalamp", "b", 1, "over"],
	"45": ["spin", "synth", "neon", "cue_ionblade", "disco", "c", 1, "aim"],
	"46": ["aim", "grove", "sakura", "cue_rose", "origami", "d", 0, "aim"],
	"47": ["roll", "neon", "violet", "cue_chrome", "chrome", "a", 1, "chase"],
	"48": ["pot", "skyline", "holo", "cue_rocket_c", "rain", "b", 0, "pocket"],
	"49": ["strike", "orbit", "midnight", "cue_staff", "cathedral", "c", 0, "aim"],
	"50": ["pot", "forge", "crimson", "cue_lava", "damascus", "d", 1, "low"],
	# 28 Nov 2026, Randy: "create 10 more views like this" - shown first on his table + scene picks (--pick= puts
	# any of them on another table and scene). Kinds: still = a mid-game table, no buttons; near = a ball about to
	# drop; aimclose = the stick behind the white ball, close, no buttons.
	"51": ["still", "aurora", "violet", "cue_vortex", "vortex", "b", 0, "wide"],
	"52": ["still", "desert", "marble", "cue_marble", "marble", "a", 0, "high"],
	"53": ["still", "grove", "vortex", "cue_vortex", "vortex", "c", 0, "rail"],
	"54": ["aimclose", "reef", "vortex", "cue_vortex", "vortex", "d", 0, "tip"],
	"55": ["near", "skyline", "holo", "cue_holo", "hologram", "b", 0, "inpocket"],
	"56": ["aim", "cavern", "emerald", "cue_emerald_classic", "balls", "c", 1, "farend"],
	"57": ["still", "forge", "molten", "cue_molten_a", "molten", "a", 0, "cluster"],
	"58": ["break", "orbit", "galaxy", "cue_galaxy", "planets", "", 0, "topbreak"],
	"59": ["strike", "aurora", "sea", "cue_kraken", "abyss", "d", 0, "shoulder"],
	"60": ["roll", "aurora", "violet", "cue_vortex", "vortex", "b", 1, "above"],
	# 28 Nov 2026 (00:57), Randy: "create 20 more scenes including 10 action from the designs I selected" - 61-70
	# action (the game's buttons showing), 71-80 framings without buttons; each shown first on one of his picks
	"61": ["strike", "orbit", "galaxy", "cue_galaxy", "planets", "a", 0, "facing"],
	"62": ["pot", "skyline", "holo", "cue_holo", "hologram", "b", 0, "railpocket"],
	"63": ["roll", "aurora", "violet", "cue_vortex", "vortex", "c", 1, "chaselow"],
	"64": ["break", "forge", "molten", "cue_molten_a", "molten", "", 0, "rackside"],
	"65": ["near", "reef", "vortex", "cue_kraken", "abyss", "d", 0, "pockettop"],
	"66": ["roll", "desert", "marble", "cue_marble", "marble", "a", 1, "sidewide"],
	"67": ["pot", "cavern", "emerald", "cue_crystal_c", "gemstone", "b", 1, "far"],
	"68": ["strike", "grove", "vortex", "cue_rose", "origami", "c", 0, "top"],
	"69": ["aim", "aurora", "sea", "cue_trident", "abyss", "d", 1, "lowaim"],
	"70": ["hand", "skyline", "holo", "cue_rocket_c", "rain", "a", 0, "handlow"],
	"71": ["still", "aurora", "violet", "cue_vortex", "vortex", "b", 0, "corner"],
	"72": ["still", "forge", "molten", "cue_lava", "damascus", "a", 0, "pocketjaw"],
	"73": ["aimclose", "orbit", "galaxy", "cue_galaxy", "planets", "c", 0, "tipfront"],
	"74": ["still", "reef", "vortex", "cue_vortex", "vortex", "d", 0, "eightball"],
	"75": ["still", "grove", "vortex", "cue_vortex", "vortex", "a", 0, "across"],
	"76": ["still", "skyline", "holo", "cue_holo", "hologram", "b", 0, "orbithigh"],
	"77": ["still", "desert", "marble", "cue_marble", "marble", "c", 0, "legs"],
	"78": ["still", "cavern", "emerald", "cue_emerald_classic", "balls", "d", 0, "cornerclose"],
	"79": ["aimclose", "aurora", "sea", "cue_kraken", "abyss", "a", 0, "cueside"],
	"80": ["still", "orbit", "galaxy", "cue_galaxy", "planets", "b", 0, "headon"],
}
## 1 Dec 2026: the world each special cue's table is shown in (the cue previews, Randy's picker, the PvP pictures), and
## a ball set that goes with the table (the PvP pictures)
const PICK_SCENE := {"velvet": "desert", "jade": "temple", "serpent": "grove", "aurora": "aurora", "solar": "orbit",
	"phoenix": "forge", "circuit": "synth", "runestone": "cavern", "checkmate": "temple", "grandprix": "orbit", "tiger": "grove"}
const PICK_BALLS := {"velvet": "gold_enamel", "jade": "kintsugi", "serpent": "scales", "aurora": "balls_aurora",
	"solar": "planets", "phoenix": "molten", "circuit": "circuit", "runestone": "gemstone", "checkmate": "marble",
	"grandprix": "chrome", "tiger": "wood"}
var _store_lays := {}
## --pick=scene__table: every picture of this run on that table in that scene (28 Nov 2026: Randy's 9 picks, each
## view rendered once per pick); cues and ball sets stay as each picture has them
var _store_pick: Array = []
var _sl_ball := -1                 # the ball _store_line_up lined the cue up on, and its pocket's mouth
var _sl_mouth := Vector2.ZERO


## The camera on a table point, looking along a table direction (as the aim view does), d metres back, p degrees up.
func _store_cam_along(target: Vector2, look: Vector2, dist: float, pitch_deg: float, height := 0.0) -> void:
	var w := stage.table_root.global_basis * Vector3(look.x, 0.0, look.y)
	_store_cam(Vector3(target.x, height, target.y), dist, pitch_deg, atan2(-w.x, -w.z))


func _store_action(dir: String, id: String) -> void:
	var c: Array = STORE_ACTION[id]
	var kind: String = c[0]
	var cam: String = c[7]
	var group: int = c[6]
	_store_gear(c[1], c[2], c[3], c[4])
	var name := "store_" + id
	if kind == "break":
		await _store_action_break(dir, name, cam)
		return
	await _store_versus(_store_lays[c[5]], group)
	if _sl_ball < 0 and kind in ["strike", "roll", "pot", "near"]:
		# no clear pot for that group on that table: the other group, then the other tables
		for alt in [[c[5], 1 - group], ["a", group], ["b", group], ["c", group], ["d", group], ["a", 1 - group], ["b", 1 - group], ["c", 1 - group], ["d", 1 - group]]:
			await _store_versus(_store_lays[alt[0]], alt[1])
			if _sl_ball >= 0:
				group = alt[1]
				print("STORE %s: using table %s, group %d" % [id, alt[0], group])
				break
	var sim := game.sim
	var ci := game.cue_index()
	var ob := _sl_ball
	var mouth := _sl_mouth
	if ob < 0:
		var b := _store_best(group)
		for i in sim.n:
			if int(sim.num[i]) == int(b[0]):
				ob = i
		if ob >= 0:
			var best_m := Vector2.ZERO
			var best_cut := INF
			for pk in sim.table.pockets:
				var m: Vector2 = pk["mid"]
				var cut := absf((sim.pos[ob] - game.cue_ball_pos()).angle_to(m - sim.pos[ob]))
				if cut < best_cut:
					best_cut = cut
					best_m = m
			mouth = best_m
	print("STORE %s %s: ball %d -> pocket %s" % [id, kind, sim.num[ob] if ob >= 0 else -1, mouth])
	match kind:
		"still":
			# (28 Nov 2026) the mid-game table as it lies, no buttons: a framing of its own
			hud.visible = false
			_store_still_cam(cam)
			await _wait(2.5)
			stage.call("_snap_orbit")
			await _wait(0.3)
			await _shot(dir, name)
			hud.visible = true
			stage.reset_manual()
		"aimclose":
			# (28 Nov 2026) lined up, then close beside the white ball: the tip and the ball in profile, no buttons
			stage.set_view(Stage.View.AIM)
			await _wait(3.0)
			stage.call("_snap_orbit")
			hud.visible = false
			var aim_c := Vector2.from_angle(game.control.yaw)
			if cam == "tipfront":
				# in front of the white ball, looking back at it and the tip
				_store_cam_along(game.cue_ball_pos() - aim_c * 0.06, (-aim_c).rotated(0.4 if group == 0 else -0.4), 0.3, 6.0)
			elif cam == "cueside":
				# the whole stick from the side
				_store_cam_along(game.cue_ball_pos() - aim_c * 0.55, aim_c.rotated(PI / 2.0), 1.6, 12.0)
			else:
				_store_cam_along(game.cue_ball_pos() - aim_c * 0.05, aim_c.rotated(1.35 if group == 0 else -1.35), 0.42, 9.0)
			await _wait(2.0)
			await _shot(dir, name)
			hud.visible = true
			stage.reset_manual()
		"aim", "spin":
			if kind == "spin":
				game.control.offset = Vector2(0.18 if group == 0 else -0.2, -0.3)
				game.control.elevation = deg_to_rad(9.0)
				(hud.get("_spin") as Widgets.SpinPad).set_spin(game.control.offset)
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--cueelev="):
					# (29 Nov 2026) the stick raised for the picture, in degrees (Randy: upload 03 at 20)
					game.control.elevation = float(a.substr(10))
					(hud.get("_elev") as Widgets.ElevationSlider).set_value(game.control.elevation)
				elif a.begins_with("--cueoff="):
					# (29 Nov 2026) where the tip hits the cue ball, x,y in ball radii (Randy: 30% below centre)
					var co := a.substr(9).split(",")
					game.control.offset = Vector2(float(co[0]), float(co[1]))
					(hud.get("_spin") as Widgets.SpinPad).set_spin(game.control.offset)
			stage.set_view(Stage.View.AIM)
			await _wait(3.0)
			stage.call("_snap_orbit")
			if kind == "aim" and cam == "lowaim":
				# (28 Nov 2026) crouched low behind the white ball
				stage.set("_idle_spin", false)
				stage.set("_manual", true)
				stage.set("_want_pitch", deg_to_rad(10.0))
				stage.set("_want_dist", 0.85)
				stage.call("_snap_orbit")
			elif kind == "aim" and cam == "farend":
				# (28 Nov 2026) from beyond the target, looking back at the player lining up
				var aim_f := Vector2.from_angle(game.control.yaw)
				_store_cam_along(game.cue_ball_pos() + aim_f * 0.55, -aim_f, 1.45, 16.0)
				await _wait(1.5)
			elif kind == "aim":
				# a little higher than the playing view, so the shot ahead shows
				stage.set("_idle_spin", false)
				stage.set("_manual", true)
				stage.set("_want_pitch", deg_to_rad(24.0))
				stage.set("_want_dist", 1.15)
				stage.call("_snap_orbit")
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--cuecam="):
					# (29 Nov 2026) --cuecam=angle,dist,pitch[,back,height] as --cam14: from the side, so a raised
					# stick shows its slope (Randy: the side view of upload 03)
					var cc := a.substr(9).split(",")
					var aim_cc := Vector2.from_angle(game.control.yaw)
					_store_cam_along(game.cue_ball_pos() - aim_cc * (float(cc[3]) if cc.size() > 3 else 0.45),
						aim_cc.rotated(deg_to_rad(float(cc[0]))), float(cc[1]), float(cc[2]), float(cc[4]) if cc.size() > 4 else 0.0)
					await _wait(1.0)
			await _wait(0.6)
			await _shot(dir, name)
			stage.reset_manual()
		"hand":
			# a foul: the cue ball in hand, placed from the top view (the gold ring, "Place cue ball")
			game.rules.ball_in_hand = true
			game.call("_start_turn")
			await _wait(2.5)
			if cam == "handlow":
				# (28 Nov 2026) the white ball with its gold ring, seen from low beside it
				_store_cam_along(game.cue_ball_pos(), Vector2(1, 0), 0.9, 30.0)
				await _wait(1.5)
			await _shot(dir, name)
			game.rules.ball_in_hand = false
		"top":
			stage.set_view(Stage.View.TOP)
			await _wait(2.5)
			await _shot(dir, name)
		"strike", "roll", "pot", "near":
			stage.set_view(Stage.View.AIM)
			await _wait(2.6)
			stage.call("_snap_orbit")
			await _wait(0.3)
			var o0: Vector2 = sim.pos[ob] if ob >= 0 else Vector2.ZERO
			var to_go := maxf(o0.distance_to(mouth), 0.05)
			PotFeed.test_hold = true      # (this renderer is slow enough for a card's 2 seconds to pass in a frame)
			var potted := [false]
			var on_pot := func(nb: int, _shooter: int):
				if nb != 0:
					potted[0] = true
			game.ball_potted.connect(on_pot)
			var power := 0.42 if kind != "strike" else 0.6
			game.fire(game.control.yaw, power, game.control.offset, 0.0)
			if kind == "strike" and cam == "facing":
				# (28 Nov 2026) in front of the white ball, the stick coming at the camera
				var aim_v := Vector2.from_angle(game.control.yaw)
				_store_cam_along(game.cue_ball_pos() - aim_v * 0.1, (-aim_v).rotated(0.4 if group == 0 else -0.4), 0.45, 7.0)
			elif kind == "strike" and cam == "top":
				var aim_t := Vector2.from_angle(game.control.yaw)
				_store_cam_along(game.cue_ball_pos() + aim_t * 0.15, aim_t, 0.55, 62.0)
			elif kind == "strike" and cam == "shoulder":
				# (28 Nov 2026) low behind the stick, down the line of the shot
				var aim_s := Vector2.from_angle(game.control.yaw)
				_store_cam_along(game.cue_ball_pos() + aim_s * 0.35, aim_s, 1.05, 7.0)
			elif kind == "strike":
				# beside the white ball: the stick meeting it, the shot ahead
				var aim_d := Vector2.from_angle(game.control.yaw)
				_store_cam_along(game.cue_ball_pos() + aim_d * 0.16, aim_d.rotated(-0.95 if group == 0 else 0.95), 0.62, 11.0)
			else:
				_store_action_cam(cam, ob, mouth)
			var t0 := Time.get_ticks_msec()
			while Time.get_ticks_msec() - t0 < 90000:
				await get_tree().physics_frame
				if kind == "strike":
					if sim.vel[ci].length() > 0.05:
						break
				elif kind == "roll":
					if ob < 0 or potted[0] or sim.pos[ob].distance_to(o0) > to_go * 0.55:
						break
				elif kind == "near":
					if ob < 0 or potted[0] or sim.pos[ob].distance_to(mouth) < 0.09:
						break
				elif potted[0]:
					break
				if game.state != PoolGame.State.ROLLING:
					print("STORE %s WARN: the shot ended before its moment" % id)
					break
			game.process_mode = Node.PROCESS_MODE_DISABLED
			if kind == "near":
				hud.visible = false
			await _wait(0.6 if kind == "pot" else 0.3)    # (the pot feed's card slides in)
			print("STORE %s: %d card(s) in the pot feed" % [id, hud.pot_feed().count()])
			await _shot(dir, name)
			hud.visible = true
			game.process_mode = Node.PROCESS_MODE_INHERIT
			game.ball_potted.disconnect(on_pot)
			PotFeed.test_hold = false
			hud.pot_feed().clear()
			stage.reset_manual()
	_end_match()


## The PvP pictures (tour step "pvp", 1 Dec 2026): see there. [rack, group, camera] per picture; every camera keeps
## the special butt of the stick in the picture (the game's own aim view looks over it).
const PVP_AIM := [["a", 0, "behind"], ["b", 0, "side"], ["c", 1, "butt"], ["d", 0, "shoulder"], ["b", 1, "front"]]
const PVP_OPP := [["a", 1, "watch"], ["b", 1, "turned"], ["c", 0, "near"], ["d", 1, "behind"], ["a", 0, "high"]]
## camera: [how far behind the white ball the camera looks (m), turn from the stick's line (rad; turned to the side
## away from the middle of the table), distance (m), degrees up]
const PVP_CAM := {"behind": [0.85, 0.12, 1.45, 30.0], "side": [1.0, 1.15, 1.3, 22.0], "butt": [1.2, 0.75, 0.78, 24.0],
	"shoulder": [0.7, 0.35, 1.25, 15.0], "front": [0.45, 2.25, 1.35, 24.0],
	"watch": [0.8, 1.35, 2.0, 34.0], "turned": [0.75, 0.75, 1.8, 30.0], "near": [0.85, 1.3, 1.4, 24.0],
	"high": [0.75, 2.2, 1.6, 44.0]}


func _pvp_pictures(dir: String) -> void:
	var only_p := ""
	var lay_file := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--cue="):
			only_p = arg.substr(6)
		elif arg.begins_with("--lays="):
			lay_file = arg.substr(7)
	var pics: Array = []     # --pics=aim_2,opp_5: only these (a camera changed after a run)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--pics="):
			pics = Array(arg.substr(7).split(","))
	var keep := _store_begin()
	Game.progress["username"] = "emerald.ace"
	var saved: Variant = null
	if lay_file != "" and FileAccess.file_exists(lay_file):
		saved = JSON.parse_string(FileAccess.get_file_as_string(lay_file))
	var yaws := {"a": 0.0, "b": 0.012, "c": -0.009, "d": 0.021}
	for k in yaws.keys():
		if saved is Dictionary and (saved as Dictionary).has(k):
			_store_lays[k] = _store_lay_from(saved[k])
		else:
			_store_lays[k] = await _store_break_layout(float(yaws[k]))
	if lay_file != "" and not saved is Dictionary:
		var f := FileAccess.open(lay_file, FileAccess.WRITE)
		f.store_string(JSON.stringify({"a": _store_lay_to(_store_lays["a"]), "b": _store_lay_to(_store_lays["b"]),
			"c": _store_lay_to(_store_lays["c"]), "d": _store_lay_to(_store_lays["d"])}))
		f.close()
	var n_set := 0
	for e in Catalog.CUES + Cues.CANDIDATES:
		if not e.has("table"):
			continue
		var hit := only_p == ""
		for want in only_p.split(",", false):
			if str(e["id"]).contains(want):
				hit = true
		if not hit:
			continue
		n_set += 1
		var tb := str(e["table"])
		var cue := str(e["id"])
		var balls := str(PICK_BALLS.get(tb, "balls"))
		_store_gear(str(PICK_SCENE.get(tb, "orbit")), tb, cue, balls)
		var fi := FillIn.make("emerald.ace", 27, 7300 + n_set)
		fi["cue"] = cue
		fi["table"] = tb
		fi["balls"] = balls
		fi["they_break"] = false
		var short := cue.trim_prefix("cue_x_").trim_prefix("cue_")
		_end_match()
		start_match({"mode": "versus", "vs_ai": true, "ai_level": int(fi["ai_level"]), "fill_in": fi, "keep_scene": true})
		await _wait(1.5)
		for k in PVP_AIM.size():
			if not pics.is_empty() and not ("aim_%d" % (k + 1)) in pics:
				continue
			var v: Array = PVP_AIM[k]
			var yaw := await _pvp_turn(_store_lays[v[0]], int(v[1]), 0)
			await _pvp_aim_cam(str(v[2]), yaw, int(v[1]))
			await _shot(dir, "pvp_%s_aim_%d" % [short, k + 1])
			stage.reset_manual()
		for k in PVP_OPP.size():
			if not pics.is_empty() and not ("opp_%d" % (k + 1)) in pics:
				continue
			var v: Array = PVP_OPP[k]
			var yaw := await _pvp_turn(_store_lays[v[0]], int(v[1]), 1)
			await _pvp_opp_cam(str(v[2]), yaw, int(v[1]))
			await _shot(dir, "pvp_%s_opp_%d" % [short, k + 1])
			stage.reset_manual()
		game.process_mode = Node.PROCESS_MODE_INHERIT
		print("PVP %s: 10 pictures (%s, %s, %s, against %s)" % [cue, tb, str(PICK_SCENE.get(tb, "orbit")), balls, str(fi["name"])])
	_store_end(keep)
	print("PVP done")


## App icon options from the special cue + table sets (8 Dec 2026, Randy: "game icons from the tables set like the
## current image 6"): the opponent's turn on a broken rack ("d"), as PvP picture opp_4, without the game's buttons, on a
## square screen. --iccams=name:dist:pitch[,...] (camera kinds from PVP_CAM, their distance and height changed),
## --cue=id,id picks sets, --lays=<json> keeps the broken rack. Files: icon_<cue>_<camera>.png
func _icon_sets(dir: String) -> void:
	# 8 Dec 2026, Randy: "just re-create this scene here & give me images without the gui etc with the table at the
	# middle of the scene for each table style at the first 10" (this scene: store picture 6, PvP opp_4 on the Runestone
	# table in Crystal Cavern). --icscene=<scene> (cavern), --combos=table:cue:balls;... one picture each, --lays=<json>
	# the broken racks (tools/store_shots/store_lays.json: the store pictures' own), --icfill= how much of the square the
	# table's box fills, --icfov= the lens. The camera looks the way PvP picture opp_4's does, moved so that the table
	# sits in the middle of the square. Files: icon_<n>_<table>.png
	var lay_file := ""
	var scene := "cavern"
	var combos: Array = [["runestone", "cue_rune_circle", "gemstone"]]
	var fill := 0.88
	var fov := 50.0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--lays="):
			lay_file = arg.substr(7)
		elif arg.begins_with("--icscene="):
			scene = arg.substr(10)
		elif arg.begins_with("--combos="):
			combos = []
			for c in arg.substr(9).split(";", false):
				combos.append(Array(c.split(":")))
		elif arg.begins_with("--icfill="):
			fill = float(arg.substr(9))
		elif arg.begins_with("--icfov="):
			fov = float(arg.substr(8))
	var keep := _store_begin()
	Game.progress["username"] = "emerald.ace"
	var saved: Variant = null
	if lay_file != "" and FileAccess.file_exists(lay_file):
		saved = JSON.parse_string(FileAccess.get_file_as_string(lay_file))
	if saved is Dictionary and (saved as Dictionary).has("d"):
		_store_lays["d"] = _store_lay_from(saved["d"])
	else:
		_store_lays["d"] = await _store_break_layout(0.021)
	for ci in combos.size():
		var c: Array = combos[ci]
		var tb := str(c[0])
		var cue := str(c[1])
		var balls := str(c[2])
		_store_gear(scene, tb, cue, balls)
		var fi := FillIn.make("emerald.ace", 27, 7300 + ci)
		fi["cue"] = cue
		fi["table"] = tb
		fi["balls"] = balls
		fi["they_break"] = false
		_end_match()
		start_match({"mode": "versus", "vs_ai": true, "ai_level": int(fi["ai_level"]), "fill_in": fi, "keep_scene": true})
		await _wait(1.5)
		var yaw := await _pvp_turn(_store_lays["d"], 1, 1)
		hud.visible = false
		await _wait(2.0)
		stage.call("_snap_orbit")
		_pvp_cam("behind", yaw)          # store picture 6's camera ...
		await _wait(0.5)
		stage.fov_override = fov
		# ... the same way round and as high, the table in the middle of the square
		await _wait(1.5)
		await _icon_frame(rad_to_deg(float(stage.get("_want_yaw"))), rad_to_deg(float(stage.get("_want_pitch"))), fill,
			dir.path_join("icon_%d_%s_points.json" % [ci + 1, tb]))
		await _shot(dir, "icon_%d_%s" % [ci + 1, tb])
		stage.reset_manual()
		stage.fov_override = 0.0
		hud.visible = true
		game.process_mode = Node.PROCESS_MODE_INHERIT
		print("ICONSET %d %s %s %s" % [ci + 1, tb, cue, balls])
	_store_end(keep)
	print("ICONSETS done")

## App icon pictures (8 Dec 2026, Randy: "the table should be centered at the image & a good break ... create the first
## scene and angle ... do the same angle just switch tables / sticks ... for the other table and stick combos at the
## first 10 screenshots"): the break, caught as the rack flies apart, the whole table in the middle of a square screen.
## --icscene=<scene> one scene for all, --combos=table:cue:balls;... , --icviews=yaw(deg):fill:pitch(deg)[,...] (fill: how
## much of the picture the table's box fills), --ictimes=seconds after the stroke [,...], --icfov=degrees (34: a longer
## lens than the game's, the table less stretched). Run with --fixed-fps 30 (the break caught at the same moment on every
## table). Files: brk_<n>_<table>_v<k>_t<ms>.png
func _icon_breaks(dir: String) -> void:
	var scene := "orbit"
	var combos: Array = [["galaxy", "cue_galaxy", "galaxy"]]
	var views: Array = [[-120.0, 2.4, 35.0, -0.3]]
	var times: Array = [0.35]
	var fov := 34.0
	var cue_gap := 0.0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--icgap="):
			cue_gap = float(arg.substr(8))
		elif arg.begins_with("--icfov="):
			fov = float(arg.substr(8))
		elif arg.begins_with("--icscene="):
			scene = arg.substr(10)
		elif arg.begins_with("--combos="):
			combos = []
			for c in arg.substr(9).split(";", false):
				combos.append(Array(c.split(":")))
		elif arg.begins_with("--icviews="):
			views = []
			for c in arg.substr(10).split(","):
				var p := c.split(":")
				views.append([float(p[0]), float(p[1]), float(p[2]), float(p[3]) if p.size() > 3 else 0.0])
		elif arg.begins_with("--ictimes="):
			times = []
			for t in arg.substr(10).split(","):
				times.append(float(t))
	var keep := _store_begin()
	Game.set_s("ar_mode", "studio")
	for ci in combos.size():
		var c: Array = combos[ci]
		_store_gear(scene, str(c[0]), str(c[1]), str(c[2]))
		for vi in views.size():
			var v: Array = views[vi]
			_end_match()
			start_match({"mode": "practice", "keep_scene": true})
			await _wait(1.5)
			hud.visible = false
			stage.set_view(Stage.View.OVERVIEW)
			stage.fov_override = fov
			await _icon_frame(float(v[0]), float(v[2]), float(v[1]))
			await _wait(1.0)
			var cb0: Vector2 = game.cue_ball_pos()
			var elev0: float = game.min_elevation(0.0, Vector2.ZERO)
			game.fire(0.0, 1.0, Vector2.ZERO, 0.0)
			var t_at := 0.0
			for t in times:
				await _wait(maxf(0.001, float(t) - t_at))
				t_at = float(t)
				Engine.time_scale = 0.0001
				# the stick kept in the picture, just through where the white ball was (the game takes it away
				# once the balls are rolling)
				game.cue_view.visible = true
				game.cue_view.aim(cb0, 0.0, elev0, Vector2.ZERO, cue_gap)
				await _shot(dir, "brk_%d_%s_v%d_t%03d" % [ci + 1, str(c[0]), vi + 1, int(round(float(t) * 1000.0))])
				Engine.time_scale = 1.0
		print("ICONBREAK %s %s %s" % [str(c[0]), str(c[1]), str(c[2])])
	Engine.time_scale = 1.0
	stage.fov_override = 0.0
	_store_end(keep)
	print("ICONBREAKS done")


## The camera at this turn and height, moved and brought in so that the whole table sits in the middle of the
## picture, filling `fill` of it (its box's corners measured on the screen, six times over).
func _icon_frame(yaw_deg: float, pitch_deg: float, fill: float, save_to := "") -> void:
	var cam: Camera3D = stage.studio_cam
	# every part of the table (rails, cloth, body, legs) as its own box: their corners hug the table's outline
	var pts: Array[Vector3] = []
	for n in stage.table_view.find_children("*", "MeshInstance3D", true, false):
		var m := n as MeshInstance3D
		if not m.is_visible_in_tree() or m.is_queued_for_deletion():
			continue
		var b: AABB = m.global_transform * m.get_aabb()
		for k in 8:
			pts.append(b.get_endpoint(k))
	var box := AABB(pts[0], Vector3.ZERO)
	for q in pts:
		box = box.expand(q)
	var target := box.get_center()
	var dist := 5.0
	var vps := get_viewport().get_visible_rect().size
	var mn := Vector2.ZERO
	var mx := Vector2.ZERO
	for it in 8:
		_store_cam(stage.table_root.to_local(target), dist, pitch_deg, deg_to_rad(yaw_deg))
		await get_tree().process_frame
		await get_tree().process_frame
		mn = Vector2(INF, INF)
		mx = Vector2(-INF, -INF)
		for q in pts:
			var sp := cam.unproject_position(q)
			mn = mn.min(sp)
			mx = mx.max(sp)
		var c := (mn + mx) * 0.5
		var r := maxf((mx.x - mn.x) / vps.x, (mx.y - mn.y) / vps.y)
		var px := 2.0 * dist * tan(deg_to_rad(cam.fov * 0.5)) / vps.y
		target += cam.global_basis.x * (c.x - vps.x * 0.5) * px - cam.global_basis.y * (c.y - vps.y * 0.5) * px
		dist *= r / fill
	print("ICONFRAME yaw %.0f pitch %.0f dist %.2f table on screen %s - %s of %s" % [yaw_deg, pitch_deg, dist, str(mn), str(mx), str(vps)])
	if save_to != "":
		# the table's outline points on the screen, for making the icons (each shape keeps all of them inside)
		var out := []
		for q in pts:
			var sp := cam.unproject_position(q)
			out.append([sp.x, sp.y])
		var f := FileAccess.open(save_to, FileAccess.WRITE)
		f.store_string(JSON.stringify({"size": [vps.x, vps.y], "points": out}))
		f.close()


## The match in the middle of the game: a broken rack, `seat` to play (0 the player, 1 the opponent) on `group`, the
## cue ball moved behind that group's easiest pot. Returns the stick's yaw. The one match is set up again for every
## picture (a new match each time is slow on a software renderer).
func _pvp_turn(layout: Dictionary, group: int, seat: int) -> float:
	var th = game.get("_ai_thread")
	if th is Thread:
		(th as Thread).wait_to_finish()          # (the opponent's last think, never used)
		game.set("_ai_thread", null)
	game.set("_ai_result", {})
	game.process_mode = Node.PROCESS_MODE_INHERIT
	stage.reset_manual()
	_store_place(layout)
	game.call("_set_break", false)
	game.rules.is_break = false
	game.rules.ball_in_hand = false
	game.rules.groups = [group, 1 - group] if seat == 0 else [1 - group, group]
	game.groups_set.emit()
	var yaw := _store_line_up(group)
	if is_nan(yaw):
		yaw = float(_store_best(group)[1])
	game.current = seat
	game.call("_start_turn")
	await _wait(0.4)
	if seat == 0:
		game.control.reset_for_turn(yaw)
	else:
		# the opponent's stick held where they'd line it up (the stand-in's own aiming would move it on)
		game.process_mode = Node.PROCESS_MODE_DISABLED
		game.control.yaw = yaw
		game.cue_view.set_skin(game.cue_skins[1])
		game.cue_view.visible = true
		game.cue_view.aim(game.cue_ball_pos(), yaw, game.min_elevation(yaw, Vector2.ZERO), Vector2.ZERO, 0.12)
	return yaw


func _pvp_aim_cam(cam: String, yaw: float, _group: int) -> void:
	stage.set_view(Stage.View.AIM)
	await _wait(2.0)
	stage.call("_snap_orbit")
	_pvp_cam(cam, yaw)
	await _wait(1.5)


func _pvp_opp_cam(cam: String, yaw: float, _group: int) -> void:
	await _wait(2.0)
	stage.call("_snap_orbit")
	_pvp_cam(cam, yaw)
	await _wait(1.5)


## A PVP_CAM camera on the stick lined up from the white ball along yaw.
func _pvp_cam(cam: String, yaw: float) -> void:
	var c: Array = PVP_CAM[cam]
	var aim := Vector2.from_angle(yaw)
	var at := game.cue_ball_pos() - aim * float(c[0])
	var turn := float(c[1])
	var dist := float(c[2])
	turn *= _pvp_outer(at, aim, turn, dist)
	_store_cam_along(at, aim.rotated(turn), dist, float(c[3]), 0.03)


## Which way (+1 / -1) to turn the look from the stick's line by `turn` so that a camera `dist` back from `at` stands
## on the side away from the middle of the table.
func _pvp_outer(at: Vector2, aim: Vector2, turn: float, dist: float) -> float:
	var a := at - aim.rotated(turn) * dist
	var b := at - aim.rotated(-turn) * dist
	return 1.0 if a.length() > b.length() else -1.0


## The camera for a ball on its way: behind it (chase), beyond the pocket looking back (pocket), from the side, low
## over the table (low), or the game's own overview (over).
func _store_action_cam(cam: String, ob: int, mouth: Vector2) -> void:
	if ob < 0:
		return
	var o: Vector2 = game.sim.pos[ob]
	var d := (mouth - o).normalized()
	match cam:
		"chase":
			_store_cam_along(o + d * 0.25, d, 0.75, 16.0)
		"pocket":
			# from beside the pocket, looking back up the ball's path
			_store_cam_along(mouth - d * 0.42, (-d).rotated(0.5), 0.95, 28.0)
		"side":
			var mid := (o + mouth) * 0.5
			_store_cam_along(mid, Vector2(-d.y, d.x), 0.72, 18.0)
		"low":
			_store_cam(Vector3(0, -0.05, 0), 2.1, 24.0, 0.6)
		"inpocket":
			# (28 Nov 2026) from just over the pocket, cloth-high, looking back at the ball coming in
			_store_cam_along(mouth - d * 0.16, -d, 0.26, 10.0)
		"above":
			# (28 Nov 2026) high over the rolling ball, looking down its way to the pocket
			_store_cam_along(o + d * 0.3, d, 0.85, 70.0)
		"railpocket":
			_store_cam_along(mouth - d * 0.22, Vector2(-d.y, d.x), 0.42, 9.0)
		"chaselow":
			_store_cam_along(o + d * 0.12, d, 0.42, 6.0)
		"pockettop":
			_store_cam_along(mouth - d * 0.06, d, 0.4, 66.0)
		"sidewide":
			_store_cam_along((o + mouth) * 0.5, Vector2(d.y, -d.x), 1.35, 22.0)
		"far":
			_store_cam_along(o - d * 0.15, d, 1.5, 18.0)
		_:
			pass


## (28 Nov 2026) Framings of a table at rest (kind "still"): the scene wide around a small table (wide), high over
## the whole table (high), cloth-level down the table's length (rail), close on the tightest bunch of balls (cluster).
func _store_still_cam(cam: String) -> void:
	var sc := str(Game.get_s("scene"))
	var cc: Array = COMBO_CAM.get(sc, [0.785, 18.0, 2.5, -0.1])
	match cam:
		"wide":
			_store_cam(Vector3(0, -0.1, 0), 5.2, 9.0, float(cc[0]))
		"high":
			_store_cam(Vector3(0, -0.1, 0), 3.0, 52.0, float(cc[0]))
		"rail":
			# along the table's length toward the middle of the balls, low over the cloth
			var sum_b := Vector2.ZERO
			var n_b := 0
			for i in game.sim.n:
				if int(game.sim.num[i]) != 0 and int(game.sim.pocket_of[i]) == -1:
					sum_b += game.sim.pos[i]
					n_b += 1
			var mid_b := sum_b / maxf(n_b, 1)
			_store_cam_along(mid_b, Vector2(1, 0) if mid_b.x >= 0.0 else Vector2(-1, 0), 1.05, 4.0)
		"corner":
			_store_cam_along(Vector2.ZERO, Vector2(1.0, 0.5).normalized(), 2.3, 14.0)
		"across":
			var sum_a := Vector2.ZERO
			var n_a := 0
			for i in game.sim.n:
				if int(game.sim.num[i]) != 0 and int(game.sim.pocket_of[i]) == -1:
					sum_a += game.sim.pos[i]
					n_a += 1
			var mid_a := sum_a / maxf(n_a, 1)
			_store_cam_along(mid_a, Vector2(0, 1) if mid_a.y >= 0.0 else Vector2(0, -1), 0.5, 5.0)
		"orbithigh":
			_store_cam(Vector3(0, -0.1, 0), 4.2, 30.0, float(cc[0]))
		"legs":
			# the table's side, cloth to floor: its legs and body (the stick out of the picture: the game shows it again
			# every frame, so the camera stops seeing it instead)
			for vi in game.cue_view.find_children("*", "VisualInstance3D", true, false):
				(vi as VisualInstance3D).layers = 0
			_store_cam_along(Vector2.ZERO, Vector2(0, 1), 3.4, 2.0, -0.35)
		"headon":
			_store_cam_along(Vector2.ZERO, Vector2(-1, 0), 2.7, 9.0)
		"pocketjaw", "cornerclose":
			var corner := Vector2(1.127, 0.543)
			for pk in game.sim.table.pockets:
				var m: Vector2 = pk["mid"]
				if absf(m.x) > 1.0 and absf(m.y) > 0.3:
					corner = m
					break
			if cam == "pocketjaw":
				# from the cloth, into a corner pocket, the scene beyond
				_store_cam_along(corner - corner.normalized() * 0.04, corner.normalized(), 0.5, 30.0)
			else:
				# from outside the corner: its rail, trim and pocket close
				_store_cam_along(corner, -corner.normalized(), 0.75, 28.0)
		"eightball":
			var at8 := Vector2.ZERO
			for i in game.sim.n:
				if int(game.sim.num[i]) == 8 and int(game.sim.pocket_of[i]) == -1:
					at8 = game.sim.pos[i]
			var look8 := at8.normalized() if at8.length() > 0.05 else Vector2(1, 0)
			_store_cam_along(at8, look8, 0.35, 10.0)
		"cluster":
			var sim := game.sim
			var best := -1
			var best_n := -1
			for i in sim.n:
				if int(sim.num[i]) == 0 or int(sim.pocket_of[i]) != -1:
					continue
				var nb := 0
				for j in sim.n:
					if j != i and int(sim.num[j]) != 0 and int(sim.pocket_of[j]) == -1 and sim.pos[i].distance_to(sim.pos[j]) < 0.3:
						nb += 1
				if nb > best_n:
					best_n = nb
					best = i
			var at: Vector2 = sim.pos[best] if best >= 0 else Vector2.ZERO
			var look := at.normalized() if at.length() > 0.05 else Vector2(1, 0)
			_store_cam_along(at, look, 0.4, 12.0)
		_:
			_store_cam(Vector3(0, float(cc[3]), 0), float(cc[2]), float(cc[1]), float(cc[0]))


## The break from a match against the CPU: the rack bursting, the buttons showing.
func _store_action_break(dir: String, name: String, cam: String) -> void:
	_end_match()
	start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
	await _wait(2.5)
	var sim := game.sim
	var foot := Rack.foot_spot(sim)
	await _wait(1.0)
	var start_pos := {}
	for i in sim.n:
		start_pos[i] = sim.pos[i]
	game.fire(0.0, 0.95, Vector2.ZERO, 0.0)
	if cam == "low":
		_store_cam(Vector3(foot.x - 0.05, 0.02, foot.y), 1.15, 15.0, 0.9)
	elif cam == "rackside":
		# (28 Nov 2026) low beside the rack, the moment it starts to burst
		_store_cam_along(foot, Vector2(0, 1), 0.75, 9.0)
	elif cam == "topbreak":
		# (28 Nov 2026) high over the foot of the table as the rack bursts
		_store_cam_along(foot - Vector2(0.3, 0.0), Vector2(0, 1), 1.55, 72.0)
	else:
		_store_cam(Vector3(0.2, -0.05, 0), 2.2, 30.0, -0.5)
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 60000:
		await get_tree().physics_frame
		var moved := 0
		for i in sim.n:
			if sim.num[i] != 0 and sim.pos[i].distance_to(start_pos[i]) > 0.16:
				moved += 1
		if moved >= (4 if cam == "rackside" else 11):
			break
	game.process_mode = Node.PROCESS_MODE_DISABLED
	await _wait(0.5)
	await _shot(dir, name)
	game.process_mode = Node.PROCESS_MODE_INHERIT
	stage.reset_manual()
	_end_match()


# ------------------------------------------------------------------ asset sheets (26 Nov 2026)
# Randy: "please give me 6 images, two with all the tables, two with all the sticks and two with all of the ball sets,
# each on a white background. like a game asset sheet". Each item drawn alone, on a see-through background, by the
# game itself:  --only=assets --kind=tables|cues|balls|racks [--ids=a,b]  ->  asset_<kind>_<id>.png
# (tools/make_asset_sheets.py lays them out on white, with their names.)
func _asset_shots(dir: String) -> void:
	var kind := "tables"
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--kind="):
			kind = a.substr(7)
		if a.begins_with("--ids="):
			only = a.substr(6)
	Game.set_s("ar_mode", "studio")
	Game.set_s("surface", "floor")
	Game.set_s("table_style", "emerald")
	Game.set_s("ball_set", "balls")
	var list: Array = {"cues": Catalog.CUES, "tables": Catalog.TABLES, "balls": Catalog.BALLS, "racks": Catalog.BALLS}[kind]
	start_match({"mode": "practice"})
	await _wait(0.8)
	hud.visible = false
	get_viewport().transparent_bg = true
	var cam := Camera3D.new()
	cam.name = "AssetCam"
	stage.add_child(cam)
	cam.current = true
	var icon_cue: CueView = null
	for e in list:
		var id := str(e["id"])
		if only != "" and not (id in only.split(",")):
			continue
		if kind == "balls" or kind == "racks":
			Game.set_s("ball_set", id)
			_end_match()
			start_match({"mode": "practice"})
			await _wait(0.6)
			hud.visible = false
		elif kind == "tables":
			Game.set_s("table_style", id)
			await _wait(0.6)
		_asset_bare()
		game.cue_view.visible = false
		game.process_mode = Node.PROCESS_MODE_DISABLED
		var R: float = game.sim.R
		match kind:
			"tables":
				for v in game.views:
					v.visible = false
				stage.table_view.visible = true
				# an even light, as a model viewer has it (the match's spot light makes the cloth glow)
				(stage.get("_key_light") as Light3D).light_energy = 1.1
				stage.env.ambient_light_energy = 1.2
				cam.projection = Camera3D.PROJECTION_PERSPECTIVE
				cam.keep_aspect = Camera3D.KEEP_HEIGHT
				cam.fov = 26.0
				var tgt := stage.table_root.global_position + Vector3(0.0, -0.3, 0.0)
				var yaw := 0.62
				var pitch := deg_to_rad(24.0)
				cam.global_position = tgt + Vector3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * 6.3
				cam.look_at(tgt, Vector3.UP)
			"cues":
				for v in game.views:
					v.visible = false
				stage.table_view.visible = false
				if icon_cue == null:
					icon_cue = CueView.new()
					stage.table_root.add_child(icon_cue)
				icon_cue.set_skin(id)
				icon_cue.aim(Vector2.ZERO, 0.0, 0.0, Vector2.ZERO, 0.0)
				icon_cue.set_process(false)
				var cx: Transform3D = icon_cue.global_transform
				var along := cx.basis.z.normalized()
				var mid := cx * Vector3(0.0, 0.0, 0.74)
				var side := Vector3(-along.z, 0.0, along.x).normalized()
				var p := deg_to_rad(38.0)
				cam.projection = Camera3D.PROJECTION_ORTHOGONAL
				cam.keep_aspect = Camera3D.KEEP_WIDTH
				cam.size = 1.6      # the whole cue across
				cam.global_position = mid + (side * cos(p) + Vector3.UP * sin(p)) * 4.0
				cam.look_at(mid, Vector3.UP)
			"racks":
				# (Randy, 12:17: "the ball sets should be together racked") the rack as the break finds it, the cue ball
				# in front of the apex, every number turned to the camera
				stage.table_view.visible = false
				(stage.get("_key_light") as Light3D).light_energy = 1.7     # (softer: the white cue ball keeps its shading)
				stage.env.ambient_light_energy = 0.65
				var ci := game.cue_index()
				var centre := Vector2.ZERO
				for i in game.sim.n:
					if i != ci:
						centre += game.sim.pos[i] / 15.0
				var toward := (game.sim.pos[ci] - centre).normalized()
				var apex_d := 0.0
				for i in game.sim.n:
					if i != ci:
						apex_d = maxf(apex_d, (game.sim.pos[i] - centre).dot(toward))
				var cue_at := centre + toward * (apex_d + 3.4 * R)
				var look := stage.table_root.to_global(Vector3(centre.x + toward.x * 2.2 * R, R, centre.y + toward.y * 2.2 * R))
				var p := deg_to_rad(46.0)
				var back := Vector3(toward.x, 0.0, toward.y) * cos(p) + Vector3.UP * sin(p)
				var face := back.normalized()
				var yv := (Vector3.UP - face * face.dot(Vector3.UP)).normalized()
				var turned := Basis(face, yv, face.cross(yv))
				for i in game.sim.n:
					var v: BallView = game.views[i]
					v.visible = true
					v.scale = Vector3.ONE
					var at: Vector2 = cue_at if i == ci else game.sim.pos[i]
					v.position = Vector3(at.x, R, at.y)
					v.basis = turned
				cam.projection = Camera3D.PROJECTION_ORTHOGONAL
				cam.keep_aspect = Camera3D.KEEP_WIDTH
				cam.size = 13.0 * R
				cam.global_position = look + (stage.table_root.global_basis * back).normalized() * 4.0
				cam.look_at(look, Vector3.UP)
			"balls":
				stage.table_view.visible = false
				var p := deg_to_rad(22.0)
				var tilt := Basis(Vector3.RIGHT, -p) * Basis(Vector3.UP, -PI / 2.0)
				for i in game.sim.n:
					var v: BallView = game.views[i]
					var num: int = game.sim.num[i]
					v.visible = true
					v.scale = Vector3.ONE
					v.position = Vector3((num - 7.5) * 2.35 * R, R, 0.0)
					v.basis = tilt
				# (in the table's own space: the row runs along its length, the camera faces the numbers)
				var mid := stage.table_root.to_global(Vector3(0.0, R, 0.0))
				cam.projection = Camera3D.PROJECTION_ORTHOGONAL
				cam.keep_aspect = Camera3D.KEEP_WIDTH
				cam.size = (15.0 * 2.35 + 2.6) * R     # the whole row across
				cam.global_position = stage.table_root.to_global(Vector3(0.0, R + sin(p) * 4.0, cos(p) * 4.0))
				cam.look_at(mid, Vector3.UP)
		cam.current = true      # (a new match makes the game's own camera current again)
		await _wait(1.0)
		for settle in 8:
			await get_tree().process_frame
		await _shot(dir, "asset_%s_%s" % [kind, id])
		game.process_mode = Node.PROCESS_MODE_INHERIT
	if icon_cue:
		icon_cue.queue_free()
	cam.queue_free()
	get_viewport().transparent_bg = false
	_end_match()
	stage.apply_scene(Game.scene_style())
	print("ASSETS done")


## Nothing but the item: no scene, floor, particles, shadow catcher or sky; a plain, bright studio light.
func _asset_bare() -> void:
	for k in ["_dome", "_floor", "_floor_far", "_fx", "_room", "_shadow_catcher", "_blob", "_reticle", "_hover"]:
		var n: Variant = stage.get(k)
		if n is Node3D:
			(n as Node3D).visible = false
	var env: Environment = stage.env
	env.background_mode = Environment.BG_CLEAR_COLOR
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.78, 0.79, 0.82)
	env.ambient_light_energy = 0.9
	env.glow_enabled = false
	env.fog_enabled = false
	var key: Light3D = stage.get("_key_light")
	if key:
		key.light_energy = 2.4
	var sun: Light3D = stage.get("_sun")
	if sun:
		sun.light_energy = 1.6


## A ball set, close: eight balls in two rows near a corner pocket, each turned its own way.
func _store_balls(dir: String, id: String, bs: String, named: bool) -> void:
	_store_gear("synth" if id == "12" else "orbit", "emerald" if id == "12" else "midnight", "cue_neon", bs)
	_end_match()
	start_match({"mode": "practice"})
	await _wait(1.0)
	hud.visible = false
	game.cue_view.visible = false
	game.process_mode = Node.PROCESS_MODE_DISABLED
	var show := [0, 1, 3, 8, 9, 11, 14, 6] if id == "12" else [0, 2, 4, 8, 10, 12, 15, 5]
	var rng := RandomNumberGenerator.new()
	rng.seed = 11 if id == "12" else 23
	var R: float = game.sim.R
	for i in game.sim.n:
		var num: int = game.sim.num[i]
		var slot := show.find(num)
		var v: BallView = game.views[i]
		if slot < 0:
			v.visible = false
			continue
		var row := slot / 4
		var colm := slot % 4
		v.position = Vector3(0.62 + colm * 0.068 + row * 0.034, R, -0.05 + row * 0.07)
		v.basis = Basis.from_euler(Vector3(rng.randf_range(-0.6, 0.6), rng.randf_range(-0.9, 0.9) + 0.5, rng.randf_range(-0.4, 0.4)))
	var mid := Vector3.ZERO
	var count := 0
	for i in game.sim.n:
		if game.views[i].visible:
			mid += game.views[i].global_position
			count += 1
	mid /= maxf(count, 1)
	stage.set("_idle_spin", false)
	stage.set("_manual", true)
	stage.set("_want_target", mid + Vector3(0.0, -0.01, 0.0))
	stage.set("_want_dist", 0.27)
	stage.set("_want_pitch", deg_to_rad(17.0))
	stage.set("_want_yaw", 0.25)
	stage.call("_snap_orbit")
	await _wait(2.4)
	await _shot(dir, "store_" + id + ("_" + bs if named else ""))
	game.process_mode = Node.PROCESS_MODE_INHERIT
	hud.visible = true
	stage.reset_manual()


## The tour's scripted player, for the tutorial recordings: the cue turns to the line, (for spin) the dot moves on
## the pad, the cue is drawn back, then the shot. Not slow: straight to the shot.
## The loading video's break (tour step "loadvideo"): the game runs at this speed from the stroke until the cue ball
## has broken the rack (LV_SLOW_FRAMES frames of the 30-a-second video), then speeds back up.
const LV_SLOW := 0.22
const LV_SLOW_FRAMES := 40


func _human_shot(yaw: float, power: float, offset: Vector2, slow: bool) -> void:
	if slow and game:
		await _wait(0.6)
		var y0: float = game.control.yaw
		for k in 27:
			game.control.yaw = lerp_angle(y0, yaw, ease((k + 1) / 27.0, -2.0))
			await get_tree().process_frame
		if offset != Vector2.ZERO:
			await _wait(0.3)
			for k in 18:
				game.control.offset = offset * ((k + 1) / 18.0)
				(hud.get("_spin") as Widgets.SpinPad).set_spin(game.control.offset)
				await get_tree().process_frame
		await _wait(0.3)
		for k in 21:
			game.control.power = power * (k + 1) / 21.0
			await get_tree().process_frame
		await _wait(0.2)
	if game == null:
		return
	game.fire(yaw, power, offset, 0.0)
	game.control.power = 0.0


func _run_tour(dir: String) -> void:
	Game.any_scheme = true      # (the scripted shots use the other cue controls; players only ever get the Pro Dial)
	DirAccess.make_dir_recursive_absolute(dir)
	_tour_dir = dir
	Game.settings["unlock_all"] = false     # the tour looks at the game as a player has it (the default is on while testing)
	Game.settings["fps_counter"] = "--fps" in OS.get_cmdline_user_args()   # (pictures without it, unless asked)
	Game.settings_changed.emit("fps_counter")
	Game.set_s("ar_mode", "auto")
	Game.set_s("control_scheme", "slingshot")
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	var steps := ["menu", "vs_ai", "pass_play", "controls", "settings", "help", "practice", "top", "aim", "pro_dial", "orbit_ring", "trackpad", "crank", "ghost_target", "thumbstick", "jump", "world_ar", "match_vs", "debug", "results", "ar", "input", "ar_blocked", "safe_area", "ios_check", "account", "hand", "rail_cue", "sound", "adjust", "music", "rematch", "lang", "ballsets", "loading", "notices", "scenes", "breakpos", "wheelzone", "ar_scene", "cues", "tables", "icons", "rewards", "online", "standin", "world", "options", "share", "update", "tutorial", "tut_lang", "pausemenu", "chest", "cueballs", "drawer", "pockets", "cushions", "feed", "freelook", "lang_feed", "lang_ads", "packages", "perf", "store", "breakview", "pkbake", "startaim", "placeturn", "pkcorner", "adsample", "loadvideo", "lang_name", "inplace", "leave", "lang_leave", "readyup", "lang_signin", "autosign", "assets", "combos", "analytics", "lang_consent", "menu_after", "spectate", "lang_gear", "cuepicks", "pvp", "table_resize", "iconsets", "iconbreak"]
	for s in steps:
		if only != "" and not (s in only.split(",")):
			continue
		if only == "" and s in ["perf", "ios_check", "store", "breakview", "pkbake", "signin_device", "assets", "combos", "cuepicks", "pvp", "iconsets", "iconbreak"]:
			continue     # (measuring only: --only=perf; ios_check runs on an iPhone / the iOS simulator; signin_device on a phone)
		Game.world_ready = "studio" if s != "world" else ""   # (v1.1.15: the world is chosen; the "world" step tests choosing it)
		# (the steps about placing the cue ball see Play in place's placing start for themselves)
		_tour_autoplace = not (s in ["breakpos", "inplace", "hand", "lang", "tutorial", "tut_lang", "world", "lang_name", "lang_gear"])
		await _tour_step(dir, s)
	print("TOUR done")
	get_tree().quit()


## Feed synthetic touches through the real input pipeline for each cue scheme and check a shot fires.
func _input_test() -> void:
	for scheme in Game.SCHEMES:
		Game.set_s("control_scheme", scheme)
		start_match({"mode": "practice"})
		await _wait(1.0)
		var ok := false
		var vp := get_viewport().get_visible_rect().size
		# fine-aim device must actually turn the cue
		var y0: float = game.control.yaw
		var fine_ok := true
		match scheme:
			"pro_dial":
				var w: Control = game.control.get("_wheel")
				var wc := w.get_global_rect().get_center()
				await _mouse(wc, true)
				for k in 8:
					await _mouse_move(wc + Vector2(k * 6.0, 0))
				await _mouse(wc + Vector2(42, 0), false)
			"trackpad":
				var pad: Control = game.control.get("_pad")
				var pc := pad.get_global_rect().get_center()
				await _mouse(pc, true)
				for k in 8:
					await _mouse_move(pc + Vector2(k * 4.0, 0))
				await _mouse(pc + Vector2(28, 0), false)
			"crank":
				var knob: Control = game.control.get("_knob")
				var kc := knob.get_global_rect().get_center()
				await _mouse(kc + Vector2(70, 0), true)
				for k in 12:
					await _mouse_move(kc + Vector2.from_angle(k * 0.4) * 70.0)
				await _mouse(kc + Vector2.from_angle(4.8) * 70.0, false)
			"thumbstick":
				var st: Control = game.control.get("_stick")
				var sc := st.get_global_rect().get_center()
				await _mouse(sc + Vector2(40, 0), true)
				await _wait(0.6)
				await _mouse(sc + Vector2(40, 0), false)
			"ghost_target":
				var mp: Control = game.control.get("_pad")
				var mc := mp.get_global_rect().get_center()
				await _mouse(mc, true)
				for k in 8:
					await _mouse_move(mc + Vector2(k * 8.0, 0))
				await _mouse(mc + Vector2(56, 0), false)
			"orbit_ring":
				var oc: Vector2 = (game.control as ControlOrbitRing).cue_screen()
				var start := oc + Vector2(ControlOrbitRing.RING_R, 0)
				await _touch(0, start, true)
				for k in 8:
					await _drag(0, oc + Vector2.from_angle(k * 0.05) * ControlOrbitRing.RING_R)
				await _touch(0, oc + Vector2.from_angle(0.35) * ControlOrbitRing.RING_R, false)
		if scheme not in ["slingshot", "phone_cue"]:
			var dy := absf(wrapf(float(game.control.yaw) - y0, -PI, PI))
			fine_ok = dy > 1e-5
			print("FINE %s %s (turned %.4f deg)" % ["PASS" if fine_ok else "FAIL", scheme, rad_to_deg(dy)])
		match scheme:
			"slingshot":
				await _touch(0, vp * 0.5, true)
				for k in 12:
					await _drag(0, vp * 0.5 + Vector2(-k * 22.0, k * 6.0))
				await _touch(0, vp * 0.5 + Vector2(-264, 72), false)
			"phone_cue":
				var btn0: Control = (game.control as ControlPhoneCue)._btn
				var bc0 := btn0.get_global_rect().get_center()
				await _mouse(bc0, true)
				await _wait(0.9)
				await _mouse(bc0, false)
			_:
				var piston: Control = game.control.get("_piston")
				var c := piston.get_global_rect().get_center() - Vector2(0, 150)
				await _mouse(c, true)
				for k in 10:
					await _mouse_move(c + Vector2(0, k * 25.0))
				await _mouse(c + Vector2(0, 250), false)
		await _wait(0.15)
		ok = game.state == PoolGame.State.ROLLING or game.shots_total > 0
		ok = ok and fine_ok
		print("INPUT %s %s (state %d, shots %d, power %.2f)" % ["PASS" if ok else "FAIL", scheme, game.state, game.shots_total, game.control.power])
	Game.set_s("control_scheme", "slingshot")


var _touch_at := {}   # finger index -> where it was last (so a simulated drag carries its movement)


func _touch(i: int, p: Vector2, down: bool) -> void:
	var e := InputEventScreenTouch.new()
	e.index = i
	e.position = p
	e.pressed = down
	_touch_at[i] = p
	Input.parse_input_event(e)
	await get_tree().process_frame


func _drag(i: int, p: Vector2) -> void:
	var e := InputEventScreenDrag.new()
	e.index = i
	e.position = p
	e.relative = p - _touch_at.get(i, p)
	_touch_at[i] = p
	Input.parse_input_event(e)
	await get_tree().process_frame


var _last_mouse := Vector2.ZERO


func _mouse(p: Vector2, down: bool) -> void:
	_last_mouse = p
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.position = p
	e.global_position = p
	e.pressed = down
	e.button_mask = MOUSE_BUTTON_MASK_LEFT if down else 0
	Input.parse_input_event(e)
	await get_tree().process_frame


func _mouse_move(p: Vector2) -> void:
	var e := InputEventMouseMotion.new()
	e.position = p
	e.global_position = p
	e.relative = p - _last_mouse
	e.velocity = (p - _last_mouse) * 60.0
	_last_mouse = p
	e.button_mask = MOUSE_BUTTON_MASK_LEFT
	Input.parse_input_event(e)
	await get_tree().process_frame


func _tour_step(dir: String, s: String) -> void:
	match s:
		"menu", "vs_ai", "pass_play", "controls", "settings", "help":
			_end_match()
			_stack.clear()
			go(s)
			await _wait(0.8)
			await _shot(dir, s)
		"practice":
			start_match({"mode": "practice"})
			await _wait(2.2)
			await _shot(dir, "practice")
		"pro_dial", "orbit_ring", "trackpad", "crank", "ghost_target", "thumbstick", "phone_cue":
			Game.set_s("control_scheme", s)
			if game == null:
				start_match({"mode": "practice"})
				await _wait(2.0)
			stage.set_view(Stage.View.OVERVIEW)
			await _wait(1.0)
			await _shot(dir, "scheme_" + s)
			Game.set_s("control_scheme", "slingshot")
		"input":
			await _input_test()
		"world_ar":
			# simulated ARCore, life-size: aim at the floor, place the table standing on it, then walk all the
			# way around it. The table must not move in the world while the camera walks.
			stage.arcore.simulate = true
			stage.arcore.sim_floor = 0.0
			var centre := Vector3(0.0, 0.0, -2.4)
			var walk := {"a": 0.0}
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				var a: float = walk["a"]
				var eye := centre + Vector3(sin(a) * 2.9, 1.5, cos(a) * 2.9)
				return Transform3D(Basis.looking_at(centre + Vector3(0, 0.3, 0) - eye, Vector3.UP), eye)
			Game.set_s("ar_mode", "auto")
			Game.set_s("surface", "floor")
			start_match({"mode": "practice"})
			await _wait(1.5)
			await _shot(dir, "world_ar_preview")
			var pb: Button = hud.get("_ar_place")
			var pc := pb.get_global_rect().get_center()
			await _touch(0, pc, true)
			await _touch(0, pc, false)
			await _wait(0.3)
			var placed_xf: Transform3D = stage.table_root.global_transform
			var drift := 0.0
			var cam_moved := 0.0
			var cam0 := stage.ar_cam.global_position
			for step in [[0.0, "world_ar_front"], [PI * 0.5, "world_ar_side"], [PI * 0.85, "world_ar_back"], [PI * 1.5, "world_ar_other_side"]]:
				walk["a"] = step[0]
				for f in 4:
					await get_tree().process_frame
				drift = maxf(drift, stage.table_root.global_transform.origin.distance_to(placed_xf.origin))
				cam_moved = maxf(cam_moved, stage.ar_cam.global_position.distance_to(cam0))
				await _shot(dir, step[1])
			var on_floor := absf(stage.table_root.global_position.y - float(Game.get_s("table_height")) * stage.table_scale()) < 0.01
			var ok := stage.mode == Stage.Mode.WORLD_AR and stage.placed and drift < 0.001 and cam_moved > 4.0 and on_floor and not stage.floating()
			print("WORLD_AR %s (placed %s, walked %.1f m, table drift %.4f m, standing on floor %s, cloth at %.2f m)" % ["PASS" if ok else "FAIL", str(stage.placed), cam_moved, drift, str(on_floor), stage.table_root.global_position.y])
			stage.arcore.simulate = false
			Game.set_s("surface", "desk")
		"jump":
			# jump shot over a blocker: capture the cue ball in the air
			start_match({"mode": "practice"})
			await _wait(1.5)
			var c := game.cue_index()
			var sim: PoolSim = game.sim
			for i in sim.n:
				if i != c:
					sim.st[i] = PoolSim.ST_POCKETED
					game.views[i].visible = false
			sim.pos[c] = Vector2(-0.5, 0.0)
			var blk := sim.index_of_number(1)
			sim.st[blk] = PoolSim.ST_REST
			sim.pos[blk] = Vector2(-0.3, 0.0)
			game.views[blk].place(sim.pos[blk])
			game.views[c].place(sim.pos[c])
			stage.set_view(Stage.View.AIM)
			game.control.reset_for_turn(0.0)
			await _wait(1.0)
			game.fire(0.0, 0.62, Vector2.ZERO, 40.0)
			var peak := 0.0
			var shot_taken := false
			for k in 120:
				await get_tree().physics_frame
				peak = maxf(peak, game.sim.hz[c])
				if not shot_taken and game.sim.hz[c] > 0.05:
					shot_taken = true
					await _shot(dir, "jump")
			print("JUMP %s (peak %.1f cm)" % ["PASS" if peak > 0.02 else "FAIL", peak * 100.0])
		"account":
			# 30 Nov 2026 (Randy: "auto sign in to the apple account... there shouldnt be any sign up / sign in screen
			# shown... both on apple & google play versions" + "please prompt users to create a username still"): against
			# the in-memory server (Google, Facebook and Apple still on) and the sign-in stand-in (Android: Google Play
			# Games). Play Online is always "Find a match" (with the player rules line); the search signs in by itself
			# (the phone shows nothing) and a new account is asked for its username once; Settings (username, Change,
			# signed in with, no Sign out, delete without a password); a second phone signs in by itself at the start;
			# an email account from before moves to Play Games; a phone without a game account plays as a guest; a player
			# waiting on another version is mentioned. Never an email or password field, or any sign-in button.
			var srv = load("res://tests/fake_server.gd").new()
			Net.fake = srv
			_end_match()
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			var keep_wr := Game.world_ready
			Net.platforms = {}
			Net.set("_auto_at", -1000.0)
			var sp = load("res://tests/signin_standin.gd").new()
			Net.platform_plugin = sp
			Net.signin_plugin = sp
			var res := []
			var said := func() -> String: return str((_screen.get("_msg") as Label).text) if _screen is AccountScreen else ""
			var name_try := func(n: String) -> void:
				(_screen.find_child("AccountUsername", true, false) as LineEdit).text = n
				_screen.call("_submit")
			var no_signin := func() -> bool:
				# nothing to type an email or a password in, and no sign-in button, on the screen shown
				for e in _screen.find_children("*", "LineEdit", true, false):
					var le := e as LineEdit
					if le.is_visible_in_tree() and (le.secret or le.virtual_keyboard_type == LineEdit.KEYBOARD_TYPE_EMAIL_ADDRESS
							or le.placeholder_text in ["Email", "Password"]):
						return false
				for b in _screen.find_children("*", "Button", true, false):
					var t := (b as Button).text
					for w in ["Google", "Facebook", "Apple", "Game Center", "Create account", "Log in", "Sign in", "Sign out", "Continue with", "Email"]:
						if t.contains(w) or t.contains(L.t(w)):
							return false
				return true
			var status := func() -> String: return str((_screen.get("_status") as Label).text) if _screen is MenuScreens.OnlineScreen else ""
			Game.world_ready = "studio"
			# a phone that has been playing without an account
			Game.progress = Game.fresh_progress()
			Game.progress["xp"] = 1200
			await Net.ensure_player()
			await Net.push_progress()
			var anon := str(Game.progress.get("player", ""))
			sp.platform_answer = "pg:pgc-701-PoolKing\nPool King"
			_stack.clear()
			go("menu")
			go("online")
			await _wait(0.4)
			var find: Button = _screen.get("_find")
			var rules_row: Control = _screen.find_child("OnlineRules", true, false)
			res.append(["Play Online without an account: 'Find a match', the player rules line and link under it, no sign-in button or field",
				not Net.signed_in() and find.text == "Find a match" and rules_row != null and rules_row.is_visible_in_tree()
				and _screen.find_child("OnlineRulesLink", true, false) != null and no_signin.call()])
			await _shot(dir, "account_online")
			find.pressed.emit()
			await _wait(1.2)
			var uf: LineEdit = _screen.find_child("AccountUsername", true, false) if _screen else null
			var ps: Array = sp.last("platformSignIn")
			res.append(["... the search signs in with Play Games by itself (its own screen not allowed): a new account with this phone's player and its 1,200 XP",
				ps.size() == 3 and ps[2] == false and Net.signed_in() and Net.provider() == "playgames" and srv.accounts.has("playgames:701")
				and str(Game.progress["player"]) == anon and Game.xp() == 1200])
			res.append(["... then the username is asked once, the Play Games name filled in ('PoolKing'), the rules line under it, nothing else",
				_screen is AccountScreen and uf != null and uf.text == "PoolKing" and (_screen.find_child("AccountRules", true, false) as Control).is_visible_in_tree()
				and _screen.find_child("AccountRulesLink", true, false) != null and no_signin.call()])
			await _shot(dir, "account_create")
			name_try.call("f u. ck")
			await _wait(0.2)
			res.append(["a username with a swear word in it is refused ('f u. ck')", said.call() == NameFilter.message("words") and Net.need_name()])
			await _shot(dir, "account_bad_name")
			name_try.call("Admin")
			await _wait(0.2)
			res.append(["'Admin' is refused", said.call() == NameFilter.message("reserved")])
			name_try.call("ab")
			await _wait(0.2)
			res.append(["a 2-letter username is refused", said.call() == NameFilter.message("short")])
			name_try.call("Pool Shark")
			await _wait(0.6)
			res.append(["the username is saved (phone and server), back on Play Online", Net.username() == "Pool Shark" and not Net.need_name()
				and str(srv.accounts["playgames:701"]["username"]) == "Pool Shark" and _screen is MenuScreens.OnlineScreen])
			res.append(["the player's own name is the username", Game.player_name(0) == "Pool Shark"])
			var pill_r: Rect2 = (_toast_lbl.get_parent() as Control).get_global_rect()
			res.append(["'Your username is now Pool Shark' on a pill above the screen, inside the window", _toast_wrap.modulate.a > 0.5
				and _toast_lbl.text == L.t("Your username is now %s") % "Pool Shark" and ui_root.get_child(-1) == _toast_wrap
				and Rect2(Vector2.ZERO, ui_root.size).encloses(pill_r) and pill_r.size.x < ui_root.size.x * 0.8])
			await _shot(dir, "account_online_signed_in")
			# 29 Nov 2026 (Randy's iPhone): the server answers "no" to the search -> not "check your internet"
			srv.refuse["queue"] = "storage unavailable"
			(_screen.get("_find") as Button).pressed.emit()
			await _wait(1.2)
			res.append(["a search the server says no to: 'Something went wrong on the game server', not 'check your internet'",
				status.call() == "Something went wrong on the game server. Please try again in a moment." and not bool(_screen.get("_searching"))])
			go("settings")
			await _wait(0.4)
			var urow: Control = _screen.find_child("SettingsUsername", true, false)
			var who: Label = _screen.find_child("SettingsSignedIn", true, false)
			var has_del := false
			for b in _screen.find_children("*", "Button", true, false):
				has_del = has_del or (b as Button).text == "Delete account"
			res.append(["Settings: the username with Change, 'Signed in with Google Play Games', Delete account, no Sign out or sign-in button",
				urow != null and urow.is_visible_in_tree() and _screen.find_child("SettingsChangeUsername", true, false) != null and who != null
				and who.text == L.t("Signed in with %s") % "Google Play Games" and has_del and no_signin.call()])
			await _shot(dir, "account_settings")
			# change it: a taken one, a blocked one, then a good one
			srv.accounts["other@example.com"] = {"player": "p999", "pass": "x".sha256_text(), "username": "Cue Master", "flag": false, "rules": true}
			(_screen.find_child("SettingsChangeUsername", true, false) as Button).pressed.emit()
			await _wait(0.4)
			res.append(["Change opens the username screen (the username only)", _screen is AccountScreen
				and (_screen.find_child("AccountUsername", true, false) as LineEdit).text == "Pool Shark" and no_signin.call()])
			name_try.call("cue_master")
			await _wait(0.4)
			res.append(["a name someone has (written differently) is taken", said.call() == NameFilter.message("taken")])
			name_try.call("Сука Блять")
			await _wait(0.3)
			res.append(["a Russian swear word is refused", said.call() == NameFilter.message("words")])
			await _shot(dir, "account_change_name")
			name_try.call("Shark Two")
			await _wait(0.5)
			res.append(["the new username is saved", Net.username() == "Shark Two" and str(srv.accounts["playgames:701"]["username"]) == "Shark Two"
				and not (_screen is AccountScreen)])
			srv.accounts.erase("other@example.com")
			# a second phone: nothing on it yet; at the start it signs in to the same account by itself, nothing shown
			Game.progress = Game.fresh_progress()
			Game.progress_changed.emit()
			sp.platform_answer = "pg:pgc-701\nPool King"
			_stack.clear()
			go("menu")
			await _auto_sign_in()
			await _wait(0.5)
			res.append(["a second phone at the start: signed in by itself to the same account and player (1,200 XP, 'Shark Two'), still on the menu, 'Signed in as Shark Two'",
				Net.signed_in() and Net.username() == "Shark Two" and str(Game.progress["player"]) == anon and Game.xp() == 1200
				and _screen is MenuScreens.MainMenu and _toast_lbl.text == L.t("Signed in as %s") % "Shark Two"])
			# an email account from before 29 Nov: the start moves it to Play Games, its progress with it; a new account
			# there, so its username is asked
			Game.progress = Game.fresh_progress()
			await Net.sign_up("old@example.com", "secret12", "Old Timer")
			Game.progress["xp"] = 300
			await Net.push_progress()
			Net.set("_auto_at", -1000.0)
			sp.platform_answer = "pg:pgc-702-Legacy\nLegacy"
			_stack.clear()
			go("menu")
			await _auto_sign_in()
			await _wait(0.5)
			uf = _screen.find_child("AccountUsername", true, false) if _screen else null
			res.append(["an email account from before: moved to Play Games at the start (300 XP with it), its username asked ('Legacy' filled in)",
				Net.provider() == "playgames" and Net.email() == "" and srv.accounts.has("playgames:702") and Game.xp() == 300
				and _screen is AccountScreen and uf != null and uf.text == "Legacy"])
			(_screen.find_child("AccountLater", true, false) as Button).pressed.emit()
			await _wait(0.3)
			# no game account on the phone: nothing shown at the start; Settings says where to sign in; online as a guest
			Game.progress = Game.fresh_progress()
			Game.progress_changed.emit()
			Net.set("_auto_at", -1000.0)
			sp.platform_answer = "none"
			_stack.clear()
			go("menu")
			await _auto_sign_in()
			await _wait(0.4)
			res.append(["no game account on the phone: at the start nothing is shown, the menu stays", _screen is MenuScreens.MainMenu and not Net.signed_in()])
			go("settings")
			await _wait(0.4)
			var how: Label = _screen.find_child("SettingsSignInHow", true, false)
			res.append(["... Settings: 'Not signed in' and where to sign in, no button for it", how != null and how.is_visible_in_tree()
				and how.text == L.t("Sign in to %s on this phone to keep your progress on all your phones.") % "Google Play Games"
				and _screen.find_child("SettingsSignIn", true, false) == null and no_signin.call()])
			await _shot(dir, "account_settings_guest")
			_stack.clear()
			go("menu")
			go("online")
			await _wait(0.4)
			(_screen.get("_find") as Button).pressed.emit()
			await _wait(2.0)
			var in_q := false
			for q in srv.queue:
				in_q = in_q or q["player"] == str(Game.progress.get("player", ""))
			res.append(["... Play Online: 'Find a match' searches as a guest (no account, nothing asked)", _screen is MenuScreens.OnlineScreen
				and bool(_screen.get("_searching")) and not Net.signed_in() and Net.registered() and in_q
				and status.call().begins_with(L.t("Looking for an opponent… %d s").split("%")[0])])
			await _shot(dir, "account_guest_search")
			_screen.call("_cancel")
			await _wait(0.3)
			# delete the account: one more tap, no password
			Net.set("_auto_at", -1000.0)
			sp.platform_answer = "pg:pgc-701\nPool King"
			await Net.auto_sign_in(true)
			_stack.clear()
			go("menu")
			go("settings")
			await _wait(0.4)
			for b in _screen.find_children("*", "Button", true, false):
				if (b as Button).text == "Delete account":
					(b as Button).pressed.emit()
			await _wait(0.3)
			var pw_seen := false
			for e in _screen.find_children("*", "LineEdit", true, false):
				if (e as LineEdit).secret and (e as LineEdit).is_visible_in_tree():
					pw_seen = true
			res.append(["Delete account asks no password", Net.signed_in() and not pw_seen])
			await _shot(dir, "account_delete")
			(_screen.find_child("SettingsDeleteForGood", true, false) as Button).pressed.emit()
			await _wait(0.8)
			res.append(["Delete for good -> the account and its player are gone, signed out", not srv.accounts.has("playgames:701")
				and not srv.players.has(anon) and not Net.signed_in()])
			# Play Online: someone is waiting on another version
			Net.set("_auto_at", -1000.0)
			sp.platform_answer = "pg:pgc-703-SecondShark\nSecond"
			Game.progress = Game.fresh_progress()
			await Net.auto_sign_in(true)
			await Net.set_username("Second Shark", true)
			var old = load("res://tests/online_ghost.gd").new()
			old.join(srv, "Old", 40, "1.1.9")
			_stack.clear()
			go("menu")
			go("online")
			await _wait(0.3)
			_screen.call("_search")
			await _wait(2.5)
			res.append(["a player on another version is mentioned while searching", status.call().contains(L.t("Players waiting on another version: %d. Update both phones to the latest version.").split("%")[0])])
			await _shot(dir, "account_other_version")
			_screen.call("_cancel")
			await _wait(0.3)               # let the last calls land on this test's server
			Net.set("_save_in", -1.0)       # and no delayed save afterwards
			Net.platform_plugin = null
			Net.signin_plugin = null
			Net.platforms = {}
			Net.fake = null
			Game.progress = keep_pr
			Game.world_ready = keep_wr
			Game.request_save()
			_stack.clear()
			go("menu")
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("ACCOUNT %s" % ("PASS" if all_ok else "FAIL"))
		"standin":
			# v1.1.15: Play Online finds nobody -> after the search time a match against a stand-in opponent that
			# looks like an online player (name, level, own gear), never called the CPU, paid like online, not counted
			# in the CPU records, not paused by the pause menu.
			var srv = load("res://tests/fake_server.gd").new()
			Net.fake = srv
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			var res := []
			_end_match()
			Game.progress = Game.fresh_progress()
			Game.set_s("ar_mode", "studio")
			await Net.sign_up("standin@example.com", "secret1", "Stand Tester")
			var ai_before := var_to_str([Game.stats.get("games_vs_ai", []), Game.stats.get("wins_vs_ai", [])])
			go("online", true)
			await _wait(0.4)
			_screen.set("standin_after", Vector2(1.5, 2.0))
			_screen.call("_search")
			var waited := 0.0
			while game == null and waited < 30.0:
				srv.now = Time.get_ticks_msec() / 1000.0
				# (24 Nov 2026: the ready-up first)
				if _screen is MenuScreens.OnlineScreen and bool(_screen.get("_readying")) and not bool(_screen.get("_me_ready")):
					_screen.call("_press_ready")
				await _wait(0.2)
				waited += 0.2
			res.append(["nobody else searching -> a match starts after the search time and the ready-up (%.1f s)" % waited, game != null and not game.fill_in.is_empty() and not game.online])
			if game != null:
				await _wait(1.5)
				var nm := str(game.player_names[1])
				var base_name := nm.rstrip("0123456789")
				res.append(["the opponent has a screen name from the list (%s), level %d" % [nm, int(game.fill_in.get("level", -1))],
					(nm in FillIn.all_names() or base_name in FillIn.all_names()) and not "CPU" in nm.to_upper()])
				var hud_title := str(hud.call("_title_text"))
				res.append(["the match is headed '8-BALL · ONLINE' (%s)" % hud_title, hud_title == "8-BALL · ONLINE"])
				var cpu_words := []
				for n in get_tree().root.find_children("*", "Label", true, false):
					var lb := n as Label
					if lb.is_visible_in_tree() and ("CPU" in lb.text or "KI" == lb.text):
						cpu_words.append(lb.text)
				res.append(["no text on screen calls it the CPU %s" % str(cpu_words), cpu_words.is_empty()])
				res.append(["it pays like an online match (XP mode '%s')" % game.xp_mode(), game.xp_mode() == "online"])
				res.append(["it brings its own cue (%s)" % str(game.cue_skins[1]), str(game.cue_skins[1]) == str(Catalog.cue(str(game.fill_in["cue"]))["id"])])
				await _shot(dir, "standin_match")
				pause()
				await _wait(0.3)
				res.append(["the pause menu doesn't stop the match (as online)", not get_tree().paused])
				resume()
				# their turn: they take a moment, as a person does
				if not game.plays_here(game.current):
					var thought := 0.0
					while game.state == PoolGame.State.AI_THINK and thought < 20.0:
						await _wait(0.1)
						thought += 0.1
					res.append(["on their turn they take a person's moment before striking (%.1f s)" % thought, thought >= 0.6])
				game.rules.winner = 0
				game.call("_finish", 0, "Sank the 8!")
				await _wait(1.2)
				var r2: Dictionary = _results.get("res") if _results else {}
				res.append(["the result screen says ONLINE and offers 'New opponent'", _results != null and bool(r2.get("online", false)) and not bool(r2.get("vs_ai", true))])
				res.append(["the CPU records are unchanged", var_to_str([Game.stats.get("games_vs_ai", []), Game.stats.get("wins_vs_ai", [])]) == ai_before])
				await _shot(dir, "standin_results")
			_close_overlays()
			_end_match()
			Net.fake = null
			Net.set("_save_in", -1.0)
			Game.progress = keep_pr
			Game.request_save()
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("STANDIN %s" % ("PASS" if all_ok else "FAIL"))
		"analytics":
			# 27 Nov 2026 (Randy: "prepare firebase & events like this"): the events the game logs (Analytics.recent),
			# and the consent question where the law asks for one first (the phone's region; Analytics.test_region).
			var res := []
			var chk := func(what: String, good: bool, info := ""):
				res.append([what + ("  " + info if info != "" else ""), good])
			var ev := func(name: String) -> Dictionary:
				var e: Array = Analytics.last(name)
				return e[1] if not e.is_empty() else {}
			var keep_consent: String = str(Game.get_s("analytics_consent"))
			Game.set_s("ar_mode", "studio")
			Game.world_ready = "studio"
			# --- consent: an EEA phone that has not answered yet is asked on the main menu; nothing is sent meanwhile
			Analytics.test_region = "DE"
			Game.set_s("analytics_consent", "")
			chk.call("a German phone: asked first, not collecting", Analytics.needs_asking() and not Analytics.collecting())
			Analytics.log_event("test_before", {})
			chk.call("an event before the answer is not sent", Analytics.last("test_before").size() == 3 and Analytics.last("test_before")[2] == false)
			_stack.clear()
			go("menu")
			await _wait(0.5)
			chk.call("the menu is the place to ask", consent_due())
			open_consent()
			await _wait(1.0)
			var cp: Control = overlay_host.get_node_or_null("ConsentPopup")
			chk.call("the question shows, two answers the same size", cp != null and cp.find_child("ConsentYes", true, false) != null
				and (cp.find_child("ConsentYes", true, false) as Control).size == (cp.find_child("ConsentNo", true, false) as Control).size)
			await _shot(dir, "analytics_1_consent")
			if cp:
				(cp.find_child("ConsentNo", true, false) as Button).pressed.emit()
			await _wait(0.3)
			chk.call("'Don't allow' -> not collecting, not asked again", not Analytics.collecting() and not Analytics.needs_asking() and str(Game.get_s("analytics_consent")) == "no")
			Analytics.set_consent(true)
			chk.call("the Settings switch turns it on", Analytics.collecting() and Analytics.count("analytics_consent") >= 1)
			Analytics.test_region = "US"
			Game.set_s("analytics_consent", "")
			chk.call("a US phone: not asked, collecting until turned off", not Analytics.needs_asking() and Analytics.collecting())
			# --- names are made Firebase-legal and every event says which game
			Analytics.log_event("Bad Name-1!", {"Long Value": "x".repeat(150), "flag": true})
			var bad: Array = Analytics.recent.back()
			chk.call("names cleaned, values cut to 100, bools as 1/0, game = pool", bad[0] == "bad_name_1_" and str(bad[1]["long_value"]).length() == 100 and bad[1]["flag"] == 1 and bad[1]["game"] == "pool", str(bad[0]))
			# --- practice: start, then leave
			start_match({"mode": "practice"})
			await _wait(1.0)
			var ms: Dictionary = ev.call("match_start")
			chk.call("practice: match_start mode practice, ar off, opponent none", ms.get("mode") == "practice" and ms.get("ar") == "off" and ms.get("opponent") == "none", str(ms))
			quit_to("menu")
			await _wait(0.4)
			var mq: Dictionary = ev.call("match_quit")
			var me: Dictionary = ev.call("match_end")
			chk.call("leaving: match_quit + match_end abandoned", mq.get("mode") == "practice" and me.get("result") == "abandoned", str(me))
			# --- against the CPU: a win, the score screen offers a rematch, the rematch starts a new match
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
			await _wait(1.0)
			ms = ev.call("match_start")
			chk.call("vs CPU: match_start mode solo, opponent cpu, ai_level", ms.get("mode") == "solo" and ms.get("opponent") == "cpu" and ms.get("ai_level") == 1, str(ms))
			game.stat_pots[0] = 7
			game.stat_fouls[0] = 1
			game.shots_total = 19
			game.rules.winner = 0
			game.call("_finish", 0, "Sank the 8!")
			await _wait(1.5)
			me = ev.call("match_end")
			chk.call("the win: match_end result win, shots, balls potted, fouls, end", me.get("result") == "win" and me.get("shots") == 19 and me.get("balls_potted") == 7 and me.get("fouls") == 1 and me.get("end") == "eight_ball", str(me))
			chk.call("rematch_offered", ev.call("rematch_offered").get("mode") == "solo")
			var n_start := Analytics.count("match_start")
			after_results("restart")
			await _wait(1.0)
			chk.call("Rematch: rematch_accepted, a new match_start", ev.call("rematch_accepted").get("mode") == "solo" and Analytics.count("match_start") == n_start + 1)
			quit_to("menu")
			await _wait(0.4)
			# --- the tutorial: begin, skip
			start_match({"mode": "practice", "tutorial": TUTORIAL_VERSION})
			await _wait(1.2)
			chk.call("tutorial_begin with the version", ev.call("tutorial_begin").get("version") == TUTORIAL_VERSION)
			var tut: Tutorial = hud.get_node_or_null("Tutorial") if hud else null
			if tut:
				tut.skip()
			await _wait(0.5)
			chk.call("Skip: tutorial_skip", ev.call("tutorial_skip").get("version") == TUTORIAL_VERSION)
			# --- online, nobody there: the search, the stand-in ("bot"), the ready-up, the match
			var srv = load("res://tests/fake_server.gd").new()
			Net.fake = srv
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			Game.progress = Game.fresh_progress()
			await Net.sign_up("analytics@example.com", "secret1", "Stats Tester")
			_stack.clear()
			go("online")
			await _wait(0.4)
			chk.call("screen_view for Play Online", ev.call("screen_view").get("screen_name") == "online")
			_screen.set("standin_after", Vector2(1.0, 1.5))
			_screen.call("_search")
			var w := 0.0
			while w < 20.0 and not (_screen is MenuScreens.OnlineScreen and bool(_screen.get("_readying"))):
				srv.now = Time.get_ticks_msec() / 1000.0
				await _wait(0.1)
				w += 0.1
			chk.call("matchmaking_start, then matchmaking_result matched / bot with the wait", Analytics.count("matchmaking_start") >= 1
				and ev.call("matchmaking_result").get("outcome") == "matched" and ev.call("matchmaking_result").get("opponent") == "bot", str(ev.call("matchmaking_result")))
			chk.call("lobby_joined bot", ev.call("lobby_joined").get("opponent") == "bot")
			if _screen is MenuScreens.OnlineScreen:
				_screen.set("_opp_ready", true)
				(_screen.find_child("ReadyButton", true, false) as Button).pressed.emit()
			await _wait(1.5)
			chk.call("both ready: lobby_left ready", ev.call("lobby_left").get("reason") == "ready", str(ev.call("lobby_left")))
			ms = ev.call("match_start")
			chk.call("the stand-in match: match_start online / bot", ms.get("mode") == "online" and ms.get("opponent") == "bot", str(ms))
			quit_to("menu")
			await _wait(0.4)
			chk.call("leaving it: match_quit online", ev.call("match_quit").get("mode") == "online")
			# --- the search given up
			go("online")
			await _wait(0.4)
			_screen.set("standin_after", Vector2(50.0, 55.0))
			_screen.call("_search")
			await _wait(1.0)
			_screen.call("_cancel")
			await _wait(0.2)
			chk.call("Cancel: matchmaking_result cancelled", ev.call("matchmaking_result").get("outcome") == "cancelled")
			# --- AR: the table put down, AR given up, the camera refused
			Analytics.ar_placing()
			stage.place_table()
			chk.call("ar_placement success", ev.call("ar_placement").get("success") == 1)
			Analytics.ar_placing()
			Analytics.ar_placement(false, "back")
			chk.call("ar_placement given up", ev.call("ar_placement").get("success") == 0 and ev.call("ar_placement").get("placement") == "back")
			stage.call("_block_ar", "permission")
			chk.call("camera refused: camera_permission_result denied, ar_mode_set off / camera_denied", ev.call("camera_permission_result").get("result") == "denied"
				and ev.call("ar_mode_set").get("reason") == "camera_denied")
			stage.set_mode(Stage.Mode.STUDIO)
			# --- rewarded adverts (stand-ins)
			Game.set_s("ad_standins", true)
			var ads_done := [0]
			Game.set_s("ad_sample", false)
			Ads.show("xp_chest", func(): ads_done[0] += 1)
			await _wait(3.6)       # (a stand-in can't be closed for 3 s, like a real advert)
			for b in Ads.find_children("*", "Button", true, false):
				if (b as Button).text.begins_with(L.t("Continue")) and not (b as Button).disabled:
					(b as Button).pressed.emit()
			await _wait(0.3)
			Game.set_s("ad_standins", false)
			var rc: Dictionary = ev.call("rewarded_completed")
			chk.call("a rewarded advert watched: rewarded_completed xp_chest, marked as a sample", ads_done[0] == 1 and rc.get("placement") == "xp_chest" and rc.get("sample") == 1, str(rc))
			Net.fake = null
			Game.progress = keep_pr
			Game.set_s("analytics_consent", keep_consent)
			Analytics.test_region = ""
			_stack.clear()
			go("menu")
			var ok := res.filter(func(r): return r[1]).size()
			for r in res:
				print("  %s %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("ANALYTICS %s (%d/%d)" % ["PASS" if ok == res.size() else "FAIL", ok, res.size()])
		"readyup":
			# 24 Nov 2026 (Randy): the stand-in comes after 45-60 s of searching; a ready-up between finding an opponent
			# and the match: a green gradient Ready button with a light green outline, "Waiting for opponent to be ready
			# (N)", the match starting by itself 20 s after the opponent was found; a stand-in tapping Ready 1-3 s after
			# the player. Then the same with a real player (tests/online_ghost.gd): they ready first, they leave the
			# ready-up (back to searching), this player leaves it (they are told).
			var srv = load("res://tests/fake_server.gd").new()
			var Ghost = load("res://tests/online_ghost.gd")
			Net.fake = srv
			_end_match()
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			Game.progress = Game.fresh_progress()
			Game.set_s("ar_mode", "studio")
			await Net.sign_up("readyup@example.com", "secret1", "Ready Tester")
			var res := []
			var chk := func(what: String, good: bool, info: String):
				res.append([what + ("  " + info if info != "" else ""), good])
			var scr_of := func() -> Control:
				return _screen if _screen is MenuScreens.OnlineScreen else null
			var wait_ready := func(limit: float, tick: Callable = Callable()) -> bool:
				var w := 0.0
				while w < limit:
					srv.now = Time.get_ticks_msec() / 1000.0
					if tick.is_valid():
						tick.call()
					var s0: Control = scr_of.call()
					if s0 and bool(s0.get("_readying")):
						return true
					await _wait(0.1)
					w += 0.1
				return false
			# --- the search time: 45-60 s, different every time
			_stack.clear()
			go("online")
			await _wait(0.4)
			var gives := []
			for k in 6:
				_screen.set("_give_up", -1.0)
				_screen.call("_search")
				var w0 := 0.0
				while float(_screen.get("_give_up")) < 0.0 and w0 < 5.0:
					await _wait(0.1)
					w0 += 0.1
				gives.append(snappedf(float(_screen.get("_give_up")), 0.1))
				_screen.call("_cancel")
				await _wait(0.2)
			var uniq := {}
			for x in gives:
				uniq[x] = true
			chk.call("a stand-in comes after 45-60 s of searching, never the same", gives.all(func(x): return x >= 45.0 and x <= 60.0) and gives.size() == 6 and uniq.size() == 6, str(gives))
			# --- a stand-in: the ready-up
			_screen.set("standin_after", Vector2(1.0, 1.5))
			_screen.call("_search")
			var got: bool = await wait_ready.call(20.0)
			var sc: Control = scr_of.call()
			chk.call("nobody came -> 'Opponent found!' and the ready-up", got and sc != null and str((sc.find_child("OnlineStatus", true, false) as Label).text) == "Opponent found!", "")
			if got:
				sc.call("test_hold", true)
				var on: Label = sc.find_child("ReadyOppName", true, false)
				var ol: Label = sc.find_child("ReadyOppLevel", true, false)
				var ost: Label = sc.find_child("ReadyOppState", true, false)
				var rb: Button = sc.find_child("ReadyButton", true, false)
				var stl: Label = sc.find_child("ReadyStarts", true, false)
				var fl: Dictionary = sc.get("_fill")
				chk.call("the stand-in's name and level, as a player's (%s, %s), not ready yet" % [on.text, ol.text], on.text == str(fl.get("name", "?")) and not "CPU" in on.text.to_upper() and ol.text == L.t("LEVEL %d") % int(fl.get("level", 0)) and ost.text == "Not ready yet", "")
				var sb := rb.get_theme_stylebox("normal")
				chk.call("the Ready button: green, a lighter green gradient, a light green outline", rb.is_visible_in_tree() and rb.text == "Ready" and sb is GradientBox
					and (sb as GradientBox).top.v > (sb as GradientBox).bottom.v and (sb as GradientBox).top.g > 0.8 and (sb as GradientBox).border > 0.0 and (sb as GradientBox).border_color.g > 0.9,
					"%s -> %s, outline %s" % [str((sb as GradientBox).top.to_html(false)) if sb is GradientBox else "?", str((sb as GradientBox).bottom.to_html(false)) if sb is GradientBox else "", str((sb as GradientBox).border_color.to_html(false)) if sb is GradientBox else ""])
				chk.call("not ready: 'The match starts in 20 s'", stl.is_visible_in_tree() and (stl.text == L.t("The match starts in %d s") % 20 or stl.text == L.t("The match starts in %d s") % 19), stl.text)
				await _shot(dir, "ready_1_found")
				sc.call("test_hold", false)
				var t_press := Time.get_ticks_msec()
				rb.pressed.emit()
				var si_at := int(sc.get("_si_ready_at"))
				var delay := (si_at - t_press) / 1000.0
				chk.call("the stand-in taps Ready 1-3 s after the player (%.2f s)" % delay, delay >= 0.99 and delay <= 3.01, "")
				sc.call("test_hold", true)
				var wl: Label = sc.find_child("ReadyWaiting", true, false)
				chk.call("ready -> the button goes, 'Waiting for opponent to be ready (N)'", not rb.is_visible_in_tree() and wl.is_visible_in_tree()
					and (wl.text == L.t("Waiting for opponent to be ready (%d)") % 20 or wl.text == L.t("Waiting for opponent to be ready (%d)") % 19), wl.text)
				await _shot(dir, "ready_2_waiting")
				sc.call("test_hold", false)
				var nm_ready := on.text
				var w1 := 0.0
				while game == null and w1 < 10.0:
					await _wait(0.1)
					w1 += 0.1
				chk.call("then the stand-in is ready and the match starts, against the same name", game != null and not game.fill_in.is_empty() and str(game.player_names[1]) == nm_ready, str(game.player_names[1]) if game else "")
				if game:
					await _wait(1.0)
					# a username of the longest kind is made smaller on its card, not cut (24 Nov 2026)
					game.fill_in["name"] = "lethokuhle.kumar"
					hud.call("on_language_changed")
					await _wait(0.3)
					var fits := true
					var sizes := []
					for c in (hud.get("_cards") as Array):
						var nl: Label = c["name"]
						var fsz := nl.get_theme_font_size("font_size")
						sizes.append(fsz)
						fits = fits and nl.get_theme_font("font").get_string_size(nl.text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz).x <= nl.size.x + 1.0
					chk.call("a 16-letter username fits its card in the match (font sizes %s)" % str(sizes), fits and sizes.size() == 2 and int(sizes[1]) < 34 and int(sizes[0]) == 34, "")
					await _shot(dir, "ready_3_match")
			_end_match()
			# --- nobody taps Ready: the match starts by itself (the 20 s shortened to 4 here)
			_stack.clear()
			go("online")
			await _wait(0.4)
			_screen.set("standin_after", Vector2(1.0, 1.5))
			_screen.set("ready_seconds", 4.0)
			_screen.call("_search")
			got = await wait_ready.call(20.0)
			var t_found := Time.get_ticks_msec()
			sc = scr_of.call()
			var left0: float = float(sc.call("ready_left")) if sc else -1.0
			var w2 := 0.0
			while game == null and w2 < 15.0:
				await _wait(0.1)
				w2 += 0.1
			var took := (Time.get_ticks_msec() - t_found) / 1000.0
			chk.call("nobody taps Ready -> the match starts by itself when the time is up (after %.1f s; %.1f s were left)" % [took, left0], got and game != null and left0 > 3.0 and left0 <= 4.0 and took >= left0 - 0.05 and took < left0 + 3.0, "")
			_end_match()
			chk.call("the ready-up waits 20 s by default", MenuScreens.OnlineScreen.READY_SECONDS == 20.0 and MenuScreens.OnlineScreen.STANDIN_READY_DELAY == Vector2(1, 3)
				and MenuScreens.OnlineScreen.STANDIN_AFTER == Vector2(45, 60), "")
			# --- a real player who readies first
			var ghost = Ghost.new()
			ghost.ready_in = 0
			ghost.join(srv, "Ghost", 9000, Net.ONLINE_VERSION)
			_stack.clear()
			go("online")
			await _wait(0.4)
			_screen.call("_search")
			got = await wait_ready.call(20.0, func(): ghost.tick("Ghost", 9000, Net.ONLINE_VERSION))
			sc = scr_of.call()
			var w3 := 0.0
			while got and sc and not bool(sc.get("_opp_ready")) and w3 < 10.0:
				srv.now = Time.get_ticks_msec() / 1000.0
				ghost.tick("Ghost", 9000, Net.ONLINE_VERSION)
				await _wait(0.1)
				w3 += 0.1
			if got and sc:
				sc.call("test_hold", true)
				var ost2: Label = sc.find_child("ReadyOppState", true, false)
				var on2: Label = sc.find_child("ReadyOppName", true, false)
				chk.call("a player found: their username, 'Ready' when they tap it, my Ready button still there", on2.text == "Ghost" and ost2.text == "Ready to play"
					and (sc.find_child("ReadyButton", true, false) as Button).is_visible_in_tree() and (sc.find_child("ReadyStarts", true, false) as Label).is_visible_in_tree(), "%s / %s" % [on2.text, ost2.text])
				await _shot(dir, "ready_4_opp_ready")
				sc.call("test_hold", false)
				(sc.find_child("ReadyButton", true, false) as Button).pressed.emit()
				var w4 := 0.0
				while game == null and w4 < 5.0:
					await _wait(0.1)
					w4 += 0.1
				chk.call("both ready -> the online match starts at once", game != null and game.online and w4 < 1.5, "%.1f s" % w4)
				# ... and then they leave the ready-up a moment too late (their Back crossed the start): no match here
				var xp_v := Game.xp()
				var played := int(Game.progress.get("matches", 0))
				ghost._send("cancel", {})
				for k in 4:
					srv.now = Time.get_ticks_msec() / 1000.0
					ghost.tick("Ghost", 9000, Net.ONLINE_VERSION)
					await _wait(0.2)
				ghost.left = true
				chk.call("the other phone was told this player is ready", ghost.readies_seen == 1, str(ghost.readies_seen))
				var w8 := 0.0
				var sv: Control = null
				while w8 < 10.0:
					srv.now = Time.get_ticks_msec() / 1000.0
					sv = scr_of.call()
					if sv and str((sv.find_child("OnlineStatus", true, false) as Label).text).begins_with(L.t("Your opponent left before the match. Looking for another opponent…")):
						break
					await _wait(0.1)
					w8 += 0.1
				chk.call("they leave as the match begins (no shot played) -> no match, no win, no XP; looking again", game == null and sv != null and bool(sv.get("_searching")) and w8 < 10.0
					and Game.xp() == xp_v and int(Game.progress.get("matches", 0)) == played, "")
				if sv:
					sv.call("_cancel")
			else:
				chk.call("a player found: the ready-up", false, "")
			_end_match()
			# --- the other player leaves the ready-up: back to searching, and the next one is found
			var g2 = Ghost.new()
			g2.ready_in = 3
			g2.cancel_ready = true
			g2.join(srv, "Leaver", 9000, Net.ONLINE_VERSION)
			_stack.clear()
			go("menu")
			go("online")
			await _wait(0.4)
			_screen.call("_search")
			got = await wait_ready.call(20.0, func(): g2.tick("Leaver", 9000, Net.ONLINE_VERSION))
			sc = scr_of.call()
			var w5 := 0.0
			while sc and bool(sc.get("_readying")) and w5 < 10.0:
				srv.now = Time.get_ticks_msec() / 1000.0
				g2.tick("Leaver", 9000, Net.ONLINE_VERSION)
				await _wait(0.1)
				w5 += 0.1
			var w6 := 0.0
			while sc and w6 < 6.0 and not str((sc.find_child("OnlineStatus", true, false) as Label).text).contains(L.t("Looking for an opponent… %d s").split("…")[0]):
				srv.now = Time.get_ticks_msec() / 1000.0
				await _wait(0.1)
				w6 += 0.1
			var stt: String = str((sc.find_child("OnlineStatus", true, false) as Label).text) if sc else ""
			chk.call("they leave the ready-up -> 'Your opponent left before the match', searching again", got and sc != null and bool(sc.get("_searching")) and not bool(sc.get("_readying"))
				and stt.begins_with(L.t("Your opponent left before the match. Looking for another opponent…")) and (sc.find_child("ReadyUp", true, false) as Control).visible == false, stt.replace("\n", " / "))
			if sc:
				await _shot(dir, "ready_5_opp_left")
			var g3 = Ghost.new()
			g3.ready_in = -1
			g3.join(srv, "Next One", 9000, Net.ONLINE_VERSION)
			got = await wait_ready.call(20.0, func(): g3.tick("Next One", 9000, Net.ONLINE_VERSION))
			sc = scr_of.call()
			chk.call("... and the next player looking is found", got and sc != null and (sc.find_child("ReadyOppName", true, false) as Label).text == "Next One", "")
			# --- this player leaves the ready-up (Back): the other phone is told
			if sc:
				back()
				var w7 := 0.0
				while w7 < 3.0 and g3.cancels_seen == 0:
					srv.now = Time.get_ticks_msec() / 1000.0
					g3.tick("Next One", 9000, Net.ONLINE_VERSION)
					await _wait(0.1)
					w7 += 0.1
				chk.call("Back during the ready-up -> the other phone is told (it goes back to looking), no match here", g3.cancels_seen == 1 and game == null, str(g3.cancels_seen))
			_end_match()
			_stack.clear()
			go("menu")
			Net.fake = null
			Net.set("_save_in", -1.0)
			Game.progress = keep_pr
			Game.request_save()
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("READYUP %s" % ("PASS" if all_ok else "FAIL"))
		"autosign":
			# 30 Nov 2026 (Randy: "i wanted the game to auto sign in to the apple account... there should not be any account
			# similar to how among us does it... there shouldnt be any sign up / sign in screen shown... both on apple &
			# google play versions" + "please prompt users to create a username still"): at the start the phone's game
			# account signs in by itself, the phone showing no screen of its own either; only a new account is asked for
			# its username; a phone without one, or a server with it off, stays on the menu and plays as a guest; back in
			# front (after signing in to Game Center in the phone's Settings) it tries again.
			var srv = load("res://tests/fake_server.gd").new()
			Net.fake = srv
			_end_match()
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			var keep_wr := Game.world_ready
			Game.progress = Game.fresh_progress()
			Game.world_ready = "studio"
			Net.platforms = {}
			Net.facebook_on = false
			Net.set("_auto_at", -1000.0)
			var sp = load("res://tests/signin_standin.gd").new()
			Net.platform_plugin = sp
			Net.signin_plugin = sp
			var res := []
			var chk := func(what: String, good: bool, info: String):
				res.append([what + ("  " + info if info != "" else ""), good])
			await Net.ensure_player()
			Game.progress["xp"] = 140
			# --- Android, first start: Play Games signs in by itself -> a new account -> its username, asked once
			sp.platform_answer = "pg:pgc-501-KaiLee\nKai Lee"
			_stack.clear()
			go("menu")
			await _auto_sign_in()
			await _wait(0.5)
			var sc: Control = _screen
			var uf: LineEdit = sc.find_child("AccountUsername", true, false) if sc else null
			var ps: Array = sp.last("platformSignIn")
			chk.call("first start: Play Games asked without a screen of its own (the server's client id), signed in, a new account with this phone's 140 XP",
				ps.size() == 3 and ps[1] == srv.google_client_id and ps[2] == false and Net.signed_in() and Net.provider() == "playgames"
				and srv.accounts.has("playgames:501") and Game.xp() == 140, "%s %s" % [str(ps), Net.provider()])
			chk.call("... the username asked at once, the Play Games name filled in ('KaiLee'), the rules line under it, no sign-in on it",
				sc is AccountScreen and uf != null and uf.text == "KaiLee" and (sc.find_child("AccountRules", true, false) as Control).visible
				and sc.find_child("AccountEmail", true, false) == null and sc.find_child("Social_google", true, false) == null, uf.text if uf else "-")
			await _shot(dir, "autosign_1_name")
			uf.text = "KaiPool"
			(sc.find_child("AccountGo", true, false) as Button).pressed.emit()
			await _wait(1.0)
			chk.call("... the name chosen -> back to the menu, signed in as KaiPool", Net.username() == "KaiPool" and not (_screen is AccountScreen), Net.username())
			# --- the next start: already signed in -> nothing asked, nothing shown
			var n0: int = sp.count("platformSignIn")
			_toast_lbl.text = ""
			_stack.clear()
			go("menu")
			await _auto_sign_in()
			await _wait(0.4)
			chk.call("the next start: already signed in -> Play Games not asked again, no screen, no 'Signed in' pill", sp.count("platformSignIn") == n0
				and _screen is MenuScreens.MainMenu and Net.username() == "KaiPool" and _toast_lbl.text == "", "")
			# --- a new account that says "Not now" to the username: Find a match asks for it again (one username to play online)
			srv.accounts["playgames:501"]["username"] = null
			Game.progress["username"] = ""
			Game.progress["need_name"] = true
			go("online")
			await _wait(0.4)
			(_screen.get("_find") as Button).pressed.emit()
			await _wait(0.4)
			chk.call("an account without a username: Find a match -> the username screen first", _screen is AccountScreen, "")
			(_screen.find_child("AccountUsername", true, false) as LineEdit).text = "KaiPool"
			_screen.call("_submit")
			await _wait(0.8)
			chk.call("... chosen -> Play Online", Net.username() == "KaiPool" and _screen is MenuScreens.OnlineScreen, Net.username())
			# --- no game account on the phone (or it says no): no screen at the start; Play Online is "Find a match" (a guest)
			for ans in ["none", "cancel", "error:boom"]:
				Game.progress = Game.fresh_progress()
				Net.set("_auto_at", -1000.0)
				sp.platform_answer = ans
				_stack.clear()
				go("menu")
				await _auto_sign_in()
				await _wait(0.5)
				chk.call("the phone answers '%s' at the start -> no screen, the menu stays, not signed in" % ans, _screen is MenuScreens.MainMenu and not Net.signed_in(), "")
			go("online")
			await _wait(0.4)
			var fb: Button = _screen.get("_find")
			chk.call("... Play Online: 'Find a match' (no sign-in button)", fb != null and fb.text == "Find a match", fb.text if fb else "-")
			await _shot(dir, "autosign_4_online")
			# --- back in front after signing in to the game account in the phone's Settings: it tries again, by itself
			sp.platform_answer = "pg:pgc-501\nKai Lee"
			Net.set("_auto_at", -1000.0)
			var n1: int = sp.count("platformSignIn")
			notification(NOTIFICATION_APPLICATION_RESUMED)
			await _wait(1.0)
			chk.call("back in front: tried again by itself -> signed in as KaiPool, nothing shown", sp.count("platformSignIn") == n1 + 1 and Net.signed_in()
				and Net.username() == "KaiPool" and _screen is MenuScreens.OnlineScreen, Net.username())
			# --- iPhone: Game Center
			Net.as_ios = true
			sp.as_android = false
			Net.platforms = {}
			sp.platform_answer = "gc:" + JSON.stringify({"url": "https://static.gc.apple.com/public-key/gc-prod-6.cer", "sig": "ok-1", "salt": "c2FsdA==",
				"ts": "1", "team_id": "T:_gc77", "bundle": "com.emeraldvortexgames.emeraldbreak", "alias": "Amara"})
			Game.progress = Game.fresh_progress()
			Net.set("_auto_at", -1000.0)
			await Net.ensure_player()
			_stack.clear()
			go("menu")
			await _auto_sign_in()
			await _wait(0.6)
			sc = _screen
			uf = sc.find_child("AccountUsername", true, false) if sc else null
			ps = sp.last("platformSignIn")
			chk.call("iPhone: Game Center signs in by itself (no screen of its own) -> a new account, its username asked, 'Amara' filled in",
				Net.signed_in() and Net.provider() == "gamecenter" and ps.size() == 3 and ps[2] == false
				and srv.accounts.has("gamecenter:T:_gc77") and sc is AccountScreen and uf != null and uf.text == "Amara", uf.text if uf else "-")
			await _shot(dir, "autosign_3_iphone_name")
			(sc.find_child("AccountLater", true, false) as Button).pressed.emit()
			await _wait(0.3)
			chk.call("... 'Not now' -> the menu; Settings would say 'Signed in with Game Center'", _screen is MenuScreens.MainMenu
				and L.t("Signed in with %s") % Net.provider_name(Net.provider()) == L.t("Signed in with %s") % "Game Center", "")
			# --- the server has the platforms off: not asked at the start, no screen; Play Online searches as a guest
			Game.progress = Game.fresh_progress()
			srv.platforms = {"playgames": false, "gamecenter": false}
			Net.platforms = {}
			Net.set("_auto_at", -1000.0)
			var n2: int = sp.count("platformSignIn")
			_stack.clear()
			go("menu")
			await _auto_sign_in()
			await _wait(0.6)
			chk.call("platforms off on the server -> not asked, no screen", sp.count("platformSignIn") == n2 and _screen is MenuScreens.MainMenu, "")
			go("online")
			await _wait(0.4)
			(_screen.get("_find") as Button).pressed.emit()
			await _wait(2.0)
			chk.call("... Find a match searches as a guest", _screen is MenuScreens.OnlineScreen and bool(_screen.get("_searching")) and not Net.signed_in()
				and sp.count("platformSignIn") == n2, str((_screen.get("_status") as Label).text))
			_screen.call("_cancel")
			await _wait(0.3)
			Net.as_ios = false
			Net.platform_plugin = null
			Net.signin_plugin = null
			Net.platforms = {}
			Net.fake = null
			Net.set("_save_in", -1.0)
			Game.progress = keep_pr
			Game.world_ready = keep_wr
			Game.request_save()
			_stack.clear()
			go("menu")
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("AUTOSIGN %s" % ("PASS" if all_ok else "FAIL"))
		"lang_signin":
			# 30 Nov 2026 (the game signs in by itself; only a new account's username is asked): the account texts in every
			# language, as on Android (Google Play Games) and on an iPhone (Game Center): the username screen, Play Online
			# (Find a match, the player rules line, the server's "no"), Settings as a guest (where to sign in: must be this
			# language's, not the English line) and signed in (deleting without a password), and How to Play (Aiming).
			# --langs=de,ta; pictures for en, ta, ar (--allshots for all)
			var langs := Loc.codes()
			var all_shots := OS.get_cmdline_user_args().has("--allshots")
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					langs = Array(arg.substr(8).split(","))
			var problems := 0
			var srv = load("res://tests/fake_server.gd").new()
			Net.fake = srv
			_end_match()
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			var sp = load("res://tests/signin_standin.gd").new()
			sp.platform_answer = "none"
			Net.platform_plugin = sp
			Net.platforms = {}
			await Net.fetch_providers()
			await Net.ensure_player()
			var en_how := "Sign in to %s on this phone to keep your progress on all your phones."
			for code in langs:
				print("LANGSIGNIN %s at %d s" % [code, Time.get_ticks_msec() / 1000])
				Loc.set_language(code)
				for ios in [false, true]:
					Net.as_ios = ios
					var tag := "gc" if ios else "pg"
					var pname := "Game Center" if ios else "Google Play Games"
					var pic: bool = all_shots or code in ["en", "ta", "ar"]
					Game.progress["provider"] = ""
					Game.progress["email"] = ""
					Game.progress["username"] = ""
					# Settings as a guest
					_stack.clear()
					go("settings")
					await _wait(0.4)
					var how: Label = _screen.find_child("SettingsSignInHow", true, false)
					if how == null or not how.text.contains(pname) or (code != "en" and how.text == en_how % pname):
						problems += 1
						print("  NOT THIS LANGUAGE'S [%s/settings_guest_%s] %s" % [code, tag, how.text.substr(0, 70) if how else "-"])
					problems += _audit_text(code, "settings_guest_%s" % tag, _screen)
					if pic:
						await _shot(dir, "lsi_%s_%s_settings_guest" % [code, tag])
					if ios:
						continue          # (the rest has no platform name in it)
					# Play Online, and the server's "no"
					_stack.clear()
					go("online")
					await _wait(0.4)
					problems += _audit_text(code, "online", _screen)
					_screen.call("_say", "Something went wrong on the game server. Please try again in a moment.")
					await _wait(0.05)
					problems += _audit_text(code, "online_server_no", _screen)
					if pic:
						await _shot(dir, "lsi_%s_online" % code)
					# the username screen (a new account's)
					Game.progress["provider"] = "playgames"
					Game.progress["need_name"] = true
					Net.name_suggestion = "PoolKing"
					_stack.clear()
					go("account_name")
					await _wait(0.4)
					problems += _audit_text(code, "username", _screen)
					if pic:
						await _shot(dir, "lsi_%s_username" % code)
					# Settings signed in: deleting (no password)
					Game.progress["username"] = "Pool Shark"
					Game.progress["need_name"] = false
					_stack.clear()
					go("settings")
					await _wait(0.4)
					for b in _screen.find_children("*", "Button", true, false):
						if (b as Button).text == "Delete account":
							(b as Button).pressed.emit()
					await _wait(0.3)
					problems += _audit_text(code, "settings_in", _screen)
					if pic:
						await _shot(dir, "lsi_%s_settings_in" % code)
					_stack.clear()
					go("help")
					await _wait(0.4)
					problems += _audit_text(code, "help", _screen)
			Loc.set_language("en")
			Net.as_ios = false
			Net.platform_plugin = null
			Net.platforms = {}
			Net.name_suggestion = ""
			Net.fake = null
			Net.set("_save_in", -1.0)
			Game.progress = keep_pr
			Game.request_save()
			_stack.clear()
			go("menu")
			print("LANGSIGNIN %s: %d problems in %d languages" % ["PASS" if problems == 0 else "FAIL", problems, langs.size()])
		"world":
			# v1.1.15 (Randy: "when clicking a play option, if they havnt placed the world yet, they must do this
			# before starting, and if they have ... the place world button should be there on the screen they click
			# ready at or vs cpu at the difficulty select screen"; "the only way to place the table should be place
			# table in front of me or play in place")
			var res := []
			var keep_mode: String = str(Game.get_s("ar_mode"))
			var keep_surface: String = str(Game.get_s("surface"))
			var mbtn := func(root: Node, txt: String) -> Button:
				for n in root.find_children("*", "Button", true, false):
					if (n as Button).text == txt and (n as Control).is_visible_in_tree():
						return n
				return null
			_end_match()
			_stack.clear()
			Game.world_ready = ""
			go("menu")
			await _wait(0.6)
			res.append(["after a start the main menu offers 'Place world'", _screen.find_child("MenuPlaceWorld", true, false) != null])
			res.append(["... and no 'View' chip any more", mbtn.call(_screen, "View: AR (table in your room)") == null and mbtn.call(_screen, "View: Studio (no camera)") == null])
			res.append(["... and a language button", _screen.find_child("MenuLanguage", true, false) != null])
			await _shot(dir, "world_menu")
			(mbtn.call(_screen, "Play VS CPU") as Button).pressed.emit()
			await _wait(0.6)
			res.append(["Play VS CPU before placing -> 'Place your world' first", _screen is WorldScreens.PlaceWorldScreen and _after_world == "vs_ai"])
			await _shot(dir, "world_choose")
			(_screen.find_child("WorldGo_studio", true, false) as Button).pressed.emit()
			await _wait(0.6)
			res.append(["Play in place -> straight on to the difficulty screen, no camera", _screen is MenuScreens.MatchSetup and Game.world_ready == "studio" and stage.mode == Stage.Mode.STUDIO and Game.get_s("ar_mode") == "studio"])
			res.append(["... which has the 'Place world' button", _screen.find_child("PlaceWorldButton", true, false) != null])
			res.append(["... and Back goes to the main menu (not to the world choice)", str(_stack) == str(["menu", "vs_ai"]), str(_stack)])
			await _shot(dir, "world_vs_cpu")
			# put it in the room instead (simulated ARCore, mini on a desk)
			stage.arcore.simulate = true
			stage.arcore.sim_floor = 0.0
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				return Transform3D(Basis.looking_at(Vector3(0, -0.75, -1.0), Vector3.UP), Vector3(0, 1.2, 0))
			(_screen.find_child("PlaceWorldButton", true, false) as Button).pressed.emit()
			await _wait(0.6)
			res.append(["'Place world' -> the choice again, Play in place marked as now", _screen is WorldScreens.PlaceWorldScreen and _after_world == "vs_ai" and _screen.find_child("WorldNow", true, false) != null])
			(_screen.find_child("WorldGo_ar", true, false) as Button).pressed.emit()
			await _wait(1.6)
			var panel: ArPlacePanel = _screen.get("_panel")
			res.append(["'Place in front of me' -> the camera and the placing panel", stage.mode == Stage.Mode.WORLD_AR and panel.is_visible_in_tree() and not stage.placed])
			await _shot(dir, "world_placing")
			var push0: Vector3 = stage.get("_ar_pos")
			Game.set_s("ar_push", 0.5)
			await _wait(0.3)
			var push1: Vector3 = stage.get("_ar_pos")
			res.append(["Debug → AR table further: the table goes 0.5 m further along the floor (%.2f m)" % push0.distance_to(push1), absf(push0.distance_to(push1) - 0.5) < 0.06 and absf(push1.y - push0.y) < 0.01])
			Game.set_s("ar_push", 0.0)
			await _wait(0.3)
			var pc := panel.place.get_global_rect().get_center()
			await _touch(0, pc, true)
			await _touch(0, pc, false)
			await _wait(0.8)
			res.append(["Place -> back on the difficulty screen, the table stays in the room", _screen is MenuScreens.MatchSetup and Game.world_ready == "ar" and stage.mode == Stage.Mode.WORLD_AR and stage.placed])
			await _shot(dir, "world_vs_cpu_ar")
			var pos_placed: Vector3 = stage.get("_ar_pos")
			back()
			await _wait(0.5)
			res.append(["main menu: still in the room, no 'Place world' button now", stage.mode == Stage.Mode.WORLD_AR and stage.placed and _screen.find_child("MenuPlaceWorld", true, false) == null])
			await _shot(dir, "world_menu_ar")
			(mbtn.call(_screen, "Play VS CPU") as Button).pressed.emit()
			await _wait(0.5)
			res.append(["placed -> Play VS CPU goes straight to the difficulty screen", _screen is MenuScreens.MatchSetup])
			_screen.call("_start")
			await _wait(1.2)
			res.append(["Break! -> the match is on the table where it stands (no placing again)", game != null and stage.placed and game.state != PoolGame.State.PLACE_TABLE and (stage.get("_ar_pos") as Vector3).is_equal_approx(pos_placed)])
			await _shot(dir, "world_match_ar")
			quit_to("menu")
			await _wait(0.5)
			res.append(["quit -> the menu, the table still in the room", stage.mode == Stage.Mode.WORLD_AR and stage.placed and Game.world_ready == "ar"])
			go("online")
			await _wait(0.4)
			res.append(["Play Online has the 'Place world' button", _screen.find_child("PlaceWorldButton", true, false) != null])
			# giving up placing: no table in the room, the menus go back to Play in place and ask again
			(_screen.find_child("PlaceWorldButton", true, false) as Button).pressed.emit()
			await _wait(0.4)
			(_screen.find_child("WorldGo_ar", true, false) as Button).pressed.emit()
			await _wait(0.8)
			res.append(["placing again takes the table away first", not stage.placed and stage.mode == Stage.Mode.WORLD_AR])
			(_screen.find_child("PlacingBack", true, false) as Button).pressed.emit()
			await _wait(0.5)
			res.append(["Back while placing -> the choice again, no camera, nothing placed", stage.mode == Stage.Mode.STUDIO and Game.world_ready == "" and (_screen.get("_cards") as Control).visible])
			# the camera refused: say what is needed, offer the camera again, or Play in place (Randy, 17 Nov)
			(_screen.find_child("WorldGo_ar", true, false) as Button).pressed.emit()
			await _wait(0.6)
			stage.call("_block_ar", "permission")
			await _wait(0.4)
			var cp: ArPlacePanel = _screen.get("_panel")
			res.append(["camera refused -> says the camera is the one permission needed, with Open app settings, Try again and Play in place",
				cp.lbl.text.contains("the camera") and cp.settings_b.is_visible_in_tree() and cp.retry.is_visible_in_tree() and cp.studio.is_visible_in_tree() and not cp.place.visible])
			await _shot(dir, "world_camera_refused")
			cp.retry.pressed.emit()
			await _wait(0.8)
			res.append(["... Try again -> AR starts again", stage.ar_state != Stage.ArState.BLOCKED and stage.mode == Stage.Mode.WORLD_AR])
			stage.call("_block_ar", "permission")
			await _wait(0.3)
			cp.studio.pressed.emit()
			await _wait(0.6)
			res.append(["... Play in place -> no camera, chosen", stage.mode == Stage.Mode.STUDIO and Game.world_ready == "studio" and not (_screen is WorldScreens.PlaceWorldScreen)])
			Game.world_ready = ""
			_stack.clear()
			go("menu")
			await _wait(0.4)
			res.append(["... and the main menu offers 'Place world' again", _screen.find_child("MenuPlaceWorld", true, false) != null])
			(mbtn.call(_screen, "Practice") as Button).pressed.emit()
			await _wait(0.5)
			res.append(["Practice before placing -> the choice first", _screen is WorldScreens.PlaceWorldScreen and _after_world == "practice"])
			(_screen.find_child("WorldGo_studio", true, false) as Button).pressed.emit()
			await _wait(1.2)
			res.append(["Play in place -> the practice starts", game != null and game.mode == "practice" and stage.mode == Stage.Mode.STUDIO])
			_end_match()
			# the match's own "Play in place" (AR can't start) is remembered for the next matches too
			Game.world_ready = ""
			Game.set_s("ar_mode", "auto")
			stage.arcore.sim_availability = "unsupported"
			start_match({"mode": "practice"})
			await _wait(0.8)
			var stu: Button = hud.get("_ar_studio")
			stu.pressed.emit()
			await _wait(0.5)
			res.append(["match: AR can't start -> Play in place -> chosen for the next matches", stage.mode == Stage.Mode.STUDIO and Game.world_ready == "studio" and Game.get_s("ar_mode") == "studio"])
			_end_match()
			stage.arcore.sim_availability = "installed"
			stage.arcore.simulate = false
			Game.set_s("ar_mode", keep_mode)
			Game.set_s("surface", keep_surface)
			Game.world_ready = "studio"
			_stack.clear()
			go("menu")
			stage.set_mode(Stage.Mode.STUDIO)
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("WORLD %s" % ("PASS" if all_ok else "FAIL"))
		"options":
			# v1.1.15 options menu: sound, language (a picker behind one button), world size and height, the
			# developer tools only in the testing builds, and the debug camera zoom
			var res := []
			var keep: Dictionary = {}
			for k in ["music_volume", "sfx_volume", "surface", "ar_scale_desk", "ar_scale_floor", "table_height", "language", "cam_zoom"]:
				keep[k] = Game.get_s(k)
			_end_match()
			_stack.clear()
			go("menu")
			go("settings")
			await _wait(0.6)
			res.append(["two columns: Sound and Language on the left, World on the right", _screen.find_child("SettingsLeft", true, false) != null and _screen.find_child("SettingsRight", true, false) != null])
			var sl := func(nm: String) -> HSlider: return _screen.find_child("Slider_" + nm, true, false)
			res.append(["sliders: music, game sounds, world size, world height", sl.call("Musicvolume") != null and sl.call("Gamesounds") != null and sl.call("Worldsize") != null and sl.call("Worldheight") != null])
			(sl.call("Musicvolume") as HSlider).value = 0.35
			(sl.call("Gamesounds") as HSlider).value = 0.6
			res.append(["music and game volume are saved", is_equal_approx(float(Game.get_s("music_volume")), 0.35) and is_equal_approx(float(Game.get_s("sfx_volume")), 0.6)])
			(sl.call("Worldsize") as HSlider).value = 1.0
			res.append(["world size all the way -> life-size on the floor", Game.get_s("surface") == "floor" and is_equal_approx(float(Game.get_s("ar_scale_floor")), 1.0)])
			(sl.call("Worldsize") as HSlider).value = 0.35
			res.append(["world size 35% -> mini on a desk at 0.35", Game.get_s("surface") == "desk" and is_equal_approx(float(Game.get_s("ar_scale_desk")), 0.35) and is_equal_approx(Game.world_size(), 0.35)])
			(sl.call("Worldheight") as HSlider).value = 0.9
			res.append(["world height -> the table stands 90 cm", is_equal_approx(float(Game.get_s("table_height")), 0.9) and absf(stage.table_root.global_position.y - 0.9) < 0.01])
			res.append(["no 'World background' choice (22 Nov: Play in place is the scene from Choose Gear)", _screen.find_child("WorldBackground", true, false) == null])
			res.append(["testing build: the developer tools card and its debug button", mbtn_text(_screen, "Open debug menu")])
			await _shot(dir, "options")
			(_screen.find_child("SettingsLanguage", true, false) as Button).pressed.emit()
			await _wait(0.5)
			var lp := overlay_host.get_node_or_null("LanguagePicker")
			res.append(["Language button -> the languages to choose from", lp != null and lp.find_child("Lang_de", true, false) != null and lp.find_child("Lang_auto", true, false) != null])
			await _shot(dir, "options_language")
			(lp.find_child("Lang_de", true, false) as Button).pressed.emit()
			await _wait(0.8)
			res.append(["Deutsch -> the picker closes, the game is in German", overlay_host.get_node_or_null("LanguagePicker") == null and TranslationServer.get_locale().begins_with("de")])
			await _shot(dir, "options_de")
			Loc.set_language(str(keep["language"]))
			await _wait(0.6)
			# camera zoom (debug): the Play-in-place camera's default distance
			stage.set_view(Stage.View.OVERVIEW)
			await _wait(0.4)
			var d1: float = stage.get("_want_dist")
			Game.set_s("cam_zoom", 1.5)
			await _wait(0.3)
			var d2: float = stage.get("_want_dist")
			res.append(["Debug camera zoom 1.5 -> the camera 1.5× as far back (%.2f -> %.2f m)" % [d1, d2], absf(d2 / maxf(d1, 0.01) - 1.5) < 0.02])
			Game.set_s("cam_zoom", 1.0)
			# the store build: no debug menu anywhere
			Game.pretend_store = true
			_stack.clear()
			go("menu")
			await _wait(0.4)
			var ver_txt := ""
			for n in _screen.find_children("*", "Button", true, false):
				if (n as Button).text.begins_with("v" + Game.VERSION):
					ver_txt = (n as Button).text
			res.append(["store build: the version shows no '7 taps' (%s)" % ver_txt, ver_txt == "v" + Game.VERSION])
			go("settings")
			await _wait(0.4)
			res.append(["store build: no developer tools in Settings", not mbtn_text(_screen, "Open debug menu")])
			open_debug()
			res.append(["store build: the debug menu can't be opened", _debug == null])
			await _shot(dir, "options_store")
			start_match({"mode": "practice"})
			await _wait(1.0)
			pause()
			await _wait(0.4)
			res.append(["store build: no 'Debug menu' in the pause menu", not mbtn_text(_pause, "Debug menu") and mbtn_text(_pause, "Settings")])
			resume()
			_end_match()
			Game.pretend_store = false
			for k in keep.keys():
				if k != "language":
					Game.set_s(k, keep[k])
			_stack.clear()
			go("menu")
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("OPTIONS %s" % ("PASS" if all_ok else "FAIL"))
		"share":
			# v1.1.15 share popup: after the first match, then every 30 minutes, closable; Share / Copy link / QR code;
			# a gift chest for sharing once a day (opens at once from the menu's chest); the tutorial's gift chest too
			var res := []
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			var keep_last := int(Game.get_s("share_last"))
			_end_match()
			_stack.clear()
			Game.progress = Game.fresh_progress()
			Game.set_s("share_last", 0)
			go("menu")
			await _wait(0.4)
			res.append(["no match played yet -> no share popup", not share_due()])
			# 24 Nov 2026: matches on earlier days, or before this launch, don't count - never on game start
			Game.progress["matches"] = 5
			Game.set_s("last_match_day", Game.today())
			matches_this_launch = 0
			res.append(["a match played today but before this launch (game start) -> no share popup", not share_due()])
			Game.set_s("last_match_day", "2026-01-01")
			matches_this_launch = 1
			res.append(["... nor when the last match was on another day", not share_due()])
			Game.count_match()
			matches_this_launch = 1
			res.append(["after a match today, in this launch, back on the main menu -> it's due", share_due()])
			open_share()
			await _wait(0.6)
			var sp: Control = overlay_host.get_node_or_null("SharePopup")
			res.append(["the popup: Share, Copy link, QR code, close", sp != null and sp.find_child("ShareSend", true, false) != null and sp.find_child("ShareCopy", true, false) != null
				and sp.find_child("ShareQr", true, false) != null and sp.find_child("ShareClose", true, false) != null])
			await _shot(dir, "share_popup")
			(sp.find_child("ShareQr", true, false) as Button).pressed.emit()
			await _wait(0.4)
			var qimg: TextureRect = sp.find_child("ShareQrImage", true, false)
			res.append(["QR code button -> the code shows", qimg != null and qimg.is_visible_in_tree()])
			await _shot(dir, "share_qr")
			if qimg:
				qimg.texture.get_image().save_png(dir + "/share_qr_code.png")
			(sp.find_child("ShareCopy", true, false) as Button).pressed.emit()
			await _wait(0.3)
			res.append(["Copy link -> the link is copied and a gift chest is given", DisplayServer.clipboard_get().contains(Net.SHARE_URL) and Game.gift_chests() == ["share"]])
			(sp.find_child("ShareCopy", true, false) as Button).pressed.emit()
			await _wait(0.3)
			res.append(["copying again the same day -> no second chest", Game.gift_chests().size() == 1])
			res.append(["the popup says today's chest is had", str((sp.find_child("ShareNote", true, false) as Label).text).begins_with("Today's chest")])
			await _shot(dir, "share_claimed")
			(sp.find_child("ShareClose", true, false) as Button).pressed.emit()
			await _wait(0.4)
			res.append(["X closes it, and it isn't due again at once", overlay_host.get_node_or_null("SharePopup") == null and not share_due()])
			Game.clock_shift += 31 * 60
			res.append(["30 minutes later it's due again", share_due()])
			Game.clock_shift -= 31 * 60
			go("pass_play")
			Game.clock_shift += 31 * 60
			res.append(["... but only on the main menu", not share_due()])
			Game.clock_shift -= 31 * 60
			_stack.clear()
			go("menu")
			await _wait(0.5)
			var chest_b: Button = _screen.find_child("XpChest", true, false)
			var ct: Label = _screen.find_child("ChestTime", true, false)
			res.append(["the menu's chest says Ready! (a gift chest is waiting)", chest_b != null and ct != null and ct.text == L.t("Ready!")])
			go("chest")
			await _wait(0.5)
			res.append(["the chest screen: a gift for sharing, open now", str((_screen.find_child("ChestStatus", true, false) as Label).text).contains(L.t("A gift for sharing the game: open it now!"))])
			await _shot(dir, "share_gift_chest")
			var xp0 := Game.xp()
			_screen.call("_open")
			await _wait(3.0)
			res.append(["opened -> XP and no gift left", Game.xp() > xp0 and Game.gift_chests().is_empty()])
			_close_overlays()
			Game.progress = keep_pr
			Game.set_s("share_last", keep_last)
			Game.request_save()
			_stack.clear()
			go("menu")
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("SHARE %s" % ("PASS" if all_ok else "FAIL"))
		"inplace":
			# 22 Nov (Randy): Play in place = the scene from Choose Gear, the aim (target) view to start, the eye on
			# the free-look card, the hand button blinking yellow while ball in hand is there to be taken
			var ip_bad: Array = []
			var ipc := func(label: String, good: bool, detail := "") -> void:
				if not good:
					ip_bad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			var keep_sc: String = str(Game.get_s("scene"))
			var keep_bg: bool = Game.get_s("ar_background")
			Game.set_s("control_scheme", "pro_dial")      # (the players' only cue control: the pictures show what they see)
			_end_match()
			# AR first, with a scene behind the table (a random one), then Play in place: the gear scene must come back
			Game.set_s("scene", "orbit")
			Game.set_s("ar_background", true)
			Game.set_s("ar_mode", "auto")
			stage.arcore.simulate = true
			stage.arcore.sim_floor = 0.0
			stage.arcore.sim_availability = "installed"
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				return Transform3D(Basis.looking_at(Vector3(0, -0.75, -1.0), Vector3.UP), Vector3(0, 1.2, 0))
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 0})
			await _wait(1.6)
			ipc.call("AR to start with: the overview (the camera's own view)", stage.is_ar() and stage.view == Stage.View.OVERVIEW)
			(hud.get("_ar_studio") as Button).pressed.emit()
			await _wait(0.8)
			ipc.call("'Play in place' from the AR panel -> the Studio view, in the aim view", not stage.is_ar() and stage.view == Stage.View.AIM)
			ipc.call("... with the scene from Choose Gear (Orbit Station)", str(stage.get("_scene").get("id", "")) == "orbit", str(stage.get("_scene").get("id", "")))
			_end_match()
			stage.arcore.simulate = false
			Game.set_s("ar_mode", "studio")
			Game.set_s("ar_background", false)
			Game.set_s("scene", "reef")
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 0})
			await _wait(1.6)
			ipc.call("a new match in Play in place: the break is placed first, from the top view (then the aim view, below)", stage.view == Stage.View.TOP and game.state == PoolGame.State.BALL_IN_HAND and (hud.get("_btn_views")[2] as Button).modulate.a > 0.95)
			ipc.call("... in the Choose Gear scene (Coral Deep)", str(stage.get("_scene").get("id", "")) == "reef", str(stage.get("_scene").get("id", "")))
			ipc.call("... the cue ball starts behind the head string", game.cue_ball_pos().x < Rack.head_spot(game.sim).x)
			ipc.call("... the break starts by placing it: the top view, a ring round it, 'Place cue ball'", game.state == PoolGame.State.BALL_IN_HAND and stage.view == Stage.View.TOP and (game.get("_hand_ring") as Node3D).visible and (hud.get("_hand_place") as Control).visible)
			await _wait(0.6)
			await _shot(dir, "inplace_start")
			game.move_cue_ball(Rack.break_spot(game.sim) + Vector2(-0.1, 0.15))
			game.confirm_cue_placement()
			await _wait(0.4)
			ipc.call("'Place cue ball' -> the aim view", stage.view == Stage.View.AIM and game.state == PoolGame.State.AIM)
			ipc.call("... and no blinking (it has been placed)", not hud.hand_blinking())
			await _wait(0.6)
			await _shot(dir, "inplace_aim")
			# the hand button: placing again from the aim view (the top view while it is moved), then the aim view
			game.start_ball_in_hand()
			await _wait(0.4)
			ipc.call("the hand button again -> placing from the top view", game.state == PoolGame.State.BALL_IN_HAND and stage.view == Stage.View.TOP)
			game.confirm_cue_placement()
			await _wait(0.4)
			ipc.call("... and back to the aim view", stage.view == Stage.View.AIM)
			(hud.get("_btn_views")[2] as Button).pressed.emit()
			await _wait(0.8)
			await _shot(dir, "inplace_top")
			ipc.call("top view: the eye on the free-look card, not in the tool column", (hud.get("_btn_free") as Control).is_visible_in_tree() and not (hud.get("_tools") as Control).is_ancestor_of(hud.get("_btn_free")))
			(hud.get("_btn_free") as Button).pressed.emit()
			await _wait(0.5)
			await _shot(dir, "inplace_freelook")
			ipc.call("eye -> the card opens with its buttons", stage.free_look and hud.free_look_button("plus").is_visible_in_tree())
			(hud.get("_btn_free") as Button).pressed.emit()
			await _wait(0.4)
			ipc.call("eye again -> just the eye", not stage.free_look and not hud.free_look_button("plus").is_visible_in_tree() and (hud.get("_btn_free") as Control).is_visible_in_tree())
			_end_match()
			_stack.clear()
			Game.world_ready = ""
			go("place_world")
			await _wait(0.6)
			var scl: Label = _screen.find_child("WorldSceneName", true, false)
			ipc.call("the Place world card names the scene from Choose Gear", scl != null and scl.text == L.t(str(Game.scene_style()["name"])), scl.text if scl else "")
			await _shot(dir, "inplace_card")
			ipc.call("the Place world cards fit on the screen (also with 'Now: …')", (await _place_world_fits("en")) == 0)
			Game.set_s("scene", keep_sc)
			Game.set_s("ar_background", keep_bg)
			_stack.clear()
			go("menu")
			print("INPLACE %s %s" % ["PASS" if ip_bad.is_empty() else "FAIL", str(ip_bad)])
		"lang_leave":
			# 24 Nov 2026 texts in every language: the pause menu with Main menu on top, "Leave the match?" (both
			# texts), the report / block card, the score screen with "Main menu", "Report or block" and the rest of
			# the rack, the username screen (with its longest message), Settings -> Account with a username and a
			# blocked player. --langs=de,ta to choose; pictures only for a few languages (--allshots for all).
			var langs := Loc.codes()
			var all_shots := OS.get_cmdline_user_args().has("--allshots")
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					langs = Array(arg.substr(8).split(","))
			var problems := 0
			var srv = load("res://tests/fake_server.gd").new()
			Net.fake = srv
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			await Net.sign_up("langleave@example.com", "secret1", "Pool Shark")
			Game.progress["blocked"] = {"p77": "Marco84"}
			Game.set_s("ar_mode", "studio")
			for code in langs:
				Loc.set_language(code)
				var pic: bool = all_shots or code in ["en", "ta", "ar"]
				_end_match()
				_stack.clear()
				go("menu")
				start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
				await _wait(0.8)
				pause()
				await _wait(0.4)
				problems += _audit_text(code, "pause", _pause)
				if pic:
					await _shot(dir, "ll_%s_pause" % code)
				(_pause.find_child("Pause_quit_match", true, false) as Button).pressed.emit()
				await _wait(0.4)
				var cf: Control = overlay_host.find_child("Confirm", false, false)
				problems += _audit_text(code, "leave_cpu", cf)
				if pic:
					await _shot(dir, "ll_%s_leave" % code)
				cf.queue_free()
				resume()
				_end_match()
				start_match({"mode": "versus", "vs_ai": true, "ai_level": 1, "fill_in": FillIn.make("Pool Shark", 12, 5)})
				await _wait(0.8)
				pause()
				await _wait(0.4)
				problems += _audit_text(code, "pause_online", _pause)
				(_pause.find_child("Pause_quit_match", true, false) as Button).pressed.emit()
				await _wait(0.4)
				cf = overlay_host.find_child("Confirm", false, false)
				problems += _audit_text(code, "leave_online", cf)
				if pic:
					await _shot(dir, "ll_%s_leave_online" % code)
				cf.queue_free()
				player_card()
				await _wait(0.4)
				var pc: Control = overlay_host.find_child("PlayerCard", false, false)
				(pc.find_child("PlayerCardBlock", true, false) as Button).pressed.emit()
				await _wait(0.2)
				problems += _audit_text(code, "player_card", pc)
				if pic:
					await _shot(dir, "ll_%s_card" % code)
				pc.queue_free()
				Game.progress["blocked_names"] = []
				resume()
				var xt := XP.Tracker.new()
				xt.shot(1)
				xt.won = true
				xt.match_shots = 5
				xt.forfeit = true
				xt.forfeit_balls = 6
				_results = Overlays.Results.new(self, {"mode": "versus", "winner": 0, "winner_name": "Pool Shark", "reason": "Your opponent left the match",
					"shots": 5, "vs_ai": false, "online": true, "seat": 0, "opp_name": "Marco84", "xp": xt.summary("online")})
				overlay_host.add_child(_results)
				await _wait(3.2)
				problems += _audit_text(code, "results", _results)
				if pic:
					await _shot(dir, "ll_%s_results" % code)
				_close_overlays()
				_end_match()
				go("account_name")
				await _wait(0.4)
				_screen.call("_say", NameFilter.message("words"), true)
				await _wait(0.1)
				problems += _audit_text(code, "username", _screen)
				if pic:
					await _shot(dir, "ll_%s_username" % code)
				go("settings")
				await _wait(0.5)
				problems += _audit_text(code, "settings_account", _screen)
				if pic:
					await _shot(dir, "ll_%s_settings" % code)
				# the ready-up (24 Nov 2026): found, not ready (the button, the countdown); ready, waiting for them; they left
				_stack.clear()
				go("online")
				await _wait(0.4)
				_screen.call("_begin_ready", null, FillIn.make("Pool Shark", 12, 5))
				_screen.call("test_hold", true)
				await _wait(0.3)
				problems += _audit_text(code, "ready_found", _screen)
				if pic:
					await _shot(dir, "ll_%s_ready" % code)
				_screen.call("_press_ready")
				_screen.set("_opp_ready", false)
				_screen.call("_show_ready")
				await _wait(0.3)
				problems += _audit_text(code, "ready_waiting", _screen)
				if pic:
					await _shot(dir, "ll_%s_ready_waiting" % code)
				_screen.set("_opp_ready", true)
				_screen.call("_show_ready")
				_screen.set("_me_ready", false)
				_screen.call("_show_ready")
				await _wait(0.2)
				problems += _audit_text(code, "ready_opp_ready", _screen)
				_screen.set("_readying", false)
				_screen.call("_end_ready_ui")
				_screen.call("_say", L.t("Your opponent left before the match. Looking for another opponent…") + "\n" + L.t("Looking for an opponent… %d s") % 7)
				await _wait(0.3)
				problems += _audit_text(code, "ready_left", _screen)
			Loc.set_language("en")
			Net.fake = null
			Net.set("_save_in", -1.0)
			Game.progress = keep_pr
			Game.request_save()
			_stack.clear()
			go("menu")
			print("LANGLEAVE %s: %d problems in %d languages" % ["PASS" if problems == 0 else "FAIL", problems, langs.size()])
		"lang_consent":
			# 27 Nov 2026: the analytics question (asked at the first launch in the EEA / UK / Switzerland) and Settings ->
			# "Share usage and crash data" in every language. --langs=de,ta to choose; pictures for en, de, ta, ar
			# (--allshots for all).
			var langs := Loc.codes()
			var all_shots := OS.get_cmdline_user_args().has("--allshots")
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					langs = Array(arg.substr(8).split(","))
			var problems := 0
			var keep_consent: String = str(Game.get_s("analytics_consent"))
			_end_match()
			for code in langs:
				Loc.set_language(code)
				_stack.clear()
				go("menu")
				await _wait(0.4)
				open_consent()
				await _wait(0.6)
				var cp: Control = overlay_host.get_node_or_null("ConsentPopup")
				if cp == null:
					problems += 1
					print("  NO CONSENT POPUP [%s]" % code)
				else:
					problems += _audit_text(code, "consent", cp)
					if all_shots or code in ["en", "de", "ta", "ar"]:
						await _shot(dir, "consent_%s" % code)
					cp.queue_free()
					await _wait(0.1)
				go("settings")
				await _wait(0.5)
				var sw: Control = _screen.find_child("ShareData", true, false)
				if sw == null:
					problems += 1
					print("  NO SHARE SWITCH [%s]" % code)
				else:
					problems += _audit_text(code, "settings_share", _screen)
			Loc.set_language("en")
			Game.set_s("analytics_consent", keep_consent)
			_stack.clear()
			go("menu")
			print("LANGCONSENT %s: %d problems in %d languages" % ["PASS" if problems == 0 else "FAIL", problems, langs.size()])
		"lang_gear":
			# (30 Nov 2026) cue, table, ball set and scene names in the player's language (Randy: "the cues & tables
			# should have translations"): every name on a tile in Choose Gear (204 px), in the match drawer (150 px) and
			# on the reward card (400 px) is the translation, and on one line it fits its tile (made smaller when long)
			var langs := Loc.codes()
			var shots := ["de", "ru", "ta", "ja", "ar", "te"]
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					langs = Array(arg.substr(8).split(","))
				if arg.begins_with("--shots="):
					shots = Array(arg.substr(8).split(","))
			var nonlatin := ["ru", "uk", "el", "ja", "ko", "zh", "zh_TW", "ar", "he", "ur", "hi", "mr", "bn", "pa", "ta", "te", "th"]
			var problems := 0
			_end_match()
			for code in langs:
				Loc.set_language(code)
				var same := 0
				var smallest := {}
				for side: float in [204.0, 150.0, 400.0]:
					var low := 99
					for kind in GearScreens.KINDS:
						for e in Catalog.kind_list(kind):
							var t := GearScreens.tile(kind, e, "owned", side)
							var nl: Label = null
							for ch in t.get_children():
								if ch is Label:
									nl = ch
									break
							var en := str(e["name"])
							var want := L.t(en)
							var px := nl.get_theme_font_size("font_size")
							var w := UIKit.font(650).get_string_size(nl.text, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
							low = mini(low, px)
							if side == 204.0 and px < 18:
								print("  gear small [%s] %d px: %s (%s)" % [code, px, nl.text, en])
							if nl.text != want:
								problems += 1
								print("  GEAR NAME [%s] %s shows '%s', not '%s'" % [code, en, nl.text, want])
							if w > nl.size.x + 1.0:
								problems += 1
								print("  GEAR CUT [%s/%d] %s: %.0f > %.0f px at %d px" % [code, side, nl.text, w, nl.size.x, px])
							if side == 204.0 and code != "en" and want == en and en != "Emerald Vortex":
								same += 1
								if code in nonlatin:
									problems += 1
									print("  GEAR ENGLISH [%s] %s" % [code, en])
							t.free()
					smallest[int(side)] = low
				print("  gear names [%s]: smallest %d px (tile 204), %d px (drawer 150), %d px (reward 400); %d the same as English" % [code, smallest[204], smallest[150], smallest[400], same])
				if code in shots:
					_stack.clear()
					go("gear")
					await _wait(0.5)
					for kind in ["cue", "table"]:
						var gs := _screen as GearScreens.GearScreen
						gs.kind = kind
						gs._fill()
						await _wait(0.4)
						problems += _audit_text(code, "gear_" + kind)
						await _shot(dir, "gear_%s_%s" % [code, kind])
			Loc.set_language("en")
			_stack.clear()
			go("menu")
			print("LANGGEAR %s: %d problems in %d languages" % ["PASS" if problems == 0 else "FAIL", problems, langs.size()])
		"lang_name":
			# the new name (Randy, 22 Nov: "Emerald Online 8 Ball Pool AR", "Emerald 8 Ball Pool" under the icon; "make
			# sure to update the languages too") in every language: the menu's title, the share popup, "Update needed",
			# and the AR panels that name the app (camera refused; Google Play Services for AR to install)
			var langs := Loc.codes()
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					langs = Array(arg.substr(8).split(","))
			var problems := 0
			var named := 0
			var keep_ar: String = Game.get_s("ar_mode")
			_end_match()
			for code in langs:
				Loc.set_language(code)
				_stack.clear()
				Game.world_ready = ""
				go("menu")
				await _wait(0.5)
				var tl: Label = _screen.find_child("MenuSubtitle", true, false)
				if tl and tl.text == Game.TITLE_LINES[1]:
					named += 1
				problems += _audit_text(code, "menu")
				await _shot(dir, "name_%s_menu" % code)
				open_share()
				await _wait(0.6)
				var sp: Control = overlay_host.get_node_or_null("SharePopup")
				if sp:
					problems += _audit_text(code, "share")
					await _shot(dir, "name_%s_share" % code)
					if L.t("Share Emerald 8 Ball Pool").contains("Emerald 8 Ball Pool") and StoreScreens.SharePopup.share_text().contains(Game.TITLE):
						named += 1
					(sp.find_child("ShareClose", true, false) as Button).pressed.emit()
					await _wait(0.4)
				var us := StoreScreens.UpdateScreen.new()
				add_child(us)
				await _wait(0.5)
				problems += _audit_text(code, "update", us)
				await _shot(dir, "name_%s_update" % code)
				us.queue_free()
				Game.set_s("ar_mode", "auto")
				stage.arcore.simulate = true
				stage.arcore.sim_path = func(_t: float) -> Transform3D:
					return Transform3D(Basis.looking_at(Vector3(0, -0.6, -1.0), Vector3.UP), Vector3(0, 1.4, 0))
				stage.arcore.sim_availability = "installed"
				stage.arcore.sim_fail = "SecurityException: camera permission denied (allow the camera for Emerald 8 Ball Pool in Settings)"
				start_match({"mode": "practice"})
				await _wait(1.2)
				if stage.ar_block == "permission" and L.t(stage.ar_block_text()).contains("Emerald 8 Ball Pool"):
					named += 1
				problems += _audit_text(code, "ar_permission")
				await _shot(dir, "name_%s_ar_permission" % code)
				stage.arcore.sim_fail = ""
				stage.arcore.sim_availability = "not_installed"
				start_match({"mode": "practice"})
				await _wait(1.0)
				problems += _audit_text(code, "ar_install")
				await _shot(dir, "name_%s_ar_install" % code)
				_end_match()
				stage.arcore.simulate = false
				Game.set_s("ar_mode", keep_ar)
			Loc.set_language("en")
			_stack.clear()
			go("menu")
			var want := langs.size() * 3
			print("LANGNAME %s: %d problems, the name in %d of %d places" % ["PASS" if problems == 0 and named == want else "FAIL", problems, named, want])
		"update":
			# v1.1.15: the server's version file says this version is too old -> only "Update needed" (opens the store)
			var res := []
			_end_match()
			_stack.clear()
			go("menu")
			await _wait(0.3)
			var srv = load("res://tests/fake_server.gd").new()
			srv.set("version", {"min": "9.0.0", "latest": "9.0.0", "ios": "https://apps.apple.com/app/id0000000000", "web": Net.SHARE_URL})
			Net.fake = srv
			await Net.check_version()
			await _wait(0.6)
			var us: Node = get_node_or_null("UpdateScreen")
			res.append(["version 9.0.0 needed -> 'Update needed' covers the game", us != null and Net.update_needed])
			res.append(["... with an Update now button", us != null and us.find_child("UpdateNow", true, false) != null])
			res.append(["... the store page here (a computer): the web page", Net.store_url() == Net.SHARE_URL])
			res.append(["... and no share popup on top of it", not share_due()])
			await _shot(dir, "update_needed")
			if us:
				us.queue_free()
			Net.update_needed = false
			srv.set("version", {"min": "1.0.0", "latest": Game.VERSION})
			await Net.check_version()
			await _wait(0.3)
			res.append(["version 1.0.0 needed -> nothing in the way", get_node_or_null("UpdateScreen") == null and not Net.update_needed])
			Net.fake = null
			Net.store_info = {}
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("UPDATE %s" % ("PASS" if all_ok else "FAIL"))
		"tutorial":
			# v1.1.15: the in-game tutorial, every version played to the end by a scripted player (a shot is the real
			# physics: a miss is set up again, as for a player), then Skip, the menu button and the gift chest.
			# --tutvers=0,3 limits the versions; --movie keeps it slow enough to record.
			var res := []
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			var vers := [0, 1, 2, 3, 4]
			var movie := "--movie" in OS.get_cmdline_user_args()
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--tutvers="):
					vers = Array(arg.substr(10).split(",")).map(func(x): return int(x))
			Game.set_s("ar_mode", "studio")
			Game.set_s("control_scheme", "slingshot")
			for v in vers:
				_end_match()
				Game.progress = Game.fresh_progress()
				_stack.clear()
				go("menu")
				await _wait(1.6 if movie else 0.4)
				if v == vers[0]:
					res.append(["not finished -> 'Play tutorial' at the top of the main menu", _screen.find_child("MenuTutorial", true, false) != null])
					var keep_games := int(Game.stats.get("games", 0))
					var keep_off: bool = bool(Game.get_s("tutorial_offered"))
					Game.settings["tutorial_offered"] = false
					Game.stats["games"] = 0
					var due_new := tutorial_due()
					Game.stats["games"] = 12
					res.append(["a new player: it starts by itself; someone updating (matches played) is only offered it", due_new and not tutorial_due()])
					Game.stats["games"] = keep_games
					Game.settings["tutorial_offered"] = keep_off
					# Debug → Tutorial: a testing build plays the version chosen there, a store build the picked one
					Game.settings["tut_version"] = 3
					var dev_v := tutorial_version()
					Game.pretend_store = true
					var store_v := tutorial_version()
					Game.pretend_store = false
					Game.settings["tut_version"] = -1
					res.append(["Debug -> Tutorial version 3: a testing build plays 3, a store build its pick (%d)" % TUTORIAL_VERSION, dev_v == 3 and store_v == TUTORIAL_VERSION])
				start_match({"mode": "practice", "tutorial": v})
				await _wait(1.2)
				var tut: Tutorial = hud.get_node_or_null("Tutorial")
				var shots := 0
				var seen: Array = []
				var t0 := Time.get_ticks_msec()
				var guide_seen := false      # 28 Nov 2026: the tutorial draws no aim guide of its own (it had the ghost ball)
				while tut and is_instance_valid(tut) and tut.get_node_or_null("TutorialEnd") == null and Time.get_ticks_msec() - t0 < (14400000 if movie else 900000) and shots < 30:
					await _wait(0.2)
					if game != null and not bool(game.get("_warming")) and (game.guide_override >= 0 or int(game.aim_guide.assist) != AimGuide.Guide.OFF):
						guide_seen = true
					if tut.get("_busy") or game.state == PoolGame.State.ROLLING:
						continue
					var id := tut.current()
					if not id in seen:
						seen.append(id)
						await _shot(dir, "tutorial_v%d_%s" % [v, id])
					var sim: PoolSim = game.sim
					match id:
						"aim":
							if movie:
								await _wait(1.0)
							for k in (36 if movie else 12):
								game.control.yaw = lerp_angle(game.control.yaw, float(tut.get("_target_yaw")), 0.14 if movie else 0.35)
								await get_tree().process_frame
							await _wait(0.6)
						"hand":
							if game.state == PoolGame.State.BALL_IN_HAND:
								var o: Vector2 = sim.pos[sim.index_of_number(8 if v == 4 else 1)]
								var pk: Vector2 = Vector2(sim.table.a, -sim.table.b)
								var d := (pk - o).normalized()
								if movie:
									# dragged across, as a finger would
									await _wait(0.9)
									var from := game.cue_ball_pos()
									for k in 30:
										game.move_cue_ball(from.lerp(o - d * 0.45, ease((k + 1) / 30.0, -2.0)))
										await get_tree().process_frame
								game.move_cue_ball(o - d * 0.45)
								await _wait(0.5)
								await _shot(dir, "tutorial_v%d_hand_moved" % v)
								game.confirm_cue_placement()
								await _wait(0.4)
						"break":
							await _human_shot(0.0, 0.95, Vector2.ZERO, movie)
							shots += 1
							await _wait(0.6)
							await _shot(dir, "tutorial_v%d_break_shot" % v)
							if not movie:
								game.fast_forward()
						_:
							if game.state != PoolGame.State.AIM:
								continue
							var n := 8 if id in ["eight", "hand2_8"] else (2 if id == "pot2" else 1)
							if sim.st[sim.index_of_number(n)] == PoolSim.ST_POCKETED:
								continue
							var yaw: float = tut.call("_aim_yaw_for", n)
							if id.begins_with("hand2") and not movie and not ("miss_" + id) in seen:
								# one miss on purpose: the same shot is set up again, the white ball where it was put
								seen.append("miss_" + id)
								await _human_shot(yaw + 1.2, 0.3, Vector2.ZERO, false)
								shots += 1
								await _wait(0.5)
								while game.state == PoolGame.State.ROLLING or tut.get("_busy"):
									await _wait(0.2)
								var placed: Vector2 = tut.get("_placed_at")
								res.append(["version %d: a miss after ball in hand is set up again, the white ball back where it was put (%.3f m off)" % [v, game.cue_ball_pos().distance_to(placed)], game.cue_ball_pos().distance_to(placed) < 0.01 and tut.current() == id])
								continue
							if v == 3:
								await _wait(0.8)
							await _human_shot(yaw, 0.62 if id == "draw" else 0.42, Vector2(0, -0.75) if id == "draw" else Vector2.ZERO, movie)
							shots += 1
							await _wait(0.3)
							if seen.count(id + "_rolling") == 0:
								seen.append(id + "_rolling")
								await _wait(0.6)
								await _shot(dir, "tutorial_v%d_%s_shot" % [v, id])
							if not movie:
								game.fast_forward()
				var end_n: Node = tut.get_node_or_null("TutorialEnd") if tut and is_instance_valid(tut) else null
				res.append(["version %d (%s): every objective met in turn, %d shots" % [v, Tutorial.VERSIONS[v]["name"], shots], end_n != null and Game.tutorial_done()])
				res.append(["version %d: no aim guide of its own, the cue alone shows the aim" % v, not guide_seen])
				await _wait(0.8)
				await _shot(dir, "tutorial_v%d_end" % v)
				if end_n:
					var gifts := Game.gift_chests().size()
					var xp0 := Game.xp()
					(end_n.find_child("TutorialOpenChest", true, false) as Button).pressed.emit()
					await _wait(3.2)
					await _shot(dir, "tutorial_v%d_chest" % v)
					res.append(["version %d: the gift chest opens at once (no timer, no advert)" % v, gifts == 1 and Game.xp() > xp0 and Game.gift_chests().is_empty()])
					for n in end_n.find_children("*", "Button", true, false):
						if (n as Button).text in ["Done", "OK", "Continue"] and (n as Control).is_visible_in_tree():
							(n as Button).pressed.emit()
					await _wait(0.5)
					(end_n.find_child("TutorialMenu", true, false) as Button).pressed.emit()
					await _wait(0.6)
					res.append(["version %d: back on the main menu, no 'Play tutorial' now" % v, game == null and _screen.find_child("MenuTutorial", true, false) == null])
			# skipping doesn't count
			if movie:
				await _wait(1.0)
				Game.progress = keep_pr
				Game.request_save()
				for r in res:
					print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
				print("TUTORIAL %s" % ("PASS" if res.all(func(r): return r[1]) else "FAIL"))
				get_tree().quit()
				return
			_end_match()
			Game.progress = Game.fresh_progress()
			start_match({"mode": "practice", "tutorial": 2})
			await _wait(1.0)
			var tut2: Tutorial = hud.get_node_or_null("Tutorial")
			(tut2.find_child("TutorialSkip", true, false) as Button).pressed.emit()
			await _wait(0.6)
			res.append(["Skip -> the main menu, the tutorial not done and still offered", game == null and not Game.tutorial_done() and _screen.find_child("MenuTutorial", true, false) != null])
			Game.progress = keep_pr
			Game.request_save()
			_stack.clear()
			go("menu")
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("TUTORIAL %s" % ("PASS" if all_ok else "FAIL"))
		"tut_lang":
			# v1.1.15: the tutorial in every language: each objective's card (versions 0, 1 and 4 hold every text),
			# nothing left in English or cut off, the card above the table's far rail, and the end screen.
			# --langs=de,ta limits the languages.
			var langs := Loc.codes()
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					langs = Array(arg.substr(8).split(","))
			var problems := 0
			var tallest := 0.0
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			Game.set_s("ar_mode", "studio")
			for code in langs:
				Loc.set_language(code)
				for v in [0, 4, 1]:
					_end_match()
					Game.progress = Game.fresh_progress()
					start_match({"mode": "practice", "tutorial": v})
					await _wait(0.9)
					var tut: Tutorial = hud.get_node_or_null("Tutorial")
					var ids: Array = Tutorial.VERSIONS[v]["steps"]
					var pairs := []
					for i in ids.size():
						pairs.append([i, 0])
						if ids[i] == "hand":
							pairs.append([i, 1])
					for pr in pairs:
						tut.set("_busy", true)
						tut.step = pr[0]
						tut.phase = pr[1]
						tut.call("_show_text")
						await _wait(0.12)
						var card: Control = tut.find_child("TutorialCard", true, false)
						tallest = maxf(tallest, card.size.y)
						if card.get_global_rect().end.y > 330.0:
							problems += 1
							print("  TALL [%s/v%d/%s] the card ends at y %d (the far rail is at about 330)" % [code, v, tut.current(), card.get_global_rect().end.y])
						problems += _audit_text(code, "tutorial v%d %s" % [v, tut.current()])
						if code in ["de", "ta", "ar", "ja"] and v == 0 and tut.current() == "draw":
							await _shot(dir, "tut_lang_%s_draw" % code)
						if code in ["de", "ru"] and v == 4 and tut.current() == "eight":
							await _shot(dir, "tut_lang_%s_coach" % code)
					if v == 1:
						tut.call("_complete")
						await _wait(0.6)
						problems += _audit_text(code, "tutorial end")
						if code in ["de", "ta"]:
							await _shot(dir, "tut_lang_%s_end" % code)
				_end_match()
			Game.progress = keep_pr
			Loc.set_language("en")
			_stack.clear()
			go("menu")
			print("TUT_LANG %s: %d problems in %d languages (tallest card %d px)" % ["PASS" if problems == 0 else "FAIL", problems, langs.size(), tallest])
		"ios_check":
			# Run on an iPhone or the iOS simulator (the cloud build does: ios_plugin/ci.sh sim): the real ARKit
			# plugin and the real notch. --only=ios_check. Results are printed before the picture is taken.
			var res := []
			var has := Engine.has_singleton("EmeraldAR")
			res.append(["EmeraldAR plugin loaded (the ARKit GDExtension)", has])
			var avail := "none"
			if has:
				var p: Object = Engine.get_singleton("EmeraldAR")
				avail = str(p.call("availability"))
				var st: PackedFloat32Array = p.call("getState")
				print("[ios] availability: %s | %s" % [avail, p.call("getInfo")])
				res.append(["getState() gives the 40 numbers of the Android plugin", st.size() == 40])
			res.append(["on iOS with the plugin, a match starts in walk-around AR", stage.auto_mode() == Stage.Mode.WORLD_AR])
			var win := DisplayServer.window_get_size()
			var safe := DisplayServer.get_display_safe_area()
			print("[ios] screen %s, safe area %s, controls inset L%.0f T%.0f R%.0f B%.0f" % [win, safe,
				ui_root.offset_left, ui_root.offset_top, -ui_root.offset_right, -ui_root.offset_bottom])
			res.append(["controls kept inside the safe area", safe.size == win or ui_root.offset_left > 0.0 or ui_root.offset_bottom < 0.0])
			for r in res:   # the quick part, before anything heavy is drawn (a simulator without a GPU is slow)
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			start_match({"mode": "practice"})
			await _wait(4.0)
			print("[ios] AR state %d, reason '%s': %s" % [stage.ar_state, stage.ar_block, stage.ar_block_text()])
			if avail == "unsupported":
				# the simulator (or a very old device): no world tracking -> the ARKit message and Play without AR
				res.append(["no world tracking here -> AR blocked with the Apple ARKit message", stage.ar_state == Stage.ArState.BLOCKED and stage.ar_block_text().contains("Apple ARKit")])
			else:
				res.append(["AR starting, waiting for the camera answer, or running", stage.ar_state in [Stage.ArState.STARTING, Stage.ArState.RUNNING]])
			print("  %s  %s" % ["ok  " if res[-1][1] else "FAIL", res[-1][0]])
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
			print("IOS_CHECK %s" % ("PASS" if all_ok else "FAIL"))
			await _shot(dir, "ios_practice")
		"safe_area":
			# iPhone (v1.1.12): the controls stay clear of the Dynamic Island and the home bar.
			# iPhone 15 Pro in landscape: 2556 x 1179 px, 177 px kept free left and right, 63 px at the bottom.
			var res := []
			var win := Vector2i(2556, 1179)
			var safe := Rect2i(177, 0, 2556 - 354, 1179 - 63)
			apply_safe_area(safe, win)
			await _wait(0.4)
			var canvas := get_viewport().get_visible_rect().size
			var k := canvas / Vector2(win)
			var free := Rect2(Vector2(safe.position) * k, Vector2(safe.size) * k)
			var outside := []
			for b in ui_root.find_children("*", "Button", true, false):
				var btn := b as Button
				if btn.is_visible_in_tree() and not free.encloses(btn.get_global_rect().grow(-1.0)):
					outside.append(btn.text.substr(0, 24))
			res.append(["menu: every button inside the free area (%d px each side, %d px below)" % [int(177 * k.x), int(63 * k.y)], outside.is_empty(), str(outside)])
			await _shot(dir, "safe_area_menu")
			start_match({"mode": "practice"})
			await _wait(1.5)
			outside.clear()
			for b in ui_root.find_children("*", "Button", true, false):
				var btn := b as Button
				if btn.is_visible_in_tree() and not free.encloses(btn.get_global_rect().grow(-1.0)):
					outside.append(btn.text.substr(0, 24))
			res.append(["match: every HUD button inside the free area", outside.is_empty(), str(outside)])
			await _shot(dir, "safe_area_match")
			apply_safe_area(Rect2i(Vector2i.ZERO, win), win)
			res.append(["no notch -> no margins", is_zero_approx(ui_root.offset_left) and is_zero_approx(ui_root.offset_bottom)])
			# Android (4 Dec 2026): drawn edge to edge from Android 15, so it keeps clear of the camera hole too
			res.append(["iPhone and Android phones use the safe area; desktops don't",
				uses_safe_area("iOS") and uses_safe_area("Android") and not uses_safe_area("Windows") and not uses_safe_area("Linux")])
			# a phone with the camera hole on the left in landscape (Pixel-like: 2400 x 1080, 136 px), then turned round
			var pw := Vector2i(2400, 1080)
			apply_safe_area(Rect2i(136, 0, 2400 - 136, 1080), pw)
			var left_in := ui_root.offset_left > 0.0 and is_zero_approx(ui_root.offset_right)
			apply_safe_area(Rect2i(0, 0, 2400 - 136, 1080), pw)
			res.append(["Android camera hole: controls move in on its side, and follow it when the phone turns round",
				left_in and ui_root.offset_right < 0.0 and is_zero_approx(ui_root.offset_left)])
			apply_safe_area(Rect2i(Vector2i.ZERO, win), win)
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s %s" % ["ok  " if r[1] else "FAIL", r[0], "" if r[1] or r.size() < 3 else r[2]])
			print("SAFE_AREA %s" % ("PASS" if all_ok else "FAIL"))
		"ar_blocked":
			# AR is ARCore or nothing. When it can't start the game must say why, offer the fix, retry when the
			# player comes back, and never fall back to a gyro-only "AR".
			var res := []
			stage.arcore.simulate = true
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				return Transform3D(Basis.looking_at(Vector3(0, -0.6, -1.0), Vector3.UP), Vector3(0, 1.4, 0))
			# 1. Google Play Services for AR missing -> install button; back from the store -> AR starts
			stage.arcore.sim_availability = "not_installed"
			start_match({"mode": "practice"})
			await _wait(1.0)
			var inst: Button = hud.get("_ar_install")
			var plc: Button = hud.get("_ar_place")
			res.append(["needs install -> blocked + store button", stage.ar_state == Stage.ArState.BLOCKED and stage.ar_block == "not_installed" and inst.visible and not plc.visible])
			await _shot(dir, "ar_blocked_install")
			stage.arcore.sim_availability = "installed"
			stage.notification(NOTIFICATION_APPLICATION_RESUMED)
			await _wait(0.8)
			res.append(["back from the store -> AR running", stage.ar_state == Stage.ArState.RUNNING and plc.visible])
			# 2. session fails to start -> 3 attempts, then the reason on screen + Try again
			stage.arcore.sim_fail = "FatalException: simulated"
			start_match({"mode": "practice"})
			await _wait(1.0)
			res.append(["start failing -> still retrying, not blocked yet", stage.ar_state == Stage.ArState.STARTING])
			await _wait(2.5)
			var retry: Button = hud.get("_ar_retry")
			var det: Label = hud.get("_ar_detail")
			res.append(["3 failed starts -> blocked with the error shown", stage.ar_state == Stage.ArState.BLOCKED and stage.ar_block == "failed" and retry.visible and det.visible and det.text.contains("FatalException")])
			await _shot(dir, "ar_blocked_failed")
			stage.arcore.sim_fail = ""
			var rc := retry.get_global_rect().get_center()
			await _touch(0, rc, true)
			await _touch(0, rc, false)
			await _wait(0.8)
			res.append(["Try again -> AR running", stage.ar_state == Stage.ArState.RUNNING])
			# 3. camera busy -> says so at once (no pointless retries)
			stage.arcore.sim_fail = "CameraNotAvailableException"
			start_match({"mode": "practice"})
			await _wait(0.8)
			res.append(["camera busy -> blocked 'camera'", stage.ar_state == Stage.ArState.BLOCKED and stage.ar_block == "camera"])
			# 4. unsupported phone -> Play without AR starts the match in the Studio view
			stage.arcore.sim_fail = ""
			stage.arcore.sim_availability = "unsupported"
			start_match({"mode": "practice"})
			await _wait(0.8)
			var stu: Button = hud.get("_ar_studio")
			res.append(["unsupported -> blocked, no AR pretending", stage.ar_state == Stage.ArState.BLOCKED and stage.is_ar() and not stage.table_root.visible])
			var sc := stu.get_global_rect().get_center()
			await _touch(0, sc, true)
			await _touch(0, sc, false)
			await _wait(1.0)
			res.append(["Play without AR -> Studio, match on", stage.mode == Stage.Mode.STUDIO and game.state == PoolGame.State.AIM])
			# 5. iPhone (ARKit, v1.1.12): the reasons name Apple ARKit and never the Play Store; while iOS asks
			#    "allow the camera?" AR waits for the answer instead of timing out; "Don't Allow" -> app settings
			stage.arcore.ios = true
			Game.set_s("ar_mode", "auto")          # (v1.1.15: Play in place above stays chosen for the next matches)
			start_match({"mode": "practice"})
			await _wait(0.8)
			res.append(["iPhone without ARKit -> 'doesn't support Apple ARKit', no store button",
				stage.ar_block == "unsupported" and stage.ar_block_text().contains("Apple ARKit") and not (hud.get("_ar_install") as Button).visible])
			await _shot(dir, "ar_blocked_ios_unsupported")
			stage.arcore.sim_availability = "installed"
			stage.arcore.sim_asking = true
			start_match({"mode": "practice"})
			await _wait(0.8)
			stage.set("_ar_timer", 40.0)
			await _wait(0.5)
			res.append(["iPhone asking for the camera -> AR waits past the 25 s start limit", stage.ar_state == Stage.ArState.STARTING and stage.arcore.asking_permission])
			stage.arcore.sim_asking = false
			stage.arcore.sim_fail = "SecurityException: camera permission denied (allow the camera for Emerald 8 Ball Pool in Settings)"
			await _wait(0.8)
			var sett: Button = hud.get("_ar_settings")
			res.append(["iPhone, camera refused -> blocked 'permission' + app settings button", stage.ar_state == Stage.ArState.BLOCKED and stage.ar_block == "permission" and sett.visible and not (hud.get("_ar_install") as Button).visible])
			await _shot(dir, "ar_blocked_ios_permission")
			stage.arcore.sim_fail = ""
			stage.retry_ar()
			await _wait(0.8)
			res.append(["...camera allowed in Settings, back in the game -> AR running", stage.ar_state == Stage.ArState.RUNNING])
			var keep_loc := TranslationServer.get_locale()
			TranslationServer.set_locale("de")
			var help_de := ARCoreBridge.ios_help("Place world (on the main menu, and on the screen before a match) offers two ways. In front of me: point the phone at the floor or a desk and sweep it slowly until the table appears, then tap Place. It stays put in your room: walk all the way around it, lean in, crouch. Settings → World sets its size and height. Play in place: no camera, the table in its own world (the scene you picked in Choose Gear).\nAR uses Google ARCore (Google Play Services for AR). If AR can't start, the game tells you why and what to do; you can always play in place instead.")
			TranslationServer.set_locale(keep_loc)
			res.append(["iPhone help text (German): names Apple ARKit, not ARCore, rest translated",
				help_de.contains("AR nutzt Apple ARKit") and not help_de.contains("ARCore") and help_de.begins_with("„Welt platzieren“") and help_de.count("\n") == 1])
			stage.arcore.ios = false
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("AR_BLOCKED %s" % ("PASS" if all_ok else "FAIL"))
			stage.arcore.sim_availability = "installed"
			stage.arcore.simulate = false
		"ar":
			# simulated ARCore, mini table on a desk 0.75 m high seen from a chair: find it, place it, play
			stage.arcore.simulate = true
			stage.arcore.sim_floor = 0.75
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				var eye := Vector3(0, 1.2, 0.55)
				return Transform3D(Basis.looking_at(Vector3(0, 0.78, -0.25) - eye, Vector3.UP), eye)
			Game.set_s("surface", "desk")
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--scheme="):
					Game.set_s("control_scheme", a.substr(9))
			start_match({"mode": "practice"})
			await _wait(1.2)
			await _shot(dir, "ar_place")
			# press the real Place button (touch, like a phone)
			var pb: Button = hud.get("_ar_place")
			var pc := pb.get_global_rect().get_center()
			await _touch(0, pc, true)
			await _wait(0.05)
			var hov := get_viewport().gui_get_hovered_control()
			await _touch(0, pc, false)
			await _wait(0.3)
			print("PLACE %s (button disabled=%s, under finger: %s)" % ["PASS" if stage.placed else "FAIL", pb.disabled, str(hov.get_path()) if hov else "none"])
			if not stage.placed:
				# what is in the way? every visible control whose box holds the touch point
				print("  touch at ", pc, " button box ", pb.get_global_rect(), " visible ", pb.is_visible_in_tree(), " state ", game.state, " ar_state ", stage.ar_state)
				for c in get_tree().root.find_children("*", "Control", true, false):
					var cc := c as Control
					if cc.is_visible_in_tree() and cc.get_global_rect().has_point(pc) and cc.mouse_filter != Control.MOUSE_FILTER_IGNORE:
						print("    ", cc.get_path(), " filter ", cc.mouse_filter, " ", cc.get_class())
			if not stage.placed:
				stage.place_table()
			await _wait(1.0)
			await _shot(dir, "ar_play")
			stage.arcore.simulate = false
		"hand":
			# ball in hand: move the cue ball as often as you like; only the Place button makes it final
			var res := []
			start_match({"mode": "practice"})
			await _wait(0.6)
			stage.set_view(Stage.View.TOP)
			await _wait(1.6)
			var R: float = game.sim.R
			var place_btn: Button = hud.get("_hand_place")
			if game.state != PoolGame.State.BALL_IN_HAND:      # (Play in place starts the break by placing it, 22 Nov)
				game.start_ball_in_hand()
			await _wait(0.2)
			res.append(["hand button -> placing, Place button shown", game.state == PoolGame.State.BALL_IN_HAND and place_btn.visible])
			var pa := Vector2(-0.6, 0.2)
			var pb2 := Vector2(-0.2, -0.3)
			var pc2 := Vector2(-0.85, -0.1)
			var sa := stage.table_to_screen(pa, R)
			var sb := stage.table_to_screen(pb2, R)
			await _touch(0, sa, true)
			await _touch(0, sa, false)
			await _wait(0.1)
			res.append(["tap -> ball there, lifting the finger does NOT finish", game.cue_ball_pos().distance_to(pa) < 0.02 and game.state == PoolGame.State.BALL_IN_HAND])
			await _touch(0, sa, true)
			for k in 6:
				await _drag(0, sa.lerp(sb, (k + 1) / 6.0))
			await _touch(0, sb, false)
			await _wait(0.1)
			res.append(["drag -> ball follows, still placing", game.cue_ball_pos().distance_to(pb2) < 0.02 and game.state == PoolGame.State.BALL_IN_HAND])
			# finger on top of an object ball: the cue ball goes beside it, never inside it
			var ob := -1
			for i in game.sim.n:
				if game.sim.kind[i] != PoolSim.K_CUE and game.sim.st[i] != PoolSim.ST_POCKETED:
					ob = i
					break
			var so := stage.table_to_screen(game.sim.pos[ob], R)
			await _touch(0, so, true)
			await _touch(0, so, false)
			await _wait(0.1)
			var min_d := INF
			for i in game.sim.n:
				if game.sim.kind[i] != PoolSim.K_CUE and game.sim.st[i] != PoolSim.ST_POCKETED:
					min_d = minf(min_d, game.sim.pos[i].distance_to(game.cue_ball_pos()))
			res.append(["tap on another ball -> placed touching it, not overlapping (gap %.1f mm)" % ((min_d - 2.0 * R) * 1000.0), min_d >= 2.0 * R - 1e-4 and min_d < 2.0 * R + 0.03])
			# finger off the cloth (on the rail): stays on the table
			var s_out := stage.table_to_screen(Vector2(-game.sim.table.a - 0.08, 0.0), R)
			await _touch(0, s_out, true)
			await _touch(0, s_out, false)
			await _wait(0.1)
			res.append(["tap on the rail -> ball against the cushion, on the cloth", game.sim.table.in_bounds(game.cue_ball_pos()) and game.cue_ball_pos().x < -game.sim.table.a + R + 0.002])
			var sc2 := stage.table_to_screen(pc2, R)
			await _touch(0, sc2, true)
			await _touch(0, sc2, false)
			await _wait(0.3)
			await _shot(dir, "hand")
			var bc := place_btn.get_global_rect().get_center()
			await _touch(0, bc, true)
			await _touch(0, bc, false)
			await _wait(0.3)
			res.append(["Place -> aiming from the last spot, button gone", game.state == PoolGame.State.AIM and game.cue_ball_pos().distance_to(pc2) < 0.02 and not place_btn.visible and game.cue_view.visible])
			# versus: a foul gives ball in hand; same rules; after Place the hand button allows another go
			start_match({"mode": "versus", "vs_ai": false})
			await _wait(0.6)
			stage.set_view(Stage.View.TOP)
			await _wait(1.6)
			game.call("_set_break", false)    # a foul after the break (before it, the ball is kept behind the head string)
			game.rules.ball_in_hand = true
			game.call("_start_turn")
			await _wait(0.2)
			place_btn = hud.get("_hand_place")
			res.append(["match: foul -> ball in hand with Place button", game.state == PoolGame.State.BALL_IN_HAND and place_btn.visible])
			sa = stage.table_to_screen(pa, R)
			await _touch(0, sa, true)
			await _touch(0, sa, false)
			sb = stage.table_to_screen(pb2, R)
			await _touch(0, sb, true)
			await _touch(0, sb, false)
			await _wait(0.1)
			res.append(["match: two placements in a row, still placing", game.cue_ball_pos().distance_to(pb2) < 0.02 and game.state == PoolGame.State.BALL_IN_HAND])
			game.confirm_cue_placement()
			await _wait(0.2)
			var hand_btn: Button = hud.get("_btn_hand")
			res.append(["match: placed -> aiming; hand button still offered before the shot", game.state == PoolGame.State.AIM and hand_btn.visible])
			game.start_ball_in_hand()
			await _wait(0.1)
			res.append(["match: hand button -> placing again", game.state == PoolGame.State.BALL_IN_HAND])
			game.confirm_cue_placement()
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("HAND %s" % ("PASS" if all_ok else "FAIL"))
		"rail_cue":
			# the stick can't pass through the rail: near a cushion it starts resting on it
			var res := []
			start_match({"mode": "practice"})
			await _wait(0.6)
			var sim: PoolSim = game.sim
			var c := game.cue_index()
			var elev_w: Widgets.ElevationSlider = hud.get("_elev")
			# 4 cm off the long rail, shooting straight away from it
			sim.pos[c] = Vector2(0.25, sim.table.b - sim.R - 0.04)
			game.views[c].place(sim.pos[c])
			game.control.reset_for_turn(-PI / 2.0)
			game.control.elevation = 0.0
			await _wait(0.4)
			var e_min := sim.min_cue_elevation(sim.pos[c], -PI / 2.0)
			res.append(["near the rail the cue starts on the rail (%.1f deg), slider floor matches" % game.cue_elevation(), e_min > 10.0 and absf(game.cue_elevation() - e_min) < 0.01 and absf(elev_w.floor_deg - e_min) < 0.1 and absf(elev_w.effective() - e_min) < 0.1])
			# camera low and side-on to look along the rail
			stage.set("_manual", true)
			stage.set("_want_target", stage.table_root.global_transform * Vector3(0.25, 0.03, sim.table.b - 0.05))
			stage.set("_want_yaw", PI / 2.0)
			stage.set("_want_pitch", deg_to_rad(4.0))
			stage.set("_want_dist", 0.75)
			await _wait(1.6)
			await _shot(dir, "rail_cue_side")
			# turn the aim along the rail: the stick is over the open table, so it comes down
			game.control.yaw = 0.0
			await _wait(0.3)
			var e_along := game.cue_elevation()
			res.append(["aim along the rail -> cue comes down by itself (%.1f deg)" % e_along, e_along < 4.0 and absf(elev_w.floor_deg - e_along) < 0.1])
			# hit high on the ball: lower minimum
			game.control.yaw = -PI / 2.0
			game.control.offset = Vector2(0, 0.45)
			await _wait(0.3)
			res.append(["top spin -> lower minimum (%.1f deg)" % game.cue_elevation(), game.cue_elevation() < e_min - 3.0])
			game.control.offset = Vector2.ZERO
			# asking for more than the minimum works, asking for less doesn't
			game.control.elevation = 45.0
			await _wait(0.2)
			res.append(["45 deg requested -> 45 deg", absf(game.cue_elevation() - 45.0) < 0.01])
			game.control.elevation = 5.0
			await _wait(0.2)
			res.append(["5 deg requested -> held at the rail", absf(game.cue_elevation() - e_min) < 0.01])
			# the shot itself is played at that angle
			game.control.elevation = 0.0
			sim.events.clear()
			game.fire(-PI / 2.0, 0.5, Vector2.ZERO, 0.0)
			await _wait(0.15)
			var flat := PoolSim.new(sim.table)
			var fc := flat.add_ball(Vector2.ZERO, 0, PoolSim.K_CUE)
			flat.strike(fc, 0.0, 0.5, Vector2.ZERO, 0.0)
			res.append(["shot played at the rail angle, not level", sim.cue_clearance and game.undo_sim != null])
			stage.set("_manual", false)
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("RAIL_CUE %s" % ("PASS" if all_ok else "FAIL"))
		"sound":
			# table sounds: intensity tiers follow impact speed, variations rotate, sound sits at the impact
			var res := []
			start_match({"mode": "practice"})
			await _wait(0.6)
			var tiers := Sfx.tier_count("ball")
			res.append(["bank loaded: ball %d tiers x %d, cushion %d, cue %d" % [tiers, Sfx.variation_count("ball", 0), Sfx.tier_count("cushion"), Sfx.tier_count("cue")], tiers >= 1 and Sfx.tier_count("cushion") >= 1 and Sfx.tier_count("cue") >= 1])
			# loudness rises with speed, silent below the threshold
			var mono := true
			var prev := -INF
			for v in [0.04, 0.1, 0.3, 0.8, 1.5, 3.0, 5.5]:
				var d := Sfx.level_db("ball", v)
				mono = mono and d > prev
				prev = d
			res.append(["ball loudness: silent < 3 cm/s, %.0f dB at 5 cm/s ... 0 dB at 5.5 m/s, always rising" % Sfx.level_db("ball", 0.05), mono and Sfx.level_db("ball", 0.02) == -INF and absf(Sfx.level_db("ball", 5.5)) < 0.01 and Sfx.level_db("ball", 0.05) < -20.0])
			# tier choice: gentle -> softest, hard -> hardest, in between a mix that leans with speed
			if tiers >= 3:
				var cnt := func(v: float) -> Array:
					var c := []
					c.resize(tiers)
					c.fill(0)
					for k in 400:
						c[Sfx.pick_tier("ball", v)] += 1
					return c
				var c_soft: Array = cnt.call(0.1)
				var c_hard: Array = cnt.call(5.0)
				var c_lo: Array = cnt.call(0.4)
				var c_hi: Array = cnt.call(0.9)
				res.append(["tiers: 0.1 m/s all soft %s, 5 m/s all hard %s, 0.4 -> %s, 0.9 -> %s" % [c_soft, c_hard, c_lo, c_hi],
					c_soft[0] == 400 and c_hard[tiers - 1] == 400 and c_lo[0] > c_lo[1] and c_hi[1] > c_hi[0] and c_lo[1] > 20])
			# a real break through the game: many clacks, loud ones from hard tiers, placed on the table
			Sfx.log_hits = true
			Sfx.hits.clear()
			game.fire(0.0, 1.0, Vector2.ZERO, 0.0)
			var roll_peak := 0.0
			for k in 240:
				await get_tree().physics_frame
				roll_peak = maxf(roll_peak, float(Sfx.get("_roll_target")))
			var balls := Sfx.hits.filter(func(h): return h["kind"] == "ball")
			var cush := Sfx.hits.filter(func(h): return h["kind"] == "cushion")
			var cues := Sfx.hits.filter(func(h): return h["kind"] == "cue")
			var dbs := balls.map(func(h): return float(h["db"]))
			var tiers_used := {}
			var repeats := 0
			var last_s := {}
			var on_table := true
			var tbl: Vector3 = stage.table_root.global_position
			for h in balls:
				tiers_used[h["tier"]] = true
				if last_s.get(h["tier"], -1) == h["sample"] and Sfx.variation_count("ball", h["tier"]) > 1:
					repeats += 1
				last_s[h["tier"]] = h["sample"]
				var pp: Vector3 = h["pos"]
				on_table = on_table and absf(pp.x - tbl.x) < 1.3 and absf(pp.z - tbl.z) < 0.75 and absf(pp.y - tbl.y) < 0.2
			res.append(["break: the 23 contacts of the rack play as its %d loudest clacks (%.0f to %.0f dB), %d cushion hits, %d cue hit" % [balls.size(), dbs.min() if dbs.size() > 0 else 0.0, dbs.max() if dbs.size() > 0 else 0.0, cush.size(), cues.size()],
				balls.size() >= 5 and balls.size() <= 12 and cush.size() >= 2 and cues.size() == 1 and dbs.max() > -3.0 and dbs.min() < -6.0])
			res.append(["break uses %d intensity tiers, no sample twice in a row (%d repeats), all placed on the table" % [tiers_used.size(), repeats], tiers_used.size() >= mini(tiers, 2) and repeats == 0 and on_table])
			res.append(["cue hit at full power from the hardest tier, at the cue ball", cues.size() == 1 and cues[0]["tier"] == Sfx.tier_count("cue") - 1 and float(cues[0]["db"]) > -1.0])
			res.append(["rolling bed rose with the break (peak %.2f)" % roll_peak, roll_peak > 0.5])
			game.fast_forward()
			for k in 600:
				await get_tree().physics_frame
				if game.state != PoolGame.State.ROLLING:
					break
			await _wait(0.2)
			res.append(["balls stopped -> rolling bed off", float(Sfx.get("_roll_target")) == 0.0 and game.state == PoolGame.State.AIM])
			# a soft tap: quiet, from the softest tier
			Sfx.hits.clear()
			var c := game.cue_index()
			var o := -1
			for i in game.sim.n:
				if game.sim.kind[i] != PoolSim.K_CUE and game.sim.st[i] != PoolSim.ST_POCKETED:
					o = i
					break
			game.sim.pos[c] = game.sim.pos[o] + Vector2(-0.12, 0.0)
			# make room: park every other ball out of the way of this little test
			var yaw_to := 0.0
			game.fire(yaw_to, 0.04, Vector2.ZERO, 0.0)
			for k in 200:
				await get_tree().physics_frame
				if game.state != PoolGame.State.ROLLING:
					break
			var soft := Sfx.hits.filter(func(h): return h["kind"] == "ball")
			res.append(["gentle tap: %s" % (("%.0f dB, tier %d at %.2f m/s" % [soft[0]["db"], soft[0]["tier"], soft[0]["speed"]]) if soft.size() > 0 else "no contact"),
				soft.size() > 0 and float(soft[0]["db"]) < -12.0 and int(soft[0]["tier"]) <= 1])
			# pocket: drop + return-rail tail
			Sfx.hits.clear()
			game.call("_pocket_sound", game.sim.table.pockets[0]["hole"], 2.5)
			await _wait(0.4)
			var kinds := Sfx.hits.map(func(h): return h["kind"])
			res.append(["fast pot: %s" % str(kinds), "pocket" in kinds and "cushion" in kinds and (Sfx.tier_count("pocket_roll") == 0 or "pocket_roll" in kinds)])
			Sfx.log_hits = false
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("SOUND %s" % ("PASS" if all_ok else "FAIL"))
		"table_resize":
			# Debug → Table in the middle of a match (6 Dec 2026, Randy's photo: "some balls are stuck in the edge"):
			# the balls go with the table, and a tap that only stops a gliding list leaves a slider alone
			var res := []
			start_match({"mode": "practice"})
			await _wait(1.0)
			game.fire(0.0, 1.0, Vector2.ZERO, 0.0)
			await _wait(0.6)
			game.fast_forward()
			var t0 := Time.get_ticks_msec()
			while game.state != PoolGame.State.AIM and Time.get_ticks_msec() - t0 < 90000:
				await _wait(0.2)
			var lined_up := func() -> Array:
				var g: TableGeom = stage.table_view.geom
				var worst := 0.0
				var bad := []
				for i in game.sim.n:
					if game.sim.st[i] == PoolSim.ST_POCKETED:
						continue
					var v: BallView = game.views[i]
					var q: Vector2 = game.sim.pos[i]
					var off := v.position.distance_to(Vector3(q.x, g.ball_r, q.y))
					var past := maxf(absf(q.x) - (g.a - g.ball_r), absf(q.y) - (g.b - g.ball_r))
					worst = maxf(worst, past)
					if off > 0.001 or past > 1e-4 or absf(v.radius - g.ball_r) > 1e-6 or not v.visible:
						bad.append(game.sim.num[i])
					for j in range(i + 1, game.sim.n):
						if game.sim.st[j] != PoolSim.ST_POCKETED and q.distance_to(game.sim.pos[j]) < 2.0 * g.ball_r - 1e-4:
							bad.append("%d+%d" % [game.sim.num[i], game.sim.num[j]])
				return [game.sim.table == g and bad.is_empty(), "%s; worst %.1f mm past the cushion line" % [str(bad) if bad.size() > 0 else "every ball on the cloth", worst * 1000.0]]
			res.append(["the break has stopped (the table is changed with the balls at rest)", game.state == PoolGame.State.AIM and not game.sim.is_moving()])
			var before := game.sim.pos.duplicate()
			Game.set_s("table_length", 1.98)
			Game.set_s("table_width", 0.99)
			await _wait(0.3)
			var r7: Array = lined_up.call()
			res.append(["7 ft chosen in the middle of the game: the game plays on the table on show (%s)" % r7[1], r7[0] and absf(game.sim.table.length - 1.98) < 1e-6])
			await _shot(dir, "table_resize_7ft")
			Game.set_s("ball_radius", 0.026)
			await _wait(0.3)
			var rr: Array = lined_up.call()
			res.append(["smaller balls: new ball pictures, the game plays with them (%s)" % rr[1], rr[0] and absf(game.sim.R - 0.026) < 1e-6 and absf(game.cue_view.ball_r - 0.026) < 1e-6])
			Game.reset_table()
			await _wait(0.3)
			var rb: Array = lined_up.call()
			var back := 0.0
			for i in game.sim.n:
				if game.sim.st[i] != PoolSim.ST_POCKETED:
					back = maxf(back, game.sim.pos[i].distance_to(before[i]))
			res.append(["Reset table: back on the 8 ft table, the balls back near where they were (%.0f mm at most; %s)" % [back * 1000.0, rb[1]], rb[0] and back < 0.06])
			game.fire(PI * 0.5, 0.8, Vector2.ZERO, 0.0)
			await _wait(0.6)
			game.fast_forward()
			t0 = Time.get_ticks_msec()
			while game.state != PoolGame.State.AIM and Time.get_ticks_msec() - t0 < 90000:
				await _wait(0.2)
			var ra: Array = lined_up.call()
			res.append(["a shot afterwards stays on the table (%s)" % ra[1], ra[0]])
			# the slider: a tap that only stops the list gliding from a swipe leaves the value as it was
			var sc := ScrollContainer.new()
			sc.position = Vector2(100, 100)
			sc.size = Vector2(600, 300)
			ui_root.add_child(sc)
			var vb := VBoxContainer.new()
			vb.custom_minimum_size = Vector2(580, 1200)
			sc.add_child(vb)
			var sl := Widgets.TouchSlider.new()
			sl.custom_minimum_size = Vector2(560, 56)
			sl.min_value = 0.0
			sl.max_value = 1.0
			sl.step = 0.01
			sl.value = 0.5
			vb.add_child(sl)
			await _wait(0.2)
			var tap := func(x: float, glide: bool) -> void:
				var ev := InputEventMouseButton.new()
				ev.button_index = MOUSE_BUTTON_LEFT
				ev.position = Vector2(x, 28)
				ev.pressed = true
				sl._gui_input(ev)
				if glide:
					sc.scroll_vertical += 37
				var up := ev.duplicate() as InputEventMouseButton
				up.pressed = false
				sl._gui_input(up)
			tap.call(500.0, true)
			var v_glide := sl.value
			tap.call(500.0, false)
			res.append(["slider: a tap that stops a gliding list leaves it (%.2f), a tap on a still list sets it (%.2f)" % [v_glide, sl.value], is_equal_approx(v_glide, 0.5) and sl.value > 0.8])
			sc.queue_free()
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("TABLE_RESIZE %s" % ("PASS" if all_ok else "FAIL"))
		"adjust":
			# AR: pause menu -> move / raise / lower the placed table (simulated ARCore)
			var res := []
			stage.arcore.simulate = true
			stage.arcore.sim_floor = 0.0
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				var eye := Vector3(0, 1.5, 0.6)
				return Transform3D(Basis.looking_at(Vector3(0, 0.3, -2.4) - eye, Vector3.UP), eye)
			Game.set_s("surface", "floor")
			start_match({"mode": "practice"})
			await _wait(1.2)
			res.append(["before the table is placed the pause menu has no move item", not can_move_table()])
			stage.place_table()
			await _wait(0.8)
			var y0: float = stage.table_root.global_position.y
			var p0: Vector3 = stage.table_root.global_position
			pause()
			await _wait(0.3)
			var labels := []
			for b in _pause.find_children("*", "Button", true, false):
				labels.append((b as Button).text.strip_edges())
			res.append(["pause menu offers it: %s" % str(labels.filter(func(t): return t.contains("table") or t.contains("Music"))), "Move / raise / lower table" in labels and "Music during the game: Off" in labels])
			await _shot(dir, "adjust_pause")
			move_table()
			await _wait(0.3)
			var panel: Control = hud.get("_adjust_panel")
			res.append(["-> game resumes with the move panel open", not get_tree().paused and panel.visible and stage.adjusting])
			for k in 5:
				hud.call("_start_lift", 1)
			hud.set("_lift_dir", 0)
			await _wait(0.2)
			res.append(["Raise x5 -> table 5 cm higher (%.1f cm)" % ((stage.table_root.global_position.y - y0) * 100.0), absf(stage.table_root.global_position.y - y0 - 0.05) < 0.001])
			hud.call("_start_lift", -1)   # press and hold Lower
			await _wait(1.35)
			hud.set("_lift_dir", 0)
			var held: float = stage.table_root.global_position.y - y0
			res.append(["hold Lower 1.35 s -> keeps going (now %.1f cm)" % (held * 100.0), held < -0.02 and held > -0.25])
			# drag the table a little with one finger
			var sp := get_viewport().get_visible_rect().size * Vector2(0.5, 0.45)
			await _touch(0, sp, true)
			for k in 5:
				await _drag(0, sp + Vector2(30.0 * (k + 1), 0))
			await _touch(0, sp + Vector2(150, 0), false)
			await _wait(0.2)
			var moved: float = Vector2(stage.table_root.global_position.x - p0.x, stage.table_root.global_position.z - p0.z).length()
			res.append(["one-finger drag moves it (%.0f cm) at the same height" % (moved * 100.0), moved > 0.05 and absf(stage.table_root.global_position.y - y0 - held) < 0.002])
			await _shot(dir, "adjust_panel")
			var before_done: Vector3 = stage.table_root.global_position
			hud.close_table_adjust()
			await _wait(0.8)
			res.append(["Done -> table stays exactly there, anchored", not stage.adjusting and not panel.visible and stage.table_root.global_position.distance_to(before_done) < 0.001 and stage.arcore.anchor_tracking == 2])
			# (6 Dec 2026) and the balls are still exactly where the game has them, on the cloth
			var off_mm := 0.0
			for i in game.sim.n:
				if game.sim.st[i] != PoolSim.ST_POCKETED:
					var bv: BallView = game.views[i]
					var want := stage.table_root.global_transform * Vector3(game.sim.pos[i].x, bv.radius, game.sim.pos[i].y)
					off_mm = maxf(off_mm, bv.global_position.distance_to(want) / stage.table_scale() * 1000.0)
			res.append(["the balls moved with the table (%.2f mm off at most)" % off_mm, off_mm < 0.5])
			hud.open_table_adjust()
			await _wait(0.2)
			for b in panel.find_children("*", "Button", true, false):
				if (b as Button).text.strip_edges() == "Place again":
					(b as Button).pressed.emit()
			await _wait(0.4)
			res.append(["Place again -> back to finding the floor, lift reset on the next placement", not stage.placed and not panel.visible and (hud.get("_ar_panel") as Control).visible])
			stage.place_table()
			await _wait(0.3)
			res.append(["placed again on the floor (lift %.0f cm)" % (stage.ar_lift * 100.0), stage.ar_lift == 0.0 and absf(stage.table_root.global_position.y - y0) < 0.002])
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("ADJUST %s" % ("PASS" if all_ok else "FAIL"))
			stage.arcore.simulate = false
			Game.set_s("surface", "desk")
		"music":
			# menu playlist: one song at a time, 1 s gap, random, never the last one, all songs cycle
			var res := []
			var real := Sfx.songs.duplicate()
			res.append(["songs found: %s" % str(real.map(func(p): return p.get_file())), real.size() >= 1 and real.all(func(p): return not p.to_lower().contains("trim"))])
			res.append(["menu: music playing (%s)" % Sfx.current_song.get_file(), Sfx.music_should_play() and (Sfx.get("_music") as AudioStreamPlayer).playing])
			# exactly the eight songs Randy wants (v1.1.11: the four "Soccer" songs from v1.1.10 are out again)
			var names: Array = real.map(func(p): return p.get_file())
			var want_songs := []
			for n in range(2, 10):
				want_songs.append("brass_breakbeats_%d.mp3" % n)
			res.append(["8 songs, brass_breakbeats_2-9, nothing else (no Soccer songs)", real.size() == 8 and want_songs.all(func(n): return n in names)])
			var lens := []
			var loads_ok := true
			for p in real:
				var st = load(p)
				var sec: float = st.get_length() if st is AudioStream else 0.0
				lens.append("%s %d s" % [p.get_file().get_basename(), int(sec)])
				loads_ok = loads_ok and st is AudioStream and sec > 50.0 and sec < 240.0
			res.append(["every song loads and runs 1-3 minutes (%s)" % ", ".join(lens), loads_ok])
			# the song the game starts with is random: 600 launches with the real songs
			var keep_last := str(Game.get_s("last_song"))
			var openers := {}
			var prev := ""
			var never_prev := true
			for k in 600:
				Game.set_s("last_song", prev)
				Sfx.set("_bag", [] as Array[String])
				var op := Sfx.next_song()
				never_prev = never_prev and op != prev
				openers[op] = int(openers.get(op, 0)) + 1
				prev = op
			var lo := 9999
			var hi := 0
			for v in openers.values():
				lo = mini(lo, v)
				hi = maxi(hi, v)
			res.append(["600 launches: every one of the %d songs starts the game sometimes (%d-%d times each), never the one heard last" % [real.size(), lo, hi],
				openers.size() == real.size() and lo >= 300 / real.size() and hi <= 900 / real.size() and never_prev])   # within half and one and a half times a fair share
			Game.set_s("last_song", keep_last)
			# the order logic, with three stand-in names
			Sfx.songs.assign(["res://a.ogg", "res://b.ogg", "res://c.ogg"])
			Sfx.set("_bag", [] as Array[String])
			var seq := []
			var rep_n := 0
			var bad_rounds := 0
			for k in 300:
				var nx := Sfx.next_song()
				if seq.size() > 0 and seq.back() == nx:
					rep_n += 1
				seq.append(nx)
				Game.set_s("last_song", nx)
			for k in range(0, 300, 3):
				var round_set := {}
				for j in 3:
					round_set[seq[k + j]] = true
				if round_set.size() != 3:
					bad_rounds += 1
			var firsts := {}
			for k in range(0, 300, 3):
				firsts[seq[k]] = true
			res.append(["300 picks: %d back-to-back repeats, %d rounds missing a song, order varies (%d different openers)" % [rep_n, bad_rounds, firsts.size()], rep_n == 0 and bad_rounds == 0 and firsts.size() == 3])
			# coming back (new menu visit or new launch): never the song that played last
			var ok_restart := true
			for k in 60:
				var last: String = ["res://a.ogg", "res://b.ogg", "res://c.ogg"][k % 3]
				Game.set_s("last_song", last)
				Sfx.set("_bag", [] as Array[String])
				ok_restart = ok_restart and Sfx.next_song() != last
			res.append(["fresh start 60 times: first song is never the last one played", ok_restart])
			Sfx.songs.assign(real)
			Sfx.set("_bag", [] as Array[String])
			# 1 second gap between songs
			var pl: AudioStreamPlayer = Sfx.get("_music")
			var first_song := Sfx.current_song
			Game.set_s("last_song", first_song)   # (the stand-in names above overwrote it)
			pl.stop()
			pl.finished.emit()
			await _wait(0.5)
			var silent_mid := not pl.playing
			await _wait(0.9)
			res.append(["song ends -> 1 s of silence -> next song%s" % ("" if real.size() < 2 else " (a different one)"), silent_mid and pl.playing and (real.size() < 2 or Sfx.current_song != first_song)])
			# no music during a match unless the player turns it on
			Game.set_s("music_in_game", false)
			start_match({"mode": "practice"})
			await _wait(1.0)
			res.append(["match starts -> music fades out and stops", not pl.playing and not Sfx.music_should_play()])
			Game.set_s("music_in_game", true)
			await _wait(0.3)
			res.append(["'Music during the game' on -> plays", pl.playing])
			Game.set_s("music_in_game", false)
			await _wait(0.8)
			res.append(["...off again -> stops", not pl.playing])
			var before_menu := str(Game.get_s("last_song"))
			quit_to("menu")
			await _wait(0.5)
			res.append(["back to the menu -> music again%s" % ("" if real.size() < 2 else ", not the song from before"), pl.playing and (real.size() < 2 or Sfx.current_song != before_menu)])
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("MUSIC %s" % ("PASS" if all_ok else "FAIL"))
		"rematch":
			# regression: leftover balls / cues from the previous match must not stay on the table
			var counts := func() -> Array:
				var c := [0, 0, 0, 0]
				for n in stage.table_root.get_children():
					if n.is_queued_for_deletion():
						continue
					if n is BallView: c[0] += 1
					elif n is CueView: c[1] += 1
					elif n is AimGuide: c[2] += 1
					elif n is MeshInstance3D and n != stage.table_view: c[3] += 1
				return c
			var ok := true
			quit_to("menu")                    # (a step before may have left a match on the table)
			await _wait(0.4)
			var base: Array = counts.call()   # menu table: no balls, no cue
			for sc in ["ghost_target", "pro_dial"]:
				Game.set_s("control_scheme", sc)
				start_match({"mode": "practice"})
				await _wait(0.4)
				game.control.power = 0.8
				game.control.shot_requested.emit()
				await _wait(1.0)
				var c1: Array = counts.call()
				start_match({"mode": "versus", "vs_ai": true, "ai_level": 0})
				await _wait(0.4)
				var c2: Array = counts.call()
				restart()
				await _wait(0.4)
				var c3: Array = counts.call()
				quit_to("menu")
				await _wait(0.4)
				var c4: Array = counts.call()
				print("rematch %s: practice %s, new match %s, restart %s, menu %s" % [sc, c1, c2, c3, c4])
				var expect := [16, 1, 1]
				ok = ok and c2.slice(0, 3) == expect and c3.slice(0, 3) == expect and c4 == base
			print("REMATCH %s" % ("PASS" if ok else "FAIL"))
		"lang":
			# every screen in every language: screenshots + a check for text left in English or cut off
			var langs := Loc.codes()
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					langs = Array(arg.substr(8).split(","))
			var problems := 0
			_end_match()            # (a step before may have left a match running under the menus)
			Game.set_s("ar_mode", "studio")
			for code in langs:
				Loc.set_language(code)
				var keep_q: Array = Game.packages().duplicate()
				Game.progress["packages"] = [3, 45]        # so the package page and the menu's package button show
				# the XP chest waiting (its time, and the advert offer the stand-ins show) and the first package still unlocking
				var keep_chest: Array = [Game.progress.get("chest_at", 0), Game.progress.get("chest_from", 0), Game.progress.get("chest_cut", false), Game.get_s("ad_standins")]
				Game.progress["chest_from"] = Game.now() - 600
				Game.progress["chest_cut"] = false
				Game.progress["chest_at"] = Game.now() + XP.CHEST_WAIT - 600
				Game.settings["ad_standins"] = true
				if not Game.progress.has("pk_time"):
					Game.progress["pk_time"] = {}
				(Game.progress["pk_time"] as Dictionary)["3"] = Game.now()
				for scr in ["menu", "online", "gear", "packages", "chest", "vs_ai", "pass_play", "controls", "settings", "help", "place_world"]:
					_stack.clear()
					Game.world_ready = "" if scr in ["menu", "place_world"] else "studio"   # (v1.1.15: the menu's Place world button)
					go(scr)
					await _wait(0.5)
					problems += _audit_text(code, scr)
					if scr == "place_world":
						await _shot(dir, "lang_%s_%s" % [code, scr])
						problems += await _place_world_fits(code)
						continue
					if scr == "menu":
						# the daily gift and the packages sit under the buttons, never on them
						var corner: Control = _screen.get_node_or_null("MenuCorner")
						var col2: Control = _screen.get_node_or_null("MenuColumn")
						var card2: Control = _screen.find_child("GearCard", true, false)
						if corner and col2 and corner.get_global_rect().position.y < col2.get_global_rect().end.y - 1.0:
							problems += 1
							print("  OVERLAP [%s/menu] the corner starts at y %d, the buttons end at %d" % [code, corner.get_global_rect().position.y, col2.get_global_rect().end.y])
						if corner and card2 and corner.get_global_rect().position.x < card2.get_global_rect().end.x + 10.0:
							problems += 1
							print("  OVERLAP [%s/menu] the corner reaches the gear card" % code)
					if scr == "menu":
						# the button column must stay clear of the game's name beside it
						var ml: Control = _screen.get_node_or_null("MenuLeft")
						var mc: Control = _screen.get_node_or_null("MenuColumn")
						if ml and mc:
							print("  menu gap [%s] %d px" % [code, mc.get_global_rect().position.x - ml.get_global_rect().end.x])
							var mtl: Label = ml.find_child("MenuTitle", false, false)
							if mtl:
								var tw: float = mtl.get_theme_font("font").get_string_size(mtl.text, HORIZONTAL_ALIGNMENT_LEFT, -1, mtl.get_theme_font_size("font_size")).x
								var tgap: float = mc.get_global_rect().position.x - (mtl.get_global_rect().position.x + tw)
								print("  title gap [%s] %d px" % [code, tgap])
								if tgap < 40.0:
									problems += 1
									print("  TOO CLOSE [%s/menu] the name ends %d px from the buttons" % [code, tgap])
						if ml and mc and mc.get_global_rect().position.x < ml.get_global_rect().end.x + 20.0:
							problems += 1
							print("  OVERLAP [%s/menu] buttons start at %d, the title ends at %d" % [code, mc.get_global_rect().position.x, ml.get_global_rect().end.x])
					await _shot(dir, "lang_%s_%s" % [code, scr])
					if scr in ["settings", "help", "controls"]:
						var sc := _screen.find_children("*", "ScrollContainer", true, false)
						if not sc.is_empty():
							(sc[0] as ScrollContainer).scroll_vertical = 100000
							await _wait(0.3)
							problems += _audit_text(code, scr + "_end")
							await _shot(dir, "lang_%s_%s_end" % [code, scr])
				Game.progress["packages"] = keep_q
				Game.progress["chest_at"] = keep_chest[0]
				Game.progress["chest_from"] = keep_chest[1]
				Game.progress["chest_cut"] = keep_chest[2]
				Game.settings["ad_standins"] = keep_chest[3]
				(Game.progress.get("pk_time", {}) as Dictionary).erase("3")
				if "--menus" in OS.get_cmdline_user_args():
					continue   # menu screens only (quick)
				if "--brk" in OS.get_cmdline_user_args():
					# the break only (quick): its turn banner and the place-the-cue-ball hint
					Game.set_s("control_scheme", "slingshot")
					start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
					await _wait(0.7)
					problems += _audit_text(code, "versus_banner")
					await _shot(dir, "lang_%s_versus_banner" % code)
					await _wait(1.8)
					if game.state != PoolGame.State.BALL_IN_HAND:
						game.start_ball_in_hand()
					await _wait(0.4)
					problems += _audit_text(code, "break_place")
					await _shot(dir, "lang_%s_break_place" % code)
					_end_match()
					continue
				for scheme in ["pro_dial", "phone_cue", "crank", "trackpad"]:
					Game.set_s("control_scheme", scheme)
					start_match({"mode": "practice"})
					await _wait(1.6)
					problems += _audit_text(code, "practice_" + scheme)
					await _shot(dir, "lang_%s_practice_%s" % [code, scheme])
				if game.state != PoolGame.State.BALL_IN_HAND:
					game.start_ball_in_hand()
				await _wait(0.4)
				problems += _audit_text(code, "ball_in_hand")
				await _shot(dir, "lang_%s_hand" % code)
				Game.set_s("control_scheme", "slingshot")
				start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
				await _wait(0.7)
				problems += _audit_text(code, "versus_banner")
				await _shot(dir, "lang_%s_versus_banner" % code)
				await _wait(1.8)
				if game.state != PoolGame.State.BALL_IN_HAND:
					game.start_ball_in_hand()   # the break: the cue ball may be moved behind the line
				await _wait(0.4)
				problems += _audit_text(code, "break_place")
				await _shot(dir, "lang_%s_break_place" % code)
				game.confirm_cue_placement()
				await _wait(0.2)
				pause()
				await _wait(0.4)
				problems += _audit_text(code, "pause")
				problems += _pause_fits(code, "pause")
				await _shot(dir, "lang_%s_pause" % code)
				resume()
				# the gear drawer (Choose Gear on the right, in a match)
				hud.open_gear()
				await _wait(0.6)
				problems += _audit_text(code, "gear_drawer")
				var gdp: Control = hud.find_child("GearDrawerPanel", true, false)
				if gdp and not get_viewport().get_visible_rect().grow(1.0).encloses(gdp.get_global_rect()):
					problems += 1
					print("  OFF SCREEN [%s/gear_drawer] %s" % [code, gdp.get_global_rect()])
				var gdh: Control = gdp.get_child(0).get_child(0) if gdp else null
				if gdh and gdh.get_combined_minimum_size().x > gdp.size.x - 40.0:
					problems += 1
					print("  TOO WIDE [%s/gear_drawer] the heading row needs %d px" % [code, gdh.get_combined_minimum_size().x])
				await _shot(dir, "lang_%s_drawer" % code)
				var gdr = hud.find_child("GearDrawer", true, false)
				if gdr:
					gdr.close()
				await _wait(0.4)
				# v1.1.5: the potted-ball cards and the groups card, and the top view's free look with its hint
				Game.set_s("reduced_motion", true)
				game.ball_potted.emit(12, 0)
				game.ball_potted.emit(0, 1)
				game.rules.groups = [EightBall.Group.STRIPES, EightBall.Group.SOLIDS]
				game.groups_set.emit()
				(hud.get("_btn_views")[2] as Button).pressed.emit()
				await _wait(0.3)
				stage.set_free_look(true)
				await _wait(0.4)
				problems += _audit_text(code, "pot_feed_free_look")
				var pf: PotFeed = hud.pot_feed()
				for slot in pf.get_child(0).get_children():
					var cr: Rect2 = (slot.get_child(0) as Control).get_global_rect()
					if not get_viewport().get_visible_rect().encloses(cr) or cr.size.x > 560.0:
						problems += 1
						print("  TOO WIDE / OFF SCREEN [%s/pot_feed] %s" % [code, cr])
				await _shot(dir, "lang_%s_feed" % code)
				stage.set_free_look(false)
				(hud.get("_btn_views")[0] as Button).pressed.emit()
				Game.set_s("reduced_motion", false)
				await _wait(0.3)
				# a win with every XP line showing, two levels gained and packages to open: the fullest the score screen gets
				var keep_q2: Array = Game.packages().duplicate()
				Game.progress["packages"] = range(6, 33)   # 27 waiting: the longest the button text gets in normal play
				_results = Overlays.Results.new(self, {"mode": "versus", "winner": 0, "winner_name": game.player_names[0], "reason": "Sank the 8!", "shots": 23, "vs_ai": true, "ai_level": 2,
					"xp": {"balls": 8, "ball_xp": 100, "streak_xp": 4, "combo_xp": 3, "eight_xp": 28, "win_xp": 40, "factor": 0.5, "total": 175, "best_streak": 2, "mode": "cpu"},
					"gain": {"from": 5, "to": 7, "xp_from": XP.total_for(6) - 40, "xp_to": XP.total_for(7) + 20}})
				overlay_host.add_child(_results)
				await _wait(4.6)
				problems += _audit_text(code, "results")
				for rb in _results.find_children("*", "Button", true, false):
					var rr: Rect2 = (rb as Control).get_global_rect()
					if (rb as Control).is_visible_in_tree() and (rr.end.y > get_viewport().get_visible_rect().size.y + 1.0 or rr.position.y < 0.0):
						problems += 1
						print("  OFF SCREEN [%s/results] the score screen is too tall: a button ends at y %d" % [code, rr.end.y])
				Game.progress["packages"] = keep_q2
				await _shot(dir, "lang_%s_results" % code)
				_results.queue_free()
				_results = null
				# Practice's rack-cleared screen, and what the XP chest gives (with a level gained)
				_results = Overlays.RackCleared.new(self, {"shots": 27, "seconds": 754})
				overlay_host.add_child(_results)
				await _wait(0.8)
				problems += _audit_text(code, "rack_cleared")
				await _shot(dir, "lang_%s_rack" % code)
				_results.queue_free()
				_results = null
				var xr := RewardScreens.XpReveal.new(self, {"xp": 69, "gain": {"from": 9, "to": 10, "xp_from": XP.total_for(10) - 30, "xp_to": XP.total_for(10) + 39}})
				overlay_host.add_child(xr)
				await _wait(2.4)
				problems += _audit_text(code, "xp_chest_reveal")
				await _shot(dir, "lang_%s_xp_reveal" % code)
				xr.queue_free()
				# AR panels (simulated ARCore): the "can't start" panel and the place-the-table panel
				Game.set_s("ar_mode", "auto")
				stage.arcore.simulate = true
				stage.arcore.sim_path = func(_t: float) -> Transform3D:
					return Transform3D(Basis.looking_at(Vector3(0, -0.6, -1.0), Vector3.UP), Vector3(0, 1.4, 0))
				stage.arcore.sim_availability = "not_installed"
				start_match({"mode": "practice"})
				await _wait(1.0)
				problems += _audit_text(code, "ar_blocked")
				await _shot(dir, "lang_%s_ar_blocked" % code)
				stage.arcore.sim_availability = "installed"
				stage.arcore.sim_floor = 0.0
				start_match({"mode": "practice"})
				await _wait(1.5)
				problems += _audit_text(code, "ar_place")
				await _shot(dir, "lang_%s_ar_place" % code)
				var pb2: Button = hud.get("_ar_place")
				var pc2 := pb2.get_global_rect().get_center()
				await _touch(0, pc2, true)
				await _touch(0, pc2, false)
				await _wait(0.6)
				hud.open_table_adjust()
				await _wait(0.5)
				problems += _audit_text(code, "ar_adjust")
				await _shot(dir, "lang_%s_ar_adjust" % code)
				hud.close_table_adjust()
				# the pause menu in AR with the scene background on: its card is at its tallest
				var keep_bg: bool = Game.get_s("ar_background")
				Game.set_s("ar_background", true)
				pause()
				await _wait(0.5)
				problems += _audit_text(code, "pause_ar")
				problems += _pause_fits(code, "pause_ar")
				await _shot(dir, "lang_%s_pause_ar" % code)
				resume()
				Game.set_s("ar_background", keep_bg)
				stage.arcore.simulate = false
				Game.set_s("ar_mode", "studio")
				_end_match()
			# changing the language inside a match updates the HUD at once
			Loc.set_language("en")
			Game.set_s("control_scheme", "pro_dial")
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 0})
			await _wait(3.0)
			var before: String = (hud.get("_info_title") as Label).text
			Loc.set_language("de")
			await _wait(0.3)
			var after: String = (hud.get("_info_title") as Label).text
			var live_ok: bool = before == "8-BALL · VS CPU (EASY)" and after == "8-BALL · GEGEN KI (LEICHT)" and game.player_names[1] == "CPU · Leicht"
			print("  %s  language switch inside a match (%s -> %s, %s)" % ["ok  " if live_ok else "FAIL", before, after, game.player_names[1]])
			await _shot(dir, "lang_live_switch_de")
			var det_ok: bool = Loc.detect("pt_BR") == "pt" and Loc.detect("zh_Hans_CN") == "zh" and Loc.detect("en_US") == "en" and Loc.detect("sv_SE") == "sv" and Loc.detect("fi_FI") == "en" and Loc.detect("ar-EG") == "ar" and Loc.detect("ja") == "ja" and Loc.detect("hi_IN") == "hi" and Loc.detect("ko_KR") == "ko" and Loc.detect("ru_RU") == "ru" and Loc.detect("de_AT") == "de" and Loc.detect("fr_CA") == "fr" and Loc.detect("es_MX") == "es" and Loc.detect("it_IT") == "it" and Loc.detect("zh_TW") == "zh_TW" and Loc.detect("zh_Hant_HK") == "zh_TW" and Loc.detect("zh_Hans_SG") == "zh" and Loc.detect("in_ID") == "id" and Loc.detect("iw_IL") == "he" and Loc.detect("uk_UA") == "uk" and Loc.detect("th_TH") == "th" and Loc.detect("bn_BD") == "bn" and Loc.detect("ur_PK") == "ur" and Loc.detect("vi_VN") == "vi" and Loc.detect("ta_IN") == "ta" and Loc.detect("nb_NO") == "en"
			print("  %s  phone language -> game language" % ("ok  " if det_ok else "FAIL"))
			Loc.set_language("auto")
			print("LANG %s (%d text problems)" % ["PASS" if problems == 0 and live_ok and det_ok else "FAIL", problems])
			_end_match()
			Game.set_s("control_scheme", "slingshot")
			Game.set_s("ar_mode", "auto")
		"scenes":
			# every Studio scene from three places: the aim view, a low look across the table, the overview
			Game.set_s("ar_mode", "studio")
			var keep_scene: String = Game.get_s("scene")
			var only_scene := ""
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--scene="):
					only_scene = arg.substr(8)
			for e in Catalog.SCENES:
				if (only_scene != "" and not (str(e["id"]) in only_scene.split(","))) or "--flick" in OS.get_cmdline_user_args():
					continue
				Game.set_s("scene", e["id"])
				start_match({"mode": "practice"})
				await _wait(0.8)
				hud.visible = false
				stage.set_view(Stage.View.OVERVIEW)
				stage.set("_idle_spin", false)
				await _wait(1.2)
				await _shot(dir, "scene_%s_over" % e["id"])
				# how heavy the scene is to draw, next to the plain Lounge (the software renderer makes this a fair ratio)
				var f0 := Engine.get_frames_drawn()
				var t0 := Time.get_ticks_usec()
				await _wait(1.5)
				print("SCENE COST %s: %.1f ms a frame" % [e["id"], (Time.get_ticks_usec() - t0) / 1000.0 / maxf(Engine.get_frames_drawn() - f0, 1)])
				for yaw_i in 3:
					if "--quick" in OS.get_cmdline_user_args() and yaw_i != 1:
						continue
					stage.set("_manual", true)
					stage.set("_want_pitch", deg_to_rad(9.0))
					stage.set("_want_dist", 2.9)
					stage.set("_want_yaw", [0.0, 2.2, 4.3][yaw_i])
					await _wait(1.3)
					await _shot(dir, "scene_%s_low%d" % [e["id"], yaw_i])
				stage.reset_manual()
				stage.set_view(Stage.View.AIM)
				await _wait(1.3)
				hud.visible = true
				await _shot(dir, "scene_%s_aim" % e["id"])
			# flicking through every scene twice, quickly: nothing left behind, nothing breaks
			if only_scene == "":
				start_match({"mode": "practice"})
				await _wait(0.5)
				for rep in 2:
					for e in Catalog.SCENES:
						Game.set_s("scene", e["id"])
						await _wait(0.12)
				await _wait(0.5)
				var fx_n: int = (stage.get("_fx") as Node).get_child_count()
				var last: Dictionary = Catalog.SCENES[-1]
				var flick_ok: bool = fx_n == (1 if str(last.get("fx", "")) != "" else 0) and (stage.get("_dome") as Node3D).visible == (int(last.get("sky", 0)) != 0)
				Game.set_s("scene", "desert")
				await _wait(0.3)
				flick_ok = flick_ok and (stage.get("_fx") as Node).get_child_count() == 0 and not (stage.get("_dome") as Node3D).visible
				print("  %s  switching scenes back and forth leaves one set of particles and the right backdrop" % ("ok  " if flick_ok else "FAIL"))
				print("SCENES %s" % ("PASS" if flick_ok else "FAIL"))
			Game.set_s("scene", keep_scene)
			Game.set_s("ar_mode", "auto")
			_end_match()
		"wheelzone":
			# Pro Dial: the fine-aim wheel also answers one wheel-height above and below itself (run at 1920x1080)
			Game.set_s("ar_mode", "studio")
			Game.set_s("control_scheme", "pro_dial")
			start_match({"mode": "practice"})
			await _wait(1.5)
			var wz_bad: Array = []
			var wz_ref: Array = []
			var wheel: Control = game.control.get("_wheel")
			var wr := wheel.get_global_rect()
			var wz := func(label: String, y: float, expect_wheel: bool) -> void:
				var y0: float = game.control.yaw
				var px := wr.get_center().x - 120.0
				await _touch(0, Vector2(px, y), true)
				for k in 8:
					px += 30.0
					await _drag(0, Vector2(px, y))
				await _touch(0, Vector2(px, y), false)
				await _wait(0.2)
				var dy: float = absf(angle_difference(y0, game.control.yaw))
				# the same drag on the wheel always turns the aim by the same amount; a touch that reaches the table does something else
				if wz_ref.is_empty():
					wz_ref.append(dy)
				var by_wheel: bool = dy > 0.0005 and absf(dy - float(wz_ref[0])) < 0.0005
				var good: bool = by_wheel == expect_wheel
				if not good:
					wz_bad.append(label)
				print("  %s  %s  (aim moved %.3f deg)" % ["ok  " if good else "FAIL", label, rad_to_deg(dy)])
			await wz.call("drag on the wheel itself -> fine aim", wr.get_center().y, true)
			await wz.call("drag 80% of a wheel-height above it -> still fine aim", wr.position.y - wr.size.y * 0.8, true)
			await wz.call("drag 80% of a wheel-height below it -> still fine aim", minf(wr.end.y + wr.size.y * 0.8, get_viewport().get_visible_rect().size.y - 4.0), true)
			await wz.call("drag two wheel-heights above it -> not the wheel", wr.position.y - wr.size.y * 2.0, false)
			# no tap-to-aim in Pro Dial for now (Randy, 11 Nov 2026): a tap or a drag on the table leaves the aim alone
			var y_tap: float = game.control.yaw
			var mid_table := stage.table_to_screen(Vector2(0.4, 0.2))
			await _touch(0, mid_table, true)
			await _drag(0, mid_table + Vector2(60, 30))
			await _touch(0, mid_table + Vector2(60, 30), false)
			await _wait(0.2)
			var tap_ok: bool = is_equal_approx(y_tap, game.control.yaw)
			if not tap_ok:
				wz_bad.append("tap")
			print("  %s  a tap and a drag on the table do not swing the aim (Pro Dial has no tap-to-aim)" % ("ok  " if tap_ok else "FAIL"))
			await _shot(dir, "wheelzone")
			print("WHEELZONE %s" % ("PASS" if wz_bad.is_empty() else "FAIL"))
			_end_match()
			Game.set_s("control_scheme", "slingshot")
			Game.set_s("ar_mode", "auto")
		"ar_scene":
			# "Scene background in AR": camera picture until the table is placed, then a scene round the AR table
			var as_bad: Array = []
			var chk := func(label: String, good: bool, detail := "") -> void:
				if not good:
					as_bad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			Game.set_s("ar_mode", "auto")
			Game.set_s("ar_background", true)
			stage.arcore.simulate = true
			stage.arcore.sim_floor = 0.0
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				return Transform3D(Basis.looking_at(Vector3(0, -0.45, -1.0), Vector3.UP), Vector3(0.3, 1.5, 1.2))
			Game.set_s("surface", "floor")
			if "--desk" in OS.get_cmdline_user_args():
				# a mini table on a desk 0.75 m high, seen from a chair
				Game.set_s("surface", "desk")
				stage.arcore.sim_floor = 0.75
				stage.arcore.sim_path = func(_t: float) -> Transform3D:
					var eye := Vector3(0.15, 1.25, 0.75)
					return Transform3D(Basis.looking_at(Vector3(0, 0.8, -0.2) - eye, Vector3.UP), eye)
			var room: Node3D = stage.get("_room")
			var dome: Node3D = stage.get("_dome")
			var seen_ids := {}
			for round_i in 3:
				start_match({"mode": "practice"})
				await _wait(1.6)
				if round_i == 0:
					chk.call("before the table is placed you see the camera picture", not room.visible and stage.env.background_mode == Environment.BG_CANVAS)
					await _shot(dir, "ar_scene_before")
				stage.place_table()
				await _wait(1.2)
				var sc_now: Dictionary = stage.get("_scene")
				seen_ids[sc_now.get("id", "?")] = true
				if round_i == 0:
					chk.call("table placed -> a scene round the table", room.visible and dome.visible and stage.env.background_mode == Environment.BG_SKY and int(sc_now.get("sky", 0)) != 0, str(sc_now.get("name", "")))
					await _wait(0.6)
					chk.call("... and the camera picture is really out of the way (it keeps arriving every frame)", not (stage.camera_bg.get("_rect") as Control).visible)
					var tr: Transform3D = stage.table_root.global_transform
					chk.call("the scene's floor is turned and sized with the table", room.global_transform.basis.get_scale().is_equal_approx(tr.basis.get_scale()) and absf(room.global_position.x - tr.origin.x) < 0.001 and absf(room.global_position.z - tr.origin.z) < 0.001 and room.global_position.y <= tr.origin.y + 0.001)
					chk.call("no shadow blob under the table on a scene floor", not (stage.get("_blob") as Node3D).visible and not (stage.get("_shadow_catcher") as Node3D).visible)
				hud.visible = false
				await _shot(dir, "ar_scene_%d" % round_i)
				hud.visible = true
			chk.call("three matches -> three different scenes", seen_ids.size() == 3, str(seen_ids.keys()))
			stage.unplace_table()
			await _wait(0.5)
			chk.call("moving the table again -> the camera picture is back", not room.visible and stage.env.background_mode == Environment.BG_CANVAS)
			stage.place_table()
			await _wait(0.5)
			Game.set_s("ar_background", false)
			await _wait(0.5)
			chk.call("switched off in Settings during a match -> camera picture", not room.visible and stage.env.background_mode == Environment.BG_CANVAS)
			Game.set_s("ar_background", true)
			await _wait(0.5)
			chk.call("switched on again -> the scene", room.visible)
			_end_match()
			stage.arcore.simulate = false
			Game.set_s("ar_mode", "studio")
			go("menu")
			stage.set_mode(Stage.Mode.STUDIO)
			await _wait(0.6)
			var back: Dictionary = stage.get("_scene")
			chk.call("back in the Studio view your own scene is shown", back.get("id", "") == Game.get_s("scene") and room.visible and room.transform.is_equal_approx(Transform3D.IDENTITY), str(back.get("id", "")))
			print("AR_SCENE %s" % ("PASS" if as_bad.is_empty() else "FAIL"))
			Game.set_s("ar_background", false)
			Game.set_s("ar_mode", "auto")
			Game.set_s("surface", "desk")
		"breakpos":
			# the break: the cue ball can be moved, but only behind the head string; the break is struck harder
			Game.set_s("ar_mode", "studio")
			Game.set_s("control_scheme", "pro_dial")
			var bp_bad: Array = []
			var bp := func(label: String, good: bool, detail := "") -> void:
				if not good:
					bp_bad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			start_match({"mode": "versus", "vs_ai": false})
			await _wait(3.2)
			var head_x: float = Rack.head_spot(game.sim).x
			# 22 Nov (Randy: "make sure their starting ball placement is a legal starting placement"; Play in place:
			# "please have a yellow circle around the actual cue ball pulsating and a button saying Place Cue Ball ...
			# from the top view... when they place it, it automatically switches to the target aimer view")
			bp.call("the cue ball starts behind the head string, not on it", game.cue_ball_pos().x < head_x - game.sim.R and game.cue_ball_pos().distance_to(Rack.break_spot(game.sim)) < 0.0001, str(game.cue_ball_pos()))
			var hp: Button = hud.get("_hand_place")
			bp.call("Play in place: the break starts by placing the cue ball, from the top view", game.state == PoolGame.State.BALL_IN_HAND and stage.view == Stage.View.TOP)
			bp.call("... a 'Place cue ball' button", hp.visible and hp.text == "Place cue ball")
			bp.call("... and a ring round the cue ball", (game.get("_hand_ring") as Node3D).visible)
			bp.call("... no blinking while it is placed", not hud.hand_blinking())
			await _shot(dir, "break_aim")
			if game.state != PoolGame.State.BALL_IN_HAND:
				game.start_ball_in_hand()
			await _wait(0.5)
			bp.call("the cue ball can be moved", game.state == PoolGame.State.BALL_IN_HAND)
			game.move_cue_ball(Vector2(0.5, 0.2))
			bp.call("dragged past the line -> stops just behind it", game.cue_ball_pos().x < head_x and absf(game.cue_ball_pos().x - head_x) < 0.002 and absf(game.cue_ball_pos().y - 0.2) < 0.001, str(game.cue_ball_pos()))
			bp.call("... placing: no blinking", not hud.hand_blinking())
			game.move_cue_ball(Vector2(-5.0, 5.0))
			bp.call("dragged off the table -> stays on the cloth", game.sim.table.in_bounds(game.cue_ball_pos(), -0.0001), str(game.cue_ball_pos()))
			game.move_cue_ball(Vector2(head_x - 0.25, -0.22))
			bp.call("anywhere behind the line is allowed", game.cue_ball_pos().distance_to(Vector2(head_x - 0.25, -0.22)) < 0.001)
			await _wait(0.4)
			await _shot(dir, "break_place")
			game.confirm_cue_placement()
			await _wait(0.3)
			bp.call("Place cue ball -> aiming, the ball stays put", game.state == PoolGame.State.AIM and game.cue_ball_pos().distance_to(Vector2(head_x - 0.25, -0.22)) < 0.001)
			bp.call("... in the aim view (the target)", stage.view == Stage.View.AIM)
			bp.call("... and the hand button does not blink (placed already)", not hud.hand_blinking())
			game.fire(0.0, 1.0, Vector2.ZERO, 0.0)
			var v1: float = game.sim.vel[game.cue_index()].length()
			bp.call("the break at full power leaves at twice the usual top speed", v1 > 1.9 * game.sim.max_speed and v1 < 2.001 * game.sim.max_speed, "%.1f m/s (a little is lost when the cue has to be raised over the rail)" % v1)
			while game.state == PoolGame.State.ROLLING:
				game.fast_forward()
				await _wait(0.3)
			await _wait(0.5)
			bp.call("after the break it is no longer a break", not game.break_pending() and not game.sim.break_shot)
			if game.state == PoolGame.State.BALL_IN_HAND:
				game.move_cue_ball(Vector2(0.4, 0.1))
				bp.call("ball in hand after the break: anywhere on the table", game.cue_ball_pos().x > 0.2, str(game.cue_ball_pos()))
				game.confirm_cue_placement()
			if game.state == PoolGame.State.AIM:
				game.fire(0.3, 1.0, Vector2.ZERO, 0.0)
				var v2: float = game.sim.vel[game.cue_index()].length()
				bp.call("every later shot keeps the usual top speed", absf(v2 - game.sim.max_speed) < 0.05, "%.1f m/s" % v2)
			# practice: the first shot is a break too (same speed), the cue ball may go anywhere
			start_match({"mode": "practice"})
			await _wait(1.5)
			bp.call("practice in Play in place: the first break starts by placing too", game.state == PoolGame.State.BALL_IN_HAND)
			if game.state != PoolGame.State.BALL_IN_HAND:
				game.start_ball_in_hand()
			game.move_cue_ball(Vector2(0.0, 0.3))
			bp.call("practice: the cue ball may be placed anywhere", game.cue_ball_pos().distance_to(Vector2(0.0, 0.3)) < 0.001)
			game.confirm_cue_placement()
			game.fire(0.0, 1.0, Vector2.ZERO, 0.0)
			var v3: float = game.sim.vel[game.cue_index()].length()
			bp.call("practice: the first shot on a full rack is a break", v3 > 1.9 * game.sim.max_speed, "%.1f m/s" % v3)
			while game.state == PoolGame.State.ROLLING:
				game.fast_forward()
				await _wait(0.3)
			game.undo()
			await _wait(0.3)
			bp.call("practice: undoing the break makes the next shot the break again", game.break_pending() and game.sim.break_shot)
			print("BREAKPOS %s" % ("PASS" if bp_bad.is_empty() else "FAIL"))
			_end_match()
			Game.set_s("control_scheme", "slingshot")
			Game.set_s("ar_mode", "auto")
		"packages":
			# v1.1.7: the five packages and the XP chest as the game draws them, shut and opened (pictures for Randy)
			_stack.clear()
			go("menu")
			await _wait(0.5)
			var pk_bg := ColorRect.new()
			pk_bg.color = Color(0.043, 0.07, 0.125)
			pk_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
			ui_root.add_child(pk_bg)
			var pk_ok := true
			for pk_i in 6:
				var pv: PackageView = PackageView.xp_chest(640.0) if pk_i == 5 else PackageView.new(pk_i + 1, 640.0)
				pv.position = (get_viewport().get_visible_rect().size - Vector2(640, 640)) * 0.5
				ui_root.add_child(pv)
				await _wait(1.2)
				var nm := "xp" if pk_i == 5 else str(pk_i + 1)
				if PackageView.flat_mode == 1:
					pk_ok = pk_ok and pv.get("_flat") != null and (pv.get("_flat") as TextureRect).texture != null    # (baked picture)
				else:
					pk_ok = pk_ok and pv.get("_lid") != null and (pv.get("_lid") as Node3D).get_child_count() > 0
				await _shot(dir, "pk_%s_shut" % nm)
				pv.open()
				await pv.opened
				await _wait(0.9)
				await _shot(dir, "pk_%s_open" % nm)
				pv.queue_free()
				await _wait(0.2)
			pk_bg.queue_free()
			print("PACKAGES %s" % ("PASS" if pk_ok else "FAIL (a model has no lid, or no baked picture)"))
		"perf":
			await _perf_tour(dir)
		"store":
			await _store_shots(dir)
		"combos":
			await _store_combos(dir)
		"placeturn":
			# Randy, 18 Nov: "the player should be able to rotate and scale the table size before placing it" (simulated
			# ARCore): the turn arrows, the size slider and two-finger twist / pinch change the table being placed, and
			# Place keeps exactly that turn and size
			var pt := []
			var ptchk := func(t: String, ok: bool):
				pt.append(ok)
				print("  %s %s" % ["ok  " if ok else "FAIL", t])
			stage.arcore.simulate = true
			stage.arcore.sim_floor = 0.0
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				var eye := Vector3(0.0, 1.5, 0.4)
				return Transform3D(Basis.looking_at(Vector3(0, 0, -2.4) - eye, Vector3.UP), eye)
			Game.set_s("ar_mode", "auto")
			Game.set_world_size(1.0)
			stage.preview_turn = 0.0
			start_match({"mode": "practice"})
			await _wait(1.5)
			await _shot(dir, "placeturn_start")
			var panel: ArPlacePanel = hud.get("_ar_panel")
			ptchk.call("the turn arrows and the size slider are on the placing panel", panel.adjust.visible and panel.turn_r.is_visible_in_tree() and panel.size_slider.is_visible_in_tree())
			var yaw0: float = stage.get("_ar_yaw")
			for k in 2:
				var tc := panel.turn_r.get_global_rect().get_center()
				await _touch(0, tc, true)
				await _touch(0, tc, false)
				await _wait(0.15)
			var yaw1: float = stage.get("_ar_yaw")
			ptchk.call("two taps on turn right: the table turned 30° (%.1f°)" % rad_to_deg(angle_difference(yaw0, yaw1)), absf(angle_difference(yaw0, yaw1) + deg_to_rad(30.0)) < 0.01)
			panel.size_slider.value = 0.5
			await _wait(0.2)
			ptchk.call("the size slider sizes it (world size %.2f, table scale %.2f, Mini chip on)" % [Game.world_size(), stage.table_scale()], absf(Game.world_size() - 0.5) < 0.01 and absf(stage.table_scale() - 0.5) < 0.01 and Game.get_s("surface") == "desk")
			await _shot(dir, "placeturn_turned_half")
			# two fingers: pinch apart (1.6×) and twist 20°
			var c0 := Vector2(960, 300)        # (over the room, above the placing panel)
			var a0 := c0 + Vector2(-150, 0)
			var b0 := c0 + Vector2(150, 0)
			await _touch(0, a0, true)
			await _touch(1, b0, true)
			var turn_before := stage.preview_turn
			for f in 6:
				var k := float(f + 1) / 6.0
				var ang := deg_to_rad(20.0) * k
				var r := 150.0 * lerpf(1.0, 1.6, k)
				await _drag(0, c0 - Vector2(cos(ang), sin(ang)) * r)
				await _drag(1, c0 + Vector2(cos(ang), sin(ang)) * r)
			await _touch(0, c0 - Vector2(cos(deg_to_rad(20.0)), sin(deg_to_rad(20.0))) * 240.0, false)
			await _touch(1, c0 + Vector2(cos(deg_to_rad(20.0)), sin(deg_to_rad(20.0))) * 240.0, false)
			await _wait(0.2)
			ptchk.call("pinch apart 1.6×: bigger (world size %.2f)" % Game.world_size(), absf(Game.world_size() - 0.8) < 0.03)
			ptchk.call("twist 20°: turned 20° more (%.1f°)" % rad_to_deg(angle_difference(turn_before, stage.preview_turn)), absf(absf(angle_difference(turn_before, stage.preview_turn)) - deg_to_rad(20.0)) < deg_to_rad(1.0))
			await _shot(dir, "placeturn_pinched")
			var yaw_b: float = stage.get("_ar_yaw")
			var sc_b := stage.table_scale()
			var pb2: Button = hud.get("_ar_place")
			var pc2 := pb2.get_global_rect().get_center()
			await _touch(0, pc2, true)
			await _touch(0, pc2, false)
			await _wait(0.5)
			ptchk.call("Place keeps that turn and size", stage.placed and absf(angle_difference(yaw_b, stage.get("_ar_yaw"))) < 0.001 and absf(stage.table_scale() - sc_b) < 0.001)
			await _shot(dir, "placeturn_placed")
			stage.arcore.simulate = false
			stage.preview_turn = 0.0
			Game.set_world_size(0.28)
			print("PLACETURN %s" % ("PASS" if not pt.has(false) else "FAIL"))
		"startaim":
			# Randy, 18 Nov: "in all other game modes, the pool stick should just be aiming the cue ball at the closest
			# ball, not lined up with a hole": every turn of a player here starts aimed straight at the closest ball they
			# may hit (any ball in practice and on the break; their own group, or the 8 when it's next, otherwise)
			var sa_ok := true
			var sa_n := 0
			for cfg in [{"mode": "practice"}, {"mode": "versus", "vs_ai": false}, {"mode": "versus", "vs_ai": true, "ai_level": 1}]:
				start_match(cfg)
				await _wait(1.2)
				var rng := RandomNumberGenerator.new()
				rng.seed = 5150
				var turns := 0
				var tries := 0
				while turns < 6 and tries < 400 and game != null:
					tries += 1
					await _wait(0.1)
					if game.state == PoolGame.State.BALL_IN_HAND and game.is_human_turn():
						game.confirm_cue_placement()
						await _wait(0.1)
					if game.state != PoolGame.State.AIM or not game.is_human_turn():
						if game.sim.is_moving():
							game.fast_forward()
						continue
					var c := game.cue_ball_pos()
					var legal: Array = game.rules.legal_targets(game.sim, game.current)
					var best := -1
					var bd := INF
					for i in game.sim.n:
						if game.sim.st[i] == PoolSim.ST_POCKETED or game.sim.num[i] == 0:
							continue
						if cfg["mode"] == "versus" and not game.rules.is_break and not (game.sim.num[i] in legal):
							continue
						var d := game.sim.pos[i].distance_to(c)
						if d < bd:
							bd = d
							best = i
					var want := (game.sim.pos[best] - c).angle() if best >= 0 else 0.0
					var off := absf(angle_difference(game.control.yaw, want))
					sa_n += 1
					if off > 0.002:
						sa_ok = false
						print("  START AIM OFF [%s turn %d]: %.2f° from the closest ball" % [str(cfg), turns, rad_to_deg(off)])
					turns += 1
					game.fire(game.control.yaw + rng.randf_range(-0.6, 0.6), rng.randf_range(0.35, 0.8), Vector2.ZERO, 0.0)
					await _wait(0.4)
					game.fast_forward()
				_end_match()
				await _wait(0.4)
			print("STARTAIM %s (%d turns checked)" % ["PASS" if sa_ok and sa_n >= 12 else "FAIL", sa_n])
		"pkcorner":
			# the menu's packages tile, labelled like the XP chest beside it (Randy, 21 Nov: "please label what the gift
			# box is on the right side at the menu similarly to the xp chests display"): no packages, one unlocking, two
			# ready; the words are in the tile, inside its edges, in English and in a long language
			var pcbad: Array = []
			var pcchk := func(t: String, ok: bool, detail := "") -> void:
				if not ok:
					pcbad.append(t)
				print("  %s  %s  %s" % ["ok  " if ok else "FAIL", t, detail])
			var pc_keep: Dictionary = Game.progress.duplicate(true)
			var pc_lang: String = Game.get_s("language")
			Game.set_s("ar_mode", "studio")
			# every language: the words fit on one line (made smaller if need be, never below 22 px) and "No packages to
			# open" takes at most two lines; pictures of English and Indonesian
			var fits := func(lb: Label) -> bool:
				if lb == null:
					return false
				var fpx := lb.get_theme_font_size("font_size")
				var fw := lb.get_theme_font("font").get_string_size(lb.text, HORIZONTAL_ALIGNMENT_LEFT, -1, fpx).x
				return fw <= lb.size.x + 1.0 and fpx >= 22
			for pc_l in Loc.codes():
				Loc.set_language(pc_l)
				for pc_case in (["none", "wait", "ready"] if pc_l in ["en", "id"] else ["none", "ready"]):
					Game.progress["packages"] = [] if pc_case == "none" else ([45] if pc_case == "wait" else [26, 27])
					Game.progress["pk_time"] = {"45": Game.now() - 60} if pc_case == "wait" else {}
					Game.progress_changed.emit()
					_stack.clear()
					go("menu")
					await _wait(1.4 if pc_l in ["en", "id"] else 0.7)
					var pkb: Control = _screen.find_child("PackagesButton", true, false)
					var pkt: Label = _screen.find_child("PackagesTitle", true, false)
					var pks: Label = _screen.find_child("PackagesStatus", true, false)
					if pks == null:
						pks = _screen.find_child("PackageWait", true, false)
					var chest: Control = _screen.find_child("XpChest", true, false)
					if pc_case == "none":
						# 30 Nov 2026 (Randy: "only make the gift icon visible when a gift is available"): no tile at all
						pcchk.call("%s, none: no packages -> no packages tile, the XP chest still there" % pc_l, pkb == null and chest != null)
						if pc_l in ["en", "id"]:
							await _shot(dir, "pkcorner_%s_%s" % [pc_l, pc_case])
						continue
					var want := L.t("Ready!") if pc_case == "ready" else ""
					pcchk.call("%s, %s: the tile says %s and %s" % [pc_l, pc_case, L.t("Packages"), want if want != "" else "the time left"],
						pkb != null and pkt != null and pks != null and pkt.text == L.t("Packages") and (pks.text == want if want != "" else pks.text.contains(":")),
						pks.text if pks else "")
					var inside := true
					if pkb and pkt and pks:
						var r := pkb.get_global_rect().grow(-2)
						for lb in [pkt, pks]:
							inside = inside and r.encloses((lb as Control).get_global_rect())
					pcchk.call("%s, %s: the words stay inside the tile" % [pc_l, pc_case], inside,
						"%s / %s" % [pkt.get_global_rect() if pkt else "", pks.get_global_rect() if pks else ""])
					pcchk.call("%s, %s: the tile is as tall as the XP chest's and does not run into it" % [pc_l, pc_case],
						chest != null and pkb != null and absf(pkb.size.y - chest.size.y) < 1.0 and not pkb.get_global_rect().intersects(chest.get_global_rect()))
					if pc_case != "none":
						var cnt: Label = _screen.find_child("PackagesCount", true, false)
						pcchk.call("%s, %s: the count shows" % [pc_l, pc_case], cnt != null and cnt.text == "×%d" % (Game.progress["packages"] as Array).size())
					var ctl: Label = _screen.find_child("ChestTitle", true, false)
					var one_line := [pkt, ctl] + ([pks] if pc_case != "none" else [])
					var all_fit := true
					for lb in one_line:
						all_fit = all_fit and fits.call(lb)
					pcchk.call("%s, %s: Packages, XP chest%s fit in full" % [pc_l, pc_case, "" if pc_case == "none" else " and the status"], all_fit,
						"%s %d px / %s %d px" % [pkt.text, pkt.get_theme_font_size("font_size"), ctl.text if ctl else "?", ctl.get_theme_font_size("font_size") if ctl else 0])
					if pc_case == "none":
						pcchk.call("%s: \"%s\" takes at most two lines" % [pc_l, pks.text], pks.get_line_count() <= 2, "%d lines" % pks.get_line_count())
					if pc_l in ["en", "id"]:
						await _shot(dir, "pkcorner_%s_%s" % [pc_l, pc_case])
			Loc.set_language(pc_lang)
			Game.progress = pc_keep
			Game.progress_changed.emit()
			print("PKCORNER %s %s" % ["PASS" if pcbad.is_empty() else "FAIL", str(pcbad)])
		"adsample":
			# the sample adverts (Randy, 21 Nov: "create an apk version which lets me preview how the ads will look (with a
			# fake ad showing in place of what the actual ads will look like"): the interstitial between matches (close
			# after a 5-second countdown), the rewarded video (reward after 15 s; closing early asks first and gives no
			# reward), the Developer tools buttons, and the plain stand-in when samples are off
			var asbad: Array = []
			var aschk := func(t: String, ok: bool, detail := "") -> void:
				if not ok:
					asbad.append(t)
				print("  %s  %s  %s" % ["ok  " if ok else "FAIL", t, detail])
			var as_keep: Dictionary = Game.settings.duplicate()
			Game.settings["ad_sample"] = true
			Game.settings["ad_standins"] = true
			_end_match()
			_stack.clear()
			go("menu")
			await _wait(0.8)
			var ares := {"done": 0, "skipped": 0}
			var find_ad := func() -> AdSample:
				for n in Ads.find_children("*", "", true, false):
					if n is AdSample and not n.is_queued_for_deletion():
						return n
				return null
			# ---- between matches: the interstitial
			Ads.show("after_match", func(): ares["done"] += 1)
			await _wait(1.2)
			var ad: AdSample = find_ad.call()
			var acl: Button = ad.find_child("AdClose", true, false) if ad else null
			var acn: Label = ad.find_child("AdCount", true, false) if ad else null
			aschk.call("between matches: the sample interstitial is up, its close button counts down (%s)" % (acn.text if acn else "?"),
				ad != null and not ad.rewarded and acl != null and acl.disabled and acn.visible and acn.text == "4"
				and ad.find_child("AdBadge", true, false) != null and ad.find_child("AdInstall", true, false) != null)
			await _shot(dir, "ads_inter_countdown")
			acl.pressed.emit()
			await _wait(0.2)
			aschk.call("... a tap on it before the countdown ends does nothing", find_ad.call() == ad and ares["done"] == 0)
			(ad.find_child("AdInstall", true, false) as Button).pressed.emit()
			await _wait(0.2)
			aschk.call("... Install says what a real advert would do", (ad.find_child("AdNote", true, false) as Label).text.begins_with("A real advert would open"))
			await _wait(4.0)
			aschk.call("... after 5 seconds the close button is an X", not acl.disabled and not acn.visible and (acl.get_node("AdCloseX") as CanvasItem).visible)
			await _shot(dir, "ads_inter_close")
			acl.pressed.emit()
			await _wait(0.3)
			aschk.call("... closing it carries on (once)", find_ad.call() == null and ares["done"] == 1)
			# ---- the XP chest's rewarded video, watched to the end
			Ads.show("xp_chest", func(): ares["done"] += 1, func(): ares["skipped"] += 1)
			await _wait(1.2)
			ad = find_ad.call()
			acl = ad.find_child("AdClose", true, false) if ad else null
			var pill: Label = (ad.get("_pill") as Label) if ad else null
			aschk.call("XP chest: the rewarded sample plays, \"%s\", no close button yet" % (pill.text if pill else "?"),
				ad != null and ad.rewarded and pill != null and pill.text == "Reward in 14 s" and not acl.visible)
			await _shot(dir, "ads_rewarded_start")
			await _wait(2.4)
			aschk.call("... after 3 seconds the close button shows", acl.visible)
			acl.pressed.emit()
			await _wait(0.3)
			var dlg: Control = ad.find_child("AdCloseDialog", true, false)
			var t_ask: float = ad.t
			aschk.call("... closing before the reward asks first: Close video? You will lose your reward.", dlg != null and ares["done"] == 1 and ares["skipped"] == 0)
			await _shot(dir, "ads_rewarded_ask")
			await _wait(1.0)
			aschk.call("... the video waits while it asks", absf(ad.t - t_ask) < 0.01)
			(dlg.find_child("AdResumeVideo", true, false) as Button).pressed.emit()
			await _wait(0.3)
			aschk.call("... Resume video: it plays on", ad.find_child("AdCloseDialog", true, false) == null or (ad.find_child("AdCloseDialog", true, false) as Node).is_queued_for_deletion())
			for k in 140:
				if ad.granted:
					break
				await _wait(0.1)
			await _wait(0.3)
			aschk.call("... after 15 seconds of video: Reward granted", ad.granted and pill.text == "Reward granted", pill.text)
			await _shot(dir, "ads_rewarded_granted")
			acl.pressed.emit()
			await _wait(0.3)
			aschk.call("... closing it now gives the reward", find_ad.call() == null and ares["done"] == 2 and ares["skipped"] == 0)
			# ---- a package's rewarded video, closed early
			Ads.show("package", func(): ares["done"] += 1, func(): ares["skipped"] += 1)
			await _wait(3.5)
			ad = find_ad.call()
			(ad.find_child("AdClose", true, false) as Button).pressed.emit()
			await _wait(0.3)
			(ad.find_child("AdCloseVideo", true, false) as Button).pressed.emit()
			await _wait(0.3)
			aschk.call("package: Close video ends it without the reward", find_ad.call() == null and ares["done"] == 2 and ares["skipped"] == 1)
			# ---- Developer tools: a sample of each kind at once, even with samples off
			Game.settings["ad_sample"] = false
			Ads.preview("after_match")
			await _wait(0.5)
			ad = find_ad.call()
			aschk.call("Developer tools → Sample advert: between matches shows one with samples off", ad != null and not ad.rewarded)
			if ad:
				ad.queue_free()
			Ads.preview("xp_chest")
			await _wait(0.5)
			ad = find_ad.call()
			aschk.call("Developer tools → Sample advert: XP chest (rewarded) shows one", ad != null and ad.rewarded)
			if ad:
				ad.queue_free()
			# ---- samples off: the plain stand-in, as before
			Ads.show("after_match", func(): ares["done"] += 1)
			await _wait(0.5)
			var plain := false
			var seen := []
			for n in Ads.find_children("*", "Label", true, false):
				seen.append((n as Label).text)
				if (n as Label).text == "An advert will play here." and not n.is_queued_for_deletion():
					plain = true
			aschk.call("samples off: the plain stand-in shows", plain and find_ad.call() == null, str(seen))
			for c in (Ads.get("_layer") as Node).get_children():
				c.queue_free()
			# ---- a store build: never
			Game.pretend_store = true
			aschk.call("a store build: no adverts and no samples (adverts off)", not Ads.active() and not Ads.samples())
			Game.pretend_store = false
			Game.settings = as_keep
			print("ADSAMPLE %s %s" % ["PASS" if asbad.is_empty() else "FAIL", str(asbad)])
		"loadvideo":
			# The loading screen's moving picture (Randy, 22 Nov: "could you do the loading page with the actual galaxy
			# table and emerald vortex cue"): the real Galaxy table and Emerald Vortex cue break a rack, drawn by the
			# game on a see-through background; tools/make_loading_video.py lays it over the AR-scan floor and makes
			# the looping video. Record: --write-movie <dir>/f.png --fixed-fps 30 (prints the first and last frame).
			# --lvcam=yaw(radians),dist,pitch(degrees)[,target y[,target x,target z]] frames it; --lvstill takes one
			# picture only (for framing, and the app icon's table: tools/make_app_icon.py).
			var lv := [0.0, 2.6, 28.0, 0.2, 0.0, 0.0]
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--lvcam="):
					var parts := a.substr(8).split(",")
					for pi_lv in mini(parts.size(), 6):
						lv[pi_lv] = float(parts[pi_lv])
			_store_gear("orbit", "galaxy", "cue_vortex", "balls")
			Game.set_s("ar_mode", "studio")
			_end_match()
			start_match({"mode": "practice"})
			await _wait(1.2)
			hud.visible = false
			get_viewport().transparent_bg = true
			stage.env.background_mode = Environment.BG_CLEAR_COLOR
			for nm in ["_dome", "_fx", "_floor", "_floor_far", "_shadow_catcher", "_blob"]:
				var nd = stage.get(nm)
				if nd is Node3D:
					(nd as Node3D).visible = false
			# (the overview, so that firing doesn't swap the aim view for it and the camera stays where it is put)
			stage.set_view(Stage.View.OVERVIEW)
			_store_cam(Vector3(float(lv[4]), float(lv[3]), float(lv[5])), float(lv[1]), float(lv[2]), float(lv[0]))
			await _wait(0.8)
			if "--lvstill" in OS.get_cmdline_user_args():
				await _shot(dir, "loadvideo_still")
				get_tree().quit()
				return
			print("LOADVIDEO start %d" % Engine.get_frames_drawn())
			await _wait(1.0)
			# (6 Dec 2026, Randy: "can we make the pool stick actually do a ball break?") A full stroke at 30 frames a
			# second took three frames, so the cue was never seen to hit anything. Now: a deliberate draw-back,
			# a moment's pause, then the stroke and the first moments of the break in slow motion - the cue is seen
			# driving into the cue ball and the cue ball into the rack - and back up to speed as the balls spread.
			print("LOADVIDEO back %d" % Engine.get_frames_drawn())
			for k in 24:
				game.control.power = 0.95 * ease((k + 1) / 24.0, 0.45)
				await get_tree().process_frame
			for k in 6:
				await get_tree().process_frame
			Engine.time_scale = LV_SLOW
			print("LOADVIDEO fire %d" % Engine.get_frames_drawn())
			game.fire(0.0, 0.95, Vector2.ZERO, 0.0)
			game.control.power = 0.0
			for k in LV_SLOW_FRAMES:
				await get_tree().process_frame
			for k in 18:
				var t_up := (k + 1) / 18.0
				Engine.time_scale = lerpf(LV_SLOW, 1.0, t_up * t_up * (3.0 - 2.0 * t_up))
				await get_tree().process_frame
			Engine.time_scale = 1.0
			var t_lv := 0.0
			while game.state != PoolGame.State.AIM and t_lv < 14.0:
				await _wait(0.2)
				t_lv += 0.2
			await _wait(0.8)
			print("LOADVIDEO end %d" % Engine.get_frames_drawn())
			get_tree().quit()
		"pkbake":
			# the baked pictures of the packages and the XP chest (PackageView falls back to them on a phone that can't
			# draw the 3D picture): 512 px, transparent, from the same camera, at rest
			var pk_dir := ProjectSettings.globalize_path("res://assets/icons/packages")
			DirAccess.make_dir_recursive_absolute(pk_dir)
			for pk_i in 6:
				var pv: PackageView = PackageView.xp_chest(512.0) if pk_i == 5 else PackageView.new(pk_i + 1, 512.0)
				pv.set_live(false)
				ui_root.add_child(pv)
				for k in 8:
					await RenderingServer.frame_post_draw
				var pk_img: Image = (pv.get("_vp") as SubViewport).get_texture().get_image()
				pk_img.resize(512, 512, Image.INTERPOLATE_LANCZOS)
				var pk_nm := "xp_chest" if pk_i == 5 else "pk_%d" % (pk_i + 1)
				pk_img.save_png(pk_dir.path_join(pk_nm + ".png"))
				print("PKBAKE %s (%d drawn pixels)" % [pk_nm, _opaque_count(pk_img)])
				pv.queue_free()
				await _wait(0.2)
		"breakview":
			# a head-on break seen from above, for judging how the rack spreads (record with --write-movie):
			# --bpow=0.85 power, --byaw=0 degrees off the line through the foot spot
			var bpow := 0.85
			var byaw := 0.0
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--bpow="):
					bpow = float(a.substr(7))
				elif a.begins_with("--byaw="):
					byaw = float(a.substr(7))
			Game.set_s("ar_mode", "studio")
			Game.set_s("scene", "desert")
			Game.set_s("table_style", "emerald")
			Game.set_s("ball_set", "balls")
			start_match({"mode": "practice"})
			await _wait(1.5)
			hud.visible = false
			stage.set_view(Stage.View.TOP)
			await _wait(1.5)
			var f0 := Engine.get_process_frames()
			var st0: float = game.sim.time
			game.fire(deg_to_rad(byaw), bpow, Vector2.ZERO, 0.0)
			var tb := Time.get_ticks_msec()
			while (game.sim.is_moving() or game.state != PoolGame.State.AIM) and Time.get_ticks_msec() - tb < 40000:
				await _wait(0.1)
			await _wait(0.8)
			var near := 0
			var on := 0
			for i in game.sim.n:
				if game.sim.num[i] != 0 and game.sim.st[i] != PoolSim.ST_POCKETED:
					on += 1
					if game.sim.pos[i].distance_to(Rack.foot_spot(game.sim) + Vector2(0.1, 0.0)) < 0.25:
						near += 1
			print("BREAKVIEW power %.2f: %d of %d object balls still near the rack (%d frames, %.2f s of play)" % [bpow, near, on, Engine.get_process_frames() - f0, game.sim.time - st0])
			await _shot(dir, "breakview")
			hud.visible = true
		"loading":
			# the screen shown while the table is being built at startup
			var ls := _make_loading()
			add_child(ls)
			await _wait(0.3)
			await _shot(dir, "loading")
			ls.queue_free()
		"notices":
			# whose notices show up: your own praise yes, the opponent's praise no
			Game.set_s("ar_mode", "studio")
			var got: Array = []
			var grab := func(text: String, _kind: String) -> void: got.append(text)
			var shoot := func(cfg: Dictionary, shooter: int, ball: int, open: bool) -> Array:
				start_match(cfg)
				got.clear()
				game.message.connect(grab)
				game.rules.is_break = false
				game.rules.groups = [EightBall.Group.NONE, EightBall.Group.NONE] if open else [EightBall.Group.SOLIDS, EightBall.Group.STRIPES]
				game.rules.current = shooter
				game.rules.snapshot_before_shot(game.sim)
				var bi: int = game.sim.index_of_number(ball)
				game.sim.st[bi] = PoolSim.ST_POCKETED
				game.sim.first_hit = bi
				game.sim.cushion_after_contact = true
				game.potted_this_shot.clear()
				game.potted_this_shot.append({"number": ball, "pocket": 0, "index": bi})
				game.jumped_this_shot.clear()
				game._resolve_versus()
				return got.duplicate()
			var cpu := {"mode": "versus", "vs_ai": true, "ai_level": 0}
			var two := {"mode": "versus", "vs_ai": false}
			var n_ok := true
			var rows := [
				["vs CPU: the CPU pots its ball -> no notice for you", shoot.call(cpu, 1, 12, false), []],
				["vs CPU: you pot your ball -> 'Nice! Shoot again.'", shoot.call(cpu, 0, 3, false), ["Nice! Shoot again."]],
				["vs CPU: the CPU claims solids -> you are told you're on stripes", shoot.call(cpu, 1, 3, true), [EightBall.on_group_text(EightBall.Group.STRIPES)]],
				["vs CPU: you claim solids -> you are told you're on solids", shoot.call(cpu, 0, 3, true), [EightBall.on_group_text(EightBall.Group.SOLIDS)]],
				["vs CPU: the CPU fouls (wrong ball first) -> you are told (ball in hand)", shoot.call(cpu, 1, 3, false), ["foul"]],
				["local turn based: player 2 pots -> shown (same phone)", shoot.call(two, 1, 12, false), ["Nice! Shoot again."]],
			]
			for row in rows:
				var want: Array = row[2]
				var have: Array = row[1]
				var good: bool = have == want
				if want == ["foul"]:
					good = have.size() == 1 and str(have[0]).length() > 12 and str(have[0]) != "Nice! Shoot again."
				n_ok = n_ok and good
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", row[0], str(have)])
			print("NOTICES %s" % ("PASS" if n_ok else "FAIL"))
			_end_match()
			Game.set_s("ar_mode", "auto")
		"ballsets":
			# every ball set, racked, seen from above (for the look-over sheet)
			Game.set_s("ar_mode", "studio")
			var keep: String = Game.get_s("ball_set")
			var only_set := ""
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--set="):
					only_set = arg.substr(6)
			# --test: the twenty sets designed on 12 Nov (ball shader styles 16-35), close up
			var set_list: Array = Catalog.BALLS.filter(func(e): return int(e.get("style", -1)) >= 16) if "--test" in OS.get_cmdline_user_args() else Catalog.BALLS
			for e in set_list:
				if only_set != "" and not (str(e["id"]) in only_set.split(",")):
					continue
				Game.set_s("ball_set", e["id"])
				start_match({"mode": "practice"})
				await _wait(0.6)
				hud.visible = false
				var mid := Vector3.ZERO
				var cnt := 0
				for i in game.sim.n:
					if i != game.cue_index():
						mid += game.views[i].position
						cnt += 1
				mid /= float(cnt)
				var cue_v: BallView = game.views[game.cue_index()]
				cue_v.position = mid + Vector3(-0.2, 0.0, 0.0)
				game.cue_view.visible = false
				if "--test" in OS.get_cmdline_user_args():
					# close-up: the cue ball and seven balls in two rows, each turned its own way so the look shows
					game.process_mode = Node.PROCESS_MODE_DISABLED
					var show := [0, 1, 3, 8, 9, 11, 14, 6]
					var rng := RandomNumberGenerator.new()
					rng.seed = 11
					var R: float = game.sim.R
					for i in game.sim.n:
						var num: int = game.sim.num[i]
						var slot := show.find(num)
						var v: BallView = game.views[i]
						if slot < 0:
							v.position = Vector3(0, -1.0, 0)
							continue
						var row := slot / 4
						var colm := slot % 4
						v.position = Vector3(0.62 + colm * 0.068 + row * 0.034, R, -0.05 + row * 0.07)
						v.basis = Basis.from_euler(Vector3(rng.randf_range(-0.6, 0.6), rng.randf_range(-0.9, 0.9) + 0.5, rng.randf_range(-0.4, 0.4)))
					mid = Vector3(0.62 + 0.12, 0.0, -0.015)
				# the game's own camera, moved in close (so the picture is lit exactly as in play)
				stage.set("_manual", true)
				stage.set("_want_target", stage.table_root.to_global(mid + (Vector3(0.012, 0.0, 0.0) if "--test" in OS.get_cmdline_user_args() else Vector3(-0.04, 0.0, 0.0))))
				var test_pic := "--test" in OS.get_cmdline_user_args()
				stage.set("_want_dist", 0.34 if test_pic else 0.5)
				stage.set("_want_pitch", deg_to_rad(24.0 if test_pic else 33.0))
				stage.set("_want_yaw", 0.25 if test_pic else 0.55)
				await _wait(2.4)
				await _shot(dir, "balls_" + str(e["id"]))
			stage.reset_manual()
			Game.set_s("ball_set", keep)
			Game.set_s("ar_mode", "auto")
			_end_match()
		"online":
			# a whole online match against a second "phone" (tests/online_ghost.gd) through an in-memory copy of
			# the server (tests/fake_server.gd), then the two ways a match can end early
			var srv = load("res://tests/fake_server.gd").new()
			var Ghost = load("res://tests/online_ghost.gd")
			Net.fake = srv
			_end_match()      # (a match left running by an earlier step would look like the online one starting)
			var keep_pr: Dictionary = Game.progress.duplicate(true)
			Game.progress = Game.fresh_progress()
			Game.set_s("ar_mode", "studio")
			await Net.sign_up("tester@example.com", "secret1", "Online Tester")      # v1.1.13: online play is with an account
			var on_ok := true
			var say := func(good: bool, what: String):
				print("  %s  %s" % ["ok  " if good else "FAIL", what])
				return good
			# rounds: 0 a whole match (the other phone rounds a hair differently, like an iPhone against an Android
			# phone, and one of its shots reaches the server twice); 1 the other phone - the host this time - leaves
			# at once; 2 this player leaves; 3 the other phone goes quiet (app closed)
			for round_no in 4:
				var ghost = Ghost.new()
				var g_ping := 1 if round_no == 1 else 9000      # round 1: the other phone has the faster connection
				ghost.join(srv, "Ghost", g_ping, Net.ONLINE_VERSION)
				if round_no == 0:
					ghost.wobble = 1e-6
					ghost.dup_first_shot = true
				if round_no == 1:
					ghost.quit_after = 0      # leaves at its first turn
				_stack.clear()
				go("online")
				await _wait(0.4)
				if round_no == 0:
					await _shot(dir, "online_search")
				_screen.call("_search")
				var waited := 0.0
				while game == null and waited < 30.0:
					ghost.tick("Ghost", g_ping, Net.ONLINE_VERSION)
					# (24 Nov 2026: the ready-up first; the ghost taps Ready as soon as it has the match)
					if _screen is MenuScreens.OnlineScreen and bool(_screen.get("_readying")) and not bool(_screen.get("_me_ready")):
						_screen.call("_press_ready")
					await _wait(0.1)
					waited += 0.1
				if not say.call(game != null and game.online and game.net != null, "round %d: found an opponent and the match started" % (round_no + 1)):
					on_ok = false
					break
				if ghost.match_id == 0:
					ghost.tick("Ghost", g_ping, Net.ONLINE_VERSION)     # let it pick up its match first
				if round_no == 1:
					on_ok = say.call(ghost.host and not game.net.host, "round 2: the other phone hosts this time (this phone: host %s, the other: host %s)" % [game.net.host, ghost.host]) and on_ok
				if round_no == 0:
					on_ok = say.call(game.net.host and not ghost.host, "the faster connection hosts (this phone: host %s, the other: host %s)" % [game.net.host, ghost.host]) and on_ok
					on_ok = say.call(game.net_seat == 1 - ghost.seat and game.player_names[ghost.seat] == "Ghost", "seats %d / %d, opponent's name shown: %s" % [game.net_seat, ghost.seat, str(game.player_names)]) and on_ok
					on_ok = say.call(Net.registered() and srv.players.has(str(Game.progress.get("player", ""))), "this install registered itself as a player") and on_ok
					# whose gear: each player's own cue; the table of the player who breaks (seat 0), the other's balls
					var my_table := str(Game.get_s("table_style"))
					var my_balls := str(Game.get_s("ball_set"))
					var want_table: String = my_table if game.net_seat == 0 else ghost.table
					var want_balls: String = ghost.balls if game.net_seat == 0 else my_balls
					on_ok = say.call(game.cue_skins[ghost.seat] == ghost.cue and game.cue_skins[game.net_seat] == str(Game.get_s("cue_skin")), "each player holds their own cue (the other's: %s)" % game.cue_skins[ghost.seat]) and on_ok
					on_ok = say.call(str(stage.table_view.style.get("id")) == want_table and game.ball_set == want_balls,
						"the table of the player who breaks (%s), the other player's balls (%s); this phone is seat %d" % [str(stage.table_view.style.get("id")), game.ball_set, game.net_seat]) and on_ok
					on_ok = say.call(not hud.gear_drawer_allowed() and not (hud.get("_btn_gear") as Control).visible, "no gear drawer in an online match") and on_ok
					on_ok = say.call(game.gear_note() != "" and ("%s" in game.gear_note()) == false, "whose table and balls is said: \"%s\"" % game.gear_note()) and on_ok
				hud.visible = round_no == 0
				var ai2 := AIPlayer.new(2)
				var frames := 0
				var shot_pic := false
				var my_shots := 0
				while game != null and game.state != PoolGame.State.OVER and frames < 60000:
					srv.now = Time.get_ticks_msec() / 1000.0
					if round_no == 3:
						# the other phone has gone quiet: it last asked the server for news 50 s ago
						srv.matches[game.net.match_id]["seen"][1 - game.net_seat] = srv.now - 50.0
					else:
						ghost.tick("Ghost", g_ping, Net.ONLINE_VERSION)
					frames += 1
					if game.plays_here(game.current) and game.state in [PoolGame.State.AIM, PoolGame.State.BALL_IN_HAND]:
						if round_no == 2 and my_shots >= 1:
							break      # this phone's player walks away
						var own2 := []
						var g2: int = game.rules.groups[game.current]
						for nn in range(1, 16):
							if nn != 8 and (g2 == EightBall.Group.NONE or EightBall.group_of(nn) == g2):
								own2.append(nn)
						if game.state == PoolGame.State.BALL_IN_HAND:
							game.move_cue_ball(ai2.choose_placement(game.sim.clone(), own2))
							game.confirm_cue_placement()
						var legal2: Array = game.rules.legal_targets(game.sim, game.current)
						var snap2: PoolSim = game.sim.clone()
						snap2.record_events = false
						var pick: Dictionary = ai2.choose(snap2, legal2, own2, legal2 == [8], game.rules.is_break)
						if round_no == 1:
							pick = {"yaw": 1.2, "power": 0.03, "offset": Vector2.ZERO, "elev": 0.0}     # a tap that reaches nothing: the turn passes
						if round_no == 0 and my_shots < 3:
							# like a person: turn the stick to the shot over a few frames (its aiming goes to the other phone)
							var y0: float = game.control.yaw
							for f in 10:
								game.control.yaw = lerp_angle(y0, float(pick["yaw"]), (f + 1) / 10.0)
								srv.now = Time.get_ticks_msec() / 1000.0
								ghost.tick("Ghost", g_ping, Net.ONLINE_VERSION)
								await get_tree().process_frame
							if game == null or game.state != PoolGame.State.AIM:
								continue
						game.fire(pick["yaw"], pick["power"], pick["offset"], pick["elev"])
						my_shots += 1
					elif game.state == PoolGame.State.ROLLING:
						game.time_scale = 4.0
						if round_no == 0 and not shot_pic and game.shots_total >= 3:
							shot_pic = true
							await _shot(dir, "online_play")
					await get_tree().process_frame
				match round_no:
					0:
						on_ok = say.call(game != null and game.state == PoolGame.State.OVER, "the match was played to the end (%d shots here, %d there)" % [my_shots, ghost.shots_sent]) and on_ok
						for i in 30:
							ghost.tick("Ghost", 9000, Net.ONLINE_VERSION)
							await _wait(0.05)
						on_ok = say.call(game.rules.winner >= 0 and game.rules.winner == ghost.rules.winner, "both phones name the same winner (seat %d)" % game.rules.winner) and on_ok
						on_ok = say.call(ghost.drift == 0 and ghost.shots_seen == my_shots, "the other phone replayed all %d of this phone's shots to exactly the same table" % ghost.shots_seen) and on_ok
						on_ok = say.call(game.net_drift == 0, "this phone replayed all %d of the other phone's shots to exactly the same table" % ghost.shots_sent) and on_ok
						# v1.1.14
						on_ok = say.call(game.net_path_fixes > 0 and ghost.path_fixes > 0 and game.net_drift == 0 and ghost.drift == 0,
							"the other phone rounds a hair differently (like an iPhone against an Android phone): each side's snapshots kept the other's balls on their paths (%d and %d corrections), and no shot ended differently" % [game.net_path_fixes, ghost.path_fixes]) and on_ok
						var worst_yaw := 0.0
						var worst_pull := 0.0
						for lu in game.remote_lineup:
							worst_yaw = maxf(worst_yaw, float(lu[0]))
							worst_pull = maxf(worst_pull, float(lu[1]))
						on_ok = say.call(game.remote_lineup.size() == ghost.shots_sent and worst_yaw < 0.002 and worst_pull < 0.01,
							"the other player's stick ended exactly on their stroke every time (%d strokes; worst gap %.4f rad, draw %.3f)" % [game.remote_lineup.size(), worst_yaw, worst_pull]) and on_ok
						on_ok = say.call(game.remote_max_step < 0.5,
							"their aiming was played back smoothly (the stick never turned more than %.3f rad between two frames, at this test's few frames a second)" % game.remote_max_step) and on_ok
						on_ok = say.call(ghost.aims_seen > 0 and ghost.aim_samples > ghost.aims_seen and ghost.trail_ok == ghost.shots_seen,
							"this phone's aiming reached the other phone (%d samples, %d batches), and ended on the stroke for all %d shots" % [ghost.aim_samples, ghost.aims_seen, ghost.trail_ok]) and on_ok
						on_ok = say.call(game.net != null and game.net.dropped >= 1, "a shot that reached the server twice was used once (%d repeat left out)" % (game.net.dropped if game.net else -1)) and on_ok
						on_ok = say.call(srv.biggest_event < 20000, "the biggest event (a shot with its path) was %d characters; the server takes 20,000" % srv.biggest_event) and on_ok
						var same := true
						for i in game.sim.n:
							same = same and game.sim.st[i] == ghost.sim.st[i] and (game.sim.st[i] == PoolSim.ST_POCKETED or game.sim.pos[i].distance_to(ghost.sim.pos[i]) < 1e-9)
						on_ok = say.call(same, "the two tables are identical at the end") and on_ok
						await _wait(1.6)
						var xr: Dictionary = _results.get("res") if _results else {}
						on_ok = say.call(_results != null and xr.get("online", false) and float(xr.get("xp", {}).get("factor", 0.0)) == 1.0, "score screen: an online match pays full XP (+%d)" % int(xr.get("xp", {}).get("total", 0))) and on_ok
						await _wait(2.5)
						await _shot(dir, "online_results")
						await _wait(4.5)
						var saved: Dictionary = srv.players.get(str(Game.progress.get("player", "")), {})
						on_ok = say.call(int(saved.get("xp", -1)) == Game.xp() and Game.xp() > 0, "the XP reached the server (%d)" % int(saved.get("xp", -1))) and on_ok
					1:
						await _wait(1.4)
						on_ok = say.call(game != null and game.state == PoolGame.State.OVER and game.rules.winner == game.net_seat and _results != null and str(_results.get("res").get("reason", "")) == "Your opponent left the match",
							"the opponent (the host) leaves -> this player wins, with the reason shown") and on_ok
						var x1: Dictionary = _results.get("res").get("xp", {}) if _results else {}
						on_ok = say.call(int(x1.get("total", 0)) >= 10 and int(x1.get("win_xp", 0)) >= 10,
							"... and gets XP for the win, though nothing was potted (+%d, win bonus %d)" % [int(x1.get("total", 0)), int(x1.get("win_xp", 0))]) and on_ok
					2:
						var mid2: int = game.net.match_id
						quit_to("menu")
						var told := false
						var kinds := []
						var left_wait := 0.0
						while not told and left_wait < 6.0:      # the leaving message goes out in the background
							await _wait(0.25)
							left_wait += 0.25
							kinds.clear()
							for ev in srv.events:
								if ev["match"] == mid2:
									kinds.append(ev["type"])
									if ev["type"] == "over":
										var od: Dictionary = Marshalls.base64_to_variant(str(ev["data"]))
										told = int(od.get("winner", -1)) == ghost.seat
						on_ok = say.call(told and game == null, "this player leaves -> the other phone is told it has won (after %.2f s; events: %s)" % [left_wait, kinds]) and on_ok
					3:
						await _wait(1.4)
						var x3: Dictionary = _results.get("res").get("xp", {}) if _results else {}
						on_ok = say.call(game != null and game.state == PoolGame.State.OVER and game.rules.winner == game.net_seat and int(x3.get("total", 0)) >= 10,
							"the other phone goes quiet (app closed) -> this player wins after 45 s, with XP (+%d)" % int(x3.get("total", 0))) and on_ok
						for i in 10:
							await _wait(0.1)      # (the message to the server goes out in the background)
						var told_away := false
						for ev in srv.events:
							if game and ev["match"] == game.net.match_id and ev["type"] == "over":
								var od3: Dictionary = Marshalls.base64_to_variant(str(ev["data"]))
								told_away = int(od3.get("winner", -1)) == game.net_seat and str(od3.get("why", "")) == "away"
						ghost.tick("Ghost", g_ping, Net.ONLINE_VERSION)       # it comes back
						on_ok = say.call(told_away and ghost.rules.winner == game.net_seat,
							"... and the server is told, so that phone, when it comes back, shows the match as lost (not as a second win)") and on_ok
				_close_overlays()
				_end_match()
				await _wait(0.3)
			# the server forgets this install (its data was reset): the game signs up again by itself
			var old_id := str(Game.progress.get("player", ""))
			srv.players.erase(old_id)
			await Net.push_progress()
			var dropped := not Net.registered()
			await Net.push_progress()
			on_ok = say.call(old_id != "" and dropped and Net.registered() and str(Game.progress.get("player", "")) != old_id and srv.players.has(str(Game.progress.get("player", ""))),
				"the server no longer knows this install -> it signs up again and saves") and on_ok
			print("ONLINE %s" % ("PASS" if on_ok else "FAIL"))
			Net.fake = null
			Game.progress = keep_pr
			Game.progress_changed.emit()
			Game.set_s("ar_mode", "auto")
			_stack.clear()
			go("menu")
		"leave":
			# 24 Nov 2026 (Randy): "at the settings page, Main Menu should be on top"; "if in a match, a popup
			# confirmation saying something like they are in a match and they wont get any xp for the match"; the
			# report / block card (both stores); a stand-in looks like an online player; after the game "Main menu".
			var lv_bad: Array = []
			var lchk := func(label: String, good: bool, detail := "") -> void:
				if not good:
					lv_bad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			var keep_lv: Dictionary = Game.progress.duplicate(true)
			var xp0 := Game.xp()
			Game.set_s("ar_mode", "studio")
			_end_match()
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
			await _wait(1.0)
			_tour_place_first(game)
			await _wait(0.5)
			pause()
			await _wait(0.5)
			var first: Button = null
			for b in _pause.find_children("Pause_*", "Button", true, false):
				first = b
				break
			lchk.call("the pause menu's first button is 'Main menu'", first != null and first.text == "Main menu" and first.name == "Pause_quit_match", first.text if first else "")
			var below: Button = _pause.find_child("Pause_resume", true, false)
			lchk.call("... above Resume", first != null and below != null and first.global_position.y < below.global_position.y)
			await _shot(dir, "leave_pause")
			first.pressed.emit()
			await _wait(0.4)
			var cf: Control = overlay_host.find_child("Confirm", false, false)
			var cft: Label = cf.find_child("ConfirmText", true, false) if cf else null
			lchk.call("Main menu in a match against the CPU asks first: no XP for this match", cf != null and cft != null
				and cft.text == "You're in a match. If you leave now, you won't get any XP for this match." and game != null)
			await _shot(dir, "leave_confirm_cpu")
			(cf.find_child("ConfirmNo", true, false) as Button).pressed.emit()
			await _wait(0.3)
			lchk.call("'Keep playing' -> still in the match, the pause menu still there", game != null and _pause != null and overlay_host.find_child("Confirm", false, false) == null)
			first.pressed.emit()
			await _wait(0.3)
			cf = overlay_host.find_child("Confirm", false, false)
			(cf.find_child("ConfirmYes", true, false) as Button).pressed.emit()
			await _wait(0.6)
			lchk.call("'Leave match' -> the main menu, no XP", game == null and _screen is MenuScreens.MainMenu and Game.xp() == xp0)
			# a local match (no XP): straight out
			start_match({"mode": "versus", "vs_ai": false})
			await _wait(1.0)
			pause()
			await _wait(0.4)
			(_pause.find_child("Pause_quit_match", true, false) as Button).pressed.emit()
			await _wait(0.5)
			lchk.call("Local Turn Based (no XP): Main menu leaves at once", game == null and overlay_host.find_child("Confirm", false, false) == null)
			# a stand-in opponent (Play Online found nobody): looks online, asks with the online words, report / block
			var fi := FillIn.make("Pool Shark", 12, 31)
			fi["they_break"] = true
			start_match({"mode": "versus", "vs_ai": true, "ai_level": int(fi["ai_level"]), "fill_in": fi})
			await _wait(1.0)
			# (the first sight of the stand-in's cue builds its shader: seconds on this test machine's software renderer,
			# done behind the start-of-match cover on a phone. So the turn is measured in game time.)
			var t0 := Time.get_ticks_msec()
			var shots_si := []
			var at_stroke := []          # (its aiming, kept the moment it strikes: frames here can take many seconds)
			var g_si := game
			game.shot_fired.connect(func():
				if at_stroke.is_empty():
					at_stroke.append(g_si.si_last_track.duplicate())
					at_stroke.append(g_si.shots_total))
			while at_stroke.is_empty() and Time.get_ticks_msec() - t0 < 480000:
				await _wait(0.25)
				if shots_si.size() < 2 and float(game.get("_si_t")) > [3.0, 7.0][shots_si.size()]:
					await _shot(dir, "standin_aiming_%d" % (shots_si.size() + 1))
					shots_si.append(float(game.get("_si_t")))
			var trk: PackedFloat32Array = at_stroke[0] if not at_stroke.is_empty() else PackedFloat32Array()
			var moves := 0
			var pauses := []
			var still := 0.0
			for k in range(1, trk.size() / 6):
				var moved := absf(wrapf(trk[k * 6 + 1] - trk[(k - 1) * 6 + 1], -PI, PI)) > 1e-5 or absf(trk[k * 6 + 5] - trk[(k - 1) * 6 + 5]) > 1e-5
				if moved:
					if still > 0.0:
						pauses.append(still)
					if k == 1 or still > 0.0:
						moves += 1
					still = 0.0
				else:
					still += trk[k * 6] - trk[(k - 1) * 6]
			var turn_s: float = trk[trk.size() - 6] if not trk.is_empty() else 0.0
			lchk.call("the stand-in's break: aimed through the online playback, at a person's pace", not trk.is_empty() and int(at_stroke[1]) == 1
				and turn_s > 2.5 and moves >= 3, "%.1f s of game time, %d separate movements, pauses %s" % [turn_s, moves, str(pauses.map(func(x): return snappedf(x, 0.1)))])
			var cpu_words := []
			for n in get_tree().root.find_children("*", "Label", true, false):
				var lb := n as Label
				if lb.is_visible_in_tree() and ("CPU" in lb.text or "KI" == lb.text):
					cpu_words.append(lb.text)
			lchk.call("nothing on screen calls it the CPU", cpu_words.is_empty(), str(cpu_words))
			while game.state != PoolGame.State.AIM and game.state != PoolGame.State.BALL_IN_HAND and Time.get_ticks_msec() - t0 < 60000:
				await _wait(0.3)
			pause()
			await _wait(0.4)
			lchk.call("the pause menu offers 'Report or block player', not Restart", _pause.find_child("Pause_player_card", true, false) != null and _pause.find_child("Pause_restart", true, false) == null)
			(_pause.find_child("Pause_quit_match", true, false) as Button).pressed.emit()
			await _wait(0.4)
			cf = overlay_host.find_child("Confirm", false, false)
			cft = cf.find_child("ConfirmText", true, false) if cf else null
			lchk.call("leaving says the opponent gets the win (as online)", cft != null and cft.text.ends_with("and your opponent gets the win."))
			await _shot(dir, "leave_confirm_online")
			(cf.find_child("ConfirmNo", true, false) as Button).pressed.emit()
			await _wait(0.3)
			(_pause.find_child("Pause_player_card", true, false) as Button).pressed.emit()
			await _wait(0.4)
			var pc: Control = overlay_host.find_child("PlayerCard", false, false)
			lchk.call("Report or block -> the player's card with their name", pc != null and (pc.find_child("PlayerCardName", true, false) as Label).text == str(game.player_names[1]))
			await _shot(dir, "player_card")
			(pc.find_child("Report_name", true, false) as Button).pressed.emit()
			await _wait(0.3)
			lchk.call("report -> 'Thanks for the report'", (pc.find_child("PlayerCardNote", true, false) as Label).text == L.t("Thanks for the report. We'll look into it."))
			(pc.find_child("PlayerCardBlock", true, false) as Button).pressed.emit()
			await _wait(0.3)
			var bnm := str(game.player_names[1])
			lchk.call("block -> that name is never used for a stand-in again", bnm in Game.progress.get("blocked_names", [])
				and (pc.find_child("PlayerCardBlock", true, false) as Button).text == "Unblock player")
			await _shot(dir, "player_card_blocked")
			var never := true
			for i in 300:
				if FillIn.make("Pool Shark", 12, i)["name"] == bnm:
					never = false
			lchk.call("... (300 new stand-ins, none called %s)" % bnm, never)
			pc.queue_free()
			resume()
			# the score screen: Main menu, and Report or block
			game.rules.winner = 0
			game.call("_finish", 0, "Your opponent left the match")
			await _wait(1.4)
			lchk.call("the score screen has 'Main menu' and 'Report or block'", _results != null and _results.find_child("ResultsMainMenu", true, false) != null
				and (_results.find_child("ResultsMainMenu", true, false) as Button).text == "Main menu" and _results.find_child("ResultsReport", true, false) != null)
			await _shot(dir, "results_main_menu")
			_close_overlays()
			_end_match()
			# a win because the other player left, as the score screen shows it
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 1, "fill_in": FillIn.make("Pool Shark", 12, 3)})
			await _wait(0.8)
			var xt := XP.Tracker.new()
			xt.shot(1)
			xt.shot(1)
			xt.turn_over()
			xt.won = true
			xt.match_shots = 7
			xt.forfeit = true
			xt.forfeit_balls = 5
			var fres := {"mode": "versus", "winner": 0, "winner_name": "Pool Shark", "reason": "Your opponent left the match", "shots": 7, "vs_ai": false,
				"online": true, "seat": 0, "opp_name": "Marco84", "xp": xt.summary("online"), "gain": {"from": 12, "to": 13, "xp_from": XP.total_for(12) + 40, "xp_to": XP.total_for(12) + 40 + int(xt.summary("online")["total"])}}
			_results = Overlays.Results.new(self, fres)
			overlay_host.add_child(_results)
			await _wait(4.5)
			lchk.call("the opponent left: the rest of the rack and the win bonus are paid", int(fres["xp"]["forfeit_xp"]) == 25 * 5 + 55 and int(fres["xp"]["total"]) > 300, str(fres["xp"]["total"]))
			await _shot(dir, "results_forfeit")
			_close_overlays()
			_end_match()
			Game.progress = keep_lv
			Game.request_save()
			go("menu", true)
			print("LEAVE %s %s" % ["PASS" if lv_bad.is_empty() else "FAIL", str(lv_bad)])
		"pausemenu":
			# the pause menu's view / table / scene card: everything switches in the middle of a match
			var pm_bad: Array = []
			var pchk := func(label: String, good: bool, detail := "") -> void:
				if not good:
					pm_bad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			var pm_keep := {}
			for pk in ["ar_mode", "surface", "ar_background", "scene", "pass_curtain"]:
				pm_keep[pk] = Game.get_s(pk)
			Game.settings["unlock_all"] = true
			Game.set_s("ar_mode", "studio")
			Game.set_s("surface", "desk")
			Game.set_s("ar_background", false)
			Game.set_s("pass_curtain", false)
			Game.set_s("scene", "desert")
			stage.arcore.simulate = true
			stage.arcore.sim_floor = 0.0
			stage.arcore.sim_path = func(_t: float) -> Transform3D:
				return Transform3D(Basis.looking_at(Vector3(0, -0.45, -1.0), Vector3.UP), Vector3(0.3, 1.5, 1.2))
			var pm_btn := func(txt: String) -> Button:
				if _pause == null:
					return null
				for pb in _pause.find_children("*", "Button", true, false):
					if (pb as Button).text == txt and (pb as Control).is_visible_in_tree():
						return pb
				return null
			var pm_tap := func(txt: String) -> bool:
				var pb: Button = pm_btn.call(txt)
				if pb == null:
					return false
				if pb.toggle_mode:
					pb.button_pressed = true
				pb.pressed.emit()
				return true
			var pm_fits := func() -> bool:
				var vr := get_viewport().get_visible_rect()
				for pb in _pause.find_children("*", "Button", true, false):
					var rr: Rect2 = (pb as Control).get_global_rect()
					if (pb as Control).is_visible_in_tree() and not vr.grow(1.0).encloses(rr):
						print("    off screen: %s %s" % [(pb as Button).text, rr])
						return false
				return true
			start_match({"mode": "versus"})
			await _wait(1.4)
			var pm_balls: PackedVector2Array = game.sim.pos.duplicate()
			# ---- Studio
			pause()
			await _wait(0.6)
			pchk.call("Studio: the card offers View and Scene, nothing about a table to move",
				pm_btn.call("Play in place") != null and (pm_btn.call("Play in place") as Button).button_pressed and pm_btn.call("Mini") == null
				and pm_btn.call("Move / raise / lower table") == null and pm_btn.call("Place the table again") == null and _pause.find_child("SceneNext", true, false) != null)
			pchk.call("Studio: every button of the pause menu is on the screen", pm_fits.call())
			(_pause.find_child("SceneNext", true, false) as Button).pressed.emit()
			await _wait(0.8)
			var sc1 := str(Game.get_s("scene"))
			pchk.call("Scene arrow -> the next scene, shown at once behind the menu", sc1 != "desert" and str((stage.get("_scene") as Dictionary).get("id", "")) == sc1, sc1)
			(_pause.find_child("ScenePrev", true, false) as Button).pressed.emit()
			(_pause.find_child("ScenePrev", true, false) as Button).pressed.emit()
			await _wait(0.8)
			var sc2 := str(Game.get_s("scene"))
			pchk.call("... and the arrows go round both ways", sc2 != sc1 and sc2 != "desert" and str((stage.get("_scene") as Dictionary).get("id", "")) == sc2, sc2)
			await _shot(dir, "pause_studio")
			# ---- to AR in the middle of the match
			pm_tap.call("In front of me (AR)")
			await _wait(1.0)
			var arp: Control = hud.get("_ar_panel")
			pchk.call("View -> AR: the menu closes and the table is to be put down", _pause == null and stage.mode == Stage.Mode.WORLD_AR and not stage.placed and arp.visible and Game.get_s("ar_mode") == "auto")
			pchk.call("... the balls are where they were", game.sim.pos == pm_balls)
			var ck0: float = game.clocks[game.current]
			await _wait(1.2)
			pchk.call("... the clock waits and the cue is off while the table is not there", is_equal_approx(game.clocks[game.current], ck0) and not game.control.enabled, "%.2f -> %.2f" % [ck0, game.clocks[game.current]])
			await _shot(dir, "pause_to_ar")
			stage.place_table()
			await _wait(1.2)
			pchk.call("table placed -> play goes on: clock runs, cue is back", game.clocks[game.current] < ck0 - 0.5 and game.control.enabled and not arp.visible, "%.2f" % game.clocks[game.current])
			# ---- AR
			pause()
			await _wait(0.6)
			pchk.call("AR: the card offers View, Surface, moving the table, placing it again and the scene background",
				(pm_btn.call("In front of me (AR)") as Button).button_pressed and pm_btn.call("Mini") != null and pm_btn.call("Move / raise / lower table") != null
				and pm_btn.call("Place the table again") != null and pm_btn.call("Scene background in AR") != null and _pause.find_child("SceneNext", true, false) == null)
			var sc_desk: float = stage.get("_ar_scale")
			pm_tap.call("Life-size")
			await _wait(0.5)
			pchk.call("Surface -> life-size at once", Game.get_s("surface") == "floor" and float(stage.get("_ar_scale")) > sc_desk * 2.0, "%.2f -> %.2f" % [sc_desk, float(stage.get("_ar_scale"))])
			(pm_btn.call("Scene background in AR") as Button).button_pressed = true
			await _wait(0.6)
			pchk.call("Scene background on -> a scene round the table and the Scene arrows appear", stage.ar_background_on() and (stage.get("_room") as Node3D).visible and _pause.find_child("SceneNext", true, false) != null)
			pchk.call("AR: every button of the pause menu is on the screen", pm_fits.call())
			var as0: String = stage.ar_scene_id()
			(_pause.find_child("SceneNext", true, false) as Button).pressed.emit()
			await _wait(0.8)
			var as1: String = stage.ar_scene_id()
			pchk.call("Scene arrow in AR -> another scene round the table", as1 != as0 and as1 != "" and str((stage.get("_scene") as Dictionary).get("id", "")) == as1 and int(Catalog.find(Catalog.SCENES, as1).get("sky", 0)) != 0, "%s -> %s" % [as0, as1])
			await _shot(dir, "pause_ar")
			pm_tap.call("Place the table again")
			await _wait(0.8)
			pchk.call("Place the table again -> menu closes, the table is to be put down afresh", _pause == null and not stage.placed and arp.visible and not game.control.enabled)
			stage.place_table()
			await _wait(0.8)
			pause()
			await _wait(0.5)
			pm_tap.call("Move / raise / lower table")
			await _wait(0.6)
			var adj: Control = hud.get("_adjust_panel")
			pchk.call("Move / raise / lower table -> menu closes, the table can be dragged", _pause == null and adj.visible and stage.adjusting)
			await _shot(dir, "pause_move")
			# ---- back to the Studio, while the table is still being moved
			pause()
			await _wait(0.5)
			pm_tap.call("Play in place")
			await _wait(1.0)
			pchk.call("View -> Studio: at once, the menu stays, the AR choices are gone", _pause != null and stage.mode == Stage.Mode.STUDIO and Game.get_s("ar_mode") == "studio"
				and pm_btn.call("Mini") == null and pm_btn.call("Place the table again") == null and (pm_btn.call("Play in place") as Button).button_pressed)
			pchk.call("... the move panel is closed and the balls are still where they were", not adj.visible and not stage.adjusting and game.sim.pos == pm_balls)
			pchk.call("... and the Studio shows the scene chosen for it", str((stage.get("_scene") as Dictionary).get("id", "")) == sc2, str((stage.get("_scene") as Dictionary).get("id", "")))
			resume()
			await _wait(0.8)
			pchk.call("Resume -> the cue is live", game.control.enabled and game.state == PoolGame.State.AIM)
			await _shot(dir, "pause_back_in_studio")
			_end_match()
			stage.arcore.simulate = false
			for pk in pm_keep.keys():
				Game.set_s(pk, pm_keep[pk])
			Game.settings["unlock_all"] = false
			go("menu")
			stage.set_mode(Stage.Mode.STUDIO)
			print("PAUSEMENU %s %s" % ["PASS" if pm_bad.is_empty() else "FAIL", str(pm_bad)])
		"drawer":
			# the gear drawer: change the cue, table and ball set in the middle of a match
			var dbad: Array = []
			var dchk := func(label: String, good: bool, detail := "") -> void:
				if not good:
					dbad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			var d_keep := {}
			for gk in Game.GEAR_KEYS.values():
				d_keep[gk] = Game.get_s(gk)
			var d_all = Game.settings.get("unlock_all")
			Game.set_s("ar_mode", "studio")
			Game.set_s("cue_skin", "cue_emerald_classic")
			Game.set_s("table_style", "emerald")
			Game.set_s("ball_set", "balls")
			Game.settings["unlock_all"] = true
			for darg in OS.get_cmdline_user_args():
				if darg.begins_with("--drawer-lang="):
					Loc.set_language(darg.substr(14))
			start_match({"mode": "versus", "vs_ai": true})
			await _wait(1.6)
			var gbtn: Button = hud.find_child("GearButton", true, false)
			dchk.call("the match's right-hand column has the gear button", gbtn != null and gbtn.is_visible_in_tree())
			var balls_before: PackedVector2Array = game.sim.pos.duplicate()
			var turn_before: int = game.current
			gbtn.pressed.emit()
			await _wait(0.6)
			var dr: Control = hud.find_child("GearDrawer", true, false)
			var dp: Control = dr.find_child("GearDrawerPanel", true, false) if dr else null
			var vr := get_viewport().get_visible_rect()
			dchk.call("it opens a drawer on the right, inside the screen", dr != null and dp != null and vr.grow(1.0).encloses(dp.get_global_rect()) and dp.get_global_rect().end.x > vr.size.x - 40.0,
				str(dp.get_global_rect()) if dp else "")
			dchk.call("... and the cue is held while it is open", not game.control.enabled)
			var n_cues := 0
			for tn in dr.find_children("Drawer_cue_*", "Button", true, false):
				n_cues += 1
			dchk.call("Cues: every cue the player owns (all 49 with unlock-all)", n_cues == Catalog.CUES.size(), str(n_cues))
			await _shot(dir, "drawer_cues")
			(dr.find_child("Drawer_cue_cue_dragon_c", true, false) as Button).button_down.emit()
			(dr.find_child("Drawer_cue_cue_dragon_c", true, false) as Button).pressed.emit()
			await _wait(0.5)
			dchk.call("tap a cue -> it is in the player's hand at once", Game.get_s("cue_skin") == "cue_dragon_c" and game.cue_view.skin == "cue_dragon_c", game.cue_view.skin)
			(dr.find_child("DrawerTab_table", true, false) as Button).pressed.emit()
			await _wait(0.4)
			var dt: Button = dr.find_child("Drawer_table_galaxy", true, false)
			dt.button_down.emit()
			dt.pressed.emit()
			await _wait(1.0)
			dchk.call("Tables tab, tap Galaxy -> the table is rebuilt in that look", Game.get_s("table_style") == "galaxy" and str(stage.table_view.style.get("id", "")) == "galaxy")
			await _shot(dir, "drawer_tables")
			(dr.find_child("DrawerTab_balls", true, false) as Button).pressed.emit()
			await _wait(0.4)
			var db: Button = dr.find_child("Drawer_balls_vortex", true, false)
			db.button_down.emit()
			db.pressed.emit()
			await _wait(0.8)
			var placed_ok := true
			for bi in game.views.size():
				if game.sim.st[bi] != PoolSim.ST_POCKETED and game.views[bi].position.distance_to(Vector3(game.sim.pos[bi].x, game.views[bi].position.y, game.sim.pos[bi].y)) > 0.001:
					placed_ok = false
			dchk.call("Ball sets tab, tap Emerald Vortex -> new balls, each exactly where its ball is", Game.get_s("ball_set") == "vortex" and game.views.size() == game.sim.n and placed_ok)
			await _shot(dir, "drawer_balls")
			# 2 Dec 2026: the Scenes tab (Play in place: the player's scene, shown round the table at once)
			var dtab_sc: Button = dr.find_child("DrawerTab_scene", true, false)
			dchk.call("a Scenes tab (Play in place)", dtab_sc != null)
			if dtab_sc:
				dtab_sc.pressed.emit()
				await _wait(0.4)
				var n_sc := dr.find_children("Drawer_scene_*", "Button", true, false).size()
				dchk.call("Scenes: every scene", n_sc == Catalog.SCENES.filter(func(e): return e.get("ready", true)).size(), str(n_sc))
				var sc_to := "aurora" if str(Game.get_s("scene")) != "aurora" else "orbit"
				for e in Catalog.SCENES:
					if str(e["id"]) != str(Game.get_s("scene")) and e.get("ready", true):
						sc_to = str(e["id"])
				var dsb: Button = dr.find_child("Drawer_scene_" + sc_to, true, false)
				if dsb:
					dsb.button_down.emit()
					dsb.pressed.emit()
				await _wait(1.0)
				var sc_now := str((stage.get("_scene") as Dictionary).get("id", ""))
				dchk.call("tap a scene -> the match is in that scene at once", Game.get_s("scene") == sc_to and sc_now == sc_to, sc_to + " / " + sc_now)
				await _shot(dir, "drawer_scenes")
			dchk.call("the match is untouched: same balls, same turn", game.sim.pos == balls_before and game.current == turn_before)
			# a tap outside the drawer closes it
			var catch_ev := InputEventMouseButton.new()
			catch_ev.button_index = MOUSE_BUTTON_LEFT
			catch_ev.pressed = true
			(dr.get_child(0) as Control).gui_input.emit(catch_ev)
			await _wait(0.6)
			dchk.call("a tap outside closes it and the cue comes back", hud.find_child("GearDrawer", true, false) == null and game.control.enabled)
			await _shot(dir, "drawer_after")
			# a developer option (Randy, 11 Nov 2026: not there mid-game once the game is released)
			Game.set_s("gear_drawer", false)
			await _wait(0.2)
			dchk.call("developer option off -> no gear button in the match", not gbtn.is_visible_in_tree())
			Game.set_s("gear_drawer", true)
			await _wait(0.2)
			dchk.call("... on again -> the button is back", gbtn.is_visible_in_tree())
			# the CPU plays with its own cue: seen on its turn
			dchk.call("the CPU has its own cue, not the player's", game.cue_skins[1] in AIPlayer.CUES[game.ai_level] and game.cue_skins[1] != game.cue_skins[0], str(game.cue_skins))
			if game.state == PoolGame.State.BALL_IN_HAND:
				game.confirm_cue_placement()
			game.fire(PI * 0.5, 0.12, Vector2.ZERO, 0.0)
			var cpu_t := 0.0
			while cpu_t < 12.0 and not (game.current == 1 and game.state == PoolGame.State.AI_THINK and game.cue_view.visible):
				await _wait(0.1)
				cpu_t += 0.1
			await _wait(0.8)
			dchk.call("on the CPU's turn its cue is the one at the table", game.cue_view.skin == game.cue_skins[1], game.cue_view.skin)
			await _shot(dir, "cpu_cue")
			_end_match()
			# 2 Dec 2026: the switch on the Settings page itself - the unlock-all build only, never a store build
			_stack.clear()
			go("settings")
			await _wait(0.4)
			dchk.call("a testing build: no gear-menu switch on the Settings page", _screen.find_child("SettingsGearDrawer", true, false) == null)
			Game.pretend_unlock = true
			_stack.clear()
			go("settings")
			await _wait(0.4)
			var sgd: CheckButton = _screen.find_child("SettingsGearDrawer", true, false)
			dchk.call("the unlock-all build: the switch is on the Settings page, on", sgd != null and sgd.is_visible_in_tree() and sgd.button_pressed)
			await _shot(dir, "drawer_settings")
			if sgd:
				sgd.button_pressed = false
			await _wait(0.2)
			dchk.call("... switched off -> the setting is off", not bool(Game.get_s("gear_drawer")))
			start_match({"mode": "practice"})
			await _wait(1.2)
			var gb2: Button = hud.find_child("GearButton", true, false)
			dchk.call("... and a match has no gear menu", gb2 != null and not gb2.is_visible_in_tree())
			hud.open_gear()
			await _wait(0.3)
			dchk.call("... not even when asked for", hud.find_child("GearDrawer", true, false) == null)
			_end_match()
			Game.set_s("gear_drawer", true)
			Game.pretend_store = true
			_stack.clear()
			go("settings")
			await _wait(0.4)
			dchk.call("a store build: no switch (and no gear menu)", _screen.find_child("SettingsGearDrawer", true, false) == null and not bool(Game.get_s("gear_drawer")))
			Game.pretend_store = false
			Game.pretend_unlock = false
			# the frame-rate counter (5 Dec 2026, Randy: "the fps should not be shown except at the debug version & at
			# the debug version it should be off by default"); the checks themselves run as a debug build
			var fps_keep = Game.settings.get("fps_counter")
			Game.settings.erase("fps_counter")
			var fcn: CanvasLayer = null
			for c in get_children():
				if c is FpsCounter:
					fcn = c
			Game.settings_changed.emit("fps_counter")
			await _wait(0.2)
			dchk.call("FPS counter: off by default, hidden", not bool(Game.DEFAULTS["fps_counter"]) and fcn != null and not fcn.visible)
			_stack.clear()
			go("menu")
			open_debug()
			await _wait(0.4)
			dchk.call("... a debug build's debug menu has its switch", _debug != null and _debug.find_child("DebugFpsCounter", true, false) != null)
			close_debug()
			Game.set_s("fps_counter", true)
			await _wait(0.2)
			dchk.call("... switched on there -> shown", fcn != null and fcn.visible)
			Game.pretend_release = true
			Game.settings_changed.emit("fps_counter")
			await _wait(0.2)
			dchk.call("a release testing build: never shown, even if it was on", fcn != null and not fcn.visible and not bool(Game.get_s("fps_counter")))
			open_debug()
			await _wait(0.4)
			dchk.call("... and its debug menu has no FPS switch", _debug != null and _debug.find_child("DebugFpsCounter", true, false) == null)
			close_debug()
			Game.pretend_release = false
			if fps_keep == null:
				Game.settings.erase("fps_counter")
			else:
				Game.settings["fps_counter"] = fps_keep
			Game.settings_changed.emit("fps_counter")
			for gk in d_keep.keys():
				Game.set_s(gk, d_keep[gk])
			if d_all == null:
				Game.settings.erase("unlock_all")
			else:
				Game.settings["unlock_all"] = d_all
			_stack.clear()
			go("menu")
			print("DRAWER %s %s" % ["PASS" if dbad.is_empty() else "FAIL", str(dbad)])
		"pockets":
			# close-ups of a corner and a side pocket and of the cushions, in the Studio light and the AR light
			Game.set_s("ar_mode", "studio")
			Game.set_s("reduced_motion", true)
			start_match({"mode": "practice"})
			await _wait(1.4)
			hud.visible = false
			var gq: PoolSim = game.sim
			for bi in gq.n:
				if bi != game.cue_index():
					gq.pos[bi] = Vector2(0.15 + 0.065 * (bi % 5), -0.2 + 0.065 * int(bi / 5))
					game.views[bi].place(gq.pos[bi])
			var tg := stage.table_view.geom
			var corner: Dictionary = {}
			var side: Dictionary = {}
			for pk in tg.pockets:
				var hm: Vector2 = pk["hole"]
				if pk["corner"] and hm.x > 0 and hm.y > 0:
					corner = pk
				if not pk["corner"] and hm.y > 0:
					side = pk
			var rx := stage.table_root.global_transform
			var looks := [["top_corner", corner, 72.0, 0.42, 0.0], ["low_corner", corner, 24.0, 0.55, 0.0],
				["top_side", side, 72.0, 0.42, 0.0], ["low_side", side, 24.0, 0.55, 0.0],
				["player", {}, 20.0, 1.7, 0.0]]
			for ar_look in [false, true]:
				stage.warm_ar_look(ar_look)
				for lk in looks:
					var pkd: Dictionary = lk[1]
					var tgt := rx * Vector3.ZERO
					var yaw := 0.0
					if not pkd.is_empty():
						var hh: Vector2 = pkd["hole"]
						var ax: Vector2 = pkd["axis"]
						tgt = rx * Vector3(hh.x, 0.0, hh.y)
						yaw = atan2(-ax.x, -ax.y)       # the camera on the table side of the pocket, looking at it
					stage.set("_manual", true)
					stage.set("_want_pitch", deg_to_rad(float(lk[2])))
					stage.set("_want_dist", float(lk[3]))
					stage.set("_want_yaw", yaw)
					stage.set("_want_target", tgt)
					stage.call("_snap_orbit")
					await _wait(0.5)
					stage.call("_snap_orbit")
					await _shot(dir, "pk_%s_%s" % ["ar" if ar_look else "studio", lk[0]])
			stage.warm_ar_look(false)
			stage.reset_manual()
			hud.visible = true
			_end_match()
			Game.set_s("reduced_motion", false)
			go("menu")
			print("POCKETS DONE")
		"cushions":
			# every table's cushions and a corner pocket, Studio light and AR light, from a player's height
			Game.set_s("ar_mode", "studio")
			Game.set_s("reduced_motion", true)
			var keep_ts: String = Game.get_s("table_style")
			var only_t := ""
			for a in OS.get_cmdline_user_args():
				if a.begins_with("--tables="):
					only_t = a.substr(9)
			start_match({"mode": "practice"})
			await _wait(1.0)
			hud.visible = false
			for e in Catalog.TABLES:
				if only_t != "" and not (str(e["id"]) in only_t.split(",")):
					continue
				Game.set_s("table_style", e["id"])
				await _wait(0.3)
				var tg2 := stage.table_view.geom
				var cpk: Dictionary = {}
				for pk in tg2.pockets:
					if pk["corner"] and (pk["hole"] as Vector2).x > 0 and (pk["hole"] as Vector2).y > 0:
						cpk = pk
				var rx2 := stage.table_root.global_transform
				for ar_look in [false, true]:
					stage.warm_ar_look(ar_look)
					var hh2: Vector2 = cpk["hole"]
					var ax2: Vector2 = cpk["axis"]
					stage.set("_manual", true)
					stage.set("_want_pitch", deg_to_rad(16.0))
					stage.set("_want_dist", 0.9)
					stage.set("_want_yaw", atan2(-ax2.x, -ax2.y) + 0.35)
					stage.set("_want_target", rx2 * Vector3(hh2.x - ax2.x * 0.25, 0.0, hh2.y - ax2.y * 0.25))
					stage.call("_snap_orbit")
					await _wait(0.4)
					stage.call("_snap_orbit")
					await _shot(dir, "cu_%s_%s" % [e["id"], "ar" if ar_look else "studio"])
			stage.warm_ar_look(false)
			stage.reset_manual()
			hud.visible = true
			_end_match()
			Game.set_s("table_style", keep_ts)
			Game.set_s("reduced_motion", false)
			go("menu")
			print("CUSHIONS DONE")
		"feed":
			# v1.1.5: a card for every ball that drops (2 s each, stacking), and one when solids / stripes are decided
			var fbad: Array = []
			var fchk := func(label: String, good: bool, detail := "") -> void:
				if not good:
					fbad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			Game.set_s("ar_mode", "studio")
			start_match({"mode": "versus", "vs_ai": true})
			await _wait(1.6)
			var feed: PotFeed = hud.pot_feed()
			PotFeed.test_hold = true      # (the picture: this renderer is slow enough for 2 seconds to pass in a frame)
			game.ball_potted.emit(3, 0)
			await _wait(0.15)
			game.ball_potted.emit(11, 0)
			await _wait(0.15)
			game.ball_potted.emit(0, 0)
			await _wait(0.4)
			fchk.call("three balls drop: three cards, stacked", feed.count() == 3, "%d cards" % feed.count())
			var rects: Array = []
			for slot in feed.get_child(0).get_children():
				rects.append((slot.get_child(0) as Control).get_global_rect())
			var stacked: bool = rects.size() == 3 and rects[0].end.y <= rects[1].position.y + 1.0 and rects[1].end.y <= rects[2].position.y + 1.0
			fchk.call("... one under the other, the newest at the bottom", stacked)
			var vp := get_viewport().get_visible_rect()
			var chip_r: Rect2 = (hud.get_node("SpinBox") as Control).get_global_rect()     # (the spin pad under the feed)
			var card_r: Rect2 = (hud.get("_cards")[0]["panel"] as Control).get_global_rect()
			var inside := true
			for r in rects:
				if not vp.encloses(r) or r.intersects(chip_r) or r.intersects(card_r):
					inside = false
			fchk.call("... on screen, clear of the player card and the spin pad", inside)
			# the table stops being open
			game.rules.groups = [EightBall.Group.SOLIDS, EightBall.Group.STRIPES]
			game.groups_set.emit()
			await _wait(0.45)
			fchk.call("groups decided: a card stacks under the balls", feed.count() == 4, "%d cards" % feed.count())
			# a break that drops seven at once: the oldest make way, the column never reaches the cue-control chip
			for nb in [1, 2, 4, 9, 10, 12, 13]:
				game.ball_potted.emit(nb, 0)
			await get_tree().process_frame
			var low := 0.0
			for slot in feed.get_child(0).get_children():
				low = maxf(low, (slot.get_child(0) as Control).get_global_rect().end.y)
			fchk.call("many at once: as many as fit, clear of the cue-control chip", feed.count() >= 3 and low < chip_r.position.y, "%d cards, bottom at %d (chip at %d)" % [feed.count(), low, chip_r.position.y])
			feed.clear()
			for nb in [3, 11, 0]:
				game.ball_potted.emit(nb, 0)
			game.groups_set.emit()
			await get_tree().process_frame
			await _shot(dir, "feed_cards")
			feed.clear()
			PotFeed.test_hold = false
			await get_tree().process_frame
			# lifetimes, on the game's own clock (30 Nov 2026, Randy: "should last for 3 seconds then start to fade"): a card
			# shows, is still fully there just before 3 seconds, has started fading after them, and then is gone
			var t_full := get_tree().create_timer(PotFeed.LIFE - 0.15)
			var t_fading := get_tree().create_timer(PotFeed.LIFE + PotFeed.FADE * 0.5)
			var gone_at := get_tree().create_timer(PotFeed.LIFE + PotFeed.FADE + 0.3)
			game.ball_potted.emit(5, 0)
			await get_tree().process_frame
			await get_tree().process_frame
			var fcard := feed.get_child(0).get_child(0).get_child(0) as Control
			var shown: bool = feed.count() == 1 and gone_at.time_left > 0.3 and fcard.modulate.a > 0.5
			fchk.call("a card fades in at once", shown)
			await t_full.timeout
			fchk.call("just before 3 seconds it is still fully there", is_instance_valid(fcard) and fcard.modulate.a > 0.99, "%.2f" % (fcard.modulate.a if is_instance_valid(fcard) else -1.0))
			await t_fading.timeout
			fchk.call("after 3 seconds it is fading", is_instance_valid(fcard) and fcard.modulate.a < 0.9 and fcard.modulate.a > 0.0, "%.2f" % (fcard.modulate.a if is_instance_valid(fcard) else -1.0))
			while gone_at.time_left > 0.0:
				await get_tree().process_frame
			await get_tree().process_frame
			fchk.call("then it has gone and its space closed up", feed.count() == 0, "%d cards" % feed.count())
			# a real shot: the break drops balls, a card for each ball that went down
			_end_match()
			start_match({"mode": "practice"})
			await _wait(1.4)
			feed = hud.pot_feed()
			var made := [0]
			game.ball_potted.connect(func(_n, _s): made[0] += 1)
			var tries := 0
			while made[0] == 0 and tries < 6:
				game.reset_rack()
				await _wait(0.3)
				game.fire(0.0, 1.0, Vector2.ZERO, 0.0)
				var tt := 0
				while game.state == PoolGame.State.ROLLING and tt < 400:
					await get_tree().process_frame
					tt += 1
				tries += 1
			fchk.call("a real break: a card for each ball that dropped", made[0] > 0, "%d balls in %d breaks" % [made[0], tries])
			_end_match()
			go("menu")
			print("FEED %s %s" % ["PASS" if fbad.is_empty() else "FAIL", str(fbad)])
		"freelook":
			# v1.1.5: the top view's free look (buttons, one-finger slide, pinch, never into the table)
			var lbad: Array = []
			var lchk := func(label: String, good: bool, detail := "") -> void:
				if not good:
					lbad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			Game.set_s("ar_mode", "studio")
			Game.set_s("control_scheme", "slingshot")
			start_match({"mode": "practice"})
			await _wait(1.4)
			var fbtn: Button = hud.get("_btn_free")
			var tools_c: Control = hud.get("_tools")
			lchk.call("not in the top view: no free-look button", not fbtn.is_visible_in_tree())
			lchk.call("the eye is not in the tool column (22 Nov: on the free-look card)", not tools_c.is_ancestor_of(fbtn))
			(hud.get("_btn_views")[2] as Button).pressed.emit()
			await _wait(0.8)
			lchk.call("top view: the free-look card shows just the eye", fbtn.is_visible_in_tree() and not hud.free_look_button("plus").is_visible_in_tree())
			await _shot(dir, "freelook_closed")
			var eye_at := fbtn.get_global_rect().position
			fbtn.pressed.emit()
			await _wait(0.3)
			var panel: Control = hud.get("_fl_panel")
			lchk.call("free look on: its buttons show", stage.free_look and panel.visible and hud.free_look_button("plus").is_visible_in_tree())
			lchk.call("... and the eye stays where it was", fbtn.get_global_rect().position.distance_to(eye_at) < 2.0, str(fbtn.get_global_rect().position - eye_at))
			lchk.call("... and the cue and its controls are put away (they sat where the buttons are)", not game.control.enabled)
			var d0: float = stage.get("_want_dist")
			var zin: Button = hud.free_look_button("plus")
			zin.button_down.emit()
			await _wait(0.5)
			zin.button_up.emit()
			var d1: float = stage.get("_want_dist")
			lchk.call("holding zoom in brings the camera closer", d1 < d0 * 0.8, "%.2f -> %.2f m" % [d0, d1])
			var y0: float = stage.get("_want_yaw")
			hud.free_look_button("chev_right").button_down.emit()
			await _wait(0.4)
			hud.free_look_button("chev_right").button_up.emit()
			lchk.call("turn right turns it", absf(angle_difference(y0, stage.get("_want_yaw"))) > deg_to_rad(15.0), "%.0f deg" % rad_to_deg(absf(angle_difference(y0, stage.get("_want_yaw")))))
			var p0: float = stage.get("_want_pitch")
			hud.free_look_button("chev_down").button_down.emit()
			await _wait(0.5)
			hud.free_look_button("chev_down").button_up.emit()
			lchk.call("tilt down lowers it", float(stage.get("_want_pitch")) < p0 - deg_to_rad(10.0), "%.0f -> %.0f deg" % [rad_to_deg(p0), rad_to_deg(float(stage.get("_want_pitch")))])
			await _wait(0.6)
			await _shot(dir, "freelook_turned")
			# one finger slides the camera at its height
			var tgt0: Vector3 = stage.get("_want_target")
			var cy0: float = stage.studio_cam.global_position.y
			var mid := get_viewport().get_visible_rect().size * 0.5
			await _touch(0, mid, true)
			for k in 10:
				await _drag(0, mid + Vector2(-24.0 * (k + 1), 0))
			await _touch(0, mid + Vector2(-240, 0), false)
			await _wait(0.6)
			var tgt1: Vector3 = stage.get("_want_target")
			lchk.call("a one-finger drag slides the view", tgt0.distance_to(tgt1) > 0.05 and absf(tgt1.y - tgt0.y) < 0.001, "moved %.2f m" % tgt0.distance_to(tgt1))
			lchk.call("... at the same height", absf(stage.studio_cam.global_position.y - cy0) < 0.03, "%.3f -> %.3f m" % [cy0, stage.studio_cam.global_position.y])
			lchk.call("... and the cue did not take it as a shot", game.state == PoolGame.State.AIM and game.shots_total == 0)
			# pinch: fingers together zoom in, apart zoom out (Randy)
			var dp0: float = stage.get("_want_dist")
			await _touch(0, mid + Vector2(-300, 0), true)
			await _touch(1, mid + Vector2(300, 0), true)
			for k in 8:
				await _drag(0, mid + Vector2(-300 + 25 * (k + 1), 0))
				await _drag(1, mid + Vector2(300 - 25 * (k + 1), 0))
			await _touch(0, mid + Vector2(-100, 0), false)
			await _touch(1, mid + Vector2(100, 0), false)
			var dp1: float = stage.get("_want_dist")
			lchk.call("pinching together zooms in", dp1 < dp0 * 0.8, "%.2f -> %.2f m" % [dp0, dp1])
			await _touch(0, mid + Vector2(-100, 0), true)
			await _touch(1, mid + Vector2(100, 0), true)
			for k in 8:
				await _drag(0, mid + Vector2(-100 - 25 * (k + 1), 0))
				await _drag(1, mid + Vector2(100 + 25 * (k + 1), 0))
			await _touch(0, mid + Vector2(-300, 0), false)
			await _touch(1, mid + Vector2(300, 0), false)
			var dp2: float = stage.get("_want_dist")
			lchk.call("pinching apart zooms out", dp2 > dp1 * 1.5, "%.2f -> %.2f m" % [dp1, dp2])
			# the worst it can be asked: all the way in, all the way down, slid to every edge and corner
			var worst := INF
			var inside_table := false
			var half: Vector2 = stage.table_view.outer_size() * 0.5
			for slide in [Vector2.ZERO, Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1), Vector2(1, 1), Vector2(-1, -1)]:
				stage.free_look_step(0.0, -PI, 0.01)
				stage.set("_want_target", stage.table_root.global_transform * Vector3(slide.x * (half.x + 1.0), 0.0, slide.y * (half.y + 1.0)))
				stage.free_look_step(0.3, -PI, 0.01)
				for k in 12:
					await get_tree().process_frame
				stage.call("_snap_orbit")
				var cl: Vector3 = stage.table_root.global_transform.affine_inverse() * stage.studio_cam.global_position
				var over: bool = absf(cl.x) < half.x and absf(cl.y) >= -0.9 and absf(cl.z) < half.y
				if over:
					worst = minf(worst, cl.y)
				if absf(cl.x) < half.x and absf(cl.z) < half.y and cl.y < stage.table_view.rail_height + 0.01:
					inside_table = true
			lchk.call("all the way in and down, at every edge: the camera never goes into the table", not inside_table and (worst == INF or worst >= Stage.FL_CLEAR - 0.005), "lowest over the table %.3f m above the cloth" % worst)
			await _shot(dir, "freelook_low")
			hud.free_look_button("recenter").pressed.emit()
			await _wait(0.8)
			lchk.call("the middle button frames the whole table again", absf(float(stage.get("_want_pitch")) - deg_to_rad(88.0)) < 0.01 and stage.free_look)
			await _shot(dir, "freelook_panel")
			fbtn.pressed.emit()
			await _wait(0.3)
			lchk.call("the eye again: free look off, its buttons go (the eye stays)", not stage.free_look and panel.visible and not hud.free_look_button("plus").is_visible_in_tree() and fbtn.is_visible_in_tree())
			lchk.call("... and the cue is back", game.control.enabled)
			fbtn.pressed.emit()
			await _wait(0.2)
			(hud.get("_btn_views")[0] as Button).pressed.emit()
			await _wait(0.3)
			lchk.call("another view: free look ends and the card goes", not stage.free_look and not fbtn.is_visible_in_tree() and not panel.visible)
			_end_match()
			go("menu")
			print("FREELOOK %s %s" % ["PASS" if lbad.is_empty() else "FAIL", str(lbad)])
		"lang_feed":
			# v1.1.5's new texts in every language, quickly: the potted-ball cards, the groups card, free look and its hint
			# (the full "lang" audit covers them too, but takes hours on the software renderer)
			var lf_langs := Loc.codes()
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					lf_langs = Array(arg.substr(8).split(","))
			var lf_problems := 0
			Game.set_s("ar_mode", "studio")
			Game.set_s("control_scheme", "pro_dial")
			Game.set_s("reduced_motion", true)
			PotFeed.test_hold = true
			for code in lf_langs:
				Loc.set_language(code)
				start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
				await _wait(0.6)
				game.ball_potted.emit(12, 0)
				game.ball_potted.emit(3, 1)
				game.ball_potted.emit(0, 1)
				game.rules.groups = [EightBall.Group.STRIPES, EightBall.Group.SOLIDS]
				game.groups_set.emit()
				(hud.get("_btn_views")[2] as Button).pressed.emit()
				await _wait(0.2)
				stage.set_free_look(true)
				await _wait(0.4)
				lf_problems += _audit_text(code, "pot_feed_free_look")
				var lpf: PotFeed = hud.pot_feed()
				var chip: Rect2 = (hud.get_node("SpinBox") as Control).get_global_rect()
				for slot in lpf.get_child(0).get_children():
					var cr: Rect2 = (slot.get_child(0) as Control).get_global_rect()
					if not get_viewport().get_visible_rect().encloses(cr) or cr.size.x > 560.0 or cr.intersects(chip):
						lf_problems += 1
						print("  TOO WIDE / OFF SCREEN [%s/pot_feed] %s" % [code, cr])
				var hint_l: Label = hud.get("_hint_lbl")
				if not get_viewport().get_visible_rect().encloses(hint_l.get_global_rect()):
					lf_problems += 1
					print("  OFF SCREEN [%s/free_look_hint] %s" % [code, hint_l.get_global_rect()])
				await _shot(dir, "lang_%s_feed" % code)
				stage.set_free_look(false)
				_end_match()
			PotFeed.test_hold = false
			Game.set_s("reduced_motion", false)
			Loc.set_language("auto")
			go("menu")
			print("LANG_FEED %d problems in %d languages" % [lf_problems, lf_langs.size()])
		"lang_ads":
			# v1.1.7's "Open 4 Hours Faster With Ad" (the XP chest) and the package page's advert button in every language
			var la_langs := Loc.codes()
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--langs="):
					la_langs = Array(arg.substr(8).split(","))
			var la_problems := 0
			var la_keep: Dictionary = Game.progress.duplicate(true)
			var la_stand = Game.settings.get("ad_standins")
			Game.set_s("ad_standins", true)
			Game.progress = Game.fresh_progress()
			Game.add_xp(XP.total_for(30))
			Game.progress["chest_from"] = Game.now() - 600
			Game.progress["chest_at"] = Game.now() - 600 + XP.CHEST_WAIT
			Game.progress["packages"] = [30]
			Game.progress["pk_time"] = {"30": Game.now() - 60}
			for code in la_langs:
				Loc.set_language(code)
				for page in ["chest", "packages", "pk1", "pk3", "pk4", "pk5"]:
					# pk1..pk5: the package of that rarity in front, so each package's (translated) name is checked
					if page.begins_with("pk"):
						var lv: int = [0, 1, 27, 53, 79, 105][int(page.substr(2))]
						Game.progress["packages"] = [lv]
						Game.progress["pk_time"] = {str(lv): Game.now() - 60}
					_stack.clear()
					go("chest" if page == "chest" else "packages")
					await _wait(0.8)
					var ab: Button = _screen.find_child("ChestAdButton" if page == "chest" else "PackageAdButton", true, false)
					if page.begins_with("pk"):
						var pr := int(page.substr(2))
						var t_ok := cbtn_text_on(_screen, L.t(PackageView.NAMES[pr]))
						if not t_ok:
							la_problems += 1
							print("  PACKAGE NAME NOT SHOWN TRANSLATED [%s/%s] %s" % [code, page, L.t(PackageView.NAMES[pr])])
						la_problems += _audit_text(code, "ad_" + page)
						if code in ["de", "pl", "ta", "ja"]:
							await _shot(dir, "lang_%s_%s" % [code, page])
						continue
					la_problems += _audit_text(code, "ad_" + page)
					# (the chest's button is set already translated; the package page's is translated by the engine as drawn)
					var want_txt := L.t("Open 4 Hours Faster With Ad") if page == "chest" else "Watch an ad to open it now"
					var ok_btn := ab != null and ab.visible and ab.text == want_txt and get_viewport().get_visible_rect().encloses(ab.get_global_rect())
					if not ok_btn:
						la_problems += 1
						print("  AD BUTTON MISSING / OFF SCREEN [%s/%s] %s" % [code, page, ab.get_global_rect() if ab else "none"])
					if code in ["en", "de", "ta", "ar"]:
						await _shot(dir, "lang_%s_ad_%s" % [code, page])
			Game.progress = la_keep
			if la_stand == null:
				Game.settings.erase("ad_standins")
			else:
				Game.set_s("ad_standins", la_stand)
			Loc.set_language("auto")
			_stack.clear()
			go("menu")
			print("LANG_ADS %s: %d problems in %d languages" % ["PASS" if la_problems == 0 else "FAIL", la_problems, la_langs.size()])
		"cueballs":
			# the stick rises over a ball in its way, keeps the player's own height, and refuses spin into a ball
			var qbad: Array = []
			var qchk := func(label: String, good: bool, detail := "") -> void:
				if not good:
					qbad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			Game.set_s("ar_mode", "studio")
			Game.set_s("control_scheme", "ghost_target")
			start_match({"mode": "practice"})
			await _wait(1.4)
			if game.state == PoolGame.State.BALL_IN_HAND:
				game.confirm_cue_placement()      # (Play in place starts the break by placing the cue ball, 22 Nov)
				await _wait(0.3)
			var gs: PoolSim = game.sim
			var ci: int = game.cue_index()
			# the cue ball in the open; one ball 13 cm behind it on the line the stick lies along now, the rest far off
			var ctl = game.control
			var yaw0: float = ctl.yaw
			var cpos := Vector2(0.3, 0.05)
			gs.pos[ci] = cpos
			var placed := 0
			var blocker := -1
			for bi in gs.n:
				if bi == ci:
					continue
				if placed == 0:
					blocker = bi
				gs.pos[bi] = Vector2(0.95 + 0.06 * (placed % 4), -0.4 + 0.06 * int(placed / 4))
				placed += 1
			for bi in gs.n:
				game.views[bi].place(gs.pos[bi])
			ctl.elevation = 0.0
			ctl.offset = Vector2.ZERO
			await _wait(0.6)
			# the aim settles for the new cue ball spot; then the blocker goes behind it, on the stick's line
			yaw0 = ctl.yaw
			gs.pos[blocker] = cpos - Vector2(cos(yaw0), sin(yaw0)) * 0.13
			game.views[blocker].place(gs.pos[blocker])
			await _wait(0.5)
			print("    aim %.3f -> %.3f" % [yaw0, ctl.yaw])
			yaw0 = ctl.yaw
			var e_over: float = game.cue_elevation()
			var el_sl = hud.get("_elev")
			qchk.call("a ball behind the cue ball: the stick rises over it", e_over > 8.0 and game.cue_on_ball(yaw0, Vector2.ZERO) and el_sl.on_ball, "%.1f deg" % e_over)
			qchk.call("... and is never inside it", gs.balls_gap(gs.pos[ci], yaw0, Vector2.ZERO, e_over) >= 0.0, "%.1f mm" % (gs.balls_gap(gs.pos[ci], yaw0, Vector2.ZERO, e_over) * 1000.0))
			await _shot(dir, "cue_over_ball")
			var yaw_clear := yaw0 + PI * 0.5            # a quarter of the way round the cue ball: nothing behind
			var e_clear: float = maxf(ctl.elevation, game.min_elevation(yaw_clear, ctl.offset))
			qchk.call("circling round to a clear spot: the stick comes back down", e_clear < 4.0 and not game.cue_on_ball(yaw_clear, Vector2.ZERO), "%.1f deg" % e_clear)
			# the player raises the stick above the lift: that height is theirs and is kept everywhere
			el_sl.changed.emit(25.0)
			el_sl.set_value(25.0)
			await _wait(0.3)
			var e_up: float = game.cue_elevation()
			var e_up_clear: float = maxf(ctl.elevation, game.min_elevation(yaw_clear, ctl.offset))
			qchk.call("raised to 25 deg over the ball, then circled to a clear spot: still 25 deg", is_equal_approx(e_up, 25.0) and is_equal_approx(e_up_clear, 25.0), "%.1f / %.1f" % [e_up, e_up_clear])
			el_sl.set_value(0.0)
			ctl.elevation = 0.0
			await _wait(0.3)
			# spin: a lower tip at this height would put the stick into the ball -> refused; a higher one is fine
			var sp = hud.get("_spin")
			sp.set_spin(Vector2(0, -0.45))
			sp.changed.emit(Vector2(0, -0.45))
			await _wait(0.2)
			qchk.call("moving the tip low (draw) would push the stick into the ball: refused, the pad goes back", ctl.offset == Vector2.ZERO and sp.offset == Vector2.ZERO, str(ctl.offset))
			sp.set_spin(Vector2(0, 0.4))
			sp.changed.emit(Vector2(0, 0.4))
			await _wait(0.2)
			qchk.call("moving the tip high clears: allowed", ctl.offset == Vector2(0, 0.4))
			await _shot(dir, "cue_over_ball_top")
			# with more height first, the low tip clears and is allowed
			el_sl.set_value(40.0)
			el_sl.changed.emit(40.0)
			sp.set_spin(Vector2(0, -0.45))
			sp.changed.emit(Vector2(0, -0.45))
			await _wait(0.2)
			qchk.call("raised to 40 deg first: now the low tip clears and is allowed", ctl.offset == Vector2(0, -0.45))
			# the developer switch off: the stick ignores balls again
			Game.set_s("cue_over_balls", false)
			el_sl.set_value(0.0)
			ctl.elevation = 0.0
			ctl.offset = Vector2.ZERO
			await _wait(0.3)
			qchk.call("developer switch off: the stick lies flat through the ball, as before", game.cue_elevation() < 4.0, "%.1f deg" % game.cue_elevation())
			Game.set_s("cue_over_balls", true)
			_end_match()
			Game.set_s("control_scheme", "slingshot")
			go("menu")
			print("CUEBALLS %s %s" % ["PASS" if qbad.is_empty() else "FAIL", str(qbad)])
		"chest":
			# the XP chest, the package waits, the rewarded-advert offers and the advert after every score screen
			var cbad: Array = []
			var cchk := func(label: String, good: bool, detail := "") -> void:
				if not good:
					cbad.append(label)
				print("  %s  %s  %s" % ["ok  " if good else "FAIL", label, detail])
			var c_keep: Dictionary = Game.progress.duplicate(true)
			var c_all = Game.settings.get("unlock_all")
			Game.set_s("ar_mode", "studio")
			Game.set_s("ad_standins", false)      # starts as a player has it: adverts off, no stand-ins
			Game.progress = Game.fresh_progress()
			Game.add_xp(XP.total_for(9) + 80)       # the chest's half level (50 XP) passes level 10
			Game.progress["pk_time"] = {}
			Game.progress_changed.emit()
			var ad_continue := func() -> bool:
				for k in 60:
					await _wait(0.1)
					for bn in Ads.find_children("*", "Button", true, false):
						if (bn as Button).text == L.t("Continue") and not (bn as Button).disabled and (bn as Control).is_visible_in_tree():
							(bn as Button).pressed.emit()
							return true
				return false
			var cbtn := func(where: Node, txt: String) -> Button:
				for bn in where.find_children("*", "Button", true, false):
					if (bn as Button).text == txt and (bn as Control).is_visible_in_tree():
						return bn
				return null
			# ---- the menu: a new player's chest is ready
			_stack.clear()
			go("menu")
			await _wait(1.6)
			var cb: Control = _screen.find_child("XpChest", true, false)
			var ct: Label = _screen.find_child("ChestTime", true, false)
			cchk.call("menu: the XP chest sits in the corner and is ready for a new player", cb != null and ct != null and ct.text == L.t("Ready!") and _screen.find_child("DailyGift", true, false) == null)
			await _shot(dir, "ch_menu_ready")
			# ---- its page; open it
			go("chest")
			await _wait(1.2)
			cchk.call("chest page: ready, +%d XP named, no advert button" % Game.chest_xp(), (_screen.find_child("OpenChest", true, false) as Control).visible and not (_screen.find_child("ChestAdButton", true, false) as Control).visible)
			await _shot(dir, "ch_page_ready")
			var cx0 := Game.xp()
			var c_amount := Game.chest_xp()
			_screen.call("_open")
			await _wait(0.75)
			await _shot(dir, "ch_opening")
			await _wait(1.0)
			var rev: Node = null
			for n in _screen.find_children("*", "", true, false):
				if n is RewardScreens.XpReveal:
					rev = n
			cchk.call("opening -> the reward card: +%d XP (half of level 9's %d), the XP is banked, the next chest is 6 hours away" % [c_amount, XP.need(9)], rev != null and c_amount == 50 and Game.xp() == cx0 + c_amount and Game.chest_left() > XP.CHEST_WAIT - 60,
				"%d -> %d, %s" % [cx0, Game.xp(), XP.clock(Game.chest_left())])
			await _wait(1.2)
			var lvup: Label = rev.find_child("ChestLevelUp", true, false) if rev else null
			cchk.call("... the bar fills over the next level and LEVEL UP shows (with its package)", lvup != null and lvup.modulate.a > 0.9 and Game.level() == 10 and 10 in Game.packages(), lvup.text if lvup else "")
			await _shot(dir, "ch_reveal")
			(cbtn.call(rev, L.t("Done")) as Button).pressed.emit()
			await _wait(1.0)
			# ---- waiting; with adverts off there is no advert offer, only the time
			cchk.call("waiting, adverts off: the time is shown and no advert is offered", not (_screen.find_child("OpenChest", true, false) as Control).visible
				and not (_screen.find_child("ChestAdButton", true, false) as Control).visible and (_screen.find_child("ChestStatus", true, false) as Label).text.begins_with(L.t("Ready in %s").get_slice("%s", 0)))
			# ---- with the advert stand-ins (what players will see once adverts are on)
			Game.set_s("ad_standins", true)
			Game.clock_shift = 3600
			_screen.call("_refresh")
			await _wait(0.4)
			var adb: Button = _screen.find_child("ChestAdButton", true, false)
			cchk.call("an hour later: the button 'Open 4 Hours Faster With Ad' is offered (5 hours left)", adb.visible and adb.text == L.t("Open 4 Hours Faster With Ad")
				and Game.chest_left() > 5 * 3600 - 300, adb.text)
			await _shot(dir, "ch_page_waiting")
			# the player closes the advert early: no reward
			_screen.call("_watch")
			await _wait(0.5)
			await _shot(dir, "ch_ad_standin")
			var quit_b: Button = cbtn.call(Ads, L.t("Close without the reward"))
			cchk.call("the rewarded stand-in can be closed early", quit_b != null)
			quit_b.pressed.emit()
			await _wait(0.4)
			cchk.call("... closed early: nothing changes (about 5 hours left, still offered)", Game.chest_left() > 5 * 3600 - 300 and Game.chest_left() <= 5 * 3600 and Game.can_cut_chest(), XP.clock(Game.chest_left()))
			# watched to the end: 4 hours sooner, ready 2 hours after opening (about 1 hour left), once per wait
			_screen.call("_watch")
			await ad_continue.call()
			await _wait(0.5)
			cchk.call("... watched: 4 hours sooner, ready 2 hours after it was opened (about 1 hour left), no second offer",
				int(Game.progress["chest_at"]) == int(Game.progress["chest_from"]) + XP.CHEST_WAIT_AD and Game.chest_left() > 0 and not (_screen.find_child("ChestAdButton", true, false) as Control).visible, XP.clock(Game.chest_left()))
			# the advert that opens it at once (2 hours after the last opening have passed): afterwards "Open XP chest",
			# and the player opens it and sees it open (Randy, 22 Nov)
			var keep_ch := [Game.progress.get("chest_at"), Game.progress.get("chest_from"), Game.progress.get("chest_cut")]
			Game.progress["chest_from"] = Game.now() - XP.CHEST_WAIT_AD - 120
			Game.progress["chest_at"] = int(Game.progress["chest_from"]) + XP.CHEST_WAIT
			Game.progress["chest_cut"] = false
			_screen.call("_refresh")
			await _wait(0.3)
			cchk.call("2 hours after opening: the button says 'Watch an ad to open it now'", adb.visible and adb.text == L.t("Watch an ad to open it now"), adb.text)
			var xp_before := Game.xp()
			_screen.call("_watch")
			await ad_continue.call()
			await _wait(0.6)
			var och: Button = _screen.find_child("OpenChest", true, false)
			cchk.call("... watched: 'Open XP chest' offered, the chest not opened by itself (no XP yet)", och.visible and not och.disabled and Game.chest_ready() and Game.xp() == xp_before and not adb.visible)
			await _shot(dir, "ch_chest_after_ad")
			och.pressed.emit()
			await _wait(1.2)
			await _shot(dir, "ch_chest_opening")
			await _wait(1.6)
			var xr: Node = null
			for n in _screen.find_children("*", "", true, false):
				if n is RewardScreens.XpReveal:
					xr = n
			cchk.call("... Open XP chest: the opening, then the XP", xr != null and Game.xp() > xp_before)
			if xr:
				xr.closed.emit()
				xr.queue_free()
			await _wait(0.4)
			Game.progress["chest_at"] = keep_ch[0]
			Game.progress["chest_from"] = keep_ch[1]
			Game.progress["chest_cut"] = keep_ch[2]
			back()
			await _wait(0.8)
			var ct2: Label = _screen.find_child("ChestTime", true, false)
			cchk.call("menu: the chest keeps still and counts down", ct2 != null and ct2.text.length() >= 4 and ct2.text.contains(":") and ct2.text != L.t("Ready!") and Game.chest_left() < 3600, ct2.text if ct2 else "")
			# ---- packages: waiting, then the advert offer
			Game.progress["packages"] = [10]                                          # only the one just earned
			(Game.progress["pk_time"] as Dictionary)["10"] = Game.now() - 60        # a minute ago
			go("packages")
			await _wait(1.2)
			var pw: Label = _screen.find_child("UnlockTime", true, false)
			var pab: Button = _screen.find_child("PackageAdButton", true, false)
			cchk.call("packages: a common package earned a minute ago unlocks by itself in 29 minutes; the advert opens it now",
				pw.text.begins_with(L.t("Unlocks by itself in %s").get_slice("%s", 0) + "2") and Game.package_left(10) > 1500 and pab.visible and pab.text == L.t("Watch an ad to open it now") and cbtn.call(_screen, L.t("Open package")) == null, pw.text)
			await _shot(dir, "ch_packages_waiting")
			_screen.call("_open", false, true)
			await ad_continue.call()
			await _wait(0.8)
			# (Randy, 22 Nov: after the advert the button says Open and the player sees it open)
			var ob: Button = cbtn.call(_screen, L.t("Open package"))
			var early := false
			for n in _screen.find_children("*", "", true, false):
				if n is RewardScreens.Reveal:
					early = true
			cchk.call("... after the advert it is unlocked: 'Open package' offered, not opened by itself, no advert button",
				ob != null and ob.visible and not ob.disabled and not early and Game.packages() == [10] and Game.packages_ready() == 1
				and not (_screen.find_child("PackageAdButton", true, false) as Control).visible)
			await _shot(dir, "ch_packages_after_ad")
			if ob:
				ob.pressed.emit()
			await _wait(1.0)
			await _shot(dir, "ch_packages_opening")
			await _wait(1.4)
			var prev: Node = null
			for n in _screen.find_children("*", "", true, false):
				if n is RewardScreens.Reveal:
					prev = n
			cchk.call("... Open package: the opening, then the reward", prev != null and Game.packages().is_empty())
			if prev:
				prev.closed.emit(false)
				prev.queue_free()
			await _wait(0.5)
			Game.set_s("ad_standins", false)
			# ---- Practice: a cleared rack is a natural break, and the advert follows its screen
			Game.set_s("ad_standins", true)
			start_match({"mode": "practice"})
			await _wait(1.2)
			for bi in game.sim.pos.size():
				if bi != game.cue_index():
					game.sim.st[bi] = PoolSim.ST_POCKETED
			game.call("_resolve_practice")
			await _wait(1.4)
			cchk.call("Practice: the last ball down -> the rack-cleared screen", _results is Overlays.RackCleared and game.state == PoolGame.State.OVER)
			await _shot(dir, "ch_rack_cleared")
			(cbtn.call(_results, L.t("Rack again")) as Button).pressed.emit()
			await _wait(0.6)
			var ad_up := Ads.find_children("*", "Button", true, false).size() > 0
			cchk.call("Rack again -> the between-matches advert first", ad_up)
			await ad_continue.call()
			await _wait(1.0)
			var on_table := 0
			for bi in game.sim.pos.size():
				if game.sim.st[bi] != PoolSim.ST_POCKETED:
					on_table += 1
			cchk.call("... then a fresh rack and the cue is live", _results == null and on_table == 16 and game.state == PoolGame.State.AIM, "%d balls" % on_table)
			_end_match()
			# ---- a versus match: the advert follows its score screen too
			start_match({"mode": "versus", "vs_ai": true})
			await _wait(1.0)
			game.call("_finish", 0, "Sank the 8!")
			await _wait(1.6)
			cchk.call("VS CPU: the score screen comes up and an advert is due", _results is Overlays.Results and _ad_due)
			# closing the game now must drop that advert: nothing about it goes into the save, so the next launch
			# cannot open with one (an advert at app launch is against the store rules)
			var ad_keys: Array = []
			for d in [Game.settings, Game.progress]:
				for k in (d as Dictionary).keys():
					var ks := str(k)
					if (ks.begins_with("ad_") or "advert" in ks) and not (ks in ["ad_standins", "ad_sample"]):     # (developer settings)
						ad_keys.append(ks)
			cchk.call("... closing the game here skips that advert: nothing about it is saved", ad_keys.is_empty(), ", ".join(ad_keys))
			after_results("menu")
			await _wait(0.5)
			cchk.call("... leaving it plays the advert first", Ads.find_children("*", "Button", true, false).size() > 0)
			await ad_continue.call()
			await _wait(0.8)
			cchk.call("... then the menu", game == null and _screen is MenuScreens.MainMenu)
			Game.set_s("ad_standins", false)
			Game.clock_shift = 0
			Game.progress = c_keep
			if c_all == null:
				Game.settings.erase("unlock_all")
			else:
				Game.settings["unlock_all"] = c_all
			Game.progress_changed.emit()
			_stack.clear()
			go("menu")
			print("CHEST %s %s" % ["PASS" if cbad.is_empty() else "FAIL", str(cbad)])
		"rewards":
			# levels, gear and packages: the menu, Choose Gear, the package page, an opening, the score screen
			var keep_prog: Dictionary = Game.progress.duplicate(true)
			var keep_gear := {}
			for gk in Game.GEAR_KEYS.values():
				keep_gear[gk] = Game.get_s(gk)
			Game.set_s("ar_mode", "studio")
			Game.progress = {"xp": XP.total_for(5) + 60, "owned": ["cue:cue_walnut", "cue:cue_sword_a", "cue:cue_skull_a", "table:midnight", "table:walnut", "balls:tournament", "balls:marble", "scene:desert"],
				"packages": [5, 27, 53, 79, 105], "pk_time": {}, "chest_at": 0, "chest_from": 0, "chest_cut": false, "matches": 0, "curve": 2}
			Game.set_s("cue_skin", "cue_sword_a")
			Game.set_s("table_style", "walnut")
			Game.set_s("ball_set", "marble")
			Game.progress_changed.emit()
			_stack.clear()
			go("menu")
			await _wait(1.6)
			await _shot(dir, "rw_menu")
			go("gear")
			await _wait(0.8)
			await _shot(dir, "rw_gear_cue")
			for gkind in ["table", "balls", "scene"]:
				_screen.set("kind", gkind)
				_screen.call("_fill")
				await _wait(0.5)
				await _shot(dir, "rw_gear_" + gkind)
			back()
			go("packages")
			await _wait(1.4)
			await _shot(dir, "rw_packages")
			_screen.call("_open", false, false)
			await _wait(0.75)
			await _shot(dir, "rw_opening")
			await _wait(1.3)
			await _shot(dir, "rw_reveal")
			for n in _screen.find_children("*", "", true, false):
				if n is RewardScreens.Reveal:
					n.closed.emit(false)
					n.queue_free()
			await _wait(0.6)
			# the last package (the vault)
			Game.progress["packages"] = [105]
			_screen.call("_refresh")
			await _wait(1.0)
			await _shot(dir, "rw_vault")
			_screen.call("_open", false, false)
			await _wait(0.8)
			await _shot(dir, "rw_vault_opening")
			await _wait(1.3)
			for n in _screen.find_children("*", "", true, false):
				if n is RewardScreens.Reveal:
					n.closed.emit(false)
					n.queue_free()
			await _wait(0.4)
			back()
			# the score screen of a won match against the CPU that takes the player up two levels
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
			await _wait(0.8)
			var tk := XP.Tracker.new()
			for i in 3:
				tk.shot(1)
				tk.shot(1)
				tk.turn_over()
			tk.shot(2)
			tk.shot(0, true)
			tk.won = true
			var xs: Dictionary = tk.summary("cpu")
			var x_from := XP.total_for(6) - 40
			_results = Overlays.Results.new(self, {"mode": "versus", "winner": 0, "winner_name": "Player 1", "reason": "Sank the 8!", "shots": 19, "vs_ai": true, "ai_level": 1,
				"xp": xs, "gain": {"from": 5, "to": 7, "xp_from": x_from, "xp_to": x_from + 40 + XP.need(6) + 30}})
			Game.progress["packages"] = range(6, 33)   # 27 waiting: the longest the button text gets in normal play
			overlay_host.add_child(_results)
			await _wait(2.2)
			await _shot(dir, "rw_results_mid")
			await _wait(3.4)
			await _shot(dir, "rw_results")
			_results.queue_free()
			_results = null
			_end_match()
			# the advert stand-in (adverts are off; the stand-in only shows with the developer switch)
			Game.set_s("ad_standins", true)
			var ad_done := [false]
			Ads.show("after_match", func(): ad_done[0] = true)
			await _wait(0.6)
			await _shot(dir, "rw_ad")
			await _wait(3.2)
			for n in Ads.find_children("*", "Button", true, false):
				(n as Button).pressed.emit()
			await _wait(0.3)
			print("AD STAND-IN %s" % ("PASS" if ad_done[0] else "FAIL"))
			Game.set_s("ad_standins", false)
			Game.progress = keep_prog
			for gk in keep_gear.keys():
				Game.set_s(gk, keep_gear[gk])
			Game.progress_changed.emit()
			Game.set_s("ar_mode", "auto")
			_stack.clear()
			go("menu")
		"assets":
			await _asset_shots(dir)
		"icons":
			# the reward pictures for the Choose Gear page: one square shot per item (run in a small square window,
			# see tools/bake_icons.sh).  --kind=cues|tables|balls|scenes  [--ids=a,b]
			Game.set_s("ar_mode", "studio")
			var ik := "cues"
			var only_i := ""
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--kind="):
					ik = arg.substr(7)
				if arg.begins_with("--ids="):
					only_i = arg.substr(6)
			var skey: String = {"cues": "cue_skin", "tables": "table_style", "balls": "ball_set", "scenes": "scene"}[ik]
			var ilist: Array = {"cues": Catalog.CUES, "tables": Catalog.TABLES, "balls": Catalog.BALLS, "scenes": Catalog.SCENES}[ik]
			var keep_i: String = Game.get_s(skey)
			var icon_cue: CueView = null
			var keep_sf: String = Game.get_s("surface")
			if ik == "tables" or ik == "scenes":
				Game.set_s("surface", "floor")
			var keep_tbl: String = Game.get_s("table_style")
			var keep_scene: String = Game.get_s("scene")
			if ik == "cues" or ik == "balls":
				Game.set_s("table_style", "slate")     # a dark, neutral cloth shows every colour off
				# (1 Dec 2026) and always the same world's light: the player's own scene tinted a whole sheet (Synth
				# Horizon turned every cue's cloth purple)
				Game.set_s("scene", "orbit")
			if ik != "balls":
				start_match({"mode": "practice"})
				await _wait(0.5)
			for e in ilist:
				if only_i != "" and not (str(e["id"]) in only_i.split(",")):
					continue
				Game.set_s(skey, e["id"])
				if ik == "balls":
					start_match({"mode": "practice"})
				await _wait(0.4)
				hud.visible = false
				stage.set("_manual", true)
				match ik:
					"cues":
						# its own cue laid along the lit cloth, seen from just behind the butt
						for v in game.views:
							v.visible = false
						game.process_mode = Node.PROCESS_MODE_DISABLED    # or it keeps showing its own cue
						game.cue_view.visible = false
						(stage.get("_key_light") as Light3D).light_energy = 2.3
						if icon_cue == null:
							icon_cue = CueView.new()
							stage.table_root.add_child(icon_cue)
						icon_cue.set_skin(str(e["id"]))
						icon_cue.aim(Vector2(0.86, 0.1), 0.12, 2.5, Vector2.ZERO, 0.0)
						icon_cue.set_process(false)
						var cx2: Transform3D = icon_cue.global_transform
						var d2 := -cx2.basis.z.normalized()
						var off2 := (Vector3(-d2.z, 0.0, d2.x) * 0.62 - d2 * 0.78).normalized()
						stage.set("_want_target", cx2 * Vector3(0.0, 0.0, 1.35))
						stage.set("_want_dist", 0.235)
						stage.set("_want_pitch", deg_to_rad(40.0))
						stage.set("_want_yaw", atan2(off2.x, off2.z))
					"balls":
						var mid2 := Vector3.ZERO
						var cnt2 := 0
						for i in game.sim.n:
							if i != game.cue_index():
								mid2 += game.views[i].position
								cnt2 += 1
						mid2 /= float(cnt2)
						game.views[game.cue_index()].position = mid2 + Vector3(-0.2, 0.0, 0.0)
						game.process_mode = Node.PROCESS_MODE_DISABLED
						game.cue_view.visible = false
						(stage.get("_key_light") as Light3D).light_energy = 2.6
						stage.set("_want_target", stage.table_root.to_global(mid2 + Vector3(-0.02, 0.0, 0.0)))
						stage.set("_want_dist", 0.29)
						stage.set("_want_pitch", deg_to_rad(36.0))
						stage.set("_want_yaw", 0.55)
					"tables":
						game.cue_view.visible = false
						# more light than a match has, so dark frames and legs show in a small picture
						(stage.get("_sun") as Light3D).light_energy = 2.4
						for we in stage.find_children("*", "WorldEnvironment", true, false):
							(we as WorldEnvironment).environment.ambient_light_energy = 2.2
						var tv := [0.0, 2.3, 30.0]
						for arg in OS.get_cmdline_user_args():
							if arg.begins_with("--tv="):
								var parts := arg.substr(5).split(",")
								tv = [float(parts[0]), float(parts[1]), float(parts[2])]
						stage.set("_want_target", stage.table_root.global_position + Vector3(0, tv[0], 0))
						stage.set("_want_dist", tv[1])
						stage.set("_want_pitch", deg_to_rad(tv[2]))
						stage.set("_want_yaw", 0.62)
					"scenes":
						game.cue_view.visible = false
						stage.set("_want_target", stage.table_root.global_position + Vector3(0, 0.35, 0))
						stage.set("_want_dist", 3.3)
						stage.set("_want_pitch", deg_to_rad(9.0))
						stage.set("_want_yaw", -PI / 2.0 + 0.4)
				await _wait(1.8 if ik != "scenes" else 2.4)
				for settle in 14:      # a slow frame (a new table being built) must not leave the camera half-way
					await get_tree().process_frame
				await _shot(dir, "icon_%s_%s" % [ik, str(e["id"])])
				if ik == "balls":
					_end_match()
			if icon_cue:
				icon_cue.queue_free()
			stage.reset_manual()
			Game.set_s(skey, keep_i)
			Game.set_s("surface", keep_sf)
			Game.set_s("table_style", keep_tbl)
			Game.set_s("scene", keep_scene)
			Game.set_s("ar_mode", "auto")
			if game:
				_end_match()
			stage.apply_scene(Game.scene_style())
		"tables":
			# every table style, whole table with its legs (--table=id,id picks some; --play = from the player's view)
			Game.set_s("ar_mode", "studio")
			var keep_t: String = Game.get_s("table_style")
			var keep_surface: String = Game.get_s("surface")
			Game.set_s("surface", "floor")
			var only_t := ""
			var play_view := false
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--table="):
					only_t = arg.substr(8)
				if arg == "--play":
					play_view = true
			start_match({"mode": "practice"})
			await _wait(0.6)
			hud.visible = false
			game.cue_view.visible = false
			for e in Catalog.TABLES:
				if only_t != "" and not (str(e["id"]) in only_t.split(",")):
					continue
				Game.set_s("table_style", e["id"])
				await _wait(0.4)
				stage.set("_manual", true)
				stage.set("_want_target", stage.table_root.global_position + Vector3(0, -0.2 if not play_view else 0.0, 0))
				stage.set("_want_dist", 2.3 if play_view else 3.3)
				stage.set("_want_pitch", deg_to_rad(40.0 if play_view else 17.0))
				stage.set("_want_yaw", 0.0 if play_view else 0.62)
				await _wait(2.2)
				await _shot(dir, "table_" + str(e["id"]) + ("_play" if play_view else ""))
			stage.reset_manual()
			Game.set_s("table_style", keep_t)
			Game.set_s("surface", keep_surface)
			Game.set_s("ar_mode", "auto")
			_end_match()
		"cues":
			# every cue, close on the butt (--cue=id,id picks some; --close = tighter on the last 20 cm)
			Game.set_s("ar_mode", "studio")
			var keep_cue: String = Game.get_s("cue_skin")
			var only_cue := ""
			var close := false
			var aim_view := false      # --aimview: what the player sees while aiming (does the cue get in the way?)
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--cue="):
					only_cue = arg.substr(6)
				if arg == "--close":
					close = true
				if arg == "--aimview":
					aim_view = true
			start_match({"mode": "practice"})
			await _wait(0.6)
			hud.visible = false
			stage.set("_manual", true)
			# --test: the ten cues designed on 12 Nov
			for e in (Catalog.CUES.filter(func(e): return str(e.get("model", "")) in Cues.SHAPES_116) if "--test" in OS.get_cmdline_user_args() else Catalog.CUES):
				var hit := only_cue == ""
				for want in only_cue.split(",", false):
					if str(e["id"]).contains(want):
						hit = true
				if not hit:
					continue
				Game.set_s("cue_skin", e["id"])
				await _wait(0.3)
				if aim_view:
					stage.reset_manual()
					stage.set_view(Stage.View.AIM)
					hud.visible = true
					await _wait(2.0)
					await _shot(dir, "cue_" + str(e["id"]).trim_prefix("cue_") + "_aim")
					continue
				var cx: Transform3D = game.cue_view.global_transform
				var d := -cx.basis.z.normalized()
				var perp := Vector3(-d.z, 0.0, d.x)
				var off := (perp * 0.75 - d * 0.66).normalized()
				stage.set("_want_target", cx * Vector3(0.0, 0.0, 1.34 if close else 1.14))
				stage.set("_want_dist", 0.3 if close else 0.62)
				stage.set("_want_pitch", deg_to_rad(24.0))
				stage.set("_want_yaw", atan2(off.x, off.z))
				await _wait(2.0)
				await _shot(dir, "cue_" + str(e["id"]).trim_prefix("cue_") + ("_close" if close else ""))
			stage.reset_manual()
			Game.set_s("cue_skin", keep_cue)
			Game.set_s("ar_mode", "auto")
			_end_match()
		"cuepicks":
			# 1 Dec 2026: the candidate cues (Cues.LIST entries with a "table"), each on the table it was made for in a
			# world that suits it: close on the butt, and wider with the table. --cue=id,id picks some.
			var only_c := ""
			for arg in OS.get_cmdline_user_args():
				if arg.begins_with("--cue="):
					only_c = arg.substr(6)
			var keep_g := {"cue_skin": Game.get_s("cue_skin"), "table_style": Game.get_s("table_style"), "scene": Game.get_s("scene"), "ar_mode": Game.get_s("ar_mode")}
			Game.set_s("ar_mode", "studio")
			for e in Catalog.CUES + Cues.CANDIDATES:
				if not e.has("table"):
					continue
				var hit := only_c == ""
				for want in only_c.split(",", false):
					if str(e["id"]).contains(want):
						hit = true
				if not hit:
					continue
				_end_match()
				Game.set_s("table_style", str(e["table"]))
				Game.set_s("scene", str(PICK_SCENE.get(str(e["table"]), "orbit")))
				Game.set_s("cue_skin", str(e["id"]))
				start_match({"mode": "practice"})
				await _wait(1.2)
				hud.visible = false
				stage.set("_manual", true)
				var cx: Transform3D = game.cue_view.global_transform
				var d := -cx.basis.z.normalized()
				var perp := Vector3(-d.z, 0.0, d.x)
				for view in [["close", 1.395, 0.19, 18.0, 0.95, -0.3], ["wide", 1.02, 0.9, 24.0, 0.9, -0.45]]:
					var off := (perp * float(view[4]) + d * float(view[5])).normalized()
					stage.set("_want_target", cx * Vector3(0.0, 0.0, float(view[1])))
					stage.set("_want_dist", float(view[2]))
					stage.set("_want_pitch", deg_to_rad(float(view[3])))
					stage.set("_want_yaw", atan2(off.x, off.z))
					await _wait(2.2)
					await _shot(dir, str(e["id"]).trim_prefix("cue_x_") + "_" + str(view[0]))
				hud.visible = true
				stage.reset_manual()
			_end_match()
			for k in keep_g.keys():
				Game.set_s(k, keep_g[k])
			print("CUEPICKS done")
		"iconbreak":
			await _icon_breaks(dir)
		"iconsets":
			await _icon_sets(dir)
		"pvp":
			# 1 Dec 2026 (Randy: "give me 10 new in game pvp like screenshots, 5 with aiming, 5 while the opponents aiming.
			# and each with the new 9 table / cue sets. same scenes at the cue demos"): an online-looking match (the stand-in
			# opponent: "8-BALL · ONLINE", both screen names) on each special cue's table in its preview's world, both
			# players holding that cue, the game's buttons showing. aim_1-5: the player lining up a pot (five cameras, the
			# four broken racks); opp_1-5: the opponent's turn (the spectator view and four more), their stick lined up on
			# one of theirs. --cue=id,id picks some; --lays=<json> the broken racks (made and kept there if missing).
			# Files: pvp_<cue>_aim_N.png, pvp_<cue>_opp_N.png
			await _pvp_pictures(dir)
		"match_vs":
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
			await _wait(0.6)
			await _shot(dir, "match_vs_banner")
			await _wait(1.8)
			await _shot(dir, "match_vs")
		"debug":
			open_debug()
			await _wait(0.5)
			await _shot(dir, "debug")
			close_debug()
		"spectate":
			# 30 Nov 2026 (Randy: "please make the view while spectating the opponent a side view of the table, dragging it
			# rotates the table, and pinching together zooms in and pinching out zooms out. this view resets every time the
			# view switches to the view of the opponent ... at the height of a person who is around 5"11 ... the whole table
			# and some edge is visible so when its rotated, at default zoom, the whole table stays visible" + "1 finger to
			# rotate but 2 fingers to zoom, and start the view at the side of the table with the middle of the table
			# centered"): Play in place against the CPU, the CPU's turn held still while the view is checked.
			var res := []
			Game.world_ready = "studio"
			Game.set_s("ar_mode", "studio")
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
			await _wait(3.0)
			game.set_process(false)
			stage.set_view(Stage.View.AIM)
			game.current = 1
			game._start_turn()
			await _wait(2.0)
			var cam: Camera3D = stage.studio_cam
			var vps := get_viewport().get_visible_rect().size
			var corners_in := func() -> bool:
				var half: Vector2 = stage.table_view.outer_size() * 0.5
				for sx in [-1.0, 1.0]:
					for sz in [-1.0, 1.0]:
						var wp: Vector3 = stage.table_root.global_transform * Vector3(sx * half.x, stage.table_view.rail_height, sz * half.y)
						var sp := cam.unproject_position(wp)
						if cam.is_position_behind(wp) or sp.x < 0.0 or sp.y < 0.0 or sp.x > vps.x or sp.y > vps.y:
							return false
				return true
			var mid := cam.unproject_position(stage.table_root.global_position)
			var yaw0: float = stage.get("_want_yaw")
			var side := absf(wrapf(yaw0, -PI, PI)) < 0.01 or absf(absf(wrapf(yaw0, -PI, PI)) - PI) < 0.01
			res.append(["the CPU's turn: the spectator view, from the side of the table (yaw %.2f)" % yaw0, stage.view == Stage.View.SPECTATE and side])
			res.append(["... the eyes at a 5'11\" player's height: %.2f m above the floor" % cam.global_position.y, absf(cam.global_position.y - Stage.SPECTATE_EYE) < 0.03])
			res.append(["... looking down at the middle of the table, in the middle of the screen (%s)" % str(mid), mid.distance_to(vps * 0.5) < vps.y * 0.03
				and cam.global_position.y > stage.table_root.global_position.y])
			res.append(["... the whole table on the screen", corners_in.call()])
			await _shot(dir, "spectate_1_start")
			# turned all the way round at the starting zoom: the whole table stays on the screen
			var all_in := true
			var keep_y: float = stage.get("_want_yaw")
			for k in 24:
				stage.set("_want_yaw", keep_y + k * PI / 12.0)
				stage.call("_snap_orbit")
				all_in = all_in and corners_in.call()
			stage.set("_want_yaw", keep_y)
			stage.call("_snap_orbit")
			res.append(["... turned all the way round (every 15 degrees) at the starting zoom: the whole table stays on the screen", all_in])
			# one finger: turns it
			var t := InputEventScreenTouch.new()
			t.index = 0
			t.position = Vector2(700, 600)
			t.pressed = true
			stage.handle_gesture(t)
			for i in 10:
				var d := InputEventScreenDrag.new()
				d.index = 0
				d.position = Vector2(700 + 30 * (i + 1), 600)
				stage.handle_gesture(d)
			t.pressed = false
			t.position = Vector2(1000, 600)
			stage.handle_gesture(t)
			var yaw1: float = stage.get("_want_yaw")
			res.append(["one finger dragged 300 px: the view turns round the table (%.2f rad)" % (yaw1 - keep_y), absf((yaw1 - keep_y) + 1.8) < 0.01
				and absf(float(stage.get("_want_dist")) - float(stage.get("_spec_dist"))) < 0.001])
			await _wait(1.5)
			res.append(["... the middle of the table still in the middle of the screen, the whole table on it", cam.unproject_position(stage.table_root.global_position).distance_to(vps * 0.5) < vps.y * 0.03
				and corners_in.call()])
			await _shot(dir, "spectate_2_turned")
			# two fingers pinched together: zooms in; apart: zooms out
			var d0: float = stage.get("_want_dist")
			var pinch := func(a0: Vector2, b0: Vector2, a1: Vector2, b1: Vector2) -> void:
				for pair in [[0, a0], [1, b0]]:
					var tt := InputEventScreenTouch.new()
					tt.index = pair[0]
					tt.position = pair[1]
					tt.pressed = true
					stage.handle_gesture(tt)
				for i in 6:
					var f := (i + 1) / 6.0
					for pair in [[0, a0.lerp(a1, f)], [1, b0.lerp(b1, f)]]:
						var dd := InputEventScreenDrag.new()
						dd.index = pair[0]
						dd.position = pair[1]
						stage.handle_gesture(dd)
				for pair in [[1, b1], [0, a1]]:
					var tu := InputEventScreenTouch.new()
					tu.index = pair[0]
					tu.position = pair[1]
					tu.pressed = false
					stage.handle_gesture(tu)
			pinch.call(Vector2(660, 600), Vector2(1260, 600), Vector2(810, 600), Vector2(1110, 600))
			var d1: float = stage.get("_want_dist")
			res.append(["two fingers pinched together: zoom in (%.2f -> %.2f m)" % [d0, d1], d1 < d0 * 0.6 and absf(float(stage.get("_want_yaw")) - yaw1) < 0.05])
			await _wait(1.5)
			await _shot(dir, "spectate_3_zoomed_in")
			pinch.call(Vector2(860, 600), Vector2(1060, 600), Vector2(560, 600), Vector2(1360, 600))
			var d2: float = stage.get("_want_dist")
			res.append(["two fingers spread apart: zoom out, no further than 1.6 times the start (%.2f m)" % d2, d2 > d1 and d2 <= float(stage.get("_spec_dist")) * Stage.SPECTATE_ZOOM.y + 0.001])
			await _wait(1.5)
			await _shot(dir, "spectate_4_zoomed_out")
			# the player's turn: their own view again; the CPU's next turn: the spectator view from its start again
			game.current = 0
			game._start_turn()
			await _wait(0.5)
			res.append(["the player's turn: their own view again (the aim view; the top view while the cue ball is placed for the break)",
				stage.view == (Stage.View.TOP if game.state == PoolGame.State.BALL_IN_HAND else Stage.View.AIM)])
			await _wait(1.0)
			game.current = 1
			game._start_turn()
			await _wait(0.2)
			var yaw3: float = stage.get("_want_yaw")
			var side3 := absf(wrapf(yaw3, -PI, PI)) < 0.01 or absf(absf(wrapf(yaw3, -PI, PI)) - PI) < 0.01
			res.append(["the CPU's next turn: from the start again (the side, the starting zoom)", stage.view == Stage.View.SPECTATE and side3
				and absf(float(stage.get("_want_dist")) - float(stage.get("_spec_dist"))) < 0.001])
			await _wait(1.5)
			await _shot(dir, "spectate_5_again")
			# 30 Nov 2026: an online match's random scene (the same on both phones), then the player's own again
			var own_sc := str(Game.get_s("scene"))
			var mno := 4711
			while str(Catalog.online_scene(mno)["id"]) == own_sc:
				mno += 1
			var osc := Catalog.online_scene(mno)
			stage.set_match_scene(osc)
			await _wait(0.3)
			var shown_sc := str((stage.get("_scene") as Dictionary).get("id", ""))
			game.set_process(true)
			quit_to("menu")
			await _wait(0.3)
			var back_sc := str((stage.get("_scene") as Dictionary).get("id", ""))
			res.append(["an online match's scene (%s, from the match number) shows, and the player's own (%s) after it" % [osc["id"], own_sc],
				shown_sc == str(osc["id"]) and back_sc == own_sc])
			var all_ok := true
			for r in res:
				all_ok = all_ok and r[1]
				print("  %s  %s" % ["ok  " if r[1] else "FAIL", r[0]])
			print("SPECTATE %s" % ("PASS" if all_ok else "FAIL"))
		"menu_after":
			# 30 Nov 2026 (Randy: "after the match, I don't see any XP chest or gift icons"): a match against the CPU in
			# place, back to the menu: the corner's XP chest and packages show their pictures
			Game.world_ready = "studio"
			Game.set_s("ar_mode", "studio")
			start_match({"mode": "versus", "vs_ai": true, "ai_level": 1})
			await _wait(4.0)
			await _shot(dir, "menu_after_0_match")
			after_results("menu")
			await _wait(3.0)
			await _shot(dir, "menu_after_1_menu")
			for pv in _screen.find_children("*", "PackageView", true, false):
				var vp: SubViewport = pv.get("_vp")
				var drawn := -1
				if vp:
					var img := vp.get_texture().get_image()
					drawn = 0
					for y in range(0, img.get_height(), 8):
						for x in range(0, img.get_width(), 8):
							if img.get_pixel(x, y).a > 0.5:
								drawn += 1
				print("MENUAFTER view %s flat_mode=%d flat=%s vp=%s mode=%s drawn=%d visible=%s rect=%s" % [pv.get_parent().name, PackageView.flat_mode,
					str(pv.get("_flat") != null), str(vp != null), str(vp.render_target_update_mode) if vp else "-", drawn, str(pv.is_visible_in_tree()), str(pv.get_global_rect())])
		"results":
			_results = Overlays.Results.new(self, {"mode": "versus", "winner": 0, "winner_name": "Player 1", "reason": "Sank the 8!", "shots": 23, "vs_ai": true, "ai_level": 2})
			overlay_host.add_child(_results)
			await _wait(1.6)
			await _shot(dir, "results")
			_results.queue_free()
			_results = null
		"top":
			if game:
				stage.set_view(Stage.View.TOP)
				await _wait(1.2)
				await _shot(dir, "top")
		"aim":
			if game:
				stage.set_view(Stage.View.AIM)
				await _wait(1.2)
				await _shot(dir, "aim")
