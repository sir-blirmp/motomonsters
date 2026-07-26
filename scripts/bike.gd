# =========================================================================
# BIKE PHYSICS — verbatim port of the JS Bike class (game.js section 3).
# The bike is two wheels (point masses) joined by a rigid rod. Everything
# else — frame, rider — is just drawn on top. The engine pushes the REAR
# wheel along the ground surface. Runs at a fixed 120 Hz step (see main.gd).
#
# This intentionally does NOT use Godot's physics engine: the whole
# integrator is custom, so the tuned feel carries over exactly.
# =========================================================================
class_name Bike
extends RefCounted

var chassis: Dictionary   # x, y, vx, vy, angle, ang_vel
var rear: Dictionary      # x, y, vx, vy, contact, k, damp
var front: Dictionary
var prev: Dictionary      # last physics step's pose, for render interpolation
var gear := 0
var throttle := 0.0       # 0..1
var brake := 0.0          # 0..1
var spin := 0.0           # wheel rotation, for drawing spokes
var rpm := 0.0            # physics revs (speed vs gear)
var revs := 0.0           # audible/display revs (spins up free in the air)
var air_pitch := 0.0      # -1..1 in-air rotation input from mouse height
var hop_cool := 0.0       # seconds until the next hop is allowed
var flip_accum := 0.0     # net radians rotated during the current air time
var flip_prev_angle := 0.0
var takeoff_slope := 0.0  # ground angle under the bike when it left the ground —
						  # flips are counted RELATIVE to the terrain (see below)
var was_airborne := false
var pending_flips := 0    # completed flips banked at touchdown — main.gd
						  # pays the style boost (or discards them on a crash)
var boost_t := 0.0        # STYLE BOOST tank, in seconds — flips/wheelies bank it
						  # via main.gd; burns only while the rear wheel is
						  # planted, shoving BOOST_ACCEL through the drivetrain
var wheelie_pump := 0.0   # smoothed mouse-WIGGLE rate — main.gd feeds it each frame;
						  # this is the up-torque source while balancing a wheelie
var wheelie_active := false
var wheelie_dist := 0.0   # px carried on the rear wheel during the current wheelie
var wheelie_gap := 0.0    # grace timer bridging front-taps/bumps (Tune.WHEELIE_GAP)
var pending_wheelie := 0.0  # banked boost seconds — main.gd pays after the settle
							# window (or voids them on a crash, same as flips)
var hop_stage := 0        # staged bunny hop: 0 idle, 1 preloading, 2 front up / rear pending
var hop_t := 0.0          # time left in the current hop stage
var hop_nx := 0.0         # launch direction captured when the hop began (the
var hop_ny := 0.0         # contact normal — hops push away from the surface)
var hop_squat := 0.0      # 0..1 smoothed squat amount, world_draw crouches the rider by it
var drop_input := false   # hold-S "fall through the platform" input — main.gd
						  # feeds it every frame while riding (false in a tumble)
var drop_ignore: Array = []   # the platform blobs being dropped through right now

var phantom := false      # true on TestSim's scratch bikes — they run full
						  # physics (including trampoline bounces) but must
						  # leave no world-side marks: no mat-flex writes,
						  # no sfx (a sim arc squishing mats the rider can
						  # see would be pure confusion)
							  # (identity refs — collide passes them to Track as a
							  # skip list, so ONLY these blobs go quiet). A blob
							  # leaves the list when the whole bike has passed
							  # below its top line — see drop_tick

func _init() -> void:
	reset()

func reset() -> void:
	place_at(Track.start_x)

# set the bike down upright and stationary at x (start line + after
# crashes). `pl` is an optional platform blob to stand on instead of the
# ground — Track.respawn_spot picks it when a crash ends on a sky island —
# and `tn` an optional tunnel blob to stand INSIDE (a crash mid-bore
# respawns on the tunnel floor; containment picks the bike right back up).
func place_at(x: float, pl = null, tn = null) -> void:
	# garage bikes can have two different wheel sizes — set the chassis down
	# on the average and let the suspension settle the real stance (a tilted
	# chopper leans into its rake within a few steps)
	var avg_r: float = (Tune.bike_rear_r + Tune.bike_front_r) / 2.0
	var cy: float = land_y(x, pl, tn) - avg_r - Tune.bike_ride_h
	chassis = {
		"x": x, "y": cy, "ox": x, "oy": cy,
		"vx": 0.0, "vy": 0.0, "angle": 0.0, "ang_vel": 0.0
	}
	rear = make_wheel(x - Tune.bike_rear_arm, Tune.bike_rear_r, Tune.bike_rear_wm, pl, tn)
	front = make_wheel(x + Tune.bike_front_arm, Tune.bike_front_r, Tune.bike_front_wm, pl, tn)
	gear = 0
	throttle = 0.0
	brake = 0.0
	spin = 0.0
	rpm = 0.0
	revs = 0.0
	air_pitch = 0.0
	hop_cool = 0.0
	flip_accum = 0.0
	flip_prev_angle = 0.0
	takeoff_slope = 0.0
	was_airborne = false
	pending_flips = 0
	boost_t = 0.0
	wheelie_pump = 0.0
	wheelie_active = false
	wheelie_dist = 0.0
	wheelie_gap = 0.0
	pending_wheelie = 0.0
	hop_stage = 0
	hop_t = 0.0
	hop_nx = 0.0
	hop_ny = 0.0
	hop_squat = 0.0
	drop_input = false
	drop_ignore = []
	snapshot()

# remember where everything was one physics step ago — rendering
# interpolates between then and now so the sprite moves smoothly
func snapshot() -> void:
	prev = {"x": chassis.x, "y": chassis.y, "angle": chassis.angle,
			"rx": rear.x, "ry": rear.y,
			"fx": front.x, "fy": front.y}

# the surface to stand on at x: a tunnel's floor, a platform's top, or
# the ground
func land_y(x: float, pl, tn = null) -> float:
	if tn != null:
		return Track.tunnel_floor_y(tn, x)
	if pl != null:
		return Track.platform_top_y(pl, x)
	return Track.ground_y_at(x)

func make_wheel(x: float, r: float, m: float, pl = null, tn = null) -> Dictionary:
	var y: float = land_y(x, pl, tn) - r
	return {"x": x, "y": y,
			"ox": x, "oy": y,        # start-of-step position (platform sweep)
			"vx": 0.0, "vy": 0.0, "contact": true,
			"nx": 0.0, "ny": -1.0,   # last contact normal (cliff drive tangent + crash check)
			"cliff": false,          # last contact came from the polyline (cliff) path
			"plat": false,           # last contact was a one-way platform top
			"pl": null,              # the blob that owns that top (drop-through
									 # ignores exactly this blob; null off-platform)
			"tun": false,            # last contact was a tunnel floor
			"tramp": false,          # last contact was a trampoline mat
			"r": r, "m": m,          # garage: per-wheel radius + mass
			"k": Tune.bike_susp_k, "damp": Tune.bike_susp_damp}  # per-wheel spring (garage knobs)

