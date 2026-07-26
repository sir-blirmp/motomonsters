# =========================================================================
# TRACK EDIT MODE — sculpt the track right on the race screen.
# TAB (or the pencil button, top-left) toggles it; ESC or R returns to the
# start line. Whatever course is currently loaded — including the built-in
# one — becomes editable in place: the ground follows your hand as you
# drag, and the result is saved as your custom track the moment you leave.
# While editing, the terrain lives in a full-canvas working buffer +
# coverage mask (EDIT_STEP_N samples) so the course can extend up to
# EDIT_MAX_LEN and the ERASER can carve voids (terrain rework, milestone
# 2). The pen draws ground (filling voids it crosses), the eraser removes
# it, and the stroke list is rebuilt from the mask after every edit event
# — only the touched chunks rebake (Track.mark_dirty_range). The camera
# pans by right-click drag, wheel/trackpad, or the edge scrollbars.
# The stabilizer/tool logic is still the direct JS Editor port.
# The PLATFORM pen (surface-line rework, 2026-07-13) draws floating
# one-way SURFACE lines in open air, with the same stabilizer as the
# ground pen — those live as strokes in Track.platforms, not in the
# ground buffers; the rock below each line is procedural art.
# =========================================================================
extends Node

const EDIT_MAX_LEN := 24000.0           # tripled 2026-07-13 — chunked rendering made big tracks ~free
const EDIT_STEP_N := 6001               # int(EDIT_MAX_LEN / Track.STEP) + 1 — consts can't read autoloads
const EDIT_UNDO_MAX := 25
const EDIT_TRACKPAD_PAN_SCALE := 1.0  # world px of pan per px of wheel/trackpad delta

# vertical play space — how far the terrain may dip below / rise above the
# baseline. These bound both the editor pen and how far the camera can pan.
# vertical play space (unlimited-height rework 2026-07-13): there IS no
# fixed floor or ceiling anymore — the camera may roam one full viewport
# past the track's ACTUAL extremes, at every zoom. That's always enough
# headroom to draw the next screenful taller or deeper (draw to the edge,
# pan, keep going), but never light-years of empty scrolling.
func edit_cam_y_min() -> float:
	return (Track.BASE_Y - Track.elev_max) - GameState.visible_h()

func edit_cam_y_max() -> float:
	return Track.BASE_Y - Track.elev_min

const SMOOTH_BRUSH_RADIUS := 60.0  # world px affected by one application of the smooth-paint tool
const PEN_SMOOTH_MAX_TAU := 400.0  # pen stabilizer length constant (world px) at slider=1
# ---- AUTOSMOOTH (2026-07-17): the DRAW tool's post-stroke smoothing ----
# A different job from PEN SMOOTH: the stabilizer lags the pen WHILE you
# draw, autosmooth rounds off the finished freehand line ONCE, on release.
# The whole stroke gets a feathered box blur (two passes = triangle
# kernel); the intensity slider drives the blur RADIUS, so low intensity
# just kills pen wobble while max intensity irons out whole whoops.
const AUTOSMOOTH_MIN_R := 8.0     # blur radius (world px) as intensity -> 0
const AUTOSMOOTH_MAX_R := 140.0   # blur radius at intensity 1
const AUTOSMOOTH_CURVE := 1.6     # slider -> radius response exponent (clearly
								   # visible by the slider's midpoint — smoothing
								   # that reads as "does nothing" is the old trap)
const AUTOSMOOTH_PASSES := 2      # box-blur passes (2 = smooth triangle kernel)
const AUTOSMOOTH_FEATHER := 6     # columns over which the blur fades to zero at
								   # the stroke's ends — endpoints stay anchored,
								   # so a stroke never detaches from the ground
								   # (or pad) it was drawn to connect with
const PEN_DOT_R := 2.4             # pen cursor dot radius
const FINISH_FLAG_IN := 80.0       # finish flag sits this far into the finish pad
const ERASE_R_MIN := 20.0          # brush radius range (world px) shared by the eraser
const ERASE_R_MAX := 120.0         # and void tools, each with its own slider
# (the old START_PAD eraser guard grew into the START PLATFORM — the first
# Track.START_PLATFORM_W px are pinned flat and fully non-editable)
const PLAT_MIN_COLS := 3           # speck cull: a committed platform must span at least
								   # this many columns — a stray click must never leave
								   # invisible collision dust
								   # (rock depth/taper/jag constants live in track.gd now —
								   # the underside is derived data, owned by Track)

# ---- TUNNEL tool knobs (2026-07-17) ----
# the validation distances (mouth snap, node depth, x-advance, min span)
# are garage knobs in tune.gd now — tunnel_snap / tunnel_depth_margin /
# tunnel_min_dx / tunnel_min_span; node depth derives live from
# Tune.tunnel_h + tunnel_depth_margin so a taller tube automatically
# demands deeper bores
const TUN_HL_W := 44.0        # half-width of the pink "valid mouth" highlight
const TUN_MAX_NODES := 64     # abuse guard on one tunnel's node count

# EDIT-MODE WORKING STATE (milestone 2): the whole canvas as one elevation
# buffer plus a coverage mask — 1 = real ground, 0 = void. The pen writes
# both (drawing across a gap fills it — ink); the eraser clears coverage.
# After every edit event the stroke list is rebuilt from these
# (Track.set_ground_from_mask) and only the touched chunks rebake.
var work := PackedFloat32Array()
var cover := PackedByteArray()

var reach := 0.0            # furthest x of real track — grows if you draw past the end,
							# shrinks if you erase the end off
var last_x := 0.0           # where the pen currently sits — drags connect from here
var enter_len := 0.0        # TRACK_LEN when edit mode was entered (detects extension)
var enter_laps := 1         # laps rule when edit mode was entered — a CHANGED value on
							# exit resets best/ghost (a 3-lap best means nothing at 5)
var drawing := false
var dirty := false          # any stroke/clear happened this edit session (geometry changed)
var rules_dirty := false    # a track RULE changed (e.g. allow-auto) — no geometry change,
							# so best time + ghost survive; the track still counts as edited
var past_finish := false    # the current stroke went beyond the finish flag
var active_tool := "draw"   # 'draw' | 'smooth' | 'erase' | 'void' | 'platform'
var pen_smooth := 0.0       # 0..1 — how heavily the pen LAGS behind the raw cursor
var smoothed_elev = null    # the lagging/filtered height this stroke (null = no stroke in progress)
var last_raw_elev = null    # raw cursor height at the previous sample
var smooth_intensity := 0.5 # 0..1 — strength of the smooth-paint tool
var eraser_size := 0.35     # 0..1 — ERASER brush radius slider
var void_size := 0.4        # 0..1 — VOID brush radius slider
var void_affects_platforms := false   # OFF by default: the void carves the ground
									  # column but leaves platforms above it alone;
									  # a toggle under the VOID SIZE slider flips it
var align_to_start := true   # ON by default — DRAW tool only: when nothing has been
							  # drawn past the start platform yet, the first stroke
							  # bridges in from the platform's edge instead of
							  # dropping an isolated point, so a fresh course always
							  # starts flush with no void to fall through. A toggle
							  # under the PEN SMOOTH slider flips it.
var autosmooth := false      # DRAW tool: round off each freehand stroke on release
var autosmooth_strength := 0.5  # 0..1 — the AUTOSMOOTH slider (drives blur radius)
var stroke_lo := 0           # ground columns touched by the in-progress draw
var stroke_hi := -1          # stroke (hi < lo = none) — autosmooth's work area
var undo_stack := []

# ACTIVE PLATFORM STROKE (surface-line rework): the platform pen writes
# surface elevations into this full-canvas buffer exactly like the ground
# pen writes `work` — same stabilizer, same bridging — and the touched
# column run becomes ONE blob on release (a drag's x-coverage is
# contiguous, so one stroke is always one platform). Saved blobs are
# untouched while a stroke is in progress (plats_base holds them).
var pl_top := PackedFloat32Array()
var pl_mask := PackedByteArray()
var pl_lo := 0              # touched column bounds of the active stroke
var pl_hi := -1             # (hi < lo means "no stroke in progress")
var plat_last_x = null      # where the platform pen sits within a drag (null = no stroke)
var plats_base: Array = []  # Track.platforms as it was when the stroke began

# TUNNEL TOOL STATE: a point-placement (vector node) tool, not a brush —
# tunnels span many screen-widths, and click-to-place lets the camera pan
# freely between nodes (a held drag can't). Flow: click a pink-highlighted
# spot ON the surface (the entrance mouth), click path nodes deep
# underground, then click a pink-highlighted surface spot again (the exit
# mouth) — the tunnel commits itself the moment the exit lands, smoothed
# through every node. Z removes the last node, ESC abandons the path.
var tun_nodes: Array = []   # Vector2 world nodes of the tunnel being placed
var tun_dir := 0.0          # +1 boring rightward, -1 leftward, 0 undecided

# ---- TEST RUN (jump-testing rework 2026-07-19): the last ride, scrubbable
# right in the editor. Captured from GhostRec's stash at edit-enter;
# test_time is the scrubber position (playbar at the bottom, SPACE toggles
# play, arrow keys step frames). While the scrubber is PAUSED, TestSim
# branches trajectory sims off the current frame's full state — re-seeded
# whenever the frame or the terrain changes. The trail self-checks against
# the CURRENT ground (test_ground_ys vs Track.ground_y_at), so stretches
# that edits invalidated fade on their own — and un-fade on undo.
var test_frames: Array = []
var test_states: Array = []
var test_ground_ys := PackedFloat32Array()
var test_dur := 0.0
var test_time := 0.0
var test_playing := false
var test_show := true       # overlay master switch (session-only, like autosmooth).
							# Off = no trail/ghost/arc draw AND no headless sims, so
							# the brush stops lagging with a busy run on screen. The
							# captured run is kept; toggling back on resumes it.
var test_gen := 0          # bumped by every terrain_dirtied — sims re-seed on change
var test_sims_frame := -1  # frame index the current sims were seeded from
var test_sims_gen := -1

func _ready() -> void:
	Track.terrain_dirtied.connect(on_terrain_dirtied)

func on_terrain_dirtied(_x_lo: float, _x_hi: float) -> void:
	test_gen += 1   # any rebake MIGHT have moved ground an arc relies on

