# =========================================================================
# MAIN — boot, input, and the main loop. Direct port of game.js sections
# 5 (input + boot) and 7 (main loop). Physics runs at a fixed 120 Hz with
# render interpolation, exactly like the JS accumulator loop.
# =========================================================================
extends Node2D

const DT := 1.0 / 120.0

# falling into a VOID is detected against Track.kill_y_at(x) — a LOCAL
# kill depth just below the lowest nearby surface (the fixed VOID_KILL_Y
# const died with the unlimited-height rework)

# temporary diagnostics for the intermittent race-time crash/hitch report
# (2026-07-12): logs slow frames and full crash forensics to the Output
# panel. Flip to false (or delete) once the culprit is found.
const DEBUG_DIAG := true

# wheel/trackpad pan feel — the JS used raw pixel deltas from the browser;
# Godot wheel "clicks" and pan gestures scale differently. Tune to taste,
# and flip signs if panning feels backwards on your trackpad (the JS had
# the same caveat — "natural scrolling" varies and can't be detected).
const WHEEL_PAN_PX := 40.0      # world px per wheel click
const TRACKPAD_PAN_PX := 12.0   # multiplier on pan-gesture deltas

var bike: Bike
var acc := 0.0
var stuck_t := 0.0   # seconds spent at full throttle without moving (stuck detector)
var flip_wait := 0.0  # wall time since the latest flip bank — banked flips pay
					  # out at Tune.FLIP_SETTLE unless a tumble voids them first
var flips_seen := 0   # pending_flips last frame, to spot fresh banks
var wheelie_wait := 0.0   # settle timer for banked wheelie bonuses (mirrors flip_wait)
var boom_spot: Dictionary = {}   # respawn spot chosen at the moment of a mine kill —
								 # the drop-in happens after the gone-beat (see the
								 # mine block in _process)
var wheelie_seen := 0.0   # pending_wheelie last frame, to spot fresh banks
var prev_mouse_y := -1.0  # last frame's mouse height, for the wiggle-rate meter
						  # (-1 = stale; reseeds without a phantom spike)

@onready var sky: Node2D = $Sky          # per-frame parallax layer
@onready var world: Node2D = $World      # per-frame foreground (flags/ghost/bike/edit chrome)
@onready var ui_layer: Node2D = $UILayer
# the Terrain node (baked chunks) needs no per-frame queue_redraw — it
# repositions itself via its transform and rebakes only dirtied chunks
@onready var import_dialog: FileDialog = $ImportDialog
@onready var export_dialog: FileDialog = $ExportDialog

var pending_export_rec = null   # library record waiting for the export dialog

func _ready() -> void:
	GameState.main = self
	TrackLib.load_saved_track()   # also loads the track library
	Tune.load_settings()          # pitchSens preference
	Tune.apply_pitch_sens()
	Tune.load_bike()              # the garage build (user://bike.json) — loaded
								  # BEFORE the bike exists so place_at stands the
								  # right machine on the start line
	bike = Bike.new()
	GameState.bike = bike
	Tune.apply_bike()             # now that the bike exists: sync wheel dicts +
								  # derived inertia with the loaded build

	import_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	import_dialog.access = FileDialog.ACCESS_FILESYSTEM
	import_dialog.use_native_dialog = true
	import_dialog.filters = PackedStringArray(["*.json ; JSON track files"])
	import_dialog.file_selected.connect(_on_import_file_selected)

	export_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	export_dialog.access = FileDialog.ACCESS_FILESYSTEM
	export_dialog.use_native_dialog = true
	export_dialog.filters = PackedStringArray(["*.json ; JSON track files"])
	export_dialog.file_selected.connect(_on_export_file_selected)

# back to the start line, engine off, waiting for a click
func restart() -> void:
	bike.reset()
	world.dirt_clear()   # stale roost from the old run vanishes with it
	Track.detonated = []   # every mine comes back live with the restart
	GhostRec.stop()   # an abandoned run isn't ghost material
	GameState.time = 0.0
	GameState.lap = 1
	GameState.sky_off_x = 0.0   # parallax phase back to neutral with the race
	GameState.sky_off_y = 0.0
	GameState.new_best = false
	GameState.crash_phase = "none"
	GameState.crash_t = 0.0
	stuck_t = 0.0
	flip_wait = 0.0
	flips_seen = 0
	wheelie_wait = 0.0
	wheelie_seen = 0.0
	prev_mouse_y = -1.0
	GameState.state = "ready"

# jump the follow-cam straight to the bike (used after loading a track, so
# the camera doesn't swoop across the whole map from wherever it was)
func snap_camera_to_bike() -> void:
	var vw := GameState.visible_w()
	var z := vw / 960.0   # design px -> world px at the current zoom
	GameState.cam_x = clampf(bike.mid_x() - Tune.cam_offset_x * z, 0.0, maxf(0.0, Track.track_len - vw))
	GameState.cam_y = clampf(bike.mid_y() - Tune.cam_offset_y * z, TrackEditor.edit_cam_y_min(), TrackEditor.edit_cam_y_max())

func do_reset_to_default_track() -> void:
	TrackLib.reset_to_default_track()
	GhostRec.stop()   # don't let an interrupted run's recording leak into the next
	GameState.track_source_id = null
	GameState.track_dirty = false
	GameState.best = TrackLib.builtin.get("bestTime")   # the built-in course keeps its own best
	GameState.ghost = TrackLib.builtin.get("ghost")
	GameState.new_best = false
	GameState.time = 0.0
	GameState.lap = 1
	GameState.sky_off_x = 0.0
	GameState.sky_off_y = 0.0
	bike.reset()
	snap_camera_to_bike()
	GameState.state = "ready"

