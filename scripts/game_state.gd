# =========================================================================
# GAME STATE — direct port of the JS `Game` object + zoom helpers.
# (game.js sections 4 and ZOOM)
# =========================================================================
extends Node

var state := "menu"          # menu | ready | riding | finished | paused | edit
var prev_state := "menu"     # where 'paused' resumes back to
var pause_tab := "root"      # root | howto | tracks
var using_custom_track := false
var track_source_id = null   # String or null — library save the track was loaded from
var track_dirty := false     # current track has edits its source save doesn't
var ghost = null             # Dictionary or null — ghost of the current track's best run
var pitch_sens := 0.5        # player preference: pitch sensitivity (0.5 = tuned baseline)
var show_fps := false        # player preference: tiny FPS readout in the top-right
							 # corner (pause-menu toggle; persisted in settings.json)
var zoom_scale := 1.0        # CONTINUOUS zoom scale (1.0 = actual size, smaller =
							 # further out) — shared between riding and the editor.
							 # Tune._ready pushes the boot default; pinch zoom moves
							 # it freely between Tune.zoom_min_scale / zoom_max_scale,
							 # while - / = and the buttons walk Tune.ZOOM_LEVELS
var time := 0.0
var lap := 1                 # current lap, 1-based (a track's laps rule lives
							 # in Track.track_laps; the race ends when this
							 # crosses the flag ON the final lap)
var best = null              # float or null
var new_best := false
var crash_phase := "none"    # none | tumble | blink
var crash_t := 0.0
var toast_msg := ""          # HUD toast (flip bonus, stuck auto-reset), center screen
var toast_t := 0.0           # seconds of toast left — main._process fades it
var cam_x := 0.0
var cam_y := 60.0
# SKY CONTINUITY (seamless laps): lap_stitch teleports the camera by
# (−dx, +dy), which would make every parallax layer pop by its factor ×
# the jump. These offsets absorb each stitch's jump so the sky's view of
# the camera (cam + sky_off) stays continuous across every lap — full
# parallax on both axes, no seam. Reset with the race.
var sky_off_x := 0.0
var sky_off_y := 0.0
# VERTICAL GLUE (2026-07-22): the background is pinned vertically to the
# framing it has on the start pad, so descending tracks don't drift the
# horizon up off its bottom limit lap after lap. Holds the sky's vertical
# view of the camera (cam_y + sky_off_y) captured at ride start; main keeps
# it synced while state == "ready" and it freezes once riding begins.
# sky_draw uses it in place of the live camera y for the layers' vertical
# offset (when Tune.bg_glue_vertical) — horizontal parallax still tracks
# the live camera.
var sky_anchor_y := 60.0
var mouse_x := 0.5
var mouse_y := 0.65          # start in the "coast" zone
var mouse_px := 480.0        # raw pixel mouse position, REAL screen space (0..960/0..540),
var mouse_py := 270.0        # always unaffected by zoom

# references set by Main at boot (JS had these as globals next to `Game`)
var bike = null              # the Bike instance
var main = null              # the Main node
var render_alpha := 1.0      # physics-step interpolation factor for smooth rendering

# ---- ZOOM: ladder, pinch range and boot default are knobs in tune.gd ----
func current_scale() -> float:
	return zoom_scale

func visible_w() -> float:   # world px visible across the canvas width
	return 960.0 / current_scale()

func visible_h() -> float:
	return 540.0 / current_scale()

# clamp + apply a new zoom scale, keeping the world point under anchor_px
# (a REAL screen pixel, 0..960 / 0..540) fixed on screen — a pinch pivots
# around the fingers, button/key zoom around the screen center. In the
# editor the pan bounds re-clamp the camera afterwards; while riding the
# follow-cam simply eases on from wherever this leaves it.
func set_zoom(s: float, anchor_px := Vector2(480.0, 270.0)) -> void:
	var ns := clampf(s, Tune.zoom_min_scale, Tune.zoom_max_scale)
	if is_equal_approx(ns, zoom_scale):
		return
	cam_x += anchor_px.x / zoom_scale - anchor_px.x / ns
	cam_y += anchor_px.y / zoom_scale - anchor_px.y / ns
	zoom_scale = ns
	if state == "edit":
		TrackEditor.pan_to(cam_x, cam_y)   # respect the editor's pan bounds

# nearest ladder rung to the current (possibly pinched-in-between) scale,
# by LOG distance — scales are ratios, so 0.5 sits as far from 1.0 as 2.0
func nearest_zoom_index() -> int:
	var best := 0
	var best_d := INF
	for i in Tune.ZOOM_LEVELS.size():
		var d: float = absf(log(float(Tune.ZOOM_LEVELS[i])) - log(zoom_scale))
		if d < best_d:
			best_d = d
			best = i
	return best

# - / = and the on-screen buttons still walk the ladder: from a pinched
# in-between scale the first press snaps to the nearest rung in that
# direction, then further presses step rung to rung (index 0 = closest)
func zoom_in() -> void:
	var i := nearest_zoom_index()
	if float(Tune.ZOOM_LEVELS[i]) <= zoom_scale * 1.001:
		i -= 1   # already at (or closer than) the nearest rung: take the next one in
	set_zoom(float(Tune.ZOOM_LEVELS[clampi(i, 0, Tune.ZOOM_LEVELS.size() - 1)]))

func zoom_out() -> void:
	var i := nearest_zoom_index()
	if float(Tune.ZOOM_LEVELS[i]) >= zoom_scale * 0.999:
		i += 1   # already at (or further than) the nearest rung: take the next one out
	set_zoom(float(Tune.ZOOM_LEVELS[clampi(i, 0, Tune.ZOOM_LEVELS.size() - 1)]))

func fmt_time(t: float) -> String:
	var m := int(t / 60.0)
	var s := int(fmod(t, 60.0))
	var c := int(fmod(t * 100.0, 100.0))
	return "%d:%02d.%02d" % [m, s, c]
