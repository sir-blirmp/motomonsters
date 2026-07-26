# =========================================================================
# UI RENDERING — HUD, menus, pause screens, tracks library screen, modal
# popups, and the edit-mode chrome (toolbar, tooltips, sliders, scrollbars,
# pen cursor). Direct port of the JS drawing section. Everything here is
# UNSCALED screen space (960x540) — only the world layer zooms.
# =========================================================================
extends Node2D

var font_bold: SystemFont
var font_reg: SystemFont

# ---- canvas-style transform stack (only the HUD panel uses it here) ----
var _xf := Transform2D()
var _xf_stack: Array = []

func _xf_apply() -> void:
	draw_set_transform_matrix(_xf)

func xf_reset() -> void:
	_xf = Transform2D()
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

func xf_scale(sx: float, sy: float) -> void:
	_xf = _xf.scaled_local(Vector2(sx, sy))
	_xf_apply()

func xf_rotate(a: float) -> void:
	_xf = _xf.rotated_local(a)
	_xf_apply()

func _ready() -> void:
	# Courier New to match the JS canvas font; falls back to any monospace
	font_bold = SystemFont.new()
	font_bold.font_names = PackedStringArray(["Courier New", "Courier", "monospace"])
	font_bold.font_weight = 700
	font_reg = SystemFont.new()
	font_reg.font_names = PackedStringArray(["Courier New", "Courier", "monospace"])
	font_reg.font_weight = 400

# port of the JS text() helper: (x, y) is the BASELINE position, like
# canvas fillText with textAlign left/center/right
func text(s: String, x: float, y: float, size: int, c: Color, align := "left", bold := true) -> void:
	var f := font_bold if bold else font_reg
	var w := f.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	var ox := 0.0
	if align == "center":
		ox = -w / 2.0
	elif align == "right":
		ox = -w
	draw_string(f, Vector2(x + ox, y), s, HORIZONTAL_ALIGNMENT_LEFT, -1, size, c)

# canvas textBaseline='middle' equivalent: (x, y) is the vertical CENTER
func text_mid(s: String, x: float, y: float, size: int, c: Color, align := "left", bold := true) -> void:
	var f := font_bold if bold else font_reg
	var off := (f.get_ascent(size) - f.get_descent(size)) / 2.0
	text(s, x, y + off, size, c, align, bold)

func line(x1: float, y1: float, x2: float, y2: float, w: float, c: Color) -> void:
	draw_line(Vector2(x1, y1), Vector2(x2, y2), c, w)

func circle_f(x: float, y: float, r: float, c: Color) -> void:
	draw_circle(Vector2(x, y), r, c)

func fill_rect(x: float, y: float, w: float, h: float, c: Color) -> void:
	draw_rect(Rect2(x, y, w, h), c)

func stroke_rect(x: float, y: float, w: float, h: float, width: float, c: Color) -> void:
	draw_rect(Rect2(x, y, w, h), c, false, width)

func now_ms() -> float:
	return float(Time.get_ticks_msec())

# ------------------------------------------------------------------
# buttons / icons / sliders / scrollbars (drawing side of ui.gd's state)
# ------------------------------------------------------------------
func draw_button(b: Dictionary) -> void:
	fill_rect(b.x, b.y, b.w, b.h,
			Color("#ffd45e", 0.35) if b.get("active", false) else Color(1, 1, 1, 0.10))
	stroke_rect(b.x + 0.5, b.y + 0.5, b.w - 1.0, b.h - 1.0, 1.5,
			Color("#ffd45e") if b.get("active", false) else Color("#9aa3b2"))
	if b.get("icon") != null:
		draw_icon(b.icon, b.x + b.w / 2.0, b.y + b.h / 2.0, b.w * 0.30)
	else:
		text_mid(b.label, b.x + b.w / 2.0, b.y + b.h / 2.0, b.font_size, Color.WHITE, "center")