# mouse height -> throttle (no brakes on this track — it only goes forward)
func apply_mouse() -> void:
	var f := GameState.mouse_y
	bike.throttle = clampf(1.0 - f / 0.8, 0.0, 1.0)   # full gas up top, idle below 80%
	bike.brake = 0.0
	# in-air pitch is centered on the middle of the screen
	bike.air_pitch = clampf((0.5 - f) * 2.2, -1.0, 1.0)

# the WHEELIE meter: how fast is the mouse wiggling up/down right now?
# A smoothed |dy/dt| (screen heights per second) — vigorous Mario-Kart-skid
# wiggling reads ~0.8-1.5, a still hand ~0. bike.step turns it into nose-up
# torque while balancing a wheelie. The smoothing (~0.2s) carries the pump
# across each wiggle's turnaround, where the raw rate momentarily hits zero.
func track_wiggle(dt: float) -> void:
	if prev_mouse_y < 0.0:
		prev_mouse_y = GameState.mouse_y   # reseed after tumble/restart — no phantom spike
	var rate := absf(GameState.mouse_y - prev_mouse_y) / maxf(dt, 0.001)
	prev_mouse_y = GameState.mouse_y
	bike.wheelie_pump += (minf(rate, 3.0) - bike.wheelie_pump) * minf(1.0, dt * 5.0)

# ------------------------------------------------------------------
# INPUT — port of the JS canvas/window event listeners
# ------------------------------------------------------------------
func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_on_mouse_move(event)
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN \
				or event.button_index == MOUSE_BUTTON_WHEEL_LEFT or event.button_index == MOUSE_BUTTON_WHEEL_RIGHT:
			if event.pressed:
				_on_wheel(event)
		elif event.pressed:
			_on_mouse_down(event)
		else:
			_on_mouse_up()
	elif event is InputEventPanGesture:
		# two-finger trackpad pan (macOS) — pans the edit camera on both axes
		if GameState.state == "edit":
			TrackEditor.pan_to(GameState.cam_x + event.delta.x * TRACKPAD_PAN_PX * TrackEditor.EDIT_TRACKPAD_PAN_SCALE,
					GameState.cam_y + event.delta.y * TRACKPAD_PAN_PX * TrackEditor.EDIT_TRACKPAD_PAN_SCALE)
	elif event is InputEventMagnifyGesture:
		# trackpad pinch — CONTINUOUS zoom between Tune.zoom_min/max_scale.
		# Anchored under the cursor in the editor (zoom into what you're
		# inspecting); screen-centered everywhere else, where the follow-cam
		# re-eases onto the bike anyway. A modal owns the screen while open.
		if Modal.active == null:
			var anchor := Vector2(GameState.mouse_px, GameState.mouse_py) \
					if GameState.state == "edit" else Vector2(480.0, 270.0)
			GameState.set_zoom(GameState.zoom_scale * pow(event.factor, Tune.pinch_sens), anchor)
	elif event is InputEventScreenTouch:
		touch_down(event)
	elif event is InputEventScreenDrag:
		touch_drag(event)
	elif event is InputEventKey and event.pressed:
		_on_key_down(event)

# ---- touchscreen pinch zoom (mobile). Godot only synthesizes magnify
# gestures from trackpads, so raw touches are tracked here and a two-
# finger spread/squeeze becomes the same continuous zoom. The FIRST
# finger keeps acting as the emulated mouse (that IS the mobile control
# scheme); the moment a second finger lands, anything the pointer was
# holding (editor stroke, slider, pan drag) is released cleanly so the
# pinch can't scribble on the track while it zooms.
var touch_pts := {}   # touch index -> last position (design-space px)

func pinch_active() -> bool:
	return touch_pts.size() >= 2

func touch_down(event: InputEventScreenTouch) -> void:
	if event.pressed:
		touch_pts[event.index] = event.position
		if touch_pts.size() == 2:
			UI.pan_drag = null
			UI.dragging_slider = null
			UI.dragging_scrollbar = null
			if GameState.state == "edit":
				TrackEditor.pointer_up()   # end any half-drawn stroke before zooming
	else:
		touch_pts.erase(event.index)

func touch_drag(event: InputEventScreenDrag) -> void:
	if not touch_pts.has(event.index):
		return
	if touch_pts.size() != 2 or Modal.active != null:
		touch_pts[event.index] = event.position
		return
	var other_i: int = -1
	for i in touch_pts:
		if i != event.index:
			other_i = i
	var other: Vector2 = touch_pts[other_i]
	var d_old: float = (touch_pts[event.index] as Vector2).distance_to(other)
	var d_new := event.position.distance_to(other)
	touch_pts[event.index] = event.position
	if d_old < 8.0 or d_new < 8.0:
		return   # fingers nearly on top of each other — the ratio would explode
	GameState.set_zoom(GameState.zoom_scale * pow(d_new / d_old, Tune.pinch_sens),
			(event.position + other) / 2.0)

