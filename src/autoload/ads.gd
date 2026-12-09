extends Node
## Adverts. Autoloaded as `Ads`.
##
## LIVE since 8 Dec 2026 (Randy: "make sure everythings good to go, ads are live"; real adverts before the launch).
## Prepared earlier with them switched off (Randy, 10 Nov 2026: "prepare, do NOT switch on yet"). The moments (Randy,
## 11 Nov, checked against the Google Play, AdMob and App Store rules in docs/ADS.md):
##   "after_match"  full-screen advert as the player leaves any score screen (every mode, every match; Practice:
##                  the "rack cleared" screen). Never at the start of a match: Google Play forbids that.
##   "xp_chest"     rewarded, the player's choice: the XP chest is ready 2 hours after it was opened, not 6
##   "package"      rewarded, the player's choice: a package that is still unlocking opens at once
## Rewarded adverts are always offered next to the free way (waiting), with the reward named on the button, and only
## while an advert is ready to play (offer()).
##
## The real adverts come from Google AdMob through the EmeraldAR plugin (Android: AdsBridge.java with the Google Mobile
## Ads SDK + User Messaging Platform; iPhone: emerald_ar.mm with the same SDKs from CocoaPods, after Apple's tracking
## question). The plugin's calls: adsAvailable(), adsInit(test_devices, max_rating, ask_region), adsLoad(moment, unit, rewarded),
## adsShow(moment), adsState() (JSON: init, one load state per moment, the advert on screen).
## Where there is no plugin or no SDK (desktop, the editor, an older build) nothing is shown and the rewarded offers
## stay hidden. With "Show advert stand-ins" on (developer tools) a stand-in screen appears at each moment instead.
## v1.1.15 (Randy, 21 Nov: "create an apk version which lets me preview how the ads will look"): the advert-preview
## build (export feature "adpreview", `tools/build_apk.py --adpreview`) plays sample adverts at each moment, laid out
## the way real ones are (AdSample: an interstitial, and rewarded videos with the reward countdown); Developer tools →
## "Stand-ins look like real adverts" does the same in a test build. A store build never has either.

const ENABLED := true
## The AdMob apps and ad units, per platform (AdMob account emeraldvortexgames@gmail.com, publisher
## pub-8009348886884291; apps "Emerald Online 8 Ball Pool AR", made 8 Dec 2026, one ad unit per moment, named after it).
## An empty app id means Google's test ids below are used (test adverts, no earnings); tools/build_aab.py refuses to
## make a store bundle then. tools/android_gradle/emerald.gradle and ios_plugin/make_preset.py read the app ids here.
const ADMOB := {
	"Android": {"app": "ca-app-pub-8009348886884291~2509238406",
		"after_match": "ca-app-pub-8009348886884291/1255866485",
		"xp_chest": "ca-app-pub-8009348886884291/8942784816",
		"package": "ca-app-pub-8009348886884291/7569993390"},
	"iOS": {"app": "ca-app-pub-8009348886884291~1196156731",
		"after_match": "ca-app-pub-8009348886884291/7749122646",
		"xp_chest": "ca-app-pub-8009348886884291/6256911721",
		"package": "ca-app-pub-8009348886884291/8470856578"},
}
## Google's published test ids (developers.google.com/admob/android/test-ads and /admob/ios/test-ads).
const ADMOB_TEST := {
	"Android": {"app": "ca-app-pub-3940256099942544~3347511713", "after_match": "ca-app-pub-3940256099942544/1033173712",
		"xp_chest": "ca-app-pub-3940256099942544/5224354917", "package": "ca-app-pub-3940256099942544/5224354917"},
	"iOS": {"app": "ca-app-pub-3940256099942544~1458002511", "after_match": "ca-app-pub-3940256099942544/4411468910",
		"xp_chest": "ca-app-pub-3940256099942544/1712485313", "package": "ca-app-pub-3940256099942544/1712485313"},
}
## Phones that always get test adverts, even with the real units (the id the Mobile Ads SDK prints in the phone's log
## the first time it asks for an advert). Tapping real adverts on your own phone can get the AdMob account suspended.
const TEST_DEVICES: Array[String] = []
## The most grown-up adverts allowed (AdMob's ratings G, PG, T, MA): PG, for a game rated Everyone / 4+.
const MAX_RATING := "PG"
## No full-screen advert between matches sooner than this after the last one (a match forfeited at once, a quick
## rematch): one advert per match, never two close together.
const MIN_GAP_MS := 60000
const MOMENTS := ["after_match", "xp_chest", "package"]
const REWARDED := ["xp_chest", "package"]

