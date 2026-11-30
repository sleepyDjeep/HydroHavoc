#!/usr/bin/env bash
# The local and CI gate: imports the project and parses every GDScript with a real Godot
# binary, then runs the headless tests and, where a display exists, the rendered silhouette
# check.
#
#   GODOT=/path/to/godot ./tools/check.sh
#   MEASURE_PROPS=0 GODOT=... ./tools/check.sh   # skip the windowed step on a desktop
#
# Exits non-zero if any step fails. Headless runs print a SKIP for the windowed step rather
# than failing, so the same script works in CI and on a developer machine.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

GODOT="${GODOT:-}"
if [ -z "$GODOT" ]; then
	for candidate in godot godot4 Godot; do
		if command -v "$candidate" >/dev/null 2>&1; then
			GODOT="$candidate"
			break
		fi
	done
fi

if [ -z "$GODOT" ]; then
	echo "error: no Godot binary found. Set GODOT=/path/to/godot (4.7.x)." >&2
	exit 2
fi

if ! command -v "$GODOT" >/dev/null 2>&1 && [ ! -x "$GODOT" ]; then
	echo "error: GODOT='$GODOT' is not executable." >&2
	exit 2
fi

echo "engine: $("$GODOT" --version 2>/dev/null | tail -n 1)"
echo "project: $ROOT"

echo "== import =="
if ! "$GODOT" --headless --path "$ROOT" --import; then
	echo "FAIL: project import did not complete." >&2
	exit 1
fi

echo "== parse =="
total=0
failed=0

while IFS= read -r file; do
	rel="${file#"$ROOT"/}"
	total=$((total + 1))
	if "$GODOT" --headless --path "$ROOT" --check-only --script "res://$rel" >/dev/null 2>&1; then
		echo "PASS $rel"
	else
		echo "FAIL $rel"
		"$GODOT" --headless --path "$ROOT" --check-only --script "res://$rel" 2>&1 | sed 's/^/    /'
		failed=$((failed + 1))
	fi
done < <(find "$ROOT/scripts" "$ROOT/tests" "$ROOT/tools" -name '*.gd' | sort)

if [ "$total" -eq 0 ]; then
	echo "FAIL: no scripts found under $ROOT/scripts." >&2
	exit 1
fi

if [ "$failed" -ne 0 ]; then
	echo "FAIL: $failed of $total scripts did not parse." >&2
	exit 1
fi

echo "OK: $total scripts parsed."

echo "== boot =="
# Input bindings, ability cooldowns, HUD layout and runtime strings: the parts of the game that
# no geometry or fluid test can see.
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/boot_test.gd"; then
	echo "FAIL: the scene did not boot cleanly." >&2
	exit 1
fi

echo "OK: boot test passes."

echo "== sim invariants =="
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/sim_invariants.gd"; then
	echo "FAIL: simulation invariants broke." >&2
	exit 1
fi

echo "OK: simulation invariants hold."

echo "== run loop =="
# The wave clock, the piece budget, the rain hand-off and the win/lose transitions. The
# director is driven with a fake clock, then the real scene is booted to check the wiring.
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/run_loop_test.gd"; then
	echo "FAIL: the run loop broke." >&2
	exit 1
fi

echo "OK: run loop holds."

echo "== shell =="
# Settings and bests on disk, the menu's buttons, the pause toggle and the audio cues.
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/shell_test.gd"; then
	echo "FAIL: the shell around the game broke." >&2
	exit 1
fi

echo "OK: shell holds."

echo "== live bridge =="
# The relay and the game's client, end to end over loopback: no platform account is used,
# which is the point of keeping authentication in the stream tool rather than here.
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/bridge_test.gd"; then
	echo "FAIL: the live bridge broke." >&2
	exit 1
fi

echo "OK: live bridge holds."

echo "== donor name policy =="
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/name_policy_test.gd"; then
	echo "FAIL: donor name policy broke." >&2
	exit 1
fi

echo "OK: donor name policy holds."

