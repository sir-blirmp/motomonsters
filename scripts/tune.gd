# =========================================================================
# FEEL KNOBS — TUNE + GEARS + pitch-sensitivity setting + automatic
# transmission. Direct port of the JS TUNE/GEARS/PITCH_SENS/AutoShift.
# All values verbatim from game.js.
# =========================================================================
extends Node

const GRAVITY := 860.0    # px/s^2 — arcade gravity: floaty jumps, climbable hills

# =========================================================================
# GARAGE — bike customization (2026-07-20). The classic WHEEL_R / WHEELBASE
# / SUSP_REST / CHASSIS_M / WHEEL_M constants became the mutable, per-wheel
# knobs below, and BIKE_LIMITS is the fence around the playground: every
# knob is clamped through it on load, on reset, and on every slider move,
# so no config can put a wheel off screen or blow up the 120 Hz integrator.
# Homage rule: within the fence, ANY combination is legal — wheelchair,
# drag racer, clown bike, overlapping-wheel monoball. There are no wrong
# answers, only limits.
#
# Stability math behind the fence (don't loosen casually — every corner
# of this box was swept in a Python re-sim of the integrator, 2026-07-20:
# rest-settle + full-gas 5s + 250px drop across all geometry extremes):
# explicit Euler at dt = 1/120 needs damp*dt/m < ~1 per wheel AND
# damp*arm^2*dt/inertia < ~1 on the pitch axis — that second term is why
# inertia derives from wheelbase SQUARED (bike_inertia below) and why
# suspDamp / wheel mass / chassisM stop where they do. Failure modes seen
# when loosened: energy-GAINING drop bounces (damp hi vs mass lo), rest
# jitter on asymmetric-arm builds (chassisM lo), and gas-stuck bikes whose
# belly perma-drags the ground (the clearance rule in apply_bike).
# =========================================================================
var BIKE_LIMITS := {   # lo / hi fences + the STOCK bike ("def")
	"rearR":    {"lo": 6.0,   "hi": 30.0,  "def": 13.0},    # wheel radius, px
	"frontR":   {"lo": 6.0,   "hi": 30.0,  "def": 13.0},
	"rearArm":  {"lo": 14.0,  "hi": 72.0,  "def": 25.05},   # axle distance from chassis center, px
	"frontArm": {"lo": 14.0,  "hi": 72.0,  "def": 25.05},
	"rideH":    {"lo": 2.0,   "hi": 34.0,  "def": 8.0},     # chassis height above the axles, px
	"suspK":    {"lo": 90.0,  "hi": 800.0, "def": 300.0},   # spring rate (both wheels)
	"suspDamp": {"lo": 4.0,   "hi": 14.0,  "def": 12.0},    # damper — LOW = boingy (the
															# garage slider shows it inverted
															# as BOINGINESS)
	"chassisM": {"lo": 0.45,  "hi": 2.2,   "def": 0.8},     # frame + rider mass
	"rearWm":   {"lo": 0.15,  "hi": 0.7,   "def": 0.25},    # per-wheel mass
	"frontWm":  {"lo": 0.15,  "hi": 0.7,   "def": 0.25},
	"powerS":   {"lo": 0.4,   "hi": 2.65,  "def": 1.0},     # scales every gear's shove
	"vmaxS":    {"lo": 0.55,  "hi": 2.5,   "def": 1.0}      # scales every gear's top speed
}

# the current bike — booted to stock, overwritten by user://bike.json
var bike_rear_r := 13.0
var bike_front_r := 13.0
var bike_rear_arm := 25.05
var bike_front_arm := 25.05
var bike_ride_h := 8.0
var bike_susp_k := 300.0
var bike_susp_damp := 12.0
var bike_chassis_m := 0.8
var bike_rear_wm := 0.25
var bike_front_wm := 0.25
var bike_power_s := 2.0
var bike_vmax_s := 2.0

# BIKE_LIMITS key -> the var above (one table, so save/load/reset/clamp
# never drift out of sync with each other)
var BIKE_VARS := {
	"rearR": "bike_rear_r", "frontR": "bike_front_r",
	"rearArm": "bike_rear_arm", "frontArm": "bike_front_arm",
	"rideH": "bike_ride_h", "suspK": "bike_susp_k", "suspDamp": "bike_susp_damp",
	"chassisM": "bike_chassis_m", "rearWm": "bike_rear_wm", "frontWm": "bike_front_wm",
	"powerS": "bike_power_s", "vmaxS": "bike_vmax_s"
}

# suspension max travel follows ride height (stock: 8 + 10 = the old 18) —
# a monster-truck stance gets long legs, a slammed chassis short ones
func susp_travel() -> float:
	return bike_ride_h + 10.0

# pitch inertia is DERIVED from the build (it used to be the hand-tuned
# 500): heavier frame = more planted, longer wheelbase = MUCH lazier to
# flip — the wheelbase term is SQUARED like real rotational inertia
# (I ~ m*L^2), which is also what keeps the damper's pitch-axis coupling
# numerically stable on long-armed builds (see the fence notes above).
# Equals exactly 500 on the stock bike, so the tuned feel is untouched;
# a stubby clown bike bottoms out at the clamp and flips like a coin.
func bike_inertia() -> float:
	var wb: float = (bike_rear_arm + bike_front_arm) / 50.1
	return clampf(500.0 * sqrt(bike_chassis_m / 0.8) * wb * wb, 180.0, 2400.0)

# clamp every knob through its fence, refresh the derived inertia, and
# push the wheel-side values into the LIVE bike (wheel dicts carry their
# own r/k/damp/m — geometry and masses are read from here each step, so
# they follow automatically). Call after any knob changes.
func apply_bike() -> void:
	for key in BIKE_VARS:
		var lim: Dictionary = BIKE_LIMITS[key]
		var v: float = float(get(BIKE_VARS[key]))
		set(BIKE_VARS[key], clampf(v, float(lim.lo), float(lim.hi)))
	# CLEARANCE RULE (cross-knob, so it lives here rather than the fence
	# table): the chassis center must rest >= 13px above the ground —
	# below ~10 its own collision radius perma-drags the dirt and the bike
	# can't accelerate at all (the sweep's "gas-stuck" failure). Tiny
	# wheels simply force a bit more ride height; the ride-height slider
	# visibly snaps to the floor, which doubles as the "why won't it go
	# lower" explanation. Slammed stances on stock wheels still allowed
	# (13 + 2 = 15) — and bottoming out on a hard landing still belly-
	# scrapes honestly, this only fences the RESTING pose.
	bike_ride_h = maxf(bike_ride_h, 13.0 - minf(bike_rear_r, bike_front_r))
	inertia = bike_inertia()
	var b = GameState.bike
	if b != null and b.rear != null:
		b.rear.r = bike_rear_r
		b.rear.k = bike_susp_k
		b.rear.damp = bike_susp_damp
		b.rear.m = bike_rear_wm
		b.front.r = bike_front_r
		b.front.k = bike_susp_k
		b.front.damp = bike_susp_damp
		b.front.m = bike_front_wm
		# PARKED-BIKE REBUILD (2026-07-20 playtest fix): the 120 Hz physics
		# loop only steps while RIDING — on the start line the bike is a
		# statue posed by the last place_at, so geometry changes (arms, ride
		# height, wheel size) sat invisible until something rebuilt it
		# (which is why quit-and-relaunch "applied" them). Re-stand a PARKED
		# bike on the spot with the new build; a bike paused MID-RUN is left
		# alone — its speed and position are sacred, and the springs morph
		# it live within a few steps of resuming anyway.
		var st: String = GameState.state
		if st == "paused":
			st = GameState.prev_state
		if st == "ready" or st == "menu":
			b.place_at(b.mid_x())