# hand-drawn vector icons for the edit toolbar — r is roughly half the
# icon's extent. Kept deliberately chunky so they read at 26px.
func draw_icon(icon_name: String, cx: float, cy: float, r: float) -> void:
	var c := Color("#e8e8f0")
	var lw := 2.0
	match icon_name:
		"pencil":   # shaft + a filled nib at the lower-left end
			line(cx - r * 0.45, cy + r * 0.45, cx + r * 0.85, cy - r * 0.85, lw, c)
			draw_colored_polygon(PackedVector2Array([
				Vector2(cx - r * 0.95, cy + r * 0.95),
				Vector2(cx - r * 0.35, cy + r * 0.75),
				Vector2(cx - r * 0.75, cy + r * 0.35)]), c)
		"wave":     # a gentle S-curve = the smoothing brush
			var pts := PackedVector2Array()
			var p0 := Vector2(cx - r, cy + r * 0.4)
			var p1 := Vector2(cx - r * 0.3, cy - r * 1.1)
			var p2 := Vector2(cx + r * 0.3, cy + r * 1.1)
			var p3 := Vector2(cx + r, cy - r * 0.4)
			for i in 17:
				var t := i / 16.0
				var mt := 1.0 - t
				pts.push_back(p0 * mt * mt * mt + p1 * 3.0 * mt * mt * t + p2 * 3.0 * mt * t * t + p3 * t * t * t)
			draw_polyline(pts, c, lw)
		"undo":     # counter-clockwise arc with an arrowhead
			draw_arc(Vector2(cx, cy), r * 0.8, -PI * 0.45, PI * 0.75, 24, c, lw)
			var ax := cx + cos(-PI * 0.45) * r * 0.8
			var ay := cy + sin(-PI * 0.45) * r * 0.8
			draw_colored_polygon(PackedVector2Array([
				Vector2(ax - r * 0.55, ay - r * 0.25),
				Vector2(ax + r * 0.25, ay - r * 0.35),
				Vector2(ax - r * 0.05, ay + r * 0.5)]), c)
		"trash":    # bin + lid + handle
			stroke_rect(cx - r * 0.55, cy - r * 0.35, r * 1.1, r * 1.25, lw, c)
			line(cx - r * 0.85, cy - r * 0.5, cx + r * 0.85, cy - r * 0.5, lw, c)
			line(cx - r * 0.3, cy - r * 0.75, cx + r * 0.3, cy - r * 0.75, lw, c)
		"x":        # exit
			line(cx - r * 0.7, cy - r * 0.7, cx + r * 0.7, cy + r * 0.7, lw, c)
			line(cx + r * 0.7, cy - r * 0.7, cx - r * 0.7, cy + r * 0.7, lw, c)
		"void":     # two cliff edges with a gap between — the void tool
			line(cx - r, cy - r * 0.15, cx - r * 0.3, cy - r * 0.15, lw, c)                  # left ground
			line(cx - r * 0.3, cy - r * 0.15, cx - r * 0.3, cy + r * 0.95, lw, c)            # left cliff face
			line(cx + r * 0.3, cy - r * 0.15, cx + r, cy - r * 0.15, lw, c)                  # right ground
			line(cx + r * 0.3, cy - r * 0.15, cx + r * 0.3, cy + r * 0.95, lw, c)            # right cliff face
			draw_colored_polygon(PackedVector2Array([                                        # falling arrow
				Vector2(cx - r * 0.22, cy + r * 0.2), Vector2(cx + r * 0.22, cy + r * 0.2),
				Vector2(cx, cy + r * 0.7)]), c)
		"eraser":   # tilted block eraser with a ferrule line near the tip
			var u := Vector2(0.707, -0.707)   # along the eraser body (up-right)
			var vv := Vector2(0.707, 0.707)   # across it
			var ctr := Vector2(cx, cy)
			var half_l := r * 0.95
			var half_w := r * 0.5
			var body := PackedVector2Array([
				ctr - u * half_l - vv * half_w, ctr + u * half_l - vv * half_w,
				ctr + u * half_l + vv * half_w, ctr - u * half_l + vv * half_w,
				ctr - u * half_l - vv * half_w])
			draw_polyline(body, c, lw)
			var f0 := ctr + u * (half_l * 0.15) - vv * half_w
			var f1 := ctr + u * (half_l * 0.15) + vv * half_w
			line(f0.x, f0.y, f1.x, f1.y, lw, c)
		"platform": # a floating slab with air dashes beneath — the platform brush
			draw_colored_polygon(PackedVector2Array([
				Vector2(cx - r, cy - r * 0.45), Vector2(cx + r, cy - r * 0.45),
				Vector2(cx + r * 0.55, cy + r * 0.15), Vector2(cx - r * 0.55, cy + r * 0.15)]), c)
			line(cx - r * 0.6, cy + r * 0.55, cx - r * 0.1, cy + r * 0.55, lw, c)
			line(cx + r * 0.15, cy + r * 0.9, cx + r * 0.65, cy + r * 0.9, lw, c)
		"tunnel":   # a hillside arch over a dark bore — the tunnel tool
			draw_arc(Vector2(cx, cy + r * 0.55), r * 0.8, PI, TAU, 20, c, lw)
			line(cx - r, cy + r * 0.55, cx - r * 0.8, cy + r * 0.55, lw, c)
			line(cx + r * 0.8, cy + r * 0.55, cx + r, cy + r * 0.55, lw, c)
			circle_f(cx, cy + r * 0.2, r * 0.28, c)
		"mine":     # spiky ball with a center dot — the mine tool
			circle_f(cx, cy, r * 0.55, c)
			for i in 8:
				var ma := TAU * float(i) / 8.0 + PI / 8.0
				line(cx + cos(ma) * r * 0.5, cy + sin(ma) * r * 0.5,
						cx + cos(ma) * r * 1.0, cy + sin(ma) * r * 1.0, lw, c)
			circle_f(cx, cy, r * 0.18, Color("#1d1f26"))
		"tramp":    # sagging mat on splayed legs — the trampoline tool
			var tmat := PackedVector2Array()
			for i in 11:
				var tt := float(i) / 10.0
				var sag := sin(tt * PI) * r * 0.45
				tmat.push_back(Vector2(cx - r + tt * 2.0 * r, cy - r * 0.35 + sag))
			draw_polyline(tmat, c, lw)
			line(cx - r * 0.85, cy - r * 0.3, cx - r * 0.55, cy + r * 0.9, lw, c)
			line(cx + r * 0.85, cy - r * 0.3, cx + r * 0.55, cy + r * 0.9, lw, c)
		"folder":   # body + tab = the track library
			stroke_rect(cx - r * 0.9, cy - r * 0.35, r * 1.8, r * 1.05, lw, c)
			var tab := PackedVector2Array([
				Vector2(cx - r * 0.9, cy - r * 0.35),
				Vector2(cx - r * 0.65, cy - r * 0.75),
				Vector2(cx + r * 0.05, cy - r * 0.75),
				Vector2(cx + r * 0.25, cy - r * 0.35)])
			draw_polyline(tab, c, lw)
		"wrench":   # open-end spanner: C-jaw upper-left, diagonal handle — the garage
			draw_arc(Vector2(cx - r * 0.45, cy - r * 0.45), r * 0.52, PI * 0.2, PI * 1.55, 16, c, lw * 1.4)
			line(cx - r * 0.1, cy - r * 0.1, cx + r * 0.85, cy + r * 0.85, lw * 1.7, c)

