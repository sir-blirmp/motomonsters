# =========================================================================
# TEST SIM (jump-testing rework 2026-07-19) — headless trajectory sims for
# the track editor. Seeded from a full-state sample of the captured test
# run (GhostRec.states), each policy drives a scratch Bike through the
# real 120 Hz integrator on the CURRENT (edited) terrain — same physics,
# same collisions, no rendering, no GameState side effects (bike.step
# only touches GameState for debug prints). TrackEditor.tick feeds
# advance() a step budget each editor frame, so long sims spread across
# frames instead of hitching one — the arcs visibly shoot out of the
# scrubbed ghost. world_draw.draw_test_overlay renders whatever exists.
# =========================================================================
extends Node

const SIM_DT := 1.0 / 120.0   # the game's fixed physics step — sims must
							  # match it exactly or they'd predict a
							  # slightly different bike than the one ridden
const PT_STRIDE := 4          # arc point every 4th step (30 Hz — plenty)

# one sim per policy: a rider style, expressed as a held throttle level.
# Neutral air pitch means the flight-path assist flies each arc like a
# calm rider — no wiggle, no hop, no panic. (Not a const: constructed
# Colors can't live in one.)
var policies := [
	{"label": "FULL GAS", "throttle": 1.0, "color": Color("#4fa3ff")},
	{"label": "3/4", "throttle": 0.75, "color": Color("#b06fff")},
	{"label": "1/2", "throttle": 0.5, "color": Color("#ffa94f")},
	{"label": "COAST", "throttle": 0.0, "color": Color("#e8e8f0")}
]

# live/finished sim slots, one per policy:
# {policy, bike, t, step, pts, phase: run|rollout|done, was_air, land,
#  crashed, rollout_t, cool, pvx, pvy}
var sims: Array = []

func clear() -> void:
	sims = []

# spin up one sim per policy from a full-state sample (see GhostRec.tick).
# Every dict is duplicated — the sample must survive being re-seeded from.
func start(st: Dictionary) -> void:
	sims = []
	for p in policies:
		var b := Bike.new()
		b.chassis = st.chassis.duplicate()
		b.rear = st.rear.duplicate()
		b.front = st.front.duplicate()
		b.gear = st.gear
		b.rpm = st.rpm
		b.revs = st.revs
		b.boost_t = st.boost_t
		b.phantom = true   # sim bikes bounce off trampolines like the real
						   # one, but leave no marks: no mat flex, no sfx
		b.snapshot()
		sims.push_back({"policy": p, "bike": b, "t": 0.0, "step": 0,
				"pts": PackedVector2Array([Vector2(b.mid_x(), b.mid_y())]),
				"phase": "run", "was_air": false, "land": null,
				"crashed": false, "rollout_t": 0.0, "cool": 0.0,
				"pvx": b.vx(), "pvy": b.vy()})

# run up to `budget` physics steps this frame, round-robin so every arc
# grows at the same rate
func advance(budget: int) -> void:
	var n := budget
	while n > 0:
		var alive := false
		for s in sims:
			if s.phase == "done":
				continue
			alive = true
			sim_step(s)
			n -= 1
			if n <= 0:
				break
		if not alive:
			return

func sim_step(s: Dictionary) -> void:
	var b: Bike = s.bike
	b.throttle = s.policy.throttle
	b.brake = 0.0
	b.air_pitch = 0.0
	b.wheelie_pump = 0.0
	auto_shift(s)
	s.pvx = b.vx()   # velocity going INTO this step — touchdown wants the
	s.pvy = b.vy()   # pre-impact flight direction, not the post-impulse one
	b.step(SIM_DT)
	s.t += SIM_DT
	s.step += 1
	if int(s.step) % PT_STRIDE == 0:
		s.pts.push_back(Vector2(b.mid_x(), b.mid_y()))
	var airborne: bool = not b.rear.contact and not b.front.contact
	if s.phase == "run":
		if airborne:
			s.was_air = true
		elif s.was_air and s.land == null:
			s.land = landing_info(s, b)   # first touchdown after air time
			s.phase = "rollout"
	elif s.phase == "rollout":
		s.rollout_t += SIM_DT
	# enders, checked in any phase
	if not is_finite(b.mid_y()):
		s.crashed = true
		finish(s)
	elif b.mid_y() > Track.kill_y_at(b.mid_x()):
		s.crashed = true   # flew (or fell) past a void's kill depth
		finish(s)
	elif Track.mine_hit_bike(b) != null:
		s.crashed = true   # rolled into a mine — this arc ends in a boom
		finish(s)
	elif b.crash_check():
		s.crashed = true   # upside-down landing — this arc ends in a tumble
		finish(s)
	elif s.t >= Tune.test_sim_seconds \
			or (s.phase == "rollout" and s.rollout_t >= Tune.test_sim_rollout):
		finish(s)

func finish(s: Dictionary) -> void:
	var b: Bike = s.bike
	s.pts.push_back(Vector2(b.mid_x(), b.mid_y()))
	s.phase = "done"
	# a crash without a recorded touchdown still gets a (red) marker — the
	# arc has to end SOMEWHERE the eye can find
	if s.crashed and s.land == null:
		s.land = {"x": b.mid_x(), "y": b.mid_y(), "mismatch": PI}

# touchdown readout: where the first wheel met the surface, and how far
# the flight direction diverged from that surface's tangent — the number
# that separates a flow landing from a flat slam. Same support-normal
# reading crash_check uses.
func landing_info(s: Dictionary, b: Bike) -> Dictionary:
	var nsx := 0.0
	var nsy := 0.0
	var lx: float = b.mid_x()
	var ly: float = b.mid_y()
	for w in [b.rear, b.front]:
		if w.contact:
			nsx += w.nx
			nsy += w.ny
			lx = w.x
			ly = w.y
	var mism := 0.0
	var spd: float = sqrt(s.pvx * s.pvx + s.pvy * s.pvy)
	if spd > 40.0 and (nsx != 0.0 or nsy != 0.0):
		var ta := atan2(nsx, -nsy)             # surface tangent angle
		var d: float = atan2(s.pvy, s.pvx) - ta   # flight vs surface
		mism = absf(atan2(sin(d), cos(d)))
	return {"x": lx, "y": ly, "mismatch": mism}

# a per-sim replica of Tune.auto_shift_tick — that one is hardwired to
# GameState.bike and shares one cooldown, so each scratch bike gets its
# own copy of the same shift rules (cooldown lives in the sim slot)
func auto_shift(s: Dictionary) -> void:
	s.cool -= SIM_DT
	if s.cool > 0.0:
		return
	var b: Bike = s.bike
	if not b.rear.contact:
		return
	if b.rpm >= Tune.AUTO_UP_RPM and b.gear < Tune.gears.size() - 1:
		b.shift_up()
		s.cool = Tune.AUTO_UP_COOL
		return
	if b.gear > 0 and b.throttle > 0.1 and b.rpm < Tune.AUTO_DOWN_RPM:
		# same garage top-speed scale the live shifter uses — sim arcs must
		# shift exactly like the ridden bike
		var vmax: float = float(Tune.gears[b.gear - 1].vmax) * Tune.bike_vmax_s
		if b.vx() / vmax <= Tune.AUTO_DOWN_MAX:
			b.shift_down()
			s.cool = Tune.AUTO_DOWN_COOL
