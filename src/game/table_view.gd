class_name TableView
extends Node3D
## Procedural, size-adjustable pool table built from the same TableGeom the physics uses.
## Local origin = centre of the felt surface; units = metres (life size). The parent scales it for AR.
## Colours come from a Catalog.TABLES style so new table designs are data-only.

const CUSHION_DEPTH := PoolSim.CUSHION_DEPTH   # the cue-vs-rail rule in PoolSim uses the same numbers
const RAIL_WIDTH := 0.115
const SKIRT_DEPTH := 0.17

var geom: TableGeom
var felt_color := Color("0f6b4f")
var rail_height := 0.045
var table_height := 0.775
var show_legs := true
var accent := Color("2be7a5")
var wood_color := Color("2a160d")
var skirt_color := Color("15100c")
var style := {}            # the Catalog.TABLES entry this table was built from
static var _felt_shaders := {}   # cloth pattern number -> its own copy of the cloth shader

var _felt_mat: ShaderMaterial
var _liner_mat: StandardMaterial3D
var _cushion_ends: Mesh            # the cushions' ends inside the pockets (drawn with the pocket cups)
var _built: Array[Node] = []
var _built_key := ""       # what the table now standing was built from (an identical request is not rebuilt)

static var _leg_scene: PackedScene
static var debug_all_shadows := false    # (measuring only: every part throws a shadow, as before v1.1.4)
static var _model_cache := {}


func build(p_geom: TableGeom, p_style: Dictionary, p_rail_h := 0.045, p_height := 0.775, p_legs := true) -> void:
	# Starting a match, going back to the menu and changing view each ask for the table again. Building it (the
	# cut-outs for the pockets above all) takes a moment on a phone, so the same table is simply kept.
	var key := str([p_geom.length, p_geom.width, p_geom.ball_r, p_geom.pocket_scale, p_style, p_rail_h, p_height, p_legs])
	if key == _built_key and geom != null and not _built.is_empty():
		return
	_built_key = key
	geom = p_geom
	style = p_style
	felt_color = style.get("felt", felt_color)
	wood_color = style.get("wood", Color("2a160d"))
	skirt_color = style.get("skirt", Color("15100c"))
	accent = style.get("accent", accent)
	rail_height = p_rail_h
	table_height = p_height
	show_legs = p_legs
	for n in _built:
		if is_instance_valid(n):
			n.queue_free()
	_built.clear()
	_build_bed()
	_build_cushions()
	_build_frame()
	_build_pockets()
	_build_diamonds()
	if show_legs:
		_build_legs()
	_build_chalk()


func _keep(n: Node) -> Node:
	add_child(n)
	_built.append(n)
	return n


## Many small parts with one material drawn as one object: the same shapes in the same places, but the phone
## draws them in one go instead of one by one (in every pass: the picture and each shadow map). `parts` holds
## [Mesh, Transform3D] pairs. Parts too small or too low to throw a visible shadow are built with shadows off.
func _keep_merged(parts: Array, mat: Material, shadows := true, p_name := "") -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for part in parts:
		var m: Mesh = part[0]
		for sfc in m.get_surface_count():
			st.append_from(m, sfc, part[1])
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = mat
	if not shadows and not debug_all_shadows:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if p_name != "":
		mi.name = p_name
	_keep(mi)
	return mi


# ------------------------------------------------------------------ materials
func _felt_material(darken := 1.0) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	var fx := int(style.get("felt_fx", 0))
	if not _felt_shaders.has(fx):
		var base_sh: Shader = preload("res://src/game/shaders/felt.gdshader")
		if fx == 0:
			_felt_shaders[fx] = base_sh
		else:
			var sh := Shader.new()
			sh.code = base_sh.code.replace("#define FELT_FX 0", "#define FELT_FX %d" % fx)
			_felt_shaders[fx] = sh
	m.shader = _felt_shaders[fx]
	m.set_shader_parameter("felt2", style.get("felt2", Color.BLACK))
	m.set_shader_parameter("felt_color", felt_color * darken)
	m.set_shader_parameter("half_size", Vector2(geom.a, geom.b))
	m.set_shader_parameter("marks", 1.0 if darken >= 0.99 else 0.0)
	return m