# true when the bike lands mostly-to-fully upside down (~126°+ off the
# local slope). airborne at any angle is still saveable with pitch control.
# On ordinary ground this is the port's exact check (slope probe at
# mid_x). Near a drawn cliff that probe reads the near-vertical face as
# "the ground" and fired phantom crashes while the bike sat happily on
# the lip (2026-07-12 diag capture: ground=1.533 ≈ 88°) — there, the
# ground angle comes from the wheels' actual contact normals instead:
# the surface you're touching, not the wall next to you.
func crash_check() -> bool:
	if not rear.contact and not front.contact:
		return false
	var ga: float
	# a wheel resting on a PLATFORM must read the platform's angle, not the
	# ground far below it — so platform support joins the cliff case in
	# using the wheels' actual contact normals. A TUNNEL floor is the same
	# story with the ground far ABOVE instead: slope_at would read the
	# mountain's surface, not the floor the bike is riding.
	var on_plat: bool = (rear.contact and (rear.plat or rear.tun or rear.tramp)) \
			or (front.contact and (front.plat or front.tun or front.tramp))
	if on_plat or Track.steep_near(mid_x(), 30.0) >= CLIFF_SLOPE:
		# only SUPPORTING contacts vote on the ground angle: a wheel pressed
		# against a near-vertical face (contact normal mostly sideways —
		# e.g. the tail grazing the spike you just cleared while landing on
		# the next one) is a WALL touch, not ground the bike rests on, and
		# folding it into the slope reading fired phantom crashes in spike
		# fields (2026-07-13 playtest). Cut-face skirts (normal fully
		# horizontal) are excluded the same way.
		var nsx := 0.0
		var nsy := 0.0
		if rear.contact and rear.ny < CRASH_SUPPORT_NY:
			nsx += rear.nx
			nsy += rear.ny
		if front.contact and front.ny < CRASH_SUPPORT_NY:
			nsx += front.nx
			nsy += front.ny
		if nsx == 0.0 and nsy == 0.0:
			return false   # wall grazes only — nothing is supporting the
						   # bike, so it can't be "landed upside down" yet
		ga = atan2(nsx, -nsy)   # angle of the surface tangent (-ny, nx)
	else:
		ga = atan(Track.slope_at(mid_x()))
	var d := angle() - ga
	d = atan2(sin(d), cos(d))   # wrap to [-PI, PI]
	return absf(d) > 2.2

func mid_x() -> float: return chassis.x
func mid_y() -> float: return chassis.y
func vx() -> float: return chassis.vx
func vy() -> float: return chassis.vy
func angle() -> float: return chassis.angle

# HOP (2026-07-13, SPACE; staged 2026-07-16): a small bunny-jump along the
# average contact normal — hopping off a slope launches away from the
# slope, not straight up into it. Needs at least one wheel touching
# something; the cooldown keeps SPACE from being a jetpack.
#
# Staged like a real MTB bunny hop (per the coaching-video breakdown):
#   1. PRELOAD — "think of your body as a spring": the rider compresses,
#      shoving the chassis down into its suspension for HOP_PRELOAD_T. The
#      squat is the wind-up the player sees, and the compressed springs pay
#      the push back as free rebound at launch.
#   2. FRONT LIFT — chassis + front wheel launch along the stored normal
#      with a nose-up kick, like shifting your weight back off the preload.
#   3. REAR SCOOP — HOP_REAR_LAG later the rear wheel "scoops" up (weight
#      forward, toes pointed, in MTB terms) with a leveling counter-kick,
#      so the bike squares up in the air instead of mooning the landing.
# The lags are tuned short on purpose: it reads as one jump to the thumb,
# the theatre all happens inside ~a sixth of a second.
func hop() -> void:
	if hop_cool > 0.0 or hop_stage != 0:
		return
	var nsx := 0.0
	var nsy := 0.0
	if rear.contact:
		nsx += rear.nx
		nsy += rear.ny
	if front.contact:
		nsx += front.nx
		nsy += front.ny
	var n := sqrt(nsx * nsx + nsy * nsy)
	if n < 0.001:
		return   # fully airborne (or degenerate normals): nothing to push off
	nsx /= n
	nsy /= n
	hop_nx = nsx
	hop_ny = nsy
	# the preload: shove the chassis INTO the surface — the wheels stay
	# planted (collision holds them), so the frame visibly squats and the
	# suspension springs compress, ready to give the push back
	chassis.vx -= nsx * Tune.HOP_PRELOAD_V
	chassis.vy -= nsy * Tune.HOP_PRELOAD_V
	hop_stage = 1
	hop_t = Tune.HOP_PRELOAD_T
	hop_cool = Tune.HOP_COOLDOWN

# advances the staged hop each physics step (called from step). Impulse
# bookkeeping vs the old all-at-once hop: chassis 1.0x + front 1.15x at
# launch, rear 1.25x a beat later — the mass-weighted total comes out a
# whisker over the old 1.0x-everything, minus what the preload spends, so
# apex height stays in the same couple-of-wheel-radii ballpark.
func hop_tick(dt: float) -> void:
	# smoothed squat for the rider art: sink fast while preloading (stage 1),
	# spring back even faster once the launch goes
	var squat_target := 1.0 if hop_stage == 1 else 0.0
	hop_squat += (squat_target - hop_squat) * minf(1.0, dt * (26.0 if hop_stage == 1 else 40.0))
	if hop_stage == 0:
		return
	hop_t -= dt
	if hop_t > 0.0:
		return
	if hop_stage == 1:
		# FRONT LIFT: frame and front wheel go now — nose rises first.
		# (nose-up is NEGATIVE ang_vel: canvas y points down)
		chassis.vx += hop_nx * Tune.HOP_VY
		chassis.vy += hop_ny * Tune.HOP_VY
		front.vx += hop_nx * Tune.HOP_VY * Tune.HOP_FRONT_BOOST
		front.vy += hop_ny * Tune.HOP_VY * Tune.HOP_FRONT_BOOST
		chassis.ang_vel -= Tune.HOP_PITCH_KICK
		hop_stage = 2
		hop_t = Tune.HOP_REAR_LAG
	else:
		# REAR SCOOP: the back wheel catches up, the counter-kick levels the
		# bike out mid-air
		rear.vx += hop_nx * Tune.HOP_VY * Tune.HOP_REAR_BOOST
		rear.vy += hop_ny * Tune.HOP_VY * Tune.HOP_REAR_BOOST
		chassis.ang_vel += Tune.HOP_LEVEL_KICK
		hop_stage = 0
		hop_t = 0.0

# DROP-THROUGH (2026-07-20, hold S): one-way platforms can be fallen through
# on purpose — hold S while a wheel stands on one and that blob goes
# pass-through until the bike has genuinely fallen past it. Runs at the top
# of each step, reading the contact state the LAST step's collisions left:
#   - only the blob(s) actually under the wheels are ignored — a platform
#     stacked below still catches the bike (classic platformer selectivity)
#   - RELEASE IS GEOMETRIC, NOT TIMED: a blob leaves the ignore list only
#     when every body — both wheels AND the chassis — has passed below its
#     top line or left its span (drop_cleared). The first build used a
#     0.3 s timer and the sim caught it re-catching the CHASSIS: its center
#     rides ~35 px above the surface (higher than the wheel centers), so
#     timer expiry mid-fall parked the frame belly-down on the platform
#     with the wheels dangling through it. Once every center is below the
#     top, the ordinary one-way rules keep the blob passable on their own,
#     and a later approach from above lands normally.
#   - holding S through a landing chains: touch a lower platform with S
#     still down and the next step drops through that one too
# The ignore list holds blob IDENTITIES (Track compares with is_same);
# collide passes it to platform_contact/platform_sweep as a skip list.
# place_at clears everything — a respawn never inherits a half-drop.
func drop_tick() -> void:
	if not drop_ignore.is_empty():
		var keep: Array = []
		for pl in drop_ignore:
			if not drop_cleared(pl):
				keep.append(pl)
		drop_ignore = keep
	if not drop_input:
		return
	for w in [rear, front]:
		if w.contact and w.plat and w.pl != null:
			if not Track.platform_skipped(drop_ignore, w.pl):
				drop_ignore.append(w.pl)

