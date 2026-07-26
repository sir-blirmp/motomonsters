# =========================================================================
# MODAL POPUPS — one shared confirm/prompt panel for everything that needs
# an answer. While one is up it owns every click and every key.
# active = { title, lines: Array[String], buttons: [{label, fn: Callable}],
#            input: {value: String} or absent, on_enter: Callable or absent }
# =========================================================================
extends Node

var active = null   # Dictionary or null

func open(cfg: Dictionary) -> void:
	active = cfg

func close() -> void:
	active = null