func _on_mouse_move(event: InputEventMouseMotion) -> void:
	# stretch mode canvas_items keeps event positions in 960x540 design space
	GameState.mouse_x = clampf(event.position.x / 960.0, 0.0, 1.0)
	GameState.mouse_y = clampf(event.position.y / 540.0, 0.0, 1.0)
	GameState.mouse_px = GameState.mouse_x * 960.0
	GameState.mouse_py = GameState.mouse_y * 540.0
	if pinch_active():
		return   # two fingers down = pinch zoom, never a draw/drag
	if UI.pan_drag != null:   # right-click camera drag: the world follows the cursor
		var s := GameState.current_scale()
		TrackEditor.pan_to(GameState.cam_x - (GameState.mouse_px - UI.pan_drag.x) / s,
				GameState.cam_y - (GameState.mouse_py - UI.pan_drag.y) / s)
		UI.pan_drag = {"x": GameState.mouse_px, "y": GameState.mouse_py}
		return
	if UI.dragging_scrollbar != null:
		UI.editor_scrollbar_drag(GameState.mouse_px, GameState.mouse_py)
		return
	if UI.dragging_slider != null:
		UI.apply_slider_at(UI.dragging_slider, GameState.mouse_px)
		return
	if GameState.state == "edit" and Modal.active == null:
		TrackEditor.tool_move(GameState.mouse_px, GameState.mouse_py)

func _on_mouse_down(event: InputEventMouseButton) -> void:
	Sfx.init_audio()
	var px := GameState.mouse_px
	var py := GameState.mouse_py
	# right button: camera pan drag in edit mode, ignored everywhere else
	if event.button_index == MOUSE_BUTTON_RIGHT:
		if GameState.state == "edit" and Modal.active == null:
			UI.pan_drag = {"x": px, "y": py}
		return
	if event.button_index != MOUSE_BUTTON_LEFT:
		return   # middle/back/forward buttons do nothing
	if Modal.active != null:   # popup owns all clicks
		UI.handle_ui_click(px, py)
		return
	var zb = UI.hit_button(UI.zoom_ui_buttons, px, py)
	if zb != null:
		if zb.action == "zoomIn":
			GameState.zoom_in()
		else:
			GameState.zoom_out()
		return
	if GameState.state == "paused":
		if UI.handle_ui_click(px, py):
			return
		var psl = UI.hit_slider(UI.pause_sliders, px, py)
		if psl != null:
			UI.dragging_slider = psl
			UI.apply_slider_at(psl, px)
		return
	if GameState.state == "edit":
		if UI.handle_ui_click(px, py):
			return
		var sl = UI.hit_slider(UI.editor_sliders, px, py)
		if sl != null:
			UI.dragging_slider = sl
			UI.apply_slider_at(sl, px)
			return
		if UI.editor_scrollbar_down(px, py):
			return
		TrackEditor.tool_down(px, py)
		return
	# the little pencil button (top-left) during play states
	if UI.handle_ui_click(px, py):
		return
	# first click off the title screen just wakes the bike up (idle at the
	# start line) — the NEXT click actually sets off, so the player gets
	# their bearings before anything moves
	if GameState.state == "menu":
		GameState.state = "ready"
		return
	if GameState.state == "ready":
		GameState.state = "riding"
		return
	if GameState.state == "finished":
		restart()
		return
	# (clicks during the ride used to shift gears — manual shifting was
	# retired 2026-07-13, the always-on automatic handles the gearbox)

func _on_mouse_up() -> void:
	# a finished GARAGE drag persists the build (saving on release, not per
	# drag-frame — sliders fire their setters continuously while held)
	if UI.dragging_slider != null and GameState.state == "paused" \
			and GameState.pause_tab == "garage":
		Tune.save_bike()
	UI.dragging_slider = null
	UI.dragging_scrollbar = null
	UI.pan_drag = null
	if GameState.state == "edit":
		TrackEditor.pointer_up()

func _on_wheel(event: InputEventMouseButton) -> void:
	# in edit mode the wheel/trackpad pans the camera on BOTH axes. Zoom
	# lives on the - / = keys and the on-screen buttons, so the wheel is
	# free to be a pure pan control.
	if GameState.state != "edit":
		return
	var amt := WHEEL_PAN_PX * (event.factor if event.factor > 0.0 else 1.0) * TrackEditor.EDIT_TRACKPAD_PAN_SCALE
	var dx := 0.0
	var dy := 0.0
	match event.button_index:
		MOUSE_BUTTON_WHEEL_UP: dy = -amt
		MOUSE_BUTTON_WHEEL_DOWN: dy = amt
		MOUSE_BUTTON_WHEEL_LEFT: dx = -amt
		MOUSE_BUTTON_WHEEL_RIGHT: dx = amt
	TrackEditor.pan_to(GameState.cam_x + dx, GameState.cam_y + dy)

