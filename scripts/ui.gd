# =========================================================================
# UI PLUMBING — shared clickable-button / slider state for menus + editor,
# the edit-mode scrollbars, and the click dispatcher. Direct port of the
# JS uiButtons/uiSlider/hitButton/pointOverUI/handleUIClick section.
# Drawing happens in ui_draw.gd; this holds state + geometry + hit tests.
# =========================================================================
extends Node

var tracks_page := 0             # TRACKS screen pagination (JS TracksUI.page)
const TRACKS_PER_PAGE := 6

var ui_buttons: Array = []       # rebuilt every frame by the currently-drawn screen
var zoom_ui_buttons: Array = []  # the +/- zoom buttons — always present, in every state
var editor_sliders: Array = []   # rebuilt every frame while in the editor
var pause_sliders: Array = []    # rebuilt every frame on the pause root (pitch sensitivity)
var dragging_slider = null       # the slider currently being dragged, if any
var dragging_scrollbar = null    # {axis:'h'|'v', grab} while a scrollbar thumb is held
var pan_drag = null              # {x, y} last mouse px during a right-click camera drag

func ui_button(x: float, y: float, w: float, h: float, label: String, action: String, font_size := 16) -> Dictionary:
	return {"x": x, "y": y, "w": w, "h": h, "label": label, "action": action, "font_size": font_size}

func hit_button(list: Array, px: float, py: float):
	for b in list:
		if px >= b.x and px <= b.x + b.w and py >= b.y and py <= b.y + b.h:
			return b
	return null

# bottom-right corner, out of the way of any toolbar
const ZOOM_BTN_W := 22.0
const ZOOM_BTN_H := 20.0
const ZOOM_MARGIN := 10.0

func build_zoom_buttons() -> Array:
	var plus_x := 960.0 - ZOOM_MARGIN - ZOOM_BTN_W
	var minus_x := plus_x - ZOOM_BTN_W - 4.0
	var y := 540.0 - ZOOM_MARGIN - ZOOM_BTN_H
	return [
		ui_button(minus_x, y, ZOOM_BTN_W, ZOOM_BTN_H, "−", "zoomOut", 13),
		ui_button(plus_x, y, ZOOM_BTN_W, ZOOM_BTN_H, "+", "zoomIn", 13)
	]

# a horizontal 0..1 slider — getter/setter are Callables over whatever value
# it controls. (Keys named getter/setter because .get/.set collide with
# built-in Dictionary methods.)
func ui_slider(x: float, y: float, w: float, h: float, label: String, getter: Callable, setter: Callable) -> Dictionary:
	return {"x": x, "y": y, "w": w, "h": h, "label": label, "getter": getter, "setter": setter}

func hit_slider(list: Array, px: float, py: float):
	for s in list:
		if px >= s.x and px <= s.x + s.w and py >= s.y and py <= s.y + s.h:
			return s
	return null

# true when (px, py) sits over any currently-visible button or slider —
# used to swap the pen dot for a normal pointer cursor, and vice versa.
func point_over_ui(px: float, py: float) -> bool:
	if hit_button(ui_buttons, px, py) != null or hit_button(zoom_ui_buttons, px, py) != null:
		return true
	if GameState.state == "paused":
		return hit_slider(pause_sliders, px, py) != null
	if GameState.state != "edit":
		return false
	if hit_slider(editor_sliders, px, py) != null:
		return true
	var g := editor_scrollbar_geom()
	return in_sbar(px, py, g.h) or in_sbar(px, py, g.v)

func apply_slider_at(s: Dictionary, px: float) -> void:
	s.setter.call(clampf((px - s.x) / s.w, 0.0, 1.0))

# ---- edit-mode scrollbars: thin draggable bars, bottom + right edges ----
const SBAR_TH := 8.0
const SBAR_PAD := 6.0
const SBAR_MIN_THUMB := 24.0