# has the whole bike passed a dropped blob? True when no body's center is
# still at-or-above the blob's top line within its span (span padded by a
# wheel radius — the tip of a platform can contact a center standing just
# past its end column). Same PLAT_ABOVE_EPS the one-way gate uses, so
# "cleared" and "would the gate accept a contact" can never disagree.
func drop_cleared(pl: Dictionary) -> bool:
	for p in [rear, front, chassis]:
		# span padded by each body's own reach (wheels by their radius, the
		# chassis by its 10px collision radius)
		var pad: float = float(p.r) if p.has("r") else 10.0
		if Track.platform_span_has(pl, p.x, pad) \
				and p.y <= Track.platform_top_y(pl, p.x) + PLAT_ABOVE_EPS:
			return false
	return true

# hoist the whole bike straight up by h px, velocities untouched (zero
# after a place_at). The mine-respawn drop-in uses this: place_at stands
# the bike ON the surface, lift raises it so it falls back into place
# with a suspension squish — a reset, not a teleport. snapshot() keeps
# the render interpolation from streaking the hoist.
func lift(h: float) -> void:
	chassis.y -= h
	chassis.oy -= h
	for w in [rear, front]:
		w.y -= h
		w.oy -= h
	snapshot()

func shift_up() -> void:
	if gear < Tune.gears.size() - 1:
		gear += 1

func shift_down() -> void:
	if gear > 0:
		gear -= 1

# How hard the engine pushes right now.
# Torque BUILDS with revs and peaks around 70% of redline — so
# downshifting (which raises your revs) gives you a real kick.
func thrust() -> float:
	var g: Dictionary = Tune.gears[gear]
	# garage engine knobs: vmaxS stretches every gear's top speed, powerS
	# scales every gear's shove — the whole box moves together, so ratios,
	# fades and the auto-shifter's rpm logic all keep their tuned shape
	var vmax: float = float(g.vmax) * Tune.bike_vmax_s
	var r := clampf(chassis.vx / vmax, 0.0, 1.2)
	rpm = r
	if r >= 1.0:
		return 0.0                       # rev limiter — shift up!
	var f: float
	if r < 0.7:
		# building to the power peak (1st: clutch = full punch off the line)
		f = 1.0 if gear == 0 else 0.68 + 0.32 * (r / 0.7)
	else:
		# past the peak, power falls off by the gear's fade —
		# hills conveniently drop your revs right back into the meat
		f = 1.0 - ((r - 0.7) / 0.3) * g.fade
	return float(g.acc) * Tune.bike_power_s * f * throttle

