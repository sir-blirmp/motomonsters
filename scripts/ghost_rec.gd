# =========================================================================
# GHOST RECORDING — every run is quietly recorded: the chassis pose
# (x, y, angle) sampled every 4th physics step (30 Hz), crashes and all.
# Set a new best and the recording becomes the track's ghost.
# Direct port of the JS GhostRec / ghostPoseAt / sanitizeGhost.
# =========================================================================
extends Node

const GHOST_STRIDE := 4                       # physics steps per sample (120 Hz / 4 = 30 Hz)
const GHOST_DT := GHOST_STRIDE / 120.0        # seconds per sample
const GHOST_MAX_FRAMES := 18000               # ~10 min

var active := false
var step := 0
var frames := []     # flat [x, y, angle, x, y, angle, ...]

# FULL-STATE SAMPLES (jump-testing rework 2026-07-19): alongside the pose
# frames, every sample also snapshots the bike's complete dynamic state —
# chassis/wheel dicts, gear, revs, boost — plus the ground height under
# it. Never persisted, never in the ghost JSON: they exist so the track
# editor can scrub the last run and BRANCH physics sims off any frame
# (TestSim), and so the trail can self-check against the CURRENT ground
# to fade stretches that edits have invalidated. Same 30 Hz cadence:
# states[i] and ground_ys[i] belong to frames[i*3].
var states: Array = []
var ground_ys := PackedFloat32Array()

# the LAST run of any real length, kept for the editor's test scrubber —
# stop() and finish_run() stash here; loading a different track clears it
var test_frames: Array = []
var test_states: Array = []
var test_ground_ys := PackedFloat32Array()
var test_valid := false

func start() -> void:
	active = true
	step = 0
	frames = []
	states = []
	ground_ys = PackedFloat32Array()

func stop() -> void:
	stash_run()   # whatever just ended is the freshest test material
	active = false
	frames = []
	states = []
	ground_ys = PackedFloat32Array()

# called once per physics step while riding
func tick(b) -> void:
	if not active:
		return
	if step % GHOST_STRIDE == 0 and frames.size() < GHOST_MAX_FRAMES * 3:
		# 0.1px / 0.001rad is invisible on screen and keeps the JSON small
		frames.push_back(roundf(b.mid_x() * 10.0) / 10.0)
		frames.push_back(roundf(b.mid_y() * 10.0) / 10.0)
		frames.push_back(roundf(b.angle() * 1000.0) / 1000.0)
		states.push_back({"chassis": b.chassis.duplicate(),
				"rear": b.rear.duplicate(), "front": b.front.duplicate(),
				"gear": b.gear, "rpm": b.rpm, "revs": b.revs,
				"boost_t": b.boost_t})
		ground_ys.push_back(Track.ground_y_at(b.mid_x()))
	step += 1

# copy the in-progress buffers into the test-run stash (duplicates the
# arrays, not the sample dicts — samples are never mutated after capture,
# TestSim duplicates what it seeds from). Runs shorter than ~0.5s aren't
# worth scrubbing and would just wipe a better stash.
func stash_run() -> void:
	if not active or states.size() < 15:
		return
	test_frames = frames.duplicate()
	test_states = states.duplicate()
	test_ground_ys = ground_ys.duplicate()
	test_valid = true

# a different track is loading: its runs mean nothing here. Called from
# every TrackLib load path (library load, WIP restore, reset-to-default).
# Kills the LIVE buffers too, not just the stash — the load paths call
# restart() (-> stop -> stash_run) right after this, and an interrupted
# run from the OLD track must not sneak back into the stash through it.
func invalidate_test() -> void:
	active = false
	frames = []
	states = []
	ground_ys = PackedFloat32Array()
	test_valid = false
	test_frames = []
	test_states = []
	test_ground_ys = PackedFloat32Array()
	TrackEditor.clear_test_run()

# run ended at the finish line: package the recording and reset
func finish_run():
	if not active or frames.size() < 6:
		stop()
		return null
	stash_run()   # a finished run is prime test-scrubber material
	# the GARAGE BUILD rides along with the recording (2026-07-20): the
	# ghost forever wears the bike that set it, not whatever the player is
	# riding today. Captured at the FINISH line — if someone pause-wrenches
	# the bike mid-run, the ghost remembers the build that crossed the line.
	var g := {"v": 1, "dt": GHOST_DT, "time": GameState.time, "frames": frames,
			"bike": Tune.bike_as_dict()}
	active = false
	frames = []
	states = []
	ground_ys = PackedFloat32Array()
	return g

# the ghost's interpolated pose at time t (clamped to the recording —
# a ghost that finished early just holds its final pose)
func ghost_pose_at(g: Dictionary, t: float):
	var n := int(g.frames.size() / 3.0)
	if n < 1:
		return null
	var f := clampf(t / g.dt, 0.0, n - 1.0)
	var i := int(f)
	var frac := f - i
	var j := mini(i + 1, n - 1)
	# angle is the raw accumulated chassis angle (flips just add 2π), so
	# adjacent samples are continuous and plain lerp is safe — no wrapping
	return {"x": lerpf(g.frames[i * 3], g.frames[j * 3], frac),
			"y": lerpf(g.frames[i * 3 + 1], g.frames[j * 3 + 1], frac),
			"angle": lerpf(g.frames[i * 3 + 2], g.frames[j * 3 + 2], frac)}

# strict shape-check for ghosts arriving from imported files
func sanitize_ghost(g):
	if not (g is Dictionary):
		return null
	var dt = g.get("dt")
	if not (dt is float or dt is int):
		return null
	dt = float(dt)
	if not (dt > 0.0) or not (dt <= 1.0):
		return null
	var fr = g.get("frames")
	if not (fr is Array):
		return null
	if fr.size() < 6 or fr.size() % 3 != 0 or fr.size() > GHOST_MAX_FRAMES * 3:
		return null
	for v in fr:
		if not (v is float or v is int) or not is_finite(float(v)):
			return null
	var time = g.get("time")
	var t: float
	if (time is float or time is int) and is_finite(float(time)):
		t = float(time)
	else:
		t = fr.size() / 3.0 * dt
	var out := {"v": 1, "dt": dt, "time": t, "frames": fr}
	# the recorded garage build, if the file carries one — clamped through
	# the BIKE_LIMITS fence like everything else that comes in from a file.
	# Ghosts from before builds existed (or with a mangled build) simply
	# omit the key and wear the player's current bike.
	var bk = Tune.sanitize_bike(g.get("bike"))
	if bk != null:
		out.bike = bk
	return out