# geometry recomputed on demand (zoom changes visible_w/h, which changes both
# thumb size and travel). h = horizontal/bottom (cam_x), v = vertical/right
# (cam_y); both stop short of the bottom-right corner's zoom buttons.
func editor_scrollbar_geom() -> Dictionary:
	var max_cam_x := maxf(1.0, TrackEditor.EDIT_MAX_LEN - GameState.visible_w())
	var range_y := maxf(1.0, TrackEditor.edit_cam_y_max() - TrackEditor.edit_cam_y_min())
	var h := {"x": SBAR_PAD, "y": 540.0 - SBAR_TH - 2.0, "w": 960.0 - SBAR_PAD - 76.0, "hgt": SBAR_TH}
	h.tw = maxf(SBAR_MIN_THUMB, h.w * (GameState.visible_w() / TrackEditor.EDIT_MAX_LEN))
	h.tx = h.x + (h.w - h.tw) * clampf(GameState.cam_x / max_cam_x, 0.0, 1.0)
	var v := {"x": 960.0 - SBAR_TH - 2.0, "y": SBAR_PAD, "w": SBAR_TH, "hgt": 540.0 - SBAR_PAD - 46.0}
	v.th = maxf(SBAR_MIN_THUMB, v.hgt * (GameState.visible_h() / (range_y + GameState.visible_h())))
	v.ty = v.y + (v.hgt - v.th) * clampf((GameState.cam_y - TrackEditor.edit_cam_y_min()) / range_y, 0.0, 1.0)
	return {"h": h, "v": v}

func in_sbar(px: float, py: float, r: Dictionary) -> bool:
	return px >= r.x and px <= r.x + r.w and py >= r.y and py <= r.y + r.hgt

# mousedown on a scrollbar: grab the thumb — or, on a track click, jump the
# thumb's center there — remembering where inside the thumb we grabbed so
# the camera doesn't snap. Returns true if the click was ours.
func editor_scrollbar_down(px: float, py: float) -> bool:
	var g := editor_scrollbar_geom()
	if in_sbar(px, py, g.h):
		var grab: float = (px - g.h.tx) if (px >= g.h.tx and px <= g.h.tx + g.h.tw) else g.h.tw / 2.0
		dragging_scrollbar = {"axis": "h", "grab": grab}
		editor_scrollbar_drag(px, py)
		return true
	if in_sbar(px, py, g.v):
		var grab: float = (py - g.v.ty) if (py >= g.v.ty and py <= g.v.ty + g.v.th) else g.v.th / 2.0
		dragging_scrollbar = {"axis": "v", "grab": grab}
		editor_scrollbar_drag(px, py)
		return true
	return false

func editor_scrollbar_drag(px: float, py: float) -> void:
	var g := editor_scrollbar_geom()
	if dragging_scrollbar.axis == "h":
		var t: float = clampf((px - dragging_scrollbar.grab - g.h.x) / maxf(1.0, g.h.w - g.h.tw), 0.0, 1.0)
		TrackEditor.pan_to(t * (TrackEditor.EDIT_MAX_LEN - GameState.visible_w()), GameState.cam_y)
	else:
		var t: float = clampf((py - dragging_scrollbar.grab - g.v.y) / maxf(1.0, g.v.hgt - g.v.th), 0.0, 1.0)
		TrackEditor.pan_to(GameState.cam_x, TrackEditor.edit_cam_y_min() + t * (TrackEditor.edit_cam_y_max() - TrackEditor.edit_cam_y_min()))

# only one slider is relevant at a time — whichever the active tool uses.
# Sits just below the edit toolbar on the left edge (the toolbar grew a
# button for the platform brush, then another for the tunnel tool, so the
# slider moved from y=232 to 263 to here).
# (whole option stack shifted +31 for the mine tool's 10th toolbar button,
# 2026-07-20 — then +31 again the same day for the trampoline tool's 11th;
# the toolbar now ends at y=346)
const EDITOR_SLIDER_Y := 356.0
const AUTOSMOOTH_SLIDER_Y := 428.0   # under the draw tool's AUTOSMOOTH toggle (y=404)

