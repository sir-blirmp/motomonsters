# =========================================================================
# TRACK — the terrain, reworked from one global heightmap into a container
# of STROKES: independent heightfield segments, each {x0, elevs} sampled
# every STEP px (terrain rework, milestone 1). Exactly ONE ground stroke
# exists right now — covering the whole course, so the game plays exactly
# as before — but every query below is written against the stroke list,
# ready for voids, floating platforms and the eraser to add more strokes.
#
# Renderers listen to terrain_dirtied and rebuild only the chunks an edit
# touched (see terrain_render.gd) — nothing re-tessellates per frame.
# =========================================================================
extends Node

# a dirtied x-range means "terrain between x_lo and x_hi changed — rebuild
# whatever you baked from it". mark_all_dirty() sends an effectively
# infinite range (load, undo, flatten, buffer swaps).
signal terrain_dirtied(x_lo: float, x_hi: float)

const STEP := 4          # terrain is sampled every 4 px
const BASE_Y := 400.0    # canvas y of elevation zero

# START / FINISH PLATFORMS (2026-07-13): every course begins and ends on a
# flat, NON-EDITABLE pad. The start pad spans [0, START_PLATFORM_W] at
# baseline 0; the finish pad is APPENDED after the drawn course when edit
# mode exits, AT THE COURSE END'S HEIGHT. The pads do NOT need to share a
# height: lap stitching (future) will teleport RELATIVE to the pads —
# x and y shift by the pads' offset, velocity carried — and since both
# pads are flat, the local terrain at the stitch is identical and the
# transition is seamless. A pad can never hold a void, which keeps the
# world's left edge flush with the screen.
const START_PLATFORM_W := 280.0
const FINISH_PLATFORM_W := 280.0

# ---- elevation bounds (2026-07-13, unlimited-height rework) ----
# there is NO fixed floor or ceiling anymore — draw as high or deep as you
# like. Everything that used to hang off the old elevation caps (dirt fill
# depth, void kill depth, cut-face collision walls, camera clamps) now
# derives from the track's ACTUAL extremes, refreshed on every dirty
# notification (a full scan is microseconds).
var elev_min := 0.0      # lowest / highest surface elevation on the course,
var elev_max := 0.0      # ground and platform tops included (0 = the pads)
var fill_bottom := 0.0   # world y the dirt fill reaches down to — deeper than
						 # the camera can see, quantized in 512px steps so a
						 # record-breaking dig rebakes everything at most once
						 # per 512px of new depth
const FILL_MARGIN := 1400.0   # > the tallest possible viewport (540 * 2.4)

# recompute the bounds; returns true when the quantized fill bottom moved
# (the caller must then rebake every chunk, not just the edited range)
func update_elev_bounds() -> bool:
	var lo := 0.0   # the pads sit at 0, so the bounds always include 0
	var hi := 0.0
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		for j in e.size():
			lo = minf(lo, e[j])
			hi = maxf(hi, e[j])
	for pl in platforms:
		var top: PackedFloat32Array = pl.top
		for j in top.size():
			lo = minf(lo, top[j])
			hi = maxf(hi, top[j])
	# tunnel floors count toward the DEPTH extreme (the dirt fill and the
	# camera must reach the deepest bore) — never the height one: a floor
	# is clamped at-or-below the surface it's bored under at commit time
	for tn in tunnels:
		var flr: PackedFloat32Array = tn.flr
		for j in flr.size():
			lo = minf(lo, flr[j])
	elev_min = lo
	elev_max = hi
	var fb := ceilf((BASE_Y - elev_min + FILL_MARGIN) / 512.0) * 512.0
	if fb != fill_bottom:
		fill_bottom = fb
		return true
	return false

# world y below which a fall is dead at this x: KILL_MARGIN under the
# lowest landable surface (ground or platform top) within KILL_WIN of x.
# LOCAL, not global — with unlimited depth, someone's 50000px mine shaft
# at the far end of the map must not turn every little void into a
# 50000px fall before the respawn kicks in.
const KILL_MARGIN := 300.0
const KILL_WIN := 800.0

func kill_y_at(x: float) -> float:
	var lo := INF
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var sx0: float = st.x0
		var sx1 := sx0 + float(e.size() - 1) * STEP
		if sx1 < x - KILL_WIN or sx0 > x + KILL_WIN:
			continue
		var ja := maxi(0, int(floorf((x - KILL_WIN - sx0) / STEP)))
		var jb := mini(e.size() - 1, int(ceilf((x + KILL_WIN - sx0) / STEP)))
		for j in range(ja, jb + 1):
			lo = minf(lo, e[j])
	for pl in platforms:
		var top: PackedFloat32Array = pl.top
		var sx0: float = pl.x0
		var sx1 := sx0 + float(top.size() - 1) * STEP
		if sx1 < x - KILL_WIN or sx0 > x + KILL_WIN:
			continue
		var ja := maxi(0, int(floorf((x - KILL_WIN - sx0) / STEP)))
		var jb := mini(top.size() - 1, int(ceilf((x + KILL_WIN - sx0) / STEP)))
		for j in range(ja, jb + 1):
			lo = minf(lo, top[j])
	# tunnel floors are landable surface too: a bore deeper than KILL_MARGIN
	# below the local ground must not read as a void fall while riding it
	for tn in tunnels:
		var flr: PackedFloat32Array = tn.flr
		var sx0: float = tn.x0
		var sx1 := sx0 + float(flr.size() - 1) * STEP
		if sx1 < x - KILL_WIN or sx0 > x + KILL_WIN:
			continue
		var ja := maxi(0, int(floorf((x - KILL_WIN - sx0) / STEP)))
		var jb := mini(flr.size() - 1, int(ceilf((x + KILL_WIN - sx0) / STEP)))
		for j in range(ja, jb + 1):
			lo = minf(lo, flr[j])
	if lo == INF:
		lo = elev_min   # mid-void with nothing in reach: the global floor
	return BASE_Y - lo + KILL_MARGIN

# the built-in course, and the currently-active track's dimensions —
# these are mutable because the track editor swaps in a hand-drawn course
const DEFAULT_TRACK_LEN := 6000.0
const DEFAULT_START_X := 200.0
const DEFAULT_FINISH_X := 5800.0
var track_len := DEFAULT_TRACK_LEN
var start_x := DEFAULT_START_X
var finish_x := DEFAULT_FINISH_X
# per-track RULE, set by the track's creator in edit mode: may racers use
# the automatic transmission on this course? Travels with the track.
var track_allow_auto := true
# another creator-set rule: how many trips past the finish flag before the
# race counts as done. 1 = the classic point-to-point sprint. Capped at
# MAX_LAPS — excessive on purpose, endurance trials are somebody's joy.
const MAX_LAPS := 100
var track_laps := 1

const TRACK_KEYS := [
	[0, 0], [520, 0],                                           # starting straight
	[700, 26], [880, -10], [1060, 28], [1240, 0],               # rollers
	[1500, 0], [1640, 62], [1648, 62], [1700, -26],             # JUMP 1: kicker + drop
	[1980, -26], [2160, 0],                                     # climb out of the valley
	[2340, 0], [2400, 12], [2460, 0], [2520, 12], [2580, 0],
	[2640, 12], [2700, 0],                                      # whoops
	[2860, 0], [3010, 58], [3230, 58], [3380, 0],               # tabletop
	[3560, 0], [3920, 70], [4280, 0],                           # big hill
	[4430, 0], [4540, 52], [4546, 52], [4590, 6], [4800, 6],
	[4920, 0],                                                  # JUMP 2: step-down
	[5400, 0], [6000, 0]                                        # finish straight
]

# the terrain itself: a list of strokes, each a Dictionary
#   { "x0": float, "elevs": PackedFloat32Array }
# covering [x0, x0 + (elevs.size()-1) * STEP]. Strokes are grid-aligned
# (x0 is a multiple of STEP), sorted, and disjoint; the space BETWEEN
# strokes is a VOID — the bike falls through it (milestone 2: gaps +
# eraser). Future strokes will add ids, surface types and transforms.
var strokes: Array = []

# FLOATING PLATFORMS (surface-line rework, 2026-07-13): each platform is
# a SURFACE stroke { "x0": float, "top": PackedFloat32Array } — top is
# ELEVATIONS sampled every STEP px over a contiguous run, drawn with the
# same pen as the ground. Only the surface matters: platforms are ONE-WAY
# (classic platforming rules) — the bike lands on the TOP polyline coming
# from above and passes clean through from below or the side. Everything
# under the line is PROCEDURAL rock, derived on demand (platform_bot_elev)
# at a fixed depth with jagged teeth and pinched ends — pure art, never
# stored, never collided with. Strokes never merge — not into the ground
# data (ground is fill-to-bottom; folding a bridge in would flood
# everything under its span) and not into each other (one top array can't
# hold two heights, so crossing or stacked strokes must coexist) — the
# RENDERER unions overlapping rock bodies so they read as one shape.
var platforms: Array = []