func test_ready() -> bool:
	return GameState.state == "edit" and test_states.size() > 1

func test_frame_index() -> int:
	return clampi(int(roundf(test_time / GhostRec.GHOST_DT)), 0, test_states.size() - 1)

func test_scrub(t: float) -> void:
	test_time = clampf(t, 0.0, test_dur)
	test_playing = false

func test_toggle_play() -> void:
	if test_states.size() < 2:
		return
	if not test_playing and test_time >= test_dur - 0.001:
		test_time = 0.0   # pressing play at the end replays from the top
	test_playing = not test_playing

func test_step_frames(n: int) -> void:
	test_playing = false
	test_time = clampf(test_time + float(n) * GhostRec.GHOST_DT, 0.0, test_dur)

# overlay master toggle. Turning it off pauses playback and drops the live
# sims so nothing keeps stepping in the background; the captured run stays put.
func test_toggle_show() -> void:
	test_show = not test_show
	if not test_show:
		test_playing = false
		test_sims_frame = -1   # force a fresh re-seed when it comes back on
		test_sims_gen = -1
		TestSim.clear()

# the scrubbed ghost's interpolated pose (reuses the ghost replay math)
func test_pose():
	if test_frames.size() < 6:
		return null
	return GhostRec.ghost_pose_at(
			{"dt": GhostRec.GHOST_DT, "frames": test_frames, "time": test_dur}, test_time)

func clear_test_run() -> void:
	test_frames = []
	test_states = []
	test_ground_ys = PackedFloat32Array()
	test_dur = 0.0
	test_time = 0.0
	test_playing = false
	test_sims_frame = -1
	test_sims_gen = -1
	TestSim.clear()

# swap the live track for an EDIT_MAX_LEN working buffer and freeze the
# race. The bike respawns at the start line, but the CAMERA stays put —
# so entering edit mode mid-race leaves you looking at the exact stretch
# of track you were on, ready to fix it.
func enter_edit_mode() -> void:
	Track.detonated = []   # the editor always sees every mine — a hazard
						   # blown during the last ride is still placed
	work = PackedFloat32Array()
	work.resize(EDIT_STEP_N)    # zero-filled
	cover = PackedByteArray()
	cover.resize(EDIT_STEP_N)   # zero-filled: past the course, ground is
								# locked at baseline AND uncovered until a
								# stroke claims it (darkened by an overlay)
	for st in Track.strokes:
		var e: PackedFloat32Array = st.elevs
		var i0 := int(roundf(float(st.x0) / Track.STEP))
		for j in e.size():
			var i := i0 + j
			if i >= 0 and i < EDIT_STEP_N:
				work[i] = e[j]
				cover[i] = 1
	# strip the FINISH PAD off the working course — it regrows on exit, so
	# without this every enter/exit cycle would append another pad. Only a
	# course end that actually looks like a pad (covered and dead flat at
	# ANY height for the pad's width) is stripped: pre-pad legacy saves
	# keep their real ground. (A legacy track that happens to end pad-flat
	# loses 280px here and gets an identical 280px back on exit — a wash.)
	var len_i := clampi(int(Track.track_len / Track.STEP), 0, EDIT_STEP_N - 1)
	var pad_c := int(Track.FINISH_PLATFORM_W / Track.STEP)
	var end_is_pad := len_i - pad_c > 0
	if end_is_pad:
		var pad_ref: float = work[len_i]
		for i in range(len_i - pad_c, len_i + 1):
			if cover[i] == 0 or absf(work[i] - pad_ref) > 0.01:
				end_is_pad = false
				break
	if end_is_pad:
		for i in range(len_i - pad_c + 1, len_i + 1):
			cover[i] = 0
	Track.set_ground_from_mask(work, cover)
	Track.mark_all_dirty()
	pl_top = PackedFloat32Array()
	pl_top.resize(EDIT_STEP_N)    # zero-filled
	pl_mask = PackedByteArray()
	pl_mask.resize(EDIT_STEP_N)
	pl_lo = 0
	pl_hi = -1
	plat_last_x = null
	plats_base = []   # Track.platforms itself carries over — it IS the live data
	tun_nodes = []    # same for Track.tunnels; only the in-progress path resets
	tun_dir = 0.0
	reach = float((len_i - pad_c) * Track.STEP) if end_is_pad else Track.track_len
	last_x = reach
	enter_len = Track.track_len
	enter_laps = Track.track_laps
	drawing = false
	dirty = false
	rules_dirty = false
	past_finish = false
	smoothed_elev = null
	last_raw_elev = null
	stroke_lo = 0
	stroke_hi = -1
	undo_stack = []
	# grab the latest ride for the test scrubber: the stash covers runs that
	# already ended (crash restarts, finishes); stash_run() here also catches
	# a run still IN PROGRESS — TAB mid-ride tests the ride you were just on
	GhostRec.stash_run()
	if GhostRec.test_valid:
		test_frames = GhostRec.test_frames
		test_states = GhostRec.test_states
		test_ground_ys = GhostRec.test_ground_ys
		test_dur = float(test_states.size() - 1) * GhostRec.GHOST_DT
		test_time = test_dur   # the scrubber opens where the rider was
		test_playing = false
		test_sims_frame = -1
		test_sims_gen = -1
		TestSim.clear()
	else:
		clear_test_run()
	var cam_x := GameState.cam_x   # hold the camera where the player was
	var cam_y := GameState.cam_y
	if GameState.bike != null:
		GameState.bike.reset()
	GameState.time = 0.0
	GameState.lap = 1
	GameState.new_best = false
	GameState.crash_phase = "none"
	GameState.crash_t = 0.0
	GameState.cam_x = cam_x
	GameState.cam_y = cam_y
	GameState.state = "edit"
	# this track has a best time (and maybe a ghost) — warn that editing
	# resets them. Only the LOADED copy: a library save stays intact until
	# an explicit SAVE overwrites it.
	if GameState.best != null or GameState.ghost:
		var do_cancel := func() -> void:
			Modal.close()
			exit_edit_mode()
		Modal.open({
			"title": "EDIT THIS TRACK?",
			"lines": ["editing resets its best time" + (" and ghost" if GameState.ghost else ""),
					"a saved track is untouched until you save over it"],
			"buttons": [
				{"label": "EDIT ANYWAY", "fn": func(): Modal.close()},
				{"label": "CANCEL", "fn": do_cancel}
			]
		})

# back to racing: trim the working buffer to the real course, save the
# result as the custom track (if anything actually changed), and snap
# the camera back to the start line where the bike is waiting.
func exit_edit_mode() -> void:
	drawing = false
	tunnel_cancel()   # an unfinished tunnel path dies with the session
	Modal.close()
	var laps_changed := Track.track_laps != enter_laps
	if dirty:
		recompute_reach()   # erasing the end shrinks the course
	if dirty or laps_changed:
		GameState.best = null    # old times don't apply to new ground (or a
		GameState.ghost = null   # new lap count) — the SAVED copy keeps its
								 # own until overwritten
	# append the FINISH PAD: flat ground right after the drawn course AT
	# THE COURSE END'S HEIGHT, finish flag on it. Never mutates the
	# drawing, never forces a drop — the pad meets the ink where it ends.
	# Runs dirty or not: enter mode STRIPPED the pad, so an untouched
	# course must get it back to round-trip to identical geometry.
	var reach_i := clampi(int(reach / Track.STEP), 0, EDIT_STEP_N - 1)
	var pad_elev: float = work[reach_i] if cover[reach_i] != 0 else 0.0
	var pad_i0 := clampi(int(ceilf(reach / Track.STEP)) + 1, 0, EDIT_STEP_N - 1)
	var pad_i1 := clampi(pad_i0 + int(Track.FINISH_PLATFORM_W / Track.STEP) - 1, 0, EDIT_STEP_N - 1)
	for i in range(pad_i0, pad_i1 + 1):
		work[i] = pad_elev
		cover[i] = 1
	Track.track_len = float(pad_i1 * Track.STEP)
	Track.finish_x = minf(float(pad_i0 * Track.STEP) + FINISH_FLAG_IN, Track.track_len - 20.0)
	if dirty or rules_dirty or laps_changed:
		GameState.using_custom_track = true   # any change makes this a custom track
		GameState.track_dirty = true          # drifted from whatever save it came from
		# rules-only change: geometry is identical, so best + ghost stay valid
		# (laps is the exception — handled above, the race itself changed)
	var n := int(Track.track_len / Track.STEP) + 1
	Track.set_ground_from_mask(work.slice(0, n), cover.slice(0, n))
	Track.mark_all_dirty()
	if dirty or rules_dirty or laps_changed:
		TrackLib.save_custom_track()
	GameState.main.restart()
	# snap the camera home (the follow-cam would otherwise swoop across the
	# whole map from wherever the player was editing) — main owns the snap
	# so the cam_offset_* knobs in tune.gd apply here too
	GameState.main.snap_camera_to_bike()

func push_undo() -> void:
	undo_stack.push_back({"elevs": work.duplicate(), "cover": cover.duplicate(),
			"plats": dup_platforms(Track.platforms),
			"tuns": dup_tunnels(Track.tunnels),
			"mines": dup_mines(Track.mines),
			"tramps": dup_tramps(Track.tramps),
			"reach": reach, "len": Track.track_len, "last_x": last_x, "finish": Track.finish_x})
	if undo_stack.size() > EDIT_UNDO_MAX:
		undo_stack.pop_front()

# a deep copy of a platform blob list — packed arrays pass by reference in
# Godot 4, so an undo snapshot must duplicate them or later pen strokes
# would quietly edit the history
func dup_platforms(src: Array) -> Array:
	var out := []
	for pl in src:
		out.push_back({"x0": pl.x0, "top": pl.top.duplicate()})
	return out

# same deep copy for tunnel blobs
func dup_tunnels(src: Array) -> Array:
	var out := []
	for tn in src:
		out.push_back({"x0": tn.x0, "flr": tn.flr.duplicate()})
	return out

# same deep copy for mine points (plain dicts, but they must not be
# shared with the history or later erases would edit the snapshot)
func dup_mines(src: Array) -> Array:
	var out := []
	for m in src:
		out.push_back({"x": m.x, "y": m.y})
	return out