func draw_slider(s: Dictionary) -> void:
	fill_rect(s.x, s.y, s.w, s.h, Color(1, 1, 1, 0.10))
	var v: float = clampf(s.getter.call(), 0.0, 1.0)
	fill_rect(s.x, s.y, s.w * v, s.h, Color(1.0, 212.0 / 255.0, 94.0 / 255.0, 0.55))
	stroke_rect(s.x + 0.5, s.y + 0.5, s.w - 1.0, s.h - 1.0, 1.5, Color("#9aa3b2"))
	# a slider carrying a "text" key shows that instead of "LABEL nn%"
	# (the test-run scrubber shows time / total this way)
	var lbl: String = s.text if s.get("text") != null else \
			s.label + " " + str(roundi(v * 100.0)) + "%"
	text(lbl, s.x + s.w / 2.0, s.y + s.h / 2.0 + 5.0, 13, Color.WHITE, "center")

func draw_editor_scrollbars() -> void:
	var g := UI.editor_scrollbar_geom()
	fill_rect(g.h.x, g.h.y, g.h.w, g.h.hgt, Color(1, 1, 1, 0.08))
	fill_rect(g.v.x, g.v.y, g.v.w, g.v.hgt, Color(1, 1, 1, 0.08))
	var hot_h: bool = UI.dragging_scrollbar != null and UI.dragging_scrollbar.axis == "h"
	var hot_v: bool = UI.dragging_scrollbar != null and UI.dragging_scrollbar.axis == "v"
	var hot_c := Color(1.0, 212.0 / 255.0, 94.0 / 255.0, 0.75)
	var cold_c := Color(232.0 / 255.0, 232.0 / 255.0, 240.0 / 255.0, 0.45)
	fill_rect(g.h.tx, g.h.y + 1.0, g.h.tw, g.h.hgt - 2.0, hot_c if hot_h else cold_c)
	fill_rect(g.v.x + 1.0, g.v.ty, g.v.w - 2.0, g.v.th, hot_c if hot_v else cold_c)

# ------------------------------------------------------------------
# HUD + screens
# ------------------------------------------------------------------
func draw_hud() -> void:
	var b: Bike = GameState.bike
	if b == null:
		return
	# ---- bottom-left: just the speed. (The gear/RPM panel retired with
	# manual shifting 2026-07-13 — the always-on automatic made it noise.)
	# While style boost burns, the readout goes gold and the remaining tank
	# ticks down above it — the "I am currently faster than physics" cue.
	var boosting: bool = b.boost_t > 0.0
	var speed_col := Color("#ffd45e") if boosting else Color("#e8e8f0")
	text(str(roundi(absf(b.vx()) * 0.14)) + " MPH", 20.0, 524.0, 18, speed_col)
	if boosting:
		text("BOOST %.1f" % b.boost_t, 20.0, 502.0, 14, Color("#ffd45e"))

	# ---- top-right: timer, best, and (on multi-lap tracks) the lap counter
	text(GameState.fmt_time(GameState.time), 940.0, 34.0, 22, Color.WHITE, "right")
	if GameState.best != null:
		text("BEST " + GameState.fmt_time(GameState.best), 940.0, 56.0, 14, Color("#ffd45e"), "right")
	if Track.track_laps > 1 and GameState.state != "edit":
		var lap_y := 78.0 if GameState.best != null else 56.0
		text("LAP %d/%d" % [GameState.lap, Track.track_laps], 940.0, lap_y, 14, Color("#9fd8ff"), "right")

	# ---- HUD toast (flip bonus, stuck auto-reset): fades out over its
	# last 0.4s
	if GameState.toast_t > 0.0 and GameState.toast_msg != "":
		var fa := clampf(GameState.toast_t / 0.4, 0.0, 1.0)
		text(GameState.toast_msg, 480.0, 120.0, 26, Color(1.0, 212.0 / 255.0, 94.0 / 255.0, fa), "center")

	# ---- live wheelie readout: distance ticks up while the front is high —
	# cool blue while it's still short of paying, gold once the bonus is
	# secured (keep it clean and the distance becomes boost in the tank)
	if GameState.state == "riding" and b.wheelie_active and b.wheelie_dist > 60.0:
		var wcol := Color("#ffd45e") if b.wheelie_dist >= Tune.WHEELIE_MIN_DIST else Color("#9fd8ff")
		text("WHEELIE %d" % int(b.wheelie_dist), 480.0, 152.0, 16, wcol, "center")
	# (the old "CRASH!" banner is gone — a tumble crash now blows the bike
	# apart into flying debris + a dirt kick instead; see world_draw.gd)

func draw_menu() -> void:
	fill_rect(0, 0, 960, 540, Color(10.0 / 255.0, 8.0 / 255.0, 16.0 / 255.0, 0.78))
	text("DIRT BIKE", 480.0, 168.0, 58, Color("#ffd45e"), "center")
	text("a vibe-coded remake", 480.0, 198.0, 15, Color("#9aa3b2"), "center", false)
	var lines := [
		"MOUSE HEIGHT — gas up top, ease off down low",
		"IN THE AIR — mouse high pitches back, mouse low dives forward",
		"SPACE — hop      R — restart"
	]
	for i in lines.size():
		text(lines[i], 480.0, 258.0 + i * 32.0, 17, Color("#e8e8f0"), "center", false)
	var pulse := 0.6 + 0.4 * sin(now_ms() / 300.0)
	text("CLICK TO RIDE", 480.0, 430.0, 24, Color(1, 1, 1, pulse), "center")

func draw_finished() -> void:
	fill_rect(230, 160, 500, 220, Color(10.0 / 255.0, 8.0 / 255.0, 16.0 / 255.0, 0.7))
	text("TRACK COMPLETE", 480.0, 216.0, 32, Color("#ffd45e"), "center")
	text(GameState.fmt_time(GameState.time), 480.0, 268.0, 40, Color.WHITE, "center")
	if GameState.new_best:
		text("NEW BEST!", 480.0, 306.0, 20, Color("#57c25a"), "center")
		if GameState.ghost != null:
			text("ghost saved — race yourself", 480.0, 328.0, 13, Color("#9fd8ff"), "center", false)
	elif GameState.best != null:
		text("BEST " + GameState.fmt_time(GameState.best), 480.0, 306.0, 16, Color("#ffd45e"), "center", false)
	text("CLICK or R — ride again", 480.0, 352.0, 16, Color("#9aa3b2"), "center", false)

