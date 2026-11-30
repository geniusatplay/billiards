class_name AccountScreen
extends MenuScreens.Screen
## The player's account: signing in, and the username other players see.
## 29 Nov 2026 (Randy: "make it so it auto signs in with apple or google play... No manual email or authority sign in
## other then this"): the only way in is the phone's own game account - Game Center on iPhones, Google Play Games on
## Android. It signs the player in by itself at launch (main._auto_sign_in, as Among Us does). This screen is its
## button ("Continue with Game Center"), for when that didn't happen (no game account on the phone, the player said
## no, or signed out), and the username a new account chooses (24 Nov 2026: "when first signing up, they should have
## the ability to choose their username and be able to edit it in settings"; choosing it agrees to the player rules,
## which both app stores ask for before others can see what players write). No email or password, and no Google,
## Facebook or Apple sign-in pages (the v1.1.13 email accounts and the 24 Nov web sign-ins are gone from the game).
## Mode NAME asks only for a username: a new account, one made before usernames, or one whose name a moderator took.

enum Mode { SIGN_IN, NAME }
const RULES_URL := "https://emeraldvortexgames.com/eb/rules/"

var mode := Mode.SIGN_IN
var start_now := false            # Settings' button: start the sign-in as soon as the screen is up
var _user: LineEdit
var _intro: Label
var _msg: Label
var _rules: Control
var _rules_line: Label
var _go: Button
var _busy := false
var _attempt := 0


func _init(p_router: Node = null, start_mode := Mode.SIGN_IN) -> void:
	super(p_router)
	mode = start_mode


## "Game Center" on iPhones, "Google Play Games" on Android (and on a computer, where there is neither).
static func platform_name() -> String:
	return Net.provider_name(Net.platform() if Net.platform() != "" else "playgames")


## The words for a sign-in that didn't work (Net.platform_sign_in's reply).
static func why(r: Dictionary) -> String:
	match str(r.get("error", "")):
		"none":
			return L.t("Sign in to %s on this phone, then try again.") % platform_name()
		"cancelled":
			return L.t("Sign-in was cancelled.")
		"off", "failed", "refused":
			return L.t("Something went wrong with the sign-in.")
	return L.t(Net.account_error(r))


func _ready() -> void:
	scrim(0.8)
	header("Your account")
	content(160, 160)
	var card := UIKit.panel("Card")
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var row := UIKit.hbox(44)
	card.add_child(row)

	var left := UIKit.vbox(12)
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(left)
	var top := UIKit.hbox(18)
	top.add_child(IconGlyph.make("user", 52, UIKit.EMERALD))
	_intro = UIKit.label("", "")          # one line, so the field sits above the on-screen keyboard
	_intro.name = "AccountIntro"
	_intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_intro.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_intro.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	top.add_child(_intro)
	left.add_child(top)
	_user = LineEdit.new()
	_user.name = "AccountUsername"
	_user.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_DEFAULT
	_user.max_length = NameWords.MAX_LEN
	_user.custom_minimum_size = Vector2(0, 76)
	_user.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_user.text = Net.username()
	_user.text_changed.connect(func(_t: String): _say(""))
	_user.text_submitted.connect(func(_t: String): _submit())
	left.add_child(_user)
	_msg = UIKit.label("", "SmallLabel")
	_msg.name = "AccountMessage"
	_msg.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	left.add_child(_msg)

	var right := UIKit.vbox(16)
	right.custom_minimum_size.x = 480
	row.add_child(right)
	_go = UIKit.button("", "PrimaryButton", "user", 480)
	_go.name = "AccountGo"
	_go.pressed.connect(_submit)
	right.add_child(_go)
	var later := UIKit.button("Not now", "GhostButton", "", 480)
	later.name = "AccountLater"
	later.pressed.connect(func():
		Sfx.ui("back")
		router.call("back"))
	right.add_child(later)
	# "By choosing a username you agree to the Player rules." + the rules, one tap away
	var rules := UIKit.vbox(4)
	rules.name = "AccountRules"
	_rules_line = UIKit.label("By choosing a username you agree to the Player rules.", "SmallLabel")
	_rules_line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rules_line.custom_minimum_size.x = 480
	rules.add_child(_rules_line)
	var rb := UIKit.button("Player rules", "GhostButton", "flag", 480)
	rb.name = "AccountRulesLink"
	rb.pressed.connect(func(): OS.shell_open(RULES_URL))
	rules.add_child(rb)
	right.add_child(rules)
	_rules = rules
	body.add_child(card)

	if mode == Mode.NAME and _user.text == "" and Net.name_suggestion != "":
		_user.text = Net.name_suggestion       # (the server's suggestion after the automatic sign-in)
	_refresh()
	if start_now and mode == Mode.SIGN_IN:
		_platform_go.call_deferred()


