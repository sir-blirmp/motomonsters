# =========================================================================
# SKY / BACKGROUND RENDERING — hand-painted parallax stack (2026-07-21).
# Replaced the old procedural bands/clouds/mountains/hills with three layers
# drawn UNDER the baked terrain, back to front:
#   1. a Godot GRADIENT   (reproduces bg_sky_1.png, a pure vertical gradient)
#   2. the SUN            (unchanged — the two soft circles it always had)
#   3. bg_distant_hills_1 (slow parallax — the far blue silhouette)
#   4. bg_arid_1          (faster parallax — the near arid range)
# Both texture layers are the artist's seamless 4112px-wide PNGs, tiled
# horizontally and bottom-anchored to a shared baseline; all the feel knobs
# live in Tune (the BACKGROUND ART block). Like the old sky this is a
# per-frame screen-space layer under the zoom scale: it reads the camera via
# sky_off_* so parallax glides straight through the lap-stitch seams.
# =========================================================================
extends Node2D

var tex_hills: Texture2D
var tex_arid: Texture2D

func _ready() -> void:
	# smoother downscale of the big source art; benefits automatically if the
	# PNGs are imported with mipmaps on (harmless otherwise — falls back to
	# plain linear)
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	tex_hills = load("res://assets/bg_distant_hills_2.png") as Texture2D
	tex_arid = load("res://assets/bg_arid_2.png") as Texture2D

func _draw() -> void:
	var s := GameState.current_scale()
	draw_set_transform_matrix(Transform2D().scaled(Vector2(s, s)))
	var vw := GameState.visible_w()
	var vh := GameState.visible_h()
	var wf := vw / 960.0
	var hf := vh / 540.0
	# the sky's view of the camera: sky_off absorbs each lap_stitch teleport
	# (seamless laps), so these stay continuous while cam_x/cam_y jump —
	# parallax glides straight through the seam on both axes
	var pcx := GameState.cam_x + GameState.sky_off_x
	var pcy := GameState.cam_y + GameState.sky_off_y

	# --- 1. sky gradient (fills the whole view; top->bot over bg_gradient_mid
	# of the height, then flat) -------------------------------------------
	var top_col: Color = Tune.bg_gradient_top
	var bot_col: Color = Tune.bg_gradient_bot
	draw_rect(Rect2(0.0, 0.0, vw, vh), bot_col)
	var grad_h: float = maxf(1.0, float(Tune.bg_gradient_mid) * vh)
	var nb := 48
	var band_h: float = grad_h / float(nb)
	for i in nb:
		var t := float(i) / float(nb)
		var c := top_col.lerp(bot_col, t)
		draw_rect(Rect2(0.0, t * grad_h, vw, band_h + 1.0), c)

	# --- 2. sun (unchanged) ----------------------------------------------
	draw_circle(Vector2(780.0 * wf, 84.0 * hf), 30.0, Color("#fff3c4"))
	draw_circle(Vector2(780.0 * wf, 84.0 * hf), 20.0, Color("#fffbe2"))

	# VERTICAL GLUE (2026-07-22): pin the layers' vertical offset to the
	# start-pad framing (GameState.sky_anchor_y) instead of the live camera y,
	# so a track that descends every lap can't drift the horizon up off its
	# bottom limit. Horizontal still rides the live camera (pcx) for full
	# parallax. Flip Tune.bg_glue_vertical off to restore the old live vertical
	# parallax.
	var vy: float = GameState.sky_anchor_y if Tune.bg_glue_vertical else pcy

	# --- 3+4. parallax texture layers, far to near ----------------------
	draw_bg_layer(tex_hills, float(Tune.bg_hills_px), float(Tune.bg_hills_py),
			float(Tune.bg_hills_yoff), pcx, vy, vw, hf)
	draw_bg_layer(tex_arid, float(Tune.bg_arid_px), float(Tune.bg_arid_py),
			float(Tune.bg_arid_yoff), pcx, vy, vw, hf)

# Tile one seamless background texture across the view: bottom-anchored to
# (bg_base_y + yoff), scaled by bg_scale * hf so it tracks zoom, and slid by
# the camera times this layer's parallax factor. Copies repeat every tile
# width to cover the whole visible span plus one for the wrap. `vy` is the
# vertical camera reference — the frozen start-pad anchor when the layers are
# glued, or the live camera y when they're not (see _draw); `pcx` is always
# the live horizontal camera so sideways parallax survives either way.
func draw_bg_layer(tex: Texture2D, px: float, py: float, yoff: float,
		pcx: float, vy: float, vw: float, hf: float) -> void:
	if tex == null:
		return
	var scl: float = float(Tune.bg_scale) * hf
	var wd: float = float(tex.get_width()) * scl
	var hd: float = float(tex.get_height()) * scl
	if wd <= 0.0:
		return
	var base_y: float = (float(Tune.bg_base_y) + yoff) * hf - vy * py
	var top_y: float = base_y - hd
	var off: float = fmod(pcx * px, wd)
	if off < 0.0:
		off += wd
	var x: float = -off
	while x < vw:
		draw_texture_rect(tex, Rect2(x, top_y, wd, hd), false)
		x += wd