# same deep copy for trampoline anchors — copying x/y ONLY also strips
# any runtime mat-flex keys, so history never stores a mid-bounce mat
func dup_tramps(src: Array) -> Array:
	var out := []
	for tr in src:
		out.push_back({"x": tr.x, "y": tr.y})
	return out

func undo() -> bool:
	# mid-tunnel-placement, Z peels off the LAST PLACED NODE instead of
	# touching the world — nothing has committed yet, so there's nothing
	# in the world to undo
	if active_tool == "tunnel" and not tun_nodes.is_empty():
		tun_nodes.pop_back()
		if tun_nodes.size() < 2:
			tun_dir = 0.0
		return true
	if undo_stack.is_empty():
		return false
	var snap: Dictionary = undo_stack.pop_back()
	work = snap.elevs
	cover = snap.cover
	Track.platforms = snap.plats
	Track.tunnels = snap.tuns
	Track.mines = snap.mines
	Track.tramps = snap.tramps
	Track.set_ground_from_mask(work, cover)
	Track.mark_all_dirty()
	reach = snap.reach
	Track.track_len = snap.len
	last_x = snap.last_x
	Track.finish_x = snap.finish   # undoing a course extension pulls the flag back too
	return true

# ---- ALIGN TO PLATFORM: the start-pad ease zone (2026-07-17 rework) ----
# With the DRAW tool's ALIGN TO PLATFORM toggle on, the first
# Tune.align_blend_px of course after the start pad are a MANAGED BUFFER
# ZONE: a cubic hermite connector from the pad's edge (height 0, slope 0)
# to wherever the drawn line sits at the zone's far edge — value AND
# slope matched at BOTH ends, so the track always eases out of the pad
# with no step and no kink, whatever gets scribbled there. This is a
# fixed expression, deliberately independent of the PEN SMOOTH slider.
# Reapplied after every ground edit that touches the zone or its anchor
# column; it depends only on the state AT the zone's far edge, so
# reapplication is idempotent. A genuine VOID carved into the zone
# disables it (a deliberate gap is respected). Returns true when it
# actually changed the buffer — the caller widens its dirty range.
# (The old implementation only fired when reach <= the pad width — a
# state that practically never occurs — which is why the toggle looked
# like it did nothing: 2026-07-17 playtest report.)
func apply_start_ease(mark_lo: int, mark_hi: int) -> bool:
	if not align_to_start:
		return false
	var pad_i := int(Track.START_PLATFORM_W / Track.STEP)
	var cols := maxi(int(Tune.align_blend_px / Track.STEP), 2)
	var end_i := pad_i + cols
	if end_i + 1 >= EDIT_STEP_N:
		return false
	if mark_hi < pad_i or mark_lo > end_i + 1:
		return false   # this edit never touched the zone or its anchor
	# the connector only exists while the course runs unbroken from the
	# pad through the zone
	for i in range(pad_i, end_i + 2):
		if cover[i] == 0:
			return false
	var h: float = work[end_i]
	var m1: float = (work[end_i + 1] - work[end_i]) / float(Track.STEP)
	var span := float(cols * Track.STEP)
	var changed := false
	for i in range(pad_i + 1, end_i):
		var t := float(i - pad_i) / float(cols)
		var t2 := t * t
		var t3 := t2 * t
		# hermite basis with P0 = 0, m0 = 0 (the pad), P1 = h, m1 (the line)
		var v := (-2.0 * t3 + 3.0 * t2) * h + (t3 - t2) * span * m1
		if absf(work[i] - v) > 0.001:
			work[i] = v
			changed = true
	return changed

# the ease-zone column bounds, for callers widening their dirty range
func start_ease_lo() -> int:
	return int(Track.START_PLATFORM_W / Track.STEP)

func start_ease_hi() -> int:
	return start_ease_lo() + maxi(int(Tune.align_blend_px / Track.STEP), 2)

# flipping ALIGN TO PLATFORM on reshapes the zone immediately (and
# undoably), so the toggle visibly does something the moment it's pressed
func start_ease_now() -> void:
	push_undo()
	if apply_start_ease(start_ease_lo(), start_ease_hi()):
		dirty = true
		Track.set_ground_from_mask(work, cover)
		Track.mark_dirty_range(float(start_ease_lo() * Track.STEP),
				float(start_ease_hi() * Track.STEP))
	else:
		undo_stack.pop_back()   # nothing changed — don't burn an undo slot

# reach = the furthest covered column (call after any erase)
# the START PLATFORM is non-editable: after every ground edit its columns
# snap back to flat, covered baseline — pen, smooth, eraser and void all
# effectively ignore it, the bike always has spawn ground, and the world's
# left edge is always flush with the screen (no void, no cut face at x=0)
func pin_start_platform() -> void:
	var c := int(Track.START_PLATFORM_W / Track.STEP)
	for i in range(0, c + 1):
		work[i] = 0.0
		cover[i] = 1

func recompute_reach() -> void:
	var i := clampi(int(reach / Track.STEP), 0, EDIT_STEP_N - 1)
	while i > 0 and cover[i] == 0:
		i -= 1
	reach = float(i * Track.STEP)

# the finish flag previews where the FINISH PAD will land (the pad itself
# is appended after the drawn course on exit) — every stroke release
# repositions it just past the course's current end
func relocate_finish() -> void:
	past_finish = false
	Track.finish_x = reach + FINISH_FLAG_IN

# CLEAR: flatten the whole course to level ground (same length, fully
# covered — so there's never a void to fall into) and remove every
# platform — undoable like any stroke.
func flatten() -> void:
	push_undo()
	dirty = true
	Track.platforms = []
	Track.tunnels = []
	Track.mines = []
	Track.tramps = []
	tunnel_cancel()
	work.fill(0.0)
	cover.fill(0)
	var reach_i := clampi(int(reach / Track.STEP), 0, EDIT_STEP_N - 1)
	for i in range(0, reach_i + 1):
		cover[i] = 1
	Track.set_ground_from_mask(work, cover)
	Track.mark_all_dirty()
	drawing = false
	smoothed_elev = null
	last_raw_elev = null

# write one drawn point. Within a single drag, this fills the gap back
# to the last recorded point (the "bridge" case). Starting a FRESH
# stroke (bridge=false) instead just places this one point — otherwise
# picking the pen up and clicking somewhere new would bulldoze a straight
# diagonal through everything in between.
# (param named `bridge`, not `connect` — that shadows Object.connect)
# `world_y` is the cursor height in world/canvas space — callers divide
# the raw mouse pixel by the current zoom scale and add cam_y.
func record(world_x: float, world_y: float, bridge := true) -> void:
	world_x = clampf(world_x, 0.0, float((EDIT_STEP_N - 1) * Track.STEP))
	# no elevation clamp — height and depth are unlimited (2026-07-13)
	var raw_elev := Track.BASE_Y - world_y
	var i1 := clampi(roundi(world_x / Track.STEP), 0, EDIT_STEP_N - 1)
	var mark_lo := i1   # columns this call touches, for the dirty-chunk rebake
	var mark_hi := i1
	if bridge:
		var i0 := clampi(roundi(last_x / Track.STEP), 0, EDIT_STEP_N - 1)
		mark_lo = mini(i0, i1)
		mark_hi = maxi(i0, i1)
		pen_write(work, i0, i1, raw_elev)
	else:
		smoothed_elev = raw_elev   # fresh stroke: reset the lag filter
		last_raw_elev = raw_elev
		work[i1] = raw_elev       # just the one point, nothing bridged
	# everything the pen touched is real ground now — drawing across a
	# void fills it (ink), and touching strokes merge automatically
	for i in range(mark_lo, mark_hi + 1):
		cover[i] = 1
	# remember the stroke's full touched range — autosmooth reshapes exactly
	# this span when the pen lifts
	if stroke_hi < stroke_lo:
		stroke_lo = mark_lo
		stroke_hi = mark_hi
	else:
		stroke_lo = mini(stroke_lo, mark_lo)
		stroke_hi = maxi(stroke_hi, mark_hi)
	pin_start_platform()
	if apply_start_ease(mark_lo, mark_hi):
		mark_lo = mini(mark_lo, start_ease_lo())
		mark_hi = maxi(mark_hi, start_ease_hi())
	Track.set_ground_from_mask(work, cover)
	Track.mark_dirty_range(float(mark_lo * Track.STEP), float(mark_hi * Track.STEP))
	last_x = world_x
	reach = maxf(reach, world_x)   # TRACK_LEN catches up on exit
	if world_x > Track.finish_x:
		past_finish = true         # this stroke crossed the flag

# the pen's shared line-laying core: writes the segment from column i0 to
# i1 (inclusive) into `buf`, honoring the pen-smoothing slider — a drag
# "stabilizer", same idea as the smoothing assist in most drawing apps.
# The drawn line LAGS behind the raw cursor height by an exponential
# filter. Crucially the filter advances with DISTANCE DRAGGED, not per
# mouse event: alpha = 1 - exp(-dist/tau). Exponentials compose over
# distance, so a fast flick and a slow careful drag over the same path
# produce the same terrain. The filter is also stepped once per terrain
# COLUMN crossed (target interpolated along the cursor's path), so a fast
# stroke lays down a smooth exponential curve instead of straight facets
# between sparse mouse events. Shared by the ground pen (buf = work) and
# the platform pen (buf = pl_top) — one feel, two tools.
func pen_write(buf: PackedFloat32Array, i0: int, i1: int, raw_elev: float) -> void:
	var span := i1 - i0
	if pen_smooth > 0.0:
		if smoothed_elev == null:
			smoothed_elev = raw_elev
		if last_raw_elev == null:
			last_raw_elev = raw_elev
		# slider -> length constant, curved so lag is already obvious by the
		# midpoint (tau ~40px at 0.5) and severe at 1 (tau = 400px)
		var tau := PEN_SMOOTH_MAX_TAU * pow(pen_smooth, 2.5)
		var raw_prev: float = last_raw_elev
		var dy_abs := absf(raw_elev - raw_prev)
		if span == 0:
			# vertical-only motion within one column: advance by cursor travel
			# so slowly pulling a cliff up still responds (just sluggishly)
			var a := 1.0 - exp(-dy_abs / tau)
			smoothed_elev += (raw_elev - smoothed_elev) * a
			buf[i1] = smoothed_elev
		else:
			var n := absi(span)
			var per_col := sqrt(Track.STEP * Track.STEP + (dy_abs / n) * (dy_abs / n))  # cursor travel per column
			var a := 1.0 - exp(-per_col / tau)
			var dir := 1 if span > 0 else -1
			var i := i0 + dir
			while true:
				var target := lerpf(raw_prev, raw_elev, float(i - i0) / span)
				smoothed_elev += (target - smoothed_elev) * a
				buf[i] = smoothed_elev
				if i == i1:
					break
				i += dir
	else:
		# unsmoothed: straight bridge between samples, as before
		var e0 := buf[i0]
		var lo := mini(i0, i1)
		var hi := maxi(i0, i1)
		for i in range(lo, hi + 1):
			var frac := float(i - i0) / span if span != 0 else 1.0
			buf[i] = lerpf(e0, raw_elev, frac)
		smoothed_elev = raw_elev   # keep in sync in case the slider gets raised mid-stroke
	last_raw_elev = raw_elev