# TUNNELS (2026-07-17): a tunnel is an independent, point-placed surface
# BORED THROUGH the ground — { "x0": float, "flr": PackedFloat32Array }.
# flr is floor ELEVATIONS sampled every STEP px (same shape as a platform
# top; the dict key is "flr" rather than "floor" to stay clear of the
# global floor() name). The ground height-field is NEVER modified by a
# tunnel: the strokes keep their data, the renderer just paints a dark
# tube over them, and the COLLISION RULE changes — inside a tunnel's tube
# volume (from the tube top, tunnel_h above the floor, downward), ground
# and platform collision are skipped entirely and the tunnel's own floor
# curve is the world (see bike.gd collide/collide_chassis). Because
# tunnels live underground, the only way INTO a tube volume is through a
# mouth, so a plain spatial containment test replaces any entered/exited
# state flag — riding OVER the hill above a tunnel never feels it.
# Mouths: the first and last columns sit exactly ON the surface they open
# from — the ground, or an existing tunnel's floor (tunnel-in-tunnel,
# 2026-07-17: a bore may begin or end inside another bore, branching the
# network) — so the surface->floor handoff at a mouth is seamless in both
# directions. Floor-only by design: there is no
# ceiling collider — the tube is drawn tall enough that the bike never
# visually reaches the rock, and nobody bonks their head (user call,
# 2026-07-17).
var tunnels: Array = []

# (tube clearance, editor validation distances and the tube's colors
# all live in tune.gd — tunnel_h / tunnel_*
# — as mutable garage knobs; tunnel_h is the containment test's reach AND
# the drawn tube height, so collision and art can never disagree)

# MINES (2026-07-20): the first PLACED OBJECT — a point hazard the editor
# clicks onto a surface. Each is a plain fixed { "x": float, "y": float }
# CENTER (the ball rests tangent on the surface it was placed on: y =
# surface_y - Tune.mine_body_r at placement). Deliberately NO surface
# anchor (user decision after discussion): terrain edits do not move
# mines — the editor shows them, the designer re-places. That keeps the
# save shape a bare point, which every future placed object (trampolines
# next) shares; the "must click near a surface" rule is a TOOL constraint
# in track_editor.gd, not a data one, so air placement for a later object
# type is a one-line change rather than a format migration. Runtime is
# pure trigger — mines never collide, they only end runs (see
# mine_hit_bike; main.gd routes a hit into the ordinary crash tumble).
var mines: Array = []

# mines consumed by THIS RUN (2026-07-20 round 4, user call): the blast
# takes the mine with it — it stops rendering, stops triggering, and
# stops repelling respawn spots for the rest of the run. Identity refs
# into `mines`, NOT removals: the track data never changes, so saving
# after a playtest can't lose a designer's placed mines, and a restart /
# edit-enter / track-load hands every mine back. On multi-lap tracks a
# blown mine stays gone for the later laps — the death paid for it.
var detonated: Array = []

func mine_detonated(m: Dictionary) -> bool:
	for d in detonated:
		if is_same(d, m):
			return true
	return false

# the nearest ridable surface's y at x, judged by vertical distance from
# ref_y — ground, platform tops and tunnel floors all compete, so a query
# next to a platform mine reads the platform, not the valley floor under
# it. Returns NAN when no surface exists at x at all (open void).
func nearest_surface_y(x: float, ref_y: float) -> float:
	var best := NAN
	var best_d := INF
	if has_ground_at(x):
		var gy := ground_y_at(x)
		var gd := absf(gy - ref_y)
		if gd < best_d:
			best_d = gd
			best = gy
	for pl in platforms:
		if not platform_span_has(pl, x, 0.0):
			continue
		var py := platform_top_y(pl, x)
		var pd := absf(py - ref_y)
		if pd < best_d:
			best_d = pd
			best = py
	for tn in tunnels:
		var flr: PackedFloat32Array = tn.flr
		var tx0: float = tn.x0
		if x < tx0 or x > tx0 + float(flr.size() - 1) * STEP:
			continue
		var ty := tunnel_floor_y(tn, x)
		var td := absf(ty - ref_y)
		if td < best_d:
			best_d = td
			best = ty
	return best

# a mine may drift no farther than this from its surface before a resnap
# gives up and removes it (the perch it stood on is gone — e.g. the
# platform under a platform-mine was erased; without the window it would
# teleport to the valley floor instead)
const MINE_RESNAP_WIN := 80.0

# FLUSH, ALWAYS (2026-07-20 playtest tweak): whenever terrain in a range
# changes, every mine in that range re-derives its y from the CURRENT
# nearest surface — so mounds can never hover over a redrawn hill or sink
# under a raised one, and old saves' mines heal on load. Data stays a
# bare {x, y} (no anchors): this is a re-snap, not surface tracking — the
# x never moves, and a mine whose surface vanished beyond the window is
# dropped rather than guessed at. Called from the dirty-marking funnel,
# so no mutation path can forget it.
func resnap_mines(x_lo: float, x_hi: float) -> void:
	if mines.is_empty():
		return
	var lo := minf(x_lo, x_hi) - MINE_RESNAP_WIN
	var hi := maxf(x_lo, x_hi) + MINE_RESNAP_WIN
	var out := []
	var changed := false
	for m in mines:
		var mx: float = m.x
		if mx < lo or mx > hi:
			out.push_back(m)
			continue
		var sy := nearest_surface_y(mx, float(m.y))
		if is_nan(sy) or absf(sy - float(m.y)) > MINE_RESNAP_WIN:
			changed = true   # surface gone — the mine goes with it
			continue
		if sy != float(m.y):
			m.y = sy
			changed = true
		out.push_back(m)
	if changed:
		mines = out

# is any mine center within r of the point (cx, cy)? Serves both masters
# with one distance rule: the wheel trigger (r = mine_trigger_r + WHEEL_R,
# each physics step, main.gd) and respawn placement (r =
# mine_respawn_clear, respawn_spot) — so "how close counts as ON a mine"
# can never disagree between crashing and respawning.
func mine_within(cx: float, cy: float, r: float) -> bool:
	for m in mines:
		if not detonated.is_empty() and mine_detonated(m):
			continue   # already blown — neither a threat nor a repellent
		var dx: float = float(m.x) - cx
		var dy: float = float(m.y) - cy
		if dx * dx + dy * dy < r * r:
			return true
	return false

# did the bike touch a mine this step? Returns THE STRUCK MINE (so the
# caller can anchor the explosion on it) or null. WHEELS ONLY (design
# call: "keep your wheels off it" is readable; a chassis graze while
# hopping is forgiven — the whole point is that a clean hop clears).
# Checked once per 120 Hz step from main.gd — at top speed a wheel moves
# ~15px/step while a rolling wheel's trigger window is ~38px wide, so a
# mine can never be skipped between steps.
func mine_hit_bike(b: Bike):
	if mines.is_empty():
		return null
	# garage wheels can differ in size — each wheel's kill distance uses its
	# OWN radius (monster wheels genuinely reach farther onto a mine, tiny
	# clown wheels genuinely thread closer past one)
	var rr: float = Tune.mine_trigger_r + float(b.rear.r)
	var fr: float = Tune.mine_trigger_r + float(b.front.r)
	var rr2 := rr * rr
	var fr2 := fr * fr
	for m in mines:
		if not detonated.is_empty() and mine_detonated(m):
			continue   # a spent mine is a crater, not a hazard
		var mx: float = m.x
		var my: float = m.y
		for pair in [[b.rear, rr2], [b.front, fr2]]:
			var w: Dictionary = pair[0]
			var r2: float = pair[1]
			var dx: float = w.x - mx
			var dy: float = w.y - my
			if dx * dx + dy * dy < r2:
				return m
	return null

# TRAMPOLINES (2026-07-20): the second placed object — same bare
# { "x": float, "y": float } surface anchor as mines (y ON the surface
# line), same tool-side snap rule, same flush resnap. Unlike mines they
# COLLIDE: bike.gd's collide_tramp bounces wheels off the mat that
# tramp_geom derives from this anchor. Runtime-only keys may ride along
# on a tramp dict (mat flex for rendering) — the save path emits x/y
# only, so they never persist.
var tramps: Array = []

# a trampoline whose surface drifted farther than this is dropped by the
# resnap rather than teleported — same contract (and same window) as
# MINE_RESNAP_WIN above
const TRAMP_RESNAP_WIN := 80.0

# flush-always for trampolines: same rule as resnap_mines — every anchor
# in range re-derives its y from the CURRENT nearest surface, and one
# whose perch vanished beyond the window goes with it. Called from the
# same mark_dirty funnel, so no terrain edit can strand a floating frame.
func resnap_tramps(x_lo: float, x_hi: float) -> void:
	if tramps.is_empty():
		return
	var lo := minf(x_lo, x_hi) - TRAMP_RESNAP_WIN
	var hi := maxf(x_lo, x_hi) + TRAMP_RESNAP_WIN
	var out := []
	var changed := false
	for tr in tramps:
		var tx: float = tr.x
		if tx < lo or tx > hi:
			out.push_back(tr)
			continue
		var sy := nearest_surface_y(tx, float(tr.y))
		if is_nan(sy) or absf(sy - float(tr.y)) > TRAMP_RESNAP_WIN:
			changed = true   # surface gone — the trampoline goes with it
			continue
		if sy != float(tr.y):
			tr.y = sy
			changed = true
		out.push_back(tr)
	if changed:
		tramps = out

# is any trampoline anchor within r of (cx, cy)? Respawn placement keeps
# clear of mats (tramp_respawn_clear) — dropping the reset bike onto a
# live trampoline would bounce it straight back into whatever killed it.
func tramp_within(cx: float, cy: float, r: float) -> bool:
	for tr in tramps:
		var dx: float = float(tr.x) - cx
		var dy: float = float(tr.y) - cy
		if dx * dx + dy * dy < r * r:
			return true
	return false

