class_name BridgeRelay
extends RefCounted

## The bridge half of the live-event path: it takes a normalised event from a stream tool and
## hands it to whichever game clients are connected.
##
## Two listeners, on loopback only:
##   * a WebSocket server the game connects to (one game, or a preview and a stream copy),
##   * a small HTTP endpoint that stream tools can POST to. Streamer.bot, Mix It Up, a Twitch
##     CLI script or a TikTok relay all already know how to send an HTTP request; none of them
##     can speak this game's WebSocket protocol, and putting OAuth client secrets in a game
##     repository is not acceptable. So the relay takes the request and the game stays a
##     passive client.
##
## Event shape, the same on both sides:
##   {"platform": "twitch", "donor": "Name", "kind": "bits", "amount": 500}
##   {"platform": "tiktok", "donor": "Name", "kind": "rose", "amount": 1}
## `kind` is "bits" or a gift name; the game maps bits to its Twitch tiers and a gift name to
## its TikTok tiers.
##
## No platform credential lives here: authenticating with Twitch, TikTok, Kick or YouTube is
## the stream tool's job, and the relay only ever sees the event it produced. That is a
## deliberate boundary, not an omission - see README "Live bridge".

## How long a half-sent HTTP request is kept before it is dropped. The relay never blocks the
## main loop waiting for one: a blocking read starves the very client that has to send the
## body, which is how the first version of this timed out on every request.
const HTTP_CLIENT_TIMEOUT_MS: int = 10000

var ws_server: TCPServer
var http_server: TCPServer
var ws_port: int = 0
var http_port: int = 0
var peers: Array[WebSocketPeer] = []
var events_relayed: int = 0
var events_refused: int = 0
var _http_clients: Array[Dictionary] = []

func start(p_ws_port: int = 8777, p_http_port: int = 8778, bind_address: String = "127.0.0.1") -> bool:
	stop()
	ws_server = TCPServer.new()
	http_server = TCPServer.new()
	ws_port = p_ws_port
	http_port = p_http_port
	var ws_ok: bool = ws_server.listen(p_ws_port, bind_address) == OK
	var http_ok: bool = http_server.listen(p_http_port, bind_address) == OK
	if not ws_ok or not http_ok:
		stop()
		return false
	return true

func stop() -> void:
	for peer in peers:
		peer.close()
	peers.clear()
	for client in _http_clients:
		var connection: StreamPeerTCP = client["conn"]
		if connection:
			connection.disconnect_from_host()
	_http_clients.clear()
	if ws_server:
		ws_server.stop()
		ws_server = null
	if http_server:
		http_server.stop()
		http_server = null

## Call once per frame (or more often in a test loop).
func poll() -> void:
	_accept_websockets()
	_poll_peers()
	_accept_http()
	_poll_http()

func connected_peers() -> int:
	var count: int = 0
	for peer in peers:
		if peer.get_ready_state() == WebSocketPeer.STATE_OPEN:
			count += 1
	return count

## Normalise one event and hand it to every connected game.
func relay(platform: String, donor: String, kind: String, amount: int) -> void:
	var payload: Dictionary = {
		"type": "event",
		"platform": platform,
		"donor": donor,
		"kind": kind,
		"amount": amount,
	}
	events_relayed += 1
	_broadcast(JSON.stringify(payload))

## Takes one raw HTTP body (JSON) and relays it. Returns false when the body is not an event.
func relay_json(body: String) -> bool:
	# JSON.parse_string() logs an engine error on junk, and a relay port will be hit by
	# browsers and health checks; refuse anything that is not even an object first.
	var trimmed: String = body.strip_edges()
	if not trimmed.begins_with("{"):
		events_refused += 1
		return false
	var parsed: Variant = JSON.parse_string(trimmed)
	if not (parsed is Dictionary):
		events_refused += 1
		return false
	var event: Dictionary = parsed
	var kind: String = str(event.get("kind", event.get("gift", "bits")))
	var amount: int = int(event.get("amount", event.get("coins", 0)))
	if kind.is_empty():
		events_refused += 1
		return false
	relay(str(event.get("platform", "relay")), str(event.get("donor", "Viewer")), kind, amount)
	return true

func _broadcast(text: String) -> void:
	for peer in peers:
		if peer.get_ready_state() == WebSocketPeer.STATE_OPEN:
			peer.send_text(text)

func _accept_websockets() -> void:
	if ws_server == null:
		return
	while ws_server.is_connection_available():
		var connection: StreamPeerTCP = ws_server.take_connection()
		var peer: WebSocketPeer = WebSocketPeer.new()
		peer.accept_stream(connection)
		peers.append(peer)

func _poll_peers() -> void:
	for i in range(peers.size() - 1, -1, -1):
		var peer: WebSocketPeer = peers[i]
		peer.poll()
		if peer.get_ready_state() == WebSocketPeer.STATE_CLOSED:
			peers.remove_at(i)

func _accept_http() -> void:
	if http_server == null:
		return
	while http_server.is_connection_available():
		var connection: StreamPeerTCP = http_server.take_connection()
		_http_clients.append({"conn": connection, "raw": PackedByteArray(),
			"started": Time.get_ticks_msec()})

## Reads whatever has arrived on each pending request and answers the complete ones. Runs once
## per poll, so the main loop keeps turning while a client is mid-send.
func _poll_http() -> void:
	for i in range(_http_clients.size() - 1, -1, -1):
		var client: Dictionary = _http_clients[i]
		var connection: StreamPeerTCP = client["conn"]
		var raw: PackedByteArray = client["raw"]
		connection.poll()
		if connection.get_available_bytes() > 0:
			var chunk: Array = connection.get_data(connection.get_available_bytes())
			raw.append_array(chunk[1])
			client["raw"] = raw

		var split: int = _header_end(raw)
		if split >= 0:
			var head: String = raw.slice(0, split).get_string_from_utf8()
			var length: int = _content_length(head)
			if raw.size() >= split + 4 + length:
				var method: String = head.split(" ")[0] if head.contains(" ") else ""
				var body: String = raw.slice(split + 4, split + 4 + length).get_string_from_utf8()
				if not method.begins_with("POST"):
					# A browser or a health check hitting the port is not a failure.
					_respond(connection, "204 No Content")
				else:
					var accepted: bool = relay_json(body)
					_respond(connection, "204 No Content" if accepted else "400 Bad Request")
				_http_clients.remove_at(i)
				continue

		if Time.get_ticks_msec() - int(client["started"]) > HTTP_CLIENT_TIMEOUT_MS:
			_respond(connection, "400 Bad Request")
			_http_clients.remove_at(i)

func _header_end(raw: PackedByteArray) -> int:
	for i in range(raw.size() - 3):
		if raw[i] == 13 and raw[i + 1] == 10 and raw[i + 2] == 13 and raw[i + 3] == 10:
			return i
	return -1

func _content_length(head: String) -> int:
	for line in head.split("\r\n"):
		var lower: String = line.to_lower()
		if lower.begins_with("content-length:"):
			return int(line.split(":")[1].strip_edges())
	return 0

func _respond(connection: StreamPeerTCP, status: String) -> void:
	var response: String = "HTTP/1.1 " + status + "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
	connection.put_data(response.to_utf8_buffer())
	connection.disconnect_from_host()