func draw_ready() -> void:
	var pulse := 0.55 + 0.45 * sin(now_ms() / 280.0)
	text("CLICK TO GO", 480.0, 250.0, 30, Color(1, 1, 1, pulse), "center")

# ---- TRACKS screen: the library browser (a pause-menu tab) ----
func current_track_label() -> String:
	if not GameState.using_custom_track:
		return "DEFAULT TRACK"
	var src = TrackLib.get_track(GameState.track_source_id) if GameState.track_source_id != null else null
	if src == null:
		return "UNSAVED TRACK"
	return src.name + (" (UNSAVED CHANGES)" if GameState.track_dirty else "")

func draw_tracks_screen() -> void:
	text("TRACKS", 480.0, 92.0, 32, Color("#ffd45e"), "center")
	text("NOW RIDING: " + current_track_label(), 480.0, 118.0, 13, Color("#e8e8f0"), "center", false)

	var btns := []
	var fbtn := func(x: float, y: float, w: float, h: float, label: String, fn: Callable, fs: int) -> void:
		var b := UI.ui_button(x, y, w, h, label, "fn", fs)
		b.fn = fn
		btns.push_back(b)
	fbtn.call(283.0, 134.0, 120.0, 30.0, "SAVE", func(): TrackLib.save_flow(), 14)
	fbtn.call(417.0, 134.0, 120.0, 30.0, "SAVE AS", func(): TrackLib.save_as_flow(), 14)
	fbtn.call(551.0, 134.0, 120.0, 30.0, "IMPORT", func(): TrackLib.import_track_file(), 14)

	# built-in course first, then every library save
	var rows := [{"id": "default", "name": "DEFAULT TRACK", "bestTime": TrackLib.builtin.get("bestTime"),
			"ghost": TrackLib.builtin.get("ghost"), "builtin": true}]
	rows.append_array(TrackLib.tracks)
	var pages := maxi(1, ceili(rows.size() / float(UI.TRACKS_PER_PAGE)))
	UI.tracks_page = clampi(UI.tracks_page, 0, pages - 1)
	var vis := rows.slice(UI.tracks_page * UI.TRACKS_PER_PAGE, (UI.tracks_page + 1) * UI.TRACKS_PER_PAGE)

	for i in vis.size():
		var r: Dictionary = vis[i]
		var y := 186.0 + i * 40.0
		var is_builtin: bool = r.get("builtin", false)
		var is_current: bool = (not GameState.using_custom_track) if is_builtin else (GameState.track_source_id == r.id)
		fill_rect(90.0, y, 780.0, 32.0, Color(1, 1, 1, 0.05))
		text_mid(str(r.name).substr(0, 26), 102.0, y + 16.0, 14, Color("#ffd45e") if is_current else Color("#e8e8f0"))
		var best_label := "—"
		if r.get("bestTime") != null:
			best_label = "BEST " + GameState.fmt_time(r.bestTime)
		text_mid(best_label, 420.0, y + 16.0, 12, Color("#9aa3b2"), "left", false)
		if r.get("ghost"):
			text_mid("GHOST", 505.0, y + 16.0, 11, Color("#9fd8ff"), "left", false)
		# rule chips: manual-only (legacy) and the laps count, side by side
		var chips: Array[String] = []
		if r.get("allowAuto") != null and r.allowAuto == false:
			chips.push_back("MANUAL ONLY")
		var rec_laps := int(r.get("laps", 1)) if (r.get("laps") is float or r.get("laps") is int) else 1
		if rec_laps > 1:
			chips.push_back(str(rec_laps) + " LAPS")
		if not chips.is_empty():
			text_mid(" · ".join(chips), 330.0, y + 16.0, 11, Color("#e8b93e"), "left", false)
		var rid = r.id
		fbtn.call(556.0, y + 4.0, 56.0, 24.0, "LOAD", func(): TrackLib.request_load_track(rid), 11)
		if not is_builtin:
			var rec: Dictionary = r
			fbtn.call(618.0, y + 4.0, 48.0, 24.0, "REN", func(): TrackLib.request_rename_track(rid), 11)
			fbtn.call(672.0, y + 4.0, 48.0, 24.0, "DUP", func(): TrackLib.duplicate_track(rid), 11)
			fbtn.call(726.0, y + 4.0, 48.0, 24.0, "DEL", func(): TrackLib.request_delete_track(rid), 11)
			fbtn.call(780.0, y + 4.0, 48.0, 24.0, "EXP", func(): TrackLib.export_track(rec), 11)
	if TrackLib.tracks.is_empty():
		text("no saved tracks yet — SAVE keeps the one you're riding", 480.0, 260.0, 14, Color("#9aa3b2"), "center", false)

	if pages > 1:
		if UI.tracks_page > 0:
			fbtn.call(330.0, 440.0, 70.0, 26.0, "< PREV", func(): UI.tracks_page -= 1, 12)
		if UI.tracks_page < pages - 1:
			fbtn.call(560.0, 440.0, 70.0, 26.0, "NEXT >", func(): UI.tracks_page += 1, 12)
		text(str(UI.tracks_page + 1) + " / " + str(pages), 480.0, 457.0, 13, Color("#9aa3b2"), "center", false)
	fbtn.call(350.0, 480.0, 260.0, 36.0, "BACK", func(): GameState.pause_tab = "root", 16)

	UI.ui_buttons = btns
	for b in btns:
		draw_button(b)