# the mat a trampoline anchor implies, derived fresh from the CURRENT
# terrain: leaned along the local surface (same ±8px probe the mine
# mound uses), standing Tune.tramp_h above the anchor. Returns the mat
# center, unit tangent (t) and unit up-normal (n) — physics and
# rendering both build the mat from this one call, so the mat the wheel
# bounces off is exactly the mat the rider sees.
func tramp_geom(tr: Dictionary) -> Dictionary:
	var ax: float = tr.x
	var ay: float = tr.y
	var y0 := nearest_surface_y(ax - 8.0, ay)
	var y1 := nearest_surface_y(ax + 8.0, ay)
	var ang := 0.0
	if not (is_nan(y0) or is_nan(y1)):
		ang = atan2(y1 - y0, 16.0)
	var tx := cos(ang)
	var ty := sin(ang)
	var nx := sin(ang)    # up-normal: (0, -1) on level ground (canvas y is down)
	var ny := -cos(ang)
	return {"cx": ax + nx * Tune.tramp_h, "cy": ay + ny * Tune.tramp_h,
			"tx": tx, "ty": ty, "nx": nx, "ny": ny, "ang": ang}

# world y of a tunnel's floor at x (clamped into the blob's span)
func tunnel_floor_y(tn: Dictionary, x: float) -> float:
	var flr: PackedFloat32Array = tn.flr
	var sx0: float = tn.x0
	var f := clampf((x - sx0) / STEP, 0.0, float(flr.size() - 1))
	var i := int(f)
	var t := f - i
	var a := flr[i]
	var b := flr[mini(i + 1, flr.size() - 1)]
	return BASE_Y - lerpf(a, b, t)

# slope of a tunnel floor in canvas coords — the tunnel-side slope_at
func tunnel_slope_at(tn: Dictionary, x: float) -> float:
	return (tunnel_floor_y(tn, x + 4.0) - tunnel_floor_y(tn, x - 4.0)) / 8.0

# a steep kink can't stretch the tube toward infinity: the vertical
# offset caps at this many × tunnel_h (≈ a 70° floor)
const TUNNEL_STRETCH_MAX := 3.0

# world y of a tunnel's CEILING at x. The tube keeps a constant
# PERPENDICULAR clearance of tunnel_h above the floor: a plain vertical
# offset reads (and claims) slimmer the steeper the bore gets — the
# 2026-07-17 playtest note, an entrance at ~60° looked half as wide as
# the flat sections. The vertical offset is therefore tunnel_h stretched
# by the local slope (× sqrt(1 + m²) = 1/cos θ), so the true width stays
# the same at every angle. Collision containment, the eraser hit test
# and the drawn tube all read THIS, so physics and art can't disagree.
func tunnel_ceil_y(tn: Dictionary, x: float) -> float:
	var m := tunnel_slope_at(tn, x)
	var stretch := minf(sqrt(1.0 + m * m), TUNNEL_STRETCH_MAX)
	return tunnel_floor_y(tn, x) - Tune.tunnel_h * stretch

# how far a point may sink below a floor and still count as riding it —
# a compressing wheel penetrates a few px mid-contact and must not flip
# ownership to a deeper overlapping bore while it does
const TUNNEL_OWN_EPS := 8.0

# the containment test: which tunnel (if any) owns the point (cx, cy)?
# Inside a tube volume the tunnel's floor is the ONLY collidable surface;
# outside every tube, ordinary ground/platform collision applies exactly
# as before. Returns the blob or null.
# OVERLAP RESOLUTION (reworked for tunnel-in-tunnel, 2026-07-17): among
# the tubes claiming the point, the DEEPEST floor still at-or-below it
# wins. Where a branch bore's mouth opens in a parent tunnel's floor,
# both tubes claim the mouth zone — and the branch (the lower floor) must
# swallow a rider crossing its hole, exactly the way a ground mouth
# swallows surface riders (the tunnel-beats-ground rule, one level down).
# With a single tunnel, or tubes that don't overlap, this returns the
# same blob the old nearest-floor rule did. A point below EVERY claiming
# floor (falling through the rock zone) keeps the nearest-floor answer:
# it's free-falling either way, and nearest is the right anchor for kill
# depth and respawn.
# The claim reaches from the tube's TOP (tunnel_h above the floor) ALL
# THE WAY DOWN: the rock beneath a bore belongs to the tunnel too, like
# the rock under a platform's surface line belongs to the platform
# (2026-07-17 round 5, user diagnosis). An early build handed anything
# more than a few px below the floor back to the GROUND height-field —
# whose solid-interior recovery would teleport a glitched wheel up
# through the soil to the mountain SURFACE ("colliding with the
# underground"). Now a wheel below the floor either sweep-lands on it
# (crossed from above) or falls freely until the local kill depth
# respawns it — never a teleport, never a phantom soil collision.
func tunnel_at(cx: float, cy: float):
	if tunnels.is_empty():
		return null
	var best = null          # deepest floor still at-or-below the point
	var best_fy := -INF
	var near = null          # nearest floor of ANY claiming tube — the
	var near_d := INF        # below-every-floor fallback
	for tn in tunnels:
		var flr: PackedFloat32Array = tn.flr
		var sx0: float = tn.x0
		var sx1: float = sx0 + float(flr.size() - 1) * STEP
		if cx < sx0 or cx > sx1:
			continue
		if cy < tunnel_ceil_y(tn, cx):
			continue   # above the tube: the ordinary surface world
		var fy := tunnel_floor_y(tn, cx)
		if cy <= fy + TUNNEL_OWN_EPS and fy > best_fy:
			best_fy = fy
			best = tn
		var d := absf(fy - cy)
		if d < near_d:
			near_d = d
			near = tn
	return best if best != null else near

# closest point on ONE tunnel's floor polyline to a circle center — the
# tunnel-side surface_contact. Also returns steep = the largest |segment
# slope| in the window, so the caller can keep the tuned column math on
# gentle floor and switch to the yank-proof polyline push on steep floor:
# the same hybrid contract collide_ground uses, and for the same reason
# (the 2026-07-12 cliff-snag lesson — column math's penetration measure
# explodes against steep faces). dist is INF with nothing in reach.
func tunnel_contact(tn: Dictionary, cx: float, cy: float, r: float) -> Dictionary:
	var flr: PackedFloat32Array = tn.flr
	var si0 := int(roundf(float(tn.x0) / STEP))
	var si1: int = si0 + flr.size() - 1
	var i0 := maxi(int(floorf((cx - r) / STEP)) - 1, si0)
	var i1 := mini(int(ceilf((cx + r) / STEP)) + 1, si1)
	var best_d2 := INF
	var bpx := 0.0
	var bpy := 0.0
	var steep := 0.0
	if i1 > i0:
		var ax := float(i0 * STEP)
		var ay: float = BASE_Y - flr[i0 - si0]
		for i in range(i0, i1):
			var bx := float((i + 1) * STEP)
			var by: float = BASE_Y - flr[i + 1 - si0]
			steep = maxf(steep, absf(by - ay) / STEP)
			var v := closest_on_seg(cx, cy, ax, ay, bx, by)
			if v.z < best_d2:
				best_d2 = v.z
				bpx = v.x
				bpy = v.y
			ax = bx
			ay = by
	var dist := sqrt(best_d2)
	var nx := 0.0
	var ny := -1.0   # degenerate (center exactly on the floor): straight up
	if best_d2 < INF and dist > 0.0001:
		nx = (cx - bpx) / dist
		ny = (cy - bpy) / dist
	return {"dist": dist, "nx": nx, "ny": ny, "px": bpx, "py": bpy, "steep": steep}

# swept floor test for one physics step — the platform_sweep pattern on a
# single tunnel's floor: did the straight path from (px0, py0) to
# (px1, py1) CROSS the floor polyline entering from above? Only such a
# crossing is a landing worth snapping back to. A path that slides
# SIDEWAYS into the wedge under a steeply rising mouth never crosses the
# floor, and must not be teleported onto it — that yank (up to
# recov + wheel radius along a steep normal, in one 8ms step) was the
# 2026-07-17 "Stretch Armstrong" playtest glitch.
func tunnel_floor_sweep(tn: Dictionary, px0: float, py0: float, px1: float, py1: float) -> Dictionary:
	var out := {"hit": false, "px": 0.0, "py": 0.0, "nx": 0.0, "ny": -1.0}
	var mvx := px1 - px0
	var mvy := py1 - py0
	if mvx == 0.0 and mvy == 0.0:
		return out
	var flr: PackedFloat32Array = tn.flr
	var si0 := int(roundf(float(tn.x0) / STEP))
	var si1: int = si0 + flr.size() - 1
	var i0 := maxi(int(floorf(minf(px0, px1) / STEP)) - 1, si0)
	var i1 := mini(int(ceilf(maxf(px0, px1) / STEP)) + 1, si1)
	if i1 <= i0:
		return out
	var best_t := INF
	var ax := float(i0 * STEP)
	var ay: float = BASE_Y - flr[i0 - si0]
	for i in range(i0, i1):
		var bx := float((i + 1) * STEP)
		var by: float = BASE_Y - flr[i + 1 - si0]
		var sdx := bx - ax
		var sdy := by - ay
		# denom = path × segment; negative = the path pierces the segment's
		# up side (canvas y is down) — same one-way proof platform_sweep uses
		var denom := mvx * sdy - mvy * sdx
		if denom < -0.000001:
			var qx := ax - px0
			var qy := ay - py0
			var t := (qx * sdy - qy * sdx) / denom
			var u := (qx * mvy - qy * mvx) / denom
			if t >= 0.0 and t <= 1.0 and u >= 0.0 and u <= 1.0 and t < best_t:
				best_t = t
				var sl := sqrt(sdx * sdx + sdy * sdy)
				out.hit = true
				out.px = px0 + mvx * t
				out.py = py0 + mvy * t
				out.nx = sdy / sl
				out.ny = -sdx / sl
		ax = bx
		ay = by
	return out

