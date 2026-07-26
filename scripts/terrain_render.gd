# =========================================================================
# TERRAIN RENDERING — chunked and cached (terrain rework, milestone 1).
# The terrain body (dirt layers, surface crust, speckles) is baked into
# fixed-width chunk canvas items drawn in WORLD coordinates; camera and
# zoom are applied by this node's transform each frame, so panning and
# zooming never re-tessellate anything. Only chunks inside a dirtied range
# (Track.terrain_dirtied) rebuild — editor brush latency stays under one
# frame and runtime cost is independent of track size. Off-screen chunks
# are culled by the renderer for free.
# =========================================================================
extends Node2D

const CHUNK_W := 512.0   # world px per chunk — a tuning constant, NOT screen width

# SEAMLESS LAPS (2026-07-13): on a multi-lap track the world renders as a
# CYLINDER. The real course draws only inside [start_x, finish_x] (each
# chunk clips itself — see seam_role in Chunk._draw); everything past the
# flag and behind the start line is drawn by ECHO layers — plain Node2D
# containers of extra chunks, translated by exactly the lap_stitch delta
# (±dx, ∓dy). The view across a seam is therefore pixel-identical to what
# the world becomes after the stitch teleport, so the lap transition is
# invisible. Echo chunks bake at load / edit-exit like every other chunk —
# nothing ever rebakes mid-race. ECHO_SPAN covers the widest view a camera
# can push past a seam (Tune.zoom_min_scale 1/4 → vw 3840, + lead), with
# room to spare — it was 3072, sized for the old 1/3 farthest rung, and
# quietly fell behind when the ladder gained 1/4 (2026-07-19 catch). It
# must grow again if zoom_min_scale ever drops further.
const ECHO_SPAN := 4224.0

var chunks: Array[Chunk] = []
var echo_ahead: Node2D    # next lap's course, parked past the finish flag
var echo_behind: Node2D   # previous lap's course, parked behind the start line

func _ready() -> void:
	var count := int(ceilf(TrackEditor.EDIT_MAX_LEN / CHUNK_W))
	for i in count:
		var c := Chunk.new()
		c.x_lo = i * CHUNK_W
		c.x_hi = (i + 1) * CHUNK_W
		add_child(c)
		chunks.push_back(c)
	echo_ahead = Node2D.new()
	echo_behind = Node2D.new()
	add_child(echo_ahead)
	add_child(echo_behind)
	Track.terrain_dirtied.connect(on_terrain_dirtied)

# camera + zoom live in this node's transform: world -> screen is
# p_screen = (p_world - cam) * s, i.e. scale s with origin at -cam * s.
# Main updates the camera in ITS _process; as a child of Main this node's
# _process runs after, so the transform always uses the fresh camera.
func _process(_delta: float) -> void:
	var s := GameState.current_scale()
	transform = Transform2D(0.0, Vector2(s, s), 0.0,
			Vector2(-GameState.cam_x * s, -GameState.cam_y * s))
	# echo layers show only while a multi-lap track is being ridden — the
	# editor needs the true world, edges and all
	var seam := Track.track_laps > 1 and GameState.state != "edit"
	echo_ahead.visible = seam
	echo_behind.visible = seam

# rebake only the chunks the change touches (padded by the seam overlap,
# since a chunk also draws a few columns of its neighbors)
func on_terrain_dirtied(x_lo: float, x_hi: float) -> void:
	# + EDGE_MARGIN: a chunk also owns rough cut faces reaching slightly
	# past its padded window, so edits near a seam must rebake it too.
	# + the FADE INFLUENCE RADIUS: a baked column's band geometry reads
	# ground up to max(terrain_blend_shell, terrain_band_smooth) px away
	# (shell dilation samples / legacy slope window), and each of those
	# samples is itself a terrain_underground_smooth-wide average -- so an
	# edit moves band tops in columns up to their SUM away (~220 px on
	# current knobs), far past the old SEAM_PAD + EDGE_MARGIN (~25 px).
	# In the editor, partial dirties left the next chunk's bake STALE
	# inside that radius: fresh and stale columns met at the chunk seam
	# with band tops tens of px apart -- a full-height vertical streak at
	# 512 px cadence that survived until the next full rebake. That's why
	# streaks haunted EDIT MODE only: track load and edit-exit mark
	# everything dirty, so play mode always rebakes into agreement.
	var pad := float(Chunk.SEAM_PAD_COLS * Track.STEP) + Chunk.EDGE_MARGIN \
			+ Tune.terrain_underground_smooth \
			+ maxf(Tune.terrain_blend_shell, maxf(Tune.terrain_band_smooth, Track.STEP))
	for c in chunks:
		if c.x_hi + pad >= x_lo and c.x_lo - pad <= x_hi:
			c.queue_redraw()
	# a full-range dirty (track load / edit-mode exit — the moments geometry
	# and rules settle) re-aligns the lap-seam echoes to the new start/finish;
	# partial dirties just keep echo chunks whose SOURCE range was touched fresh
	if x_lo <= 0.0 and x_hi >= 1.0e8:
		configure_echoes()
	else:
		for lay in [echo_ahead, echo_behind]:
			for c in lay.get_children():
				if c.x_hi + pad >= x_lo and c.x_lo - pad <= x_hi:
					c.queue_redraw()

# park the echo layers at the lap-stitch offsets and (re)build their chunk
# sets. dx/dy here MUST mirror main.lap_stitch — the echo a rider sees
# across a seam has to be exactly the world the stitch teleports them into.
func configure_echoes() -> void:
	if Track.track_laps < 2:
		cover_echo(echo_ahead, "ahead", 0.0, -1.0)    # clears both layers
		cover_echo(echo_behind, "behind", 0.0, -1.0)
		return
	var dx := Track.finish_x - Track.start_x
	var dy := Track.ground_y_at(Track.start_x) - Track.ground_y_at(Track.finish_x)
	echo_ahead.position = Vector2(dx, -dy)
	echo_behind.position = Vector2(-dx, dy)
	cover_echo(echo_ahead, "ahead", Track.start_x, Track.start_x + ECHO_SPAN)
	cover_echo(echo_behind, "behind", maxf(0.0, Track.finish_x - ECHO_SPAN), Track.finish_x)

# resize an echo layer's chunk set to cover the SOURCE range [x_lo, x_hi]
# (the chunks draw source-region terrain; the layer's position moves it to
# the far side of the seam). x_hi < x_lo empties the layer.
func cover_echo(lay: Node2D, role: String, x_lo: float, x_hi: float) -> void:
	var i0 := maxi(0, int(floorf(x_lo / CHUNK_W)))
	var i1 := int(floorf(x_hi / CHUNK_W))
	var want := maxi(0, i1 - i0 + 1)
	while lay.get_child_count() > want:
		var extra := lay.get_child(lay.get_child_count() - 1)
		lay.remove_child(extra)
		extra.queue_free()
	while lay.get_child_count() < want:
		lay.add_child(Chunk.new())
	for k in want:
		var c: Chunk = lay.get_child(k)
		c.seam_role = role
		c.x_lo = float(i0 + k) * CHUNK_W
		c.x_hi = float(i0 + k + 1) * CHUNK_W
		c.queue_redraw()