func _on_key_down(event: InputEventKey) -> void:
	var k := event.keycode
	# ---- a modal popup owns the keyboard: ESC = last button (cancel),
	# ENTER = confirm, and with an input field, typing edits the name
	if Modal.active != null:
		var m: Dictionary = Modal.active
		if k == KEY_ESCAPE:
			m.buttons[m.buttons.size() - 1].fn.call()
			return
		if k == KEY_ENTER or k == KEY_KP_ENTER:
			if m.get("on_enter") != null:
				m.on_enter.call()
			else:
				m.buttons[0].fn.call()
			return
		if m.get("input") != null:
			if k == KEY_BACKSPACE:
				m.input.value = m.input.value.substr(0, m.input.value.length() - 1)
			elif event.unicode > 0 and m.input.value.length() < 24:
				var ch := char(event.unicode).to_upper()
				if ch.length() == 1 and "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -_'!?.".contains(ch):
					m.input.value += ch
		return
	# ---- zoom: - / = in every state (the wheel pans the editor)
	if k == KEY_MINUS or k == KEY_UNDERSCORE:
		GameState.zoom_out()
		return
	if k == KEY_EQUAL or k == KEY_PLUS:
		GameState.zoom_in()
		return
	# ---- edit mode has its own keymap
	if GameState.state == "edit":
		if k == KEY_ESCAPE or k == KEY_R or k == KEY_TAB:
			# ESC with a half-placed tunnel path abandons the path first;
			# a second ESC (or R / TAB any time) leaves the editor
			if k == KEY_ESCAPE and TrackEditor.tunnel_in_progress():
				TrackEditor.tunnel_cancel()
			else:
				TrackEditor.exit_edit_mode()
		elif k == KEY_B:
			TrackEditor.set_tool("draw")
		elif k == KEY_S:
			TrackEditor.set_tool("smooth")
		elif k == KEY_E:
			TrackEditor.set_tool("erase")
		elif k == KEY_V:
			TrackEditor.set_tool("void")
		elif k == KEY_P:
			TrackEditor.set_tool("platform")
		elif k == KEY_T:
			TrackEditor.set_tool("tunnel")
		elif k == KEY_M:
			TrackEditor.set_tool("mine")
		elif k == KEY_J:
			TrackEditor.set_tool("tramp")   # J for JUMP pad (T was taken by tunnels)
		elif k == KEY_Z:
			TrackEditor.undo()   # plain Z or Ctrl/Cmd+Z
		elif k == KEY_DELETE or k == KEY_BACKSPACE:
			TrackEditor.open_clear_confirm()
		# test-run scrubber transport (when a run is captured): SPACE
		# play/pause, arrows step a frame (shift = 10) — pausing on a frame
		# is what branches the trajectory sims
		elif k == KEY_SPACE:
			TrackEditor.test_toggle_play()
		elif k == KEY_LEFT:
			TrackEditor.test_step_frames(-10 if Input.is_key_pressed(KEY_SHIFT) else -1)
		elif k == KEY_RIGHT:
			TrackEditor.test_step_frames(10 if Input.is_key_pressed(KEY_SHIFT) else 1)
		return
	if k == KEY_TAB and GameState.state != "paused":
		TrackEditor.enter_edit_mode()
		return
	# ESC toggles pause everywhere outside edit mode (edit mode's own keymap
	# above uses ESC to leave the editor; a modal owns it while open)
	if k == KEY_ESCAPE:
		if GameState.state == "paused":
			GameState.state = GameState.prev_state
		else:
			GameState.prev_state = GameState.state
			GameState.pause_tab = "root"
			GameState.state = "paused"
		return
	# G — the GARAGE (bike customization): jumps straight onto the pause
	# menu's garage tab from any non-edit state, or flips an open pause
	# menu onto it. ESC backs out, same as any pause screen.
	if k == KEY_G:
		if GameState.state == "paused":
			GameState.pause_tab = "garage"
		else:
			GameState.prev_state = GameState.state
			GameState.pause_tab = "garage"
			GameState.state = "paused"
		return
	# SPACE is the HOP button (pause moved to ESC): a small jump whenever
	# the bike is under control and has a wheel on something ("gone" = no
	# bike to hop — it's mid-vaporization)
	if k == KEY_SPACE:
		if GameState.state == "riding" and GameState.crash_phase != "tumble" \
				and GameState.crash_phase != "gone":
			bike.hop()
		return
	if GameState.state == "paused":
		return   # that screen uses clicks only
	if k == KEY_W and GameState.state == "ready":
		# W still starts the race (it used to be "enter first gear" —
		# manual shifting retired 2026-07-13, the automatic shifts now)
		GameState.state = "riding"
	if k == KEY_R and GameState.state != "menu":
		restart()