func reset_bike() -> void:
	for key in BIKE_VARS:
		var lim: Dictionary = BIKE_LIMITS[key]
		set(BIKE_VARS[key], float(lim.def))
	apply_bike()

# ---- persistence: its own user://bike.json (NOT settings.json, NOT the
# track save format — the current bike is a player thing, not a track
# thing; exported .dirtbike.json files stay byte-compatible)
const BIKE_PATH := "user://bike.json"

# the current build as a plain camelCase dict — the bike.json format, and
# also what GhostRec embeds into every finished recording so a ghost keeps
# the bike that actually set it (2026-07-20 user request)
func bike_as_dict() -> Dictionary:
	var d := {}
	for key in BIKE_VARS:
		d[key] = float(get(BIKE_VARS[key]))
	return d

# shape-check a build dict arriving from a FILE (imported track's ghost):
# every known knob clamped through the fence, missing/garbage keys fall
# back to stock, non-dict returns null — which callers treat as "no build
# recorded" (the ghost then wears the player's current bike, the legacy
# behavior)
func sanitize_bike(d):
	if not (d is Dictionary):
		return null
	var out := {}
	for key in BIKE_VARS:
		var lim: Dictionary = BIKE_LIMITS[key]
		var v = d.get(key)
		if (v is float or v is int) and is_finite(float(v)):
			out[key] = clampf(float(v), float(lim.lo), float(lim.hi))
		else:
			out[key] = float(lim.def)
	return out

func save_bike() -> void:
	var f := FileAccess.open(BIKE_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(bike_as_dict()))

func load_bike() -> void:
	if not FileAccess.file_exists(BIKE_PATH):
		return
	var f := FileAccess.open(BIKE_PATH, FileAccess.READ)
	if f == null:
		return
	var d = JSON.parse_string(f.get_as_text())
	if d is Dictionary:
		for key in BIKE_VARS:
			var v = d.get(key)
			if v is float or v is int:
				set(BIKE_VARS[key], float(v))
	apply_bike()   # garbage-proof: whatever was in the file, the fence holds

# --- STYLE BOOST (2026-07-17, replaced the flip/wheelie TIME bonuses):
# style used to subtract seconds from the race clock, but the ghost replay
# is indexed by that clock — every payout yanked the ghost backwards along
# its path (the disappear/reappear bug) and made "am I ahead?" unreadable.
# Style now pays a SPEED BOOST instead: the clock is pure riding time (the
# ghost is always positionally honest) and the reward shows up where a race
# can see it — as position on the track. Land a flip, watch yourself reel
# the ghost in. A crash-landing still pays nothing (settle window below).
# EXPONENTIAL COMBO: flips banked in one payout compound — each extra flip
# is worth FLIP_MULT times the one before it, total FLIP_BOOST *
# (MULT^n - 1)/(MULT - 1). At 2.0: 1 flip = 0.7s, 2 = 2.1s, 3 = 4.9s of
# boost. FLIP_MULT 1.0 = linear. The boost burns only while the rear wheel
# is on something (it pauses mid-air, resumes on landing) and shoves past
# the rev limiter — drag reels the bike back down afterwards.
const BOOST_ACCEL := 1200.0  # px/s^2 of extra shove while boosting, on top of the engine
const BOOST_MAX := 8.0       # cap on banked boost seconds — combos add, this clamps
const FLIP_BOOST := 0.7      # boost seconds for the FIRST flip of a combo
const FLIP_MULT := 2.0       # each extra combo flip is worth this × the previous one
# banked flips pay out once the bike has kept a wheel down for this long
# without tumbling (the settle window, 2026-07-13): a one-wheel touch, a
# bump-launch and a clean second landing keep every flip — only an actual
# crash inside the window voids them. The timer pauses while airborne.
const FLIP_SETTLE := 0.5    # seconds a landing must stick before flips pay

# --- WHEELIE (2026-07-14): with the front wheel up and the rear planted,
# holding the nose there stops being a mouse-POSITION job and becomes a
# mouse-WIGGLE job — the balance is a real inverted pendulum about the
# rear contact patch. Below wheelie_balance gravity drops the nose back
# down (wiggle too slowly and the wheelie just ends); past it the bike
# runs away over backwards on its own and the existing 126° crash check
# ends the story (wiggle too hard = loop out). Mutable vars = future
# garage knobs, like the pitch feel above.
var wheelie_min_angle := 0.35   # rad of nose-up (vs the local slope) before wheelie balance takes over
var wheelie_ramp := 0.25        # rad above min over which mouse-position torque fades into pendulum+pump
var wheelie_balance := 1.15     # rad — the unstable balance point (~66°): stay under it or loop out
var wheelie_tip := 2.6          # rad/s^2 pendulum strength — how hard gravity pushes AWAY from balance
var wheelie_pump_gain := 5.0    # rad/s^2 of nose-up per unit of smoothed wiggle rate
var wheelie_damp := 1.5         # pitch-spin damping while balancing, keeps it saveable
const WHEELIE_MIN_DIST := 300.0          # px on the rear wheel before a wheelie pays anything
const WHEELIE_BOOST_PER_PX := 0.7 / 300.0  # boost seconds per px on the rear wheel — 300px = one flip's worth
const WHEELIE_GAP := 0.25       # s of grace bridging front-wheel taps / small bumps mid-wheelie

# --- respawn safety window (used by Track.respawn_spot): a respawn spot
# only qualifies when every surface segment within RESPAWN_SLOPE_WIN px
# of it stays gentler than RESPAWN_MAX_SLOPE — the window is a buffer
# zone, not just the bike's footprint, so the bike never spawns ON or
# NEXT TO a face it can't hold. Shrink the window (or raise the slope
# cap) if respawns keep retreating too far from steep features like
# hill crests; grow it if spawns feel too close to cliffs.
const RESPAWN_MAX_SLOPE := 1.2    # tan of the steepest allowed slope (1.0 = 45°)
const RESPAWN_SLOPE_WIN := 30.0   # px each side of the spot that must be gentle

# --- respawn spot preference: among all SAFE spots at-or-behind the
# bike, take the one costing the least backtracking along the course; the
# y-weight makes height difference cost a little backtrack too, which is
# what keeps a crash ON a sky island respawning on the island instead of
# the ground far below. Raise it if islands lose to ground under them;
# lower it if respawns climb to high ground too eagerly.
const RESPAWN_Y_WEIGHT := 0.15    # px of backtrack one px of height difference costs

