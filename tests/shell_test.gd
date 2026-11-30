extends SceneTree

## Headless coverage for the shell around the game: persisted settings and bests, the menu's
## buttons, the pause toggle and the procedural audio cues.
##
## The settings file is redirected to a scratch path so a gate run never rewrites the player's
## own settings or best score; the file is removed at the end.

const TEST_PATH: String = "user://shell_test_settings.cfg"

var checks: int = 0
var failures: int = 0

func _initialize() -> void:
	_run()

func _ok(condition: bool, label: String, detail: String = "") -> void:
	checks += 1
	var line: String = ("PASS " if condition else "FAIL ") + label
	if not detail.is_empty():
		line += "  " + detail
	print(line)
	if not condition:
		failures += 1

func _run() -> void:
	DirAccess.open("user://").remove("shell_test_settings.cfg")

	# --- settings survive a round trip -------------------------------------------------
	GameSettings.save_path = TEST_PATH
	GameSettings.master_volume = 0.42
	GameSettings.fullscreen = false
	GameSettings.best_score = 900
	GameSettings.best_wave = 3
	GameSettings.best_won = false
	GameSettings.runs_finished = 7
	_ok(GameSettings.save_to_disk(), "settings are written to disk")

	GameSettings.master_volume = 1.0
	GameSettings.best_score = 0
	GameSettings.best_wave = 0
	GameSettings.runs_finished = 0
	GameSettings.load_from_disk()
	_ok(is_equal_approx(GameSettings.master_volume, 0.42), "the volume reads back",
		"%.2f" % GameSettings.master_volume)
	_ok(GameSettings.best_score == 900 and GameSettings.best_wave == 3
			and GameSettings.runs_finished == 7, "the bests and run count read back",
		"score %d, wave %d, runs %d" % [GameSettings.best_score, GameSettings.best_wave,
			GameSettings.runs_finished])

	# --- the volume slider reaches the audio bus ---------------------------------------
	GameSettings.set_volume(0.0)
	_ok(AudioServer.is_bus_mute(0), "zero volume mutes the master bus")
	GameSettings.set_volume(0.8)
	_ok(not AudioServer.is_bus_mute(0), "raising the volume unmutes the master bus")

	# --- the menu ---------------------------------------------------------------------
	await process_frame
	var menu: Control = load("res://scenes/menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame

	# --- the cues exist and carry samples ----------------------------------------------
	# Checked with the menu up, because the menu's AudioPool owns the voices: a cue played
	# with no scene attached is silent by design, not an error.
	for cue in ["splash", "boil", "plunge", "quake", "clear", "win", "over", "click"]:
		var stream: AudioStream = Sfx.stream_for(cue)
		_ok(stream is AudioStreamWAV and (stream as AudioStreamWAV).data.size() > 2000,
			"the " + cue + " cue has samples",
			"%d bytes" % ((stream as AudioStreamWAV).data.size() if stream is AudioStreamWAV else 0))
	Sfx.play("splash") # headless audio is a dummy driver: this must not crash
	_ok(menu.btn_start.text == "START RUN", "the menu offers a run", menu.btn_start.text)
	_ok(menu.best_label.text.contains(str(GameSettings.best_score)),
		"the menu shows the best score", menu.best_label.text)

	var asked: Array = [false]
	menu.start_requested.connect(func() -> void: asked[0] = true)
	menu.scene_change_enabled = false
	menu.btn_start.pressed.emit()
	_ok(asked[0], "starting asks for the game scene")

	menu.btn_settings.pressed.emit()
	_ok(menu.settings_panel.visible, "the settings panel opens")
	menu.volume_slider.value = 0.35
	_ok(is_equal_approx(GameSettings.master_volume, 0.35), "the slider drives the master volume",
		"%.2f" % GameSettings.master_volume)
	_ok(menu.volume_value.text == "35%", "the slider shows its value", menu.volume_value.text)
	menu.btn_back.pressed.emit()
	GameSettings.load_from_disk()
	_ok(not menu.settings_panel.visible, "closing the settings panel hides it")
	_ok(FileAccess.file_exists(TEST_PATH), "closing the settings panel keeps the file")
	menu.queue_free()
	await process_frame

	# --- pause and the run record ------------------------------------------------------
	var main: GameManager = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.set_process(false)

	_ok(not paused, "a run starts unpaused")
	main.hud.toggle_pause()
	_ok(paused and main.hud.pause_layer.visible, "Escape pauses the run and shows the panel")
	main.hud.toggle_pause()
	_ok(not paused and not main.hud.pause_layer.visible, "Escape resumes the run")

	GameSettings.save_path = TEST_PATH
	GameSettings.best_score = 900
	main.score = 1200
	main.run.wave = 4
	main.call("_on_run_finished", false)
	_ok(GameSettings.best_score == 1200, "a finished run records a better score",
		"%d" % GameSettings.best_score)
	_ok(GameSettings.best_wave == 4, "a finished run records its wave",
		"%d" % GameSettings.best_wave)
	var written: ConfigFile = ConfigFile.new()
	_ok(written.load(TEST_PATH) == OK and int(written.get_value("progress", "best_score", 0)) == 1200,
		"the record reaches disk before the process exits")

	main.queue_free()
	await process_frame
	DirAccess.open("user://").remove("shell_test_settings.cfg")

	print("--- %d checks, %d failures ---" % [checks, failures])
	quit(1 if failures > 0 else 0)
