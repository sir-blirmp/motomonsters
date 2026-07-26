# =========================================================================
# THE TRACK LIBRARY — named saves, each carrying its own best time and a
# ghost recording of that best run. The built-in course isn't stored here
# (it's code) but its best time and ghost get a slot of their own.
#
# Alongside the library there's the WORK-IN-PROGRESS track (the customTrack
# autosave): whatever you're currently riding, saved continuously. It
# remembers which library save it came from (sourceId) and whether it has
# drifted from it (dirty). A library record is only ever touched by an
# explicit SAVE — editing and riding a loaded track never quietly rewrites
# its save.
#
# Direct port of the JS TrackLib + save/load/flow functions. localStorage
# becomes JSON files in user://; the JSON *shapes and key names* are kept
# identical (camelCase), so exported .json tracks stay compatible with the
# JS prototype's files.
# =========================================================================
extends Node

const TRACK_LIB_PATH := "user://trackLib.json"
const CUSTOM_TRACK_PATH := "user://customTrack.json"

var builtin := {"bestTime": null, "ghost": null}   # best/ghost slot for the built-in course
var tracks: Array = []   # [{id, name, elevs, len, startX, finishX, allowAuto, laps, bestTime, ghost}]

# ---- persistence helpers ----
func _read_json(path: String):
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	return JSON.parse_string(f.get_as_text())

func _write_json(path: String, data) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(data))

func load_lib() -> void:
	var d = _read_json(TRACK_LIB_PATH)
	if d is Dictionary and d.get("tracks") is Array:
		tracks = d.tracks
		var b = d.get("builtin")
		builtin = b if b is Dictionary else {"bestTime": null, "ghost": null}

func save_lib() -> void:
	_write_json(TRACK_LIB_PATH, {"v": 1, "builtin": builtin, "tracks": tracks})

func get_track(id):
	for t in tracks:
		if t.id == id:
			return t
	return null

func remove_track(id) -> void:
	tracks = tracks.filter(func(t): return t.id != id)
	save_lib()

func new_track_id() -> String:
	return "t" + String.num_int64(int(Time.get_unix_time_from_system() * 1000.0), 36) \
		+ String.num_int64(randi() % 1679616, 36)

# elevations trimmed to the course and rounded to 0.01px — sub-hundredth
# terrain detail is invisible and roughly halves the JSON size.
# Serializes the GROUND STROKE, so saved files keep the v1 flat-elevs
# shape (cross-compatible with the JS prototype); Track.load_custom_track
# converts back to a stroke on the way in. Save format v2 (per-stroke,
# versioned, rules + ghost metadata) is a later roadmap step.
func rounded_elevs() -> Array:
	var n := int(Track.track_len / Track.STEP) + 1
	var elevs := Track.flat_ground_elevs(n)   # gap columns save as 0 placeholders
	var out := []
	for i in n:
		out.push_back(roundf(elevs[i] * 100.0) / 100.0)
	return out

# shape-check for coverage ranges arriving from files: [[lo, hi], ...] px,
# numeric, ascending, non-overlapping, inside the course, and the start
# line must sit on real ground. Anything off returns [] (fully covered),
# which is always safe to play.
func sanitize_coverage(cv, track_length: float, sx: float) -> Array:
	if not (cv is Array) or cv.is_empty():
		return []
	var out := []
	var prev_hi := -1.0
	var start_ok := false
	for rg in cv:
		if not (rg is Array) or rg.size() != 2:
			return []
		var lo = rg[0]
		var hi = rg[1]
		if not (lo is float or lo is int) or not (hi is float or hi is int):
			return []
		if not is_finite(float(lo)) or not is_finite(float(hi)):
			return []
		var flo := clampf(float(lo), 0.0, track_length)
		var fhi := clampf(float(hi), 0.0, track_length)
		if fhi < flo or flo <= prev_hi:
			return []
		prev_hi = fhi
		if sx >= flo and sx <= fhi:
			start_ok = true
		out.push_back([flo, fhi])
	return out if start_ok else []

# platforms as plain JSON: [{x0, top: [...]}, ...] with the same 0.01px
# rounding as the ground. Only the SURFACE line is saved (surface-line
# rework, 2026-07-13) — the rock below is procedural and regrows
# identically on load. An absent/empty key means "no platforms", so every
# file from before milestone 3 loads unchanged (and older readers simply
# ignore the key).
func rounded_platforms() -> Array:
	var out := []
	for pl in Track.platforms:
		var top: PackedFloat32Array = pl.top
		var ts := []
		for i in top.size():
			ts.push_back(roundf(top[i] * 100.0) / 100.0)
		out.push_back({"x0": float(pl.x0), "top": ts})
	return out