# one fixed-width slice of terrain. _draw runs only when the chunk is
# dirtied — Godot caches the draw commands, so an untouched chunk costs
# nothing per frame no matter how detailed the ground is.
class Chunk:
	extends Node2D

	const SEAM_PAD_COLS := 3     # columns drawn past each edge so seams can't show
	# the dirt fill bottom is DYNAMIC now (unlimited-height rework): chunks
	# read Track.fill_bottom at bake time — always deeper than the camera
	# can see, requantized as the course's lowest point moves (a change
	# marks everything dirty, so every bake agrees)

	var x_lo := 0.0
	var x_hi := 0.0
	# which side of the lap seam this chunk lives on (seamless laps):
	#   "main"   — the real course; on a ridden multi-lap track it clips
	#              itself to [start_x, finish_x], the cylinder's one turn
	#   "ahead"  — echo of the course start, parked past the finish flag
	#              (clips to source x >= start_x)
	#   "behind" — echo of the course end, parked behind the start line
	#              (clips to source x <= finish_x)
	var seam_role := "main"

	# per-bake memo of ground_y_smooth(x): the underground-contour average
	# (a 9-tap, and ground_y_at loops every stroke) is otherwise recomputed
	# once per color band + once per texture slab for the SAME column, which
	# made bakes slow (laggy editor + long load). Cleared at the top of _draw.
	var gys_cache := {}

	# per-bake memo of the fully-dilated SHELL contour (surf_off_y at
	# off == Tune.terrain_blend_shell): every color band deeper than the
	# shell hangs a plain vertical (off - shell) below this one curve, so
	# ~20 deep bands per column would otherwise each re-run the widest
	# dilation kernel. Keyed like gys_cache; cleared at the top of _draw.
	var shell_cache := {}

	# horizontal sample spacing (px) of the shell dilation in shell_dil_y:
	# surface points every BLEND_GRID px out to +-off feed the rolling-disc
	# max. 16 px keeps the worst-case kernel at ~17 samples (each a
	# gys_cache dict hit) with sub-pixel scalloping on the swept arc.
	const BLEND_GRID := 16.0

	# UNDERGROUND ROCK TEXTURE (2026-07-22): one grayscale tile shared by
	# every chunk, laid over the dirt body down to Tune.terrain_tex_depth.
	# load() (not preload) + a null cache so a missing/renamed asset just
	# skips the overlay instead of breaking the whole script at compile.
	static var rock_tex: Texture2D = null
	static var rock_tex_tried := false
	const ROCK_TEX_PATH := "res://assets/terrain_texture_1.png"
	func rock_texture() -> Texture2D:
		if not rock_tex_tried:
			rock_tex_tried = true
			if ResourceLoader.exists(ROCK_TEX_PATH):
				rock_tex = load(ROCK_TEX_PATH)
		return rock_tex

	# DEEP UNDERGROUND TEXTURE (2026-07-22): the deep dirt below the crust
	# texture — the exposed rock around and under bored tunnels — was flat
	# color. This is its own tile so the user can author a distinct "deep
	# earth" texture later; until that file exists it FALLS BACK to the crust
	# tile, so the deep dirt matches the surface texture straight away. Same
	# load()-not-preload + null-cache guard so a missing asset just falls back.
	static var deep_tex: Texture2D = null
	static var deep_tex_tried := false
	const DEEP_TEX_PATH := "res://assets/terrain_deep_texture_1.png"
	func deep_texture() -> Texture2D:
		if not deep_tex_tried:
			deep_tex_tried = true
			if ResourceLoader.exists(DEEP_TEX_PATH):
				deep_tex = load(DEEP_TEX_PATH)
		return deep_tex if deep_tex != null else rock_texture()

	# GPU texture wrap so world-space UVs > 1 tile the rock seamlessly
	func _ready() -> void:
		texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED

	# deterministic "random" so dirt speckles don't flicker between bakes
	static func hash01(i: float) -> float:
		var s := sin(i * 127.1) * 43758.5453
		return s - floorf(s)

	# ---- rough cut faces (2026-07-13) ----
	# a void's dirt walls used to be laser-straight verticals; these strata
	# steps + the odd jutting rock nub make them read as broken earth.
	# Purely cosmetic — collision keeps the exact vertical skirt at the cut
	# x, so the jitter mostly bites INWARD (the bike can't lean on air).
	const EDGE_ROW_H := 14.0   # height of one strata step, px
	const EDGE_BITE := 9.0     # deepest a step bites into the dirt, px
	const EDGE_JUT := 3.5      # farthest a rock nub pokes past the face, px
	const EDGE_MARGIN := EDGE_BITE + EDGE_JUT   # widest a rough face can reach from its cut x
	const EDGE_MAX_ROWS := 130   # rough detail budget per face (~1800px below its
								 # top), then a straight drop to the fill bottom —
								 # keeps unlimited-depth bakes bounded
	# a tunnel-ceiling rock tooth never eats more than this fraction of the
	# local tube height — the bore stays readable however big the
	# Tune.tun_rock_depth dial is turned, and the tube polygon stays simple
	const TUN_ROCK_MAX_FRAC := 0.4

	# push a point only when it differs from the previous one — DUPLICATE
	# CONSECUTIVE VERTICES can make Godot's polygon triangulation give up
	# and draw NOTHING (the first rough-edge pass hit this: a whole
	# stroke's dirt body went invisible while its crust line and speckles,
	# drawn separately, floated in the void)
	static func push_pt(pts: PackedVector2Array, v: Vector2) -> void:
		if pts.is_empty() or pts[pts.size() - 1].distance_squared_to(v) > 0.0001:
			pts.push_back(v)

	# append the jagged points of a cut face at world x `ex`, walking DOWN
	# from `y_top` to `bot` (the fill bottom). `dir` is +1 when the dirt body lies to the
	# right of the edge (a stroke's left end), -1 when to the left. Offsets
	# are a pure function of ABSOLUTE strata row (ramping in over ~30px
	# below `y_safe`), so overlapping chunks at a seam carve the identical
	# face. `bite`/`jut` and `y_safe` are constrained by the caller so the
	# face can never cross the riding surface or the polygon's other side —
	# a self-intersection makes Godot's triangulation fail and draw NOTHING.
	static func append_rough_edge(pts: PackedVector2Array, ex: float, y_top: float, y_safe: float, dir: float, bite: float, jut: float, bot: float) -> void:
		var row := floorf(y_top / EDGE_ROW_H)
		var y := y_top
		var rows := 0
		while y < bot and rows < EDGE_MAX_ROWS:
			var y2 := minf((row + 1.0) * EDGE_ROW_H, bot)
			var h := hash01(ex * 0.173 + row * 12.9898)
			var off := h * bite
			if h > 0.82:   # the occasional embedded rock, jutting out
				off = -jut * hash01(ex * 0.377 + row * 7.31)
			off *= clampf((row * EDGE_ROW_H - y_safe) / 30.0, 0.0, 1.0)
			if y2 > y + 0.5:
				push_pt(pts, Vector2(ex + dir * off, y))
				push_pt(pts, Vector2(ex + dir * off, y2))
			y = y2
			row += 1.0
			rows += 1
		push_pt(pts, Vector2(ex, bot))

	# the lowest surface point (largest canvas y) within `w` px inward of a
	# cut at `ex` — the rough face stays straight until below this depth,
	# so where ground rises steeply into a cut its bites can't punch up
	# through the riding surface (found by polygon fuzzing after the
	# in-game "Invalid polygon data" reports)
	func edge_safe_y(ex: float, inward: float, w: float) -> float:
		var y := Track.ground_y_at(ex)
		var n := int(ceilf(w / Track.STEP)) + 1
		for i in range(1, n + 1):
			y = maxf(y, Track.ground_y_at(ex + inward * float(i * Track.STEP)))
		return y


	# canvas-y of a color band at world x, `off` px PERPENDICULAR below
	# the surface. Scaling the vertical drop by the local slope length
	# (sec of the surface angle) keeps a band's on-screen thickness
	# constant whether the ground is flat or a steep face — before this
	# the bands looked pinched on hillsides. The scale is capped
	# (Tune.terrain_slope_thicken_max) and the result clamped above the
	# fill bottom, so a near-vertical face can't drive a band off screen.
	# Stays a pure function of x, so the band polygon can't self-intersect.
	# the surface height at x, averaged over a +/-w window with triangular
	# weights, so the underground color bands hang from the BROAD contour of
	# the ground rather than every hand-drawn kink (which made the deep dirt
	# read as vertical rust streaks). w <= one step returns the raw surface,
	# so Tune.terrain_underground_smooth = 0 disables it. Pure function of x,
	# so the band polygons stay a function of x and can't self-intersect.
	func ground_y_smooth(x: float, w: float) -> float:
		if w <= Track.STEP:
			return Track.ground_y_at(x)
		# memoized per bake (gys_cache cleared at the top of _draw). Quantized
		# to 1px; the contour is low-frequency so the rounding is invisible.
		var key := int(round(x))
		if gys_cache.has(key):
			return gys_cache[key]
		var n := 4
		var step := w / float(n)
		var num := 0.0
		var den := 0.0
		for k in range(-n, n + 1):
			var wt := float(n + 1 - abs(k))
			num += wt * Track.ground_y_at(x + float(k) * step)
			den += wt
		var v := num / den
		gys_cache[key] = v
		return v

	func surf_off_y(x: float, off: float, bot: float) -> float:
		if off <= 0.0:
			return Track.ground_y_at(x)
		var shell: float = Tune.terrain_blend_shell
		if shell <= 0.5:
			# LEGACY slope-thickening path (terrain_blend_shell = 0): the
			# pre-2026-07-25 behaviour, kept byte-for-byte. Its lf multiplier
			# swings column to column beside cliffs -- that swing, scaled by
			# the full band depth, is what left the long light-brown streaks.
			# slope measured over a WIDE window (Tune.terrain_band_smooth), not
			# one step — a single-column kink in the hand-drawn crust otherwise
			# spikes the local slope and drives a deep spike straight down here,
			# so the bands "drip" a stalactite under every wobble. The wide
			# window fattens the bands with the OVERALL face angle instead.
			var us: float = Tune.terrain_underground_smooth
			var w: float = maxf(Tune.terrain_band_smooth, Track.STEP)
			# the thickening slope is read off the SAME smoothed contour the band
			# hangs from (below), not the raw crust: a hand-drawn kink otherwise
			# jitters the band THICKNESS too, and a deep band's offset multiplies
			# that jitter into vertical streaks. us = 0 falls back to the raw
			# surface, restoring the old look exactly.
			var sl := (ground_y_smooth(x + w, us) - ground_y_smooth(x - w, us)) / (2.0 * w)
			var lf := clampf(sqrt(1.0 + sl * sl), 1.0, maxf(Tune.terrain_slope_thicken_max, 1.0))
			# the band hangs from that SMOOTHED surface contour so the color seams
			# follow the broad hillside, not every hand-drawn kink -- otherwise the
			# deep dirt streaks vertically under each wobble. The base is clamped
			# UP to the true surface so in a concave dip the bands snap down
			# TOGETHER rather than a shallow one poking into the sky. Clamp the
			# shared BASE, not each band's result: clamping per band let a shallow
			# and a deep band both collapse onto the surface at a dip, giving
			# coincident polygon edges -> "triangulation failed". With a shared
			# base the bands stay strictly depth-ordered (bottom edge always below
			# the top), so no degenerate slab.
			var base := maxf(ground_y_smooth(x, us), Track.ground_y_at(x))
			return minf(base + off * lf, bot - 1.0)
		# SURFACE-FADE SHELL (2026-07-25): bands inside Tune.terrain_blend_shell
		# sit at a TRUE constant distance from the smoothed surface -- the
		# band top is the lower envelope of discs of radius `off` rolled
		# along the contour (shell_dil_y). On a uniform slope that equals the
		# old off*sqrt(1+sl^2) perpendicular-thickness look, but it stays put
		# on flats, wraps crests and cliff faces with one consistent margin,
		# and cannot streak: no per-column multiplier ever scales the full
		# band depth. Bands deeper than the shell hang plain vertical below
		# it (dark on dark down there; the fixed vertical gap keeps deep
		# bands strictly depth-ordered -- the triangulation-safety rule).
		if off <= shell:
			return minf(shell_dil_y(x, off), bot - 1.0)
		var key := int(round(x))
		var sy: float
		if shell_cache.has(key):
			sy = shell_cache[key]
		else:
			sy = shell_dil_y(x, shell)
			shell_cache[key] = sy
		return minf(sy + (off - shell), bot - 1.0)

	# rolling-disc dilation of the underground contour: the deepest point, at
	# this column, of any disc of radius `off` centered on a sampled surface
	# point within +-off horizontally. Samples every BLEND_GRID px; the
	# neighbor samples ride the SMOOTHED contour (each one a gys_cache dict
	# hit) -- sampling the raw crust here would re-import every hand-drawn
	# kink and cliff jump into every band as scallop stripes. Only the own-
	# column term is clamped up to the raw surface, which keeps the no-poke
	# guarantee (result >= ground_y_at(x) + off, never above the surface)
	# without letting a neighbor's raw jump into the kernel. Strictly
	# increasing in `off` (every term is, and terms only get added as off
	# grows), so bands can never invert or collide -- the coincident-edge
	# triangulation family stays impossible by construction.
	func shell_dil_y(x: float, off: float) -> float:
		var us: float = Tune.terrain_underground_smooth
		var best := maxf(ground_y_smooth(x, us), Track.ground_y_at(x)) + off
		var u := BLEND_GRID
		while u < off:
			var lift := sqrt(off * off - u * u)
			best = maxf(best, ground_y_smooth(x + u, us) + lift)
			best = maxf(best, ground_y_smooth(x - u, us) + lift)
			u += BLEND_GRID
		return best

	# one textured slab between two PERPENDICULAR-depth curves (top edge at
	# depth `topd`, bottom at `botd`) across [xa..xb], top colored `ctop`,
	# bottom `cbot` (draw_polygon blends between them — the depth fades ride
	# on those alphas). BOTH edges are sampled at the SAME x positions: the
	# old inline loops walked the top edge rightward from xa but the bottom
	# edge leftward from xb, so when (xb - xa) wasn't a multiple of STEP the
	# two chains had OFFSET breakpoints — on a near-vertical wall (a steep
	# hand-drawn stroke, or the elev_at jump where an overlapping stroke
	# ends mid-span) the offset let a thin slab's bottom edge start its
	# dive/climb a couple px before the top edge and CROSS it. That
	# self-intersection is what spammed "Invalid polygon data,
	# triangulation failed" at draw_polygon while drawing terrain in edit
	# mode (and preceded the 2026-07-18 crash). On a shared grid the edges
	# are compared at identical breakpoints, bottom stays strictly below
	# top between them, and the polygon is simple by construction.
	# Columns where the two edges still pinch together (paranoia: e.g. the
	# fill-bottom clamp in surf_off_y) split the slab into separate runs —
	# the tunnel-tube pattern — instead of drawing a degenerate sliver.
	func draw_depth_slab(xa: float, xb: float, topd: float, botd: float, ctop: Color, cbot: Color, tex: Texture2D, tw: float, th: float, bot: float) -> void:
		if xb - xa < 0.001:
			return
		var xs := PackedFloat32Array()
		var sx := xa
		while sx <= xb:
			xs.push_back(sx)
			sx += Track.STEP
		if xs[xs.size() - 1] < xb - 0.001:
			xs.push_back(xb)
		var n := xs.size()
		if n < 2:
			return
		var yt := PackedFloat32Array()
		var yb := PackedFloat32Array()
		yt.resize(n)
		yb.resize(n)
		for i in n:
			yt[i] = surf_off_y(xs[i], topd, bot)
			yb[i] = maxf(surf_off_y(xs[i], botd, bot), yt[i])
		var i0 := -1
		for i in n + 1:
			var col_open := i < n and yb[i] - yt[i] > 0.5
			if col_open and i0 < 0:
				i0 = i
			elif not col_open and i0 >= 0:
				draw_slab_run(xs, yt, yb, i0, i - 1, ctop, cbot, tex, tw, th)
				i0 = -1

	# one contiguous run [i0..i1] of a depth slab with real height, tapered
	# to a pinch point one column past each end (when one exists) so a
	# split slab closes to a clean point instead of a hard vertical edge
	func draw_slab_run(xs: PackedFloat32Array, yt: PackedFloat32Array, yb: PackedFloat32Array, i0: int, i1: int, ctop: Color, cbot: Color, tex: Texture2D, tw: float, th: float) -> void:
		var pts := PackedVector2Array()
		var cols := PackedColorArray()
		if i0 > 0:
			pts.push_back(Vector2(xs[i0 - 1], yt[i0 - 1]))
			cols.push_back(ctop)
		for i in range(i0, i1 + 1):
			var vt := Vector2(xs[i], yt[i])
			if pts.is_empty() or pts[pts.size() - 1].distance_squared_to(vt) > 0.0001:
				pts.push_back(vt)
				cols.push_back(ctop)
		if i1 < xs.size() - 1:
			var vp := Vector2(xs[i1 + 1], yt[i1 + 1])
			if pts[pts.size() - 1].distance_squared_to(vp) > 0.0001:
				pts.push_back(vp)
				cols.push_back(cbot)
		for i in range(i1, i0 - 1, -1):
			var vb := Vector2(xs[i], yb[i])
			if pts[pts.size() - 1].distance_squared_to(vb) > 0.0001:
				pts.push_back(vb)
				cols.push_back(cbot)
		if pts.size() >= 3 and pts[pts.size() - 1].distance_squared_to(pts[0]) < 0.0001:
			pts.remove_at(pts.size() - 1)
			cols.remove_at(cols.size() - 1)
		if pts.size() < 3:
			return
		var uvs := PackedVector2Array()
		uvs.resize(pts.size())
		for i in pts.size():
			uvs[i] = Vector2(pts[i].x / tw, pts[i].y / th)
		draw_polygon(pts, cols, uvs, tex)

	# rock-texture opacity multiplier at PERPENDICULAR depth `d`, so the
	# overlay fades OUT to nothing over the last Tune.terrain_tex_fade px
	# instead of ending in a hard line. 1.0 down to (tdepth - fade), then a
	# linear ramp to 0.0 at tdepth. fade <= 0 restores the old hard cut. It's
	# a pure function of absolute depth, so it stays continuous across the
	# per-band slabs (each slab just samples it at its own top/bottom depth).
	static func tex_fade_alpha(d: float, tdepth: float, fade: float) -> float:
		if fade <= 0.5:
			return 1.0
		var start := tdepth - fade
		if d <= start:
			return 1.0
		return clampf((tdepth - d) / fade, 0.0, 1.0)

	# TRUE while the dirt should bake PLAIN AND FAST (Tune.editor_fast_terrain
	# in Edit Mode): terrain_bands collapses the gradient to hard steps and
	# _draw skips both texture overlays. Mode changes rebake every chunk
	# (enter/exit both mark_all_dirty), so a state-dependent bake stays
	# consistent -- the same contract right_cut already relies on.
	func fx_off() -> bool:
		return Tune.editor_fast_terrain and GameState.state == "edit"

	# the ground body's color STEPS, shallow->deep, as [perp_depth_px,
	# Color]. Three hard steps by default (Tune.terrain_step*), or — when
	# Tune.terrain_gradient > 0 — many fine sub-steps whose colors blend
	# the hard steps into a smooth vertical gradient. Drawn painter-style
	# by the caller: each band fills from its depth down to the fill
	# bottom over the shallower one, so the visible color in a slab is
	# that slab's top band. The first entry is ALWAYS depth 0 (the body
	# that also shows at rough cut faces) — the caller relies on it.
	func terrain_bands() -> Array:
		var c1: Color = Tune.terrain_step1_col
		var c2: Color = Tune.terrain_step2_col
		var c3: Color = Tune.terrain_step3_col
		var d2: float = maxf(Tune.terrain_step2_depth, 1.0)
		var d3: float = maxf(Tune.terrain_step3_depth, d2 + 1.0)
		var g: float = clampf(Tune.terrain_gradient, 0.0, 1.0)
		if fx_off():
			g = 0.0   # editor fast path: classic hard steps, no gradient sub-bands
		# optional 4th, darker "very deep" step below step 3 (Tune.terrain_deep_step_on)
		var deep_on: bool = Tune.terrain_deep_step_on
		var c4: Color = Tune.terrain_step4_col
		var d4: float = maxf(Tune.terrain_step4_depth, d3 + 1.0)
		var deep_end: float = d4 if deep_on else d3
		if g <= 0.001:
			if deep_on:
				return [[0.0, c1], [d2, c2], [d3, c3], [d4, c4]]
			return [[0.0, c1], [d2, c2], [d3, c3]]
		var res: float = clampf(Tune.terrain_grad_res, 2.0, deep_end)
		var bands := []
		var d := 0.0
		while d < deep_end - 0.001:
			var mid: float = minf(d + res * 0.5, deep_end)
			bands.push_back([d, terrain_step_color(mid, c1, c2, c3, c4, d2, d3, d4, deep_on, g)])
			d += res
		if deep_on:
			bands.push_back([d4, c4])   # solid very-deep color from here to the bottom
		else:
			bands.push_back([d3, c3])   # solid deep color from here to the bottom
		return bands

	# color at perpendicular depth `d`: the hard 3-step color lerped
	# toward the smooth surface->deep gradient by `g` (0 = hard steps,
	# 1 = pure gradient)
	func terrain_step_color(d: float, c1: Color, c2: Color, c3: Color, c4: Color, d2: float, d3: float, d4: float, deep_on: bool, g: float) -> Color:
		var hard: Color
		var smooth: Color
		if d < d2:
			hard = c1
			smooth = c1.lerp(c2, clampf(d / d2, 0.0, 1.0))
		elif d < d3:
			hard = c2
			smooth = c2.lerp(c3, clampf((d - d2) / (d3 - d2), 0.0, 1.0))
		elif deep_on and d < d4:
			hard = c3
			smooth = c3.lerp(c4, clampf((d - d3) / (d4 - d3), 0.0, 1.0))
		elif deep_on:
			hard = c4
			smooth = c4
		else:
			hard = c3
			smooth = c3
		return hard.lerp(smooth, g)

	func draw_ceil_shadow(ceil: PackedVector2Array, flr_y: PackedFloat32Array) -> void:
		# soft "inner shadow" band under a tunnel's rocky ceiling teeth, dialed
		# like a Photoshop inner shadow: tunnel_ceiling_shade_distance pushes the
		# dark leading edge below the teeth, tunnel_ceiling_shade_softness is how
		# far it fades into the tube, _opacity is its darkness. Drawn as a vertical-
		# gradient polygon (dark leading edge -> transparent); both edges are
		# functions of x so it stays triangulation-safe, clamped above the floor so
		# it never spills past the bore.
		if ceil.size() < 2:
			return
		var op: float = clampf(Tune.tunnel_ceiling_shade_opacity, 0.0, 1.0)
		if op <= 0.001:
			return
		var dist: float = Tune.tunnel_ceiling_shade_distance
		var soft: float = maxf(Tune.tunnel_ceiling_shade_softness, 1.0)
		var col: Color = Tune.tunnel_ceiling_shade
		var ctop := Color(col.r, col.g, col.b, op)
		var cbot := Color(col.r, col.g, col.b, 0.0)
		var poly := PackedVector2Array()
		var cols := PackedColorArray()
		# leading (dark) edge, L->R: `distance` below the teeth, never past the floor
		for i in ceil.size():
			var ty: float = minf(ceil[i].y + dist, flr_y[i] - 1.0)
			var vt := Vector2(ceil[i].x, ty)
			if poly.is_empty() or poly[poly.size() - 1].distance_squared_to(vt) > 0.0001:
				poly.push_back(vt)
				cols.push_back(ctop)
		# trailing (faded) edge, R->L: `softness` deeper, clamped above the floor
		for i in range(ceil.size() - 1, -1, -1):
			var ty2: float = minf(ceil[i].y + dist, flr_y[i] - 1.0)
			var by: float = maxf(minf(ceil[i].y + dist + soft, flr_y[i] - 1.0), ty2)
			var vb := Vector2(ceil[i].x, by)
			if poly.is_empty() or poly[poly.size() - 1].distance_squared_to(vb) > 0.0001:
				poly.push_back(vb)
				cols.push_back(cbot)
		if poly.size() >= 3 and poly[poly.size() - 1].distance_squared_to(poly[0]) < 0.0001:
			poly.remove_at(poly.size() - 1)
			cols.remove_at(cols.size() - 1)
		if poly.size() >= 3:
			draw_polygon(poly, cols)

	# is elevation `e` at world x strictly inside some OTHER platform's
	# rock body? Decides which stretches of a blob's seam/crust lines are
	# interior to the merged mass and stay undrawn. is_same() compares by
	# identity, not content; the half-px slack keeps coincident surfaces —
	# two strokes drawn along the same line — from flickering each other out.
	func plat_rock_covers(exclude: Dictionary, wx: float, e: float) -> bool:
		for q in Track.platforms:
			if is_same(q, exclude):
				continue
			var qtop: PackedFloat32Array = q.top
			var qx0: float = q.x0
			var j := int(roundf((wx - qx0) / Track.STEP))
			if j < 0 or j > qtop.size() - 1:
				continue
			if qtop[j] >= e + 0.5 and Track.platform_bot_elev(q, j) <= e - 0.5:
				return true
		return false

	func _draw() -> void:
		# tripwire: nothing should ever dirty terrain during a race — every
		# dirty trigger is edit-mode or load-time. If this line prints while
		# riding, the chunking IS the bug: report the message.
		if GameState.state == "riding":
			print("[diag] chunk rebake DURING RIDING (x %d..%d)  t=%d ms" % [
					int(x_lo), int(x_hi), Time.get_ticks_msec()])
		gys_cache.clear()
		shell_cache.clear()
		var pad := float(SEAM_PAD_COLS * Track.STEP)
		var x0 := x_lo - pad
		var x1 := x_hi + pad
		# ---- lap-seam clip (seamless laps): the world of a ridden multi-lap
		# track is a cylinder [start_x, finish_x]. Main chunks stop at the
		# seams (straight sides — both ends continue into an echo at exactly
		# matching column heights); echo chunks clip to their source side so
		# they never repaint the real course. Baked in, like everything here:
		# mode changes and loads rebake the world, races never do.
		var clip_lo := -1.0e9
		var clip_hi := 1.0e9
		match seam_role:
			"ahead":
				clip_lo = Track.start_x
			"behind":
				clip_hi = Track.finish_x
			_:
				if Track.track_laps > 1 and GameState.state != "edit":
					clip_lo = Track.start_x
					clip_hi = Track.finish_x
		x0 = maxf(x0, clip_lo)
		x1 = minf(x1, clip_hi)
		if x0 >= x1:
			return
		# floating platforms (surface-line rework, 2026-07-13): each blob
		# carries only its landable top polyline; the rock body below is
		# derived here (Track.platform_bot_elev — fixed depth, jagged
		# teeth, pinched ends). Overlapping bodies must read as ONE merged
		# mass, so every blob's fill draws first, then each blob's seam and
		# crust lines draw only where no OTHER blob's rock covers them — no
		# geometric union needed, the outlines just go quiet inside the
		# merged interior. Art only — collision reads the tops via
		# platform_contact.
		# LAYERING (2026-07-13): platforms draw BEFORE the ground, so drawn
		# ground covers any platform it swallows — burying a platform hides
		# it without deleting it; dig the dirt back away and it reappears.
		# (In edit mode the green surface chrome still shows through, so
		# buried platforms stay findable and erasable.)
		var clips := []   # {pl, ja, jb, bots} per blob visible in this chunk
		for pl in Track.platforms:
			var top: PackedFloat32Array = pl.top
			var px0: float = pl.x0
			var px1 := px0 + float(top.size() - 1) * Track.STEP
			var pa := maxf(x0, px0)
			var pb := minf(x1, px1)
			if pa > pb:
				continue
			var ja := int(roundf((pa - px0) / Track.STEP))
			var jb := int(roundf((pb - px0) / Track.STEP))
			if jb - ja < 1:
				continue
			var bots := PackedFloat32Array()
			bots.resize(jb - ja + 1)
			for j in range(ja, jb + 1):
				bots[j - ja] = Track.platform_bot_elev(pl, j)
			clips.push_back({"pl": pl, "ja": ja, "jb": jb, "bots": bots})
		for cl in clips:
			var pl: Dictionary = cl.pl
			var top: PackedFloat32Array = pl.top
			var px0: float = pl.x0
			var ja: int = cl.ja
			var jb: int = cl.jb
			var bots: PackedFloat32Array = cl.bots
			# push_pt, not push_back: at a platform's pinched tips top == bot,
			# and the duplicate vertices are the same triangulation hazard
			# the rough cut faces hit
			var body := PackedVector2Array()
			for j in range(ja, jb + 1):
				push_pt(body, Vector2(px0 + float(j * Track.STEP), Track.BASE_Y - top[j]))
			for j in range(jb, ja - 1, -1):
				push_pt(body, Vector2(px0 + float(j * Track.STEP), Track.BASE_Y - bots[j - ja]))
			if body.size() >= 3 and body[body.size() - 1].distance_squared_to(body[0]) < 0.0001:
				body.remove_at(body.size() - 1)
			if body.size() >= 3:
				draw_colored_polygon(body, Color("#7c4a2b"))
		for cl in clips:
			var pl: Dictionary = cl.pl
			var top: PackedFloat32Array = pl.top
			var px0: float = pl.x0
			var ja: int = cl.ja
			var jb: int = cl.jb
			var bots: PackedFloat32Array = cl.bots
			# darker seam hugging the underside, broken where another blob's
			# rock swallows it
			var run := PackedVector2Array()
			for j in range(ja, jb + 1):
				var wx := px0 + float(j * Track.STEP)
				var be := bots[j - ja]
				if plat_rock_covers(pl, wx, be):
					if run.size() >= 2:
						draw_polyline(run, Color("#573823"), 4.0)
					run = PackedVector2Array()
					continue
				run.push_back(Vector2(wx, Track.BASE_Y - be - 2.0))
			if run.size() >= 2:
				draw_polyline(run, Color("#573823"), 4.0)
			# the packed lighter crust riding the landable top, same rule
			run = PackedVector2Array()
			for j in range(ja, jb + 1):
				var wx := px0 + float(j * Track.STEP)
				var te := top[j]
				if plat_rock_covers(pl, wx, te):
					if run.size() >= 2:
						draw_polyline(run, Color("#c98f55"), 5.0)
					run = PackedVector2Array()
					continue
				run.push_back(Vector2(wx, Track.BASE_Y - te + 2.0))
			if run.size() >= 2:
				draw_polyline(run, Color("#c98f55"), 5.0)
		# terrain is drawn PER STROKE (milestone 2: gaps): each stroke's
		# dirt body is clipped to its own coverage, and its polygon sides
		# fall vertically at cut edges — the void between strokes gets
		# nothing at all. Fills overlap neighbor chunks by the pad; they're
		# opaque, identical geometry, so the overlap is invisible.
		for st in Track.strokes:
			var e: PackedFloat32Array = st.elevs
			var sx0: float = st.x0
			var sx1 := sx0 + float(e.size() - 1) * Track.STEP
			# a stroke end within EDGE_MARGIN of the padded window is a
			# genuine cut face (a void wall or the track's end): this chunk
			# draws it rough, clipping to the TRUE end even slightly outside
			# its window — if ownership stopped at the window edge, a
			# neighbor's straight padded side could land inside the rough
			# face's bite zone and paint a flat wall over it (the
			# sometimes-straight-edge glitch). A stroke continuing well past
			# the window keeps a straight side, which now sits ≥ EDGE_MARGIN
			# from any real end, safely under the neighbor's opaque fill.
			# ...but a stroke end sitting on the WORLD BOUNDARY is not a cut
			# face — it's the edge of the map. It draws a plain straight
			# side, flush with the screen when the camera is pinned there
			# (the rough bites were opening sky slivers along screen-left).
			# The right boundary only applies outside edit mode: track_len
			# is the play-time world edge, but while editing the course end
			# is a real cut mid-canvas. Mode changes rebake everything, so
			# the state-dependent bake stays consistent.
			var left_cut := sx0 >= x0 - EDGE_MARGIN and sx0 > 0.5
			var right_cut := sx1 <= x1 + EDGE_MARGIN \
					and (GameState.state == "edit" or sx1 < Track.track_len - 0.5)
			var a := (sx0 if left_cut else maxf(x0, sx0))
			var b := (sx1 if right_cut else minf(x1, sx1))
			if a > b:
				continue
			# the bite is capped by the DRAWN span — not the stroke width —
			# so a face next to a window-clipped straight side can't reach
			# across and cross it (a thin drawn sliver is the fuzz-found
			# self-intersection case)
			var bite := clampf((b - a) * 0.5 - 1.0, 0.0, EDGE_BITE)
			var jut := minf(EDGE_JUT, bite)
			var safe_l := edge_safe_y(a, 1.0, bite) if left_cut else 0.0
			var safe_r := edge_safe_y(b, -1.0, bite) if right_cut else 0.0
			var bot: float = Track.fill_bottom
			# ONLY the body layer (index 0, the full light fill) gets the
			# rough face — the deeper color bands stop EDGE_MARGIN short of
			# a cut instead, so they can never peek past the carved edge
			# (their own rough corners were the other self-intersection
			# family). The face therefore shows the lighter body color,
			# reading as fresh-cut dirt.
			# color STEPS come from Tune now (terrain_bands): either three
			# hard bands or, with Tune.terrain_gradient > 0, many fine sub-
			# bands blending into a smooth vertical gradient. Depths are
			# PERPENDICULAR — surf_off_y fattens each band's vertical drop by
			# the local slope so the on-screen thickness stays constant on
			# steep faces (was pinched before, 2026-07-22).
			var layers := terrain_bands()
			for li in layers.size():
				var off: float = layers[li][0]
				var col: Color = layers[li][1]
				var pts := PackedVector2Array()
				if li == 0:
					# body layer: off is always 0, so it follows the surface
					# exactly and is the only band that carries the rough cut
					# face down to the fill bottom
					var x := a
					while x <= b:
						push_pt(pts, Vector2(x, Track.ground_y_at(x)))
						x += Track.STEP
					push_pt(pts, Vector2(b, Track.ground_y_at(b)))
					if right_cut:
						append_rough_edge(pts, b, Track.ground_y_at(b), safe_r, -1.0, bite, jut, bot)
					else:
						push_pt(pts, Vector2(b, bot))
					if left_cut:
						var edge := PackedVector2Array()
						append_rough_edge(edge, a, Track.ground_y_at(a), safe_l, 1.0, bite, jut, bot)
						edge.reverse()
						for p in edge:
							push_pt(pts, p)
					else:
						push_pt(pts, Vector2(a, bot))
					# a closing vertex equal to the first is the same
					# triangulation hazard as a consecutive duplicate
					if pts.size() >= 3 and pts[pts.size() - 1].distance_squared_to(pts[0]) < 0.0001:
						pts.remove_at(pts.size() - 1)
				else:
					var la := (a + EDGE_MARGIN) if left_cut else a
					var lb := (b - EDGE_MARGIN) if right_cut else b
					if la > lb:
						continue
					pts.push_back(Vector2(la, bot))
					var x := la
					while x <= lb:
						push_pt(pts, Vector2(x, surf_off_y(x, off, bot)))
						x += Track.STEP
					push_pt(pts, Vector2(lb, surf_off_y(lb, off, bot)))
					push_pt(pts, Vector2(lb, bot))
				if pts.size() >= 3:
					draw_colored_polygon(pts, col)
			# UNDERGROUND ROCK TEXTURE overlay (MULTIPLY): the grayscale rock tile
			# modulated OVER the dirt bands from the surface down to
			# Tune.terrain_tex_depth. GDScript 2D has no per-primitive blend mode,
			# so "multiply" is done by MODULATE: each depth slab is drawn textured
			# and TINTED by that slab's band color, so the pixel = band_color ×
			# rock_luma — the dirt color shows THROUGH the rock. terrain_tex_strength
			# is the layer opacity (alpha over the flat band already drawn beneath =
			# multiply strength). UVs are a LINEAR function of world position, so the
			# tiling is seam-free across chunks and any triangulation samples it
			# identically. Each slab insets EDGE_MARGIN at cuts like the deeper bands
			# so its straight side can never cross a rough face. The overlay FADES
			# OUT over the last Tune.terrain_tex_fade px (per-vertex alpha via
			# tex_fade_alpha) so the texture dissolves into the plain deep dirt
			# instead of ending in a hard line.
			var rtex := rock_texture()
			if Tune.terrain_tex_on and not fx_off() and rtex != null and Tune.terrain_tex_depth > 0.5:
				var tstr: float = clampf(Tune.terrain_tex_strength, 0.0, 1.0)
				var tdepth: float = Tune.terrain_tex_depth
				var tfade: float = maxf(Tune.terrain_tex_fade, 0.0)
				var tw: float = maxf(Tune.terrain_tex_tile, 16.0)
				var th: float = tw * float(rtex.get_height()) / maxf(float(rtex.get_width()), 1.0)
				var tla := (a + EDGE_MARGIN) if left_cut else a
				var tlb := (b - EDGE_MARGIN) if right_cut else b
				if tlb > tla and tstr > 0.0:
					var tbands := terrain_bands()
					for bi in tbands.size():
						var topd: float = tbands[bi][0]
						if topd >= tdepth:
							break
						var botd: float = tdepth
						if bi + 1 < tbands.size():
							botd = minf(float(tbands[bi + 1][0]), tdepth)
						if botd - topd < 0.5:
							continue
						var bcol: Color = tbands[bi][1]
						# Per-vertex alpha so the overlay FADES OUT with depth
						# (Tune.terrain_tex_fade) instead of ending in a hard
						# line: the slab's top edge sits at depth topd, its
						# bottom edge at botd, and draw_polygon interpolates the
						# alpha between them. tex_fade_alpha is a pure function of
						# absolute depth, so the fade stays continuous across
						# adjacent slabs. Geometry is built by draw_depth_slab —
						# both edges on ONE shared x grid (offset grids let the
						# edges cross on steep walls: the triangulation-failed
						# spam, 2026-07-25).
						var atop := tstr * tex_fade_alpha(topd, tdepth, tfade)
						var abot := tstr * tex_fade_alpha(botd, tdepth, tfade)
						var ctop := Color(bcol.r, bcol.g, bcol.b, atop)
						var cbot := Color(bcol.r, bcol.g, bcol.b, abot)
						draw_depth_slab(tla, tlb, topd, botd, ctop, cbot, rtex, tw, th, bot)
			# DEEP UNDERGROUND TEXTURE: the exposed dirt BELOW the crust
			# texture — the deep rock around and under bored tunnels — was
			# flat step3 color while the surface carried grain. Lay the deep
			# tile over it (its own asset, falling back to the crust tile
			# until a distinct one is authored), tinted by the deep band
			# color, from where the crust has faded out down to the fill
			# bottom, so the deep dirt reads as the same rock as the surface.
			# It CROSSFADES with the crust over the crust's fade band
			# [terrain_tex_depth - terrain_tex_fade .. terrain_tex_depth]: the
			# deep layer ramps 0->full there as the crust ramps full->0, so
			# there's no hard line where one texture hands to the other (and
			# once a distinct deep tile exists, the two blend). Top edge uses
			# surf_off_y (constant perp depth on steep faces) and insets
			# EDGE_MARGIN at cuts like the deeper color bands.
			var dtex := deep_texture()
			if Tune.terrain_deep_tex_on and not fx_off() and dtex != null:
				var dstr: float = clampf(Tune.terrain_deep_tex_strength, 0.0, 1.0)
				var dfade: float = maxf(Tune.terrain_tex_fade, 0.0)
				var dtop: float = maxf(Tune.terrain_tex_depth - dfade, 0.0)
				var dfull: float = maxf(Tune.terrain_tex_depth, dtop)
				var dcol: Color = Tune.terrain_step3_col
				var dtw: float = maxf(Tune.terrain_deep_tex_tile, 16.0)
				var dth: float = dtw * float(dtex.get_height()) / maxf(float(dtex.get_width()), 1.0)
				var dla := (a + EDGE_MARGIN) if left_cut else a
				var dlb := (b - EDGE_MARGIN) if right_cut else b
				if dlb > dla and dstr > 0.0:
					# (1) CROSSFADE slab dtop..dfull: per-vertex alpha ramps
					# 0 -> full as the crust texture ramps full -> 0 here.
					# Same shared-grid slab builder as the crust slabs (offset
					# top/bottom grids could cross on steep walls).
					if dfull - dtop > 0.5:
						var xctop := Color(dcol.r, dcol.g, dcol.b, 0.0)
						var xcbot := Color(dcol.r, dcol.g, dcol.b, dstr)
						draw_depth_slab(dla, dlb, dtop, dfull, xctop, xcbot, dtex, dtw, dth, bot)
					# (2) FULL deep fill dfull..fill-bottom at constant strength
					var fp := PackedVector2Array()
					var fux := dla
					while fux <= dlb:
						push_pt(fp, Vector2(fux, surf_off_y(fux, dfull, bot)))
						fux += Track.STEP
					push_pt(fp, Vector2(dlb, surf_off_y(dlb, dfull, bot)))
					push_pt(fp, Vector2(dlb, bot))
					push_pt(fp, Vector2(dla, bot))
					if fp.size() >= 3 and fp[fp.size() - 1].distance_squared_to(fp[0]) < 0.0001:
						fp.remove_at(fp.size() - 1)
					if fp.size() >= 3:
						var fuv := PackedVector2Array()
						fuv.resize(fp.size())
						for si in fp.size():
							fuv[si] = Vector2(fp[si].x / dtw, fp[si].y / dth)
						draw_colored_polygon(fp, Color(dcol.r, dcol.g, dcol.b, dstr), fuv, dtex)
			# packed lighter dirt along this stroke's riding surface
			var surf := PackedVector2Array()
			var sx := a
			while sx <= b:
				surf.push_back(Vector2(sx, Track.ground_y_at(sx) + 2.0))
				sx += Track.STEP
			surf.push_back(Vector2(b, Track.ground_y_at(b) + 2.0))
			if surf.size() >= 2:
				draw_polyline(surf, Tune.terrain_surface_col, maxf(Tune.terrain_surface_thickness, 0.1))
		# TUNNELS: dark bored tubes drawn OVER the ground fill so they read
		# as carved out of the hillside. A tube is the area between the
		# floor curve and a ceiling Tune.tunnel_h above it — with the ceiling
		# clamped down to the ground surface, so the mouths blend into the
		# hillside exactly where the floor meets it (the mockup look: the
		# dark shape widens out of the slope). Art only — collision reads
		# the floor via Track.tunnel_at / tunnel_floor_y.
		# The tube is drawn as RUNS of columns with real height: where the
		# clamp pinches the tube shut (at the mouths, or a floor pinned to
		# the surface mid-span) the polygon would double back over itself —
		# the same self-intersection family that made triangulation fail
		# silently in the rough-edge pass — so pinched columns split the
		# tube instead, each run pinching to a clean point at its ends.
		for tn in Track.tunnels:
			var flr: PackedFloat32Array = tn.flr
			var tx0: float = tn.x0
			var tx1 := tx0 + float(flr.size() - 1) * Track.STEP
			var ta := maxf(x0, tx0)
			var tb := minf(x1, tx1)
			if ta > tb:
				continue
			var tja := int(roundf((ta - tx0) / Track.STEP))
			var tjb := int(roundf((tb - tx0) / Track.STEP))
			if tjb - tja < 1:
				continue
			# precompute floor + clamped ceiling per visible column
			var fys := PackedFloat32Array()
			var cys := PackedFloat32Array()
			fys.resize(tjb - tja + 1)
			cys.resize(tjb - tja + 1)
			for j in range(tja, tjb + 1):
				var wx := tx0 + float(j * Track.STEP)
				var fy: float = Track.BASE_Y - flr[j]
				# constant PERPENDICULAR clearance — steep sections stay as
				# wide as flat ones (tunnel_ceil_y stretches by the slope)
				var cy2: float = Track.tunnel_ceil_y(tn, wx)
				if Track.has_ground_at(wx):
					cy2 = maxf(cy2, Track.ground_y_at(wx))
				cys[j - tja] = minf(cy2, fy)
				fys[j - tja] = fy
			# ROCKY CEILING (2026-07-17): the platform undersides' jagged
			# teeth, flipped — rock hangs DOWN from the tube's ceiling. The
			# dark fill simply stops short where a tooth juts, so the ground
			# dirt already painted behind reads as broken rock overhead.
			# Keyed by ABSOLUTE column (Track.tunnel_jag, same scheme as
			# plat_jag) so every bake and reload regrows identical teeth.
			# Teeth scale away as the tube pinches at a mouth and are capped
			# to a fraction of the local height (TUN_ROCK_MAX_FRAC). Art
			# only: containment and the eraser still read the smooth
			# tunnel_ceil_y, and tunnels have no ceiling collider at all.
			var rys := PackedFloat32Array()
			rys.resize(tjb - tja + 1)
			var tcol0 := int(roundf(tx0 / Track.STEP))
			for j in range(tja, tjb + 1):
				var avail := maxf(fys[j - tja] - cys[j - tja], 0.0)
				var rock: float = Tune.tun_rock_depth * Track.tunnel_jag(tcol0 + j)
				rys[j - tja] = cys[j - tja] + minf(rock, avail * TUN_ROCK_MAX_FRAC)
			var j2 := 0
			var cols := tjb - tja + 1
			while j2 < cols:
				if fys[j2] - cys[j2] <= 0.5:
					j2 += 1
					continue
				var ra := j2
				while j2 < cols and fys[j2] - cys[j2] > 0.5:
					j2 += 1
				var rb := j2 - 1
				# include one pinched neighbor column on each side so the
				# run closes to a point (like a platform's pinched tip)
				ra = maxi(ra - 1, 0)
				rb = mini(rb + 1, cols - 1)
				var tube := PackedVector2Array()
				for jj in range(ra, rb + 1):
					push_pt(tube, Vector2(tx0 + float((tja + jj) * Track.STEP), fys[jj]))
				# the tube's top edge follows the ROCKY ceiling — both edges
				# are functions of x, so the polygon can't self-intersect
				for jj in range(rb, ra - 1, -1):
					push_pt(tube, Vector2(tx0 + float((tja + jj) * Track.STEP), rys[jj]))
				if tube.size() >= 3 and tube[tube.size() - 1].distance_squared_to(tube[0]) < 0.0001:
					tube.remove_at(tube.size() - 1)
				if tube.size() >= 3:
					draw_colored_polygon(tube, Tune.tunnel_fill)
			# packed floor line the wheels ride, and a soft shadow band
			# under the ceiling, so the bore reads as a rounded tube
			var fl_run := PackedVector2Array()
			var cl_run := PackedVector2Array()
			var cl_bot := PackedFloat32Array()
			for j in range(tja, tjb + 1):
				var wx := tx0 + float(j * Track.STEP)
				if fys[j - tja] - cys[j - tja] > 6.0:
					fl_run.push_back(Vector2(wx, fys[j - tja] - 2.0))
					# ceiling-shadow anchors: rocky-teeth line + the floor below it, so
					# draw_ceil_shadow can build the soft inner-shadow band
					cl_run.push_back(Vector2(wx, rys[j - tja]))
					cl_bot.push_back(fys[j - tja])
				else:
					if fl_run.size() >= 2:
						draw_polyline(fl_run, Tune.tunnel_floor_line, 4.0)
					draw_ceil_shadow(cl_run, cl_bot)
					fl_run = PackedVector2Array()
					cl_run = PackedVector2Array()
					cl_bot = PackedFloat32Array()
			if fl_run.size() >= 2:
				draw_polyline(fl_run, Tune.tunnel_floor_line, 4.0)
			draw_ceil_shadow(cl_run, cl_bot)
		# dirt speckles — unpadded (each column belongs to exactly one
		# chunk) so no speckle is drawn twice; only on real ground, and
		# not so close to a cut face that the rough edge's bite could
		# leave a speckle hanging over the void
		var px := x_lo if clip_lo <= x_lo else ceilf(clip_lo / Track.STEP) * Track.STEP
		var px_end := minf(x_hi, clip_hi)
		while px < px_end:
			var i := px / Track.STEP
			var h := hash01(i)
			if h < 0.4 and Track.has_ground_at(px) and Track.has_ground_at(px - EDGE_BITE - 3.0) and Track.has_ground_at(px + EDGE_BITE + 3.0):
				var sy := Track.ground_y_at(px) + 10.0 + h * 220.0
				# no dirt speckles floating inside a bored tunnel's tube
				if Track.tunnel_at(px, sy) == null:
					var c := Color("#b97a49") if h < 0.16 else Color("#6b4227")
					draw_rect(Rect2(px, sy, 3.0, 3.0), c)
			px += Track.STEP
