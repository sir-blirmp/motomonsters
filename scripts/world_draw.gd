# =========================================================================
# WORLD FOREGROUND — flags, ghost, bike, and the editor's terrain chrome
# (green editable-surface line + past-the-end overlay). Port of the JS
# drawFlag/drawGhost/drawBike/drawWheel using a canvas-style transform
# stack over Godot's _draw() API, drawn under the zoom scale.
# The sky moved to sky_draw.gd and the terrain body to terrain_render.gd
# (baked chunks) in the terrain rework — this layer is only what genuinely
# changes every frame, drawn ABOVE the terrain.
# =========================================================================
extends Node2D

# ---- canvas-style transform stack (ctx.save/translate/rotate/restore) ----
var _xf := Transform2D()
var _xf_stack: Array = []

func _xf_apply() -> void:
	draw_set_transform_matrix(_xf)

func xf_reset(base := Transform2D()) -> void:
	_xf = base
	_xf_stack = []
	_xf_apply()

func xf_save() -> void:
	_xf_stack.push_back(_xf)

func xf_restore() -> void:
	_xf = _xf_stack.pop_back()
	_xf_apply()

func xf_translate(x: float, y: float) -> void:
	_xf = _xf.translated_local(Vector2(x, y))
	_xf_apply()

func xf_rotate(a: float) -> void:
	_xf = _xf.rotated_local(a)
	_xf_apply()

func xf_scale(sx: float, sy: float) -> void:
	_xf = _xf.scaled_local(Vector2(sx, sy))
	_xf_apply()

# ---- tiny drawing helpers (ports of line/poly/circleF/hash) ----
func line(x1: float, y1: float, x2: float, y2: float, w: float, c: Color) -> void:
	draw_line(Vector2(x1, y1), Vector2(x2, y2), c, w)

func circle_f(x: float, y: float, r: float, c: Color) -> void:
	draw_circle(Vector2(x, y), r, c)

func ring(x: float, y: float, r: float, w: float, c: Color) -> void:
	draw_arc(Vector2(x, y), r, 0.0, TAU, 40, c, w)

# deterministic "random" so dirt speckles don't flicker between frames
func hash01(i: float) -> float:
	var s := sin(i * 127.1) * 43758.5453
	return s - floorf(s)

# ---- bike body artwork, traced from dirt_bike.svg (259x209 viewBox).
# The SVG's wheel centers sit at (45.12,164.24) and (213.91,164.24), so
# BIKE_ART_S maps that 168.79-unit wheelbase onto the physics WHEELBASE
# and BIKE_ART_CX/CY put the axle midpoint at the local origin. The
# swingarm and lower fork are deliberately NOT here — those are drawn as
# live struts reaching to wherever the wheels actually are.
const BIKE_ART_S := 50.1 / 168.79   # WHEELBASE / SVG wheelbase
const BIKE_ART_CX := 129.515
const BIKE_ART_CY := 164.24
# the artwork's baked-in axle drop: the SVG body sits 8px above its axle
# line (the stock SUSP_REST). This is a property of the DRAWING, not of
# the current build — the body is anchored to the chassis CENTER via this
# constant, so the garage's ride height genuinely raises the bodywork off
# the wheels (long struts) instead of silently re-anchoring the art to
# wherever the wheels are (the 2026-07-20 "ride height does nothing" bug:
# body drawn at axle line + chassis center rh above axles cancel exactly)
const BIKE_ART_DROP := 8.0
var BIKE_ART := [  # [fill color, polygon] — painted in this order (not a const: Godot won't const-fold constructed objects)
	[Color("#6b7480"), PackedVector2Array([Vector2(104.47, 106.22), Vector2(154.60, 112.27), Vector2(147.33, 142.06), Vector2(146.69, 144.16), Vector2(145.83, 146.13), Vector2(144.76, 147.96), Vector2(143.52, 149.63), Vector2(142.10, 151.15), Vector2(140.53, 152.50), Vector2(138.83, 153.66), Vector2(137.02, 154.64), Vector2(135.10, 155.41), Vector2(133.10, 155.96), Vector2(131.04, 156.30), Vector2(128.92, 156.40), Vector2(126.78, 156.26), Vector2(124.62, 155.86), Vector2(112.42, 152.88), Vector2(110.32, 152.24), Vector2(108.35, 151.38), Vector2(106.52, 150.31), Vector2(104.85, 149.07), Vector2(103.33, 147.65), Vector2(101.98, 146.08), Vector2(100.82, 144.38), Vector2(99.84, 142.57), Vector2(99.07, 140.65), Vector2(98.52, 138.65), Vector2(98.18, 136.59), Vector2(98.08, 134.47), Vector2(98.22, 132.33), Vector2(98.62, 130.17), Vector2(104.47, 106.21)])],   # engine + cases
	[Color("#3b4149"), PackedVector2Array([Vector2(173.08, 110.86), Vector2(158.77, 75.89), Vector2(171.42, 68.69), Vector2(185.73, 103.66)])],   # steering head
	[Color("#3b4149"), PackedVector2Array([Vector2(160.38, 67.52), Vector2(147.01, 64.17), Vector2(143.77, 77.14), Vector2(157.14, 80.49)])],   # bar clamp
	[Color("#d8322e"), PackedVector2Array([Vector2(136.53, 102.80), Vector2(136.46, 102.99), Vector2(136.25, 103.52), Vector2(135.90, 104.35), Vector2(135.43, 105.40), Vector2(134.84, 106.65), Vector2(134.14, 108.01), Vector2(133.32, 109.45), Vector2(132.41, 110.91), Vector2(131.40, 112.34), Vector2(130.29, 113.68), Vector2(129.11, 114.87), Vector2(127.85, 115.87), Vector2(126.52, 116.62), Vector2(125.12, 117.06), Vector2(123.45, 117.32), Vector2(121.34, 117.55), Vector2(118.89, 117.75), Vector2(116.18, 117.93), Vector2(113.31, 118.08), Vector2(110.36, 118.22), Vector2(107.42, 118.33), Vector2(104.58, 118.42), Vector2(101.93, 118.49), Vector2(99.57, 118.55), Vector2(97.57, 118.59), Vector2(96.04, 118.62), Vector2(95.05, 118.64), Vector2(94.70, 118.64), Vector2(89.95, 118.64), Vector2(89.58, 118.30), Vector2(88.54, 117.32), Vector2(86.88, 115.81), Vector2(84.70, 113.84), Vector2(82.05, 111.50), Vector2(79.03, 108.89), Vector2(75.69, 106.08), Vector2(72.13, 103.18), Vector2(68.40, 100.26), Vector2(64.60, 97.42), Vector2(60.78, 94.73), Vector2(57.03, 92.30), Vector2(53.42, 90.21), Vector2(50.03, 88.54), Vector2(46.76, 87.29), Vector2(43.50, 86.35), Vector2(40.29, 85.70), Vector2(37.16, 85.30), Vector2(34.15, 85.11), Vector2(31.30, 85.09), Vector2(28.64, 85.21), Vector2(26.22, 85.43), Vector2(24.06, 85.71), Vector2(22.22, 86.03), Vector2(20.72, 86.34), Vector2(19.60, 86.60), Vector2(18.90, 86.79), Vector2(18.66, 86.86), Vector2(15.65, 82.83), Vector2(15.94, 82.78), Vector2(16.75, 82.64), Vector2(18.03, 82.43), Vector2(19.69, 82.16), Vector2(21.68, 81.84), Vector2(23.92, 81.48), Vector2(26.35, 81.11), Vector2(28.89, 80.72), Vector2(31.48, 80.35), Vector2(34.05, 79.99), Vector2(36.53, 79.67), Vector2(38.85, 79.39), Vector2(40.94, 79.17), Vector2(42.74, 79.03), Vector2(44.51, 79.02), Vector2(46.54, 79.17), Vector2(48.79, 79.48), Vector2(51.19, 79.90), Vector2(53.71, 80.43), Vector2(56.29, 81.04), Vector2(58.90, 81.70), Vector2(61.47, 82.40), Vector2(63.97, 83.12), Vector2(66.34, 83.83), Vector2(68.54, 84.51), Vector2(70.52, 85.14), Vector2(72.23, 85.70), Vector2(73.63, 86.16), Vector2(75.26, 86.61), Vector2(77.64, 87.13), Vector2(80.69, 87.72), Vector2(84.31, 88.35), Vector2(88.42, 89.03), Vector2(92.92, 89.72), Vector2(97.73, 90.43), Vector2(102.75, 91.15), Vector2(107.90, 91.84), Vector2(113.08, 92.52), Vector2(118.21, 93.15), Vector2(123.20, 93.74), Vector2(127.96, 94.26), Vector2(132.39, 94.71), Vector2(136.52, 102.79)])],   # rear fender
	[Color("#1d1d24"), PackedVector2Array([Vector2(65.74, 77.39), Vector2(126.33, 92.23), Vector2(125.69, 95.19), Vector2(125.33, 96.47), Vector2(124.84, 97.68), Vector2(124.21, 98.80), Vector2(123.48, 99.83), Vector2(122.63, 100.76), Vector2(121.70, 101.59), Vector2(120.68, 102.31), Vector2(119.58, 102.91), Vector2(118.43, 103.39), Vector2(117.22, 103.74), Vector2(115.97, 103.95), Vector2(114.69, 104.01), Vector2(113.39, 103.93), Vector2(112.08, 103.69), Vector2(73.25, 94.18), Vector2(72.02, 93.81), Vector2(70.87, 93.30), Vector2(69.80, 92.69), Vector2(68.81, 91.96), Vector2(67.91, 91.14), Vector2(67.11, 90.23), Vector2(66.42, 89.24), Vector2(65.83, 88.18), Vector2(65.36, 87.06), Vector2(65.02, 85.90), Vector2(64.80, 84.69), Vector2(64.71, 83.46), Vector2(64.77, 82.20), Vector2(64.97, 80.93), Vector2(65.74, 77.38)])],   # seat
	[Color("#d8322e"), PackedVector2Array([Vector2(167.42, 111.54), Vector2(125.12, 111.54), Vector2(123.96, 111.31), Vector2(122.95, 110.66), Vector2(122.08, 109.64), Vector2(121.37, 108.33), Vector2(120.81, 106.79), Vector2(120.41, 105.07), Vector2(120.18, 103.23), Vector2(120.12, 101.35), Vector2(120.24, 99.47), Vector2(120.53, 97.67), Vector2(121.02, 96.00), Vector2(121.69, 94.52), Vector2(122.55, 93.31), Vector2(123.62, 92.41), Vector2(152.55, 74.61), Vector2(154.08, 73.89), Vector2(155.60, 73.61), Vector2(157.09, 73.74), Vector2(158.53, 74.25), Vector2(159.92, 75.13), Vector2(161.22, 76.35), Vector2(162.43, 77.89), Vector2(163.53, 79.71), Vector2(164.50, 81.81), Vector2(165.33, 84.15), Vector2(165.99, 86.71), Vector2(166.48, 89.47), Vector2(166.78, 92.40), Vector2(166.87, 95.48), Vector2(166.86, 97.34), Vector2(166.85, 99.13), Vector2(166.86, 100.86), Vector2(166.86, 102.50), Vector2(166.88, 104.05), Vector2(166.90, 105.49), Vector2(166.93, 106.80), Vector2(166.97, 107.98), Vector2(167.02, 109.02), Vector2(167.07, 109.89), Vector2(167.14, 110.59), Vector2(167.22, 111.11), Vector2(167.31, 111.43), Vector2(167.41, 111.54)])],   # tank + shroud
	[Color("#d8322e"), PackedVector2Array([Vector2(165.94, 121.37), Vector2(167.75, 118.48), Vector2(169.76, 115.74), Vector2(171.96, 113.16), Vector2(174.34, 110.75), Vector2(176.90, 108.52), Vector2(179.61, 106.48), Vector2(182.48, 104.64), Vector2(185.48, 103.01), Vector2(188.61, 101.60), Vector2(191.86, 100.43), Vector2(195.22, 99.50), Vector2(198.67, 98.82), Vector2(202.21, 98.40), Vector2(205.83, 98.26), Vector2(207.28, 98.28), Vector2(208.71, 98.35), Vector2(210.13, 98.46), Vector2(211.54, 98.61), Vector2(212.94, 98.81), Vector2(214.32, 99.05), Vector2(215.69, 99.33), Vector2(217.05, 99.65), Vector2(218.39, 100.01), Vector2(219.71, 100.41), Vector2(221.02, 100.85), Vector2(222.31, 101.32), Vector2(223.58, 101.83), Vector2(224.83, 102.38), Vector2(232.96, 99.76), Vector2(231.24, 98.75), Vector2(229.49, 97.81), Vector2(227.69, 96.94), Vector2(225.86, 96.13), Vector2(223.99, 95.39), Vector2(222.09, 94.72), Vector2(220.15, 94.13), Vector2(218.19, 93.61), Vector2(216.19, 93.16), Vector2(214.17, 92.80), Vector2(212.12, 92.51), Vector2(210.04, 92.30), Vector2(207.95, 92.17), Vector2(205.83, 92.13), Vector2(201.26, 92.33), Vector2(196.79, 92.91), Vector2(192.45, 93.87), Vector2(188.26, 95.18), Vector2(184.22, 96.82), Vector2(180.36, 98.78), Vector2(176.69, 101.05), Vector2(173.23, 103.60), Vector2(170.00, 106.42), Vector2(167.00, 109.50), Vector2(164.27, 112.81), Vector2(161.81, 116.34), Vector2(159.65, 120.08), Vector2(157.79, 124.00), Vector2(165.95, 121.37)])],   # front fender
]