# shape-check for platform blobs arriving from files, returning Track's
# in-memory shape (packed array, grid-aligned x0, clamped to the editor's
# vertical play space). Only `top` is read — files saved before the
# surface-line rework carry a `bot` array too, which is simply ignored:
# their undersides regrow procedurally (a known, accepted visual change).
# Unlike coverage — where one bad range could strand the bike — a bad
# platform is harmless, so each malformed blob is dropped individually
# rather than nuking the whole list.
func sanitize_platforms(pv) -> Array:
	if not (pv is Array):
		return []
	var out := []
	for b in pv:
		if out.size() >= 512:
			break   # abuse guard: nobody hand-draws 512 islands
		if not (b is Dictionary):
			continue
		var x0v = b.get("x0")
		var tv = b.get("top")
		if not (x0v is float or x0v is int) or not (tv is Array):
			continue
		if not is_finite(float(x0v)):
			continue
		var n: int = tv.size()
		if n < 2 or n > TrackEditor.EDIT_STEP_N:
			continue
		var x0 := roundf(float(x0v) / Track.STEP) * Track.STEP
		if x0 < 0.0 or x0 > TrackEditor.EDIT_MAX_LEN:
			continue
		var top := PackedFloat32Array()
		top.resize(n)
		var ok := true
		for i in n:
			var t = tv[i]
			if not (t is float or t is int) or not is_finite(float(t)):
				ok = false
				break
			top[i] = clampf(float(t), -1.0e6, 1.0e6)   # unlimited height; finite sanity only
		if ok:
			out.push_back({"x0": x0, "top": top})
	return out

# tunnels as plain JSON: [{x0, floor: [...]}, ...] with the same 0.01px
# rounding. Only the FLOOR curve is saved (the tube above it is drawn at a
# fixed height, and the ceiling clamps to whatever ground is loaded). The
# in-memory key is "flr" (clear of the global floor() name); the file key
# stays the readable "floor". Absent/empty = no tunnels, so every older
# file loads unchanged and older readers ignore the key.
func rounded_tunnels() -> Array:
	var out := []
	for tn in Track.tunnels:
		var flr: PackedFloat32Array = tn.flr
		var fs := []
		for i in flr.size():
			fs.push_back(roundf(flr[i] * 100.0) / 100.0)
		out.push_back({"x0": float(tn.x0), "floor": fs})
	return out

# shape-check for tunnel blobs arriving from files — same contract as
# sanitize_platforms: each malformed blob is dropped individually (a bad
# tunnel is harmless, the ground under it is intact either way)
func sanitize_tunnels(tv) -> Array:
	if not (tv is Array):
		return []
	var out := []
	for b in tv:
		if out.size() >= 128:
			break   # abuse guard: nobody hand-bores 128 tunnels
		if not (b is Dictionary):
			continue
		var x0v = b.get("x0")
		var fv = b.get("floor")
		if not (x0v is float or x0v is int) or not (fv is Array):
			continue
		if not is_finite(float(x0v)):
			continue
		var n: int = fv.size()
		if n < 3 or n > TrackEditor.EDIT_STEP_N:
			continue
		var x0 := roundf(float(x0v) / Track.STEP) * Track.STEP
		if x0 < 0.0 or x0 > TrackEditor.EDIT_MAX_LEN:
			continue
		var flr := PackedFloat32Array()
		flr.resize(n)
		var ok := true
		for i in n:
			var t = fv[i]
			if not (t is float or t is int) or not is_finite(float(t)):
				ok = false
				break
			flr[i] = clampf(float(t), -1.0e6, 1.0e6)   # unlimited depth; finite sanity only
		if ok:
			out.push_back({"x0": x0, "flr": flr})
	return out

# mines as plain JSON: [{x, y}, ...] with the same 0.01px rounding — bare
# fixed points by design (the whole placed-object format; see track.gd).
# Absent/empty = no mines, so every older file loads unchanged and older
# readers ignore the key.
func rounded_mines() -> Array:
	var out := []
	for m in Track.mines:
		out.push_back({"x": roundf(float(m.x) * 100.0) / 100.0,
				"y": roundf(float(m.y) * 100.0) / 100.0})
	return out