# --- stuck auto-reset (2026-07-13): pinned at full throttle without
# moving for STUCK_TIME = wedged somewhere the physics can't escape →
# blink respawn on the nearest safe ground. Abuse-proof by construction:
# respawn_spot picks the NEAREST spot to the bike (it never advances
# down-track), and sitting still for the timer is always slower than
# riding, so there's nothing to farm.
const STUCK_THROTTLE := 0.85   # throttle above this = "trying to move"
const STUCK_SPEED := 20.0      # px/s — slower than this = "going nowhere"
const STUCK_TIME := 2.5        # seconds of both before the auto reset

# --- hop (SPACE): a small bunny-jump off whatever the wheels are touching.
# STAGED like a mountain-bike bunny hop (2026-07-16): press SPACE and the
# rider first PRELOADS — shoves the chassis down into its suspension for a
# visible squat — then the front wheel launches (nose comes up first), and
# the rear "scoops" up a beat later, catching up so the bike levels out in
# the air. The lags are deliberately short so the timing still feels like
# one gameplay jump, not a tricks-combo input.
const HOP_VY := 190.0       # px/s launch speed — apex ≈ 27px (~2 wheel radii)
const HOP_COOLDOWN := 0.35  # s between hops, so SPACE can't be a jetpack
const HOP_PRELOAD_T := 0.10   # s of squat before liftoff — "just a bit" of push-down
const HOP_PRELOAD_V := 90.0   # px/s the chassis is shoved into the suspension
const HOP_REAR_LAG := 0.06    # s the rear wheel trails the front (short, for gameplay)
const HOP_FRONT_BOOST := 1.15 # front wheel launch speed, × HOP_VY — front pops first
const HOP_REAR_BOOST := 1.25  # rear scoop launch speed, × HOP_VY — catches back up
const HOP_PITCH_KICK := 1.6   # rad/s of nose-UP handed to the chassis at launch
const HOP_LEVEL_KICK := 1.3   # rad/s of nose-down at the rear scoop — levels out

# --- drop-through (hold S): standing on a one-way platform and holding S
# makes THAT platform pass-through so the bike falls off it — the escape
# hatch for landing on a sky island you meant to ride under. Only the
# blob(s) actually under the wheels go quiet; anything stacked below still
# catches the bike. No knob here on purpose: release is geometric, not
# timed — the blob stays pass-through exactly until the whole bike has
# fallen below its top line (bike.gd drop_tick / drop_cleared), so there is
# no duration to tune.

# --- mines (2026-07-20, the first PLACED OBJECT): a spiky ball a track
# designer clicks onto a surface; touch it with a WHEEL and the run ends
# in the ordinary crash tumble. The design contract is hop-as-skill-gate:
# a cleanly timed bunny hop (apex ≈ 27px, HOP_VY²/2g) must clear a mine
# reliably, rolling into one must trigger reliably. Only wheels trigger —
# "keep your wheels off it" is readable; chassis grazes are forgiven.
# Trigger geometry: crash when dist(wheel center, mine center) <
# mine_trigger_r + WHEEL_R, i.e. the wheel CIRCLE enters the trigger
# circle. The mine is BURIED (playtest art direction, same day): its
# center sits ON the surface line, only a dirt mound + red glint showing.
# Sim-tuned for the buried center: a rolling wheel center passes 13px
# above it (dist = WHEEL_R exactly), a hopped wheel ~40px at apex —
# trigger_r sits between. Hitting one is an arcade insta-respawn with a
# dirt explosion, NOT the tumble crash (main.gd).
var mine_body_r := 7.0          # ball radius — sets the mound/glint size and the
								# eraser grab radius; mostly under the dirt now
var mine_trigger_r := 10.0      # kill circle around the mine center — a wheel
								# circle overlapping it = crash. Bigger = crueler.
var mine_snap_r := 48.0         # editor: a mine click must land within this of a
								# surface (ground/platform top/tunnel floor) — the
								# placement snaps onto that surface. Farther = no place.
var mine_respawn_clear := 90.0  # respawn spots keep at least this far from every
								# mine — "never respawn onto a mine"
var mine_expl_flecks := 70      # dirt flecks one mine explosion throws
var mine_expl_speed := 640.0    # px/s top launch speed of the dirt geyser
var mine_respawn_delay := 0.35  # s the rider is simply GONE after the boom —
								# the beat of impact before the reset (the camera
								# holds on the explosion for it)
var mine_drop_h := 80.0         # px above the respawn surface the bike drops in
								# from, so the reset lands with a suspension squish
								# (~0.49 s of fall) instead of teleporting

# --- crash explosion (2026-07-22, replaces the "CRASH!" banner): a tumble
# crash shatters the bike into flying parts — every body panel, both wheels
# and the rider blow outward from the chassis center, spin, then shrink and
# fade — plus a burst of dirt kicked up at the impact point. The bike itself
# is hidden for the tumble beat (world_draw.draw_bike), so the debris IS the
# crash; the ordinary respawn timing is untouched (main.gd, 0.35 s tumble).
# The pieces outlive the tumble like dirt flecks do, settling through the
# blink and the fresh bike dropping back in.
var crash_debris_speed := 240.0   # px/s radial burst speed off the chassis center
								  # (each part also gets a ±40% random spread)
var crash_debris_up := 150.0      # px/s extra upward kick on every part, so the
								  # wreck erupts up-and-out instead of just sideways
var crash_debris_inherit := 0.55  # fraction of the bike's velocity the parts carry
								  # (a fast crash throws the wreck down-track)
var crash_debris_gravity := 1.0   # fraction of world GRAVITY the parts feel on the
								  # way down (1.0 = full weight — they drop hard)
var crash_debris_spin := 11.0     # rad/s max tumble each part spins at (random sign)
var crash_debris_life := 1.15     # base seconds a part lives; it holds full size,
								  # then shrinks + fades over its final third
var crash_dust_flecks := 52       # dirt flecks the impact kicks up at the crash spot
var crash_dust_speed := 360.0     # px/s top launch speed of that dirt burst

# --- trampolines (2026-07-20, the SECOND placed object — same bare {x, y}
# anchor-on-the-surface format as mines, same editor snap/resnap/eraser
# wiring). Unlike a mine this one COLLIDES: a taut mat stretched tramp_h
# above the anchor, half a mat-width to each side, leaned along the local
# surface. The contract is speed-in = launch-out: the bounce restitution
# SCALES with impact speed along the mat normal — a soft touch barely
# stirs the mat (e below 1 bleeds energy, so a resting bike just sits),
# come in hot and e climbs past 1 and the mat throws the whole bike
# (wheel AND chassis get the kick — wheel-only impulses die in the
# suspension travel clamp). One-way from above, like platform tops.
var tramp_half_w := 26.0        # px half-width of the mat — a 52px pad, about one
								# bike length; also the eraser's grab reach