echo "== prop sizes =="
# Headless, so a sizing regression fails here rather than waiting for someone to run the
# windowed silhouette harness in tests/measure_props.gd.
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/prop_size.gd"; then
	echo "FAIL: prop sizes moved away from the baseline." >&2
	exit 1
fi

echo "OK: prop sizes match the baseline."

echo "== float heights =="
# The silhouette step hides the water to get reproducible pixels, so this is the only place
# that knows where a prop sits in it.
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/float_height.gd"; then
	echo "FAIL: props no longer float where they used to." >&2
	exit 1
fi

echo "OK: float heights match the baseline."

echo "== art pass =="
# The prop surfaces ship as texture files, the terrain gets the water surface heightfield
# for its wet shoreline, and the water shader keeps its reflection/refraction uniforms.
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/art_pass.gd"; then
	echo "FAIL: the art pass regressed (texture, shoreline heightfield or water uniforms)." >&2
	exit 1
fi

echo "OK: art pass holds."

echo "== arena maps =="
# Every hand-built arena: unique layout, starter pool, rim and cursor clean, and the measured
# wave ramp still holds passively (wave 1 survivable, wave 5 not). Then the rotation itself.
if ! "$GODOT" --headless --path "$ROOT" --script "res://tests/map_variety.gd"; then
	echo "FAIL: the arena rotation broke." >&2
	exit 1
fi

echo "OK: arena maps hold."

echo "== prop silhouettes =="
# The rendered check needs a real framebuffer, so it runs only where a display exists: CI
# stays green and headless, while a developer machine measures the actual pixels instead of
# relying on someone remembering to run the harness by hand. MEASURE_PROPS=0 skips it
# (fast iteration), MEASURE_PROPS=1 forces it.
windowed=0
case "${OS:-}:$(uname -s)" in
	*Windows_NT*|MINGW*|MSYS*|CYGWIN*) windowed=1 ;;
esac
if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
	windowed=1
fi
case "${MEASURE_PROPS:-}" in
	0) windowed=0 ;;
	1) windowed=1 ;;
esac

if [ "$windowed" -eq 0 ]; then
	echo "SKIP prop silhouettes: no display available, so no pixels can be read (expected on headless CI)."
	echo "     Run it where a window can open: \"\$GODOT\" --path \"$ROOT\" --script res://tests/measure_props.gd"
else
	echo "rendering four props at 1280x720; this takes a minute."
	log="$(mktemp)"
	# The verdict is the harness's own summary, not only the exit status. Godot on Windows
	# occasionally dies in its window teardown with signal 11 *after* the last check has
	# printed: the crash frames are user32/opengl32/uxtheme window destruction and nothing of
	# the run is left to execute. Only a summary that parses to zero failures forgives a
	# nonzero exit, so a crash before the summary or any change to the wording fails the gate.
	"$GODOT" --path "$ROOT" --script "res://tests/measure_props.gd" 2>&1 | tee "$log"
	status="${PIPESTATUS[0]}"
	failures="$(awk '/--- [0-9]+ checks, [0-9]+ failures ---/ { f = $(NF - 2) } END { print f }' "$log")"
	if [ "$status" -ne 0 ]; then
		if [ "$failures" = "0" ]; then
			# Keep the transcript so the crash can be reported upstream and a fix tested later:
			# it holds the harness output and the engine's dump in order. .verify is gitignored,
			# so this is local evidence, not a tracked file.
			stamp="$(date +%Y%m%d-%H%M%S)"
			dump="$ROOT/.verify/teardown_crash_$stamp.log"
			mkdir -p "$ROOT/.verify"
			cp "$log" "$dump"
			printf 'gate: Godot exited %s after a clean verdict
' "$status" >> "$dump"
			echo "note: Godot exited $status after a clean verdict; treating it as a teardown crash."
			echo "      kept the transcript at $dump"
		else
			echo "FAIL: rendered prop silhouettes moved away from the baseline (see .verify/*.png)." >&2
			echo "      If no window could actually open here, rerun with MEASURE_PROPS=0." >&2
			rm -f "$log"
			exit 1
		fi
	fi
	rm -f "$log"
	echo "OK: rendered prop silhouettes match the baseline."
fi

echo "all checks passed."
