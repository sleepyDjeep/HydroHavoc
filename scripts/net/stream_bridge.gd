class_name StreamBridge
extends Node

## The game's end of the live-event bridge. It is a WebSocket client to the local relay
## (tools/bridge/bridge.gd, or any relay speaking the same two messages); it never talks to a
## platform itself, so no OAuth token or client secret lives in the game or in this repo.
##
## Off unless a URL is configured: the mock dock in the HUD stays the way to test events
## without one. When the relay drops, the client retries quietly instead of blocking a run.

signal state_changed(state: int)

enum State { OFFLINE, CONNECTING, LIVE }

const RETRY_SECONDS: float = 3.0

var state: State = State.OFFLINE
var url: String = ""
var events_received: int = 0
var ignored_messages: int = 0

var _peer: WebSocketPeer
var _retry: float = 0.0
var _events: StreamEventManager

## Called by the game manager once the scene is up. An empty URL keeps the bridge offline.
func setup(events: StreamEventManager, target_url: String = "") -> void:
	_events = events
	url = target_url.strip_edges()
	_close()
	_retry = 0.0
	if url.is_empty():
		_set_state(State.OFFLINE)

func _process(delta: float) -> void:
	if url.is_empty() or _events == null:
		return
	if _peer == null:
		_retry -= delta
		if _retry <= 0.0:
			_open()
		return

	_peer.poll()
	match _peer.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			_set_state(State.LIVE)
			while _peer.get_available_packet_count() > 0:
				_handle(_peer.get_packet().get_string_from_utf8())
		WebSocketPeer.STATE_CONNECTING:
			_set_state(State.CONNECTING)
		WebSocketPeer.STATE_CLOSED:
			_close()
			_retry = RETRY_SECONDS
			_set_state(State.OFFLINE)

func _open() -> void:
	_peer = WebSocketPeer.new()
	if _peer.connect_to_url(url) != OK:
		_close()
		_retry = RETRY_SECONDS
		_set_state(State.OFFLINE)
		return
	_set_state(State.CONNECTING)

func _close() -> void:
	if _peer:
		_peer.close()
		_peer = null

func _set_state(next: State) -> void:
	if state == next:
		return
	state = next
	state_changed.emit(state)

## One message from the relay. Anything that is not a well-formed event is counted and
## dropped: a relay bug must not be able to put a half-parsed donation on screen.
func _handle(text: String) -> void:
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		ignored_messages += 1
		return
	var message: Dictionary = parsed
	if str(message.get("type", "event")) != "event":
		ignored_messages += 1
		return
	var donor: String = str(message.get("donor", "Viewer"))
	var platform: String = str(message.get("platform", "relay"))
	var kind: String = str(message.get("kind", "bits"))
	var amount: int = int(message.get("amount", 0))
	if amount < 0:
		ignored_messages += 1
		return
	events_received += 1
	if platform.to_lower() == "twitch" or kind.to_lower() == "bits":
		_events.simulate_twitch_event(donor, amount)
	else:
		_events.simulate_tiktok_gift(donor, kind, amount)