# the respawn slope-safety test on a tunnel's floor polyline
func tunnel_slope_ok(tn: Dictionary, x: float) -> bool:
	var flr: PackedFloat32Array = tn.flr
	var sx0: float = tn.x0
	var j0 := maxi(int(floorf((x - Tune.RESPAWN_SLOPE_WIN - sx0) / STEP)), 0)
	var j1 := mini(int(ceilf((x + Tune.RESPAWN_SLOPE_WIN - sx0) / STEP)), flr.size() - 1)
	for j in range(j0, j1):
		if absf(flr[j + 1] - flr[j]) / STEP > Tune.RESPAWN_MAX_SLOPE:
			return false
	return true

# ---- TUNNEL SEVERING (2026-07-17): a committed bore is only a tunnel
# while the ground still buries it. Redrawing the terrain UNDER a bore
# (pen, smooth brush, eraser bite, void) leaves the floor line hanging in
# open air — but the containment volume kept claiming that airspace, so a
# rider crossing the new valley collided with an invisible floor (the
# 2026-07-17 dip-under-the-bore playtest). After every finished ground
# edit (and once on track load, healing older saves) each tunnel is
# re-checked column by column against the CURRENT surface: a column is
# BURIED while ground exists there and the floor sits at-or-below it —
# the same ≤-surface invariant tunnel_commit establishes. Exposed spans
# sever the tunnel; each surviving buried run becomes an independent bore
# with its own mouths, and fragments too short to ride (under
# Tune.tunnel_min_span, the entrance/exit minimum the editor itself
# enforces) vanish outright. Severing happens on pointer-UP, judging only
# the drag's FINAL surface — dipping below a bore and pulling the ink
# back up within one stroke costs nothing. One drag = one undo snapshot,
# so Z restores the severed tunnel together with the terrain.

# a floor may poke this many px above the surface before the column
# counts as exposed — pen-stabilizer noise on a grazing pass must not
# shred a healthy bore
const TUNNEL_SEVER_EPS := 2.0
# an exposed INTERIOR notch narrower than this many columns is forgiven
# (kept buried): splitting a tunnel in two over a 2-column nick would
# leave a pair of useless confetti mouths. Real valleys are wider.
const TUNNEL_SEVER_GAP_COLS := 3

# re-validate every tunnel against the current ground; returns true when
# anything severed (callers mark the editor dirty — the changed x-ranges
# are marked for the renderer right here)
func sever_exposed_tunnels() -> bool:
	if tunnels.is_empty():
		return false
	var changed := false
	var out: Array = []
	for tn in tunnels:
		var flr: PackedFloat32Array = tn.flr
		var x0f: float = tn.x0
		var n := flr.size()
		var keep := PackedByteArray()
		keep.resize(n)   # zero-filled
		var exposed := 0
		for j in n:
			var x := x0f + float(j) * STEP
			if has_ground_at(x) and flr[j] <= elev_at(x) + TUNNEL_SEVER_EPS:
				keep[j] = 1
			else:
				exposed += 1
		if exposed == 0:
			out.push_back(tn)   # fully buried: the blob survives untouched
			continue
		changed = true
		mark_dirty_range(x0f, x0f + float(n - 1) * STEP)
		forgive_sever_notches(keep)
		var j2 := 0
		while j2 < n:
			if keep[j2] == 0:
				j2 += 1
				continue
			var a := j2
			while j2 < n and keep[j2] != 0:
				j2 += 1
			# run [a, j2-1] stays buried — keep it if it's long enough to
			# be a rideable bore in its own right
			if j2 - a >= 3 and float(j2 - 1 - a) * STEP >= Tune.tunnel_min_span:
				var seg := flr.slice(a, j2)
				# a CUT end (not an original mouth) lands where the floor
				# crossed the new surface, so it already sits within a few
				# px of ground level — pin it exactly ON the surface, the
				# same seamless-handoff invariant tunnel_commit gives real
				# mouths. Original ends keep their committed heights.
				if a > 0:
					pin_severed_mouth(seg, 0, x0f + float(a) * STEP)
				if j2 < n:
					pin_severed_mouth(seg, seg.size() - 1, x0f + float(j2 - 1) * STEP)
				out.push_back({"x0": x0f + float(a) * STEP, "flr": seg})
	if changed:
		tunnels = out
	return changed

# re-mark short exposed interior runs of `keep` as buried (see
# TUNNEL_SEVER_GAP_COLS). End-of-blob runs are never forgiven: a mouth
# column that lost its ground is a real trim, however narrow.
func forgive_sever_notches(keep: PackedByteArray) -> void:
	var n := keep.size()
	var j := 0
	while j < n:
		if keep[j] != 0:
			j += 1
			continue
		var a := j
		while j < n and keep[j] == 0:
			j += 1
		if a > 0 and j < n and j - a < TUNNEL_SEVER_GAP_COLS:
			for k in range(a, j):
				keep[k] = 1

# snap a severed segment's end column onto the ground surface — but only
# when it's already close (a gradual floor/surface crossing). A cut made
# by a sheer cliff face leaves the floor deep in the wall: pinning THAT
# to the clifftop would kink the bore violently, so the mouth stays a
# hole in the cut face instead, exactly where the bore was.
func pin_severed_mouth(seg: PackedFloat32Array, k: int, x: float) -> void:
	if not has_ground_at(x):
		return
	var se := elev_at(x)
	if absf(se - seg[k]) <= Tune.tunnel_snap:
		seg[k] = se

# ---- procedural platform underside (visual only) ----
# every knob for the look lives in tune.gd (plat_base_depth,
# plat_spike_depth, plat_spike_width, plat_taper_px, plat_random,
# plat_seed) — the shapes below just read them

# deterministic "random" for the rocky underside — keyed by ABSOLUTE
# column so an edited stroke doesn't reshuffle rocks it already showed,
# and a reload regrows the exact same ones. Tune.plat_seed shifts the
# whole roll: seed 0 = the classic rocks, any other value = a different
# (still deterministic) set everywhere.
func hash01(v: float) -> float:
	var s := sin((v + Tune.plat_seed) * 127.1) * 43758.5453
	return s - floorf(s)

# tooth profile for the rocky underside at absolute column j, 0..1 (0 =
# tucked up against the base band, 1 = full Tune.plat_spike_depth): one
# tooth per plat_spike_width px, and each tooth rolls its own PEAK
# POSITION (skewed triangles), SHARPNESS (rounded nub .. needle) and
# DEPTH, plus a slow value-noise drift so neighboring teeth swell and
# shrink together — reads as varied rock, not a uniform zipper.
# Tune.plat_random blends every rolled property toward its midpoint: 1 =
# full variety, 0 = identical teeth. Valleys between teeth always return
# to the base band at cell borders (max()-ing overlapping patterns fills
# the valleys — tried and rejected in the milestone-3b pass).
func plat_jag(j: int) -> float:
	return jag01(j, Tune.plat_spike_width, Tune.plat_random)

# the same tooth profile with the TUNNEL-ceiling knobs — the rocky roof of
# a bored tube (2026-07-17) is the platform underside's effect flipped
# upside down, so the two share one core and differ only in their dials
func tunnel_jag(j: int) -> float:
	return jag01(j, Tune.tun_rock_width, Tune.tun_rock_random)

# the shared rock-tooth core behind plat_jag and tunnel_jag: 0..1 depth at
# absolute column j, one tooth per width_px, every rolled property blended
# toward its midpoint as randomness -> 0. (Extracted 2026-07-17 so tunnel
# ceilings could reuse it; plat_jag output is bit-identical to before.)
func jag01(j: int, width_px: float, randomness: float) -> float:
	var cols: float = maxf(1.0, width_px / STEP)
	var r: float = clampf(randomness, 0.0, 1.0)
	var c1 := float(j) / cols
	var cell1 := floorf(c1)
	var t1 := c1 - cell1
	# peak sits 30..70% into the cell (dead center when plat_random = 0)
	var peak := lerpf(0.5, 0.3 + 0.4 * hash01(cell1 * 11.31 + 4.4), r)
	var tri := (t1 / peak) if t1 < peak else ((1.0 - t1) / (1.0 - peak))
	tri = pow(clampf(tri, 0.0, 1.0), lerpf(1.5, 0.8 + 1.4 * hash01(cell1 * 5.29 + 2.6), r))
	# each tooth its own depth (uniform full-size teeth when plat_random = 0)
	var d1 := lerpf(1.0, 0.3 + 0.7 * hash01(cell1 * 7.13 + 1.7), r)
	var c2 := float(j) / (cols * 2.6)
	var cell2 := floorf(c2)
	var t2 := c2 - cell2
	var slow := lerpf(hash01(cell2 * 3.77 + 9.2), hash01((cell2 + 1.0) * 3.77 + 9.2), t2)
	return clampf(tri * d1 * lerpf(1.0, 0.5 + 0.5 * slow, r), 0.0, 1.0)