func step(dt: float) -> void:
	hop_cool = maxf(0.0, hop_cool - dt)
	hop_tick(dt)
	drop_tick()
	var ch := chassis
	# start-of-step positions: these were ON or ABOVE every surface when the
	# last step's collisions finished, so the segment old→new is the exact
	# path to sweep against one-way platform tops (see collide_platform)
	ch.ox = ch.x
	ch.oy = ch.y
	for w in [rear, front]:
		w.ox = w.x
		w.oy = w.y
	var push := thrust()
	var cos_a := cos(ch.angle)
	var sin_a := sin(ch.angle)
	var down_x := -sin_a   # chassis "down", in world coords
	var down_y := cos_a

	# --- suspension: each wheel is tied to its mount by a spring + damper.
	# the spring pushes the wheel toward its rest spot under the mount; the
	# equal-opposite force is what the chassis feels (including pitch torque).
	# Garage geometry: each wheel hangs off its OWN arm (signed: rear back,
	# front forward — they need not match) at the build's ride height, and
	# carries its own mass.
	for pair in [[rear, -Tune.bike_rear_arm], [front, Tune.bike_front_arm]]:
		var w: Dictionary = pair[0]
		var arm: float = pair[1]
		var rx := arm * cos_a
		var ry := arm * sin_a
		var rest_x: float = ch.x + rx + down_x * Tune.bike_ride_h
		var rest_y: float = ch.y + ry + down_y * Tune.bike_ride_h
		var mvx: float = ch.vx - ch.ang_vel * ry   # mount velocity (incl. rotation)
		var mvy: float = ch.vy + ch.ang_vel * rx
		var fx: float = (rest_x - w.x) * w.k + (mvx - w.vx) * w.damp
		var fy: float = (rest_y - w.y) * w.k + (mvy - w.vy) * w.damp
		w.vx += (fx / w.m) * dt
		w.vy += (fy / w.m) * dt
		ch.vx -= (fx / Tune.bike_chassis_m) * dt
		ch.vy -= (fy / Tune.bike_chassis_m) * dt
		ch.ang_vel -= ((rx * fy - ry * fx) / Tune.inertia) * dt

	# --- chassis: gravity + drag
	ch.vy += Tune.GRAVITY * dt
	var csp: float = sqrt(ch.vx * ch.vx + ch.vy * ch.vy)
	if csp > 1.0:
		var d: float = Tune.drag * csp * csp * dt
		ch.vx -= (ch.vx / csp) * d
		ch.vy -= (ch.vy / csp) * d

	# --- wheels: gravity, engine drive, rolling resistance
	for wi in 2:
		var w := rear if wi == 0 else front
		w.vy += Tune.GRAVITY * dt
		if w.contact:
			var tx: float
			var ty: float
			if w.cliff:
				# cliff contact: tangent from the actual contact normal —
				# points around the lip instead of up the phantom wall
				tx = -w.ny
				ty = w.nx
			else:
				# ordinary ground: the port's exact slope tangent
				var m := Track.slope_at(w.x)
				var il := 1.0 / sqrt(1.0 + m * m)
				tx = il
				ty = m * il
			if wi == 0 and push > 0.0:   # rear wheel drive
				# engine pushes wheel and chassis together along the ground
				w.vx += tx * push * 0.5 * dt
				w.vy += ty * push * 0.5 * dt
				ch.vx += tx * push * 0.5 * dt
				ch.vy += ty * push * 0.5 * dt
			if wi == 0 and boost_t > 0.0:
				# STYLE BOOST (2026-07-17): the banked flip/wheelie reward
				# shoves through the rear wheel on top of the engine — no
				# gearing, no rev limiter, so it can push past top speed and
				# drag reels the bike back in once the tank runs dry. The tank
				# only burns while the drive wheel touches something: a boost
				# earned just before a jump pauses mid-air, resumes on landing.
				w.vx += tx * Tune.BOOST_ACCEL * 0.5 * dt
				w.vy += ty * Tune.BOOST_ACCEL * 0.5 * dt
				ch.vx += tx * Tune.BOOST_ACCEL * 0.5 * dt
				ch.vy += ty * Tune.BOOST_ACCEL * 0.5 * dt
				boost_t = maxf(0.0, boost_t - dt)
			var vt: float = w.vx * tx + w.vy * ty
			var drop: float = minf(absf(vt), (900.0 * brake + Tune.roll) * dt) * signf(vt)
			w.vx -= tx * drop
			w.vy -= ty * drop

	# --- rider pitch control: mouse high = pulling up on the bars, mouse
	# low = leaning onto the front. This torque applies ALL the time,
	# scaled by grip: both wheels planted = just enough to lighten the
	# front; rear wheel only = most of the authority; fully airborne = all.
	var contacts := (1 if rear.contact else 0) + (1 if front.contact else 0)
	var authority: float
	if contacts == 0:
		authority = 1.0
	elif contacts == 1:
		authority = Tune.pitch_one_wheel
	else:
		authority = Tune.pitch_grounded
	# --- WHEELIE balance (2026-07-14): rear planted, front high enough, and
	# the control model crossfades — mouse POSITION torque hands over to an
	# inverted pendulum (gravity pushes the lean AWAY from Tune.wheelie_balance,
	# whichever side it's on) fed by mouse WIGGLE (wheelie_pump, smoothed in
	# main.gd). Wiggle too gently: gravity wins, the front settles back down,
	# no harm. Wiggle too hard: the lean climbs past the balance point, the
	# pendulum flips sign and the bike accelerates over backwards — the 126°
	# crash check turns that into an honest loop-out. Angle signs: canvas y
	# is down, nose-up = NEGATIVE chassis angle, so lean below is positive
	# nose-up lean relative to the local slope.
	# the local slope the wheelie balance measures lean against. slope_at
	# reads the GROUND heightfield — but a rear wheel standing on a PLATFORM
	# must read the platform's own angle: over a void the ground reading
	# clamps FLAT, so merely climbing a steep platform looked like a huge
	# wheelie (lean 0.7+ rad). The pendulum then pushed the nose DOWN into
	# the climb, faded out mouse-pitch authority (wramp), racked up phantom
	# WHEELIE distance + its time bonus, and parked the bike one landing
	# kick away from the balance point's runaway side (2026-07-16 steep-
	# platform crash, second half). Simulated fix vs identical drawn-ground
	# terrain: crash/no-crash outcomes match cell for cell across a
	# 20-scenario speed x angle matrix.
	var slope_a: float
	if rear.contact and (rear.plat or rear.tun):
		# tangent angle of the surface actually under the rear wheel
		# (a platform top or a tunnel floor — slope_at reads the ground,
		# which is far below one and far above the other)
		slope_a = atan2(rear.nx, -rear.ny)
	else:
		slope_a = atan(Track.slope_at(mid_x()))
	var lean: float = slope_a - ch.angle
	var wheelie_now: bool = rear.contact and not front.contact \
			and lean > Tune.wheelie_min_angle and lean < 2.0
	var wramp := 0.0
	if wheelie_now:
		wramp = clampf((lean - Tune.wheelie_min_angle) / Tune.wheelie_ramp, 0.0, 1.0)
	# reversal boost: if the requested torque OPPOSES the current spin, it
	# bites pitch_reverse times harder. The moment the spin crosses zero the
	# boost drops away on its own — winding up a flip is unchanged, only the
	# "cancel my old rotation" phase is quickened. (1 - wramp): the static
	# mouse-position torque fades out as the wheelie establishes itself.
	var pa := Tune.pitch_acc * authority
	if air_pitch * ch.ang_vel > 0.0:
		pa *= Tune.pitch_reverse
	ch.ang_vel -= pa * air_pitch * (1.0 - wramp) * dt
	if wheelie_now:
		# lean_accel > 0 raises the nose; ang_vel integrates the OPPOSITE way
		# (lean = slope - angle), hence the minus signs below
		var tip := Tune.wheelie_tip * sin(lean - Tune.wheelie_balance)
		var pump_up := Tune.wheelie_pump_gain * wheelie_pump
		ch.ang_vel -= (tip + pump_up) * wramp * dt
		# light spin damping keeps the balance human-speed instead of twitchy
		ch.ang_vel *= maxf(0.0, 1.0 - Tune.wheelie_damp * wramp * dt)

	# --- in-air stabilization: hands-off, the bike settles toward its
	# flight path (so jumps don't auto-flip you); give pitch input and it
	# obeys you instead.
	if contacts == 0:
		var no_input := absf(air_pitch) < 0.15
		var sp: float = sqrt(ch.vx * ch.vx + ch.vy * ch.vy)
		if sp > 100.0:
			var da: float = atan2(ch.vy, ch.vx) - ch.angle
			da = atan2(sin(da), cos(da))
			ch.ang_vel += clampf(da * (3.5 if no_input else Tune.air_trim), -4.0, 4.0) * dt
		ch.ang_vel *= maxf(0.0, 1.0 - (1.8 if no_input else Tune.air_damp) * dt)

	# --- integrate
	ch.x += ch.vx * dt
	ch.y += ch.vy * dt
	ch.angle += ch.ang_vel * dt
	for w in [rear, front]:
		w.x += w.vx * dt
		w.y += w.vy * dt

	# --- hard stop: a wheel can't stray past the suspension's max travel
	# (travel follows the build's ride height — see Tune.susp_travel)
	var travel: float = Tune.susp_travel()
	var cos_b := cos(ch.angle)
	var sin_b := sin(ch.angle)
	for pair in [[rear, -Tune.bike_rear_arm], [front, Tune.bike_front_arm]]:
		var w: Dictionary = pair[0]
		var arm: float = pair[1]
		var mx: float = ch.x + arm * cos_b
		var my: float = ch.y + arm * sin_b
		var dx: float = w.x - mx
		var dy: float = w.y - my
		var d := sqrt(dx * dx + dy * dy)
		if d > travel:
			var s := travel / d
			w.x = mx + dx * s
			w.y = my + dy * s
			var nx := dx / d
			var ny := dy / d
			var rel: float = (w.vx - ch.vx) * nx + (w.vy - ch.vy) * ny
			if rel > 0.0:
				w.vx -= nx * rel
				w.vy -= ny * rel

	# --- collisions
	for w in [rear, front]:
		collide(w)
	collide_chassis(dt)

	spin += (vx() / rear.r) * dt   # drawn spokes follow the rear wheel's size

	# audible revs: follow speed on the ground; scream free in the air
	var rev_target: float
	if rear.contact:
		rev_target = rpm
	else:
		rev_target = 1.05 if throttle > 0.0 else 0.15
	revs += (rev_target - revs) * minf(1.0, dt * (24.0 if rear.contact else 6.0))

	# --- flip tracking (the nephew rule): accumulate NET rotation while
	# fully airborne; on touchdown, bank the completed 360s. chassis.angle
	# integrates unwrapped, so the running delta is exact. main.gd pays the
	# style boost after its crash check — flips crash-landed pay nothing.
	var airborne: bool = not rear.contact and not front.contact
	if airborne:
		if was_airborne:
			flip_accum += ch.angle - flip_prev_angle
		else:
			# leaving the ground: remember its angle — the flip yardstick
			takeoff_slope = atan(Track.slope_at(mid_x()))
		flip_prev_angle = ch.angle
	elif was_airborne:
		# touchdown: bank the completed 360s, measured RELATIVE TO THE
		# TERRAIN — a flip off an uphill kicker onto a downhill landing is
		# visually complete while the chassis's world rotation runs up to
		# ~90° short (the landing slope absorbed the difference), which is
		# exactly the "long hang time, finished it, not counted" report
		# (2026-07-13). Subtracting the takeoff->landing slope change makes
		# a full visual rotation measure a full TAU on any terrain pair.
		# +0.2 grace on top for slightly-short landings; the fraction is
		# KEPT, not wiped — a one-wheel graze mid-rotation loses nothing
		# (over-credit from the grace leaves a negative remainder that the
		# follow-through rotation settles back to zero, so no double-pay).
		var slope_shift := atan(Track.slope_at(mid_x())) - takeoff_slope
		var rel := flip_accum - slope_shift
		var n := int(absf(rel) / TAU + 0.2)
		if n > 0:
			pending_flips += n
			flip_accum -= signf(rel) * n * TAU
		elif absf(rel) > TAU * 0.5 and GameState.main != null and GameState.main.DEBUG_DIAG:
			# a rotation that got past halfway but didn't count — the readout
			# that turns "I swear I finished that flip" into numbers
			print("[diag] flip near-miss: %d%% of a flip (world %.0f°, slope shift %.0f°)" % [
					int(absf(rel) / TAU * 100.0), rad_to_deg(flip_accum), rad_to_deg(slope_shift)])
	else:
		# firmly grounded: the leftover fraction fades out (~1/3 s) — brief
		# touch-and-gos keep their remainder, but an old landing's residue
		# shouldn't seed the next jump forever
		flip_accum *= maxf(0.0, 1.0 - 3.0 * dt)
	was_airborne = airborne

	# --- wheelie tracking: rack up distance while balancing; when the
	# wheelie ends (front back down, bike airborne, or lean out of range) a
	# short grace bridges front-wheel taps and whoop bumps before the run is
	# ruled over. Long enough runs bank boost seconds — main.gd pays after
	# the settle window, so a wheelie that ends in a loop-out pays NOTHING
	# (the tumble voids it, and place_at zeroes it on any hard reset).
	if wheelie_now:
		wheelie_active = true
		wheelie_gap = Tune.WHEELIE_GAP
		wheelie_dist += absf(vx()) * dt
	elif wheelie_active:
		wheelie_gap -= dt
		if wheelie_gap <= 0.0:
			if wheelie_dist >= Tune.WHEELIE_MIN_DIST:
				pending_wheelie += wheelie_dist * Tune.WHEELIE_BOOST_PER_PX
			wheelie_active = false
			wheelie_dist = 0.0

