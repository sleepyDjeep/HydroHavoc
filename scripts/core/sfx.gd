class_name Sfx
extends RefCounted

## Procedural sound effects. The project ships no audio files, and a streamer game that is
## silent on every hit reads as broken, so the cues that matter are synthesised once into
## AudioStreamWAVs: a splash, a boil, a plunge, a quake, a wave clear, the two end-of-run
## stings and a UI click.
##
## Static like GameSettings, so --check-only can parse every script on its own. The player
## pool is built lazily on first use and parented to the scene tree root; the master volume
## lives on the AudioServer bus, so the settings slider adjusts these without touching them.

const RATE: int = 22050
const VOICES: int = 8

static var _players: Array[AudioStreamPlayer] = []
static var _streams: Dictionary = {}
static var _next: int = 0

static func has_cue(cue: String) -> bool:
	_ensure_streams()
	return _streams.has(cue)

static func cue_names() -> Array:
	_ensure_streams()
	return _streams.keys()

## The stream for a cue, for tests that only need to know it exists and carries samples.
static func stream_for(cue: String) -> AudioStream:
	_ensure_streams()
	return _streams.get(cue, null)

## Called by AudioPool when a scene that can make noise comes up.
static func attach(host: Node) -> void:
	if is_instance_valid(host) and not _players.is_empty() and _players[0].get_parent() == host:
		return
	_players.clear()
	_ensure_streams()
	for i in range(VOICES):
		var player: AudioStreamPlayer = AudioStreamPlayer.new()
		player.bus = "Master"
		host.add_child(player)
		_players.append(player)

## Called when the host leaves the tree: stop the voices so nothing plays into a freed node.
static func stop_all() -> void:
	for player in _players:
		if is_instance_valid(player):
			player.stop()
			player.stream = null
	_players.clear()
	# The synthesised streams are cached here, and static state outlives the tree: dropping
	# them with the pool keeps exit clean, and the next scene builds them again on attach.
	_streams.clear()
	_next = 0

static func play(cue: String) -> void:
	if GameSettings.master_volume <= 0.001 or _players.is_empty():
		return
	_ensure_streams()
	if not _streams.has(cue):
		return
	var player: AudioStreamPlayer = _players[_next]
	if not player.is_inside_tree():
		return
	_next = (_next + 1) % _players.size()
	player.stream = _streams[cue]
	player.play()

## One cue from a short list; keeps call sites from repeating the same names.
static func play_any(cues: Array) -> void:
	if cues.is_empty():
		return
	play(str(cues[randi() % cues.size()]))

static func _ensure_streams() -> void:
	if not _streams.is_empty():
		return
	# Splash: a fast falling tone with grit on top, the shape of a prop hitting water.
	_streams["splash"] = _make(0.22, func(t: float, u: float) -> float:
		var noise: float = sin(t * 2113.0) * 0.35
		return (sin(TAU * (760.0 - 620.0 * u) * t) + noise) * pow(1.0 - u, 2.6))
	# Boil: rising hiss, so a steam kill is audible over the crowd.
	_streams["boil"] = _make(0.30, func(t: float, u: float) -> float:
		var hiss: float = sin(t * 3300.0) * 0.4 + sin(t * 1910.0) * 0.3
		return (sin(TAU * (420.0 + 900.0 * u) * t) * 0.5 + hiss) * pow(1.0 - u, 1.6))
	# Plunge: a long descending whistle into nothing.
	_streams["plunge"] = _make(0.55, func(t: float, u: float) -> float:
		return sin(TAU * (620.0 - 540.0 * u) * t) * pow(1.0 - u, 1.2) * 0.8)
	# Quake: the low rumble the whole arena feels.
	_streams["quake"] = _make(0.60, func(t: float, u: float) -> float:
		var rumble: float = sin(TAU * 46.0 * t) + sin(TAU * 61.0 * t) * 0.6
		return rumble * pow(1.0 - u, 1.4) * 0.7)
	# Wave clear: a two-note lift.
	_streams["clear"] = _make(0.36, func(t: float, u: float) -> float:
		var note: float = 523.25 if u < 0.5 else 783.99
		return sin(TAU * note * t) * pow(1.0 - u, 2.0) * 0.7)
	# Won and lost stings.
	_streams["win"] = _make(0.80, func(t: float, u: float) -> float:
		var notes: Array[float] = [523.25, 659.25, 783.99, 1046.5]
		var note: float = notes[mini(int(u * 4.0), 3)]
		return sin(TAU * note * t) * pow(1.0 - u, 1.1) * 0.7)
	_streams["over"] = _make(0.80, func(t: float, u: float) -> float:
		return sin(TAU * (392.0 - 260.0 * u) * t) * pow(1.0 - u, 1.0) * 0.7)
	# UI click, deliberately short.
	_streams["click"] = _make(0.06, func(t: float, u: float) -> float:
		return sin(TAU * 1250.0 * t) * pow(1.0 - u, 3.0) * 0.5)

static func _make(seconds: float, generator: Callable) -> AudioStreamWAV:
	var frames: int = int(seconds * float(RATE))
	var data: PackedByteArray = PackedByteArray()
	data.resize(frames * 2)
	for i in range(frames):
		var t: float = float(i) / float(RATE)
		var u: float = float(i) / float(maxi(frames, 1))
		var value: float = clampf(float(generator.call(t, u)), -1.0, 1.0)
		data.encode_s16(i * 2, int(value * 32767.0))
	var stream: AudioStreamWAV = AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = RATE
	stream.stereo = false
	stream.data = data
	return stream