# shape-check for mines arriving from files — same contract as platforms/
# tunnels: each malformed entry is dropped individually (a bad mine is
# harmless — worst case the hazard just isn't there)
func sanitize_mines(mv) -> Array:
	if not (mv is Array):
		return []
	var out := []
	for b in mv:
		if out.size() >= 512:
			break   # abuse guard: a minefield, sure — 512 mines, no
		if not (b is Dictionary):
			continue
		var xv = b.get("x")
		var yv = b.get("y")
		if not (xv is float or xv is int) or not (yv is float or yv is int):
			continue
		if not is_finite(float(xv)) or not is_finite(float(yv)):
			continue
		var x := float(xv)
		if x < 0.0 or x > TrackEditor.EDIT_MAX_LEN:
			continue
		out.push_back({"x": x, "y": clampf(float(yv), -1.0e6, 1.0e6)})
	return out

# trampolines: identical bare-point JSON — [{x, y}, ...], 0.01px rounding.
# Runtime-only keys a tramp dict may carry (mat flex) are deliberately
# NOT emitted, so a save can never freeze a mid-bounce mat.
func rounded_tramps() -> Array:
	var out := []
	for tr in Track.tramps:
		out.push_back({"x": roundf(float(tr.x) * 100.0) / 100.0,
				"y": roundf(float(tr.y) * 100.0) / 100.0})
	return out

# shape-check for trampolines arriving from files — same per-entry-drop
# contract as sanitize_mines (a missing trampoline is harmless)
func sanitize_tramps(tv) -> Array:
	if not (tv is Array):
		return []
	var out := []
	for b in tv:
		if out.size() >= 512:
			break   # same abuse guard as mines
		if not (b is Dictionary):
			continue
		var xv = b.get("x")
		var yv = b.get("y")
		if not (xv is float or xv is int) or not (yv is float or yv is int):
			continue
		if not is_finite(float(xv)) or not is_finite(float(yv)):
			continue
		var x := float(xv)
		if x < 0.0 or x > TrackEditor.EDIT_MAX_LEN:
			continue
		out.push_back({"x": x, "y": clampf(float(yv), -1.0e6, 1.0e6)})
	return out

# laps arriving from files: absent or non-numeric means 1 (every pre-laps
# file is a single-lap sprint), anything else clamps to [1, MAX_LAPS]
func sanitize_laps(v) -> int:
	if not (v is float or v is int) or not is_finite(float(v)):
		return 1
	return clampi(int(v), 1, Track.MAX_LAPS)

# bump "MY TRACK" to "MY TRACK 2" (3, 4...) until it's unique in the library
func unique_name(base: String, except_id = null) -> String:
	base = base.strip_edges().substr(0, 24)
	if base.is_empty():
		base = "MY TRACK"
	var nm := base
	var n := 2
	while _name_taken(nm, except_id):
		nm = base + " " + str(n)
		n += 1
	return nm

func _name_taken(nm: String, except_id) -> bool:
	for t in tracks:
		if t.name == nm and t.id != except_id:
			return true
	return false

# snapshot of whatever's loaded right now, shaped as a library record.
# The session's best time and ghost ride along: they were earned on exactly
# this geometry, so they belong to the save — and since editing clears the
# session best, a save after editing correctly stores a blank slate.
func current_track_record(track_name: String, id: String) -> Dictionary:
	return {"id": id, "name": track_name, "elevs": rounded_elevs(), "len": Track.track_len,
			"startX": Track.start_x, "finishX": Track.finish_x,
			"allowAuto": Track.track_allow_auto,
			"laps": Track.track_laps,              # laps rule; older readers ignore it
			"coverage": Track.coverage_ranges(),   # gap description; ditto
			"platforms": rounded_platforms(),      # floating slabs; ditto
			"tunnels": rounded_tunnels(),          # bored tubes; ditto
			"mines": rounded_mines(),              # placed hazards; ditto
			"tramps": rounded_tramps(),            # bounce pads; ditto
			"bestTime": GameState.best, "ghost": GameState.ghost}

func save_track_as_new(track_name: String) -> Dictionary:
	var rec := current_track_record(unique_name(track_name), new_track_id())
	tracks.push_back(rec)
	save_lib()
	GameState.using_custom_track = true   # saving the built-in course makes a custom copy of it
	GameState.track_source_id = rec.id    # the WIP is now "the saved track, unmodified"
	GameState.track_dirty = false
	save_custom_track()
	return rec

func overwrite_source_track() -> Dictionary:
	var rec = get_track(GameState.track_source_id)
	if rec == null:
		return save_track_as_new("MY TRACK")   # source vanished (deleted) — fall back
	rec.merge(current_track_record(rec.name, rec.id), true)
	save_lib()
	GameState.track_dirty = false
	save_custom_track()
	return rec