# ---- AUTOSMOOTH: the release-time smoothing pass over one draw stroke ----
# Runs once, on pointer-up, over exactly the columns the stroke touched.
# Two box-blur passes (together = one triangle-kernel blur) computed with
# prefix sums, so even a canvas-length scribble smooths in O(n) — no hitch
# on release. The blur window may READ into ground the stroke merged with
# (that's what keeps the joins seamless) but never across a cut edge into
# void placeholder heights: it's clamped to the stroke's covered run. The
# WRITE feathers to nothing over the last AUTOSMOOTH_FEATHER columns at
# each end of the stroke, so its endpoints — and whatever they connect to —
# never move. Part of the stroke's own undo snapshot: Z takes back the
# stroke and its smoothing together.
func autosmooth_stroke() -> void:
	var lo := stroke_lo
	var hi := stroke_hi
	stroke_lo = 0
	stroke_hi = -1
	if hi - lo < 2:
		return   # a click, not a line
	var run_lo := lo
	while run_lo > 0 and cover[run_lo - 1] != 0:
		run_lo -= 1
	var run_hi := hi
	while run_hi < EDIT_STEP_N - 1 and cover[run_hi + 1] != 0:
		run_hi += 1
	var r_px := lerpf(AUTOSMOOTH_MIN_R, AUTOSMOOTH_MAX_R,
			pow(clampf(autosmooth_strength, 0.0, 1.0), AUTOSMOOTH_CURVE))
	var r := maxi(1, roundi(r_px / Track.STEP))
	var n := run_hi - run_lo + 1
	for _p in AUTOSMOOTH_PASSES:
		# prefix sums over the whole run (64-bit accumulator — a float32
		# running sum drifts by visible fractions of a px over thousands
		# of columns)
		var cs := PackedFloat64Array()
		cs.resize(n + 1)
		cs[0] = 0.0
		for k in n:
			cs[k + 1] = cs[k] + work[run_lo + k]
		var out := PackedFloat32Array()
		out.resize(hi - lo + 1)
		for i in range(lo, hi + 1):
			var a := maxi(i - r, run_lo)
			var b := mini(i + r, run_hi)
			var avg := (cs[b - run_lo + 1] - cs[a - run_lo]) / float(b - a + 1)
			var edge := mini(i - lo, hi - i)
			var w := minf(float(edge) / float(AUTOSMOOTH_FEATHER), 1.0)
			out[i - lo] = lerpf(work[i], avg, w)
		for i in range(lo, hi + 1):
			work[i] = out[i - lo]
	pin_start_platform()
	var m_lo := lo
	var m_hi := hi
	if apply_start_ease(m_lo, m_hi):
		m_lo = mini(m_lo, start_ease_lo())
		m_hi = maxi(m_hi, start_ease_hi())
	Track.set_ground_from_mask(work, cover)
	Track.mark_dirty_range(float(m_lo * Track.STEP), float(m_hi * Track.STEP))

func pointer_down(mpx: float, mpy: float) -> void:
	push_undo()
	dirty = true
	drawing = true
	stroke_lo = 0    # fresh stroke: forget the previous one's autosmooth range
	stroke_hi = -1
	var s := GameState.current_scale()
	var wx := mpx / s + GameState.cam_x
	var wy := mpy / s + GameState.cam_y
	# nothing attached to the pad yet (first column past it is void):
	# bridge the first stroke in from the platform's edge (height 0, same
	# as the pad) instead of dropping an isolated point, so the new course
	# starts flush — no void between the pad and wherever the click
	# landed. (The old trigger compared reach against the pad width, which
	# is basically never true on a real track — the toggle looked dead.)
	var pad_next := mini(int(Track.START_PLATFORM_W / Track.STEP) + 1, EDIT_STEP_N - 1)
	if align_to_start and cover[pad_next] == 0 and wx > Track.START_PLATFORM_W:
		last_x = Track.START_PLATFORM_W
		smoothed_elev = 0.0
		last_raw_elev = 0.0
		record(wx, wy, true)
	else:
		record(wx, wy, false)   # start fresh

func pointer_move(mpx: float, mpy: float) -> void:
	if not drawing:
		return
	var s := GameState.current_scale()
	record(mpx / s + GameState.cam_x, mpy / s + GameState.cam_y)

func pointer_up() -> void:
	if drawing and active_tool == "platform":
		plat_commit()
	elif drawing:
		# AUTOSMOOTH: the freehand stroke is finished — round it off now,
		# before anything downstream reads the final ink
		if active_tool == "draw" and autosmooth:
			autosmooth_stroke()
		# a GROUND edit just finished (pen / smooth / eraser / void — the
		# tunnel tool never sets `drawing`): the new surface may have
		# carved the cover off a committed bore. Judged once per drag, on
		# release, against the FINAL ink — see Track.sever_exposed_tunnels.
		# The pointer_down of this same drag already pushed the undo
		# snapshot, so Z restores tunnel and terrain together.
		Track.sever_exposed_tunnels()
	drawing = false
	relocate_finish()

# smooth-paint tool: blends a SURFACE — the ground, or a platform top,
# whichever sits nearest the cursor — toward its local 3-tap average.
# Strength falls off toward the brush edge and is scaled by the intensity
# slider. Ground smoothing is clamped to the covered RUN under the brush
# center: it never reads across a cut edge (that would drag void
# placeholder heights into real ground) and never touches beyond reach.
func smooth_at(world_x: float, world_y: float, intensity: float) -> void:
	# pick the surface: the cursor's height decides whether the brush is
	# smoothing the ground or a platform hovering over it
	var target = null   # platform blob, or null = the ground
	var best_dy := INF
	var ci := clampi(roundi(world_x / Track.STEP), 0, EDIT_STEP_N - 1)
	var ground_ok := cover[ci] != 0
	if ground_ok:
		best_dy = absf((Track.BASE_Y - work[ci]) - world_y)
	for pl in Track.platforms:
		var ptop: PackedFloat32Array = pl.top
		var sx0: float = pl.x0
		if world_x < sx0 or world_x > sx0 + float(ptop.size() - 1) * Track.STEP:
			continue
		var dy := absf(Track.platform_top_y(pl, world_x) - world_y)
		if dy < best_dy:
			best_dy = dy
			target = pl
	if target != null:
		smooth_platform(target, world_x, intensity)
		return
	if not ground_ok:
		return   # brush centered over a void, no platform in reach: nothing to smooth
	var run_lo := ci
	while run_lo > 0 and cover[run_lo - 1] != 0:
		run_lo -= 1
	var run_hi := ci
	while run_hi < EDIT_STEP_N - 1 and cover[run_hi + 1] != 0:
		run_hi += 1
	if run_hi - run_lo < 2:
		return   # a sliver of ground too small for the 3-tap average
	var i0 := clampi(roundi((world_x - SMOOTH_BRUSH_RADIUS) / Track.STEP), run_lo + 1, run_hi - 1)
	var i1 := clampi(roundi((world_x + SMOOTH_BRUSH_RADIUS) / Track.STEP), run_lo + 1, run_hi - 1)
	for i in range(mini(i0, i1), maxi(i0, i1) + 1):
		var avg := (work[i - 1] + work[i] + work[i + 1]) / 3.0
		var dist_frac := 1.0 - clampf(absf(i * Track.STEP - world_x) / SMOOTH_BRUSH_RADIUS, 0.0, 1.0)
		work[i] = lerpf(work[i], avg, intensity * dist_frac)
	pin_start_platform()
	var lo2 := mini(i0, i1)
	var hi2 := maxi(i0, i1)
	if apply_start_ease(lo2, hi2):
		lo2 = mini(lo2, start_ease_lo())
		hi2 = maxi(hi2, start_ease_hi())
	Track.set_ground_from_mask(work, cover)
	Track.mark_dirty_range(float(lo2 * Track.STEP), float(hi2 * Track.STEP))

# the smooth brush against a platform's surface line: the same 3-tap
# blend, clamped inside the stroke — its tip columns stay anchored, like
# a ground run's cut edges. Mutates the blob's top in place (packed
# arrays are references; the undo snapshot was deep-copied at tool_down).
func smooth_platform(pl: Dictionary, world_x: float, intensity: float) -> void:
	var top: PackedFloat32Array = pl.top
	var n := top.size()
	if n < 3:
		return   # a sliver too small for the 3-tap average
	var x0f: float = pl.x0
	var j0 := clampi(roundi((world_x - SMOOTH_BRUSH_RADIUS - x0f) / Track.STEP), 1, n - 2)
	var j1 := clampi(roundi((world_x + SMOOTH_BRUSH_RADIUS - x0f) / Track.STEP), 1, n - 2)
	for j in range(mini(j0, j1), maxi(j0, j1) + 1):
		var avg := (top[j - 1] + top[j] + top[j + 1]) / 3.0
		var dist_frac := 1.0 - clampf(absf(x0f + float(j * Track.STEP) - world_x) / SMOOTH_BRUSH_RADIUS, 0.0, 1.0)
		top[j] = lerpf(top[j], avg, intensity * dist_frac)
	Track.mark_dirty_range(x0f + float(mini(j0, j1) * Track.STEP), x0f + float(maxi(j0, j1) * Track.STEP))