# ground steeper than this anywhere under a wheel counts as a CLIFF (~63°;
# only the editor's pen can draw it — the built-in course tops out well
# below). Below the threshold the original tuned column math runs
# bit-for-bit; at or above it, collision switches to the surface polyline.
const CLIFF_SLOPE := 2.0

# a contact only counts as SUPPORT for the crash check when its normal
# points at least this much upward (canvas y is down, so up = negative).
# -0.35 ≈ faces up to ~70° still count as ground; steeper is a wall.
const CRASH_SUPPORT_NY := -0.35

# one-way platforms: support only when the wheel CENTER sits at-or-above
# the contacted blob's own top line (small epsilon below tolerated for
# float noise). This is the one-way condition measured DIRECTLY. The
# original gate tested the contact normal's angle instead (ny < -0.4,
# faces up to ~66°) as a proxy for the same thing — and the proxy fails on
# hand-drawn tops: pen wobble puts individual 4px segments past 66° even
# on gentle platforms, and every such micro-segment was a pinhole the
# wheel could fall through at speed (2026-07-16 playtest: smoothing the
# platform "fixed" the crash — it was erasing the steep micro-segments).
# Rising from below still passes clean: the center is under the top line,
# the test rejects, exactly as the angle gate did on smooth ground.
const PLAT_ABOVE_EPS := 0.5

# the collision dispatch. INSIDE A TUNNEL'S TUBE the tunnel's floor is
# the whole world: ground and platform collision are skipped entirely —
# the full-replace rule that lets a course run both OVER and UNDER the
# same hill (outside every tube, nothing changes). Otherwise: ground
# first (exact tuned hybrid, untouched), then the platform pass — both
# only ever push UP out of a surface, so the order can't squeeze the
# wheel between them.
func collide(w: Dictionary) -> void:
	var tn = Track.tunnel_at(w.x, w.y)
	if tn != null:
		collide_tunnel(w, tn)
		collide_tramp(w)   # a trampoline can stand on a tunnel floor too
		return
	w.tun = false
	collide_ground(w)
	collide_platform(w)
	collide_tramp(w)

# a wheel inside a tunnel rides the tunnel's floor curve — with the SAME
# HYBRID ordinary ground uses (the 2026-07-12 cliff-snag lesson applies
# verbatim in here): on gentle floor, the tuned column math, so a bore
# feels exactly like drawn ground; with steep floor in reach, closest-
# point polyline contact, whose push is bounded by the wheel radius and
# can never yank the wheel away from the chassis. The first build ran
# unconditional column math + below-floor recovery, and a steeply rising
# bore mouth teleported wheels up to recov+radius px along the face
# normal in one 8ms step — the 2026-07-17 playtest "Stretch Armstrong"
# crash. A center that ends a step BELOW the floor now only counts as a
# landing if its path actually CROSSED the floor from above this step
# (the platform_sweep pattern); sliding sideways into the wedge under a
# steep mouth is not a landing and gets no push at all — the wheel exits
# the shallow claim zone on its own and ordinary collision resumes.
func collide_tunnel(w: Dictionary, tn: Dictionary) -> void:
	var wr: float = w.r   # this wheel's own radius (garage: the two can differ)
	w.plat = false
	w.pl = null
	var fy := Track.tunnel_floor_y(tn, w.x)
	if w.y <= fy:
		var q := Track.tunnel_contact(tn, w.x, w.y, wr)
		if q.steep >= CLIFF_SLOPE:
			# steep bore (a mouth climbing a hill face, a hand-drawn kink):
			# polyline contact — the steep face bonks like a wall+corner
			var dist: float = q.dist
			var qnx: float = q.nx
			var qny: float = q.ny
			w.contact = dist < wr + 0.5
			w.cliff = w.contact
			w.tun = w.contact
			if w.contact:
				w.nx = qnx
				w.ny = qny
			if dist < wr:
				var pen: float = wr - dist   # bounded by WHEEL_R — no teleports
				w.x += qnx * pen
				w.y += qny * pen
				tunnel_wheel_impact(w, qnx, qny)
			return
		# gentle floor: verbatim column math — the tuned ground feel
		var m := Track.tunnel_slope_at(tn, w.x)
		var inv := 1.0 / sqrt(1.0 + m * m)
		var nx := m * inv        # floor normal, pointing up into the tube
		var ny := -inv
		var d: float = (fy - w.y) * inv   # distance from wheel center to the floor
		w.contact = d < wr + 0.5
		w.cliff = w.contact      # drive tangent from the contact normal —
								 # slope_at reads the mountain overhead, not the floor
		w.tun = w.contact
		if w.contact:
			w.nx = nx
			w.ny = ny
		if d < wr:
			var pen: float = wr - d
			w.x += nx * pen
			w.y += ny * pen
			tunnel_wheel_impact(w, nx, ny)
		return
	# center below the floor: a landing only if the step's path crossed the
	# floor from above — snap back to the crossing point, exactly like the
	# platform tunneling guard
	var s := Track.tunnel_floor_sweep(tn, w.ox, w.oy, w.x, w.y)
	if s.hit:
		var snx: float = s.nx
		var sny: float = s.ny
		var hx: float = s.px
		var hy: float = s.py
		w.contact = true
		w.cliff = true
		w.tun = true
		w.nx = snx
		w.ny = sny
		w.x = hx + snx * wr
		w.y = hy + sny * wr
		tunnel_wheel_impact(w, snx, sny)
		return
	# under the floor without ever crossing it (a sideways slide into a
	# steep mouth's wedge): nothing to land on — no contact, no push. The
	# tunnel keeps owning the wheel all the way down (the rock under a
	# bore never collides), so it falls freely until the local kill depth
	# respawns the bike.
	if GameState.main != null and GameState.main.DEBUG_DIAG:
		print("[diag] wheel under tunnel floor, no crossing: x=%.0f %.1fpx below — falling free" % [
				w.x, w.y - fy])
	w.contact = false
	w.cliff = false
	w.tun = false