func build_editor_sliders() -> Array:
	if TrackEditor.active_tool == "tunnel":
		return []   # a point-placement tool — nothing to slide
	if TrackEditor.active_tool == "smooth":
		return [ui_slider(10, EDITOR_SLIDER_Y, 190, 20, "SMOOTH INTENSITY",
				func(): return TrackEditor.smooth_intensity,
				func(v): TrackEditor.smooth_intensity = v)]
	if TrackEditor.active_tool == "erase":
		return [ui_slider(10, EDITOR_SLIDER_Y, 190, 20, "ERASER SIZE",
				func(): return TrackEditor.eraser_size,
				func(v): TrackEditor.eraser_size = v)]
	if TrackEditor.active_tool == "void":
		return [ui_slider(10, EDITOR_SLIDER_Y, 190, 20, "VOID SIZE",
				func(): return TrackEditor.void_size,
				func(v): TrackEditor.void_size = v)]
	# the draw AND platform tools are both pens — they share the stabilizer
	# slider (surface-line rework: the platform tool draws a line, not a blob)
	var list := [ui_slider(10, EDITOR_SLIDER_Y, 190, 20, "PEN SMOOTH",
			func(): return TrackEditor.pen_smooth,
			func(v): TrackEditor.pen_smooth = v)]
	# the draw tool's AUTOSMOOTH intensity, shown only while its toggle is
	# on: how big a blur the release-time pass runs over the whole stroke
	if TrackEditor.active_tool == "draw" and TrackEditor.autosmooth:
		list.push_back(ui_slider(10, AUTOSMOOTH_SLIDER_Y, 190, 20, "AUTOSMOOTH",
				func(): return TrackEditor.autosmooth_strength,
				func(v): TrackEditor.autosmooth_strength = v))
	return list

# ---- test-run playbar (jump-testing rework 2026-07-19): bottom-center
# transport for the editor's captured run — rewind, play/pause, and a
# scrub slider showing time / total. Sits above the bottom help line and
# scrollbar; the slider rides the editor_sliders plumbing so dragging it
# is the same machinery as every other slider.
const TPB_H := 20.0
const TPB_BTN_W := 26.0
const TPB_SLIDER_W := 320.0
const TPB_Y := 478.0
const TPB_TOG_W := 104.0

# the overlay ON/OFF toggle — sits at the left end of the playbar row where the
# old "TEST RUN" text label used to be. Shown whenever a run is captured (even
# when the overlay is off), so it's always the way back to switching it on.
func test_toggle_button() -> Dictionary:
	var rewind_x := 480.0 - TPB_SLIDER_W / 2.0 - (TPB_BTN_W + 6.0) * 2.0
	var x := rewind_x - 8.0 - TPB_TOG_W
	var b := ui_button(x, TPB_Y, TPB_TOG_W, TPB_H,
			"TEST RUN: " + ("ON" if TrackEditor.test_show else "OFF"), "testShow", 10)
	b.active = TrackEditor.test_show
	return b

func test_playbar_buttons() -> Array:
	var x := 480.0 - TPB_SLIDER_W / 2.0 - (TPB_BTN_W + 6.0) * 2.0
	return [
		ui_button(x, TPB_Y, TPB_BTN_W, TPB_H, "|<", "testRewind", 11),
		ui_button(x + TPB_BTN_W + 6.0, TPB_Y, TPB_BTN_W, TPB_H,
				"||" if TrackEditor.test_playing else ">", "testPlay", 11)
	]

func test_scrub_slider() -> Dictionary:
	var s := ui_slider(480.0 - TPB_SLIDER_W / 2.0, TPB_Y, TPB_SLIDER_W, TPB_H, "TEST",
			func(): return TrackEditor.test_time / maxf(TrackEditor.test_dur, 0.001),
			func(v): TrackEditor.test_scrub(v * TrackEditor.test_dur))
	# shown INSTEAD of the usual "LABEL nn%" readout (see draw_slider)
	s.text = GameState.fmt_time(TrackEditor.test_time) + " / " \
			+ GameState.fmt_time(TrackEditor.test_dur)
	return s