# ERASER: a Photoshop-style brush — removes the dirt its circle actually
# paints over. Where the circle bites the surface, the surface drops to
# the circle's bottom edge — as deep as you like, there is no floor
# anymore (unlimited-height rework: voids are the VOID tool's job now,
# the eraser only digs). A brush fully buried below the surface does
# nothing — a heightfield can't hold a cave. Start-platform columns are
# non-editable.
func eraser_at(world_x: float, world_y: float) -> void:
	var r := lerpf(ERASE_R_MIN, ERASE_R_MAX, eraser_size)
	var i0 := clampi(roundi((world_x - r) / Track.STEP), 0, EDIT_STEP_N - 1)
	var i1 := clampi(roundi((world_x + r) / Track.STEP), 0, EDIT_STEP_N - 1)
	var pad_hi := int(Track.START_PLATFORM_W / Track.STEP)
	var changed := false
	for i in range(mini(i0, i1), maxi(i0, i1) + 1):
		if i <= pad_hi:
			continue   # the start platform is non-editable
		if cover[i] == 0:
			continue   # already void
		var dx := float(i * Track.STEP) - world_x
		var span2 := r * r - dx * dx
		if span2 <= 0.0:
			continue   # circle doesn't reach this column
		var half := sqrt(span2)
		var surf_y := Track.BASE_Y - work[i]
		if world_y + half <= surf_y:
			continue   # brush floats above the ground here
		if world_y - half > surf_y:
			continue   # brush buried under the surface (cave — not yet)
		# the bite: everything above the circle's bottom edge is erased,
		# so the surface drops to it
		var new_elev: float = Track.BASE_Y - (world_y + half)
		if new_elev < work[i]:
			work[i] = new_elev
			changed = true
	# the same circle deletes any platform SURFACE LINE it touches (the
	# rock below is art and ignores the brush), splitting the stroke
	# where the bite lands mid-platform
	var plat_changed := bite_platforms(world_x, world_y, r)
	# ...and any TUNNEL whose floor line it touches — a tunnel is one
	# bored element, not sculptable ground, so a bite removes the whole
	# thing (undo brings it back)
	var tun_changed := bite_tunnels(world_x, world_y, r)
	# ...and any MINE whose ball it touches — placed objects erase whole
	var mine_changed := bite_mines(world_x, world_y, r)
	# ...and any TRAMPOLINE the brush reaches — same whole-object rule
	var tramp_changed := bite_tramps(world_x, world_y, r)
	if not changed and not plat_changed and not tun_changed and not mine_changed and not tramp_changed:
		return
	var lo3 := mini(i0, i1)
	var hi3 := maxi(i0, i1)
	if changed:
		recompute_reach()
		# the managed ease zone heals itself when the eraser digs into it
		# (a full VOID carved there disables it instead — see the toggle)
		if apply_start_ease(lo3, hi3):
			lo3 = mini(lo3, start_ease_lo())
			hi3 = maxi(hi3, start_ease_hi())
		Track.set_ground_from_mask(work, cover)
	Track.mark_dirty_range(float(lo3 * Track.STEP), float(hi3 * Track.STEP))

# VOID tool: clears the full column under the brush — ground above AND
# below is gone and the gap becomes a void the bike falls into. Splitting
# a stroke happens for free (coverage runs). The start platform's columns
# are protected so the bike always has somewhere to spawn.
func void_at(world_x: float) -> void:
	var r := lerpf(ERASE_R_MIN, ERASE_R_MAX, void_size)
	var i0 := clampi(roundi((world_x - r) / Track.STEP), 0, EDIT_STEP_N - 1)
	var i1 := clampi(roundi((world_x + r) / Track.STEP), 0, EDIT_STEP_N - 1)
	var pad_hi := int(Track.START_PLATFORM_W / Track.STEP)
	var changed := false
	for i in range(mini(i0, i1), maxi(i0, i1) + 1):
		if i <= pad_hi:
			continue   # the start platform is non-editable
		if cover[i] != 0:
			cover[i] = 0
			changed = true
	# platforms survive the void by default (deleting the island someone
	# is carving a chasm under is rarely the intent) — the AFFECT
	# PLATFORMS toggle opts into the full column-clearing behavior
	var plat_changed := false
	if void_affects_platforms:
		plat_changed = clear_platform_columns(float(mini(i0, i1) * Track.STEP), float(maxi(i0, i1) * Track.STEP))
	# mines always go with the carved columns (their ground is gone)
	var mine_changed := clear_mine_columns(float(mini(i0, i1) * Track.STEP), float(maxi(i0, i1) * Track.STEP))
	# trampolines too — a frame can't stand over a fresh chasm
	var tramp_changed := clear_tramp_columns(float(mini(i0, i1) * Track.STEP), float(maxi(i0, i1) * Track.STEP))
	if not changed and not plat_changed and not mine_changed and not tramp_changed:
		return
	if changed:
		recompute_reach()
		Track.set_ground_from_mask(work, cover)
	Track.mark_dirty_range(float(mini(i0, i1) * Track.STEP), float(maxi(i0, i1) * Track.STEP))

# ---- PLATFORM PEN: draws floating one-way SURFACE lines in open air ----
# The platform tool is the ground pen's twin (surface-line rework,
# 2026-07-13): it lays down just the landable top polyline — same
# stabilizer, same column bridging — and the rocky body below is derived
# by the renderer at a fixed depth (Track.platform_bot_elev). One drag =
# one stroke = one platform; strokes never merge (one top array can't
# hold two heights, so crossing or stacked lines must coexist — see
# track.gd), overlapping rock bodies just RENDER as one mass.

# write one drawn surface point into the active stroke's buffers — the
# platform-side mirror of record()
func plat_record(world_x: float, world_y: float, bridge := true) -> void:
	world_x = clampf(world_x, 0.0, float((EDIT_STEP_N - 1) * Track.STEP))
	var raw_elev := Track.BASE_Y - world_y   # unlimited height, no clamp
	var i1 := clampi(roundi(world_x / Track.STEP), 0, EDIT_STEP_N - 1)
	var mark_lo := i1
	var mark_hi := i1
	if bridge and plat_last_x != null:
		var i0 := clampi(roundi(float(plat_last_x) / Track.STEP), 0, EDIT_STEP_N - 1)
		mark_lo = mini(i0, i1)
		mark_hi = maxi(i0, i1)
		pen_write(pl_top, i0, i1, raw_elev)
	else:
		smoothed_elev = raw_elev   # fresh stroke: reset the lag filter
		last_raw_elev = raw_elev
		pl_top[i1] = raw_elev
	for i in range(mark_lo, mark_hi + 1):
		pl_mask[i] = 1
	if pl_hi < pl_lo:
		pl_lo = mark_lo
		pl_hi = mark_hi
	else:
		pl_lo = mini(pl_lo, mark_lo)
		pl_hi = maxi(pl_hi, mark_hi)
	plat_last_x = world_x
	plat_sync(float(mark_lo * Track.STEP), float(mark_hi * Track.STEP))

# the in-progress stroke as a blob (null before anything is drawn).
# slice() copies, so the published preview is safely detached from the
# working buffer while the drag keeps drawing.
func plat_active_blob():
	if pl_hi < pl_lo:
		return null
	return {"x0": float(pl_lo * Track.STEP), "top": pl_top.slice(pl_lo, pl_hi + 1)}

# publish saved blobs + the growing stroke, so the platform appears live
# under the pen — rock and all; only the freshly drawn range rebakes
func plat_sync(x_lo: float, x_hi: float) -> void:
	var blob = plat_active_blob()
	if blob == null:
		return
	Track.platforms = plats_base + [blob]
	Track.mark_dirty_range(x_lo, x_hi)

func plat_pointer_down(wx: float, wy: float) -> void:
	# reset the previous stroke's envelope (touched range only)
	if pl_hi >= pl_lo:
		for i in range(pl_lo, pl_hi + 1):
			pl_mask[i] = 0
	pl_lo = 0
	pl_hi = -1
	plats_base = Track.platforms.duplicate()   # shallow: existing blobs are untouched
	plat_last_x = null
	plat_record(wx, wy, false)

func plat_pointer_move(wx: float, wy: float) -> void:
	if plat_last_x == null:
		return
	plat_record(wx, wy)

# commit the active stroke: cull specks (a stray click must never leave
# invisible collision dust — spans shorter than PLAT_MIN_COLS vanish),
# otherwise the preview blob plat_sync already published IS the final
# platform. Platforms still never merge into the GROUND data (ground is
# fill-to-bottom; folding a bridge in would flood everything under it) —
# staying a platform is what keeps them one-way over ground too.
func plat_commit() -> void:
	if pl_hi >= pl_lo:
		if pl_hi - pl_lo + 1 < PLAT_MIN_COLS:
			Track.platforms = plats_base   # a speck: wipe the preview
		Track.mark_dirty_range(float(pl_lo * Track.STEP), float(pl_hi * Track.STEP))
		for i in range(pl_lo, pl_hi + 1):
			pl_mask[i] = 0
	pl_lo = 0
	pl_hi = -1
	plat_last_x = null

# ---- TUNNEL TOOL: bore a smooth path underground, point by point ----
# The tunnel never touches the ground data — it commits as an independent
# blob in Track.tunnels (see track.gd for the collision contract). The
# tool is click-driven, not drag-driven: tool_down places a node,
# tool_move does nothing, and the camera pans freely between clicks.

# the riding surface a tunnel MOUTH could open from at (wx, wy): the
# ground, or an existing tunnel's FLOOR — tunnel-in-tunnel (2026-07-17), a
# bore may begin or end inside another bore, branching the network. The
# NEAREST surface within Tune.tunnel_snap wins; {} away from all of them.
# Returns {"y": world y of the surface, "tn": owning blob or null=ground}.
func tunnel_mouth_surface(wx: float, wy: float) -> Dictionary:
	var best := {}
	var best_d := INF
	if Track.has_ground_at(wx):
		var gy := Track.ground_y_at(wx)
		var d := absf(wy - gy)
		if d <= Tune.tunnel_snap:
			best = {"y": gy, "tn": null}
			best_d = d
	for tn in Track.tunnels:
		var flr: PackedFloat32Array = tn.flr
		var sx0: float = tn.x0
		if wx < sx0 or wx > sx0 + float(flr.size() - 1) * Track.STEP:
			continue
		var fy := Track.tunnel_floor_y(tn, wx)
		var d2 := absf(wy - fy)
		if d2 <= Tune.tunnel_snap and d2 < best_d:
			best = {"y": fy, "tn": tn}
			best_d = d2
	return best