# shared impact response for a wheel meeting a tunnel floor along contact
# normal (nx, ny): kill the into-floor velocity, with the same small
# bounce on hard hits ordinary ground has. Plus the STEEP-FACE GRIP
# (2026-07-17 — the crash rule: hitting a wall must never end the run,
# only being upside down may): a slam into a STEEP face harder than
# Tune.tunnel_grip_vn makes the CHASSIS shed its into-face velocity along
# with the wheel. With no relative compression left, the suspension has
# no catapult torque to pay out — the bike bonks, scrubs speed, and stays
# rideable instead of being spun past the 126° crash check by its own
# springs. Gated on |nx| > 0.5 (faces steeper than ~30°), so ordinary
# jump landings keep their tuned squish-and-bounce untouched.
func tunnel_wheel_impact(w: Dictionary, nx: float, ny: float) -> void:
	var vn: float = w.vx * nx + w.vy * ny
	if vn >= 0.0:
		return   # already separating
	if Tune.tunnel_grip and absf(nx) > 0.5 and vn < -Tune.tunnel_grip_vn:
		w.vx -= nx * vn
		w.vy -= ny * vn
		var cvn: float = chassis.vx * nx + chassis.vy * ny
		if cvn < 0.0:
			chassis.vx -= nx * cvn
			chassis.vy -= ny * cvn
		return
	var e := 0.12 if vn < -80.0 else 0.0   # only hard hits bounce
	var j := -(1.0 + e) * vn
	w.vx += nx * j
	w.vy += ny * j

# push a wheel out of the ground and kill its inward speed.
# Ordinary ground: the port's column projection, byte-identical feel.
# Near a drawn cliff: collide against the actual surface polyline —
# closest point within the wheel's reach — so the cliff acts as the
# wall+corner it looks like and its lip becomes a pivot. The column math
# blew up there: its normal went sideways and its penetration measure
# yanked the wheel visibly away from the chassis (2026-07-12 snag glitch).
# TERRAIN COLLISION V2 (2026-07-17, user's design): the dirt BODY does
# not collide — only surfaces do, like platforms and tunnel floors. A
# center that ends a step below the surface of real ground is handled by
# ground_sweep: crossed a surface this step -> that's the landing / wall
# hit, snap back to it; never crossed -> genuinely inside the dirt (came
# in through a tunnel's soft rock, or glitched) -> NO push, it falls free
# until the local kill depth respawns the bike. The old solid-interior
# recovery teleported such a wheel up through the soil to the mountain
# SURFACE — the round-6 diag capture (tube-top exit -> 285px yank).
func collide_ground(w: Dictionary) -> void:
	var wr: float = w.r   # this wheel's own radius (garage: the two can differ)
	var gy := Track.ground_y_at(w.x)
	# center below the surface of REAL ground under it (a gap doesn't
	# count — ground_y_at clamps to the neighbor stroke there, and
	# snapping to phantom ground would bridge the void)
	if Track.has_ground_at(w.x) and w.y > gy:
		var s := Track.ground_sweep(w.ox, w.oy, w.x, w.y)
		if s.hit:
			var snx: float = s.nx
			var sny: float = s.ny
			var hx: float = s.px
			var hy: float = s.py
			w.contact = true
			w.cliff = true   # drive tangent from the crossed segment's normal
			w.nx = snx
			w.ny = sny
			w.x = hx + snx * wr
			w.y = hy + sny * wr
			var svn: float = w.vx * snx + w.vy * sny
			if svn < 0.0:                              # moving into the surface
				var se := 0.12 if svn < -80.0 else 0.0
				var sj := -(1.0 + se) * svn
				w.vx += snx * sj
				w.vy += sny * sj
			return
		w.contact = false
		w.cliff = false
		return
	var q := Track.surface_contact(w.x, w.y, wr)
	if not q.full_cover or q.steep >= CLIFF_SLOPE:
		# cliff, cut edge, or void in reach: polyline contact
		# (dist is INF over open void — no contact, the wheel falls)
		# (qnx/qny, not nx/ny — the legacy block below declares those
		# and the analyzer warns about shadowing declarations)
		var dist: float = q.dist
		var qnx: float = q.nx
		var qny: float = q.ny
		w.contact = dist < wr + 0.5
		w.cliff = w.contact
		if w.contact:
			w.nx = qnx
			w.ny = qny
		if dist < wr:
			var pen: float = wr - dist   # bounded by WHEEL_R — no teleports
			w.x += qnx * pen
			w.y += qny * pen
			var vn: float = w.vx * qnx + w.vy * qny
			if vn < 0.0:                           # moving into the ground
				var e := 0.12 if vn < -80.0 else 0.0
				var j := -(1.0 + e) * vn
				w.vx += qnx * j
				w.vy += qny * j
		return
	# legacy column projection — verbatim port math (the center is at or
	# above the surface here, so d >= 0 and every push stays bounded)
	var m := Track.slope_at(w.x)
	var inv := 1.0 / sqrt(1.0 + m * m)
	var nx := m * inv        # surface normal, pointing up
	var ny := -inv
	var d: float = (gy - w.y) * inv   # distance from wheel center to surface
	w.contact = d < wr + 0.5
	w.cliff = false
	if w.contact:
		w.nx = nx
		w.ny = ny
	if d < wr:
		var pen: float = wr - d
		w.x += nx * pen
		w.y += ny * pen
		var vn: float = w.vx * nx + w.vy * ny
		if vn < 0.0:                              # moving into the ground
			var e := 0.12 if vn < -80.0 else 0.0  # only hard hits bounce (fixes shiver)
			var j := -(1.0 + e) * vn
			w.vx += nx * j
			w.vy += ny * j