var tramp_h := 12.0             # px the mat stands above its surface anchor —
								# frame-leg height AND the physics mat's offset.
								# Deliberately UNDER the wheel radius (13): a bike
								# rolling in at ground level then has its wheel
								# center just above the mat plane, so it mounts
								# the mat and rides across (lab-sim finding — at
								# 20 the one-way gate let the bike roll clean
								# under the mat, which read as a ghost trampoline)
var tramp_snap_r := 48.0        # editor: a click must land within this of a
								# surface to place (same rule as mine_snap_r)
var tramp_e_min := 0.35         # restitution at a soft touch — gentle, damped,
								# a parked bike doesn't jitter
var tramp_e_max := 1.30         # restitution coming in HOT — past 1.0 the mat
								# adds energy, that's the launch
var tramp_vn_lo := 80.0         # px/s impact speed where the e ramp starts (and
								# below which the chassis gets no kick at all)
var tramp_vn_hi := 700.0        # px/s impact speed where e reaches tramp_e_max —
								# ~a 370px free fall
var tramp_max_out := 1150.0     # px/s cap on the post-bounce normal speed, so
								# stacked/repeated bounces can't run away to orbit
var tramp_chassis_kick := 0.55  # share of the wheel's bounce impulse the chassis
								# ALSO receives on a real hit — this is what makes
								# the whole bike launch instead of one wheel
var tramp_respawn_clear := 90.0 # respawn spots keep at least this far from every
								# trampoline — never respawn onto a live mat
var tramp_sag_max := 10.0       # px the drawn mat bows at full flex (visual only)

# --- platform LOOK (visual only — the bike rides the drawn surface line;
# none of these touch collision, one-way behavior, or saves). The rocky
# underside is derived on demand from the top line (track.gd:
# platform_bot_elev / plat_jag / platform_taper), so these knobs reshape
# every platform, old saves included, next time the terrain draws.
# MUTABLE vars: future garage/editor sliders can move them at runtime —
# call Track.mark_all_dirty() afterwards to force a live rebake.
var plat_base_depth := 20.0    # px of solid earth band hugging the surface line
var plat_spike_depth := 25.0   # px the rock teeth may reach below the base band
							   # (total max depth = base + spike)
var plat_spike_width := 15.0   # px base width of one underside rock tooth
var plat_taper_px := 20.0      # a platform's ends pinch to a point over this span —
							   # 0 = square-cut ends, bigger = longer, pointier tips
var plat_random := 1.0         # tooth variety dial: 1 = every tooth rolls its own
							   # peak position / sharpness / depth (varied rock),
							   # 0 = identical teeth (uniform sawtooth), between = between
var plat_seed := 0.0           # any other number = a completely different (but still
							   # deterministic) set of rocks on every platform

# --- GROUND TERRAIN LOOK (2026-07-22, visual only — none of these touch
# collision or saves; the bike still rides the drawn surface line). The dirt
# body under every ground stroke is painted as three color STEPS from the
# surface down, plus a lighter crust stroke riding the surface itself. These
# restyle every ground stroke, on every track, next time the terrain bakes.
# MUTABLE vars: change live, then call Track.mark_all_dirty() for a rebake.
#
# CONSTANT-THICKNESS STEPS: the step depths are measured PERPENDICULAR to the
# surface, so a band keeps the same on-screen thickness whether the ground is
# flat or a steep hillside — the renderer fattens the vertical drop by the
# local slope (before this, bands looked pinched on steep faces, see the
# screenshot). On flat ground perpendicular == vertical, so on the flats the
# depths read as plain px and the look is unchanged.
var terrain_surface_col := Color("ba8284ff")   # crust stroke riding the surface — the
											  # lightest brown (call it step 0)
var terrain_surface_thickness := 10.0          # px width of that surface crust stroke
var terrain_step1_col := Color("c68255ff")     # body fill just under the surface
var terrain_step2_col := Color("9c5f3aff")     # mid underground band
var terrain_step3_col := Color("6a452dff")     # deep underground band (also fills to the bottom)
var terrain_step2_depth := 46.0    # perpendicular px below the surface where step 2 begins
var terrain_step3_depth := 130.0   # perpendicular px below the surface where step 3 begins
# --- VERY DEEP dirt (2026-07-22): an optional 4th, darker color step BELOW
# step 3, so the deepest underground (pit bottoms, and the far bottom of the
# screen in deep valleys) fades into a darker earth tone than the darkest dirt
# band instead of holding a flat step3 brown all the way down. Perpendicular
# depth like the other steps; with terrain_gradient on it reads as a SUBTLE
# deep gradient rather than a hard 4th band. Set terrain_deep_step_on = false
# for the old 3-step look. MUTABLE: change then call Track.mark_all_dirty().
var terrain_deep_step_on := true            # master switch for the 4th very-deep step
var terrain_step4_col := Color("472f1eff")  # very-deep dirt, darker than terrain_step3_col
var terrain_step4_depth := 320.0            # perpendicular px below the surface where step 4 begins
# GRADIENT / DITHER dial: 0 = three hard color steps (the classic look);
# 1 = the steps blend into a smooth vertical gradient, surface color fading
# down to the deep color. Anything between softens the seams partway.
var terrain_gradient := 5.0
var terrain_grad_res := 10.0    # px per gradient slice when terrain_gradient > 0 —
								# smaller = smoother but more draw work per bake
								# (bakes only happen on edits, so this stays cheap)
var terrain_slope_thicken_max := 3.0   # cap on how much a steep face may fatten a
									   # band's vertical drop — guards near-vertical
									   # faces from running a band off the bottom
var terrain_band_smooth := 24.0   # px window the band-thickening slope is measured
								  # over. The step bands fatten with the OVERALL face
								  # angle, not every little kink in the hand-drawn
								  # crust — small = the bands mirror each wobble
								  # (drippy stalactites under the surface), bigger =
								  # smoother underground that follows only the broad
								  # hillside. Doesn't touch the crust line itself.

# UNDERGROUND CONTOUR SMOOTHING (2026-07-22): the underground color bands
# (everything below the crust) used to hang from the RAW per-column surface,
# so every tiny kink in the hand-drawn crust bent the color seams with it and
# the deep dirt read as vertical 'rust streaks'. This averages the surface
# contour the bands hang from over a window, so the color seams follow the
# BROAD shape of the ground instead of each wobble. The crust stroke and the
# body band (band 0) still follow the surface EXACTLY -- only the deeper color
# steps are smoothed, and they are clamped so they can never rise above the
# true surface. 0 = old behaviour (bands mirror every kink); bigger = smoother
# underground (fewer streaks) that ignores fine detail. MUTABLE: change then
# call Track.mark_all_dirty() for a rebake. (Independent of terrain_band_smooth,
# which only smooths band THICKNESS on steep faces, not the contour itself.)
var terrain_underground_smooth := 90.0   # px window the underground bands' base contour is averaged over (0 = off)