# the shared popup panel — drawn last, over everything, owning ui_buttons
func draw_modal() -> void:
	var m: Dictionary = Modal.active
	var has_input: bool = m.get("input") != null
	var w := 440.0
	var h: float = 108.0 + m.lines.size() * 18.0 + (42.0 if has_input else 0.0)
	var x := 480.0 - w / 2.0
	var y: float = 268.0 - h / 2.0
	fill_rect(0, 0, 960, 540, Color(10.0 / 255.0, 8.0 / 255.0, 16.0 / 255.0, 0.65))
	fill_rect(x, y, w, h, Color(24.0 / 255.0, 20.0 / 255.0, 34.0 / 255.0, 0.95))
	stroke_rect(x + 0.5, y + 0.5, w - 1.0, h - 1.0, 1.5, Color("#9aa3b2"))
	text(m.title, 480.0, y + 36.0, 20, Color("#ffd45e"), "center")
	for i in m.lines.size():
		text(m.lines[i], 480.0, y + 60.0 + i * 18.0, 12,
				Color("#e8e8f0") if i == 0 else Color("#9aa3b2"), "center", false)
	if has_input:
		var iy: float = y + 52.0 + m.lines.size() * 18.0
		fill_rect(x + 70.0, iy, w - 140.0, 26.0, Color(1, 1, 1, 0.10))
		stroke_rect(x + 70.5, iy + 0.5, w - 141.0, 25.0, 1.0, Color("#ffd45e"))
		var caret := "_" if int(now_ms() / 400.0) % 2 == 0 else ""
		text_mid(m.input.value + caret, x + 78.0, iy + 13.0, 14, Color.WHITE, "left")
	var n: int = m.buttons.size()
	var bw := 118.0 if n > 2 else 128.0
	var gap := 14.0
	var x0 := 480.0 - (n * bw + (n - 1) * gap) / 2.0
	var btns := []
	for i in n:
		var btn := UI.ui_button(x0 + i * (bw + gap), y + h - 46.0, bw, 32.0, m.buttons[i].label, "fn", 13)
		btn.fn = m.buttons[i].fn
		btns.push_back(btn)
	UI.ui_buttons = btns
	for b in btns:
		draw_button(b)

func draw_paused() -> void:
	fill_rect(0, 0, 960, 540, Color(10.0 / 255.0, 8.0 / 255.0, 16.0 / 255.0, 0.82))
	UI.pause_sliders = []   # rebuilt by whichever tab owns sliders — never leave a stale hitbox
	if GameState.pause_tab == "tracks":
		draw_tracks_screen()
		return
	if GameState.pause_tab == "garage":
		draw_garage_screen()
		return
	if GameState.pause_tab == "root":
		text("PAUSED", 480.0, 168.0, 42, Color("#ffd45e"), "center")
		# pitch-sensitivity slider: 50% is the tuned default; drag to taste
		UI.pause_sliders = [UI.ui_slider(350, 482, 260, 20, "PITCH SENSITIVITY",
				func(): return GameState.pitch_sens,
				func(v): Tune.set_pitch_sens(v))]
	else:
		text("HOW TO PLAY", 480.0, 130.0, 32, Color("#ffd45e"), "center")
		var lines := [
			"MOUSE HEIGHT — gas up top, ease off down low",
			"IN THE AIR — mouse high pitches back, mouse low dives forward",
			"SPACE — hop      ESC — pause      R — restart      - / = — zoom",
			"G — GARAGE: build a stupid bike (wheels, stance, springs, engine)",
			"TAB — edit the track right on the race screen",
			"TRACKS (pause menu, or the folder button) — save, load & share tracks",
			"GHOST — set a best time, then race the translucent replay of it",
			"IN EDIT MODE — B draw, S smooth, Z undo, DEL clear, ESC back",
			"IN EDIT MODE — right-click drag / wheel / scrollbars pan the camera"
		]
		for i in lines.size():
			text(lines[i], 480.0, 182.0 + i * 26.0, 15, Color("#e8e8f0"), "center", false)
	UI.ui_buttons = UI.pause_buttons()
	for b in UI.ui_buttons:
		draw_button(b)
	for s in UI.pause_sliders:
		draw_slider(s)

# ---- GARAGE screen (bike customization, 2026-07-20): two columns of
# knob sliders around a live preview of the build standing on a little
# stand line. Every slider morphs the LIVE bike through Tune.apply_bike —
# resume and ride whatever monstrosity is on the stand. RESET TO STOCK
# reverts to the BIKE_LIMITS defaults; every finished drag persists to
# user://bike.json (main.gd's mouse-up hook). Homage to the original Mac
# Dirt Bike's garage: the stupidest bike in the world is a valid build.
func draw_garage_screen() -> void:
	text("GARAGE", 480.0, 100.0, 32, Color("#ffd45e"), "center")
	text("BUILD YOUR BIKE — there are no wrong answers", 480.0, 124.0, 13, Color("#9aa3b2"), "center", false)
	UI.pause_sliders = UI.build_garage_sliders()
	for s in UI.pause_sliders:
		draw_slider(s)
	UI.ui_buttons = UI.pause_buttons()
	for b in UI.ui_buttons:
		draw_button(b)
	draw_garage_preview(480.0, 430.0)