# ONE-WAY platform contact for a wheel (classic platforming rules): land
# on a platform TOP approached from above, pass clean through from below
# or the side. Same push-out + restitution math as the cliff polyline
# path; the drive tangent follows the contact normal (slope_at reads the
# GROUND, which may be far below the platform).
func collide_platform(w: Dictionary) -> void:
	var wr: float = w.r   # this wheel's own radius (garage: the two can differ)
	w.plat = false
	w.pl = null
	if Track.platforms.is_empty():
		return
	# drop-through in progress: the blobs being fallen through are handed to
	# Track as a skip list — they contribute no contacts and no sweep hits,
	# while every OTHER platform keeps colliding normally
	var q := Track.platform_contact(w.x, w.y, wr, drop_ignore)
	var dist: float = q.dist
	var qnx: float = q.nx
	var qny: float = q.ny
	var qpl = q.pl
	if dist < wr + 0.5 and qpl != null \
			and w.y <= Track.platform_top_y(qpl, w.x) + PLAT_ABOVE_EPS:
		w.contact = true
		w.cliff = true   # drive tangent comes from the contact normal
		w.plat = true
		w.pl = qpl
		w.nx = qnx
		w.ny = qny
		if dist < wr:
			var pen: float = wr - dist   # bounded by WHEEL_R — no teleports
			w.x += qnx * pen
			w.y += qny * pen
			var vn: float = w.vx * qnx + w.vy * qny
			if vn < 0.0:                           # moving into the platform top
				var e := 0.12 if vn < -80.0 else 0.0
				var j := -(1.0 + e) * vn
				w.vx += qnx * j
				w.vy += qny * j
		return
	# TUNNELING GUARD (2026-07-16): at 5th-gear speeds the wheel moves more
	# than its own radius per 120 Hz step, so a fast landing can put the
	# center BELOW the platform top in a single step — the check above then
	# reads it as a rise-through and the wheel punches out the underside
	# (back wheel through a steep platform → flip → crash, user playtest).
	# Sweep the center's actual path this step against the top polylines
	# instead: a crossing that ENTERS FROM ABOVE is always a landing (a
	# real rise-through crosses from below, a side pass never crosses), so
	# one-way behavior is preserved exactly. The crossing direction IS the
	# one-way proof — no angle test here either (an earlier version gated
	# the crossed segment's normal and re-opened the bumpy-top pinholes).
	var swx: float = w.ox
	var swy: float = w.oy
	var s := Track.platform_sweep(swx, swy, w.x, w.y, drop_ignore)
	if not s.hit:
		return
	var snx: float = s.nx
	var sny: float = s.ny
	var hx: float = s.px
	var hy: float = s.py
	w.contact = true
	w.cliff = true
	w.plat = true
	w.pl = s.pl
	w.nx = snx
	w.ny = sny
	# put the wheel back at the crossing point, resting on the surface
	w.x = hx + snx * wr
	w.y = hy + sny * wr
	var svn: float = w.vx * snx + w.vy * sny
	if svn < 0.0:                              # moving into the platform top
		var se := 0.12 if svn < -80.0 else 0.0
		var sj := -(1.0 + se) * svn
		w.vx += snx * sj
		w.vy += sny * sj

# ---- TRAMPOLINES (2026-07-20): wheel vs mat. The mat is a one-way
# segment standing Tune.tramp_h above its surface anchor (Track.tramp_geom
# derives it fresh each query, so terrain edits move the mat with the
# ground). The bounce is the whole point: restitution SCALES with impact
# speed along the mat normal — a soft touch is damped (e < 1, a parked
# bike just settles), come in hot and e climbs past 1.0 and the mat adds
# energy. On a real hit the CHASSIS receives a share of the impulse too
# (tramp_chassis_kick): a wheel-only kick dies in the suspension travel
# clamp before the frame ever feels it, and "the trampoline launches the
# bike" is the contract. Mat contact counts as SUPPORT (w.tramp joins
# plat/tun in crash_check, normals vote) so a hard angled bounce can't
# phantom-crash, and w.cliff routes the drive tangent along the mat.
# One-way from above like platform tops — rising through from below is
# free. Fast falls can't tunnel: a step path that CROSSED the mat plane
# from above inside the mat's span is a landing even when the end pose is
# already through it (platform_sweep's crossing-direction proof, in mat
# space). Wheels only, like everything about the bike's footprint.
func collide_tramp(w: Dictionary) -> void:
	var wr: float = w.r   # this wheel's own radius (garage: the two can differ)
	w.tramp = false
	if Track.tramps.is_empty():
		return
	for tr in Track.tramps:
		var bdx: float = w.x - float(tr.x)
		if absf(bdx) > Tune.tramp_half_w + wr + 24.0:
			continue   # cheap bbox reject before any geometry
		var bdy: float = w.y - float(tr.y)
		if bdy > wr + 10.0 or bdy < -(Tune.tramp_h + wr + 90.0):
			continue
		var g := Track.tramp_geom(tr)
		var cx: float = g.cx
		var cy: float = g.cy
		var tx: float = g.tx
		var ty: float = g.ty
		var nx: float = g.nx
		var ny: float = g.ny
		# wheel center in mat space: `along` runs the mat, `above` is +
		# toward the bounce side
		var along: float = (w.x - cx) * tx + (w.y - cy) * ty
		var above: float = (w.x - cx) * nx + (w.y - cy) * ny
		var hit := false
		if absf(along) <= Tune.tramp_half_w and above >= -0.5 and above < wr:
			# pressing into the mat from the bounce side (same at-or-above
			# gate as PLAT_ABOVE_EPS — center below the mat line = pass-through)
			hit = true
			var pen: float = wr - above
			w.x += nx * pen
			w.y += ny * pen
		else:
			# swept crossing: start-of-step position in mat space
			var oab: float = (w.ox - cx) * nx + (w.oy - cy) * ny
			if oab >= wr * 0.5 and above < -0.5:
				var denom: float = oab - above
				if denom > 0.0001:
					var oal: float = (w.ox - cx) * tx + (w.oy - cy) * ty
					var frac: float = oab / denom   # 0..1 along this step's path
					var cal: float = oal + (along - oal) * frac
					if absf(cal) <= Tune.tramp_half_w:
						hit = true
						w.x = cx + cal * tx + nx * wr
						w.y = cy + cal * ty + ny * wr
		if not hit:
			continue
		w.contact = true
		w.cliff = true    # drive tangent from the contact normal — along the mat
		w.tramp = true
		w.plat = false
		w.pl = null
		w.nx = nx
		w.ny = ny
		var vn: float = w.vx * nx + w.vy * ny
		if vn < 0.0:   # moving into the mat
			var s := clampf((-vn - Tune.tramp_vn_lo) / (Tune.tramp_vn_hi - Tune.tramp_vn_lo), 0.0, 1.0)
			var e := lerpf(Tune.tramp_e_min, Tune.tramp_e_max, s)
			var out_vn: float = minf(-vn * e, Tune.tramp_max_out)   # runaway guard
			var j: float = out_vn - vn   # total normal delta-v on the wheel
			w.vx += nx * j
			w.vy += ny * j
			if -vn > Tune.tramp_vn_lo:
				# a real hit throws the WHOLE bike
				chassis.vx += nx * j * Tune.tramp_chassis_kick
				chassis.vy += ny * j * Tune.tramp_chassis_kick
				if not phantom:
					tr.flex = maxf(float(tr.get("flex", 0.0)), 0.35 + 0.65 * s)
					Sfx.boing()
			elif not phantom:
				tr.flex = maxf(float(tr.get("flex", 0.0)), 0.22)
		elif not phantom:
			# resting/rolling across the mat — keep a light visible dip
			tr.flex = maxf(float(tr.get("flex", 0.0)), 0.22)
		return   # one mat per wheel per step is plenty

# same dispatch as the wheels: a chassis inside a tunnel's tube collides
# with the tunnel floor only; otherwise ground first, then the one-way
# platform pass
func collide_chassis(dt: float) -> void:
	var tn = Track.tunnel_at(chassis.x, chassis.y)
	if tn != null:
		collide_chassis_tunnel(dt, tn)
		return
	collide_chassis_ground(dt)
	collide_chassis_platform(dt)