# may a path NODE sit at (wx, wy)? Deep under the ground surface, as
# always — and clear of every existing bore: never inside another tube's
# air, and at least a tube-height below any floor it dives under, so the
# new tube can't poke up into a bore it passes beneath. (Passing ABOVE a
# deeper existing tunnel stays legal, exactly as it always was.)
func tunnel_node_ok(wx: float, wy: float) -> bool:
	if not Track.has_ground_at(wx):
		return false
	var need: float = Tune.tunnel_h + Tune.tunnel_depth_margin
	if wy <= Track.ground_y_at(wx) + need:
		return false
	for tn in Track.tunnels:
		var flr: PackedFloat32Array = tn.flr
		var sx0: float = tn.x0
		if wx < sx0 or wx > sx0 + float(flr.size() - 1) * Track.STEP:
			continue
		if wy > Track.tunnel_ceil_y(tn, wx) and wy <= Track.tunnel_floor_y(tn, wx) + need:
			return false   # inside this tube's air, or too shallow below its floor
	return true

# classify what a TUNNEL click at world (wx, wy) would do right now:
#   {"kind": "start" | "point" | "exit" | "bad", "x": ..., "y": ...}
# start — no path yet, cursor within Tune.tunnel_snap of a riding surface
#         — the ground OR an existing tunnel's floor (the pink highlight):
#         a click opens the entrance mouth there
# point — path in progress, cursor deep underground (and clear of every
#         existing bore) advancing along the bore's direction: a click
#         drops a path node
# exit  — path in progress, cursor back at a surface far enough from the
#         entrance (pink again): a click closes the mouth AND COMMITS
# bad   — anywhere else (above ground, too shallow, doubling back): the
#         cursor shows an ✕ and clicks do nothing
# start/exit results also carry "tn": the tunnel whose floor the mouth
# snapped to, or null for a ground mouth (world_draw highlights that
# surface; commit re-derives the same answer from the node points).
func tunnel_hover(wx: float, wy: float) -> Dictionary:
	var gx := clampf(wx, 0.0, float((EDIT_STEP_N - 1) * Track.STEP))
	var ms := tunnel_mouth_surface(gx, wy)
	if tun_nodes.is_empty():
		if not ms.is_empty():
			return {"kind": "start", "x": gx, "y": ms.y, "tn": ms.tn}
		return {"kind": "bad", "x": wx, "y": wy}
	var last: Vector2 = tun_nodes[tun_nodes.size() - 1]
	var dx := gx - last.x
	var dir_ok: bool
	if tun_dir == 0.0:
		dir_ok = absf(dx) >= Tune.tunnel_min_dx
	else:
		dir_ok = dx * tun_dir >= Tune.tunnel_min_dx
	if not dir_ok:
		return {"kind": "bad", "x": wx, "y": wy}
	var first: Vector2 = tun_nodes[0]
	if not ms.is_empty() and absf(gx - first.x) >= Tune.tunnel_min_span:
		return {"kind": "exit", "x": gx, "y": ms.y, "tn": ms.tn}
	if tunnel_node_ok(gx, wy):
		return {"kind": "point", "x": gx, "y": wy}
	return {"kind": "bad", "x": wx, "y": wy}

# a TUNNEL-tool click: place the entrance, a path node, or the exit —
# the exit click also commits the whole tunnel
func tunnel_click(wx: float, wy: float) -> void:
	var h := tunnel_hover(wx, wy)
	var hx: float = h.x
	var hy: float = h.y
	if h.kind == "start":
		tun_nodes = [Vector2(hx, hy)]
		tun_dir = 0.0
	elif h.kind == "point":
		if tun_nodes.size() >= TUN_MAX_NODES:
			return
		if tun_dir == 0.0:
			var first: Vector2 = tun_nodes[0]
			tun_dir = signf(hx - first.x)
		tun_nodes.push_back(Vector2(hx, hy))
	elif h.kind == "exit":
		tun_nodes.push_back(Vector2(hx, hy))
		tunnel_commit()

func tunnel_in_progress() -> bool:
	return not tun_nodes.is_empty()

# abandon the in-progress path (ESC, tool switch, leaving edit mode)
func tunnel_cancel() -> void:
	tun_nodes = []
	tun_dir = 0.0

# the exit just landed: turn the node path into a committed tunnel blob
func tunnel_commit() -> void:
	var pts := tun_nodes
	tun_nodes = []
	tun_dir = 0.0
	if pts.size() < 2:
		return
	if pts[0].x > pts[pts.size() - 1].x:
		pts.reverse()   # bored right-to-left: store left-to-right like all terrain
	var blob := build_tunnel_blob(pts)
	if blob.is_empty():
		return
	push_undo()
	dirty = true
	Track.tunnels.push_back(blob)
	var flr: PackedFloat32Array = blob.flr
	var bx0: float = blob.x0
	Track.mark_dirty_range(bx0, bx0 + float(flr.size() - 1) * Track.STEP)

# hermite tangent (dy/dx) at node k — central difference over the
# neighbors (classic Catmull-Rom adapted to unevenly spaced x), EXCEPT at
# the MOUTHS: an entrance or exit leaves along the TERRAIN'S OWN SLOPE,
# so the bore peels away from (and rejoins) the surface smoothly instead
# of kinking at the hole. The old one-sided tangent aimed the floor
# straight at the first deep node, and on a hillside entrance the
# ≤-surface clamp then pinned the whole first stretch to the steep face —
# the geometry half of the harsh-entry playtest reports (2026-07-17).
func tunnel_tangent(pts: Array, k: int) -> float:
	if k == 0 or k == pts.size() - 1:
		var p: Vector2 = pts[k]
		# a mouth that opened on an existing tunnel's FLOOR leaves along
		# THAT floor's slope (tunnel-in-tunnel) — the branch peels away
		# from the parent bore as smoothly as a ground mouth leaves a hill
		var ms := tunnel_mouth_surface(p.x, p.y)
		if not ms.is_empty() and ms.tn != null:
			return Track.tunnel_slope_at(ms.tn, p.x)
		if Track.has_ground_at(p.x):
			return (Track.ground_y_at(p.x + 8.0) - Track.ground_y_at(p.x - 8.0)) / 16.0
	var a := maxi(k - 1, 0)
	var b := mini(k + 1, pts.size() - 1)
	var pa: Vector2 = pts[a]
	var pb: Vector2 = pts[b]
	return (pb.y - pa.y) / maxf(pb.x - pa.x, 0.001)

# sample a smooth floor curve through the placed nodes, one elevation per
# STEP column across the span — cubic hermite per segment, so the bore
# glides through every node without corners. The curve is pinned AT OR
# BELOW the ground surface wherever ground exists (a spline bulge near a
# mouth must never poke out of the hillside — it's also what keeps the
# containment test honest), and both mouth columns land exactly ON the
# surface for a seamless collision handoff.
func build_tunnel_blob(pts: Array) -> Dictionary:
	var i0 := int(ceilf(pts[0].x / Track.STEP))
	var i1 := int(floorf(pts[pts.size() - 1].x / Track.STEP))
	if i1 - i0 < 2:
		return {}
	# which surface does each mouth open from? Re-derived from the clicked
	# points with the same snap the hover used, so commit and preview can't
	# disagree. A mouth on an existing tunnel's floor makes that tunnel a
	# PARENT: the new floor is clamped at-or-below the parent's floor over
	# their overlap, the ≤-surface invariant one level down — a spline
	# bulge near the mouth must never poke up through the parent's floor.
	var m_in := tunnel_mouth_surface(pts[0].x, pts[0].y)
	var m_out := tunnel_mouth_surface(pts[pts.size() - 1].x, pts[pts.size() - 1].y)
	var parents := []
	if not m_in.is_empty() and m_in.tn != null:
		parents.push_back(m_in.tn)
	if not m_out.is_empty() and m_out.tn != null \
			and (parents.is_empty() or not is_same(parents[0], m_out.tn)):
		parents.push_back(m_out.tn)
	var n := i1 - i0 + 1
	var flr := PackedFloat32Array()
	flr.resize(n)
	var seg := 0
	for i in n:
		var x := float((i0 + i) * Track.STEP)
		while seg < pts.size() - 2 and pts[seg + 1].x < x:
			seg += 1
		var p1: Vector2 = pts[seg]
		var p2: Vector2 = pts[seg + 1]
		var h := maxf(p2.x - p1.x, 0.001)
		var t := clampf((x - p1.x) / h, 0.0, 1.0)
		var m1 := tunnel_tangent(pts, seg)
		var m2 := tunnel_tangent(pts, seg + 1)
		var t2 := t * t
		var t3 := t2 * t
		var y := (2.0 * t3 - 3.0 * t2 + 1.0) * p1.y + (t3 - 2.0 * t2 + t) * h * m1 \
				+ (-2.0 * t3 + 3.0 * t2) * p2.y + (t3 - t2) * h * m2
		var e := Track.BASE_Y - y   # canvas y -> elevation
		if Track.has_ground_at(x):
			e = minf(e, Track.elev_at(x))   # never above the surface
		for par in parents:
			var pf: PackedFloat32Array = par.flr
			var px0: float = par.x0
			if x >= px0 and x <= px0 + float(pf.size() - 1) * Track.STEP:
				e = minf(e, Track.BASE_Y - Track.tunnel_floor_y(par, x))
		flr[i] = e
	# the mouths sit exactly ON their surface (the clicks snapped there;
	# the grid rounding above can shave the very end columns, so re-pin
	# them) — the parent's FLOOR for a tunnel-in-tunnel mouth, else ground
	var xl := float(i0 * Track.STEP)
	var xr := float(i1 * Track.STEP)
	if not m_in.is_empty() and m_in.tn != null:
		flr[0] = Track.BASE_Y - Track.tunnel_floor_y(m_in.tn, xl)
	elif Track.has_ground_at(xl):
		flr[0] = Track.elev_at(xl)
	if not m_out.is_empty() and m_out.tn != null:
		flr[n - 1] = Track.BASE_Y - Track.tunnel_floor_y(m_out.tn, xr)
	elif Track.has_ground_at(xr):
		flr[n - 1] = Track.elev_at(xr)
	return {"x0": xl, "flr": flr}