# SURFACE-FADE SHELL (2026-07-25): how the light surface hue blends down into
# the deep dirt. The old approach fattened each color band's vertical drop by
# the local slope (terrain_band_smooth / terrain_slope_thicken_max); that
# multiplier swung column to column beside every cliff and notch, so the
# light brown ran hundreds of px deeper in some columns than their neighbors
# and the fade read as long vertical STREAKS on and around steep faces. The
# light shell is now traced at a TRUE constant distance from the surface
# instead (a disc of this radius rolled along the ground contour): identical
# on flats and uniform hillsides, but it wraps crests and cliff faces with
# one consistent margin and cannot streak. Bands deeper than the shell hang
# plain vertical below it -- everything there is already dark-on-dark.
# terrain_blend_shell is the disc radius in px: roughly "how thick the light
# surface layer reads on any face". Keep it near terrain_step3_depth so the
# whole light-to-dark blend rides the shell. 0 = the old slope-thickening
# behaviour exactly (terrain_band_smooth / terrain_slope_thicken_max only
# apply then). MUTABLE: change then call Track.mark_all_dirty() to rebake.
var terrain_blend_shell := 130.0

# EDITOR FAST TERRAIN (2026-07-25): the editor rebakes touched chunks every
# brush frame, and the full dirt look (gradient sub-bands + rock-texture
# overlays) makes each of those bakes ~10x the polygon work of the classic
# hard color steps -- sculpting felt sluggish. With this ON, Edit Mode bakes
# plain dirt: the gradient collapses to the hard steps (terrain_gradient
# treated as 0) and both texture overlays are skipped, so the brush stays
# snappy. The riding view is untouched -- entering/exiting the editor
# already rebakes every chunk, so the look swaps cleanly at the mode
# change. Turn OFF to sculpt with the full fade and textures visible
# (slower brush).
var editor_fast_terrain := true

# --- UNDERGROUND ROCK TEXTURE (2026-07-22, quick look): a single grayscale
# rock tile (assets/terrain_texture_1.png) laid UNIFORMLY over the dirt body
# from the surface down to terrain_tex_depth, tiled at a fixed WORLD size
# (terrain_tex_tile = world px for one full texture width, aspect preserved).
# World-locked, so it never swims with the camera and tiles seam-free across
# chunks. MULTIPLIED over the dirt bands (rock luma × the band's own color,
# so the dirt color shows THROUGH the rock), down to the texture depth; the
# plain color bands still show below it. MUTABLE: change then call
# Track.mark_all_dirty() to rebake. (For crisp far-zoom, enable Mipmaps +
# Repeat on the texture's import — the draw already forces GPU repeat.)
var terrain_tex_on := true          # master switch for the rock-texture overlay
var terrain_tex_depth := 120.0      # perpendicular px below the surface the texture reaches
var terrain_tex_tile := 712.0       # world px for one full texture width — smaller =
									# smaller, more-repeated rocks; bigger = chunkier
var terrain_tex_strength := 0.25     # multiply strength / layer opacity: 1 = full rock
									# multiply, 0 = texture invisible (bands only). Lower
									# it if the rock darkens the dirt too much
var terrain_tex_fade := 70.0        # perpendicular px over which the rock texture FADES
									# OUT to nothing as it nears terrain_tex_depth, so there's
									# no hard line where the texture stops — it dissolves into
									# the plain deep dirt. Full terrain_tex_strength from the
									# surface down to (terrain_tex_depth - terrain_tex_fade),
									# then ramps linearly to 0 at terrain_tex_depth. 0 = hard
									# cut (old behavior); >= terrain_tex_depth fades across the
									# whole textured band starting at the surface

# --- DEEP UNDERGROUND TEXTURE (2026-07-22): the deep dirt BELOW the crust
# texture — the exposed rock around and under bored tunnels — used to be flat
# step3 color. This lays a tile over that deep region (tinted by
# terrain_step3_col) from where the crust fades out down to the fill bottom, so
# the deep dirt reads as the same rock as the surface. It CROSSFADES with the
# crust over the crust's own fade band ([terrain_tex_depth - terrain_tex_fade ..
# terrain_tex_depth]) — deep ramps in as the crust ramps out — so there's no
# hard line between them. Uses its OWN asset res://assets/terrain_deep_texture_1.png
# and FALLS BACK to the crust tile (terrain_texture_1.png) until that file
# exists, so it matches the surface today and swaps to a distinct deep texture
# the moment you drop one in. MUTABLE: change then call Track.mark_all_dirty().
var terrain_deep_tex_on := true       # master switch for the deep-dirt texture
var terrain_deep_tex_strength := 0.5  # layer opacity / multiply strength, 0 = off
var terrain_deep_tex_tile := 512.0    # world px for one full texture width (bump this
									# up for chunkier, coarser deep rock than the crust)

# --- START-PAD EASE (the DRAW tool's ALIGN TO PLATFORM toggle,
# 2026-07-17 rework): with the toggle on, the first align_blend_px of
# course after the start pad are a MANAGED BUFFER ZONE — a cubic hermite
# connector from the pad's edge (height 0, slope 0) out to wherever the
# drawn line sits at the zone's far edge, value AND slope matched at
# both ends. The track always eases off the pad with no step and no
# kink, whatever gets scribbled in the zone; the expression is fixed and
# has nothing to do with the PEN SMOOTH slider. Widen for a longer,
# lazier roll-out; shrink for a snappier departure.
var align_blend_px := 160.0    # px of managed ease zone after the start pad

# --- START-PAD ELEVATION (2026-07-22): how high the flat starting pad
# (Track's non-editable [0, START_PLATFORM_W] region) sits, in elevation px
# above baseline zero — POSITIVE = higher on screen, so the bike spawns up
# there and, since the camera follows the bike, the start reframes against
# the painted background. Track.stamp_start_pad re-stamps the pad to this
# value every time ground is installed, so it's global (not saved per track)
# and can't compound through save/load. It's an ABSOLUTE height, not a course
# edit: the pad stays flat and the drawn course keeps its own shape, so a
# non-zero value leaves a step where the pad meets the course (the DRAW tool's
# ALIGN TO PLATFORM ease still eases from height 0 — pair a raised pad with a
# manual roll-in, or ask for the ease to track this value). 0 = the classic
# ground-level start pad (unchanged behavior).
var start_pad_elev := 0

# --- TUNNEL knobs (2026-07-17). Unlike the platform set above, tunnel_h
# DOES touch collision: it is the tube's clearance — how far above the
# floor the containment test claims the bike, and how tall the tube is
# drawn. Below the floor the tunnel owns its column all the way down
# (the rock under a bore never collides, like the rock under a platform
# line). The editor knobs shape how the TUNNEL tool validates clicks;
# the colors restyle every drawn tube.
# MUTABLE vars for garage/editor sliders — collision reads them live;
# after changing tunnel_h or a color at runtime, call
# Track.mark_all_dirty() so the baked tubes redraw.
# CAUTION with tunnel_h: tunnels bored under a SMALLER tunnel_h are
# shallower than the new tube is tall — the tube then pokes through the
# hillside mid-bore and can swallow a rider off the surface above.
# Raising tunnel_h means re-boring existing tunnels (new bores demand the
# matching depth automatically).
var tunnel_h := 260.0            # px of tube clearance above the floor, measured
								# PERPENDICULAR to it — the tube stays this wide
								# at every angle (steep sections stretch their
								# vertical extent to match). Bike + rider
								# (~60px tall) fit comfortably at 92
