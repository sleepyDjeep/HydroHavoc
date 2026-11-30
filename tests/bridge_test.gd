extends SceneTree

## End-to-end coverage of the live bridge without a platform account: the relay
## (scripts/net/bridge_relay.gd) is started in-process, the real scene connects to it with
## scripts/net/stream_bridge.gd, and an event is delivered twice - once over the WebSocket the
## game listens on, once as the HTTP POST a stream tool would send - then read back from the
## game's own donor bookkeeping.
##
## The relay owns no account and holds no credential: authentication is the stream tool's job,
## which is what makes this testable at all.

const WS_PORT: int = 8791
const HTTP_PORT: int = 8792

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
	await process_frame
	var relay: BridgeRelay = BridgeRelay.new()
	_ok(relay.start(WS_PORT, HTTP_PORT), "the relay listens on loopback",
		"ws %d, http %d" % [WS_PORT, HTTP_PORT])

	var main: GameManager = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.set_process(false)
	main.bridge.setup(main.stream_events, "ws://127.0.0.1:%d" % WS_PORT)

	for i in range(240):
		relay.poll()
		await process_frame
		if main.bridge.state == StreamBridge.State.LIVE:
			break
	_ok(main.bridge.state == StreamBridge.State.LIVE, "the game connects to the relay",
		"state %d" % main.bridge.state)
	_ok(relay.connected_peers() == 1, "the relay sees one game", "%d" % relay.connected_peers())
	_ok(main.hud.bridge_label.text.contains("LIVE"), "the HUD shows the bridge is live",
		main.hud.bridge_label.text)

	# --- a relayed event reaches the game -----------------------------------------------
	relay.relay("twitch", "WsFrog", "bits", 100)
	for i in range(120):
		relay.poll()
		await process_frame
		if main.bridge.events_received > 0:
			break
	_ok(main.bridge.events_received == 1, "a relayed event reaches the game",
		"%d received" % main.bridge.events_received)
	_ok(main.stream_events.highest_single_donor == "WsFrog",
		"the event is applied as a donation", main.stream_events.highest_single_donor)

	# --- and so does the HTTP POST a stream tool would send -----------------------------
	var http: HTTPRequest = HTTPRequest.new()
	root.add_child(http)
	var completed: Array = [false, 0]
	http.request_completed.connect(func(_result: int, code: int, _headers: PackedStringArray,
			_body: PackedByteArray) -> void:
		completed[0] = true
		completed[1] = code)
	var body: String = JSON.stringify({"platform": "tiktok", "donor": "HttpRose",
		"kind": "rose", "amount": 1})
	var request_error: int = http.request("http://127.0.0.1:%d/event" % HTTP_PORT,
		["Content-Type: application/json"], HTTPClient.METHOD_POST, body)
	_ok(request_error == OK, "the relay accepts an HTTP post", "error %d" % request_error)
	for i in range(360):
		relay.poll()
		await process_frame
		if completed[0] and main.bridge.events_received >= 2:
			break
	_ok(completed[0] and completed[1] == 204, "the relay answers 204 No Content",
		"code %d" % completed[1])
	_ok(main.bridge.events_received >= 2, "the POSTed event reaches the game",
		"%d received" % main.bridge.events_received)
	_ok(main.stream_events.top_donors.has("HttpRose"), "the POSTed gift is booked to its donor")

	# --- junk is refused, not forwarded -------------------------------------------------
	var bad: HTTPRequest = HTTPRequest.new()
	root.add_child(bad)
	var bad_done: Array = [false, 0]
	bad.request_completed.connect(func(_result: int, code: int, _headers: PackedStringArray,
			_body: PackedByteArray) -> void:
		bad_done[0] = true
		bad_done[1] = code)
	bad.request("http://127.0.0.1:%d/event" % HTTP_PORT, ["Content-Type: application/json"],
		HTTPClient.METHOD_POST, "this is not an event")
	for i in range(360):
		relay.poll()
		await process_frame
		if bad_done[0]:
			break
	_ok(bad_done[0] and bad_done[1] == 400 and relay.events_refused == 1,
		"a malformed body is refused with 400", "code %d, refused %d" % [bad_done[1],
			relay.events_refused])
	_ok(main.bridge.events_received == 2, "a malformed body never reaches the game",
		"%d received" % main.bridge.events_received)

	# --- the client survives the relay going away ---------------------------------------
	relay.stop()
	for i in range(240):
		await process_frame
		if main.bridge.state == StreamBridge.State.OFFLINE:
			break
	_ok(main.bridge.state == StreamBridge.State.OFFLINE, "the game notices the relay dropped",
		"state %d" % main.bridge.state)

	main.queue_free()
	await process_frame
	print("--- %d checks, %d failures ---" % [checks, failures])
	quit(1 if failures > 0 else 0)