# ---- ERASER / VOID vs platforms ----
# The eraser vs a surface-line platform: only the surface is real data,
# so any bite DELETES the columns it touches — no partial shaving of a
# body that regenerates anyway. The hitbox per column is the surface LINE
# alone (user call, 2026-07-13): painting over the rock teeth below does
# nothing — the rock is art, the line is the platform. A bite mid-stroke
# splits the platform in two. Returns true if anything changed.
func bite_platforms(world_x: float, world_y: float, r: float) -> bool:
	if Track.platforms.is_empty():
		return false
	var changed := false
	var out := []
	for pl in Track.platforms:
		var top: PackedFloat32Array = pl.top
		var x0f: float = pl.x0
		var n := top.size()
		if world_x + r < x0f or world_x - r > x0f + float(n - 1) * Track.STEP:
			out.push_back(pl)
			continue
		var keep := PackedByteArray()
		keep.resize(n)
		var blob_changed := false
		for j in n:
			keep[j] = 1
			var dx := x0f + float(j * Track.STEP) - world_x
			var span2 := r * r - dx * dx
			if span2 <= 0.0:
				continue
			var half := sqrt(span2)
			var bite_hi := Track.BASE_Y - (world_y - half)   # bite ceiling, as elevation
			var bite_lo := Track.BASE_Y - (world_y + half)   # bite floor
			if bite_lo > top[j] or bite_hi < top[j]:
				continue   # circle misses the surface line at this column
			keep[j] = 0
			blob_changed = true
		if not blob_changed:
			out.push_back(pl)
			continue
		changed = true
		split_platform_runs(out, x0f, top, keep)
	if changed:
		Track.platforms = out
	return changed

# the VOID column swallows platforms too: remove every platform column in
# [x_lo, x_hi], splitting blobs the gap lands inside. Returns true if
# anything changed.
func clear_platform_columns(x_lo: float, x_hi: float) -> bool:
	if Track.platforms.is_empty():
		return false
	var changed := false
	var out := []
	for pl in Track.platforms:
		var top: PackedFloat32Array = pl.top
		var x0f: float = pl.x0
		var n := top.size()
		var lo_j := int(ceilf((x_lo - x0f) / Track.STEP))
		var hi_j := int(floorf((x_hi - x0f) / Track.STEP))
		if hi_j < 0 or lo_j > n - 1:
			out.push_back(pl)
			continue
		changed = true
		var keep := PackedByteArray()
		keep.resize(n)
		keep.fill(1)
		for j in range(maxi(lo_j, 0), mini(hi_j, n - 1) + 1):
			keep[j] = 0
		split_platform_runs(out, x0f, top, keep)
	if changed:
		Track.platforms = out
	return changed

# does the eraser at (world_x, world_y, radius r) target this tunnel?
# Two ways to hit — and ONLY these two, so sculpting the hillside above a
# bore can never delete it by accident:
#   1. the cursor POINT sits inside the tube itself (hovering the dark
#      interior — the obvious "I mean this tunnel" gesture)
#   2. the brush circle touches the FLOOR line (the tunnel's real data)
# The hover highlight and the delete click share this exact test, so
# whatever lights up is precisely what a click removes.
func tunnel_hit_at(tn: Dictionary, world_x: float, world_y: float, r: float) -> bool:
	var flr: PackedFloat32Array = tn.flr
	var x0f: float = tn.x0
	var n := flr.size()
	var x1f := x0f + float(n - 1) * Track.STEP
	if world_x + r < x0f or world_x - r > x1f:
		return false
	# 1. cursor inside the tube volume (ceiling follows the slope-stretched
	# constant-width tube, same as collision and rendering)
	if world_x >= x0f and world_x <= x1f:
		var fy := Track.tunnel_floor_y(tn, world_x)
		if world_y >= Track.tunnel_ceil_y(tn, world_x) and world_y <= fy:
			return true
	# 2. brush circle vs the floor polyline's sample points
	for j in n:
		var dx := x0f + float(j * Track.STEP) - world_x
		var dy := (Track.BASE_Y - flr[j]) - world_y
		if dx * dx + dy * dy <= r * r:
			return true
	return false

# the tunnel the eraser is currently pointing at (nearest floor when tubes
# overlap) — world_draw uses this for the delete-highlight, so it must
# stay in lockstep with bite_tunnels below. Returns the blob or null.
func hovered_tunnel(world_x: float, world_y: float, r: float):
	var best = null
	var best_d := INF
	for tn in Track.tunnels:
		if not tunnel_hit_at(tn, world_x, world_y, r):
			continue
		var d := absf(Track.tunnel_floor_y(tn, world_x) - world_y)
		if d < best_d:
			best_d = d
			best = tn
	return best

# the eraser vs a tunnel: a hit (see tunnel_hit_at) deletes the whole
# tunnel — partial erasure of a bore has no sensible meaning, and
# whole-element removal is how a creator takes a tunnel back out. The
# edit chrome highlights the doomed tunnel before the click lands.
# Returns true if anything changed.
func bite_tunnels(world_x: float, world_y: float, r: float) -> bool:
	if Track.tunnels.is_empty():
		return false
	var changed := false
	var out := []
	for tn in Track.tunnels:
		if tunnel_hit_at(tn, world_x, world_y, r):
			changed = true
			var flr: PackedFloat32Array = tn.flr
			var x0f: float = tn.x0
			Track.mark_dirty_range(x0f, x0f + float(flr.size() - 1) * Track.STEP)
		else:
			out.push_back(tn)
	if changed:
		Track.tunnels = out
	return changed

# ---- MINE TOOL (2026-07-20, the first placed object) --------------------
# Click-driven like the tunnel tool: one click = one mine, committed
# immediately (undo per placement). SURFACE-ONLY placement (user decision):
# the click must land within Tune.mine_snap_r of a ridable surface —
# ground, a platform top, or a tunnel floor — and the mine snaps onto it,
# standing tangent (center = surface - mine_body_r). The DATA is still a
# bare fixed point (see track.gd): the surface rule lives here in the
# tool, so a future object type can allow air placement without touching
# the format. mine_snap is shared verbatim by the placement click and the
# cursor preview (world_draw edit chrome), so what the ghost shows is
# exactly what the click places.

# no mines on or near the start platform: the bike spawns there every
# restart, and a mine in that zone would be an inescapable crash loop
const MINE_START_CLEAR := 60.0

# where would a mine land for a click at (wx, wy)? {} = nowhere (no
# surface in snap range, or inside the protected start zone). Otherwise
# {"x", "y"} = the mine CENTER, resting on the chosen surface — the
# nearest surface by vertical distance, same priority-free rule the
# smooth tool uses for its ground-vs-platform pick.
func mine_snap(wx: float, wy: float) -> Dictionary:
	wx = clampf(wx, 0.0, float((EDIT_STEP_N - 1) * Track.STEP))
	if wx < Track.START_PLATFORM_W + MINE_START_CLEAR:
		return {}
	var best_sy := 0.0
	var best_d := INF
	if Track.has_ground_at(wx):
		var gy := Track.ground_y_at(wx)
		var gd := absf(wy - gy)
		if gd < best_d:
			best_d = gd
			best_sy = gy
	for pl in Track.platforms:
		if not Track.platform_span_has(pl, wx, 0.0):
			continue
		var py := Track.platform_top_y(pl, wx)
		var pd := absf(wy - py)
		if pd < best_d:
			best_d = pd
			best_sy = py
	for tn in Track.tunnels:
		var flr: PackedFloat32Array = tn.flr
		var tx0: float = tn.x0
		if wx < tx0 or wx > tx0 + float(flr.size() - 1) * Track.STEP:
			continue
		var ty := Track.tunnel_floor_y(tn, wx)
		var td := absf(wy - ty)
		if td < best_d:
			best_d = td
			best_sy = ty
	if best_d > Tune.mine_snap_r:
		return {}
	# BURIED (2026-07-20 playtest art direction): the center sits ON the
	# surface line — the ball is mostly under the dirt, only the mound and
	# the red glint show (world_draw.draw_mine). Trigger geometry re-tuned
	# for the buried center: see tune.gd mine_trigger_r.
	return {"x": wx, "y": best_sy}

# a MINE-tool click: place a mine at the snapped spot (or nothing, if the
# click found no surface — the cursor preview already showed that)
func mine_click(wx: float, wy: float) -> void:
	var spot := mine_snap(wx, wy)
	if spot.is_empty():
		return
	push_undo()
	dirty = true
	Track.mines.push_back({"x": spot.x, "y": spot.y})
	# no terrain changed, so no chunk rebake — but the branch sims must
	# re-seed (a mine ends sim arcs), which normally rides terrain_dirtied
	test_gen += 1

# the mine the eraser brush would delete at (wx, wy), or null — the edit
# chrome highlights it with the same test bite_mines uses, so the warning
# and the deletion can never disagree
func hovered_mine(wx: float, wy: float, r: float):
	var best = null
	var best_d2 := INF
	for m in Track.mines:
		var dx: float = float(m.x) - wx
		var dy: float = float(m.y) - wy
		var d2 := dx * dx + dy * dy
		var reach := r + Tune.mine_body_r
		if d2 < reach * reach and d2 < best_d2:
			best_d2 = d2
			best = m
	return best

# the eraser vs mines: any mine whose ball the brush circle touches is
# removed — whole-object removal, like tunnels. Returns true on change.
func bite_mines(world_x: float, world_y: float, r: float) -> bool:
	if Track.mines.is_empty():
		return false
	var changed := false
	var out := []
	var reach := r + Tune.mine_body_r
	for m in Track.mines:
		var dx: float = float(m.x) - world_x
		var dy: float = float(m.y) - world_y
		if dx * dx + dy * dy < reach * reach:
			changed = true
		else:
			out.push_back(m)
	if changed:
		Track.mines = out
	return changed