# ------------------------------------------------------------------
# MAIN LOOP — physics runs at a fixed 120 Hz for stable jumps
# ------------------------------------------------------------------
func _process(delta: float) -> void:
	var dt := minf(delta, 0.25)

	# the HUD toast fades on real time, whatever the game state
	if GameState.toast_t > 0.0:
		GameState.toast_t = maxf(0.0, GameState.toast_t - dt)

	# a frame slower than ~2 vsync intervals is a visible hitch — log it so
	# hitches can be correlated with crashes and [diag] chunk messages
	if DEBUG_DIAG and delta > 0.03:
		print("[diag] slow frame %.0f ms  t=%d ms  state=%s  bike_x=%.0f" % [
				delta * 1000.0, Time.get_ticks_msec(), GameState.state,
				bike.mid_x() if bike != null else -1.0])

	if GameState.state == "edit":
		TrackEditor.tick(dt)

	if GameState.state == "riding":
		if not GhostRec.active:
			GhostRec.start()   # every run gets recorded (restart/edit stop it)
		if GameState.crash_phase == "tumble":
			# no control while eating dirt (blink phase is fully controllable)
			bike.throttle = 0.0
			bike.brake = 0.0
			bike.air_pitch = 0.0
			bike.wheelie_pump = 0.0
			bike.drop_input = false
			prev_mouse_y = -1.0
		else:
			apply_mouse()
			track_wiggle(dt)           # wheelie balance reads mouse WIGGLE rate
			Tune.auto_shift_tick(dt)   # the automatic is always on
			# hold S = drop through the one-way platform under the wheels
			# (polled, not keydown — it's a hold, like brake, not a tap like
			# SPACE-hop; S is free while riding, the editor's S-for-smooth
			# lives behind the edit-mode keymap)
			bike.drop_input = Input.is_key_pressed(KEY_S)
			# HOLD-S AUTO-LEVEL (2026-07-20 playtest feedback): dropping
			# through a platform at full throttle means the mouse is at the
			# TOP of the screen — which in the air is also full nose-up
			# pitch, so the fall pulled the bike over backwards and leveling
			# out meant giving up throttle. While S is held AND the bike is
			# airborne, pitch input reads neutral instead: the hands-off
			# flight-path assist (the tuned settle that makes ordinary jumps
			# feel right) levels the bike along its arc while the throttle
			# stays pinned. Grounded feel is untouched (front-lightening,
			# wheelie balance — the airborne gate below). And because an
			# armed drop persists on its own (bike.drop_ignore is geometric,
			# not S-held), TAPPING S still gives a manual-pitch drop for
			# anyone who wants to throw a flip on the way down:
			#   hold S = committed, auto-leveled descent
			#   tap S  = drop through, keep full pitch control
			if bike.drop_input and not bike.rear.contact and not bike.front.contact:
				bike.air_pitch = 0.0
		acc += dt
		while acc > DT:
			if GameState.crash_phase == "gone":
				# vaporized by a mine: the bike neither moves nor collides
				# during the gone-beat — the clock and the run recording
				# still advance (the pause is part of the run)
				GameState.time += DT
				GhostRec.tick(bike)
				acc -= DT
				continue
			bike.snapshot()
			bike.step(DT)
			if GameState.crash_phase == "tumble":
				# scrub speed while tumbling along the ground
				for w in [bike.rear, bike.front]:
					if w.contact:
						w.vx *= (1.0 - 2.5 * DT)
						w.vy *= (1.0 - 2.5 * DT)
				bike.chassis.vx *= (1.0 - 1.5 * DT)
				bike.chassis.ang_vel *= (1.0 - 1.5 * DT)
			# MINES (2026-07-20): a wheel touching a mine's trigger circle
			# is an ARCADE KILL, not a sim crash (user direction, same-day
			# playtest): dirt explosion at the mine, NO tumble, NO "CRASH!"
			# banner. Round 3 pacing (same-day tweak): the rider is simply
			# GONE for mine_respawn_delay — hidden, frozen, the camera
			# holding on the boom — and then DROPS IN from mine_drop_h
			# above the respawn spot, landing with a suspension squish. A
			# reset with a beat of impact, not a teleport. The "gone" and
			# "blink" phases both gate this check, so the respawned bike
			# is mine-proof until the blink ends — no crash loops. Checked
			# per 120 Hz step (not per frame) so a top-speed pass can't
			# skip over one between checks.
			if GameState.crash_phase == "none":
				var hit_m = Track.mine_hit_bike(bike)
				if hit_m != null:
					world.spawn_explosion(float(hit_m.x), float(hit_m.y))
					Sfx.boom()
					# the blast consumes the mine: gone for the rest of the
					# run (render, trigger and respawn-repel all skip it);
					# restart / edit / track load bring it back
					Track.detonated.push_back(hit_m)
					if DEBUG_DIAG:
						print("[diag] MINE boom t=%d ms  x=%.1f  vx=%.0f vy=%.0f" % [
								Time.get_ticks_msec(), bike.mid_x(), bike.vx(), bike.vy()])
					# pick the respawn NOW (terrain can't change mid-ride;
					# the landing happens after the gone-beat)
					boom_spot = Track.respawn_spot(
							clampf(bike.mid_x(), Track.start_x, Track.track_len - 100.0),
							bike.mid_y(), 60.0)
					GameState.crash_phase = "gone"
					GameState.crash_t = 0.0
			GameState.time += DT
			GhostRec.tick(bike)   # crashes included — the ghost eats dirt too
			acc -= DT
		GameState.render_alpha = clampf(acc / DT, 0.0, 1.0)
		# crash lifecycle: detect -> quick tumble (0.35s) -> respawn INSTANTLY
		# back in control (1st gear); a short blink is just visual feedback
		if GameState.crash_phase == "none" and bike.crash_check():
			if DEBUG_DIAG:
				# full forensics: was this a legitimate 126°+ divergence, or
				# did the ground angle read garbage? (same math as crash_check)
				var ga := atan(Track.slope_at(bike.mid_x()))
				var ad := bike.angle() - ga
				ad = atan2(sin(ad), cos(ad))
				print("[diag] CRASH t=%d ms  x=%.1f  angle=%.3f  ground=%.3f  diff=%.3f  rear=%s front=%s  vx=%.0f vy=%.0f  elev(x)=%.2f" % [
						Time.get_ticks_msec(), bike.mid_x(), bike.angle(), ga, ad,
						str(bike.rear.contact), str(bike.front.contact),
						bike.vx(), bike.vy(), Track.elev_at(bike.mid_x())])
				# tunnel forensics: where each wheel stands relative to any
				# claiming tunnel and to the ground surface — the readout
				# that separates "honest steep-face crash" from "a surface
				# grabbed something it shouldn't own"
				for wpair in [["rear", bike.rear], ["front", bike.front]]:
					var dw: Dictionary = wpair[1]
					var dtn = Track.tunnel_at(dw.x, dw.y)
					var floor_dy := 0.0
					if dtn != null:
						floor_dy = Track.tunnel_floor_y(dtn, dw.x) - dw.y
					print("[diag]   %s: tun_flag=%s claimed=%s floor_dy=%.1f surf_dy=%.1f plat=%s cliff=%s n=(%.2f,%.2f)" % [
							wpair[0], str(dw.tun), str(dtn != null), floor_dy,
							Track.ground_y_at(dw.x) - dw.y, str(dw.plat), str(dw.cliff),
							dw.nx, dw.ny])
			GameState.crash_phase = "tumble"
			GameState.crash_t = 0.0
			Sfx.crash()
			# blow the bike apart: flying parts + a dirt kick at the wreck,
			# anchored to the lower wheel so the dust erupts off the ground
			# (world_draw hides the intact bike for the tumble beat)
			world.spawn_bike_debris(bike)
			world.spawn_crash_dust(bike.mid_x(), maxf(float(bike.rear.y), float(bike.front.y)))
		elif GameState.crash_phase != "none":
			GameState.crash_t += dt
			# mine kill, phase 2: the gone-beat is over — drop the bike in
			# from above the chosen respawn spot; it falls ~0.38 s and
			# lands with a suspension squish, blinking and controllable
			# the whole way down
			if GameState.crash_phase == "gone" and GameState.crash_t > Tune.mine_respawn_delay:
				bike.place_at(boom_spot.x, boom_spot.pl, boom_spot.tn)
				bike.lift(Tune.mine_drop_h)
				GameState.crash_phase = "blink"
				GameState.crash_t = 0.0
			if GameState.crash_phase == "tumble" and GameState.crash_t > 0.35:
				# respawn on the nearest LANDABLE surface — a crash on a
				# platform respawns on the platform, and a crash next to a
				# void must not respawn the bike over the hole it made
				var spot := Track.respawn_spot(
						clampf(bike.mid_x(), Track.start_x, Track.track_len - 100.0),
						bike.mid_y(), 60.0)
				bike.place_at(spot.x, spot.pl, spot.tn)
				GameState.crash_phase = "blink"
				GameState.crash_t = 0.0
			if GameState.crash_phase == "blink" and GameState.crash_t > 0.7:
				GameState.crash_phase = "none"
		# ---- flip bonus (the nephew rule): full mid-air rotations bank
		# STYLE BOOST — style makes the bike faster — but only once the
		# landing survives the settle window. The window is WALL TIME from
		# the latest banking, contact-blind: suspension bounce keeps the
		# wheels micro-airborne for frames after any hard landing, so a
		# "keep a wheel down" timer never fills on dirt (that bug shipped
		# briefly — flips banked forever and never paid). Only an actual
		# tumble inside the window voids them; the hard resets (void fall,
		# stuck, respawn) void them through place_at zeroing pending_flips.
		if bike.pending_flips > 0:
			if GameState.crash_phase == "tumble":
				bike.pending_flips = 0   # crash-landed: style pays nothing
				flip_wait = 0.0
			else:
				if bike.pending_flips > flips_seen:
					flip_wait = 0.0      # fresh flips banked: the buffer restarts
					if DEBUG_DIAG:
						print("[diag] flips banked -> x%d  t=%d ms" % [
								bike.pending_flips, Time.get_ticks_msec()])
				flip_wait += dt
				if flip_wait >= Tune.FLIP_SETTLE:
					pay_flip_bonus()
		else:
			flip_wait = 0.0
		flips_seen = bike.pending_flips
		# ---- wheelie bonus: same settle contract as flips — a banked
		# wheelie pays once the ride survives the window; a tumble inside
		# it (e.g. the loop-out that ended the wheelie) voids the style
		if bike.pending_wheelie > 0.0:
			if GameState.crash_phase == "tumble":
				bike.pending_wheelie = 0.0
				wheelie_wait = 0.0
			else:
				if bike.pending_wheelie > wheelie_seen:
					wheelie_wait = 0.0   # fresh bank: the buffer restarts
				wheelie_wait += dt
				if wheelie_wait >= Tune.FLIP_SETTLE:
					pay_wheelie_bonus()
		else:
			wheelie_wait = 0.0
		wheelie_seen = bike.pending_wheelie
		if bike.mid_x() >= Track.finish_x:
			if GameState.lap < Track.track_laps:
				# more laps to go: stitch back to the start pad and ride on
				GameState.lap += 1
				lap_stitch()
				# every mine blown last lap comes back live — a fresh lap
				# is a fresh minefield (blown mines rearm per lap, not per
				# run — user call 2026-07-20). Safe at the seam: the stitch
				# lands on the start pad, whose mine-free zone is enforced
				# at placement.
				Track.detonated = []
				# a flip paid right at the seam owns the toast — the lap
				# counter in the HUD still tells the lap story
				if GameState.toast_t < 0.7:
					GameState.toast_msg = "LAP %d/%d" % [GameState.lap, Track.track_laps]
					GameState.toast_t = 1.4
			else:
				# flips still settling at the line still pay out — the boost
				# can't help a finished run, but the toast celebrates the
				# style (crossing the finish upright IS the landing sticking)
				if bike.pending_flips > 0 and GameState.crash_phase != "tumble":
					pay_flip_bonus()
				# same for wheelies — including one still rolling ACROSS the
				# line: crossing the finish on the back wheel is the coolest
				# possible way to end it, so it banks right here
				if bike.wheelie_active and bike.wheelie_dist >= Tune.WHEELIE_MIN_DIST:
					bike.pending_wheelie += bike.wheelie_dist * Tune.WHEELIE_BOOST_PER_PX
					bike.wheelie_active = false
					bike.wheelie_dist = 0.0
				if bike.pending_wheelie > 0.0 and GameState.crash_phase != "tumble":
					pay_wheelie_bonus()
				GameState.state = "finished"
				var run = GhostRec.finish_run()   # grab the recording before anything resets it
				if GameState.best == null or GameState.time < GameState.best:
					GameState.new_best = true
					GameState.best = GameState.time
					GameState.ghost = run          # the new best's run becomes the ghost
					TrackLib.persist_best_time()   # lands on the current track's own record
		# fell into a void: the kill depth ends the run like a crash —
		# straight to a blink respawn on the nearest real ground (no tumble;
		# there's nothing down there to tumble against)
		if bike.mid_y() > Track.kill_y_at(bike.mid_x()) and GameState.crash_phase != "blink":
			Sfx.crash()
			var vspot := Track.respawn_spot(
					clampf(bike.mid_x(), Track.start_x, Track.track_len - 100.0),
					bike.mid_y(), 60.0)
			bike.place_at(vspot.x, vspot.pl, vspot.tn)
			GameState.crash_phase = "blink"
			GameState.crash_t = 0.0
		# stuck auto-reset: full throttle but going nowhere for a sustained
		# stretch — wedged in a crack, nosed into a wall, high-centered on a
		# lip. Same blink respawn as a void fall. Not farmable: respawn_spot
		# never moves the bike down-track, and the stationary wait is always
		# slower than riding (the early-2000s NFS reset exploit needed
		# forward respawns to work).
		if GameState.crash_phase == "none" and bike.throttle > Tune.STUCK_THROTTLE \
				and Vector2(bike.vx(), bike.vy()).length() < Tune.STUCK_SPEED:
			stuck_t += dt
			if stuck_t >= Tune.STUCK_TIME:
				stuck_t = 0.0
				Sfx.crash()
				var sspot := Track.respawn_spot(
						clampf(bike.mid_x(), Track.start_x, Track.track_len - 100.0),
						bike.mid_y(), 60.0)
				bike.place_at(sspot.x, sspot.pl, sspot.tn)
				GameState.crash_phase = "blink"
				GameState.crash_t = 0.0
				GameState.toast_msg = "STUCK — AUTO RESET"
				GameState.toast_t = 1.4
		else:
			stuck_t = 0.0
		# safety net: left the world in a non-finite way somehow
		if not is_finite(bike.mid_y()):
			restart()

	# camera: leads the bike a little so you can see what's coming.
	# In edit mode the camera belongs to the player, not the bike.
	# Every feel knob lives in tune.gd (the cam_* block).
	if GameState.state != "edit":
		var bx := lerpf(bike.prev.x, bike.mid_x(), GameState.render_alpha)
		var by := lerpf(bike.prev.y, bike.mid_y(), GameState.render_alpha)
		var vw := GameState.visible_w()
		var z := vw / 960.0   # design px -> world px at the current zoom
		# seamless laps: a multi-lap world is a cylinder — echo copies of the
		# course are drawn past both seams (terrain_render), so the camera is
		# free to follow the bike right off either end of the map. Single-lap
		# tracks keep the classic edge clamps.
		var cam_lo := 0.0
		var cam_hi := maxf(0.0, Track.track_len - vw)
		if Track.track_laps > 1:
			cam_lo = -INF
			cam_hi = INF
		var tx := clampf(bx + bike.vx() * Tune.cam_lead_x - Tune.cam_offset_x * z, cam_lo, cam_hi)
		GameState.cam_x += (tx - GameState.cam_x) * minf(1.0, dt * Tune.cam_follow_x)
		# cam_y bounds match the editor's expanded vertical play space
		var ty := clampf(by + bike.vy() * Tune.cam_lead_y - Tune.cam_offset_y * z,
				TrackEditor.edit_cam_y_min(), TrackEditor.edit_cam_y_max())
		GameState.cam_y += (ty - GameState.cam_y) * minf(1.0, dt * Tune.cam_follow_y)
		# HARD EDGE GUARD (2026-07-19): the eases above are feel, this is
		# law. A fast descent at close zoom used to outrun the y-ease and
		# carry the bike clean off the bottom of the screen — now, whatever
		# the smoothing is doing, the camera gets dragged just far enough
		# that the bike stays inside the cam_edge_* margins. The world
		# bounds are re-applied LAST, so the guard never exposes off-track
		# space that a clamp above was hiding (at the map's edges the world
		# wins, exactly like it always has).
		var sc := GameState.current_scale()
		GameState.cam_x = clampf(GameState.cam_x,
				bx - (960.0 - Tune.cam_edge_x) / sc, bx - Tune.cam_edge_x / sc)
		GameState.cam_y = clampf(GameState.cam_y,
				by - (540.0 - Tune.cam_edge_bottom) / sc, by - Tune.cam_edge_top / sc)
		GameState.cam_x = clampf(GameState.cam_x, cam_lo, cam_hi)
		GameState.cam_y = clampf(GameState.cam_y,
				TrackEditor.edit_cam_y_min(), TrackEditor.edit_cam_y_max())
		# VERTICAL GLUE: keep the sky's vertical anchor pinned to the start-pad
		# framing. While the bike sits on the pad ("ready") the follow-cam has
		# already settled cam_y to the start framing (the hard edge guard above
		# snaps it there even after a descended run), so we track it; the moment
		# the player clicks into "riding" we stop, freezing the anchor at that
		# start value. The background then holds this y for the whole ride — no
		# lap-over-lap drift — while horizontal parallax keeps gliding.
		if GameState.state == "ready":
			GameState.sky_anchor_y = GameState.cam_y + GameState.sky_off_y

	if GameState.state == "edit":
		Sfx.silence(0.25)        # engine gently dies down
	elif GameState.state == "paused":
		Sfx.silence()
	elif GameState.state == "finished":
		Sfx.silence(0.4)         # fade out across the finish line
	else:
		Sfx.update_engine(bike.revs, bike.throttle if GameState.state == "riding" else 0.0)

	# kicked-up dirt keeps flying and settling in every live state (spawning
	# is gated to riding inside dirt_tick); pausing freezes it mid-air
	if GameState.state != "paused":
		world.dirt_tick(dt)

	_update_cursor()
	sky.queue_redraw()
	world.queue_redraw()
	ui_layer.queue_redraw()