var _layer: CanvasLayer
var _plugin: Object = null
var _native := false
## The plugin's last adsState(): {"init": "", "consent": ..., "<moment>": "loading" | "loaded" | "failed:..", "show": ..}
var _st := {}
## Per moment: failed loads in a row, and when the next load may start (msec).
var _fails := {}
var _retry := {}
## The advert on screen: {"moment", "done", "skipped", "t"}; empty when none.
var _show := {}
var _last_full := -MIN_GAP_MS
var _poll := 0.0
var _muted_before := false


## The advert-preview build (asked once).
static var PREVIEW_BUILD := OS.has_feature("adpreview")


func _ready() -> void:
	set_process(false)
	if not ENABLED or PREVIEW_BUILD or not OS.get_name() in ["Android", "iOS"]:
		return
	# The Mobile Ads SDK starts once the player is on the main menu (after the first-launch question and the
	# tutorial): the consent form (where the law asks for one) and the iPhone's tracking question come up there, never
	# in the middle of the tutorial or a match, and nothing loads while the game boots.
	# (on the menu for two checks in a row, so not in the moment before the tutorial starts by itself)
	await get_tree().create_timer(3.0).timeout
	var calm := 0
	while calm < 2:
		await get_tree().create_timer(2.0).timeout
		calm = calm + 1 if _can_start() else 0
	if not Engine.has_singleton("EmeraldAR"):
		print("[ads] no EmeraldAR plugin: no adverts")
		return
	_plugin = Engine.get_singleton("EmeraldAR")
	# (called, not looked up with has_method: Android's plugin doesn't list its methods; an older build answers null)
	_native = Net.yes(_plugin.call("adsAvailable"))
	if not _native:
		print("[ads] no Mobile Ads SDK in this build: no adverts")
		return
	print("[ads] starting AdMob (%s ids, max rating %s)" % ["TEST" if test_ids() else "real", MAX_RATING])
	# (where the law asks for consent and Google's check fails, no adverts; elsewhere a failed check doesn't stop them)
	_plugin.call("adsInit", ",".join(TEST_DEVICES), MAX_RATING, Analytics.consent_region())
	set_process(true)


func _can_start() -> bool:
	if Analytics.needs_asking():
		return false
	var m := get_tree().current_scene
	if m == null or m.get("game") != null:
		return false
	if m.has_method("tutorial_due") and m.call("tutorial_due"):
		return false
	var st = m.get("_stack")
	return st is Array and not (st as Array).is_empty() and str((st as Array).back()) == "menu"


## This platform's ad units: the real ones in store builds, Google's test units in every other build (testing APKs,
## debug builds), so nobody's own taps ever land on real adverts. (The app id in the manifest / Info.plist is always
## the real one; Google's test units work under any app id.)
func ids() -> Dictionary:
	var os := "iOS" if OS.get_name() == "iOS" else "Android"
	return ADMOB_TEST[os] if test_ids() else ADMOB[os]


func test_ids() -> bool:
	return Game.dev_tools() or str(ADMOB["iOS" if OS.get_name() == "iOS" else "Android"]["app"]) == ""


## Real adverts can play here (the SDK is in this build and started).
func real() -> bool:
	return ENABLED and _native


func active() -> bool:
	return real() or PREVIEW_BUILD or bool(Game.get_s("ad_standins"))