# 0..1 end pinch: the underside's thickness fades linearly to nothing
# over Tune.plat_taper_px at both tips (0 = square-cut ends)
func platform_taper(pl: Dictionary, j: int) -> float:
	var top: PackedFloat32Array = pl.top
	var n := top.size()
	var taper_cols := mini(int(Tune.plat_taper_px / STEP), n / 2)
	var edge := mini(j, n - 1 - j)
	if taper_cols > 0 and edge < taper_cols:
		return float(edge) / float(taper_cols)
	return 1.0

# elevation of the procedural rock bottom at LOCAL column j: a solid base
# band below the surface line, rock teeth hanging below THAT, the whole
# thing pinched to a point at the stroke's tips. The renderer draws this;
# nothing collides with it and the eraser ignores it (the surface line is
# the only real data).
func platform_bot_elev(pl: Dictionary, j: int) -> float:
	var top: PackedFloat32Array = pl.top
	var col0 := int(roundf(float(pl.x0) / STEP))
	var d: float = Tune.plat_base_depth + Tune.plat_spike_depth * plat_jag(col0 + j)
	return top[j] - platform_taper(pl, j) * d

func _ready() -> void:
	set_ground_elevs(build_elevs_from_keys(TRACK_KEYS, DEFAULT_TRACK_LEN))

# ---- ground accessors ----
# swap the whole terrain for one fully-covered stroke (default course,
# coverage-less v1 saves, CLEAR). Rebakes everything.
func set_ground_elevs(e: PackedFloat32Array) -> void:
	strokes = [{"x0": 0.0, "elevs": e}]
	stamp_start_pad()
	mark_all_dirty()

# --- START-PAD ELEVATION (2026-07-22): re-stamp the flat, non-editable start
# pad ([0, START_PLATFORM_W]) to Tune.start_pad_elev on every ground install.
# It's an ABSOLUTE set, not an offset, so it never compounds through
# save/load — a file carries whatever height was live when written, and this
# overrides it to the current knob on load (the pad is a global tune value,
# not track content). Bike spawn, the start flag, ground collision and the
# baked terrain all read these samples, so this one stamp moves the whole pad
# together. The pad stays flat; the course keeps its shape, so a non-zero
# height leaves a step at x = START_PLATFORM_W (see the knob's note in tune).
func stamp_start_pad() -> void:
	var h: float = Tune.start_pad_elev
	for st in strokes:
		var x0: float = st.x0
		if x0 > START_PLATFORM_W:
			continue
		var e: PackedFloat32Array = st.elevs   # packed arrays are by-ref: writes land on the stroke
		for j in e.size():
			if x0 + float(j) * STEP > START_PLATFORM_W:
				break
			e[j] = h

# rebuild the stroke list from an elevation buffer + coverage mask (the
# editor's working state): each run of covered columns becomes one stroke.
# Adjacent runs merge for free. Does NOT emit dirty — the editor marks the
# exact touched range itself (marking everything would rebake all chunks
# on every mouse event).
func set_ground_from_mask(e: PackedFloat32Array, mask: PackedByteArray) -> void:
	var n := mini(e.size(), mask.size())
	var runs: Array = []
	var i := 0
	while i < n:
		if mask[i] == 0:
			i += 1
			continue
		var a := i
		while i < n and mask[i] != 0:
			i += 1
		runs.push_back({"x0": float(a * STEP), "elevs": e.slice(a, i)})
	strokes = runs
	stamp_start_pad()   # runs on sliced copies, never the editor's live `e` buffer

# coverage as [[x_lo, x_hi], ...] world px — the save format's compact
# gap description (absent = fully covered, so v1 files stay valid)
func coverage_ranges() -> Array:
	var out := []
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var sx0: float = st.x0
		out.push_back([sx0, sx0 + float(e.size() - 1) * STEP])
	return out

# terrain from a flat elevation array + coverage ranges (loading a track
# that has gaps). Ranges are sanitized by the caller.
func set_ground_from_coverage(e: PackedFloat32Array, ranges: Array) -> void:
	var mask := PackedByteArray()
	mask.resize(e.size())   # zero-filled
	for rg in ranges:
		var ia := clampi(int(roundf(float(rg[0]) / STEP)), 0, e.size() - 1)
		var ib := clampi(int(roundf(float(rg[1]) / STEP)), 0, e.size() - 1)
		for i in range(ia, ib + 1):
			mask[i] = 1
	set_ground_from_mask(e, mask)
	mark_all_dirty()