var tunnel_snap := 40.0         # editor: cursor within this many px of a ground
								# surface reads as a valid MOUTH (pink highlight)
var tunnel_depth_margin := 26.0 # editor: a path node must sit tunnel_h + this
								# below the surface, so the tube can never poke
								# out of the hillside mid-bore
var tunnel_min_dx := 40.0       # editor: each node must advance at least this
								# far along x (no doubling back)
var tunnel_min_span := 120.0    # editor: entrance and exit can't be closer
# STEEP-FACE GRIP (2026-07-17, the crash rule: hitting a wall must never
# end the run — only being upside down may): when a wheel slams a steep
# tunnel face harder than tunnel_grip_vn, the chassis sheds its into-face
# velocity together with the wheel, so the suspension never sees the huge
# relative compression that catapult-spins the bike past the 126° crash
# check half a second after a wall tap. The bike bonks, scrubs speed, and
# stays rideable. Raise tunnel_grip_vn if steep landings feel too dead,
# lower it if hard entries still buck; flip tunnel_grip off for the old
# fully-honest impacts.
var tunnel_grip := true         # forgiveness on hard steep-face hits inside bores
var tunnel_grip_vn := 260.0     # px/s of into-face slam before the grip engages
var tunnel_fill := Color("2b1b10ff")            # the bored-out tube's dark interior
var tunnel_floor_line := Color("#4a2f1c")      # packed dirt line the wheels ride
var tunnel_ceiling_shade := Color("#1c110a")   # soft shadow band under the ceiling
var tunnel_ceiling_shade_distance := 2.0   # inner-shadow DISTANCE: px the dark leading edge sits below the rocky ceiling teeth (0 = right on the teeth)
var tunnel_ceiling_shade_softness := 30.0  # inner-shadow SOFTNESS: px the shadow fades over, full at the leading edge down to nothing (bigger = softer/deeper)
var tunnel_ceiling_shade_opacity := 0.2    # inner-shadow darkness at the leading edge, 0..1 (0 = off)

# --- TUNNEL CEILING ROCK (2026-07-17, visual only): the same jagged-teeth
# treatment the platform undersides get, hung from every tube's ceiling —
# the dark fill stops short where a tooth juts down, so the surrounding
# dirt reads as broken rock overhead. Nothing here touches collision:
# there is no ceiling collider at all, and containment still reads the
# smooth tunnel_ceil_y. Teeth are keyed by absolute column (and shifted
# by plat_seed, same as platform rocks), so reloads and rebakes regrow
# identical ceilings; they scale away as a tube pinches shut at a mouth.
# MUTABLE vars: tweak live, then Track.mark_all_dirty() to see it.
var tun_rock_depth := 10.0     # px the ceiling teeth may reach down into the
							   # tube (0 = the old smooth ceiling)
var tun_rock_width := 70.0     # px base width of one ceiling tooth
var tun_rock_random := 1.0     # variety dial, like plat_random: 1 = every tooth
							   # rolls its own peak/sharpness/depth, 0 = uniform
							   # sawtooth, between = between

# --- BIKE LOOK: WHEELS, STRUTS, BODYWORK, RIDER (visual only — none of
# these touch physics; collision still uses the garage wheel radii). All are
# MUTABLE vars, so tweak them live and the next redraw shows it. Every color
# below is a full recolor of the whole bike + rider, part by part; the
# defaults reproduce the stock traced-SVG paint exactly. Homage: the Mac
# Classic original had NO spokes and the wheels floated free of the frame —
# set wheel_spoke_count = 0 and bike_struts_show = false for that look.

# ---- WHEELS. draw_wheel() paints, from outside in: knobby tire ring,
# bright rim ring, then these spokes, then the dark hub. Everything already
# scales with the wheel's garage radius (stock = 13px), so these knobs are
# quoted at that stock size and grow/shrink with a monster or clown wheel.
var wheel_spokes_visible := false   # master on/off for spokes — false hides them
								   # outright (same result as count 0, but keeps
								   # your count/width dialed in for flipping back)
var wheel_spoke_count := 3         # spoke LINES per wheel, each a full diameter
								   # (so N lines = 2N evenly-spaced arms). 3 =
								   # the stock look. 0 = NO spokes (see-through
								   # wheel — the classic look).
var wheel_spoke_width := 1.2       # spoke thickness in px at the stock 13px wheel
var wheel_spoke_color := Color("#5a6068")   # spoke tint
var wheel_tire_color := Color("554c46ff")    # knobby outer tire ring
var wheel_rim_color := Color("455057ff")     # bright rim ring inside the tire
var wheel_hub_color := Color("#26211e")     # dark center hub

# ---- STRUTS: the little arms the frame reaches down to the wheels with —
# the rear swingarm and the front fork. Turn them off to let the wheels
# "float" off the bike like the original. (The frame body, seat, tank etc.
# are separate traced artwork and are NOT affected by these.)
var bike_struts_show := false       # false = no swingarm / no fork (floating wheels)
var bike_swingarm_width := 3.5     # rear arm thickness, px
var bike_swingarm_color := Color("#4b535d")
var bike_fork_width := 3.0         # front fork thickness, px
var bike_fork_color := Color("#3c3530")

# ---- BODYWORK: the traced-SVG panels of the machine itself. The three red
# panels (rear fender, tank/shroud, front fender) are one livery color, so
# bike_body_color repaints the whole machine in one move — the classic
# "change the bike's color" knob. (In world_draw these defaults double as
# the lookup KEYS into the art, so keep them distinct from each other.)
var bike_body_color := Color("#d8322e")    # fenders + tank + shroud (main livery)
var bike_frame_color := Color("#3b4149")   # steering head + bar clamp
var bike_engine_color := Color("#6b7480")  # engine + cases
var bike_seat_color := Color("#1d1d24")    # seat

# ---- RIDER: the little person on the bike. Not strictly "the bike," but
# here so a full repaint can match the kit to the machine.
var rider_suit_color := Color("#3f6fd8")   # jersey — torso + arm
var rider_pants_color := Color("#2b3d6e")  # thigh + shin
var rider_gear_color := Color("#1d1d24")   # boots + gloves
var rider_helmet_color := Color("#f2f2f2") # helmet shell
var rider_visor_color := Color("#22262e")  # visor