## Stand-ins (or samples) instead of real adverts: the preview build, or the developer switch.
func _standins() -> bool:
	return PREVIEW_BUILD or bool(Game.get_s("ad_standins"))


## The stand-ins look like real adverts (AdSample) instead of the plain "An advert will play here." screen.
func samples() -> bool:
	return PREVIEW_BUILD or bool(Game.get_s("ad_sample"))


## Should the rewarded offer for this moment be on screen? Only while its advert is ready to play (AdMob: offer the
## reward only when the advert can be shown); a stand-in is always ready.
func offer(moment: String) -> bool:
	if _standins():
		return true
	if not real():
		return false
	return loaded(moment)


## The advert for this moment has loaded and can be shown at once.
func loaded(moment: String) -> bool:
	return real() and str(_st.get(moment, "")) == "loaded"


## Developer tools: shows a sample advert of one moment now, whatever the settings say.
func preview(moment: String) -> void:
	_stand_in(moment, func(): pass, func(): pass, true)


## Shows the advert for a moment, then calls `done`. For a rewarded moment `done` means the reward was earned;
## if the player closes the advert early, `skipped` is called instead (no reward). Never blocks: with no advert ready
## the game simply carries on.
func show(moment: String, done: Callable, skipped := Callable()) -> void:
	if not active():
		done.call()
		return
	var standin := _standins()
	if moment in REWARDED:
		# (analytics, 27 Nov 2026: whether players finish the rewarded adverts; "sample" = a stand-in, not a real advert)
		var d0 := done
		var s0 := skipped
		done = func():
			Analytics.log_event("rewarded_completed", {"placement": moment, "sample": standin})
			d0.call()
		skipped = func():
			Analytics.log_event("rewarded_skipped", {"placement": moment, "sample": standin})
			if s0.is_valid():
				s0.call()
	if standin:
		_stand_in(moment, done, skipped)
	else:
		_show_real(moment, done, skipped)


# ------------------------------------------------------------------ real adverts (AdMob)
func _process(delta: float) -> void:
	_poll -= delta
	if _poll > 0.0:
		return
	_poll = 0.1 if not _show.is_empty() else 0.5
	var j = JSON.parse_string(str(_plugin.call("adsState")))
	if j is Dictionary:
		# (the phone's log says when an advert loads or fails, and how the SDK start went)
		for k in ["init"] + MOMENTS:
			var v := str(j.get(k, ""))
			if v != "" and v != "loading" and v != str(_st.get(k, "")):
				print("[ads] %s: %s" % [k, v])
		_st = j
	if str(_st.get("init", "")) == "ready":
		for m in MOMENTS:
			_want(m)
	if not _show.is_empty():
		_check_show()


## Starts loading this moment's advert unless it is loaded or loading; after a failure it waits 15 s, 30 s, 1 min, ...
## up to 5 min before trying again.
func _want(moment: String) -> void:
	var s := str(_st.get(moment, ""))
	if s == "loaded":
		_fails[moment] = 0
		return
	if s == "loading" or (not _show.is_empty() and _show["moment"] == moment):
		return
	var now := Time.get_ticks_msec()
	if now < int(_retry.get(moment, 0)):
		return
	var n := int(_fails.get(moment, 0))
	_fails[moment] = n + 1
	_retry[moment] = now + mini(300000, 15000 * (1 << mini(n, 5)))
	_plugin.call("adsLoad", moment, str(ids()[moment]), moment in REWARDED)
	_st[moment] = "loading"


func _show_real(moment: String, done: Callable, skipped: Callable) -> void:
	var too_soon := moment == "after_match" and Time.get_ticks_msec() - _last_full < MIN_GAP_MS
	if not loaded(moment) or too_soon or not _show.is_empty():
		# nothing to show now: the game carries on (a rewarded offer is only on screen while its advert is loaded)
		print("[ads] %s: %s" % [moment, "too soon after the last advert" if too_soon else "no advert ready (%s)" % str(_st.get(moment, ""))])
		if moment in REWARDED:
			if skipped.is_valid():
				skipped.call()
		else:
			done.call()
		return
	_show = {"moment": moment, "done": done, "skipped": skipped, "t": Time.get_ticks_msec()}
	# the game's sound stops while the advert plays (it has its own)
	_muted_before = AudioServer.is_bus_mute(0)
	AudioServer.set_bus_mute(0, true)
	_st["show"] = "showing:" + moment
	_st[moment] = ""
	_poll = 0.0
	if not Net.yes(_plugin.call("adsShow", moment)):
		_finish("failed")