# banked flips pay out as STYLE BOOST (2026-07-17 — this replaced the time
# bonus: subtracting from the clock yanked the clock-indexed ghost replay
# backwards at every payout, and made position-vs-ghost lie about the race.
# Now the clock is pure riding time and style pays SPEED — the reward shows
# up as position on track, which a ghost race reads perfectly). Callers
# decide WHEN a landing counts as stuck (settle window / finish line).
func pay_flip_bonus() -> void:
	# exponential combo payout: flip k of the combo is worth
	# FLIP_BOOST * FLIP_MULT^(k-1) seconds of boost, so the total is the
	# geometric sum FLIP_BOOST * (MULT^n - 1)/(MULT - 1) — a double flip
	# beats two singles. FLIP_MULT at 1.0 degenerates to linear pay.
	var n: int = bike.pending_flips
	var seconds: float
	if is_equal_approx(Tune.FLIP_MULT, 1.0):
		seconds = Tune.FLIP_BOOST * n
	else:
		seconds = Tune.FLIP_BOOST * (pow(Tune.FLIP_MULT, n) - 1.0) / (Tune.FLIP_MULT - 1.0)
	bike.boost_t = minf(Tune.BOOST_MAX, bike.boost_t + seconds)
	var label := "FLIP!" if n == 1 else "FLIP x%d!" % n
	GameState.toast_msg = label + "  BOOST +%.1fs" % seconds
	GameState.toast_t = 1.4
	if DEBUG_DIAG:
		print("[diag] flips PAID x%d  boost +%.1fs (tank %.1fs)  t=%d ms" % [
				n, seconds, bike.boost_t, Time.get_ticks_msec()])
	bike.pending_flips = 0
	flip_wait = 0.0

