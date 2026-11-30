class_name GameSettings
extends RefCounted

## Settings and run history that survive a restart, stored in one ConfigFile under user://.
##
## Deliberately all static rather than an autoload: the gate parses every script on its own
## with --check-only, where autoload names do not resolve, and a helper this small does not
## need a node in the tree. Tests point `save_path` at a scratch file so a gate run never
## touches the player's own settings or best score.

const DEFAULT_PATH: String = "user://hydro_havoc.cfg"
const BUS_NAME: String = "Master"

static var save_path: String = DEFAULT_PATH
static var master_volume: float = 0.8
static var fullscreen: bool = false
static var best_score: int = 0
static var best_wave: int = 0
static var best_won: bool = false
static var runs_finished: int = 0
## Live bridge: off unless the player opts in. The URL is the local relay's game socket
## (tools/bridge/bridge.gd); the game never talks to a platform itself.
static var bridge_enabled: bool = false
static var bridge_url: String = "ws://127.0.0.1:8777"

static func load_from_disk(path: String = "") -> void:
	var target: String = path if not path.is_empty() else save_path
	var cfg: ConfigFile = ConfigFile.new()
	if cfg.load(target) != OK:
		return
	master_volume = clampf(float(cfg.get_value("audio", "master_volume", master_volume)), 0.0, 1.0)
	fullscreen = bool(cfg.get_value("video", "fullscreen", fullscreen))
	best_score = int(cfg.get_value("progress", "best_score", best_score))
	best_wave = int(cfg.get_value("progress", "best_wave", best_wave))
	best_won = bool(cfg.get_value("progress", "best_won", best_won))
	runs_finished = int(cfg.get_value("progress", "runs_finished", runs_finished))
	bridge_enabled = bool(cfg.get_value("bridge", "enabled", bridge_enabled))
	bridge_url = str(cfg.get_value("bridge", "url", bridge_url))

static func save_to_disk(path: String = "") -> bool:
	var target: String = path if not path.is_empty() else save_path
	var cfg: ConfigFile = ConfigFile.new()
	cfg.set_value("audio", "master_volume", master_volume)
	cfg.set_value("video", "fullscreen", fullscreen)
	cfg.set_value("progress", "best_score", best_score)
	cfg.set_value("progress", "best_wave", best_wave)
	cfg.set_value("progress", "best_won", best_won)
	cfg.set_value("progress", "runs_finished", runs_finished)
	cfg.set_value("bridge", "enabled", bridge_enabled)
	cfg.set_value("bridge", "url", bridge_url)
	return cfg.save(target) == OK

## Push the in-memory values at the engine.
static func apply() -> void:
	set_volume(master_volume)
	apply_fullscreen()

static func set_volume(value: float) -> void:
	master_volume = clampf(value, 0.0, 1.0)
	var bus: int = AudioServer.get_bus_index(BUS_NAME)
	if bus >= 0:
		AudioServer.set_bus_mute(bus, master_volume <= 0.001)
		AudioServer.set_bus_volume_db(bus, linear_to_db(maxf(master_volume, 0.001)))

## Headless runs have no window to put into fullscreen; asking anyway is a warning, not a crash.
static func apply_fullscreen() -> void:
	if DisplayServer.get_name() == "headless":
		return
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN if fullscreen
		else DisplayServer.WINDOW_MODE_WINDOWED)

## Called once per finished run; the bests only move when they are beaten, and the file is
## written immediately so a crash at exit cannot lose the result.
static func record_run(score: int, wave: int, won: bool) -> void:
	runs_finished += 1
	best_score = maxi(best_score, score)
	best_wave = maxi(best_wave, wave)
	best_won = best_won or won
	save_to_disk()
