extends Control

## Title screen: start a run, change the two settings that exist, quit. The settings panel is
## a child view rather than a second scene, so the menu never has to be rebuilt.

signal start_requested

## Tests press the buttons with the scene change switched off, so the menu can be exercised
## without agreeing to load a whole 3D run in the middle of a headless check.
var scene_change_enabled: bool = true

@onready var best_label: Label = $Center/BestLabel
@onready var btn_start: Button = $Center/BtnStart
@onready var btn_settings: Button = $Center/BtnSettings
@onready var btn_quit: Button = $Center/BtnQuit
@onready var settings_panel: PanelContainer = $SettingsPanel
@onready var volume_slider: HSlider = $SettingsPanel/VBox/VolumeRow/VolumeSlider
@onready var volume_value: Label = $SettingsPanel/VBox/VolumeRow/VolumeValue
@onready var fullscreen_toggle: CheckButton = $SettingsPanel/VBox/FullscreenToggle
@onready var btn_back: Button = $SettingsPanel/VBox/BtnBack
@onready var bridge_toggle: CheckButton = $SettingsPanel/VBox/BridgeToggle
@onready var bridge_url: LineEdit = $SettingsPanel/VBox/BridgeRow/BridgeUrl

func _ready() -> void:
	# A run left paused must not pause the menu.
	get_tree().paused = false
	settings_panel.visible = false
	volume_slider.value = GameSettings.master_volume
	volume_value.text = "%d%%" % int(round(GameSettings.master_volume * 100.0))
	fullscreen_toggle.button_pressed = GameSettings.fullscreen
	bridge_toggle.button_pressed = GameSettings.bridge_enabled
	bridge_url.text = GameSettings.bridge_url
	_refresh_best()

	btn_start.pressed.connect(_on_start_pressed)
	btn_settings.pressed.connect(_on_settings_pressed)
	btn_quit.pressed.connect(_on_quit_pressed)
	btn_back.pressed.connect(_on_back_pressed)
	volume_slider.value_changed.connect(_on_volume_changed)
	fullscreen_toggle.toggled.connect(_on_fullscreen_toggled)
	bridge_toggle.toggled.connect(_on_bridge_toggled)
	bridge_url.text_changed.connect(_on_bridge_url_changed)

func _refresh_best() -> void:
	best_label.text = "BEST %d - WAVE %d / %d" % [GameSettings.best_score,
		clampi(GameSettings.best_wave, 1, RunDirector.WAVE_COUNT), RunDirector.WAVE_COUNT]

func _on_start_pressed() -> void:
	Sfx.play("click")
	start_requested.emit()
	if scene_change_enabled:
		get_tree().paused = false
		get_tree().change_scene_to_file("res://scenes/main.tscn")

func _on_settings_pressed() -> void:
	Sfx.play("click")
	settings_panel.visible = true

func _on_back_pressed() -> void:
	Sfx.play("click")
	settings_panel.visible = false
	GameSettings.save_to_disk()
	_refresh_best()

func _on_volume_changed(value: float) -> void:
	GameSettings.set_volume(value)
	volume_value.text = "%d%%" % int(round(value * 100.0))

func _on_fullscreen_toggled(pressed: bool) -> void:
	GameSettings.fullscreen = pressed
	GameSettings.apply_fullscreen()

func _on_bridge_toggled(pressed: bool) -> void:
	GameSettings.bridge_enabled = pressed
	GameSettings.save_to_disk()

func _on_bridge_url_changed(text: String) -> void:
	GameSettings.bridge_url = text.strip_edges()

func _on_quit_pressed() -> void:
	Sfx.play("click")
	GameSettings.save_to_disk()
	get_tree().quit()

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel") and settings_panel.visible:
		_on_back_pressed()