# ---- the LAPS spin box: a −/+ pair around a value readout, parked below
# the draw tool's option stack (align toggle 380, autosmooth toggle 404,
# autosmooth slider 428) so nothing ever overlaps. Plain click steps by 1,
# shift-click by 10 (100 laps would otherwise be a lot of clicking).
# Geometry consts are shared with ui_draw's readout box.
const LAPS_Y := 454.0
const LAPS_H := 20.0
const LAPS_BTN_W := 22.0
const LAPS_BOX_X := 36.0
const LAPS_BOX_W := 42.0

func edit_laps_buttons() -> Array:
	var minus := ui_button(10, LAPS_Y, LAPS_BTN_W, LAPS_H, "−", "lapsDown", 13)
	minus.tip = "FEWER LAPS (shift-click −10)"
	var plus := ui_button(LAPS_BOX_X + LAPS_BOX_W + 4.0, LAPS_Y, LAPS_BTN_W, LAPS_H, "+", "lapsUp", 13)
	plus.tip = "MORE LAPS (shift-click +10) — laps to finish the race, max " + str(Track.MAX_LAPS)
	return [minus, plus]

func pause_buttons() -> Array:
	var list := []
	var y := 250.0
	if GameState.pause_tab == "root":
		# FPS-counter toggle, parked in the top-left of the pause overlay
		# (out of the centered button stack / slider, and away from the
		# top-right where the readout itself lives). Styled active like the
		# editor's TEST RUN toggle.
		var fps_tog := ui_button(16, 16, 128, 26,
				"SHOW FPS: " + ("ON" if GameState.show_fps else "OFF"), "toggleFps", 12)
		fps_tog.active = GameState.show_fps
		list.push_back(fps_tog)
		if GameState.prev_state != "menu":
			list.push_back(ui_button(350, y, 260, 36, "RESUME", "resume"))
			y += 46.0
		list.push_back(ui_button(350, y, 260, 36, "HOW TO PLAY", "howto"))
		y += 46.0
		list.push_back(ui_button(350, y, 260, 36, "TRACKS", "tracks"))
		y += 46.0
		list.push_back(ui_button(350, y, 260, 36, "GARAGE", "garage"))
		y += 46.0
		if GameState.using_custom_track:
			list.push_back(ui_button(350, y, 260, 36, "RESET TO DEFAULT TRACK", "resetTrack"))
	elif GameState.pause_tab == "garage":
		list.push_back(ui_button(240, 490, 220, 36, "RESET TO STOCK", "bikeReset"))
		list.push_back(ui_button(500, 490, 220, 36, "BACK", "back"))
	else:
		list.push_back(ui_button(350, 452, 260, 36, "BACK", "back"))
	return list

# ---- GARAGE (bike customization, 2026-07-20): the slider spec. Each row
# drives one Tune.BIKE_VARS knob through its BIKE_LIMITS fence; "invert"
# flips the slider's sense (BOINGINESS reads high when DAMPING is low —
# the fun end of the knob points right). fmt picks the value readout.
var GARAGE_ROWS := [
	{"key": "rearR",    "label": "REAR WHEEL SIZE",    "fmt": "px"},
	{"key": "frontR",   "label": "FRONT WHEEL SIZE",   "fmt": "px"},
	{"key": "rearArm",  "label": "REAR WHEEL REACH",   "fmt": "px"},
	{"key": "frontArm", "label": "FRONT WHEEL REACH",  "fmt": "px"},
	{"key": "rideH",    "label": "RIDE HEIGHT",        "fmt": "px"},
	{"key": "chassisM", "label": "CHASSIS WEIGHT",     "fmt": "x"},
	{"key": "suspK",    "label": "SPRING STIFFNESS",   "fmt": "pct"},
	{"key": "suspDamp", "label": "BOINGINESS",         "fmt": "pct", "invert": true},
	{"key": "rearWm",   "label": "REAR WHEEL WEIGHT",  "fmt": "x"},
	{"key": "frontWm",  "label": "FRONT WHEEL WEIGHT", "fmt": "x"},
	{"key": "powerS",   "label": "ENGINE POWER",       "fmt": "pct100"},
	{"key": "vmaxS",    "label": "TOP SPEED",          "fmt": "pct100"}
]