func _refresh() -> void:
	var naming := mode == Mode.NAME
	# (the sign-in texts carry the platform's name, so they are translated here, not by the labels)
	_intro.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_INHERIT if naming else Node.AUTO_TRANSLATE_MODE_DISABLED
	_go.auto_translate_mode = _intro.auto_translate_mode
	if naming:
		_intro.text = "Choose the username other players will see."
		_go.text = "Save username"
	else:
		_intro.text = L.t("Sign in with %s to play online and keep your progress on all your phones.") % platform_name()
		_go.text = L.t("Continue with %s") % platform_name()
	if _go.has_meta("icon_glyph"):
		(_go.get_meta("icon_glyph") as Control).visible = naming     # (the long "Continue with ..." has no room for it)
	_user.visible = naming
	_user.placeholder_text = "Username (3-16 letters or numbers)"
	_rules.visible = naming
	_say("")


func _say(text: String, bad := false) -> void:
	_msg.text = text
	if bad:
		_msg.add_theme_color_override("font_color", UIKit.CORAL)
	else:
		_msg.remove_theme_color_override("font_color")


func _submit() -> void:
	if mode == Mode.SIGN_IN:
		_platform_go()
	else:
		_save_name()


## Signs in with the phone's game account (Game Center / Google Play Games; the platform may show its own screen).
func _platform_go() -> void:
	if _busy:
		return
	Sfx.ui("tap")
	_busy = true
	_go.disabled = true
	_say("Signing in…")
	_attempt += 1
	var mine := _attempt
	if not Net.platform_ready():
		await Net.fetch_providers()           # (the server's list may not have come yet, e.g. no internet at launch)
	var r: Dictionary
	if Net.platform_ready():
		r = await Net.platform_sign_in(true)
	elif Net.platforms.is_empty():
		r = {"ok": false, "error": "offline"}
	else:
		r = {"ok": false, "error": "off" if Net.platform() != "" else "none"}
	if not is_inside_tree() or mine != _attempt:
		return
	_busy = false
	_go.disabled = false
	if not r.get("ok", false):
		_say(why(r), true)
		return
	if Net.need_name():
		# a new account (or one without a username): the one the server suggests (the game account's name)
		mode = Mode.NAME
		_user.text = str(r.get("suggest", Net.name_suggestion))
		_refresh()
		_user.caret_column = _user.text.length()
		return
	router.call("toast", L.t("Signed in as %s") % Net.username())
	router.call("back")


func _save_name() -> void:
	if _busy:
		return
	var uname := NameFilter.tidy(_user.text)
	var bad := NameFilter.check(uname)
	if bad != "":
		return _say(NameFilter.message(bad), true)
	Sfx.ui("tap")
	_busy = true
	_go.disabled = true
	_say("Please wait…")
	DisplayServer.virtual_keyboard_hide()
	var r: Dictionary = await Net.set_username(uname, true)
	_busy = false
	if not is_inside_tree():
		return
	_go.disabled = false
	if r.get("ok", false):
		router.call("toast", L.t("Your username is now %s") % Net.username())
		router.call("back")
		return
	_say(Net.account_error(r), true)