func _draw() -> void:
	# the whole layer is drawn under the zoom scale, like ctx.scale(s, s)
	var s := GameState.current_scale()
	xf_reset(Transform2D().scaled(Vector2(s, s)))
	draw_edit_chrome()   # green editable-surface line + locked-area overlay
	draw_test_overlay()  # editor test run: trail + scrubbed ghost + sim arcs
	draw_mines()         # placed hazards — over terrain, under the bike
	draw_tramps()        # trampolines — same layer: over terrain, under the bike
	draw_flags()
	draw_ghost()         # the best run's translucent rider — under the real bike
	draw_dirt()          # kicked-up dirt flies BEHIND the bike
	draw_bike()
	draw_bike_debris()   # crash wreckage — flying bike parts over the terrain
	draw_explosions()    # mine boom flash + shockwave — over everything

# ---- REAR-WHEEL DIRT SPRAY ----------------------------------------------
# Little dirt flecks kicked out behind the rear tire while it drives on a
# surface — pure decoration, simulated here in the render layer (nothing
# reads them back). Amount and energy follow the throttle; all the feel
# knobs live in tune.gd (dirt_*). main.gd ticks this once per frame.
var DIRT_COLORS := [  # terrain-dirt browns (not a const: Godot won't const-fold constructed objects)
	Color("#7c4a2b"), Color("#8a5633"), Color("#5d3a22"), Color("#c98f55")]
var dirt_parts: Array = []   # each: {x, y, vx, vy, life, max_life, r, c}
var dirt_accum := 0.0        # fractional flecks owed (rate * dt carries across frames)

# ---- MINE EXPLOSIONS (2026-07-20): hitting a mine is an arcade kill —
# a geyser of dirt + a flash + a shockwave ring at the MINE (the bike is
# already respawning elsewhere while this plays; the effect is anchored
# to the world, not the rider). Flecks ride the existing dirt_parts sim
# (gravity, ground-settle, fade all come free); the flash/ring live here.
var explosions: Array = []   # each: {x, y, t}
const EXPL_LIFE := 0.6       # seconds of flash + ring (flecks outlive it)
var EMBER_COLORS := [        # mixed into the dirt: shell shrapnel + sparks
	Color("#e5484d"), Color("#ff9d45"), Color("#3a3d46")]

func spawn_explosion(wx: float, wy: float) -> void:
	explosions.push_back({"x": wx, "y": wy, "t": 0.0})
	# the geyser: a buried charge throws its dirt UP and out, not sideways
	for i in Tune.mine_expl_flecks:
		if dirt_parts.size() >= Tune.dirt_max + Tune.mine_expl_flecks:
			break   # soft cap — an explosion may briefly exceed the roost cap
		var ang := randf_range(-PI + 0.35, -0.35)   # upward fan (canvas y is down)
		var spd := randf_range(120.0, Tune.mine_expl_speed)
		var ember := randf() < 0.3
		var c: Color = EMBER_COLORS[randi() % EMBER_COLORS.size()] if ember \
				else DIRT_COLORS[randi() % DIRT_COLORS.size()]
		dirt_parts.push_back({
			"x": wx + randf_range(-4.0, 4.0), "y": wy - 3.0,
			"vx": cos(ang) * spd, "vy": sin(ang) * spd,
			"life": randf_range(0.45, 1.0), "max_life": 1.0,
			"r": 1.5 + randf() * 3.0, "c": c})

func draw_explosions() -> void:
	for e in explosions:
		var k: float = clampf(float(e.t) / EXPL_LIFE, 0.0, 1.0)
		var ex: float = float(e.x) - GameState.cam_x
		var ey: float = float(e.y) - GameState.cam_y
		# hot flash — gone in the first sixth
		if k < 0.16:
			var fk := 1.0 - k / 0.16
			circle_f(ex, ey, 12.0 + 26.0 * (1.0 - fk), Color(1.0, 0.86, 0.55, 0.85 * fk))
		# shockwave rings: ease out, thin and fade — dust outside, heat inside
		var rk := 1.0 - (1.0 - k) * (1.0 - k)
		var rr := 8.0 + 64.0 * rk
		ring(ex, ey, rr, maxf(1.0, 3.2 * (1.0 - k)),
				Color(201.0 / 255.0, 143.0 / 255.0, 85.0 / 255.0, 0.7 * (1.0 - k)))
		ring(ex, ey, rr * 0.62, maxf(1.0, 2.2 * (1.0 - k)),
				Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.45 * (1.0 - k)))