func draw_garage_preview(cx: float, gy: float) -> void:
	var wd = GameState.main.world   # BIKE_ART + its mapping constants live there
	var rr: float = Tune.bike_rear_r
	var fr: float = Tune.bike_front_r
	var ra: float = Tune.bike_rear_arm
	var fa: float = Tune.bike_front_arm
	var rh: float = Tune.bike_ride_h
	# fit the preview between the slider columns whatever the build's size
	var full_w: float = ra + fa + rr + fr
	var sc: float = minf(1.5, 300.0 / maxf(full_w, 1.0))
	# the stand: a simple ground line the wheels rest on
	line(cx - 180.0, gy + 1.5, cx + 180.0, gy + 1.5, 2.0, Color(1, 1, 1, 0.18))
	# each wheel stands ON the line at its own size, so mismatched wheels
	# tilt the whole frame — exactly the stance it takes on the track
	var ax_r := Vector2(cx - ra * sc, gy - rr * sc)
	var ax_f := Vector2(cx + fa * sc, gy - fr * sc)
	var ang: float = atan2(ax_f.y - ax_r.y, ax_f.x - ax_r.x)
	var ux := cos(ang)
	var uy := sin(ang)
	# chassis center: up off the rear axle by ride height, then forward
	# along the frame by the rear arm
	var cc := Vector2(ax_r.x + uy * rh * sc + ux * ra * sc,
			ax_r.y - ux * rh * sc + uy * ra * sc)
	# wheels first (the body draws over them, same as the world renderer)
	garage_wheel(ax_r.x, ax_r.y, rr * sc)
	garage_wheel(ax_f.x, ax_f.y, fr * sc)
	xf_save()
	xf_translate(cc.x, cc.y)
	xf_rotate(ang)
	xf_scale(sc, sc)
	# struts to the axles (rest pose: wheels sit at (∓arm, rideH) locally)
	line(-ra, rh, -7.0, -1.0, 3.5, Color("#4b535d"))    # swingarm
	line(fa, rh, 15.0, -9.0, 3.0, Color("#3c3530"))     # front fork
	# body artwork — the world renderer's exact transform chain: anchored to
	# the chassis center by the ART's fixed axle drop (not by ride height —
	# that was the "ride height does nothing" bug: it re-glued the body to
	# the wheels). The center already sits rh above the axles, so the body
	# now genuinely rises as the slider goes up.
	xf_translate(0.0, wd.BIKE_ART_DROP)
	xf_save()
	xf_scale(wd.BIKE_ART_S, wd.BIKE_ART_S)
	xf_translate(-wd.BIKE_ART_CX, -wd.BIKE_ART_CY)
	for piece in wd.BIKE_ART:
		draw_colored_polygon(piece[1], piece[0])
	xf_restore()
	# rider, parked (world_draw's idle pose: no lean, no squat)
	line(-10.0, -24.0, 0.0, -11.0, 4.0, Color("#2b3d6e"))    # thigh
	line(0.0, -11.0, -2.0, -3.0, 4.0, Color("#2b3d6e"))      # shin
	fill_rect(-6.0, -6.0, 9.0, 5.0, Color("#1d1d24"))        # boot
	line(-10.0, -24.0, 0.0, -37.0, 6.0, Color("#3f6fd8"))    # torso
	line(0.0, -37.0, 6.0, -27.0, 4.0, Color("#3f6fd8"))      # arm to the bars
	fill_rect(4.0, -30.0, 6.0, 5.0, Color("#1d1d24"))        # glove
	circle_f(5.0, -44.0, 5.5, Color("#f2f2f2"))              # helmet
	fill_rect(6.0, -46.5, 5.0, 4.0, Color("#22262e"))        # visor
	xf_restore()
	# the build's vitals under the stand
	var wb: float = ra + fa
	var wt: float = Tune.bike_chassis_m + Tune.bike_rear_wm + Tune.bike_front_wm
	text("WHEELBASE %dPX  ·  WEIGHT %.2f  ·  changes apply the moment you ride" % [roundi(wb), wt],
			cx, gy + 26.0, 11, Color("#9aa3b2"), "center", false)

# a garage-preview wheel: the world draw_wheel look (tire, rim, spokes,
# hub), redrawn here because ui_draw is its own canvas — spin parked at 0
func garage_wheel(x: float, y: float, r: float) -> void:
	var s := r / 13.0
	draw_arc(Vector2(x, y), r - 1.8 * s, 0.0, TAU, 40, Color("#3c3530"), 3.6 * s)
	draw_arc(Vector2(x, y), 9.4 * s, 0.0, TAU, 40, Color("#b9c4cc"), maxf(1.0, 1.6 * s))
	for i in 3:
		var a := i * (PI / 3.0)
		line(x - cos(a) * 9.0 * s, y - sin(a) * 9.0 * s,
				x + cos(a) * 9.0 * s, y + sin(a) * 9.0 * s, maxf(0.8, 1.2 * s), Color("#5a6068"))
	circle_f(x, y, 3.6 * s, Color("#26211e"))

