class_name AccountScreen
extends MenuScreens.Screen
## The player's username: a new account's (asked once, after the automatic sign-in), or Settings -> Account -> Change.
## 30 Nov 2026 (Randy: "i wanted the game to auto sign in to the apple account... there should not be any account
## similar to how among us does it... there shouldnt be any sign up / sign in screen shown... both on apple & google
## play versions"): the game signs in with the phone's game account by itself - Game Center on iPhones, Google Play
## Games on Android - and shows no sign-in screen for it (Net.auto_sign_in); a new account chooses its username here
## ("please prompt users to create a username still": asked here once, the game account's own name filled in). So this
## is no longer a sign-in screen: only the username (24 Nov 2026: "when first signing up, they should have the ability
## to choose their username and be able to edit it in settings"; choosing it agrees to the player rules, which both app
## stores ask for before others can see what players write). No email, password or web sign-in anywhere (29 Nov 2026).

const RULES_URL := "https://emeraldvortexgames.com/eb/rules/"

var _user: LineEdit
var _intro: Label
var _msg: Label
var _go: Button
var _busy := false


func _init(p_router: Node = null) -> void:
	super(p_router)


## "Game Center" on iPhones, "Google Play Games" on Android (and on a computer, where there is neither).
static func platform_name() -> String:
	return Net.provider_name(Net.platform() if Net.platform() != "" else "playgames")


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
	_go = UIKit.button("Save username", "PrimaryButton", "user", 480)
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
	var rl := UIKit.label("By choosing a username you agree to the Player rules.", "SmallLabel")
	rl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rl.custom_minimum_size.x = 480
	rules.add_child(rl)
	var rb := UIKit.button("Player rules", "GhostButton", "flag", 480)
	rb.name = "AccountRulesLink"
	rb.pressed.connect(func(): OS.shell_open(RULES_URL))
	rules.add_child(rb)
	right.add_child(rules)
	body.add_child(card)

	if _user.text == "" and Net.name_suggestion != "":
		_user.text = Net.name_suggestion       # (a new account: the server's suggestion, from the game account's name)
	_intro.text = "Choose the username other players will see."
	_go.text = "Save username"
	_user.placeholder_text = "Username (3-16 letters or numbers)"


func _say(text: String, bad := false) -> void:
	_msg.text = text
	if bad:
		_msg.add_theme_color_override("font_color", UIKit.CORAL)
	else:
		_msg.remove_theme_color_override("font_color")


func _submit() -> void:
	_save_name()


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