# --- REAR-WHEEL DIRT SPRAY (visual only — none of these touch physics).
# Flecks of dirt kick up behind the rear tire whenever it's driving on a
# surface. Both the AMOUNT of dirt and the ENERGY of each fleck follow the
# throttle, so a gentle roll dribbles a little dust and pinning it roosts.
# MUTABLE vars: tweak live from the editor or a future garage slider.
var dirt_rate := 90.0         # flecks/second at FULL throttle (scales down with gas)
var dirt_min_throttle := 0.22  # below this much gas the tire kicks up nothing
var dirt_speed := 240.0        # px/s kick-back speed at full throttle
var dirt_speed_rand := 0.45    # 0..1 random speed variation per fleck (0 = uniform)
var dirt_up_kick := 90.0      # px/s of extra pop away from the surface
var dirt_spread := 0.5         # rad of random cone around the kick-back direction
var dirt_life := 0.6           # seconds a fleck lives — it fades out over this
var dirt_size := 1.2           # px base fleck radius
var dirt_size_rand := 2      # px of extra random radius on top of the base
var dirt_gravity := 0.85       # fraction of world GRAVITY the flecks feel
var dirt_max := 160            # hard cap on live flecks (perf guard)

# --- camera zoom: the ladder of zoom levels, closest first. Each entry is
# a scale factor (1.0 = world drawn actual size; smaller = further out —
# 1.0/2.4 shows 2.4x more track). - / = and the on-screen buttons walk the
# ladder; add, remove or retune entries freely, everything adapts.
# PINCH ZOOM (2026-07-19) is CONTINUOUS: a trackpad magnify gesture or a
# two-finger touch pinch glides anywhere between zoom_min_scale and
# zoom_max_scale — the ladder is only where the buttons/keys land (they
# snap a pinched in-between scale to the nearest rung first). Keep every
# ladder entry inside the pinch range, or the buttons will fight the
# clamp. CAUTION dropping zoom_min_scale below 1/4: multi-lap echo
# terrain is baked ECHO_SPAN wide (terrain_render.gd) — a wider max view
# needs a wider echo or the world visibly runs out near the lap seams.
const ZOOM_LEVELS := [1.0, 1.0 / 1.5, 1.0 / 4]
const ZOOM_DEFAULT := 4     # index the game starts on: 0 = closest,
							# last entry = farthest (racing is more fun
							# seeing well ahead — 2026-07-12 decision)
var zoom_max_scale := 1.0       # closest a pinch may come in
var zoom_min_scale := 1.0 / 4   # farthest a pinch may pull out (= the ladder's last rung)
var pinch_sens := 1.0           # >1 = a pinch travels more zoom, <1 = lazier

# --- CAMERA FOLLOW (2026-07-19; every state except the editor, where the
# camera belongs to the player). The camera EASES toward a point that
# holds the bike cam_offset_x/y from the view's top-left corner, leading
# the bike's velocity by cam_lead_x/y seconds so the screen looks where
# the bike is GOING. The cam_edge_* margins are a HARD guarantee on top
# of the feel: if a big dive or launch ever outruns the ease (the old
# bike-off-the-bottom-of-the-screen bug at close zoom), the camera is
# dragged along just enough that the bike never crosses them. Everything
# here is in DESIGN px (the 960x540 screen space), so each knob means the
# same thing at every zoom; keep the offsets inside the margins.
var cam_offset_x := 280.0    # design px from the view's LEFT edge to the bike
var cam_offset_y := 320.0    # design px from the view's TOP edge to the bike
var cam_lead_x := 0.3        # seconds of horizontal velocity the camera leads by
var cam_lead_y := 0.12       # seconds of vertical velocity lead — helps dives and
							 # big jumps; 0 = the old pure-ease vertical follow
var cam_follow_x := 8.0      # per-second catch-up rate toward the x target
var cam_follow_y := 4.0      # per-second catch-up rate toward the y target
var cam_edge_x := 70.0       # the bike never gets closer than this to the left/right edges
var cam_edge_top := 60.0     # ...nor to the top edge
var cam_edge_bottom := 80.0  # ...nor to the bottom edge (the descent guard)

# --- IN-EDITOR TEST RUN & TRAJECTORY SIMS (jump-testing rework
# 2026-07-19). The editor keeps the last ride as a scrubbable ghost;
# PAUSING the scrubber branches headless physics sims off the current
# frame's exact state — one colored arc per throttle policy (TestSim) —
# so a jump can be tested without re-riding from the start line. Sims run
# the real 120 Hz integrator on the current (edited) terrain; the budget
# spreads the work across editor frames, so arcs bloom over a few frames
# instead of hitching one. Landing markers grade each touchdown by how
# far the flight direction diverged from the ground it hit.
var test_sim_seconds := 3.5    # how far ahead each arc simulates
var test_sim_rollout := 0.6    # extra seconds simulated past touchdown (the rollout)
var test_sim_budget := 960     # physics steps per editor frame, shared by all arcs —
							   # lower it if scrubbing ever stutters, raise it for
							   # instanter arcs
var test_land_good := 0.26     # rad of flight-vs-ground mismatch at touchdown
							   # below this = GREEN (a flow landing, ~15°)
var test_land_ok := 0.7        # ...below this = AMBER; above = RED (a slam, ~40°+)
var test_trail_tol := 3.0      # px of ground change under a trail sample before that
							   # part of the trail draws stale (undo un-fades it)

# --- BACKGROUND ART (2026-07-21): the hand-painted parallax stack that
# replaced the procedural sky. Drawn UNDER the terrain in sky_draw.gd, back
# to front: a Godot GRADIENT, then the distant blue hills, then the arid
# foreground range. bg_sky_1.png is a pure vertical gradient (zero horizontal
# variation), so it's reproduced in-engine here — crisper, resolution-free,
# and trivially tweakable — instead of blitting the PNG. The two texture
# layers are the artist's seamless 4112px-wide PNGs, tiled horizontally and
# bottom-anchored to a SHARED baseline (bg_base_y), so at the home camera
# they compose into the mockup exactly; the different parallax factors slide
# them apart as the camera moves. The sun (kept, drawn between the gradient
# and the hills) is unchanged. Everything scales with the view (× the
# 540->visible_h factor), so zoom keeps the proportions. Tune by playtest.
var bg_gradient_top := Color("#6299ba")   # sky color at the top of the screen
var bg_gradient_bot := Color("#add9e3")   # sky color at the horizon (both sampled
										  # straight from bg_sky_1.png)
var bg_gradient_mid := 0.5     # fraction of screen height over which the gradient
							   # ramps top->bot; flat bot color below it (matches
							   # how the PNG goes solid past its halfway point)
var bg_scale := 0.16           # game-px per source-px at a 540-tall view — the ONE
							   # dial that sizes the whole stack. Smaller = the
							   # ranges sit lower and smaller; bigger = they loom.
var bg_base_y := 560.0         # design-y (960x540 space) the layers' BOTTOM edge
							   # rests on. >540 tucks the bottom below the screen so
							   # the opaque fill bleeds behind the terrain. Lower
							   # this number to raise the whole horizon.
