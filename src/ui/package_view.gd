class_name PackageView
extends Control
## Transparent renders of the artist's Blender rigs. Every frame uses the
## same camera, canvas and body pivot (50%, 80%). Light, lid and latch motion
## are in the renders. No SubViewport, idle processing or whole-case tween.

signal opened

const NAMES := ["", "Pine Chest", "Sapphire", "Emerald", "Pink Prism", "Black Rose"]
const XP_GOLD := Color("ffc850")
const ART := "res://assets/icons/packages/"
const LAST := 31

var rarity := 1
## Small stills can use the space normally reserved for the raised lid.
var compact := false
var _key: String
var _still: Texture2D
var _sheet: Texture2D
var _second: Texture2D
var _frame := -1
var _started := false


func _init(p_rarity := 1, px := 360.0) -> void:
	rarity = clampi(p_rarity, 1, 5)
	_key = "pk_%d" % rarity
	custom_minimum_size = Vector2(px, px)
	size = custom_minimum_size
	mouse_filter = Control.MOUSE_FILTER_IGNORE


static func xp_chest(px := 360.0) -> PackageView:
	var v := PackageView.new(1, px)
	v._key = "xp_chest"
	return v


func _asset(suffix: String, dim: int) -> Texture2D:
	var path := ART + _key + suffix
	if ResourceLoader.exists(path):
		var tex := load(path) as Texture2D
		if tex != null and tex.get_size() == Vector2.ONE * dim:
			return tex
	return null


func _ready() -> void:
	_still = _asset(".png", 512)
	if _still == null:
		var fallback := IconGlyph.make("gift", size.x * 0.6, XP_GOLD)
		fallback.position = (size - fallback.size) * 0.5
		add_child(fallback)
		return
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS


func _draw() -> void:
	var side := minf(size.x, size.y)
	var box := Rect2((size - Vector2.ONE * side) * 0.5, Vector2.ONE * side)
	var page := _sheet if _frame < 16 else _second
	if _frame >= 0 and page != null:
		var cell := page.get_size() * 0.25
		var slot := _frame % 16
		var origin := Vector2(slot % 4, floori(slot / 4.0)) * cell
		draw_texture_rect_region(page, box, Rect2(origin, cell))
	elif _still != null:
		if compact:
			var crop := Rect2(57, 99, 390, 390)
			if _key == "pk_1":
				crop = Rect2(84, 154, 338, 338)
			elif _key == "xp_chest":
				crop = Rect2(59, 122, 388, 388)
			draw_texture_rect_region(_still, box, crop)
		else:
			draw_texture_rect(_still, box, false)


func _pose(value: float) -> void:
	var next := roundi(value)
	if next != _frame:
		_frame = next
		queue_redraw()


## The existing callers await a single completion before granting anything.
## Repeated taps do not restart the animation or complete the wait early.
func open(fast := false) -> void:
	if _started:
		return
	_started = true
	var gentle := bool(Game.get_s("reduced_motion"))
	# Load only on a tap. Reduced motion skips the flash and holds the final
	# illuminated pose. A missing page still completes the reward asynchronously.
	if _still != null:
		_second = _asset("_open2.webp", 2048)
		if not gentle and _second != null:
			_sheet = _asset("_open1.webp", 2048)
	var k := 0.48 if fast else 1.0
	var tw := create_tween()
	tw.tween_interval(0.08 * k)
	tw.tween_callback(func():
		Sfx.play("rack", 0.8)
		Game.vibrate(40))
	if not gentle and _sheet != null and _second != null:
		# Release, lift, then a small hinge overshoot into the glowing pose.
		tw.tween_method(_pose, 0.0, 8.0, 0.36 * k)
		tw.tween_method(_pose, 8.0, 25.0, 0.66 * k)
		tw.tween_method(_pose, 25.0, float(LAST), 0.32 * k)
	else:
		tw.tween_callback(_pose.bind(float(LAST)))
	tw.tween_interval(0.15 * k)
	tw.tween_callback(func():
		_sheet = null
		opened.emit())