# ---- CRASH DEBRIS (2026-07-22): a tumble crash shatters the bike into
# flying parts instead of freezing under a "CRASH!" banner. Every body
# panel, both wheels and the rider blow outward from the chassis center,
# spin, land in the dirt, then shrink + fade. The pieces ride their own
# little sim (gravity + ground-settle, ticked in dirt_tick) so they outlive
# the 0.35 s tumble and settle while the fresh bike blinks back in. All the
# feel knobs live in tune.gd (crash_debris_*). draw_bike hides the real
# bike for the tumble beat, so this wreckage IS the crash.
var bike_debris: Array = []   # each: {kind, x, y, vx, vy, ang, av, life, max_life,
							  # + poly: pts (centered PackedVector2Array), col
							  # + wheel: r, spin ; + circle: r, col}

# rotate a local offset by the chassis angle (canvas y-down)
func debris_rot(v: Vector2, a: float) -> Vector2:
	var ca := cos(a)
	var sa := sin(a)
	return Vector2(v.x * ca - v.y * sa, v.x * sa + v.y * ca)

# push one debris part: dir is the outward unit vector from the wreck center,
# extra fields (r/spin/pts/col) are merged by the caller before this runs
func debris_launch(d: Dictionary, dir: Vector2, ang: float, bvx: float, bvy: float) -> void:
	var spd: float = Tune.crash_debris_speed * randf_range(0.6, 1.4)
	d["vx"] = dir.x * spd + bvx * Tune.crash_debris_inherit + randf_range(-40.0, 40.0)
	d["vy"] = dir.y * spd + bvy * Tune.crash_debris_inherit \
			- Tune.crash_debris_up * (0.6 + 0.6 * randf())
	d["ang"] = ang
	d["av"] = randf_range(-1.0, 1.0) * Tune.crash_debris_spin
	d["life"] = Tune.crash_debris_life * randf_range(0.8, 1.2)
	d["max_life"] = d["life"]
	bike_debris.push_back(d)

func spawn_bike_debris(b: Bike) -> void:
	if b == null:
		return
	var cx: float = b.chassis.x
	var cy: float = b.chassis.y
	var ca: float = b.chassis.angle
	var bvx: float = b.vx()
	var bvy: float = b.vy()
	# --- body panels: each traced polygon flies as its own rigid chunk.
	# Transform the art into CHASSIS-LOCAL space (the same translate/scale the
	# live bike uses), take each panel's centroid as its pivot, and store the
	# points relative to that pivot so the chunk can spin about itself.
	for piece in BIKE_ART:
		var poly: PackedVector2Array = piece[1]
		var loc := PackedVector2Array()
		var cen := Vector2.ZERO
		for pt in poly:
			var lp := (pt - Vector2(BIKE_ART_CX, BIKE_ART_CY)) * BIKE_ART_S + Vector2(0.0, BIKE_ART_DROP)
			loc.push_back(lp)
			cen += lp
		cen /= float(loc.size())
		var centered := PackedVector2Array()
		for lp in loc:
			centered.push_back(lp - cen)
		var world := Vector2(cx, cy) + debris_rot(cen, ca)
		var dir := (world - Vector2(cx, cy))
		dir = dir.normalized() if dir.length() > 0.001 else Vector2(randf_range(-1.0, 1.0), -1.0).normalized()
		debris_launch({"kind": "poly", "x": world.x, "y": world.y,
				"pts": centered, "col": bike_art_color(piece[0])}, dir, ca, bvx, bvy)
	# --- wheels: fly from their real positions, keep spinning as they tumble
	for wpair in [b.rear, b.front]:
		var w: Dictionary = wpair
		var wpos := Vector2(float(w.x), float(w.y))
		var wdir := (wpos - Vector2(cx, cy))
		wdir = wdir.normalized() if wdir.length() > 0.001 else Vector2(randf_range(-1.0, 1.0), -1.0).normalized()
		debris_launch({"kind": "wheel", "x": wpos.x, "y": wpos.y,
				"r": float(w.r), "spin": b.spin}, wdir, ca, bvx, bvy)
	# --- rider: helmet + torso get thrown too (the classic Dirt Bike yard
	# sale). Local coords are the rider's neutral idle pose, chassis-local.
	var helmet_c := Vector2(5.0, -44.0)
	var hpos := Vector2(cx, cy) + debris_rot(helmet_c, ca)
	var hdir := debris_rot(helmet_c, ca).normalized()
	debris_launch({"kind": "circle", "x": hpos.x, "y": hpos.y,
			"r": 5.5, "col": Tune.rider_helmet_color}, hdir, ca, bvx, bvy)
	var torso_c := Vector2(-5.0, -30.0)
	var tpos := Vector2(cx, cy) + debris_rot(torso_c, ca)
	var tdir := debris_rot(torso_c, ca).normalized()
	debris_launch({"kind": "poly", "x": tpos.x, "y": tpos.y,
			"pts": PackedVector2Array([Vector2(-4.0, -9.0), Vector2(4.0, -9.0),
					Vector2(3.0, 9.0), Vector2(-3.0, 9.0)]),
			"col": Tune.rider_suit_color}, tdir, ca, bvx, bvy)

# a dirt burst kicked up at the impact point — reuses the dirt fleck sim
# (gravity, ground-settle and fade all come free), browner and lower-energy
# than a mine geyser so a crash reads as "ate dirt", not "hit a bomb"
func spawn_crash_dust(wx: float, wy: float) -> void:
	for i in Tune.crash_dust_flecks:
		if dirt_parts.size() >= Tune.dirt_max + Tune.crash_dust_flecks:
			break
		var ang := randf_range(-PI + 0.3, -0.3)   # upward fan (canvas y is down)
		var spd := randf_range(80.0, Tune.crash_dust_speed)
		var c: Color = DIRT_COLORS[randi() % DIRT_COLORS.size()]
		dirt_parts.push_back({
			"x": wx + randf_range(-6.0, 6.0), "y": wy - 2.0,
			"vx": cos(ang) * spd, "vy": sin(ang) * spd,
			"life": randf_range(0.4, 0.9), "max_life": 1.0,
			"r": 1.5 + randf() * 3.0, "c": c})

func draw_bike_debris() -> void:
	for d in bike_debris:
		var f: float = clampf(float(d.life) / float(d.max_life), 0.0, 1.0)
		# hold full size/opacity, then shrink + fade over the final third of life
		var vis: float = clampf(f / 0.34, 0.0, 1.0)
		var sx: float = float(d.x) - GameState.cam_x
		var sy: float = float(d.y) - GameState.cam_y
		if sx < -140.0 or sx > GameState.visible_w() + 140.0:
			continue
		match d.kind:
			"wheel":
				draw_wheel(sx, sy, float(d.spin), maxf(0.5, float(d.r) * vis))
			"circle":
				var cc: Color = d.col
				cc.a = vis
				circle_f(sx, sy, float(d.r) * vis, cc)
			_:
				xf_save()
				xf_translate(sx, sy)
				xf_rotate(float(d.ang))
				xf_scale(vis, vis)
				var pc: Color = d.col
				pc.a = vis
				draw_colored_polygon(d.pts, pc)
				xf_restore()

func dirt_clear() -> void:
	dirt_parts.clear()
	dirt_accum = 0.0
	explosions.clear()
	bike_debris.clear()

func dirt_tick(dt: float) -> void:
	var b: Bike = GameState.bike
	# spawn: rear tire on something, gas past the threshold, bike in control
	if b != null and GameState.state == "riding" and GameState.crash_phase != "tumble" \
			and b.rear.contact and b.throttle > Tune.dirt_min_throttle:
		# 0..1 how far past the threshold the throttle sits — the dirt dial
		var gas: float = (b.throttle - Tune.dirt_min_throttle) \
				/ maxf(1.0 - Tune.dirt_min_throttle, 0.001)
		dirt_accum += Tune.dirt_rate * gas * dt
		while dirt_accum >= 1.0:
			dirt_accum -= 1.0
			if dirt_parts.size() < Tune.dirt_max:
				spawn_dirt(b, gas)
	else:
		dirt_accum = 0.0
	# simulate: gravity, drift, fade; die on timeout or on falling back into
	# real ground (rising through it is fine — that's the kick-up itself)
	var i := dirt_parts.size() - 1
	while i >= 0:
		var p: Dictionary = dirt_parts[i]
		p.vy += Tune.GRAVITY * Tune.dirt_gravity * dt
		p.x += p.vx * dt
		p.y += p.vy * dt
		p.life -= dt
		if p.life <= 0.0 or (p.vy > 0.0 and Track.has_ground_at(p.x) \
				and p.y > Track.ground_y_at(p.x) + 1.5):
			dirt_parts.remove_at(i)
		i -= 1
	# explosion flash/ring timers (their flecks are in dirt_parts above)
	var k := explosions.size() - 1
	while k >= 0:
		explosions[k].t = float(explosions[k].t) + dt
		if float(explosions[k].t) > EXPL_LIFE:
			explosions.remove_at(k)
		k -= 1
	# crash debris: gravity + spin, settle onto the ground instead of raining
	# through it, die on timeout (the draw shrinks/fades them near the end)
	var g: float = Tune.GRAVITY * Tune.crash_debris_gravity
	var di := bike_debris.size() - 1
	while di >= 0:
		var d: Dictionary = bike_debris[di]
		d.vy += g * dt
		d.x += d.vx * dt
		d.y += d.vy * dt
		d.ang += d.av * dt
		if d.kind == "wheel":
			d.spin += d.av * dt   # the tire keeps spinning as the wheel tumbles
		d.life -= dt
		if d.vy > 0.0 and Track.has_ground_at(d.x):
			var gy: float = Track.ground_y_at(d.x)
			if d.y > gy:
				d.y = gy
				d.vy = -d.vy * 0.28   # a small dead bounce
				d.vx *= 0.6
				d.av *= 0.5
		if d.life <= 0.0:
			bike_debris.remove_at(di)
		di -= 1