const GARAGE_COL_X := [40.0, 660.0]   # two slider columns; preview lives between
const GARAGE_ROW_Y0 := 168.0
const GARAGE_ROW_DY := 40.0
const GARAGE_ROWS_PER_COL := 6

# a knob's position inside its fence, 0..1 (inverted rows flipped so the
# slider's right end is always "more of the label")
func garage_norm(row: Dictionary) -> float:
	var lim: Dictionary = Tune.BIKE_LIMITS[row.key]
	var lo: float = lim.lo
	var hi: float = lim.hi
	var v: float = float(Tune.get(Tune.BIKE_VARS[row.key]))
	var t := clampf((v - lo) / (hi - lo), 0.0, 1.0)
	return 1.0 - t if row.get("invert", false) else t

func garage_set_norm(row: Dictionary, t: float) -> void:
	var lim: Dictionary = Tune.BIKE_LIMITS[row.key]
	var tt := clampf(t, 0.0, 1.0)
	if row.get("invert", false):
		tt = 1.0 - tt
	Tune.set(Tune.BIKE_VARS[row.key], lerpf(float(lim.lo), float(lim.hi), tt))
	Tune.apply_bike()   # clamp + refresh derived inertia + morph the live bike

func garage_value_text(row: Dictionary) -> String:
	var v: float = float(Tune.get(Tune.BIKE_VARS[row.key]))
	var fmt: String = row.fmt
	if fmt == "px":
		return str(roundi(v)) + "px"
	if fmt == "x":
		return "%.2f" % v
	if fmt == "pct100":
		return str(roundi(v * 100.0)) + "%"
	return str(roundi(garage_norm(row) * 100.0)) + "%"   # pct: percent of the knob's range

func build_garage_sliders() -> Array:
	var list := []
	for i in GARAGE_ROWS.size():
		var row: Dictionary = GARAGE_ROWS[i]
		var x: float = GARAGE_COL_X[0] if i < GARAGE_ROWS_PER_COL else GARAGE_COL_X[1]
		var y: float = GARAGE_ROW_Y0 + (i % GARAGE_ROWS_PER_COL) * GARAGE_ROW_DY
		# assign the lambdas to locals first (multi-expression lambdas inside
		# call literals are parser-fragile — the 2026-07-12 port lesson)
		var getter := func(): return garage_norm(row)
		var setter := func(v): garage_set_norm(row, v)
		var s := ui_slider(x, y, 260, 20, row.label, getter, setter)
		s.text = row.label + "  " + garage_value_text(row)
		list.push_back(s)
	return list

# ---- edit-mode toolbar: a compact vertical strip of icon buttons ----
const TOOL_BTN := 26.0
const TOOL_X := 10.0
const TOOL_Y0 := 10.0
const TOOL_GAP := 5.0

# one square icon button; `icon` is drawn instead of a text label, and
# `tip` shows as a hover tooltip (name + keyboard shortcut)
func icon_button(slot: int, icon: String, action: String, tip: String, active := false) -> Dictionary:
	var b := ui_button(TOOL_X, TOOL_Y0 + slot * (TOOL_BTN + TOOL_GAP), TOOL_BTN, TOOL_BTN, "", action, 10)
	b.icon = icon
	b.tip = tip
	b.active = active
	return b

func edit_toolbar_buttons() -> Array:
	return [
		icon_button(0, "x", "toolExit", "EXIT EDIT MODE (ESC or R)"),
		icon_button(1, "pencil", "toolDraw", "DRAW (B)", TrackEditor.active_tool == "draw"),
		icon_button(2, "wave", "toolSmooth", "SMOOTH (S)", TrackEditor.active_tool == "smooth"),
		icon_button(3, "eraser", "toolErase", "ERASER (E) — brush away dirt · click a highlighted tunnel to delete it", TrackEditor.active_tool == "erase"),
		icon_button(4, "void", "toolVoid", "VOID (V) — carve a full gap", TrackEditor.active_tool == "void"),
		icon_button(5, "platform", "toolPlatform", "PLATFORM (P) — draw floating one-way ground", TrackEditor.active_tool == "platform"),
		icon_button(6, "tunnel", "toolTunnel", "TUNNEL (T) — bore a path underground, click by click", TrackEditor.active_tool == "tunnel"),
		icon_button(7, "mine", "toolMine", "MINE (M) — click a hazard onto a surface · hop over it or crash", TrackEditor.active_tool == "mine"),
		icon_button(8, "tramp", "toolTramp", "TRAMPOLINE (J) — click a bounce pad onto a surface · speed in = launch out", TrackEditor.active_tool == "tramp"),
		icon_button(9, "undo", "toolUndo", "UNDO (Z)"),
		icon_button(10, "trash", "toolClear", "CLEAR (DELETE)")
	]