# banked wheelie bonus pays out: distance on the back wheel becomes boost
# in the tank (same settle contract as flips — callers decide when)
func pay_wheelie_bonus() -> void:
	var seconds: float = bike.pending_wheelie
	bike.boost_t = minf(Tune.BOOST_MAX, bike.boost_t + seconds)
	GameState.toast_msg = "WHEELIE!  BOOST +%.1fs" % seconds
	GameState.toast_t = 1.4
	if DEBUG_DIAG:
		print("[diag] wheelie PAID  boost +%.2fs (tank %.1fs)  t=%d ms" % [
				seconds, bike.boost_t, Time.get_ticks_msec()])
	bike.pending_wheelie = 0.0
	wheelie_wait = 0.0

# LAP STITCHING: crossing the flag with laps still to go teleports the
# bike back RELATIVE TO THE PADS (the start/finish platform contract in
# track.gd anticipated exactly this): x shifts by the flag-to-start-line
# distance, y by the height difference between the two pads' surfaces —
# speed, angle, suspension state, even mid-air-ness carry across the seam
# untouched, and the overshoot past the flag is preserved so lap timing
# stays fair. The camera shifts by the same delta — and because the world
# past each seam is a translated ECHO of the course (terrain_render), the
# pixels on screen before and after the teleport are identical: the track
# just keeps coming. The ghost records absolute poses, so a replayed ghost
# jumps back at the same seam (one 1/30s interpolated frame streaks —
# invisible at speed).
func lap_stitch() -> void:
	var dx := Track.finish_x - Track.start_x
	var dy := Track.ground_y_at(Track.start_x) - Track.ground_y_at(Track.finish_x)
	for b in [bike.chassis, bike.rear, bike.front]:
		b.x -= dx
		b.y += dy
	bike.prev.x -= dx
	bike.prev.y += dy
	bike.prev.rx -= dx
	bike.prev.ry += dy
	bike.prev.fx -= dx
	bike.prev.fy += dy
	GameState.cam_x -= dx   # unclamped — the echo behind the start line is there to look at
	GameState.cam_y += dy
	# the sky must not feel the teleport: absorb the jump into the parallax
	# offsets so cam + sky_off is continuous and every layer glides on
	GameState.sky_off_x += dx
	GameState.sky_off_y -= dy