# VERTICAL GLUE (2026-07-22): when true, the layers are pinned vertically to
# the framing they have on the start pad (GameState.sky_anchor_y) and never
# drift up or down — tracks that descend every lap can't push the horizon off
# its bottom limit anymore. Horizontal parallax (px, below) is unaffected. Set
# false to restore the old behavior where the layers also parallax vertically
# with the live camera (the py factors below drive that live motion).
var bg_glue_vertical := true
# per-layer parallax: 0 = pinned to the sky (never moves), 1 = locked to the
# world like the terrain. Nearer layers move faster, so arid > hills. px is
# horizontal, py vertical; yoff nudges just that layer's baseline in design-px.
# (With bg_glue_vertical on, py sets the fixed vertical offset from the frozen
# start anchor rather than a live per-frame motion.)
var bg_hills_px := 0.12        # distant blue hills — slow, they're far away
var bg_hills_py := 0.10
var bg_hills_yoff := 0.0
var bg_arid_px := 0.30         # arid range — faster, it's the nearest background
var bg_arid_py := 0.22
var bg_arid_yoff := 0.0

func _ready() -> void:
	# GameState boots before Tune (autoload order), so the default zoom is
	# pushed onto it here rather than read from there
	GameState.zoom_scale = float(ZOOM_LEVELS[clampi(ZOOM_DEFAULT, 0, ZOOM_LEVELS.size() - 1)])

# --- suspension & chassis: these all moved to the GARAGE block at the top
# of this file (bike_ride_h, susp_travel(), bike_chassis_m, bike_*_wm) —
# the old SUSP_REST/SUSP_TRAVEL/CHASSIS_M/WHEEL_M constants are garage
# knobs now.

# feel knobs gathered as MUTABLE vars so the garage can adjust them
# at runtime (JS kept them in one mutable TUNE object).
var inertia := 500.0        # resistance to pitching — DERIVED from the garage
							# build since 2026-07-20 (see bike_inertia();
							# apply_bike() overwrites this value)
# NOTE: pitch_acc / air_trim / air_damp are the startup values only — the
# player's PITCH SENSITIVITY slider overwrites all three at boot and
# whenever it moves.
var pitch_acc := 40.0       # rider pitch authority when fully airborne, rad/s^2
var pitch_one_wheel := 0.5  # fraction of pitch_acc with ONE wheel down
var pitch_grounded := 0.15  # fraction with BOTH wheels down — suspension wins on flat
var air_trim := 0.2         # how hard the flight-path assist fights DELIBERATE pitch input
var air_damp := 0.35        # spin damping while pitch input is held
var pitch_reverse := 3.0    # multiplier on pitch torque when it FIGHTS the current spin
var drag := 0.00013         # aero drag coefficient
var roll := 5.0             # baseline rolling resistance, px/s^2-ish
# (susp_k / susp_damp became garage knobs: bike_susp_k / bike_susp_damp)

# Each gear: top speed (px/s), how hard it pushes (px/s^2), and how much of
# its power FADES away between the 70%-rpm power peak and redline (fade 0..1).
# Modeled on a real 5-speed dirt box (CRF450R ratios).
var gears := [
	{"vmax": 240.0,  "acc": 3450.0, "fade": 0.65},
	{"vmax": 470.0,  "acc": 2450.0, "fade": 0.85},
	{"vmax": 745.0,  "acc": 2000.0, "fade": 0.96},
	{"vmax": 1030.0, "acc": 1550.0, "fade": 1.0},
	{"vmax": 1760.0, "acc": 1360.0, "fade": 1.5}
]

const SETTINGS_PATH := "user://settings.json"   # replaces the JS localStorage keys

# ---- PITCH SENSITIVITY (player setting) --------------------------------
# One pause-menu slider scaling how eagerly the bike obeys pitch input.
# 50% = the tuned baseline; 0% = heavy and planted; 100% = flicky.
const PITCH_SENS_RANGE := {   # [slider at 0%, slider at 100%] — midpoint = baseline
	"pitch_acc": [9.0, 17.0],
	"air_trim":  [0.5, 0.1],
	"air_damp":  [0.65, 0.25]
}

func apply_pitch_sens() -> void:
	var s := clampf(GameState.pitch_sens, 0.0, 1.0)
	for k in PITCH_SENS_RANGE:
		set(k, lerpf(PITCH_SENS_RANGE[k][0], PITCH_SENS_RANGE[k][1], s))

func set_pitch_sens(v: float) -> void:
	GameState.pitch_sens = clampf(v, 0.0, 1.0)
	apply_pitch_sens()
	save_settings()

# ---- AUTOMATIC TRANSMISSION --------------------------------------------
# ALWAYS ON since 2026-07-13: manual shifting was retired from the front
# end — the game settled into light-hearted arcade territory, and manual
# gears were a keyboard-only edge over mobile players. The gears, this
# shifter and the per-track allowAuto save field all remain under the
# hood, so a future "pro mode" could resurface them.
# Shift logic: grab the next gear just shy of the rev limiter; when revs
# sag below the power band on a climb, kick down — but only if the lower
# gear won't instantly redline. Cooldowns stop it hunting.
var auto_cool := 0.0        # seconds until the next shift is allowed
const AUTO_UP_RPM := 0.92   # upshift just shy of the limiter
const AUTO_DOWN_RPM := 0.55 # revs sagging below the power band (peak is at 0.7)
const AUTO_DOWN_MAX := 0.88 # ...but only if the lower gear lands under this rpm
const AUTO_UP_COOL := 0.25
const AUTO_DOWN_COOL := 0.2

# called every frame while riding (skipped mid-tumble)
func auto_shift_tick(dt: float) -> void:
	auto_cool -= dt
	if auto_cool > 0.0:
		return
	var b = GameState.bike
	if not b.rear.contact:   # airborne: shifting does nothing useful
		return
	if b.rpm >= AUTO_UP_RPM and b.gear < gears.size() - 1:
		b.shift_up()
		auto_cool = AUTO_UP_COOL
		return
	if b.gear > 0 and b.throttle > 0.1 and b.rpm < AUTO_DOWN_RPM \
			and b.vx() / (float(gears[b.gear - 1].vmax) * bike_vmax_s) <= AUTO_DOWN_MAX:
		b.shift_down()   # the downshift kick — revs jump back into the meat
		auto_cool = AUTO_DOWN_COOL

# ---- settings persistence (pitchSens, one JSON file; the old autoShift
# key is neither written nor read now that the automatic is always on) ----
func save_settings() -> void:
	var f := FileAccess.open(SETTINGS_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({
			"pitchSens": GameState.pitch_sens,
			"showFps": GameState.show_fps
		}))

func load_settings() -> void:
	if not FileAccess.file_exists(SETTINGS_PATH):
		return
	var f := FileAccess.open(SETTINGS_PATH, FileAccess.READ)
	if f == null:
		return
	var d = JSON.parse_string(f.get_as_text())
	if d is Dictionary:
		var ps = d.get("pitchSens", 0.5)
		if ps is float or ps is int:
			GameState.pitch_sens = clampf(float(ps), 0.0, 1.0)
		var sf = d.get("showFps", false)
		if sf is bool:
			GameState.show_fps = sf