# pull a library track in as the current (WIP) track
func load_library_track(id) -> bool:
	var rec = get_track(id)
	if rec == null:
		return false
	Track.load_custom_track(PackedFloat32Array(rec.elevs), rec.len, rec.startX, rec.finishX,
			rec.get("allowAuto") != false,
			sanitize_coverage(rec.get("coverage"), float(rec.len), float(rec.startX)),
			sanitize_platforms(rec.get("platforms")),
			sanitize_laps(rec.get("laps")),
			sanitize_tunnels(rec.get("tunnels")),
			sanitize_mines(rec.get("mines")),
			sanitize_tramps(rec.get("tramps")))
	GhostRec.invalidate_test()   # runs from the previous track can't test this one
	GameState.track_source_id = rec.id
	GameState.track_dirty = false
	GameState.best = rec.bestTime if rec.get("bestTime") != null else null
	GameState.ghost = rec.get("ghost") if rec.get("ghost") else null
	GameState.new_best = false
	save_custom_track()
	return true

# true when losing the current track would lose something: it has edits
# its source save doesn't have, or it was never saved at all
func has_unsaved_work() -> bool:
	return GameState.using_custom_track and (GameState.track_dirty or GameState.track_source_id == null)

# a freshly-earned best time gets written wherever the current track
# lives: the WIP autosave always; the library record too when riding an
# unedited copy of it; the built-in course's own slot when that's loaded
func persist_best_time() -> void:
	if not GameState.using_custom_track:
		builtin.bestTime = GameState.best
		builtin.ghost = GameState.ghost
		save_lib()
		return
	save_custom_track()
	if GameState.track_source_id != null and not GameState.track_dirty:
		var rec = get_track(GameState.track_source_id)
		if rec != null:
			rec.bestTime = GameState.best
			rec.ghost = GameState.ghost
			save_lib()

# restore whatever was loaded last session: the WIP track if there is one,
# otherwise the default course. (The JS legacy-global-best migration is
# dropped — there's no pre-library data on this platform.)
func load_saved_track() -> void:
	load_lib()
	var d = _read_json(CUSTOM_TRACK_PATH)
	if d is Dictionary and d.get("elevs") is Array and float(d.get("len", 0)) > 0.0:
		Track.load_custom_track(PackedFloat32Array(d.elevs), d.len, d.startX, d.finishX,
				d.get("allowAuto") != false,
				sanitize_coverage(d.get("coverage"), float(d.len), float(d.startX)),
				sanitize_platforms(d.get("platforms")),
				sanitize_laps(d.get("laps")),
				sanitize_tunnels(d.get("tunnels")),
				sanitize_mines(d.get("mines")),
				sanitize_tramps(d.get("tramps")))
		GhostRec.invalidate_test()   # fresh session — no run exists for this track yet
		GameState.track_source_id = d.get("sourceId")
		GameState.track_dirty = bool(d.get("dirty", false))
		GameState.best = d.get("bestTime") if d.get("bestTime") != null else null
		GameState.ghost = d.get("ghost") if d.get("ghost") else null
		# source save since deleted? the WIP lives on as an unsaved track
		if GameState.track_source_id != null and get_track(GameState.track_source_id) == null:
			GameState.track_source_id = null
		return
	Track.load_default_track()
	GhostRec.invalidate_test()
	GameState.best = builtin.get("bestTime")
	GameState.ghost = builtin.get("ghost")

func save_custom_track() -> void:
	_write_json(CUSTOM_TRACK_PATH, {
		"v": 2, "elevs": rounded_elevs(), "len": Track.track_len,
		"startX": Track.start_x, "finishX": Track.finish_x,
		"allowAuto": Track.track_allow_auto,
		"laps": Track.track_laps,
		"coverage": Track.coverage_ranges(),
		"platforms": rounded_platforms(),
		"tunnels": rounded_tunnels(),
		"mines": rounded_mines(),
		"tramps": rounded_tramps(),
		"sourceId": GameState.track_source_id, "dirty": GameState.track_dirty,
		"bestTime": GameState.best, "ghost": GameState.ghost
	})

func reset_to_default_track() -> void:
	if FileAccess.file_exists(CUSTOM_TRACK_PATH):
		DirAccess.remove_absolute(CUSTOM_TRACK_PATH)
	Track.load_default_track()
	GhostRec.invalidate_test()   # the old course's runs died with it