# port of the JS canvas.style.cursor logic: grabbing while right-drag
# panning, a pointer over any button/slider, the hidden-cursor pen dot in
# edit mode, and a crosshair everywhere else
func _update_cursor() -> void:
	if UI.pan_drag != null:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		Input.set_default_cursor_shape(Input.CURSOR_DRAG)
		return
	var over_ui: bool = UI.dragging_slider != null \
		or UI.point_over_ui(GameState.mouse_px, GameState.mouse_py)
	if over_ui:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		Input.set_default_cursor_shape(Input.CURSOR_POINTING_HAND)
	elif GameState.state == "edit" and Modal.active == null:
		Input.mouse_mode = Input.MOUSE_MODE_HIDDEN   # the drawn pen dot takes over
	else:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		Input.set_default_cursor_shape(Input.CURSOR_CROSS)

# ------------------------------------------------------------------
# EXPORT / IMPORT file dialogs (replaces the browser download/upload)
# ------------------------------------------------------------------
func show_export_dialog(rec: Dictionary) -> void:
	pending_export_rec = rec
	var base: String = rec.name.to_lower()
	var kebab := ""
	for i in base.length():
		var c := base[i]
		if "abcdefghijklmnopqrstuvwxyz0123456789".contains(c):
			kebab += c
		elif not kebab.ends_with("-"):
			kebab += "-"
	kebab = kebab.trim_prefix("-").trim_suffix("-")
	if kebab.is_empty():
		kebab = "track"
	export_dialog.current_file = kebab + ".dirtbike.json"
	export_dialog.popup_centered_ratio(0.7)

func _on_export_file_selected(path: String) -> void:
	if pending_export_rec != null:
		TrackLib.export_record_to_path(pending_export_rec, path)
	pending_export_rec = null

func show_import_dialog() -> void:
	import_dialog.popup_centered_ratio(0.7)

func _on_import_file_selected(path: String) -> void:
	TrackLib.import_from_path(path)