func spawn_dirt(b: Bike, gas: float) -> void:
	var w: Dictionary = b.rear
	var nx: float = w.nx   # last contact normal, points up out of the surface
	var ny: float = w.ny
	var nl := sqrt(nx * nx + ny * ny)
	if nl < 0.001:
		nx = 0.0
		ny = -1.0
	else:
		nx /= nl
		ny /= nl
	# contact patch: the wheel center pushed down the normal to the tire edge
	# (the rear wheel's own garage radius — roost comes off the actual tire)
	var wr: float = w.r
	var px: float = w.x - nx * (wr - 1.0)
	var py: float = w.y - ny * (wr - 1.0)
	# the engine drives the wheel along +tangent (-ny, nx); roost flies the
	# OPPOSITE way, out behind the tire, inside a random cone
	var ang := atan2(-nx, ny) + randf_range(-Tune.dirt_spread, Tune.dirt_spread)
	var spd: float = Tune.dirt_speed * (0.35 + 0.65 * gas) \
			* (1.0 + randf_range(-Tune.dirt_speed_rand, Tune.dirt_speed_rand))
	var up: float = Tune.dirt_up_kick * (0.3 + 0.7 * randf()) * (0.4 + 0.6 * gas)
	dirt_parts.push_back({
		"x": px, "y": py,
		"vx": cos(ang) * spd + nx * up,
		"vy": sin(ang) * spd + ny * up,
		"life": Tune.dirt_life * randf_range(0.55, 1.0),
		"max_life": Tune.dirt_life,
		"r": Tune.dirt_size + randf() * Tune.dirt_size_rand,
		"c": DIRT_COLORS[randi() % DIRT_COLORS.size()]
	})

func draw_dirt() -> void:
	for p in dirt_parts:
		var a: float = clampf(p.life / p.max_life, 0.0, 1.0)
		var c: Color = p.c
		c.a = a * 0.9                          # fade out as the fleck dies
		var r: float = p.r * (0.55 + 0.45 * a) # and shrink a touch
		circle_f(p.x - GameState.cam_x, p.y - GameState.cam_y, r, c)