# LOAD with a safety net: if the current track has work its save doesn't,
# confirm before blowing it away. id == 'default' loads the built-in course.
func request_load_track(id) -> void:
	var do_load := func() -> void:
		Modal.close()
		if id == "default":
			GameState.main.do_reset_to_default_track()
			return
		if not load_library_track(id):
			return
		GameState.main.restart()
		GameState.main.snap_camera_to_bike()
		GameState.prev_state = "ready"   # un-pausing shouldn't warp back into an old run
	if has_unsaved_work():
		Modal.open({
			"title": "LOAD TRACK?",
			"lines": ["the track you're on has unsaved changes —", "loading another one discards them"],
			"buttons": [
				{"label": "LOAD", "fn": do_load},
				{"label": "CANCEL", "fn": func(): Modal.close()}
			]
		})
	else:
		do_load.call()

# name-entry prompt shared by save, save-as and rename
func open_name_prompt(title: String, initial: String, on_ok: Callable) -> void:
	var input := {"value": initial.to_upper().substr(0, 24)}
	var ok := func() -> void:
		var n: String = input.value.strip_edges()
		if not n.is_empty():
			on_ok.call(n)
	Modal.open({
		"title": title, "input": input,
		"lines": ["type a name — ENTER saves, ESC cancels"],
		"buttons": [
			{"label": "SAVE", "fn": ok},
			{"label": "CANCEL", "fn": func(): Modal.close()}
		],
		"on_enter": ok
	})

# SAVE: never saved -> name prompt; loaded from a save -> overwrite or fork
func save_flow() -> void:
	var src = get_track(GameState.track_source_id) if GameState.track_source_id != null else null
	var save_new := func(new_name: String) -> void:
		save_track_as_new(new_name)
		Modal.close()
	if src == null:
		open_name_prompt("SAVE TRACK", "MY TRACK", save_new)
		return
	# warn only when the overwrite would actually blank a saved best/ghost —
	# i.e. the session's own best is gone (geometry was edited). A rules-only
	# change keeps the times, so no scary warning for it.
	var losing: bool = GameState.track_dirty and GameState.best == null \
		and (src.get("bestTime") != null or src.get("ghost"))
	var lines: Array
	if losing:
		lines = ["overwrite '" + src.name + "'?",
				"its saved best time" + (" and ghost" if src.get("ghost") else "") + " will be reset"]
	else:
		lines = ["overwrite '" + src.name + "', or save as a new track?"]
	var do_overwrite := func() -> void:
		overwrite_source_track()
		Modal.close()
	var do_save_as := func() -> void:
		Modal.close()
		save_as_flow()
	Modal.open({
		"title": "SAVE TRACK",
		"lines": lines,
		"buttons": [
			{"label": "OVERWRITE", "fn": do_overwrite},
			{"label": "SAVE AS NEW", "fn": do_save_as},
			{"label": "CANCEL", "fn": func(): Modal.close()}
		]
	})

# SAVE AS: always a new record. The current best time / ghost ride along
# (an unedited copy is the same ground, so the times still apply — just
# like the original Dirt Bike did it).
func save_as_flow() -> void:
	var src = get_track(GameState.track_source_id) if GameState.track_source_id != null else null
	var initial: String = (src.name + " COPY") if src != null else "MY TRACK"
	var save_new := func(new_name: String) -> void:
		save_track_as_new(new_name)
		Modal.close()
	open_name_prompt("SAVE TRACK AS", initial, save_new)

func request_delete_track(id) -> void:
	var rec = get_track(id)
	if rec == null:
		return
	var do_delete := func() -> void:
		remove_track(id)
		if GameState.track_source_id == id:   # the loaded copy lives on, now unsaved
			GameState.track_source_id = null
			save_custom_track()
		Modal.close()
	Modal.open({
		"title": "DELETE TRACK?",
		"lines": ["'" + rec.name + "' and its best time" + (" and ghost" if rec.get("ghost") else "") + " will be gone for good"],
		"buttons": [
			{"label": "DELETE", "fn": do_delete},
			{"label": "CANCEL", "fn": func(): Modal.close()}
		]
	})

func request_rename_track(id) -> void:
	var rec = get_track(id)
	if rec == null:
		return
	var do_rename := func(new_name: String) -> void:
		rec.name = unique_name(new_name, rec.id)
		save_lib()
		Modal.close()
	open_name_prompt("RENAME TRACK", rec.name, do_rename)

