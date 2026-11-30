extends SceneTree

## The live bridge, run next to the game:
##
##   "$GODOT" --headless --path . --script res://tools/bridge/bridge.gd
##   "$GODOT" --headless --path . --script res://tools/bridge/bridge.gd -- --sim=15
##
## It listens on loopback and does two things:
##   * serves the game over WebSocket (ws://127.0.0.1:8777) - reject/accept is the game's
##     choice, this process only fans out,
##   * takes platform events over HTTP at http://127.0.0.1:8778/event - the shape stream tools
##     already send, so Streamer.bot, Mix It Up, a Twitch CLI script or a TikTok relay can
##     drive the game without any credential ever entering this repository.
##
##   curl -X POST http://127.0.0.1:8778/event \
##        -d '{"platform":"twitch","donor":"Name","kind":"bits","amount":500}'
##
## `--sim=SECONDS` emits its own test event at that interval, which is useful for a stream
## layout check with no platform attached at all. `--ws=PORT` and `--http=PORT` move the
## listeners. Nothing here authenticates: see docs in scripts/net/bridge_relay.gd.

const DEFAULT_WS_PORT: int = 8777
const DEFAULT_HTTP_PORT: int = 8778

var relay: BridgeRelay
var sim_seconds: float = 0.0
var _sim_timer: float = 0.0

func _initialize() -> void:
	var ws_port: int = DEFAULT_WS_PORT
	var http_port: int = DEFAULT_HTTP_PORT
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ws="):
			ws_port = int(arg.split("=")[1])
		elif arg.begins_with("--http="):
			http_port = int(arg.split("=")[1])
		elif arg.begins_with("--sim="):
			sim_seconds = float(arg.split("=")[1])

	relay = BridgeRelay.new()
	if not relay.start(ws_port, http_port):
		printerr("bridge: could not listen on 127.0.0.1:%d/%d (another bridge already running?)"
			% [ws_port, http_port])
		quit(1)
		return
	print("bridge: game socket ws://127.0.0.1:%d" % ws_port)
	print("bridge: events        POST http://127.0.0.1:%d/event" % http_port)
	print("bridge: event shape   {\"platform\":\"twitch\",\"donor\":\"Name\",\"kind\":\"bits\",\"amount\":500}")
	if sim_seconds > 0.0:
		print("bridge: simulating one event every %.1f s" % sim_seconds)

func _process(delta: float) -> bool:
	relay.poll()
	if sim_seconds > 0.0:
		_sim_timer += delta
		if _sim_timer >= sim_seconds:
			_sim_timer = 0.0
			var tiers: Array = [100, 500, 1000]
			relay.relay("twitch", "SimFan_%d" % (randi() % 99), "bits", tiers[randi() % tiers.size()])
	return false

func _finalize() -> void:
	if relay:
		relay.stop()
		print("bridge: relayed %d events, refused %d, %d game(s) still connected"
			% [relay.events_relayed, relay.events_refused, relay.connected_peers()])