# edit-mode chrome: fixed-size toolbar/tooltips/slider/pen cursor —
# drawn unscaled so none of it shrinks or grows with zoom.
func draw_edit_ui() -> void:
	# build the button/slider hitboxes FIRST, so the pen-vs-pointer decision
	# below (and the input handler, which reads these same globals) always
	# sees this frame's actual positions.
	var toolbar := UI.edit_toolbar_buttons()
	# (the AUTO SHIFT track-rule toggle lived here until manual shifting
	# was retired 2026-07-13 — the automatic is always on now)
	# void-tool option: does the void column swallow platforms too? OFF by
	# default — deleting the island above the chasm is rarely the intent.
	var void_plats_btn = null
	if TrackEditor.active_tool == "void":
		void_plats_btn = UI.ui_button(10, 380, 190, 20,
				"AFFECT PLATFORMS: " + ("YES" if TrackEditor.void_affects_platforms else "NO"),
				"toolVoidPlats", 11)
		void_plats_btn.active = TrackEditor.void_affects_platforms
	# draw-tool option: does a fresh first stroke bridge in from the start
	# platform's edge? ON by default — keeps a from-scratch course flush
	# with the pad instead of leaving a void gap behind the first click.
	var align_start_btn = null
	if TrackEditor.active_tool == "draw":
		align_start_btn = UI.ui_button(10, 380, 190, 20,
				"ALIGN TO PLATFORM: " + ("YES" if TrackEditor.align_to_start else "NO"),
				"toolAlignStart", 11)
		align_start_btn.active = TrackEditor.align_to_start
	# draw-tool option 2: AUTOSMOOTH — round off each freehand stroke the
	# moment it's released (different job from PEN SMOOTH, which lags the
	# pen WHILE drawing). Its intensity slider appears below while it's on.
	var autosmooth_btn = null
	if TrackEditor.active_tool == "draw":
		autosmooth_btn = UI.ui_button(10, 404, 190, 20,
				"AUTOSMOOTH: " + ("YES" if TrackEditor.autosmooth else "NO"),
				"toolAutosmooth", 11)
		autosmooth_btn.active = TrackEditor.autosmooth
	# LAPS spin box — a track rule that travels with the save: how many
	# trips past the flag finish the race (lap stitching teleports the bike
	# back relative to the pads between laps, speed intact)
	var laps_btns := UI.edit_laps_buttons()
	UI.editor_sliders = [] if Modal.active != null else UI.build_editor_sliders()
	# test-run playbar (jump-testing rework): an ON/OFF toggle shown whenever the
	# editor holds a captured run, plus the transport buttons + scrubber shown
	# only while the overlay is ON (off is the performance escape hatch)
	var test_tog = null
	var test_btns: Array = []
	if Modal.active == null and TrackEditor.test_ready():
		test_tog = UI.test_toggle_button()
		if TrackEditor.test_show:
			test_btns = UI.test_playbar_buttons()
			UI.editor_sliders.push_back(UI.test_scrub_slider())
	if Modal.active != null:
		UI.ui_buttons = toolbar   # a modal replaces this later in the frame
	else:
		UI.ui_buttons = toolbar + laps_btns
		if void_plats_btn != null:
			UI.ui_buttons.push_back(void_plats_btn)
		if align_start_btn != null:
			UI.ui_buttons.push_back(align_start_btn)
		if autosmooth_btn != null:
			UI.ui_buttons.push_back(autosmooth_btn)
		if test_tog != null:
			UI.ui_buttons.push_back(test_tog)
		for b in test_btns:
			UI.ui_buttons.push_back(b)

	text("EDIT MODE — draw on the track", 480.0, 30.0, 13, Color(140.0 / 255.0, 1.0, 60.0 / 255.0, 0.8), "center", false)

	for b in toolbar:
		draw_button(b)
	if Modal.active == null:
		if void_plats_btn != null:
			draw_button(void_plats_btn)
		if align_start_btn != null:
			draw_button(align_start_btn)
		if autosmooth_btn != null:
			draw_button(autosmooth_btn)
		for b in laps_btns:
			draw_button(b)
		# the readout between − and +, plus its label
		fill_rect(UI.LAPS_BOX_X, UI.LAPS_Y, UI.LAPS_BOX_W, UI.LAPS_H, Color(1, 1, 1, 0.10))
		stroke_rect(UI.LAPS_BOX_X + 0.5, UI.LAPS_Y + 0.5, UI.LAPS_BOX_W - 1.0, UI.LAPS_H - 1.0, 1.5, Color("#9aa3b2"))
		text_mid(str(Track.track_laps), UI.LAPS_BOX_X + UI.LAPS_BOX_W / 2.0,
				UI.LAPS_Y + UI.LAPS_H / 2.0, 13, Color.WHITE, "center")
		text_mid("LAPS", UI.LAPS_BOX_X + UI.LAPS_BOX_W + 4.0 + UI.LAPS_BTN_W + 8.0,
				UI.LAPS_Y + UI.LAPS_H / 2.0, 11, Color("#9aa3b2"), "left", false)
		# test-run playbar chrome: the ON/OFF toggle (its own button, always the
		# far-left control), then — only while ON — the transport, the arc-color
		# legend right of the scrubber, and a nudge that pausing shows the arcs
		if test_tog != null:
			draw_button(test_tog)
		if not test_btns.is_empty():
			for b in test_btns:
				draw_button(b)
			var lx: float = 480.0 + UI.TPB_SLIDER_W / 2.0 + 12.0
			for p in TestSim.policies:
				fill_rect(lx, UI.TPB_Y + 7.0, 8.0, 6.0, p.color)
				text_mid(p.label, lx + 11.0, UI.TPB_Y + UI.TPB_H / 2.0, 9, Color("#9aa3b2"), "left", false)
				lx += 11.0 + p.label.length() * 5.6 + 9.0
			if TrackEditor.test_playing:
				text("pause to branch trajectory sims from the ghost", 480.0,
						UI.TPB_Y - 6.0, 10, Color(1, 1, 1, 0.4), "center", false)
	for s in UI.editor_sliders:
		draw_slider(s)
	if Modal.active == null:
		draw_editor_scrollbars()

	# hover tooltip: tool name + shortcut, to the right of the button
	var mpx := clampf(GameState.mouse_px, 0.0, 960.0)
	var mpy := clampf(GameState.mouse_py, 0.0, 540.0)
	if Modal.active == null:
		var hov = UI.hit_button(toolbar + laps_btns, mpx, mpy)
		if hov != null and hov.get("tip") != null:
			var tw: float = hov.tip.length() * 6.6 + 14.0
			var ty: float = hov.y + hov.h / 2.0
			fill_rect(hov.x + hov.w + 8.0, ty - 10.0, tw, 20.0, Color(10.0 / 255.0, 8.0 / 255.0, 16.0 / 255.0, 0.85))
			text_mid(hov.tip, hov.x + hov.w + 15.0, ty, 11, Color("#e8e8f0"), "left", false)

	# the pen — drawn at the REAL mouse position, always accurate regardless
	# of zoom. Hidden over any button/slider and while a popup is up.
	if Modal.active == null and not UI.point_over_ui(mpx, mpy):
		circle_f(mpx, mpy, TrackEditor.PEN_DOT_R,
				Color("#ffd45e") if TrackEditor.drawing else Color("#e8e8f0"))
		if TrackEditor.active_tool == "smooth":
			draw_arc(Vector2(mpx, mpy), TrackEditor.SMOOTH_BRUSH_RADIUS * GameState.current_scale(),
					0.0, TAU, 48, Color(120.0 / 255.0, 200.0 / 255.0, 1.0, 0.55), 1.5)
		elif TrackEditor.active_tool == "erase":
			# the eraser shows its actual brush size (slider-set), amber
			var er := lerpf(TrackEditor.ERASE_R_MIN, TrackEditor.ERASE_R_MAX, TrackEditor.eraser_size)
			draw_arc(Vector2(mpx, mpy), er * GameState.current_scale(),
					0.0, TAU, 48, Color(1.0, 212.0 / 255.0, 94.0 / 255.0, 0.6), 1.5)
		elif TrackEditor.active_tool == "void":
			# the void tool shows its brush width, red, with full-height
			# edge lines: it clears the whole column, not just the circle
			var vr := lerpf(TrackEditor.ERASE_R_MIN, TrackEditor.ERASE_R_MAX, TrackEditor.void_size)
			var vs := vr * GameState.current_scale()
			var void_c := Color(1.0, 120.0 / 255.0, 120.0 / 255.0, 0.6)
			draw_arc(Vector2(mpx, mpy), vs, 0.0, TAU, 48, void_c, 1.5)
			var faint := Color(1.0, 120.0 / 255.0, 120.0 / 255.0, 0.22)
			line(mpx - vs, 0.0, mpx - vs, 540.0, 1.0, faint)
			line(mpx + vs, 0.0, mpx + vs, 540.0, 1.0, faint)
		elif TrackEditor.active_tool == "tunnel":
			# the tunnel tool cursor: a faint placement ring with a small
			# crosshair — swapped for a red ✕ anywhere a node can't go
			# (above ground, too shallow, doubling back on the bore)
			var tsc := GameState.current_scale()
			var th := TrackEditor.tunnel_hover(mpx / tsc + GameState.cam_x,
					mpy / tsc + GameState.cam_y)
			var tkind: String = th.kind
			draw_arc(Vector2(mpx, mpy), 34.0, 0.0, TAU, 48, Color(1, 1, 1, 0.3), 1.2)
			if tkind == "bad":
				line(mpx - 7.0, mpy - 7.0, mpx + 7.0, mpy + 7.0, 2.5, Color("#e5484d"))
				line(mpx + 7.0, mpy - 7.0, mpx - 7.0, mpy + 7.0, 2.5, Color("#e5484d"))
			else:
				var tc := Color("#ff4fd8") if tkind != "point" else Color("#e8e8f0")
				line(mpx - 6.0, mpy, mpx + 6.0, mpy, 1.5, tc)
				line(mpx, mpy - 6.0, mpx, mpy + 6.0, 1.5, tc)
		# (the platform tool is a pen now — surface-line rework — so the
		# shared dot cursor above is all it needs, same as the ground pen)

	text("B DRAW · S SMOOTH · E ERASE · V VOID · P PLATFORM · T TUNNEL · Z UNDO · DEL CLEAR · R-DRAG or WHEEL PAN · −/= ZOOM · ESC or R BACK",
			480.0, 510.0, 12, Color(1, 1, 1, 0.45), "center", false)