# flatten the stroke list back into one full-length array (gap columns 0)
# — the save format's elevs field
func flat_ground_elevs(n: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(n)   # zero-filled
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var i0 := int(roundf(float(st.x0) / STEP))
		for j in e.size():
			var i := i0 + j
			if i >= 0 and i < n:
				out[i] = e[j]
	return out

func has_ground_at(x: float) -> bool:
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var sx0: float = st.x0
		if x >= sx0 and x <= sx0 + float(e.size() - 1) * STEP:
			return true
	return false

# nearest x AT OR BEHIND `x` that sits on real ground, at least `margin`
# px from any cut edge (respawning over a gap would just drop the bike
# straight back in). Last-resort fallback for respawn_spot when no gentle
# spot exists — NAN when every stroke lies wholly ahead.
func nearest_covered_x_behind(x: float, margin: float) -> float:
	var best_x := NAN
	var best_d := INF
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var sx0: float = st.x0
		var sx1 := sx0 + float(e.size() - 1) * STEP
		var lo := sx0 + margin
		var hi := sx1 - margin
		if lo > hi:   # stroke shorter than two margins: use its middle
			lo = (sx0 + sx1) / 2.0
			hi = lo
		hi = minf(hi, x)   # never ahead of the bike
		if lo > hi:
			continue
		var cx := clampf(x, lo, hi)
		var d := absf(cx - x)
		if d < best_d:
			best_d = d
			best_x = cx
	return best_x

# ---- respawn slope safety (2026-07-13) ----
# a respawn must never drop the bike on OR NEAR a cliff face: everything
# within Tune.RESPAWN_SLOPE_WIN px of the spot has to stay gentler than
# Tune.RESPAWN_MAX_SLOPE (knobs live in tune.gd). The window is a full
# buffer zone, not just the bike's footprint — a spawn on the rounded
# crest right beside a steep drop (playtest case: steep hill meeting a
# void) rolls straight back down unless the rider is already on the gas,
# so steep terrain has to be kept at a distance too.

# is every ground segment in the window around x gentle enough? The window
# clamps into [sx0, sx1] so a stroke's own cut edge doesn't read as a wall.
func ground_slope_ok(x: float, sx0: float, sx1: float) -> bool:
	var lo := maxf(x - Tune.RESPAWN_SLOPE_WIN, sx0)
	var hi := minf(x + Tune.RESPAWN_SLOPE_WIN, sx1)
	var i0 := int(floorf(lo / STEP))
	var i1 := int(ceilf(hi / STEP))
	for i in range(i0, i1):
		var ax := clampf(float(i * STEP), lo, hi)
		var bx := clampf(float((i + 1) * STEP), lo, hi)
		if bx - ax < 0.5:
			continue
		if absf(ground_y_at(bx) - ground_y_at(ax)) / (bx - ax) > Tune.RESPAWN_MAX_SLOPE:
			return false
	return true

# the same test on a platform's landable top polyline
func platform_slope_ok(pl: Dictionary, x: float) -> bool:
	var top: PackedFloat32Array = pl.top
	var sx0: float = pl.x0
	var j0 := maxi(int(floorf((x - Tune.RESPAWN_SLOPE_WIN - sx0) / STEP)), 0)
	var j1 := mini(int(ceilf((x + Tune.RESPAWN_SLOPE_WIN - sx0) / STEP)), top.size() - 1)
	for j in range(j0, j1):
		if absf(top[j + 1] - top[j]) / STEP > Tune.RESPAWN_MAX_SLOPE:
			return false
	return true

# nearest x to `target` inside [lo, hi] that `gentle` accepts, scanning
# outward in STEP hops from the clamped start — NAN when the whole range
# is too steep. Respawns are rare, so the linear walk is fine.
func nearest_gentle_x(target: float, lo: float, hi: float, gentle: Callable) -> float:
	var cx := clampf(target, lo, hi)
	if gentle.call(cx):
		return cx
	var d := float(STEP)
	var span := maxf(cx - lo, hi - cx)
	while d <= span:
		if cx - d >= lo and gentle.call(cx - d):
			return cx - d
		if cx + d <= hi and gentle.call(cx + d):
			return cx + d
		d += STEP
	return NAN

# world y of a platform's TOP surface at x (clamped into the blob's range)
func platform_top_y(pl: Dictionary, x: float) -> float:
	var top: PackedFloat32Array = pl.top
	var sx0: float = pl.x0
	var f := clampf((x - sx0) / STEP, 0.0, float(top.size() - 1))
	var i := int(f)
	var t := f - i
	var a := top[i]
	var b := top[mini(i + 1, top.size() - 1)]
	return BASE_Y - lerpf(a, b, t)

# where the bike goes back after a crash or a void fall: the safe spot on
# ANY landable surface — solid ground, or a platform top wide enough to
# stand on — that costs the LEAST BACKTRACKING along the course, with a
# small vertical-proximity term as tie-breaker (RESPAWN_Y_WEIGHT). The
# weighted score replaced pure point-to-point distance (2026-07-13): a
# crash deep in a spike canyon used to favor a similarly-DEEP dip far
# behind over the hill crest right next to it, because straight-line
# distance punished the crest's height. The y term keeps the island
# behavior: a crash ON a sky island still respawns on the island (zero
# backtrack, zero height) instead of the ground far below it, and a
# tumble off its edge down to the dirt still respawns on the dirt.
# A spot only qualifies if the surface around it passes the slope-safety
# window (knobs in tune.gd) — respawning on a cliff face strands the
# rider — and if it sits AT OR BEHIND the bike (x <= cx): a respawn must
# never advance the rider past a challenge zone (crashing or getting
# stuck means retrying the hard part, never bypassing it).
# the safest spot on ONE tunnel's floor at-or-behind cx, respecting the
# mouth margins and the slope-safety window — {} when the bore has no
# such spot (crashed right at a mouth, or everything behind is a dive
# steeper than the respawn slope cap)
func tunnel_respawn_spot(tn: Dictionary, cx: float, margin: float) -> Dictionary:
	var flr: PackedFloat32Array = tn.flr
	var sx0: float = tn.x0
	var sx1 := sx0 + float(flr.size() - 1) * STEP
	var lo := sx0 + margin
	var hi := sx1 - margin
	if lo > hi:
		return {}   # too short to stand a bike inside safely
	hi = minf(hi, cx)   # never ahead of the bike
	if lo > hi:
		return {}
	var tx := nearest_gentle_x(cx, lo, hi,
			func(x: float) -> bool: return tunnel_slope_ok(tn, x) and not mine_within(x, tunnel_floor_y(tn, x), Tune.mine_respawn_clear) and not tramp_within(x, tunnel_floor_y(tn, x), Tune.tramp_respawn_clear))
	if is_nan(tx):
		return {}
	return {"x": tx, "pl": null, "tn": tn}

# Returns {"x": float, "pl": platform blob or null, "tn": tunnel blob or
# null} — a crash INSIDE a tunnel respawns on the tunnel floor (same
# fairness contract platforms got: a long bore isn't lost to one crash).
#
# A CRASH INSIDE A TUNNEL RESPAWNS INSIDE THAT TUNNEL (2026-07-17, user
# rule): when the crash point sits in a bore's tube, the search pins to
# that tunnel's floor FIRST. The general any-surface scoring below would
# happily pick the mountain SURFACE overhead whenever the bike crashed
# vertically nearer to it than to the floor (tall tubes, upward bounces)
# — which reads as teleporting out of the tunnel — and it skips the
# whole bore when the floor behind the crash is a dive steeper than the
# respawn slope cap. In that no-safe-floor case the search re-anchors AT
# THE ENTRANCE MOUTH instead: the bike respawns on the ground before the
# tunnel — "retry the bore" — never on the hilltop above it, and never
# advanced past the challenge.
func respawn_spot(cx: float, cy: float, margin: float) -> Dictionary:
	var in_tn = tunnel_at(cx, cy)
	if in_tn != null:
		var pinned := tunnel_respawn_spot(in_tn, cx, margin)
		if not pinned.is_empty():
			return pinned
		var mouth_x: float = in_tn.x0
		cx = minf(cx, mouth_x)
		cy = tunnel_floor_y(in_tn, mouth_x)   # score against the mouth's height
	var best := {}
	var best_d := INF
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var sx0: float = st.x0
		var sx1 := sx0 + float(e.size() - 1) * STEP
		var lo := sx0 + margin
		var hi := sx1 - margin
		if lo > hi:   # stroke shorter than two margins: use its middle
			lo = (sx0 + sx1) / 2.0
			hi = lo
		hi = minf(hi, cx)   # never ahead of the bike
		if lo > hi:
			continue   # this stroke lies wholly ahead
		var gx := nearest_gentle_x(cx, lo, hi,
				func(x: float) -> bool: return ground_slope_ok(x, sx0, sx1) and not mine_within(x, ground_y_at(x), Tune.mine_respawn_clear) and not tramp_within(x, ground_y_at(x), Tune.tramp_respawn_clear))
		if is_nan(gx):
			continue   # this stroke is a wall everywhere — never spawn on it
		var gy := ground_y_at(gx)
		var d := (cx - gx) + Tune.RESPAWN_Y_WEIGHT * absf(gy - cy)
		if d < best_d:
			best_d = d
			best = {"x": gx, "pl": null, "tn": null}
	for pl in platforms:
		var top: PackedFloat32Array = pl.top
		var sx0: float = pl.x0
		var sx1 := sx0 + float(top.size() - 1) * STEP
		var lo := sx0 + margin
		var hi := sx1 - margin
		if lo > hi:
			continue   # too narrow to stand a bike on safely
		hi = minf(hi, cx)   # never ahead of the bike
		if lo > hi:
			continue   # wholly ahead of the bike
		var px := nearest_gentle_x(cx, lo, hi,
				func(x: float) -> bool: return platform_slope_ok(pl, x) and not mine_within(x, platform_top_y(pl, x), Tune.mine_respawn_clear) and not tramp_within(x, platform_top_y(pl, x), Tune.tramp_respawn_clear))
		if is_nan(px):
			continue
		var py := platform_top_y(pl, px)
		# a platform top at-or-under the ground surface is BURIED — the
		# ground renders in front of platforms, so it's invisible there;
		# spawning on it would put the bike inside the hill
		if has_ground_at(px) and py > ground_y_at(px) - 2.0:
			continue
		var d := (cx - px) + Tune.RESPAWN_Y_WEIGHT * absf(py - cy)
		if d < best_d:
			best_d = d
			best = {"x": px, "pl": pl, "tn": null}
	for tn in tunnels:
		var flr: PackedFloat32Array = tn.flr
		var sx0: float = tn.x0
		var sx1 := sx0 + float(flr.size() - 1) * STEP
		var lo := sx0 + margin
		var hi := sx1 - margin
		if lo > hi:
			continue   # too short to stand a bike inside safely
		hi = minf(hi, cx)   # never ahead of the bike
		if lo > hi:
			continue   # wholly ahead of the bike
		var tx := nearest_gentle_x(cx, lo, hi,
				func(x: float) -> bool: return tunnel_slope_ok(tn, x) and not mine_within(x, tunnel_floor_y(tn, x), Tune.mine_respawn_clear) and not tramp_within(x, tunnel_floor_y(tn, x), Tune.tramp_respawn_clear))
		if is_nan(tx):
			continue
		var ty := tunnel_floor_y(tn, tx)
		var d := (cx - tx) + Tune.RESPAWN_Y_WEIGHT * absf(ty - cy)
		if d < best_d:
			best_d = d
			best = {"x": tx, "pl": null, "tn": tn}
	if best.is_empty():
		# nothing gentle at-or-behind the bike: take the nearest covered
		# ground BEHIND even if it's steep — still better than advancing —
		# and if literally all ground lies ahead, back to the start line
		var gx := nearest_covered_x_behind(cx, margin)
		if is_nan(gx):
			return {"x": start_x, "pl": null, "tn": null}
		return {"x": gx, "pl": null, "tn": null}
	return best

# ---- dirty notifications for baked renderers ----
# every terrain change funnels through here, so this is also where the
# elevation bounds refresh; a fill-depth change widens the rebake to
# everything (all chunks' dirt bodies must reach the new bottom)
func mark_dirty_range(x_lo: float, x_hi: float) -> void:
	resnap_mines(x_lo, x_hi)   # mines stay flush with whatever just changed
	resnap_tramps(x_lo, x_hi)  # trampolines too — same flush-always contract
	if update_elev_bounds():
		terrain_dirtied.emit(0.0, 1.0e9)
	else:
		terrain_dirtied.emit(minf(x_lo, x_hi), maxf(x_lo, x_hi))

func mark_all_dirty() -> void:
	resnap_mines(-1.0e9, 1.0e9)
	resnap_tramps(-1.0e9, 1.0e9)
	update_elev_bounds()
	terrain_dirtied.emit(0.0, 1.0e9)

func build_elevs_from_keys(keys: Array, length: float) -> PackedFloat32Array:
	var n := int(length / STEP) + 1
	var e := PackedFloat32Array()
	e.resize(n)
	var k := 0
	for i in n:
		var x := float(i * STEP)
		while k < keys.size() - 2 and keys[k + 1][0] < x:
			k += 1
		var x0 := float(keys[k][0])
		var y0 := float(keys[k][1])
		var x1 := float(keys[k + 1][0])
		var y1 := float(keys[k + 1][1])
		e[i] = lerpf(y0, y1, clampf((x - x0) / (x1 - x0), 0.0, 1.0))
	blur_elevs(e)
	return e

# one light blur pass: rounds off sharp corners a touch.
# (PackedFloat32Array is passed by reference in Godot 4, so this mutates
# the caller's array in place — same as the JS.)
func blur_elevs(e: PackedFloat32Array) -> void:
	var n := e.size()
	var c := e.duplicate()
	for i in range(2, n - 2):
		e[i] = (c[i - 2] + c[i - 1] + c[i] + c[i + 1] + c[i + 2]) / 5.0

# ---- swapping the active track (built-in <-> hand-drawn in the editor) ----
func load_default_track() -> void:
	track_len = DEFAULT_TRACK_LEN
	start_x = DEFAULT_START_X
	finish_x = DEFAULT_FINISH_X
	track_allow_auto = true   # the built-in course welcomes automatics
	track_laps = 1            # and is a single-lap sprint
	platforms = []            # the built-in course is all solid ground
	tunnels = []              # and nothing has been bored through it
	mines = []                # and nobody has boobytrapped it
	tramps = []               # nor set up any trampolines
	detonated = []
	set_ground_elevs(build_elevs_from_keys(TRACK_KEYS, track_len))
	GameState.using_custom_track = false

# coverage: [[x_lo, x_hi], ...] px ranges of real ground; empty = fully
# covered (every v1 file). Gap columns in new_elevs are placeholders.
# plats: platform blobs already in the in-memory shape (TrackLib
# sanitizes file data on the way in); absent = none, so older files
# load unchanged.
func load_custom_track(new_elevs: PackedFloat32Array, new_len: float, sx: float, fx: float, allow_auto := true, coverage: Array = [], plats: Array = [], laps := 1, tuns: Array = [], mns: Array = [], trs: Array = []) -> void:
	track_len = new_len
	start_x = sx
	finish_x = fx
	track_allow_auto = allow_auto
	track_laps = clampi(laps, 1, MAX_LAPS)
	platforms = plats
	tunnels = tuns
	mines = mns
	tramps = trs
	detonated = []   # a fresh track starts with every mine live
	if coverage.is_empty():
		set_ground_elevs(new_elevs)   # marks all dirty — platforms rebake too
	else:
		set_ground_from_coverage(new_elevs, coverage)
	# saves written before tunnel severing existed (or files edited by
	# hand) may hold bores the terrain no longer buries — heal on the way
	# in, so a stale track can't resurrect the invisible-floor bug
	sever_exposed_tunnels()
	# same healing for mines: whatever y the file carried, they sit flush
	# on the loaded surfaces now (also fixes saves from the brief era when
	# mines stood mine_body_r ABOVE the surface)
	resnap_mines(-1.0e9, 1.0e9)
	resnap_tramps(-1.0e9, 1.0e9)
	GameState.using_custom_track = true

# the riding surface at x. Strokes covering x contribute their sampled
# elevation (topmost wins once overlapping strokes exist); outside every
# stroke, the query clamps to the nearest stroke edge — with the single
# ground stroke that is EXACTLY the old buffer-extent clamp, which edit
# mode relies on (the working buffer extends past the course at baseline,
# and clamping to TRACK_LEN instead made the unused ground follow the last
# drawn point — see the 2026-07-08 glitch note).
func elev_at(x: float) -> float:
	var best := 0.0
	var found := false
	var near_e := 0.0
	var near_d := INF
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var sx0: float = st.x0
		var sx1: float = sx0 + float(e.size() - 1) * STEP
		if x >= sx0 and x <= sx1:
			var f := (x - sx0) / STEP
			var i := int(f)
			var t := f - i
			var a := e[mini(i, e.size() - 1)]
			var b := e[mini(i + 1, e.size() - 1)]
			var v := lerpf(a, b, t)
			if not found or v > best:
				found = true
				best = v
		else:
			var d := (sx0 - x) if x < sx0 else (x - sx1)
			if d < near_d:
				near_d = d
				near_e = e[0] if x < sx0 else e[e.size() - 1]
	return best if found else near_e

func ground_y_at(x: float) -> float:
	return BASE_Y - elev_at(x)

# largest |segment slope| within r of x — a cheap cliff detector for
# callers that need to know whether the old column math is trustworthy
# here (crash check) without a full contact query. A GAP anywhere in the
# range returns 999.0: no trustworthy slope exists next to a void, so
# callers fall back to contact normals there too.
func steep_near(x: float, r: float) -> float:
	var i0 := int(floorf((x - r) / STEP))
	var i1 := int(ceilf((x + r) / STEP))
	var steep := 0.0
	var prev_y := 0.0
	var prev_cov := false
	for i in range(i0, i1 + 1):
		var cx := float(i * STEP)
		if not has_ground_at(cx):
			return 999.0
		var cy := ground_y_at(cx)
		if prev_cov:
			steep = maxf(steep, absf(cy - prev_y) / STEP)
		prev_y = cy
		prev_cov = true
	return steep

# closest point on the riding surface to a circle center — the collision
# query the bike's wheels use. Iterates real stroke segments only, so a
# drawn cliff collides as the wall-and-corner it looks like (the LIP is a
# corner the wheel pivots around — the fix for the 2026-07-12 snag
# glitch), and a VOID contributes nothing: a wheel over a gap finds no
# ground and falls. Cut edges get a vertical SKIRT segment (the dirt face
# the renderer draws), so flying into the side of a cut bonks the wall
# instead of clipping through. Also returns:
#   steep      — largest |surface-segment slope| in the window
#   full_cover — the whole window lies inside ONE stroke; with gentle
#                steepness the bike keeps the original tuned column math
#                bit-for-bit, so ordinary ground feels exactly as before
# dist is INF when the window holds no ground at all. Callers handle the
# center-below-surface (tunneled) case themselves.
# cut faces reach to fill_bottom — always deeper than any local kill depth
# (fill_bottom = global min + FILL_MARGIN, kill = local min + KILL_MARGIN)

func surface_contact(cx: float, cy: float, r: float) -> Dictionary:
	var i0 := int(floorf((cx - r) / STEP)) - 1
	var i1 := int(ceilf((cx + r) / STEP)) + 1
	var best_d2 := INF
	var bpx := 0.0
	var bpy := 0.0
	var steep := 0.0
	var full_cover := false
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var si0 := int(roundf(float(st.x0) / STEP))
		var si1: int = si0 + e.size() - 1
		if si1 < i0 or si0 > i1:
			continue
		if si0 <= i0 and si1 >= i1:
			full_cover = true
		var ia := maxi(i0, si0)
		var ib := mini(i1, si1)
		# surface segments of this stroke inside the window
		var ax := float(ia * STEP)
		var ay: float = BASE_Y - e[ia - si0]
		for i in range(ia, ib):
			var bx := float((i + 1) * STEP)
			var by: float = BASE_Y - e[i + 1 - si0]
			steep = maxf(steep, absf(by - ay) / STEP)
			var v := closest_on_seg(cx, cy, ax, ay, bx, by)
			if v.z < best_d2:
				best_d2 = v.z
				bpx = v.x
				bpy = v.y
			ax = bx
			ay = by
		# vertical skirts where the stroke genuinely ENDS inside the window
		# (a cut face) — not at the window border of a continuing stroke
		if si0 >= i0:
			var ex := float(si0 * STEP)
			var ey: float = BASE_Y - e[0]
			var v := closest_on_seg(cx, cy, ex, ey, ex, fill_bottom)
			if v.z < best_d2:
				best_d2 = v.z
				bpx = v.x
				bpy = v.y
		if si1 <= i1:
			var ex := float(si1 * STEP)
			var ey: float = BASE_Y - e[e.size() - 1]
			var v := closest_on_seg(cx, cy, ex, ey, ex, fill_bottom)
			if v.z < best_d2:
				best_d2 = v.z
				bpx = v.x
				bpy = v.y
	var dist := sqrt(best_d2)   # INF when no ground is in reach
	var nx := 0.0
	var ny := -1.0   # degenerate (center exactly on the surface): straight up
	if best_d2 < INF and dist > 0.0001:
		nx = (cx - bpx) / dist
		ny = (cy - bpy) / dist
	return {"dist": dist, "nx": nx, "ny": ny, "px": bpx, "py": bpy,
			"steep": steep, "full_cover": full_cover}

# one segment of a sweep test: does the path (px0,py0)+(mvx,mvy)·t cross
# segment (ax,ay)->(bx,by) entering from its up-normal side (normal =
# (sdy, -sdx) for the chosen direction)? Records the EARLIEST crossing in
# `out` (keys hit/px/py/nx/ny/t). Shared by ground_sweep below — the
# segment orientation encodes which side is "outside".
func sweep_cross(out: Dictionary, px0: float, py0: float, mvx: float, mvy: float, ax: float, ay: float, bx: float, by: float) -> void:
	var sdx := bx - ax
	var sdy := by - ay
	var denom := mvx * sdy - mvy * sdx
	if denom < -0.000001:
		var qx := ax - px0
		var qy := ay - py0
		var t := (qx * sdy - qy * sdx) / denom
		var u := (qx * mvy - qy * mvx) / denom
		var best_t: float = out.t
		if t >= 0.0 and t <= 1.0 and u >= 0.0 and u <= 1.0 and t < best_t:
			out.t = t
			var sl := sqrt(sdx * sdx + sdy * sdy)
			out.hit = true
			out.px = px0 + mvx * t
			out.py = py0 + mvy * t
			out.nx = sdy / sl
			out.ny = -sdx / sl

# swept GROUND test for one physics step — the platform_sweep pattern for
# the terrain itself (terrain collision v2, 2026-07-17, user's design):
# THE DIRT BODY DOES NOT COLLIDE. Only surfaces do — riding surfaces from
# above, cut-face skirts from outside — and this test is what catches a
# point moving fast enough to skip past a surface in one 8ms step. A
# point that ends a step inside the dirt WITHOUT having crossed a surface
# was never on a collision course with one (it slipped in through a
# tunnel's soft rock, or glitched) — it gets NO push and falls free to
# the local kill depth, instead of the old solid-interior recovery that
# teleported it up through the soil to the surface (the round-6 diag
# capture: a wheel leaving a tunnel's tube top got yanked 285px up onto
# the mountainside while its twin was still in the bore).
func ground_sweep(px0: float, py0: float, px1: float, py1: float) -> Dictionary:
	var out := {"hit": false, "px": 0.0, "py": 0.0, "nx": 0.0, "ny": -1.0, "t": INF}
	var mvx := px1 - px0
	var mvy := py1 - py0
	if mvx == 0.0 and mvy == 0.0:
		return out
	var i0 := int(floorf(minf(px0, px1) / STEP)) - 1
	var i1 := int(ceilf(maxf(px0, px1) / STEP)) + 1
	for st in strokes:
		var e: PackedFloat32Array = st.elevs
		var si0 := int(roundf(float(st.x0) / STEP))
		var si1: int = si0 + e.size() - 1
		if si1 < i0 or si0 > i1:
			continue
		var ia := maxi(i0, si0)
		var ib := mini(i1, si1)
		# riding-surface segments, left->right: up-normal = from above
		var ax := float(ia * STEP)
		var ay: float = BASE_Y - e[ia - si0]
		for i in range(ia, ib):
			var bx := float((i + 1) * STEP)
			var by: float = BASE_Y - e[i + 1 - si0]
			sweep_cross(out, px0, py0, mvx, mvy, ax, ay, bx, by)
			ax = bx
			ay = by
		# cut-face skirts where the stroke genuinely ends in the window —
		# oriented so their outward normal faces AWAY from the dirt: the
		# wall of a void blocks from outside, never from within
		if si0 >= i0:
			var ex := float(si0 * STEP)
			var ey: float = BASE_Y - e[0]
			sweep_cross(out, px0, py0, mvx, mvy, ex, fill_bottom, ex, ey)
		if si1 <= i1:
			var ex := float(si1 * STEP)
			var ey: float = BASE_Y - e[e.size() - 1]
			sweep_cross(out, px0, py0, mvx, mvy, ex, ey, ex, fill_bottom)
	return out

# closest point on segment (ax,ay)-(bx,by) to (cx,cy), packed as
# Vector3(px, py, squared distance) — a value type, no allocation in the
# 120 Hz collision path
func closest_on_seg(cx: float, cy: float, ax: float, ay: float, bx: float, by: float) -> Vector3:
	var dx := bx - ax
	var dy := by - ay
	var len2 := dx * dx + dy * dy
	var t := 0.0
	if len2 > 0.0:
		t = clampf(((cx - ax) * dx + (cy - ay) * dy) / len2, 0.0, 1.0)
	var px := ax + dx * t
	var py := ay + dy * t
	var ddx := cx - px
	var ddy := cy - py
	return Vector3(px, py, ddx * ddx + ddy * ddy)

# is this blob one of the caller's skip-list entries? Identity compare
# (is_same), never ==: Dictionary == is a deep compare, and two distinct
# blobs could conceivably hold equal data. Used by the drop-through move
# (hold S): the bike hands collide a list of blobs it is deliberately
# falling through, and only THOSE blobs go quiet — a second platform
# stacked below still catches the bike.
func platform_skipped(skip: Array, pl: Dictionary) -> bool:
	for sp in skip:
		if is_same(sp, pl):
			return true
	return false

# is x within a blob's horizontal span (padded by `margin`)? Drop-through's
# release test uses this: a body center hovering just past a platform's end
# column can still contact its tip (closest point = the endpoint), so the
# span is padded by the wheel radius before "off the platform" counts.
func platform_span_has(pl: Dictionary, x: float, margin: float) -> bool:
	var top: PackedFloat32Array = pl.top
	var x0: float = float(pl.x0)
	var x1: float = x0 + float(top.size() - 1) * STEP
	return x >= x0 - margin and x <= x1 + margin

# closest point on any platform TOP surface to a circle center — the
# platforms' collision query (milestone 3). TOPS ONLY: one-way platforms
# have no collidable sides or undersides, so a wheel rising or flying
# through a slab finds nothing here worth reacting to — the CALLER applies
# the one-way gate (accept the contact only when its normal points mostly
# up, i.e. the wheel center approaches from above). dist is INF when no
# platform top is in reach; with no platforms at all this early-outs, so
# ground-only tracks pay nothing. `skip` = blobs to ignore entirely
# (drop-through in progress — see platform_skipped).
func platform_contact(cx: float, cy: float, r: float, skip: Array = []) -> Dictionary:
	var best_d2 := INF
	var bpx := 0.0
	var bpy := 0.0
	var best_pl = null   # the blob that owns the closest point — the caller's
						 # one-way test compares cy against THIS blob's top line
	if not platforms.is_empty():
		var i0 := int(floorf((cx - r) / STEP)) - 1
		var i1 := int(ceilf((cx + r) / STEP)) + 1
		for pl in platforms:
			if not skip.is_empty() and platform_skipped(skip, pl):
				continue
			var top: PackedFloat32Array = pl.top
			var si0 := int(roundf(float(pl.x0) / STEP))
			var si1: int = si0 + top.size() - 1
			if si1 < i0 or si0 > i1:
				continue
			var ia := maxi(i0, si0)
			var ib := mini(i1, si1)
			var ax := float(ia * STEP)
			var ay: float = BASE_Y - top[ia - si0]
			for i in range(ia, ib):
				var bx := float((i + 1) * STEP)
				var by: float = BASE_Y - top[i + 1 - si0]
				var v := closest_on_seg(cx, cy, ax, ay, bx, by)
				if v.z < best_d2:
					best_d2 = v.z
					bpx = v.x
					bpy = v.y
					best_pl = pl
				ax = bx
				ay = by
	var dist := sqrt(best_d2)   # INF when nothing is in reach
	var nx := 0.0
	var ny := -1.0   # degenerate (center exactly on the surface): straight up
	if best_d2 < INF and dist > 0.0001:
		nx = (cx - bpx) / dist
		ny = (cy - bpy) / dist
	return {"dist": dist, "nx": nx, "ny": ny, "px": bpx, "py": bpy, "pl": best_pl}

# swept platform-top test for one physics step: did the straight path from
# (px0, py0) to (px1, py1) CROSS a platform top surface, entering from
# above? At 5th-gear speeds a wheel covers ~15 px per 120 Hz step — more
# than its own 13 px radius — so it can start a step above a top and end it
# below without platform_contact ever seeing a passable normal (the
# instantaneous normal points DOWN once the center is under the surface,
# which reads as "rising from below" and the one-way gate lets it through:
# the 2026-07-16 high-speed landing punch-through). This test is immune to
# that: a genuine rise-through crosses the polyline from BELOW and a side
# pass never crosses it at all, so only real landings register. Entering
# from above is exactly denom < 0 below (tops iterate left→right, so the
# up-normal is (sdy, -sdx)). Returns the EARLIEST crossing on the path:
#   hit    — true when a from-above crossing exists
#   px/py  — the crossing point on the platform top
#   nx/ny  — the crossed segment's unit up-normal
#   pl     — the blob that owns the crossed segment (drop-through needs to
#            know WHICH platform a sweep landing stood the wheel on)
# The caller applies the one-way slope gate and radius push-out itself,
# mirroring platform_contact's division of labor. `skip` = blobs to ignore
# entirely (drop-through in progress — see platform_skipped).
func platform_sweep(px0: float, py0: float, px1: float, py1: float, skip: Array = []) -> Dictionary:
	var out := {"hit": false, "px": 0.0, "py": 0.0, "nx": 0.0, "ny": -1.0, "pl": null}
	if platforms.is_empty():
		return out
	var mvx := px1 - px0
	var mvy := py1 - py0
	if mvx == 0.0 and mvy == 0.0:
		return out
	var i0 := int(floorf(minf(px0, px1) / STEP)) - 1
	var i1 := int(ceilf(maxf(px0, px1) / STEP)) + 1
	var best_t := INF
	for pl in platforms:
		if not skip.is_empty() and platform_skipped(skip, pl):
			continue
		var top: PackedFloat32Array = pl.top
		var si0 := int(roundf(float(pl.x0) / STEP))
		var si1: int = si0 + top.size() - 1
		if si1 < i0 or si0 > i1:
			continue
		var ia := maxi(i0, si0)
		var ib := mini(i1, si1)
		var ax := float(ia * STEP)
		var ay: float = BASE_Y - top[ia - si0]
		for i in range(ia, ib):
			var bx := float((i + 1) * STEP)
			var by: float = BASE_Y - top[i + 1 - si0]
			var sdx := bx - ax
			var sdy := by - ay
			# denom = path × segment; negative = path pierces the segment's
			# up side (canvas y is down). Zero/positive = parallel, grazing
			# along, or crossing up from underneath — all pass-through.
			var denom := mvx * sdy - mvy * sdx
			if denom < -0.000001:
				var qx := ax - px0
				var qy := ay - py0
				var t := (qx * sdy - qy * sdx) / denom
				var u := (qx * mvy - qy * mvx) / denom
				if t >= 0.0 and t <= 1.0 and u >= 0.0 and u <= 1.0 and t < best_t:
					best_t = t
					var sl := sqrt(sdx * sdx + sdy * sdy)
					out.hit = true
					out.px = px0 + mvx * t
					out.py = py0 + mvy * t
					out.nx = sdy / sl
					out.ny = -sdx / sl
					out.pl = pl
			ax = bx
			ay = by
	return out

# slope of the ground in canvas coordinates (y points DOWN, like the JS canvas)
func slope_at(x: float) -> float:
	return (ground_y_at(x + 4.0) - ground_y_at(x - 4.0)) / 8.0