# ---- edit mode terrain chrome: a bright green line rides the surface to
# show the track is editable; past the end the unused ground is darkened.
# Camera-dependent every frame, so it lives here rather than in the baked
# terrain chunks.
func draw_edit_chrome() -> void:
	if GameState.state != "edit":
		return
	var vh := GameState.visible_h()
	var x0 := floorf((GameState.cam_x - 12.0) / Track.STEP) * Track.STEP
	var x1 := GameState.cam_x + GameState.visible_w() + 12.0
	# one green line PER STROKE, so the editable-surface glow never bridges
	# a void the eraser carved
	var solid_end := minf(x1, TrackEditor.reach)
	for pass_def in [[7.0, Color(140.0 / 255.0, 1.0, 60.0 / 255.0, 0.30)], [2.5, Color("#8cff3c")]]:
		for st in Track.strokes:
			var e: PackedFloat32Array = st.elevs
			var sx0: float = st.x0
			var sx1 := sx0 + float(e.size() - 1) * Track.STEP
			var ga := maxf(maxf(x0, 0.0), sx0)
			var gb := minf(solid_end, sx1)
			if ga > gb:
				continue
			var gpts := PackedVector2Array()
			var gx := ga
			while gx <= gb:
				gpts.push_back(Vector2(gx - GameState.cam_x, Track.ground_y_at(gx) - GameState.cam_y))
				gx += Track.STEP
			gpts.push_back(Vector2(gb - GameState.cam_x, Track.ground_y_at(gb) - GameState.cam_y))
			if gpts.size() >= 2:
				draw_polyline(gpts, pass_def[1], pass_def[0])
		# platforms get the same glow along their landable TOP surface —
		# the underside isn't editable ground, so it stays unmarked
		for pl in Track.platforms:
			var ptop: PackedFloat32Array = pl.top
			var px0: float = pl.x0
			var px1 := px0 + float(ptop.size() - 1) * Track.STEP
			var pa := maxf(maxf(x0, 0.0), px0)
			var pb := minf(x1, px1)
			if pa > pb:
				continue
			var ja := int(roundf((pa - px0) / Track.STEP))
			var jb := int(roundf((pb - px0) / Track.STEP))
			if jb - ja < 1:
				continue
			var ppts := PackedVector2Array()
			for j in range(ja, jb + 1):
				ppts.push_back(Vector2(px0 + float(j * Track.STEP) - GameState.cam_x,
						Track.BASE_Y - ptop[j] - GameState.cam_y))
			draw_polyline(ppts, pass_def[1], pass_def[0])
		# tunnel floors get the glow too — that's the ridable (and
		# erasable) line of a bore, same as any other surface
		for tn in Track.tunnels:
			var tflr: PackedFloat32Array = tn.flr
			var tx0: float = tn.x0
			var tx1 := tx0 + float(tflr.size() - 1) * Track.STEP
			var ta := maxf(maxf(x0, 0.0), tx0)
			var tb := minf(x1, tx1)
			if ta > tb:
				continue
			var tja := int(roundf((ta - tx0) / Track.STEP))
			var tjb := int(roundf((tb - tx0) / Track.STEP))
			if tjb - tja < 1:
				continue
			var tpts := PackedVector2Array()
			for j in range(tja, tjb + 1):
				tpts.push_back(Vector2(tx0 + float(j * Track.STEP) - GameState.cam_x,
						Track.BASE_Y - tflr[j] - GameState.cam_y))
			draw_polyline(tpts, pass_def[1], pass_def[0])
	# unused ground past the end of the course: locked at the baseline and
	# darkened, sky included, so it reads as "not part of the track yet".
	# The overlay's edge retreats live as the pen extends the course.
	if x1 > TrackEditor.reach:
		draw_rect(Rect2(TrackEditor.reach - GameState.cam_x, 0.0, x1 - TrackEditor.reach, vh),
				Color(8.0 / 255.0, 10.0 / 255.0, 20.0 / 255.0, 0.45))
	# FINISH PAD preview: the flat, uneditable platform that gets appended
	# after the course end on exit — drawn as real-looking dirt (over the
	# locked-area overlay) so the finish mirrors the start instead of the
	# flag floating in space. It rides the course end's height and slides
	# along as the course grows.
	var pad_x := TrackEditor.reach - GameState.cam_x
	var pad_y := Track.ground_y_at(TrackEditor.reach) - GameState.cam_y
	var pad_w: float = Track.FINISH_PLATFORM_W
	draw_rect(Rect2(pad_x, pad_y, pad_w, 110.0), Color("#7c4a2b"))
	draw_rect(Rect2(pad_x, pad_y, pad_w, 5.0), Color("#c98f55"))
	draw_line(Vector2(pad_x, pad_y), Vector2(pad_x + pad_w, pad_y), Color("#8cff3c"), 2.5)
	# ---- ERASER vs tunnels: hovering a tunnel with the eraser lights the
	# whole bore up red — "this click deletes this tunnel". The hit test
	# is TrackEditor.hovered_tunnel, the same one bite_tunnels uses, so
	# the highlight and the deletion can never disagree.
	if TrackEditor.active_tool == "erase" and Modal.active == null \
			and not Track.tunnels.is_empty() \
			and not UI.point_over_ui(GameState.mouse_px, GameState.mouse_py):
		var esc := GameState.current_scale()
		var ewx := GameState.mouse_px / esc + GameState.cam_x
		var ewy := GameState.mouse_py / esc + GameState.cam_y
		var er := lerpf(TrackEditor.ERASE_R_MIN, TrackEditor.ERASE_R_MAX, TrackEditor.eraser_size)
		var doomed = TrackEditor.hovered_tunnel(ewx, ewy, er)
		if doomed != null:
			var dflr: PackedFloat32Array = doomed.flr
			var dx0: float = doomed.x0
			var dpts := PackedVector2Array()
			for j in dflr.size():
				dpts.push_back(Vector2(dx0 + float(j * Track.STEP) - GameState.cam_x,
						Track.BASE_Y - dflr[j] - GameState.cam_y))
			if dpts.size() >= 2:
				draw_polyline(dpts, Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.35), 10.0)
				draw_polyline(dpts, Color("#e5484d"), 3.0)
	# ---- TUNNEL tool chrome: the in-progress node path, plus the pink
	# "this surface can be a mouth" highlight under the cursor — the visual
	# language from the user's mockups (path = blue nodes + segments; a
	# valid entrance/exit flushes a stretch of surface pink).
	if TrackEditor.active_tool == "tunnel" and Modal.active == null:
		var node_c := Color("#4a90d9")
		var tn_pts: Array = TrackEditor.tun_nodes
		if not tn_pts.is_empty():
			var path := PackedVector2Array()
			for p_any in tn_pts:
				var p: Vector2 = p_any
				path.push_back(Vector2(p.x - GameState.cam_x, p.y - GameState.cam_y))
			if path.size() >= 2:
				draw_polyline(path, node_c, 2.5)
			for p in path:
				draw_rect(Rect2(p.x - 3.5, p.y - 3.5, 7.0, 7.0), node_c)
				draw_rect(Rect2(p.x - 1.5, p.y - 1.5, 3.0, 3.0), Color("#dff1ff"))
		if not UI.point_over_ui(GameState.mouse_px, GameState.mouse_py):
			var es := GameState.current_scale()
			var mwx := GameState.mouse_px / es + GameState.cam_x
			var mwy := GameState.mouse_py / es + GameState.cam_y
			var hov := TrackEditor.tunnel_hover(mwx, mwy)
			var hov_kind: String = hov.kind
			var hov_x: float = hov.x
			var hov_y: float = hov.y
			# rubber band from the last placed node to the cursor — blue
			# while the click would land, red while it wouldn't
			if not tn_pts.is_empty():
				var lastp: Vector2 = tn_pts[tn_pts.size() - 1]
				var band_ok := hov_kind != "bad"
				var band_c := Color(74.0 / 255.0, 144.0 / 255.0, 217.0 / 255.0, 0.8) if band_ok \
						else Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.55)
				var band_to := Vector2(hov_x - GameState.cam_x, hov_y - GameState.cam_y) if band_ok \
						else Vector2(mwx - GameState.cam_x, mwy - GameState.cam_y)
				draw_dashed_line(Vector2(lastp.x - GameState.cam_x, lastp.y - GameState.cam_y),
						band_to, band_c, 2.0, 9.0)
			# the pink mouth highlight: a stretch of the snapped surface
			# flushes pink around the snapped point — "your tunnel can
			# open (or close) right here". The surface is whatever the
			# hover snapped to: the ground, or an existing tunnel's FLOOR
			# (tunnel-in-tunnel — a bore may branch off inside a bore).
			if hov_kind == "start" or hov_kind == "exit":
				var hov_tn = hov.get("tn")
				var hl := PackedVector2Array()
				var hgx: float = hov_x - TrackEditor.TUN_HL_W
				while hgx <= hov_x + TrackEditor.TUN_HL_W:
					if hov_tn != null:
						var hflr: PackedFloat32Array = hov_tn.flr
						var hx0: float = hov_tn.x0
						if hgx >= hx0 and hgx <= hx0 + float(hflr.size() - 1) * Track.STEP:
							hl.push_back(Vector2(hgx - GameState.cam_x,
									Track.tunnel_floor_y(hov_tn, hgx) - GameState.cam_y))
					elif Track.has_ground_at(hgx):
						hl.push_back(Vector2(hgx - GameState.cam_x,
								Track.ground_y_at(hgx) - GameState.cam_y))
					hgx += Track.STEP
				if hl.size() >= 2:
					draw_polyline(hl, Color(1.0, 79.0 / 255.0, 216.0 / 255.0, 0.45), 9.0)
					draw_polyline(hl, Color("#ff4fd8"), 4.0)
	# ---- ERASER vs mines: same doomed-highlight contract as tunnels —
	# hovering a mine with the eraser rings it red before the click lands.
	# hovered_mine is the exact test bite_mines uses.
	if TrackEditor.active_tool == "erase" and Modal.active == null \
			and not Track.mines.is_empty() \
			and not UI.point_over_ui(GameState.mouse_px, GameState.mouse_py):
		var mes := GameState.current_scale()
		var mewx := GameState.mouse_px / mes + GameState.cam_x
		var mewy := GameState.mouse_py / mes + GameState.cam_y
		var mer := lerpf(TrackEditor.ERASE_R_MIN, TrackEditor.ERASE_R_MAX, TrackEditor.eraser_size)
		var doomed_m = TrackEditor.hovered_mine(mewx, mewy, mer)
		if doomed_m != null:
			var dmx: float = float(doomed_m.x) - GameState.cam_x
			var dmy: float = float(doomed_m.y) - GameState.cam_y
			ring(dmx, dmy, Tune.mine_body_r + 6.5, 5.0, Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.35))
			ring(dmx, dmy, Tune.mine_body_r + 4.0, 2.0, Color("#e5484d"))
	# ---- MINE tool chrome: a ghost mine at the snapped landing spot while
	# the click would place one, a red x while it wouldn't. mine_snap is
	# the same call mine_click makes, so the preview IS the placement.
	if TrackEditor.active_tool == "mine" and Modal.active == null \
			and not UI.point_over_ui(GameState.mouse_px, GameState.mouse_py):
		var mts := GameState.current_scale()
		var mtwx := GameState.mouse_px / mts + GameState.cam_x
		var mtwy := GameState.mouse_py / mts + GameState.cam_y
		var spot := TrackEditor.mine_snap(mtwx, mtwy)
		if spot.is_empty():
			var bad_c := Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.8)
			var bx: float = mtwx - GameState.cam_x
			var by: float = mtwy - GameState.cam_y
			line(bx - 5.0, by - 5.0, bx + 5.0, by + 5.0, 2.0, bad_c)
			line(bx + 5.0, by - 5.0, bx - 5.0, by + 5.0, 2.0, bad_c)
		else:
			var spx: float = spot.x
			var spy: float = spot.y
			draw_mine(spx - GameState.cam_x, spy - GameState.cam_y, 0.55,
					mine_surface_ang(spx, spy))
	# ---- ERASER vs trampolines: same doomed-highlight contract as mines.
	# hovered_tramp is the exact test bite_tramps uses.
	if TrackEditor.active_tool == "erase" and Modal.active == null \
			and not Track.tramps.is_empty() \
			and not UI.point_over_ui(GameState.mouse_px, GameState.mouse_py):
		var tes := GameState.current_scale()
		var tewx := GameState.mouse_px / tes + GameState.cam_x
		var tewy := GameState.mouse_py / tes + GameState.cam_y
		var ter := lerpf(TrackEditor.ERASE_R_MIN, TrackEditor.ERASE_R_MAX, TrackEditor.eraser_size)
		var doomed_t = TrackEditor.hovered_tramp(tewx, tewy, ter)
		if doomed_t != null:
			var dtx: float = float(doomed_t.x) - GameState.cam_x
			var dty: float = float(doomed_t.y) - Tune.tramp_h * 0.5 - GameState.cam_y
			ring(dtx, dty, Tune.tramp_half_w + 6.5, 5.0, Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.35))
			ring(dtx, dty, Tune.tramp_half_w + 4.0, 2.0, Color("#e5484d"))
	# ---- TRAMPOLINE tool chrome: a ghost trampoline at the snapped spot
	# while the click would place one, a red x while it wouldn't —
	# tramp_snap is the same call tramp_click makes, so the preview IS the
	# placement (the mine tool's exact contract).
	if TrackEditor.active_tool == "tramp" and Modal.active == null \
			and not UI.point_over_ui(GameState.mouse_px, GameState.mouse_py):
		var tts := GameState.current_scale()
		var ttwx := GameState.mouse_px / tts + GameState.cam_x
		var ttwy := GameState.mouse_py / tts + GameState.cam_y
		var tspot := TrackEditor.tramp_snap(ttwx, ttwy)
		if tspot.is_empty():
			var tbad_c := Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.8)
			var tbx: float = ttwx - GameState.cam_x
			var tby: float = ttwy - GameState.cam_y
			line(tbx - 5.0, tby - 5.0, tbx + 5.0, tby + 5.0, 2.0, tbad_c)
			line(tbx + 5.0, tby - 5.0, tbx - 5.0, tby + 5.0, 2.0, tbad_c)
		else:
			var tgg := Track.tramp_geom(tspot)
			draw_tramp(float(tspot.x) - GameState.cam_x, float(tspot.y) - GameState.cam_y,
					0.55, float(tgg.ang), 0.0)
	# ---- map limits: dashed red edges at the LEFT and RIGHT ends of the
	# canvas, with a faint red wash beyond them. (The top/bottom lines died
	# with the unlimited-height rework — there is no floor or ceiling.)
	# Drawn last so the limits stay readable over the locked-area overlay.
	var vw := GameState.visible_w()
	var lim := Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.6)
	var lim_tint := Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.07)
	var x_end := TrackEditor.EDIT_MAX_LEN - GameState.cam_x
	var x_zero := -GameState.cam_x
	if x_end >= 0.0 and x_end <= vw:
		draw_dashed_line(Vector2(x_end, 0.0), Vector2(x_end, vh), lim, 3.0, 14.0)
		draw_rect(Rect2(x_end, 0.0, vw - x_end, vh), lim_tint)
	if x_zero >= 0.0 and x_zero <= vw:
		draw_dashed_line(Vector2(x_zero, 0.0), Vector2(x_zero, vh), lim, 3.0, 14.0)
		draw_rect(Rect2(0.0, 0.0, x_zero, vh), lim_tint)