func _check_show() -> void:
	var s := str(_st.get("show", ""))
	var m := str(_show["moment"])
	for kind in ["earned", "closed", "failed"]:
		if s.begins_with(kind + ":" + m):
			if kind == "failed":
				print("[ads] %s: could not be shown (%s)" % [m, s])
			_finish(kind)
			return
	# (a phone that never reports back: carry on after 3 minutes rather than leave the player stuck)
	if Time.get_ticks_msec() - int(_show["t"]) > 180000:
		_finish("failed")


func _finish(kind: String) -> void:
	var s := _show
	_show = {}
	AudioServer.set_bus_mute(0, _muted_before)
	_last_full = Time.get_ticks_msec()
	var m := str(s["moment"])
	Analytics.log_event("ad_shown", {"placement": m, "result": kind})
	if m in REWARDED:
		if kind == "earned":
			(s["done"] as Callable).call()
		elif (s["skipped"] as Callable).is_valid():
			(s["skipped"] as Callable).call()
	else:
		(s["done"] as Callable).call()


func _stand_in(moment: String, done: Callable, skipped: Callable, sample := false) -> void:
	if _layer == null:
		_layer = CanvasLayer.new()
		_layer.layer = 90
		add_child(_layer)
	if sample or samples():
		var ad := AdSample.new(moment in REWARDED)
		ad.theme = UIKit.theme()
		_layer.add_child(ad)
		ad.finished.connect(func(earned: bool):
			ad.queue_free()
			if earned or not (moment in REWARDED):
				done.call()
			elif skipped.is_valid():
				skipped.call())
		return
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.theme = UIKit.theme()
	_layer.add_child(root)
	var bg := ColorRect.new()
	bg.color = Color(0.02, 0.02, 0.03, 0.97)
	bg.mouse_filter = Control.MOUSE_FILTER_STOP
	UIKit.fullrect(bg)
	root.add_child(bg)
	var v := UIKit.vbox(18)
	v.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_child(UIKit.label("ADVERT", "AccentLabel", HORIZONTAL_ALIGNMENT_CENTER))
	var what := UIKit.label("An advert will play here.", "H2Label", HORIZONTAL_ALIGNMENT_CENTER)
	v.add_child(what)
	var note := UIKit.label("Stand-in screen: adverts are switched off.", "MutedLabel", HORIZONTAL_ALIGNMENT_CENTER)
	v.add_child(note)
	var go := UIKit.button("Continue", "PrimaryButton", "chev_right", 360)
	go.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	go.disabled = true
	v.add_child(go)
	if moment in REWARDED:
		# a rewarded advert can be closed early, without the reward
		var quit := UIKit.button("Close without the reward", "GhostButton", "close", 360)
		quit.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		quit.pressed.connect(func():
			root.queue_free()
			if skipped.is_valid():
				skipped.call())
		v.add_child(quit)
	UIKit.center_in(root, v)
	go.pressed.connect(func():
		root.queue_free()
		done.call())
	# a real advert cannot be skipped at once either
	var left := [3]
	go.text = L.t("Continue") + " (%d)" % left[0]
	go.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	var tick := Timer.new()
	tick.wait_time = 1.0
	root.add_child(tick)
	tick.timeout.connect(func():
		left[0] -= 1
		if left[0] <= 0:
			tick.stop()
			go.text = L.t("Continue")
			go.disabled = false
		else:
			go.text = L.t("Continue") + " (%d)" % left[0])
	tick.start()