static func std_mat(col: Color, rough := 0.5, metal := 0.0, emission := Color.BLACK, e_energy := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.roughness = rough
	m.metallic = metal
	if e_energy > 0.0:
		m.emission_enabled = true
		m.emission = emission
		m.emission_energy_multiplier = e_energy
	return m


func _wood() -> Material:
	if style.has("rail"):
		return Cues.material(style["rail"])
	var m := std_mat(wood_color, 0.3, 0.0)
	m.metallic_specular = 0.6
	return m


## A part of the table the style may paint with a cue-style pattern (see Cues.material), else `plain`.
func _part(key: String, plain: Material) -> Material:
	return Cues.material(style[key]) if style.has(key) else plain


# ------------------------------------------------------------------ bed / felt
func _build_bed() -> void:
	var csg := CSGCombiner3D.new()
	var slab := CSGBox3D.new()
	var w := geom.length + 2.0 * CUSHION_DEPTH + 0.01
	var d := geom.width + 2.0 * CUSHION_DEPTH + 0.01
	slab.size = Vector3(w, 0.03, d)
	slab.position = Vector3(0, -0.015, 0)
	_felt_mat = _felt_material()
	slab.material = _felt_mat
	csg.add_child(slab)
	for pk in geom.pockets:
		var cyl := CSGCylinder3D.new()
		cyl.operation = CSGShape3D.OPERATION_SUBTRACTION
		cyl.radius = float(pk["hole_r"])
		cyl.height = 0.08
		cyl.sides = 48
		cyl.material = _liner()        # the cut edge of the slate shows inside the pocket: the dark liner, not grey
		var h: Vector2 = pk["hole"]
		cyl.position = Vector3(h.x, -0.02, h.y)
		csg.add_child(cyl)
	_keep(csg)


# ------------------------------------------------------------------ cushions
## The cushions: cloth-covered rubber shaped as on a real table. Seen end on (d = how far behind the nose line,
## y = height above the cloth): the nose, where a ball touches, at 63.5% of the ball's height; below it the face
## slopes back to the cloth (a ball resting on the cushion never touches it, and it reads as a dark line); above it
## a rounded edge that catches the light and the top, rising gently and tucking under the wooden rail. Each section
## runs along its rail and turns into the pockets along the jaw facings.
## (Until v1.1.5 the cushions were built inside out: from the table one saw through them, a black band, worst in AR.)
func _build_cushions() -> void:
	var ch := PoolSim.cushion_height(geom.ball_r)
	var top_h := maxf(rail_height - 0.0015, ch + 0.005)
	var back := CUSHION_DEPTH + 0.004            # 4 mm into the wood, so no seam shows
	var prof := PackedVector2Array([
		Vector2(0.011, 0.0),                     # foot of the face, on the cloth
		Vector2(0.0, ch),                        # the nose
		Vector2(0.0025, ch + 0.0028),            # the rounded edge
		Vector2(0.009, ch + 0.0045),
		Vector2(back, top_h),                    # the top meets the rail
		Vector2(back, 0.0)])                     # (back and underside: hidden, but they close the shape)
	var smooth := [false, true, true, true, false, false]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var caps := SurfaceTool.new()
	caps.begin(Mesh.PRIMITIVE_TRIANGLES)
	for rc in geom.rail_chains:
		var chain: PackedVector2Array = rc["chain"]
		var out: Vector2 = rc["out"]
		var nseg := chain.size() - 1
		# each segment's outward direction (away from the cloth and the pocket channel)
		var segn: Array[Vector2] = []
		for k in nseg:
			var dvec := (chain[k + 1] - chain[k]).normalized()
			var nrm := Vector2(-dvec.y, dvec.x)
			segn.append(nrm if nrm.dot(out) > 0.0 else -nrm)
		# where each profile point lies at each chain point (mitred at the jaw tips)
		var offs: Array[Vector2] = []
		for k in chain.size():
			if k == 0:
				offs.append(segn[0])
			elif k == nseg:
				offs.append(segn[nseg - 1])
			else:
				var m := (segn[k - 1] + segn[k]).normalized()
				offs.append(m / maxf(m.dot(segn[k]), 0.3))
		var at := func(k: int, pp: Vector2) -> Vector3:
			var q: Vector2 = chain[k] + offs[k] * pp.x
			return Vector3(q.x, pp.y, q.y)
		for k in nseg:
			var o := segn[k]
			for i in prof.size():
				var i2 := (i + 1) % prof.size()
				var face := _prof_normal(prof, i, i2)
				var n_a := _prof_vertex_normal(prof, smooth, i, face, true)
				var n_b := _prof_vertex_normal(prof, smooth, i2, face, false)
				if i == 0:
					# the undercut face looks a little down, so no lamp reaches it and it drew as a black band; it is
					# lit as cloth facing the table instead (a real one gets light bounced off the cloth)
					n_a = Vector2(-1.0, 0.45).normalized()
					n_b = (n_b + n_a).normalized()
				var fa := Vector3(o.x * face.x, face.y, o.y * face.x).normalized()
				var na := Vector3(o.x * n_a.x, n_a.y, o.y * n_a.x).normalized()
				var nb := Vector3(o.x * n_b.x, n_b.y, o.y * n_b.x).normalized()
				var v00: Vector3 = at.call(k, prof[i])
				var v01: Vector3 = at.call(k, prof[i2])
				var v10: Vector3 = at.call(k + 1, prof[i])
				var v11: Vector3 = at.call(k + 1, prof[i2])
				_tri(st, [v00, v10, v11], [na, na, nb], fa)
				_tri(st, [v00, v11, v01], [na, nb, nb], fa)
		# the two ends (inside the pockets): the profile itself. They are drawn in the pocket's leather with the
		# pocket cups (28 Nov 2026: in cloth, the cloth's pattern - worked out flat on the table - ran down these
		# upright ends as a pink or green streak at each throat)
		for e in [0, nseg]:
			var along := (chain[1] - chain[0]).normalized() if e == 0 else (chain[nseg] - chain[nseg - 1]).normalized()
			var cap_n := Vector3(-along.x, 0.0, -along.y) if e == 0 else Vector3(along.x, 0.0, along.y)
			var ring: Array = []
			for pp in prof:
				ring.append(at.call(e, pp))
			for i in range(1, ring.size() - 1):
				_tri(caps, [ring[0], ring[i], ring[i + 1]], [cap_n, cap_n, cap_n], cap_n)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _felt_material(0.9)
	mi.name = "Cushions"
	_keep(mi)
	_cushion_ends = caps.commit()


## The outward normal of profile edge i -> i2 (in profile coordinates: x = back from the nose, y = up).
static func _prof_normal(prof: PackedVector2Array, i: int, i2: int) -> Vector2:
	var d := prof[i2] - prof[i]
	return Vector2(-d.y, d.x).normalized()


## Rounded profile points share their normal with the neighbouring edge, so the nose shades smoothly.
static func _prof_vertex_normal(prof: PackedVector2Array, smooth: Array, i: int, face: Vector2, is_start: bool) -> Vector2:
	if not smooth[i]:
		return face
	var n := prof.size()
	var other := _prof_normal(prof, (i - 1 + n) % n, i) if is_start else _prof_normal(prof, i, (i + 1) % n)
	return (face + other).normalized()


## One triangle, turned so that its front (the side the renderer draws) faces `face_n`.
static func _tri(st: SurfaceTool, v: Array, n: Array, face_n: Vector3) -> void:
	var a: Vector3 = v[0]
	var b: Vector3 = v[1]
	var c: Vector3 = v[2]
	var order := [0, 1, 2]
	if (b - a).cross(c - a).dot(face_n) > 0.0:
		order = [0, 2, 1]
	for idx in order:
		st.set_normal(n[idx])
		st.add_vertex(v[idx])


# ------------------------------------------------------------------ wooden frame, skirt, light strip
func _build_frame() -> void:
	var outer_w := geom.length + 2.0 * (CUSHION_DEPTH + RAIL_WIDTH)
	var outer_d := geom.width + 2.0 * (CUSHION_DEPTH + RAIL_WIDTH)
	var y_bot := -0.035
	var csg := CSGCombiner3D.new()
	var outer := CSGBox3D.new()
	outer.size = Vector3(outer_w, rail_height - y_bot, outer_d)
	outer.position.y = (rail_height + y_bot) * 0.5
	outer.material = _wood()
	csg.add_child(outer)
	var inner := CSGBox3D.new()
	inner.operation = CSGShape3D.OPERATION_SUBTRACTION
	inner.size = Vector3(geom.length + 2.0 * CUSHION_DEPTH, 0.5, geom.width + 2.0 * CUSHION_DEPTH)
	inner.material = _felt_material(0.8)      # the sliver of rail wall above the cushions: the cloth tucked under
	csg.add_child(inner)
	for pk in geom.pockets:
		var cyl := CSGCylinder3D.new()
		cyl.operation = CSGShape3D.OPERATION_SUBTRACTION
		cyl.radius = float(pk["hole_r"]) + 0.006
		cyl.height = 0.5
		cyl.sides = 48
		cyl.material = _liner()        # the wall of the cut through the rail: the pocket's leather, not bare grey
		var h: Vector2 = pk["hole"]
		cyl.position = Vector3(h.x, 0, h.y)
		csg.add_child(cyl)
	_keep(csg)
	# top inlay strip (thin accent line along the rail top)
	var inlay_mat := std_mat(Color("0b1a14"), 0.25, 0.2)
	var strip := MeshInstance3D.new()
	var sm := BoxMesh.new()
	sm.size = Vector3(outer_w - 0.03, 0.002, outer_d - 0.03)
	strip.mesh = sm
	strip.position.y = rail_height - 0.0008
	strip.material_override = inlay_mat
	strip.visible = false
	_keep(strip)
	# skirt / body, with the pockets going down through it (before v1.1.5 its top closed every pocket 3.5 cm down,
	# and one saw the body's top through the hole)
	var skirt := CSGCombiner3D.new()
	var sbox := CSGBox3D.new()
	sbox.size = Vector3(outer_w - 0.03, SKIRT_DEPTH, outer_d - 0.03)
	sbox.material = _part("body", std_mat(skirt_color, 0.4))
	skirt.add_child(sbox)
	for pk in geom.pockets:
		var cut := CSGCylinder3D.new()
		cut.operation = CSGShape3D.OPERATION_SUBTRACTION
		# as wide as the cut through the rail above it (28 Nov 2026: at hole_r it left a 6 mm ledge of the body's top
		# that showed at each pocket's throat, beside the cushion's end, as a pink sliver on the Galaxy table)
		cut.radius = float(pk["hole_r"]) + 0.006
		cut.height = SKIRT_DEPTH * 0.5 + 0.01
		cut.sides = 32
		cut.material = _liner()
		var hp: Vector2 = pk["hole"]
		cut.position = Vector3(hp.x, SKIRT_DEPTH * 0.25 + 0.005, hp.y)     # the top half of the body
		skirt.add_child(cut)
	skirt.position.y = y_bot - SKIRT_DEPTH * 0.5
	_keep(skirt)
	# emerald LED strip under the rail lip (signature look)
	var led_mat := std_mat(accent, 0.4, 0.0, accent, float(style.get("led", 2.4)))
	var leds: Array = []
	for side in 4:
		var lm := BoxMesh.new()
		var along_x := side < 2
		var len_ := (outer_w - 0.12) if along_x else (outer_d - 0.12)
		lm.size = Vector3(len_, 0.006, 0.006) if along_x else Vector3(0.006, 0.006, len_)
		var off := (outer_d - 0.03) * 0.5 + 0.002 if along_x else (outer_w - 0.03) * 0.5 + 0.002
		var sgn := -1.0 if side % 2 == 0 else 1.0
		var at := Vector3(0, y_bot - 0.012, sgn * off) if along_x else Vector3(sgn * off, y_bot - 0.012, 0)
		leds.append([lm, Transform3D(Basis(), at)])
	_keep_merged(leds, led_mat, false, "LightStrip")
	# brass corner caps (4 mm thin and flat on the rail: no shadow worth drawing)
	var brass := _part("trim", std_mat(Color("d2aa55"), 0.25, 1.0))
	var caps: Array = []
	var cm := BoxMesh.new()
	cm.size = Vector3(0.05, 0.004, 0.05)
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			var at := Vector3(sx * (outer_w * 0.5 - 0.03), rail_height + 0.001, sz * (outer_d * 0.5 - 0.03))
			caps.append([cm, Transform3D(Basis(Vector3.UP, PI / 4.0), at)])
	_keep_merged(caps, brass, false, "CornerCaps")


# ------------------------------------------------------------------ pockets
## The pocket liner: dark leather, matt (a shiny liner looked like a steel bucket).
func _liner() -> StandardMaterial3D:
	if _liner_mat == null:
		_liner_mat = std_mat(Color("0b0d10"), 0.95)
		_liner_mat.metallic_specular = 0.1
		_liner_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return _liner_mat


func _build_pockets() -> void:
	var leather := _liner()
	# satin chrome: a mirror-flat band only showed the dark sky and read as a bigger hole
	var chrome := _part("trim", std_mat(Color("d9dde3"), 0.32, 1.0))
	var cups: Array = []
	var trims: Array = []
	var liners: Array = []
	for pk in geom.pockets:
		var h: Vector2 = pk["hole"]
		var r := float(pk["hole_r"])
		var cm := CylinderMesh.new()
		cm.top_radius = r * 0.99
		cm.bottom_radius = r * 0.8
		cm.height = 0.11
		cm.cap_top = false
		cm.radial_segments = 32
		cups.append([cm, Transform3D(Basis(), Vector3(h.x, -0.055, h.y))])
		var meshes := _pocket_trim(pk)
		trims.append([meshes[0], Transform3D()])
		liners.append([meshes[1], Transform3D()])
	# both keep their shadows: together they are what makes the inside of a pocket dark
	if _cushion_ends != null:
		liners.append([_cushion_ends, Transform3D()])
	_keep_merged(cups + liners, leather, true, "PocketCups")
	_keep_merged(trims, chrome, true, "PocketTrims")


## How far the trim band reaches out from the pocket's edge: past the point where each cushion's end face meets the
## rail's inner edge (1.7 cm on a corner pocket, 2.5 cm on a side pocket), so the corner between a cushion's end,
## the rail and the hole is covered.
const TRIM_WIDTH := 0.027
const TRIM_LIFT := 0.0024            # the top of the trim's crown above the rail's top
const TRIM_CROWN := 0.0012


## A pocket's trim, as on a real table (28 Nov 2026, Randy: "trimmed better like perfectly like an actual pool table",
## "the side pockets should be different from the corner pockets"): a flat chrome band on the rail round the back of
## the pocket, its inner edge rounded over the pocket's rim. Its two ends are cut along the end faces of the cushions
## at the throats, so each cushion meets it flush: no gap, no overlap. Where the rail's straight inner edge leaves a
## corner open between a cushion's end and the hole, the trim fills it down to the bed. A corner pocket's trim wraps
## round the corner (about three quarters of a circle); a side pocket's is a half circle on the long rail.
## (Until then: a round tube on a circle, cut where samples left the rail: it ran onto the cushions, then left gaps.)
## Returns [the chrome mesh, the leather wall below it inside the pocket], both in table coordinates.
func _pocket_trim(pk: Dictionary) -> Array:
	var h: Vector2 = pk["hole"]
	var r_in := float(pk["hole_r"]) + 0.001
	var r_out := r_in + TRIM_WIDTH
	var y_top := rail_height + TRIM_LIFT
	# the cuts: each cushion's end face is the line through its throat square to its jaw facing; the trim is on the far
	# side of it from the cushion (0.4 mm into the cushion, so no seam can show)
	var cuts: Array = []
	for k in [["p1", "t1", "t2"], ["p2", "t2", "t1"]]:
		var p: Vector2 = pk[k[0]]
		var t: Vector2 = pk[k[1]]
		var other: Vector2 = pk[k[2]]
		var into := (t - p).normalized()             # along the facing, into the pocket
		var along := Vector2(-into.y, into.x)        # along the cut, away from the mouth
		if along.dot(t - other) < 0.0:
			along = -along
		cuts.append({"at": t - into * 0.0004, "into": into, "along": along})
	# how far out the trim reaches in direction d (r_in or less: no trim there), and what bounds it
	var reach := func(d: Vector2) -> Array:
		var rmax := r_out
		var by := -1
		for ci in cuts.size():
			var c: Dictionary = cuts[ci]
			var dn: float = d.dot(c["into"] as Vector2)
			if dn < -1e-9:
				var lim: float = ((c["at"] as Vector2) - h).dot(c["into"] as Vector2) / dn
				if lim < rmax:
					rmax = lim
					by = ci
		return [rmax, by]
	# the angles: an even spread, plus exactly where each cut meets the inner and the outer edge (so the ends are cut
	# straight along the cushions and the trim comes to its corners exactly)
	var angs: Array = []
	var n := 192
	for i in n:
		angs.append(TAU * i / n)
	for c in cuts:
		var w: Vector2 = (c["at"] as Vector2) - h
		var bb: float = w.dot(c["along"] as Vector2)
		for rho: float in [r_in, r_out]:
			var disc: float = bb * bb - (w.length_squared() - rho * rho)
			if disc < 0.0:
				continue
			for s: float in [-bb + sqrt(disc), -bb - sqrt(disc)]:
				var q: Vector2 = w + (c["along"] as Vector2) * s
				angs.append(fposmod(q.angle(), TAU))
	angs.sort()
	var samples: Array = []          # [angle, direction, reach, bounded by]
	for ang in angs:
		var d := Vector2.from_angle(ang)
		var rr: Array = reach.call(d)
		samples.append([ang, d, rr[0], rr[1]])
	# the run of directions that have trim (one run; start the walk at one that has none, so it never wraps)
	var m := samples.size()
	var start := -1
	for i in m:
		if float(samples[i][2]) < r_in - 1e-6:
			start = i
			break
	var run: Array = []
	if start < 0:
		run = samples.duplicate()
		run.append(samples[0])
	else:
		var best: Array = []
		var cur: Array = []
		for k in m + 1:
			var smp: Array = samples[(start + k) % m]
			if k < m and float(smp[2]) >= r_in - 1e-6:
				cur.append(smp)
			else:
				if cur.size() > best.size():
					best = cur
				cur = []
		run = best
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var lt := SurfaceTool.new()
	lt.begin(Mesh.PRIMITIVE_TRIANGLES)
	if run.size() < 2:
		return [st.commit(), lt.commit()]
	var y_lip := rail_height - 0.006         # the chrome turns down over the pocket's edge to here, then the leather
	var y_floor := -0.001                    # the outer side reaches the bed where there is no rail under it
	# the cross-section at one direction: [point, normal] from the bottom of the inner side, over the top, down the
	# outer side
	var section := func(smp: Array) -> Array:
		var d: Vector2 = smp[1]
		var rm := maxf(float(smp[2]), r_in)
		var span := rm - r_in
		var bi := minf(0.003, span * 0.4)        # the rounded inner edge
		var bo := minf(0.001, span * 0.25)       # the small bevel on the outer edge
		var by := int(smp[3])
		var out_n := Vector3(d.x, 0.0, d.y)
		if by >= 0:
			var cin: Vector2 = cuts[by]["into"]
			out_n = Vector3(-cin.x, 0.0, -cin.y)
		var inn := Vector3(-d.x, 0.0, -d.y)
		var P := func(u: float, y: float) -> Vector3:
			return Vector3(h.x + d.x * u, y, h.y + d.y * u)
		var rad := Vector3(d.x, 0.0, d.y)
		var top: Array = [[P.call(r_in, y_lip), inn], [P.call(r_in, y_top - bi), inn],
			[P.call(r_in + bi * 0.3, y_top - TRIM_CROWN - bi * 0.3), (inn + Vector3.UP).normalized()]]
		# the top, gently crowned across the band (1.2 mm), so it catches the light from any side
		var u0 := r_in + bi
		var u1 := rm - bo
		var wdt := maxf(u1 - u0, 1e-5)
		for k in 5:
			var f := float(k) / 4.0
			var cr := TRIM_CROWN * (2.0 * f - 1.0) * (2.0 * f - 1.0)
			var tilt := 4.0 * TRIM_CROWN * (2.0 * f - 1.0) / wdt
			top.append([P.call(lerpf(u0, u1, f), y_top - cr), (Vector3.UP + rad * clampf(tilt, -0.6, 0.6)).normalized()])
		top.append([P.call(rm, y_top - TRIM_CROWN - bo), (out_n + Vector3.UP).normalized()])
		top.append([P.call(rm, y_floor), out_n])
		return top
	var secs: Array = []
	for smp in run:
		secs.append(section.call(smp))
	for a in secs.size() - 1:
		var s0: Array = secs[a]
		var s1: Array = secs[a + 1]
		for i in s0.size() - 1:
			var v00: Array = s0[i]
			var v01: Array = s0[i + 1]
			var v10: Array = s1[i]
			var v11: Array = s1[i + 1]
			var face := ((v00[1] as Vector3) + (v01[1] as Vector3) + (v10[1] as Vector3) + (v11[1] as Vector3)).normalized()
			_tri(st, [v00[0], v10[0], v11[0]], [v00[1], v10[1], v11[1]], face)
			_tri(st, [v00[0], v11[0], v01[0]], [v00[1], v11[1], v01[1]], face)
		# the leather below the chrome lip, inside the pocket
		var d0: Vector2 = run[a][1]
		var d1: Vector2 = run[a + 1][1]
		var l00 := Vector3(h.x + d0.x * r_in, y_lip, h.y + d0.y * r_in)
		var l10 := Vector3(h.x + d1.x * r_in, y_lip, h.y + d1.y * r_in)
		var l01 := Vector3(l00.x, -0.02, l00.z)
		var l11 := Vector3(l10.x, -0.02, l10.z)
		var ln := Vector3(-(d0.x + d1.x), 0.0, -(d0.y + d1.y)).normalized()
		_tri(lt, [l00, l10, l11], [ln, ln, ln], ln)
		_tri(lt, [l00, l11, l01], [ln, ln, ln], ln)
	# the two ends: where the band narrows to nothing at a cut, the section is a point; close any sliver left
	for e in [0, secs.size() - 1]:
		var sec: Array = secs[e]
		var ring: Array = []
		for v in sec:
			ring.append(v[0])
		var dd: Vector2 = run[e][1]
		var en := Vector3(dd.y, 0.0, -dd.x) * (-1.0 if e == 0 else 1.0)
		for i in range(1, ring.size() - 1):
			_tri(st, [ring[0], ring[i], ring[i + 1]], [en, en, en], en)
	return [st.commit(), lt.commit()]


func _build_diamonds() -> void:
	var pearl := std_mat(Color("f3efe6"), 0.2, 0.0, Color("ffffff"), 0.15)
	# WPA: 18 sights, their centres 3 11/16 in from the cushion nose, a quarter of the width / an eighth of the
	# length apart; diamond sights 1 x 7/16 in, the long way along the rail
	var mid := 0.0937
	var spots: Array = []
	for k in [-3, -2, -1, 1, 2, 3]:
		var x: float = geom.length * k / 8.0
		spots.append([Vector2(x, -(geom.b + mid)), true])
		spots.append([Vector2(x, geom.b + mid), true])
	for k in [-1, 0, 1]:
		var z: float = geom.width * k / 4.0
		spots.append([Vector2(-(geom.a + mid), z), false])
		spots.append([Vector2(geom.a + mid, z), false])
	var side := 0.011
	var dm := BoxMesh.new()
	dm.size = Vector3(side, 0.002, side)
	var long_k := 0.0254 / (side * sqrt(2.0))
	var short_k := 0.0111 / (side * sqrt(2.0))
	var parts: Array = []
	for sp in spots:
		var along_x: bool = sp[1]
		var sc := Vector3(long_k, 1.0, short_k) if along_x else Vector3(short_k, 1.0, long_k)
		var b := Basis.from_scale(sc) * Basis(Vector3.UP, PI / 4.0)      # a square turned on its corner, stretched
		var at: Vector2 = sp[0]
		parts.append([dm, Transform3D(b, Vector3(at.x, rail_height + 0.0006, at.y))])
	# 2 mm inlays flush with the rail: no shadow worth drawing
	_keep_merged(parts, pearl, false, "Diamonds")


func _build_legs() -> void:
	var kind := str(style.get("legs", "classic"))
	var leg_len := maxf(table_height - 0.035 - SKIRT_DEPTH, 0.05)
	var outer_w := geom.length + 2.0 * (CUSHION_DEPTH + RAIL_WIDTH)
	var outer_d := geom.width + 2.0 * (CUSHION_DEPTH + RAIL_WIDTH)
	var top_y := -0.035 - SKIRT_DEPTH
	var mat: Material = _part("leg", _wood())
	if kind == "hover":
		# no legs: four glowing lifters under the body
		var lift := std_mat(accent, 0.4, 0.0, accent, 3.0)
		for sx in [-1.0, 1.0]:
			for sz in [-1.0, 1.0]:
				var ring := MeshInstance3D.new()
				var tm := TorusMesh.new()
				tm.inner_radius = 0.07
				tm.outer_radius = 0.1
				ring.mesh = tm
				ring.position = Vector3(sx * (outer_w * 0.5 - 0.3), top_y - 0.015, sz * (outer_d * 0.5 - 0.22))
				ring.material_override = lift
				ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				_keep(ring)
				var pod := MeshInstance3D.new()
				var pm := CylinderMesh.new()
				pm.top_radius = 0.12
				pm.bottom_radius = 0.085
				pm.height = 0.05
				pod.mesh = pm
				pod.position = ring.position + Vector3(0, 0.03, 0)
				pod.material_override = mat
				_keep(pod)
		return
	if kind == "slab":
		for sx in [-1.0, 1.0]:
			_leg_box(Vector3(sx * (outer_w * 0.5 - 0.32), top_y - leg_len * 0.5, 0), Vector3(0.1, leg_len, outer_d * 0.78), mat)
		return
	if kind == "pedestal":
		_leg_box(Vector3(0, top_y - leg_len * 0.5 + 0.03, 0), Vector3(outer_w * 0.46, leg_len - 0.06, outer_d * 0.4), mat)
		_leg_box(Vector3(0, top_y - leg_len + 0.03, 0), Vector3(outer_w * 0.62, 0.06, outer_d * 0.62), mat)
		return
	if kind == "classic" and _leg_scene == null and ResourceLoader.exists("res://assets/models/table_leg.glb"):
		_leg_scene = load("res://assets/models/table_leg.glb")
	var xs := [-1.0, 1.0] if geom.length < 2.6 else [-1.0, 0.0, 1.0]
	for sx in xs:
		for sz in [-1.0, 1.0]:
			var p := Vector3(sx * (outer_w * 0.5 - 0.14), top_y, sz * (outer_d * 0.5 - 0.14))
			if absf(sx) < 0.5:
				p.x = 0.0
			if kind == "classic" and _leg_scene:
				var leg: Node3D = _leg_scene.instantiate()
				leg.position = p
				leg.scale = Vector3(1.0, leg_len / 0.70, 1.0)
				if style.has("leg"):
					for n in leg.find_children("*", "MeshInstance3D", true, false):
						(n as MeshInstance3D).material_override = mat
				_keep(leg)
			elif kind == "block":
				_leg_box(p - Vector3(0, leg_len * 0.5, 0), Vector3(0.15, leg_len, 0.15), mat)
				_leg_box(p - Vector3(0, leg_len - 0.02, 0), Vector3(0.19, 0.04, 0.19), _part("trim", mat))
			elif kind == "crystal":
				# tapering six-sided pillars
				var mi := MeshInstance3D.new()
				var cm := CylinderMesh.new()
				cm.height = leg_len
				cm.top_radius = 0.1
				cm.bottom_radius = 0.035
				cm.radial_segments = 6
				cm.rings = 1
				mi.mesh = cm
				mi.position = p - Vector3(0, leg_len * 0.5, 0)
				mi.material_override = mat
				_keep(mi)
			else:
				# "tech": slim struts that splay outwards onto round feet
				var foot_at := p + Vector3(sx * 0.16, -leg_len, sz * 0.16)
				_strut(p + Vector3(0, 0.02, 0), foot_at + Vector3(0, 0.02, 0), 0.042, 0.026, mat)
				var foot := MeshInstance3D.new()
				var fm := CylinderMesh.new()
				fm.top_radius = 0.05
				fm.bottom_radius = 0.065
				fm.height = 0.022
				foot.mesh = fm
				foot.position = foot_at + Vector3(0, 0.011, 0)
				foot.material_override = _part("trim", mat)
				_keep(foot)


## A round bar from `a` (radius ra) to `b` (radius rb).
func _strut(a: Vector3, b: Vector3, ra: float, rb: float, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.height = a.distance_to(b)
	cm.top_radius = ra
	cm.bottom_radius = rb
	cm.radial_segments = 16
	mi.mesh = cm
	var y := (a - b).normalized()
	var x := y.cross(Vector3.FORWARD).normalized()
	mi.transform = Transform3D(Basis(x, y, x.cross(y)), (a + b) * 0.5)
	mi.material_override = mat
	_keep(mi)


func _leg_box(at: Vector3, size: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.position = at
	mi.material_override = mat
	_keep(mi)


# ------------------------------------------------------------------ decoration
func _build_chalk() -> void:
	var ps := model("res://assets/models/chalk.glb")
	if ps == null:
		return
	var c: Node3D = ps.instantiate()
	c.position = Vector3(geom.a * 0.62, rail_height, geom.b + CUSHION_DEPTH + RAIL_WIDTH * 0.5)
	c.rotation.y = 0.35
	_keep(c)


static func model(path: String) -> PackedScene:
	if not _model_cache.has(path):
		_model_cache[path] = load(path) if ResourceLoader.exists(path) else null
	return _model_cache[path]


## World-space footprint helpers for AR placement / cameras.
func outer_size() -> Vector2:
	return Vector2(geom.length + 2.0 * (CUSHION_DEPTH + RAIL_WIDTH), geom.width + 2.0 * (CUSHION_DEPTH + RAIL_WIDTH))
