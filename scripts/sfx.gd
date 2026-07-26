# =========================================================================
# SOUND — stubbed for the first Godot pass (real sfx/music come later).
# Same API surface as the JS Sound object so call sites port verbatim:
#   init_audio() — was Sound.init(), first user gesture
#   update_engine(revs, throttle) — engine pitch follows the revs
#   silence(fade) — fade the engine out (pause / edit mode / finish)
#   crash() — dirt-meets-rider noise burst
# =========================================================================
extends Node

func init_audio() -> void:
	pass

func update_engine(_revs: float, _throttle: float) -> void:
	pass

func silence(_fade := 0.05) -> void:
	pass

func crash() -> void:
	pass

# mine explosion — a deeper THOOMP than the crash noise (stub for now,
# like everything else in here)
func boom() -> void:
	pass

# trampoline launch — a springy BOING, pitch could scale with the hit
# speed one day (stub for now). Called from bike.gd's mat impulse, so
# it must stay cheap and safe to call at 120 Hz.
func boing() -> void:
	pass