# ---- MINES: every placed mine in view — BURIED (2026-07-20 playtest art
# direction, user mockup): the ball sits under the dirt, and all the rider
# sees is a low mound of disturbed earth with a sliver of red shell
# showing through. In EDIT mode each mine also shows its kill circle
# (Tune.mine_trigger_r) as a faint red ring, so the designer sees exactly
# what a tire must not touch while spacing hops.
func draw_mines() -> void:
	if Track.mines.is_empty():
		return
	var pad := 24.0
	var x0 := GameState.cam_x - pad
	var x1 := GameState.cam_x + GameState.visible_w() + pad
	var in_edit := GameState.state == "edit"
	for m in Track.mines:
		if not Track.detonated.is_empty() and Track.mine_detonated(m):
			continue   # blown this run — the explosion ate it
		var mx: float = m.x
		if mx < x0 or mx > x1:
			continue
		var my: float = m.y
		var sx := mx - GameState.cam_x
		var sy := my - GameState.cam_y
		draw_mine(sx, sy, 1.0, mine_surface_ang(mx, my))
		if in_edit:
			ring(sx, sy, Tune.mine_trigger_r, 1.2, Color(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0, 0.35))

# the local lean of the surface a mine is buried in, so the mound lies
# ALONG a hillside instead of jutting level out of it — sampled via
# Track.nearest_surface_y (the same nearest-surface rule mine_snap and
# the flush re-snap use), so a mine on a platform reads the platform,
# not the valley floor below
func mine_surface_ang(mx: float, my: float) -> float:
	var y0 := Track.nearest_surface_y(mx - 8.0, my)
	var y1 := Track.nearest_surface_y(mx + 8.0, my)
	if is_nan(y0) or is_nan(y1):
		return 0.0
	return atan2(y1 - y0, 16.0)

# one buried mine at screen-space (sx, sy), leaned by `ang` to lie along
# its surface — `alpha` < 1 draws the editor's placement ghost. Kept
# chunky and procedural like everything else; the hand-drawn art pass
# will replace it.
func draw_mine(sx: float, sy: float, alpha: float, ang: float) -> void:
	xf_save()
	xf_translate(sx, sy)
	xf_rotate(ang)
	# the mound: a low dome of freshly disturbed dirt over the buried ball
	# (darker than the sunlit crust — it's been dug up). The base corners
	# sit a few px BELOW the surface line, so on a curved crest (where a
	# straight base chord would leave daylight under the edges) the mound
	# stays visually rooted in the dirt.
	var mound := PackedVector2Array()
	mound.push_back(Vector2(-13.5, 2.8))
	for i in 13:
		var t := float(i) / 12.0 * PI
		mound.push_back(Vector2(-cos(t) * 13.0, -sin(t) * 5.4))
	mound.push_back(Vector2(13.5, 2.8))
	draw_colored_polygon(mound, Color(138.0 / 255.0, 86.0 / 255.0, 51.0 / 255.0, alpha))
	# crust catch-light along the crown, so the bump reads in silhouette
	var crown := PackedVector2Array()
	for i in 9:
		var t := PI * 0.18 + float(i) / 8.0 * PI * 0.64
		crown.push_back(Vector2(-cos(t) * 13.0, -sin(t) * 5.4 - 0.4))
	draw_polyline(crown, Color(201.0 / 255.0, 143.0 / 255.0, 85.0 / 255.0, 0.9 * alpha), 1.6)
	# the tell: a sliver of red shell showing through the top of the mound
	var rim := PackedVector2Array()
	var core := PackedVector2Array()
	for i in 12:
		var a := TAU * float(i) / 12.0
		rim.push_back(Vector2(cos(a) * 4.4, -2.7 + sin(a) * 2.5))
		core.push_back(Vector2(cos(a) * 3.0, -2.7 + sin(a) * 1.6))
	draw_colored_polygon(rim, Color(122.0 / 255.0, 27.0 / 255.0, 32.0 / 255.0, alpha))
	draw_colored_polygon(core, Color(216.0 / 255.0, 50.0 / 255.0, 46.0 / 255.0, alpha))
	circle_f(-1.1, -3.3, 0.8, Color(1.0, 0.75, 0.7, 0.6 * alpha))
	xf_restore()

# ---- TRAMPOLINES: every placed trampoline in view — a classic backyard
# frame: splayed steel legs, safety-pad caps at the frame rails, springs,
# and a taut navy mat that visibly BOWS when hit. The bow is driven by
# the runtime `flex` key bike.gd writes on mat contact (0..1); it decays
# here in the render layer (pure decoration — physics reads the flat mat
# line from Track.tramp_geom regardless of how bent the drawing is).
func draw_tramps() -> void:
	if Track.tramps.is_empty():
		return
	var pad := 40.0
	var x0 := GameState.cam_x - pad
	var x1 := GameState.cam_x + GameState.visible_w() + pad
	var dt := get_process_delta_time()
	for tr in Track.tramps:
		var tx: float = tr.x
		var flex := float(tr.get("flex", 0.0))
		if flex > 0.0:
			# decay runs for every mat, on-screen or not — a bounce at the
			# screen edge shouldn't freeze mid-sag until it scrolls back
			flex = maxf(0.0, flex - dt * 3.5)
			tr.flex = flex
		if tx < x0 or tx > x1:
			continue
		var g := Track.tramp_geom(tr)
		draw_tramp(tx - GameState.cam_x, float(tr.y) - GameState.cam_y, 1.0, float(g.ang), flex)

# one trampoline at screen-space anchor (sx, sy) — the anchor is the
# point ON the surface; the mat rides Tune.tramp_h above it. Leaned by
# `ang` to stand along its surface, `alpha` < 1 draws the editor's
# placement ghost, `flex` 0..1 bows the mat by up to tramp_sag_max px.
# Chunky and procedural like draw_mine; the hand-drawn art pass will
# replace it.
func draw_tramp(sx: float, sy: float, alpha: float, ang: float, flex: float) -> void:
	xf_save()
	xf_translate(sx, sy)
	xf_rotate(ang)
	var hw: float = Tune.tramp_half_w
	var h: float = Tune.tramp_h
	var leg_c := Color(69.0 / 255.0, 76.0 / 255.0, 92.0 / 255.0, alpha)
	var leg_hi := Color(122.0 / 255.0, 132.0 / 255.0, 150.0 / 255.0, 0.8 * alpha)
	# splayed legs, feet planted just inside the frame ends (a slight
	# inward lean reads "stable"), with little ground feet
	for side in [-1.0, 1.0]:
		var sgn: float = side
		var top_x := sgn * (hw - 3.0)
		var foot_x := sgn * (hw - 9.0)
		line(top_x, -h + 3.0, foot_x, 0.0, 3.0, leg_c)
		line(top_x, -h + 3.0, foot_x, 0.0, 1.2, leg_hi)
		line(foot_x - 3.5, 0.0, foot_x + 3.5, 0.0, 2.0, leg_c)
	# frame-rail safety pads: rounded caps at the mat's ends
	var pad_c := Color(44.0 / 255.0, 53.0 / 255.0, 80.0 / 255.0, alpha)
	var pad_hi := Color(90.0 / 255.0, 127.0 / 255.0, 208.0 / 255.0, 0.9 * alpha)
	circle_f(-hw, -h, 3.4, pad_c)
	circle_f(hw, -h, 3.4, pad_c)
	circle_f(-hw - 0.8, -h - 0.8, 1.2, pad_hi)
	circle_f(hw - 0.8, -h - 0.8, 1.2, pad_hi)
	# springs: short diagonals from each pad in to the mat's edge
	var spring_c := Color(154.0 / 255.0, 163.0 / 255.0, 178.0 / 255.0, 0.9 * alpha)
	var sag := flex * Tune.tramp_sag_max
	var mat_x0 := -hw + 5.5
	var mat_x1 := hw - 5.5
	line(-hw + 2.0, -h, mat_x0, -h + sag * 0.25, 1.4, spring_c)
	line(hw - 2.0, -h, mat_x1, -h + sag * 0.25, 1.4, spring_c)
	# the mat: a taut line that bows by `sag` at its center when hit
	var mat := PackedVector2Array()
	var sheen := PackedVector2Array()
	for i in 13:
		var t := float(i) / 12.0
		var mx := lerpf(mat_x0, mat_x1, t)
		var my := -h + sag * 0.25 + sin(t * PI) * sag * 0.75
		mat.push_back(Vector2(mx, my))
		sheen.push_back(Vector2(mx, my - 1.3))
	draw_polyline(mat, Color(34.0 / 255.0, 48.0 / 255.0, 82.0 / 255.0, alpha), 3.0)
	draw_polyline(sheen, Color(90.0 / 255.0, 127.0 / 255.0, 208.0 / 255.0, 0.55 * alpha), 1.2)
	xf_restore()