# the frame against a tunnel floor (matters mid-crash inside a bore) —
# the same hybrid + sweep contract as the wheels: gentle floor keeps the
# ground path's column math, steep floor uses the bounded polyline push,
# and a frame that ends a step under the floor only snaps back when its
# path genuinely crossed from above
func collide_chassis_tunnel(dt: float, tn: Dictionary) -> void:
	var ch := chassis
	var fy := Track.tunnel_floor_y(tn, ch.x)
	if ch.y <= fy:
		var q := Track.tunnel_contact(tn, ch.x, ch.y, 10.0)
		if q.steep >= CLIFF_SLOPE:
			if q.dist < 10.0:
				var qnx: float = q.nx
				var qny: float = q.ny
				var pen: float = 10.0 - q.dist
				ch.x += qnx * pen
				ch.y += qny * pen
				var vn: float = ch.vx * qnx + ch.vy * qny
				if vn < 0.0:
					ch.vx -= qnx * vn
					ch.vy -= qny * vn
				ch.vx *= maxf(0.0, 1.0 - 2.0 * dt)
				ch.ang_vel *= maxf(0.0, 1.0 - 3.0 * dt)
			return
		# gentle floor: verbatim column math
		var m := Track.tunnel_slope_at(tn, ch.x)
		var inv := 1.0 / sqrt(1.0 + m * m)
		var nx := m * inv
		var ny := -inv
		var d: float = (fy - ch.y) * inv
		if d < 10.0:
			var pen: float = 10.0 - d
			ch.x += nx * pen
			ch.y += ny * pen
			var vn: float = ch.vx * nx + ch.vy * ny
			if vn < 0.0:
				ch.vx -= nx * vn
				ch.vy -= ny * vn
			ch.vx *= maxf(0.0, 1.0 - 2.0 * dt)        # dragging along the floor
			ch.ang_vel *= maxf(0.0, 1.0 - 3.0 * dt)
		return
	var s := Track.tunnel_floor_sweep(tn, ch.ox, ch.oy, ch.x, ch.y)
	if not s.hit:
		return
	var snx: float = s.nx
	var sny: float = s.ny
	ch.x = s.px + snx * 10.0
	ch.y = s.py + sny * 10.0
	var svn: float = ch.vx * snx + ch.vy * sny
	if svn < 0.0:
		ch.vx -= snx * svn
		ch.vy -= sny * svn
	ch.vx *= maxf(0.0, 1.0 - 2.0 * dt)        # dragging along the floor
	ch.ang_vel *= maxf(0.0, 1.0 - 3.0 * dt)

# keep the frame itself out of the dirt (matters mid-crash / upside down).
# Same hybrid as the wheels: verbatim column math on ordinary ground,
# polyline contact when a cliff is in reach, and the terrain-v2 sweep
# instead of any solid-interior recovery when the center ends below the
# surface (crossed this step -> snap back; never crossed -> falls free).
func collide_chassis_ground(dt: float) -> void:
	var ch := chassis
	var gy := Track.ground_y_at(ch.x)
	if Track.has_ground_at(ch.x) and ch.y > gy:
		var s := Track.ground_sweep(ch.ox, ch.oy, ch.x, ch.y)
		if not s.hit:
			return   # inside the dirt body: nothing to collide with
		var snx: float = s.nx
		var sny: float = s.ny
		ch.x = s.px + snx * 10.0
		ch.y = s.py + sny * 10.0
		var svn: float = ch.vx * snx + ch.vy * sny
		if svn < 0.0:
			ch.vx -= snx * svn
			ch.vy -= sny * svn
		ch.vx *= maxf(0.0, 1.0 - 2.0 * dt)        # dragging along the ground
		ch.ang_vel *= maxf(0.0, 1.0 - 3.0 * dt)
		return
	var q := Track.surface_contact(ch.x, ch.y, 10.0)
	if not q.full_cover or q.steep >= CLIFF_SLOPE:
		if q.dist < 10.0:
			var qnx: float = q.nx
			var qny: float = q.ny
			var pen: float = 10.0 - q.dist
			ch.x += qnx * pen
			ch.y += qny * pen
			var vn: float = ch.vx * qnx + ch.vy * qny
			if vn < 0.0:
				ch.vx -= qnx * vn
				ch.vy -= qny * vn
			ch.vx *= maxf(0.0, 1.0 - 2.0 * dt)
			ch.ang_vel *= maxf(0.0, 1.0 - 3.0 * dt)
		return
	# legacy column projection — verbatim port math (center at or above
	# the surface here)
	var m := Track.slope_at(ch.x)
	var inv := 1.0 / sqrt(1.0 + m * m)
	var nx := m * inv
	var ny := -inv
	var d: float = (gy - ch.y) * inv
	if d < 10.0:
		var pen: float = 10.0 - d
		ch.x += nx * pen
		ch.y += ny * pen
		var vn: float = ch.vx * nx + ch.vy * ny
		if vn < 0.0:
			ch.vx -= nx * vn
			ch.vy -= ny * vn
		ch.vx *= maxf(0.0, 1.0 - 2.0 * dt)        # dragging along the ground
		ch.ang_vel *= maxf(0.0, 1.0 - 3.0 * dt)

# the frame lies on platform tops too (matters mid-crash on a platform) —
# one-way gated exactly like the wheels
func collide_chassis_platform(dt: float) -> void:
	if Track.platforms.is_empty():
		return
	var ch := chassis
	# the chassis honors the same drop-through skip list as the wheels —
	# otherwise the frame would keep resting on the platform the wheels just
	# fell through and hang the bike on its belly
	var q := Track.platform_contact(ch.x, ch.y, 10.0, drop_ignore)
	var dist: float = q.dist
	var qpl = q.pl
	if dist < 10.0 and qpl != null \
			and ch.y <= Track.platform_top_y(qpl, ch.x) + PLAT_ABOVE_EPS:
		var qnx: float = q.nx
		var qny: float = q.ny
		var pen: float = 10.0 - dist
		ch.x += qnx * pen
		ch.y += qny * pen
		var vn: float = ch.vx * qnx + ch.vy * qny
		if vn < 0.0:
			ch.vx -= qnx * vn
			ch.vy -= qny * vn
		ch.vx *= maxf(0.0, 1.0 - 2.0 * dt)        # dragging along the platform
		ch.ang_vel *= maxf(0.0, 1.0 - 3.0 * dt)
		return
	# same tunneling guard as the wheels (see collide_platform) — the frame
	# moves just as fast, and a frame that slips under the top while the
	# wheels stay on it would fold the bike through the platform
	var swx: float = ch.ox
	var swy: float = ch.oy
	var s := Track.platform_sweep(swx, swy, ch.x, ch.y, drop_ignore)
	if not s.hit:
		return
	var snx: float = s.nx
	var sny: float = s.ny
	var hx: float = s.px
	var hy: float = s.py
	ch.x = hx + snx * 10.0
	ch.y = hy + sny * 10.0
	var svn: float = ch.vx * snx + ch.vy * sny
	if svn < 0.0:
		ch.vx -= snx * svn
		ch.vy -= sny * svn
	ch.vx *= maxf(0.0, 1.0 - 2.0 * dt)        # dragging along the platform
	ch.ang_vel *= maxf(0.0, 1.0 - 3.0 * dt)