# a straight copy of a library record — best time and ghost included
# (identical ground, so they still apply)
func duplicate_track(id) -> void:
	var rec = get_track(id)
	if rec == null:
		return
	var copy: Dictionary = rec.duplicate(true)
	copy.id = new_track_id()
	copy.name = unique_name(rec.name + " COPY")
	tracks.insert(tracks.find(rec) + 1, copy)
	save_lib()

# ---- EXPORT / IMPORT: tracks as .json files, for backup and sharing.
# Best time + ghost travel with the file. File dialogs live on Main. ----
func export_track(rec: Dictionary) -> void:
	GameState.main.show_export_dialog(rec)

func import_track_file() -> void:
	GameState.main.show_import_dialog()

func export_record_to_path(rec: Dictionary, path: String) -> void:
	var data := {"format": "dirtbike-track", "v": 1, "name": rec.name, "elevs": rec.elevs,
			"len": rec.len, "startX": rec.startX, "finishX": rec.finishX,
			"allowAuto": rec.get("allowAuto") != false,
			"laps": sanitize_laps(rec.get("laps")),
			"coverage": rec.get("coverage") if rec.get("coverage") else [],
			"platforms": rec.get("platforms") if rec.get("platforms") else [],
			"tunnels": rec.get("tunnels") if rec.get("tunnels") else [],
			"mines": rec.get("mines") if rec.get("mines") else [],
			"tramps": rec.get("tramps") if rec.get("tramps") else [],
			"bestTime": rec.get("bestTime") if rec.get("bestTime") != null else null,
			"ghost": rec.get("ghost") if rec.get("ghost") else null}
	_write_json(path, data)

# checks an imported file inside-out and reshapes it into a library
# record — returns null if it isn't a plausible track
func validate_track_data(d):
	if not (d is Dictionary) or d.get("format") != "dirtbike-track" \
			or not (d.get("elevs") is Array) or d.elevs.size() < 10:
		return null
	if not (d.get("len") is float or d.get("len") is int):
		return null
	var track_length := float(d.len)
	var sx := float(d.get("startX", -1))
	var fx := float(d.get("finishX", -1))
	if not (track_length > 0.0) or track_length > TrackEditor.EDIT_MAX_LEN:
		return null
	if not (sx >= 0.0) or not (fx > sx) or not (fx <= track_length):
		return null
	var n := mini(d.elevs.size(), TrackEditor.EDIT_STEP_N)
	var out_elevs := []
	for i in n:
		var v = d.elevs[i]
		if not (v is float or v is int) or not is_finite(float(v)):
			return null
		out_elevs.push_back(clampf(float(v), -1.0e6, 1.0e6))   # unlimited height; finite sanity only
	var best = d.get("bestTime")
	var best_ok: bool = (best is float or best is int) and is_finite(float(best)) and float(best) > 0.0
	# (plain if, not a ternary — `float(x) if ok else null` mixes float and
	# null, which the analyzer flags as incompatible ternary values)
	var best_val = null
	if best_ok:
		best_val = float(best)
	var final_len := minf(track_length, float((n - 1) * Track.STEP))
	return {"id": new_track_id(),
			"name": unique_name(str(d.get("name", "IMPORTED TRACK")).to_upper()),
			"elevs": out_elevs, "len": final_len,
			"startX": sx, "finishX": fx,
			"allowAuto": d.get("allowAuto") != false,   # missing field (older files) -> allowed
			"laps": sanitize_laps(d.get("laps")),       # missing/bad -> single lap
			"coverage": sanitize_coverage(d.get("coverage"), final_len, sx),   # bad/missing -> fully covered
			"platforms": d.get("platforms") if d.get("platforms") is Array else [],   # sanitized at load time
			"tunnels": d.get("tunnels") if d.get("tunnels") is Array else [],         # ditto
			"mines": d.get("mines") if d.get("mines") is Array else [],               # ditto
			"tramps": d.get("tramps") if d.get("tramps") is Array else [],             # ditto
			"bestTime": best_val,
			"ghost": GhostRec.sanitize_ghost(d.get("ghost"))}   # malformed ghost -> just no ghost

func import_from_path(path: String) -> void:
	var rec = null
	var d = _read_json(path)
	if d != null:
		rec = validate_track_data(d)
	if rec != null:
		tracks.push_back(rec)
		save_lib()
	else:
		Modal.open({
			"title": "IMPORT FAILED",
			"lines": ["that file doesn't look like a dirt bike track"],
			"buttons": [{"label": "OK", "fn": func(): Modal.close()}]
		})