# FLAG LANGUAGE (multi-lap, 2026-07-13): the green flag marks THE start —
# lap 1 only. A lap crossing is an overhead LAP BANNER strung between two
# poles. The checkered flag appears only when crossing the line actually
# ends the race (the final lap). Marker swaps stay stitch-invisible: each
# type only toggles either off-screen (the seam marker flips banner ->
# checkered while it's a full lap away) or at the exact frame its real/
# echo twin teleports out of the same screen position.
func draw_flags() -> void:
	var start_fx := Track.START_PLATFORM_W
	if GameState.state == "edit":
		# the editor keeps the classic pair: green start flag + checkered at
		# the pad, ghosting while a stroke extends the course past it
		draw_flag(start_fx, Track.ground_y_at(start_fx), Color("#57c25a"), false, 1.0)
		var finish_ghost: bool = TrackEditor.drawing and TrackEditor.last_x > Track.finish_x
		draw_flag(Track.finish_x, Track.ground_y_at(Track.finish_x), Color.WHITE, true,
				0.25 if finish_ghost else 1.0)
		return
	var multi := Track.track_laps > 1
	if not multi or GameState.lap == 1:
		draw_flag(start_fx, Track.ground_y_at(start_fx), Color("#57c25a"), false, 1.0)   # start
	var fin_gy := Track.ground_y_at(Track.finish_x)
	if not multi:
		draw_flag(Track.finish_x, fin_gy, Color.WHITE, true, 1.0)   # classic single-lap finish
		return
	# the seam marker: a lap banner between laps, checkered only when
	# crossing it ends the race
	if GameState.lap < Track.track_laps:
		draw_lap_banner(Track.finish_x, fin_gy)
	else:
		draw_flag(Track.finish_x, fin_gy, Color.WHITE, true, 1.0)
	# behind the start line: the echo of whatever was just crossed — always
	# a banner (a checkered crossing would have ended the race), and nothing
	# on lap 1 (nothing has been crossed yet)
	if GameState.lap > 1:
		var dx := Track.finish_x - Track.start_x
		var dy := Track.ground_y_at(Track.start_x) - fin_gy
		draw_lap_banner(Track.finish_x - dx, fin_gy + dy)

# the LAP GATE: a red/white striped banner strung overhead between two
# poles — reads "checkpoint", not "finish". Centered on the crossing line;
# both feet land on the flat start/finish pads by construction, so the
# poles always stand level.
func draw_lap_banner(wx: float, gy_world: float) -> void:
	var sx := wx - GameState.cam_x
	if sx < -140.0 or sx > GameState.visible_w() + 140.0:
		return
	var gy := gy_world - GameState.cam_y
	var half := 46.0
	var top := gy - 96.0
	var bh := 20.0
	line(sx - half, gy, sx - half, top + bh, 4.0, Color("#d9dde2"))
	line(sx + half, gy, sx + half, top + bh, 4.0, Color("#d9dde2"))
	var cells := 8
	var cw := half * 2.0 / cells
	for i in cells:
		draw_rect(Rect2(sx - half + i * cw, top, cw, bh),
				Color("#e5484d") if i % 2 == 0 else Color("#f4f4f6"))
	line(sx - half, top, sx + half, top, 1.5, Color("#3b4149"))
	line(sx - half, top + bh, sx + half, top + bh, 1.5, Color("#3b4149"))

func draw_flag(wx: float, gy_world: float, color: Color, checkered: bool, alpha: float) -> void:
	var sx := wx - GameState.cam_x
	if sx < -80.0 or sx > GameState.visible_w() + 80.0:
		return
	var gy := gy_world - GameState.cam_y
	line(sx, gy, sx, gy - 86.0, 4.0, Color("#d9dde2", alpha))
	if checkered:
		for r in 4:
			for c in 7:
				var cell := Color("#16161c") if (r + c) % 2 == 1 else Color("#f4f4f6")
				cell.a = alpha
				draw_rect(Rect2(sx + 2.0 + c * 9.0, gy - 86.0 + r * 9.0, 9.0, 9.0), cell)
	else:
		var fc := color
		fc.a = alpha
		draw_colored_polygon(PackedVector2Array([
			Vector2(sx + 2.0, gy - 86.0), Vector2(sx + 46.0, gy - 76.0), Vector2(sx + 2.0, gy - 62.0)]), fc)

func draw_wheel(sx: float, sy: float, spin: float, r := 13.0) -> void:
	# open wheel, styled after dirt_bike.svg: dark knobby tire ring, bright
	# rim just inside it, small dark hub — you can see through the middle.
	# Everything scales with the wheel's garage radius (s = 1 on the stock
	# 13px wheel), so a monster wheel gets a fat tire and a clown wheel a
	# thin one instead of the proportions falling apart.
	var s := r / 13.0
	ring(sx, sy, r - 1.8 * s, 3.6 * s, Tune.wheel_tire_color)     # tire
	ring(sx, sy, 9.4 * s, maxf(1.0, 1.6 * s), Tune.wheel_rim_color)  # rim
	var spokes: int = Tune.wheel_spoke_count                     # 0 = none (classic floating look)
	if Tune.wheel_spokes_visible and spokes > 0:                # spokes (thin, for spin feedback)
		var sw := maxf(0.5, Tune.wheel_spoke_width * s)
		for i in spokes:
			var a := spin + i * (PI / float(spokes))            # evenly spaced diameters
			line(sx - cos(a) * 9.0 * s, sy - sin(a) * 9.0 * s,
					sx + cos(a) * 9.0 * s, sy + sin(a) * 9.0 * s,
					sw, Tune.wheel_spoke_color)
	circle_f(sx, sy, 3.6 * s, Tune.wheel_hub_color)              # hub

# BIKE_ART bakes each panel's stock color; those hex values double as stable
# KEYS into the live bodywork knobs, so the giant geometry array never has to
# change. Defaults in tune.gd match these, so this is identity until retuned.
func bike_art_color(base: Color) -> Color:
	if base.is_equal_approx(Color("#d8322e")):
		return Tune.bike_body_color
	if base.is_equal_approx(Color("#3b4149")):
		return Tune.bike_frame_color
	if base.is_equal_approx(Color("#6b7480")):
		return Tune.bike_engine_color
	if base.is_equal_approx(Color("#1d1d24")):
		return Tune.bike_seat_color
	return base

func draw_bike() -> void:
	# vaporized by a mine: for the short pre-respawn beat the explosion IS
	# the bike — nothing to draw until it drops back in
	if GameState.crash_phase == "gone":
		return
	# tumble crash: the bike has blown apart into bike_debris — hide the intact
	# bike so the flying wreckage stands in for it until the respawn blink
	if GameState.crash_phase == "tumble":
		return
	# brief blink right after a crash respawn (already controllable)
	if GameState.crash_phase == "blink" and int(GameState.crash_t * 12.0) % 2 == 0:
		return
	var b: Bike = GameState.bike
	if b == null:
		return
	var ch: Dictionary = b.chassis
	var p: Dictionary = b.prev
	var a := GameState.render_alpha
	# draw at positions interpolated between the last two physics steps —
	# this keeps motion silky even when frames and physics steps misalign
	var chx := lerpf(p.x, ch.x, a)
	var chy := lerpf(p.y, ch.y, a)
	var ch_ang := lerpf(p.angle, ch.angle, a)
	var rwx := lerpf(p.rx, b.rear.x, a)
	var rwy := lerpf(p.ry, b.rear.y, a)
	var fwx := lerpf(p.fx, b.front.x, a)
	var fwy := lerpf(p.fy, b.front.y, a)

	draw_wheel(rwx - GameState.cam_x, rwy - GameState.cam_y, b.spin, b.rear.r)
	draw_wheel(fwx - GameState.cam_x, fwy - GameState.cam_y, b.spin, b.front.r)

	xf_save()
	xf_translate(chx - GameState.cam_x, chy - GameState.cam_y)
	xf_rotate(ch_ang)

	# suspension struts reach from the frame to wherever the wheels actually are
	var cos_a := cos(ch_ang)
	var sin_a := sin(ch_ang)
	var rdx := rwx - chx
	var rdy := rwy - chy
	var rlx := rdx * cos_a + rdy * sin_a
	var rly := -rdx * sin_a + rdy * cos_a
	var fdx := fwx - chx
	var fdy := fwy - chy
	var flx := fdx * cos_a + fdy * sin_a
	var fly := -fdx * sin_a + fdy * cos_a
	if Tune.bike_struts_show:                            # off = wheels float free (classic look)
		line(rlx, rly, -7.0, -1.0, Tune.bike_swingarm_width, Tune.bike_swingarm_color)    # swingarm
		line(flx, fly, 15.0, -9.0, Tune.bike_fork_width, Tune.bike_fork_color)            # front fork

	# ---- body artwork (traced from dirt_bike.svg), anchored to the CHASSIS
	# CENTER by the art's own fixed axle drop — fenders, seat, tank, engine,
	# steering head. The physics center rides bike_ride_h above the wheels,
	# so a monster stance visibly jacks the whole body up on long struts and
	# a slammed one sits in the weeds. (Do NOT anchor by bike_ride_h here:
	# that re-glues the art to the wheels and cancels the rise exactly.)
	xf_translate(0.0, BIKE_ART_DROP)
	xf_save()
	xf_scale(BIKE_ART_S, BIKE_ART_S)
	xf_translate(-BIKE_ART_CX, -BIKE_ART_CY)
	for piece in BIKE_ART:
		draw_colored_polygon(piece[1], bike_art_color(piece[0]))
	xf_restore()

	# ---- rider (leans with throttle / brake; crouches into the hop preload —
	# the shoulders sink a touch more than the hips so the torso visibly
	# compresses, selling the "body as a spring" wind-up before the launch)
	var lean_f := b.throttle * 0.5 - b.brake * 0.6
	var squat: float = b.hop_squat
	var hip_x := -10.0
	var hip_y := -24.0 + squat * 4.0   # seat top sits higher on the new bodywork
	var sh_x := hip_x + 10.0 + lean_f * 8.0
	var sh_y := hip_y - 13.0 + absf(lean_f) * 2.0 + squat * 3.0
	line(hip_x, hip_y, 0.0, -11.0, 4.0, Tune.rider_pants_color)    # thigh
	line(0.0, -11.0, -2.0, -3.0, 4.0, Tune.rider_pants_color)      # shin
	draw_rect(Rect2(-6.0, -6.0, 9.0, 5.0), Tune.rider_gear_color)  # boot
	line(hip_x, hip_y, sh_x, sh_y, 6.0, Tune.rider_suit_color)     # torso
	line(sh_x, sh_y, 6.0, -27.0, 4.0, Tune.rider_suit_color)       # arm to the bars
	draw_rect(Rect2(4.0, -30.0, 6.0, 5.0), Tune.rider_gear_color)  # glove
	var hd_x := sh_x + 5.0 + lean_f * 3.0
	var hd_y := sh_y - 7.0
	circle_f(hd_x, hd_y, 5.5, Tune.rider_helmet_color)            # helmet
	draw_rect(Rect2(hd_x + 1.0, hd_y - 2.5, 5.0, 4.0), Tune.rider_visor_color)  # visor

	xf_restore()