# ------------------------------------------------------------------
# frame orchestration — port of the JS render()'s UI half
# ------------------------------------------------------------------
func _draw() -> void:
	xf_reset()
	# built up front (not just "on top" at the end) so draw_edit_ui's pen/
	# pointer decision and the input handler both see this frame's real
	# button positions rather than last frame's.
	UI.zoom_ui_buttons = UI.build_zoom_buttons()

	draw_hud()
	if GameState.state == "edit":
		draw_edit_ui()
	else:
		# the little pencil button that opens edit mode (hidden under the
		# menu and pause overlays, where clicks mean other things)
		if GameState.state == "ready" or GameState.state == "riding" or GameState.state == "finished":
			UI.ui_buttons = UI.play_edit_buttons()
			for b in UI.ui_buttons:
				draw_button(b)
			var hov = UI.hit_button(UI.ui_buttons, GameState.mouse_px, GameState.mouse_py)
			if hov != null and hov.get("tip") != null:
				var ty: float = hov.y + hov.h / 2.0
				fill_rect(hov.x + hov.w + 8.0, ty - 10.0, hov.tip.length() * 6.6 + 14.0, 20.0,
						Color(10.0 / 255.0, 8.0 / 255.0, 16.0 / 255.0, 0.85))
				text_mid(hov.tip, hov.x + hov.w + 15.0, ty, 11, Color("#e8e8f0"), "left", false)
		elif GameState.state == "menu":
			UI.ui_buttons = []   # nothing clickable behind the title overlay
		if GameState.state == "menu":
			draw_menu()
		if GameState.state == "ready":
			draw_ready()
		if GameState.state == "finished":
			draw_finished()
		if GameState.state == "paused":
			draw_paused()
	# universal zoom control — always on top, every state, always unscaled
	for b in UI.zoom_ui_buttons:
		draw_button(b)
	var zoom_center_x: float = (UI.zoom_ui_buttons[0].x + UI.zoom_ui_buttons[1].x + UI.ZOOM_BTN_W) / 2.0
	text("ZOOM", zoom_center_x, UI.zoom_ui_buttons[0].y - 6.0, 9, Color("#9aa3b2"), "center", false)
	# tiny FPS readout, very top-right corner (pause-menu toggle). A 1px dark
	# shadow keeps it legible over the bright painted sky. Drawn above the HUD
	# timer (y=34) but under any modal.
	if GameState.show_fps:
		var fps_s := str(roundi(Engine.get_frames_per_second())) + " FPS"
		text(fps_s, 953.0, 15.0, 11, Color(0, 0, 0, 0.45), "right", false)
		text(fps_s, 952.0, 14.0, 11, Color("#e8e8f0"), "right", false)
	# a modal popup sits on top of absolutely everything and owns the clicks
	if Modal.active != null:
		draw_modal()