# the void vs mines: a carved column takes its mines with it (the ground
# they stood on is gone; an orphan hovering over the new pit is never the
# intent — undo brings both back together). Returns true on change.
func clear_mine_columns(x_lo: float, x_hi: float) -> bool:
	if Track.mines.is_empty():
		return false
	var changed := false
	var out := []
	for m in Track.mines:
		var mx: float = m.x
		if mx >= x_lo and mx <= x_hi:
			changed = true
		else:
			out.push_back(m)
	if changed:
		Track.mines = out
	return changed

# ---- TRAMPOLINE TOOL (2026-07-20): second rider on the placed-object
# system — click-driven like the mine tool, one click = one trampoline,
# surface-only placement with the same snap rule (the DATA stays a bare
# point; the surface rule lives here in the tool). tramp_snap is shared
# by the placement click and the cursor ghost, so the preview IS the
# placement. Start-pad clearance kept too: not deadly like a mine, but a
# trampoline under the spawn would boing the bike on every restart.
const TRAMP_START_CLEAR := 60.0

# where would a trampoline land for a click at (wx, wy)? {} = nowhere;
# otherwise {"x", "y"} = the surface ANCHOR (the mat stands Tune.tramp_h
# above it — see Track.tramp_geom)
func tramp_snap(wx: float, wy: float) -> Dictionary:
	wx = clampf(wx, 0.0, float((EDIT_STEP_N - 1) * Track.STEP))
	if wx < Track.START_PLATFORM_W + TRAMP_START_CLEAR:
		return {}
	var best_sy := 0.0
	var best_d := INF
	if Track.has_ground_at(wx):
		var gy := Track.ground_y_at(wx)
		var gd := absf(wy - gy)
		if gd < best_d:
			best_d = gd
			best_sy = gy
	for pl in Track.platforms:
		if not Track.platform_span_has(pl, wx, 0.0):
			continue
		var py := Track.platform_top_y(pl, wx)
		var pd := absf(wy - py)
		if pd < best_d:
			best_d = pd
			best_sy = py
	for tn in Track.tunnels:
		var flr: PackedFloat32Array = tn.flr
		var tx0: float = tn.x0
		if wx < tx0 or wx > tx0 + float(flr.size() - 1) * Track.STEP:
			continue
		var ty := Track.tunnel_floor_y(tn, wx)
		var td := absf(wy - ty)
		if td < best_d:
			best_d = td
			best_sy = ty
	if best_d > Tune.tramp_snap_r:
		return {}
	return {"x": wx, "y": best_sy}

# a TRAMP-tool click: place a trampoline at the snapped spot (or nothing —
# the ghost already showed the click would miss)
func tramp_click(wx: float, wy: float) -> void:
	var spot := tramp_snap(wx, wy)
	if spot.is_empty():
		return
	push_undo()
	dirty = true
	Track.tramps.push_back({"x": spot.x, "y": spot.y})
	# no terrain changed, but the branch sims must re-seed — an arc that
	# crosses a mat now BOUNCES
	test_gen += 1

# the trampoline the eraser brush would delete at (wx, wy), or null —
# same doomed-highlight contract as mines (exactly bite_tramps' test)
func hovered_tramp(wx: float, wy: float, r: float):
	var best = null
	var best_d2 := INF
	for tr in Track.tramps:
		var dx: float = float(tr.x) - wx
		var dy: float = float(tr.y) - wy
		var d2 := dx * dx + dy * dy
		var reach := r + Tune.tramp_half_w
		if d2 < reach * reach and d2 < best_d2:
			best_d2 = d2
			best = tr
	return best

# the eraser vs trampolines: whole-object removal when the brush circle
# reaches the frame (anchor within brush + half a mat). Returns true on
# change.
func bite_tramps(world_x: float, world_y: float, r: float) -> bool:
	if Track.tramps.is_empty():
		return false
	var changed := false
	var out := []
	var reach := r + Tune.tramp_half_w
	for tr in Track.tramps:
		var dx: float = float(tr.x) - world_x
		var dy: float = float(tr.y) - world_y
		if dx * dx + dy * dy < reach * reach:
			changed = true
		else:
			out.push_back(tr)
	if changed:
		Track.tramps = out
	return changed

# the void vs trampolines: a carved column takes its trampolines with it
# (same rule as mines — undo brings ground and frame back together)
func clear_tramp_columns(x_lo: float, x_hi: float) -> bool:
	if Track.tramps.is_empty():
		return false
	var changed := false
	var out := []
	for tr in Track.tramps:
		var tx: float = tr.x
		if tx >= x_lo and tx <= x_hi:
			changed = true
		else:
			out.push_back(tr)
	if changed:
		Track.tramps = out
	return changed

# append each surviving run of `keep` as its own blob (runs shorter than
# two columns can't hold a surface segment and are quietly dropped)
func split_platform_runs(out: Array, x0f: float, top: PackedFloat32Array, keep: PackedByteArray) -> void:
	var n := top.size()
	var j := 0
	while j < n:
		if keep[j] == 0:
			j += 1
			continue
		var a := j
		while j < n and keep[j] != 0:
			j += 1
		if j - a >= 2:
			out.push_back({"x0": x0f + float(a * Track.STEP), "top": top.slice(a, j)})

# every tool switch funnels through here: leaving the tunnel tool (or
# re-picking another) abandons any half-placed tunnel path
func set_tool(t: String) -> void:
	if t != "tunnel":
		tunnel_cancel()
	active_tool = t

# dispatches a pointer-down to the active tool (draw / smooth / erase / void / platform / tunnel)
func tool_down(mpx: float, mpy: float) -> void:
	if active_tool == "tunnel":
		# click-driven, not drag-driven: no undo push here (the commit
		# snapshots once), no dirty flag until something actually commits
		var ts := GameState.current_scale()
		tunnel_click(mpx / ts + GameState.cam_x, mpy / ts + GameState.cam_y)
		return
	if active_tool == "mine":
		# click-driven too: mine_click pushes its own undo only when a
		# mine actually lands (a click in dead air must cost nothing)
		var ms := GameState.current_scale()
		mine_click(mpx / ms + GameState.cam_x, mpy / ms + GameState.cam_y)
		return
	if active_tool == "tramp":
		# same click-driven contract as the mine tool
		var trs := GameState.current_scale()
		tramp_click(mpx / trs + GameState.cam_x, mpy / trs + GameState.cam_y)
		return
	if active_tool == "smooth":
		push_undo()
		dirty = true
		drawing = true
		var ss := GameState.current_scale()
		smooth_at(mpx / ss + GameState.cam_x, mpy / ss + GameState.cam_y, smooth_intensity)
	elif active_tool == "erase":
		push_undo()
		dirty = true
		drawing = true
		var s := GameState.current_scale()
		eraser_at(mpx / s + GameState.cam_x, mpy / s + GameState.cam_y)
	elif active_tool == "void":
		push_undo()
		dirty = true
		drawing = true
		void_at(mpx / GameState.current_scale() + GameState.cam_x)
	elif active_tool == "platform":
		push_undo()
		dirty = true
		drawing = true
		var ps := GameState.current_scale()
		plat_pointer_down(mpx / ps + GameState.cam_x, mpy / ps + GameState.cam_y)
	else:
		pointer_down(mpx, mpy)

func tool_move(mpx: float, mpy: float) -> void:
	if not drawing and active_tool != "draw":
		return
	if active_tool == "smooth":
		var ss := GameState.current_scale()
		smooth_at(mpx / ss + GameState.cam_x, mpy / ss + GameState.cam_y, smooth_intensity)
	elif active_tool == "erase":
		var s := GameState.current_scale()
		eraser_at(mpx / s + GameState.cam_x, mpy / s + GameState.cam_y)
	elif active_tool == "void":
		void_at(mpx / GameState.current_scale() + GameState.cam_x)
	elif active_tool == "platform":
		var ps := GameState.current_scale()
		plat_pointer_move(mpx / ps + GameState.cam_x, mpy / ps + GameState.cam_y)
	else:
		pointer_move(mpx, mpy)

# called once per animation frame while in the editor: keep the parked bike
# glued to the (possibly just-redrawn) ground at the start line — place_at
# re-reads the live elevation, so drawing under the bike moves the bike.
func tick(dt: float) -> void:
	if GameState.bike != null:
		GameState.bike.place_at(Track.start_x)
	# ---- test-run scrubber: playback + branch-sim upkeep ----
	if test_states.size() < 2:
		return
	# overlay hidden: skip all playback + headless sim work (the whole point of
	# the toggle — no sims stepping means no brush lag)
	if not test_show:
		return
	if test_playing:
		test_time += dt
		if test_time >= test_dur:
			test_time = test_dur
			test_playing = false
	# sims only run while the scrubber is PAUSED on a frame — during
	# playback the seed would change every frame and no arc would ever
	# finish (pausing is the "show me" gesture)
	if test_playing or Modal.active != null:
		return
	var fi := test_frame_index()
	if fi != test_sims_frame or test_gen != test_sims_gen:
		test_sims_frame = fi
		test_sims_gen = test_gen
		TestSim.start(test_states[fi])
	TestSim.advance(Tune.test_sim_budget)

# the LAPS spin box (toolbar): how many trips past the flag the race
# demands. Not undoable (it's a rule, not ink) — best/ghost reset on exit
# only if the value actually changed vs. entry (see exit_edit_mode), so a
# bounced 3 -> 5 -> 3 costs nothing.
func set_laps(v: int) -> void:
	Track.track_laps = clampi(v, 1, Track.MAX_LAPS)

func open_clear_confirm() -> void:
	var do_clear := func() -> void:
		flatten()
		Modal.close()
	Modal.open({
		"title": "CLEAR TRACK?",
		"lines": ["flattens the whole course to level ground", "(you can undo this with Z)"],
		"buttons": [
			{"label": "CLEAR", "fn": do_clear},
			{"label": "CANCEL", "fn": func(): Modal.close()}
		]
	})

# clamp-and-set for the edit camera — every pan path (right-click drag,
# wheel/trackpad, scrollbars) funnels through here so the bounds live in
# one place
func pan_to(cam_x: float, cam_y: float) -> void:
	GameState.cam_x = clampf(cam_x, 0.0, EDIT_MAX_LEN - GameState.visible_w())
	GameState.cam_y = clampf(cam_y, edit_cam_y_min(), edit_cam_y_max())