# the ghost rider: the best run replayed at Game.time as a translucent,
# single-tint silhouette of the bike + rider. Drawn right before the real
# bike (so the player draws on top). Wheels sit at their suspension rest
# spots — the recording only carries the chassis pose.
func draw_ghost() -> void:
	if GameState.ghost == null:
		return
	if GameState.state != "riding" and GameState.state != "finished":
		return
	var p = GhostRec.ghost_pose_at(GameState.ghost, GameState.time)
	if p == null:
		return
	var sx: float = p.x - GameState.cam_x
	var sy: float = p.y - GameState.cam_y
	if sx < -120.0 or sx > GameState.visible_w() + 120.0:
		return   # off screen
	# the ghost wears the build it was RECORDED on (stored in the ghost
	# dict since 2026-07-20) — race your monster-truck record on a unicycle
	# and the monster truck is what haunts you
	draw_ghost_pose(sx, sy, p.angle, Color("#dff1ff", 0.4), GameState.ghost.get("bike"))

# one translucent bike + rider silhouette at a screen-space pose — shared
# by the racing ghost above and the editor's test-run scrubber. Wheels sit
# at their suspension rest spots (recordings only carry the chassis pose).
# `build` is an optional garage-build dict (the ghost's recorded bike):
# geometry comes from it when present, else from the CURRENT garage build —
# the right default for the test scrubber (a just-ridden run) and the
# legacy behavior for ghosts recorded before builds were stored.
func draw_ghost_pose(sx: float, sy: float, ang: float, tint: Color, build = null) -> void:
	var ra: float = Tune.bike_rear_arm
	var fa: float = Tune.bike_front_arm
	var rr: float = Tune.bike_rear_r
	var fr: float = Tune.bike_front_r
	var rh: float = Tune.bike_ride_h
	if build is Dictionary:
		ra = float(build.get("rearArm", ra))
		fa = float(build.get("frontArm", fa))
		rr = float(build.get("rearR", rr))
		fr = float(build.get("frontR", fr))
		rh = float(build.get("rideH", rh))
	xf_save()
	xf_translate(sx, sy)
	xf_rotate(ang)
	# wheels (outlines only — see-through, reads as "not really there")
	for pair in [[-ra, rr], [fa, fr]]:
		var arm: float = pair[0]
		var gr: float = pair[1]
		draw_arc(Vector2(arm, rh),
				gr - 1.8 * (gr / 13.0), 0.0, TAU, 40, tint, 3.0)
	# rider silhouette (same pose the real rider idles in)
	line(-10.0, -16.0, 2.0, -29.0, 5.0, tint)   # torso
	circle_f(7.0, -36.0, 5.5, tint)             # helmet
	# bike body: the traced artwork, flattened to one ghostly tint —
	# anchored to the chassis center like the real bike (BIKE_ART_DROP),
	# while the wheel outlines above sit at the build's true rest spots
	xf_translate(0.0, BIKE_ART_DROP)
	xf_scale(BIKE_ART_S, BIKE_ART_S)
	xf_translate(-BIKE_ART_CX, -BIKE_ART_CY)
	for piece in BIKE_ART:
		draw_colored_polygon(piece[1], tint)
	xf_restore()

# ---- TEST RUN overlay (jump-testing rework 2026-07-19): the captured
# run's trail, the scrubbed ghost bike, and TestSim's branch arcs with
# graded landing markers. Editor only; everything world-space under the
# zoom transform, offset by the camera like the rest of this layer. ----
var TEST_TRAIL_C := Color(159.0 / 255.0, 216.0 / 255.0, 1.0, 0.5)
var TEST_TRAIL_STALE_C := Color(159.0 / 255.0, 216.0 / 255.0, 1.0, 0.14)
var TEST_GHOST_C := Color(159.0 / 255.0, 216.0 / 255.0, 1.0, 0.55)
const TEST_SEG_BREAK := 260.0   # px jump between samples = a lap stitch, not a path

func draw_test_overlay() -> void:
	# test_show is the toggle: off skips the whole overlay — the per-sample
	# ground_y_at staleness probes below are what lag the brush on a busy run
	if GameState.state != "edit" or not TrackEditor.test_ready() or not TrackEditor.test_show:
		return
	var fr: Array = TrackEditor.test_frames
	var gys: PackedFloat32Array = TrackEditor.test_ground_ys
	var n: int = TrackEditor.test_states.size()
	# the trail, in chunks: a chunk breaks where the style flips (fresh vs
	# stale ground under it) or where a lap stitch teleported the bike.
	# Off-screen samples are skipped entirely — a 10-minute run is 18k
	# samples and each visible one costs a ground_y_at staleness probe.
	var view_lo: float = GameState.cam_x - 60.0
	var view_hi: float = GameState.cam_x + GameState.visible_w() + 60.0
	var chunk := PackedVector2Array()
	var chunk_stale := false
	var prev_x := 1.0e30
	for i in n:
		var x: float = fr[i * 3]
		if x < view_lo or x > view_hi:
			draw_trail_chunk(chunk, chunk_stale)
			chunk = PackedVector2Array()
			prev_x = x
			continue
		var y: float = fr[i * 3 + 1]
		var stale: bool = i < gys.size() \
				and absf(Track.ground_y_at(x) - gys[i]) > Tune.test_trail_tol
		var teleport: bool = absf(x - prev_x) > TEST_SEG_BREAK
		if not chunk.is_empty() and (teleport or stale != chunk_stale):
			draw_trail_chunk(chunk, chunk_stale)
			var tail := chunk[chunk.size() - 1]
			chunk = PackedVector2Array()
			if not teleport:
				chunk.push_back(tail)   # style changes stay visually connected
		chunk_stale = stale
		chunk.push_back(Vector2(x - GameState.cam_x, y - GameState.cam_y))
		prev_x = x
	draw_trail_chunk(chunk, chunk_stale)
	# the scrubbed ghost bike
	var p = TrackEditor.test_pose()
	if p != null:
		var gsx: float = p.x - GameState.cam_x
		var gsy: float = p.y - GameState.cam_y
		draw_ghost_pose(gsx, gsy, p.angle, TEST_GHOST_C)
	# branch arcs + landing markers — only while the scrubber is paused
	# (that's when TestSim is seeded and running; see TrackEditor.tick)
	if TrackEditor.test_playing:
		return
	for s in TestSim.sims:
		var pts: PackedVector2Array = s.pts
		if pts.size() >= 2:
			var spts := PackedVector2Array()
			spts.resize(pts.size())
			for j in pts.size():
				spts[j] = pts[j] - Vector2(GameState.cam_x, GameState.cam_y)
			var pc: Color = s.policy.color
			pc.a = 0.85
			draw_polyline(spts, pc, 2.0)
		if s.land != null:
			# touchdown grade: how far the flight direction diverged from
			# the ground it met — green flows, amber thuds, red slams (or
			# the arc ended in a tumble/void, which is always red)
			var mism: float = s.land.mismatch
			var lc := Color("#57c25a")
			if s.crashed or mism > Tune.test_land_ok:
				lc = Color("#e5484d")
			elif mism > Tune.test_land_good:
				lc = Color("#e8b93e")
			var lx: float = s.land.x - GameState.cam_x
			var ly: float = s.land.y - GameState.cam_y
			circle_f(lx, ly, 5.0, lc)
			ring(lx, ly, 8.5, 1.5, lc)
			if s.crashed:
				line(lx - 4.0, ly - 4.0, lx + 4.0, ly + 4.0, 2.0, Color("#16161c"))
				line(lx + 4.0, ly - 4.0, lx - 4.0, ly + 4.0, 2.0, Color("#16161c"))

func draw_trail_chunk(pts: PackedVector2Array, stale: bool) -> void:
	if pts.size() < 2:
		return
	draw_polyline(pts, TEST_TRAIL_STALE_C if stale else TEST_TRAIL_C, 2.0)