# the pencil + folder buttons shown during play — pencil in the same spot
# as the toolbar's top button, so toggling edit mode doesn't make the
# corner control jump
func play_edit_buttons() -> Array:
	return [
		icon_button(0, "pencil", "toggleEdit", "EDIT TRACK (TAB)"),
		icon_button(1, "folder", "openTracks", "TRACKS — SAVE & LOAD"),
		icon_button(2, "wrench", "openGarage", "GARAGE (G) — customize your bike")
	]

# handles a click against whatever button list is currently on screen
func handle_ui_click(px: float, py: float) -> bool:
	var b = hit_button(ui_buttons, px, py)
	if b == null:
		return false
	if b.get("fn") != null:   # tracks screen + modal buttons carry their own handler
		b.fn.call()
		return true
	match b.action:
		"resume":
			GameState.state = GameState.prev_state
		"howto":
			GameState.pause_tab = "howto"
		"tracks":
			GameState.pause_tab = "tracks"
			tracks_page = 0
		"garage":
			GameState.pause_tab = "garage"
		"bikeReset":
			Tune.reset_bike()
			Tune.save_bike()
		"openGarage":
			GameState.prev_state = GameState.state
			GameState.pause_tab = "garage"
			GameState.state = "paused"
		"back":
			GameState.pause_tab = "root"
		"resetTrack":
			TrackLib.request_load_track("default")
		"toggleFps":
			GameState.show_fps = not GameState.show_fps
			Tune.save_settings()
		"toggleEdit":
			TrackEditor.enter_edit_mode()
		"openTracks":
			GameState.prev_state = GameState.state
			GameState.pause_tab = "tracks"
			tracks_page = 0
			GameState.state = "paused"
		"toolExit":
			TrackEditor.exit_edit_mode()
		"toolDraw":
			TrackEditor.set_tool("draw")
		"toolSmooth":
			TrackEditor.set_tool("smooth")
		"toolErase":
			TrackEditor.set_tool("erase")
		"toolVoid":
			TrackEditor.set_tool("void")
		"toolPlatform":
			TrackEditor.set_tool("platform")
		"toolTunnel":
			TrackEditor.set_tool("tunnel")
		"toolMine":
			TrackEditor.set_tool("mine")
		"toolTramp":
			TrackEditor.set_tool("tramp")
		"toolVoidPlats":
			TrackEditor.void_affects_platforms = not TrackEditor.void_affects_platforms
		"toolAlignStart":
			TrackEditor.align_to_start = not TrackEditor.align_to_start
			if TrackEditor.align_to_start:
				TrackEditor.start_ease_now()   # the toggle acts immediately (undoable)
		"toolAutosmooth":
			TrackEditor.autosmooth = not TrackEditor.autosmooth
		"lapsDown":
			TrackEditor.set_laps(Track.track_laps - (10 if Input.is_key_pressed(KEY_SHIFT) else 1))
		"lapsUp":
			TrackEditor.set_laps(Track.track_laps + (10 if Input.is_key_pressed(KEY_SHIFT) else 1))
		"toolUndo":
			TrackEditor.undo()
		"toolClear":
			TrackEditor.open_clear_confirm()
		"testShow":
			TrackEditor.test_toggle_show()
		"testRewind":
			TrackEditor.test_scrub(0.0)
		"testPlay":
			TrackEditor.test_toggle_play()
	return true
