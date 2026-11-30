# HydroHavoc

A 2.5D water-puzzle game in the spirit of *Wetrix*, built in Godot 4.7 with a streamer audience in mind: viewers drop water and props into the arena you are trying to keep above sea level.

**Status: prototype.** The simulation, placement rules, scoring on evaporation, four floating prop classes, three hand-built arenas that rotate per run, a five-wave run loop with win/lose, a menu with pause, settings and saved bests, procedural sound, and a mock audience-event dock are in place. There is no live platform connection, but the web build is playable at <https://sleepydjeep.github.io/HydroHavoc/>. See [What works](#what-works) and [What is not built yet](#what-is-not-built-yet) before assuming any feature exists.

![HydroHavoc in a run: a rubber duck, gift crate, heavy anchor and streamer mascot floating in a rain-fed basin, with a dark wet band where the terrain meets the water](screenshot_props_slice.png)

*Current build at 1920x1080: authored prop textures, a wet band on the shoreline, and a water surface with a planar mirror, a fresnel sky tint and screen-space refraction.*

---

## What works

- **Water simulation** — a 32x32 heightfield stepped at a fixed 30 Hz with explicit flux advection (`scripts/core/fluid_sim.gd`). Water flows downhill, drains over the arena rim, and total spilled volume is accumulated separately from what is still on the field.
- **Placement** — a rotating polyomino queue with six piece kinds: wall (upper), trench (downer), water drop, fireball, bomb and sponge (`scripts/core/piece_manager.gd`). 11 shape templates, 4 pieces visible in the queue.
- **Three hand-built arenas** — Starter Basin (the original), Twin Basins (two 4x4 pools in opposite corners) and Causeway (the basin split by a low wall). A run starts on one and every restart moves to the next, wrapping after the third; `scripts/core/arena_maps.gd` builds them as pure heightfields and the wave-start alert names the map. `tests/map_variety.gd` (41 checks, in the gate) pins the rotation, checks each arena starts with 28-43 L of pooled water, a dry rim and a buildable cursor cell, and rains a passive 45 s wave at wave 1's and wave 5's rate: every arena spills 27.6-28.4 L in wave 1 (under the 35 L drain) and 59.1-60.9 L in wave 5 (over it), so the measured ramp still holds and a new layout cannot turn a wave into a free pass or an unwinnable one.
- **Abilities on `1` / `2` / `3`** — Flash Freeze (10 s cooldown), Solar Ray (4 s), Seismic Anchor (12 s). Each is gated by its own cooldown and the HUD buttons show the remaining seconds and disable themselves (`scripts/core/game_manager.gd`, `scripts/ui/game_hud.gd`).
- **Five-wave run loop** — a wave hands out a finite piece budget (16, 15, 14, 13, 12) and rains at a fixed rate (0.7, 0.9, 1.1, 1.3, 1.5 L/s). The drain meter is the clock: crossing 35 L of spill ends the run, clearing all five waves wins it, and each clear pays `400 x wave`. A six-second break sits between waves, `R` starts a fresh run from the over screen, and the top bar shows the wave, the clock and the pieces left (`scripts/core/run_director.gd`). The rain rates are measured, not guessed: a passive arena spills 15.8 L per 45 s wave at 0.4 L/s, 31.5 L at 0.8 and 47.3 L at 1.2, so wave 1 tolerates an idle player while wave 5 overflows one about 27 s in. The ramp assumes the player boils, freezes or digs; it has **not** been play-tested by a human yet.
- **Scoring** — only evaporation scores. Boiling standing water with a fireball, Solar Ray or sponge raises a multiplier; the multiplier decays back to 1x after 5 s without a boil.
- **Spill pressure** — spilled volume fills the drain meter against a 35 L earthquake threshold. Crossing it shatters random wall cells, shakes the camera and resets the meter. It does not end the run.
- **Floating props** — four classes with distinct geometry: rubber duck, gift crate (`assets/models/props/gift_crate.glb`), heavy anchor and streamer mascot (`assets/models/characters/streamer_mascot.glb`). The duck, crate and anchor carry authored 256x256 textures (`assets/textures/duck_rubber.png`, `crate_wood.png`, `anchor_iron.png`); the mascot keeps its imported one. Each class is normalised to a target height between 1.35 m (crate) and 2.6 m (anchor) so it is identifiable at 720p from the default camera, with a donor nameplate above it. They are buoyant, drift with surface flow, tilt with the wave field, boil away for bonus points inside a steam radius and plunge if they reach the rim. Spawning is capped at 36 mascot-equivalents of live props (mascot 1.0, anchor 0.6, crate 0.5, duck 0.4 — 36 mascots, or a mixed pile of about 64), so gift spam cannot walk the frame past the budget the frame rate assumes; a refused gift shows a `PROP LIMIT REACHED` toast and logs a warning. A saturated budget measures about 122-130 fps mean at 1080p on the machine in [Performance](#performance).
- **Art pass on the water and shore** — three authored textures replace the generated prop textures: rubber for the duck, plank grain for the crate and pitted iron for the anchor (`assets/textures/`). The terrain shader takes a 32x32 wetness map that `WaterMeshBuilder` publishes from the CPU (each wet cell fully wet, a two-cell spread of its surface level, and a 1.2 m band above it fading with `smoothstep`), so a dark, glossy band follows the real waterline and opens up again when the water drains. The water has a real planar reflection: `scripts/core/water_reflection.gd` mirrors a second camera through the pool's mean surface and renders the scene — minus the water, which would recurse, and the nameplates, which would show backwards — into a 40%-resolution viewport every frame; `water.gdshader` samples that image with the flipped screen UV, then offsets each lookup by the fragment's height above the pool's mean plane (`reflection_plane_y` and `reflection_height_scale`): every cell is sampled as if it had been mirrored through a plane at its own surface height, so a crest or trough keeps its reflection attached instead of leaving it on the averaged plane. On the mean plane the lookup is exactly the old screen UV. Water that recedes leaves damp ground behind: `WaterMeshBuilder` keeps a second 32x32 map that every wet cell sets to full and every dry rebuild dries by 4/255, and the terrain shader darkens and glosses those cells (`damp_texture`, `damp_strength`), so a spill leaves a puddle that fades instead of the bank snapping dry the frame the water leaves. It also adds animated caustics: procedural light filaments riding on the water colour, drifting with time and strongest over the shallow bank, generated from world position and a clock so WebGL 2 needs no extra buffer. Behind the mirror it samples the screen copy for refraction, tints toward a sky colour with a Fresnel term, and keeps its depth-keyed foam; `assets/shaders/terrain.gdshader` and `water.gdshader`. `tests/art_pass.gd` (38 checks, in the gate) proves the textures ship at 256x256 and are bound to four prop classes, the shader uniforms exist (including the planar reflection, its strength and the caustic light), the mirror camera exists and its mask skips the water and nameplate layers, the reflection plane sits on the starter pool and follows the surface when water is added, the per-cell height scale is non-zero, the map publishes 68 wet cells at boot with a non-zero peak, the band follows the water when it is drained and refilled, a drained cell keeps damp ground that dries over later rebuilds, and the README's dampness sentence matches the shipped map. The web build turns the screen copy and the depth-keyed foam off (`screen_mix`/`foam_strength` 0.0) because Compatibility has no dependable read for either; the pool keeps its depth colour there.
- **Live bridge (local relay)** — `tools/bridge/bridge.gd` runs next to the game, serves it over WebSocket (`ws://127.0.0.1:8777`) and takes platform events as an HTTP POST (`http://127.0.0.1:8778/event`): `{"platform":"twitch","donor":"Name","kind":"bits","amount":500}`. Set `LIVE BRIDGE` in Settings to point the game at it. The game never talks to a platform and holds no credential: authenticating with Twitch, TikTok, Kick or YouTube is the stream tool's job (Streamer.bot, Mix It Up, Twitch CLI, a TikTok relay), which then POSTs the event. `--sim=10` on the bridge emits a test event every ten seconds for a layout check with nothing attached. See [Live bridge](#live-bridge).
- **Mock audience dock** — HUD buttons inject Bits (100/500/1000) and TikTok gifts (Rose, Galaxy, Lion); `Tab` injects a random 100-Bit event. These call `StreamEventManager.simulate_*` directly. Nothing is read from a network socket yet.
- **Menu, pause, settings, save** — the game opens on a title screen (`scenes/menu.tscn`) offering Start Run, Settings (master volume, fullscreen) and Quit. `Esc` pauses a run with the wave clock, rain and sim stopped together; `M` from the pause panel returns to the menu. Settings, best score, best wave and the finished-run count live in `user://hydro_havoc.cfg` and are written when a run ends, so a crash at exit cannot cost the score.
- **Procedural sound** — no audio files ship with the project; the splash, boil, plunge, quake, wave-clear, win/lose stings and UI click are synthesised once at start-up into 16-bit mono `AudioStreamWAV`s (`scripts/core/sfx.gd`) and played through a per-scene voice pool. The settings slider drives the master bus.
- **Playable web demo** — <https://sleepydjeep.github.io/HydroHavoc/>. GitHub Actions exports the Web preset on every push to `main` and publishes the artifact (`.github/workflows/deploy-web.yml`), so nothing generated is committed. The build is single-threaded because Pages cannot send the COOP/COEP headers SharedArrayBuffer needs, and it runs on the Compatibility (WebGL 2) renderer, where screen-space AA is unavailable, so `project.godot` disables FXAA for the web feature (`screen_space_aa.web=0`) and the console boots clean.
- **Two camera/HUD arrangements** — `T` swaps the HUD into its portrait arrangement and pulls the camera back with a wider field of view (16:9 ↔ 9:16 framing).

## What is not built yet

- **No in-game platform client.** Twitch, TikTok, Kick and YouTube are not connected directly: there is no OAuth flow, no EventSub subscription and no TikTok protocol client in the game. The relay takes normalised events from whatever stream tool the broadcaster already uses. TikTok has no official gift API, so it needs a third-party relay that can POST; that is a limitation of the platform, not a promise this project makes.
- **Primitive geometry and no authored models.** The duck and anchor are still built from spheres and cylinders in code, the crate is a box with a bevel and the mascot is the one imported model; the textures are authored, the meshes are not. There are no authored models for the arena, props or water.
- **The planar reflection is a per-cell height approximation of a one-plane pass.** The mirror itself is still rendered once by a camera reflected through the pool's mean plane, at 40% resolution, and the shader then samples it as if each fragment had a plane at its own surface height (a bounded vertical offset). That keeps reflections on crests and troughs instead of the averaged plane, but a facet's tilt beyond its height is approximated rather than ray-traced, and the image is softer than the direct one. There is no screen-space reflection, the water itself is not reflected and there is no underwater view; the caustics are a procedural look on the water colour rather than light simulated onto the pool bed. The wet band is a shading effect driven by the water level, not flowing water; puddles come from the dampness map, which fades only while the sim rebuilds, so a still pool leaves damp ground in place rather than evaporating it on a wall clock.
- **Performance is measured on one machine only.** `tools/bench.gd` records a full prop budget at both layouts, but there is no CPU/GPU split, no profile against a mid-range GPU, and no stream-software overhead (OBS capture, the relay) in the numbers.

## Live bridge

`tools/bridge/bridge.gd` is a loopback relay: the game is a WebSocket client, the relay is the HTTP endpoint a stream tool posts to.

```bash
"$GODOT" --headless --path . --script res://tools/bridge/bridge.gd            # serve the game
"$GODOT" --headless --path . --script res://tools/bridge/bridge.gd -- --sim=10 # plus a test event every 10 s

curl -X POST http://127.0.0.1:8778/event \
     -d '{"platform":"twitch","donor":"Name","kind":"bits","amount":500}'
```

Turn on **Settings -> Live bridge** in the menu (it stores the relay URL in `user://hydro_havoc.cfg`), start a run, and the dock reads `LIVE BRIDGE: ON`. A bits event takes the same tiers as the mock dock (under 50 a duck, under 200 a water bomb, under 500 a sponge rescue, under 1000 a tsunami, otherwise a volcano bomb); a gift event takes a TikTok gift name (`rose`, `ice cream`, `doughnut`, `galaxy`, `lion`, `universe`) and its coin value.

Security boundary: the relay binds `127.0.0.1` only, accepts no credentials, and refuses anything that is not a JSON object. Platform secrets stay in the stream tool. `tests/bridge_test.gd` runs the relay and the game client in one process and delivers an event down both paths, so the protocol is exercised without an account.

## Performance

`tools/bench.gd` fills the 36-unit prop budget with 90 rubber ducks, starts a run so the rain and waves are live, turns vsync off, and measures 600 frames after a 120-frame warm-up at each layout:

```bash
godot --path . --script res://tools/bench.gd
```

Measured 2026-11-30 on an RTX 4060 Laptop GPU, Godot 4.7.2 Vulkan Forward+, windowed, 20-thread CPU. Two clean runs with the planar reflection on, worse of the two per layout (a third run caught a 130 ms host stall and is not in the table):

| Layout | Mean | Median | 95th percentile | Worst | Draw calls | Primitives |
| --- | --- | --- | --- | --- | --- | --- |
| 1920x1080 (16:9) | 8.53 ms (117 fps) | 7.47 ms | 15.50 ms | 24.42 ms | 1231 | 3.98 M |
| 1080x1920 (9:16) | 5.05 ms (198 fps) | 4.28 ms | 8.97 ms | 15.00 ms | 661 | 2.13 M |

The median is comfortably inside a 16.7 ms frame at both layouts, and the 95th percentile at 1080p is 15.5 ms rather than sitting on the 60 fps line; the planar reflection pass costs about 1 ms of that (a half-resolution every-frame pass cost about 2.5 ms, and throttling the viewport to `UPDATE_ONCE` every other frame made it worse because the waiting target stalls the pipeline, so the savings come from the 40% render scale). The tail is not simulation catch-up: every run of the bench saw at most one 30 Hz step in a frame, so the 4-step catch-up cap never engaged. What a step makes expensive is the work it triggers — a full water-mesh rebuild, now including the wetness spread (about 1.0 ms mean on frames that did not step and 3.3-3.8 ms on frames that did) and a nameplate layout that re-solves all 90 plates whenever they overlap (about 2.9 ms mean). A step frame has a median of 13.5 ms against 5.4 ms for a frame that does not step; that cost is the 95th percentile, and it is the price of the 30 Hz tick rather than a backlog. The wetness spread is separable (a horizontal then a vertical five-tap max) so it reads 10k cells rather than scanning 25 neighbours per cell; the first version cost about 0.5-1 ms more per rebuild. Portrait draws roughly half the geometry of landscape because the default camera frames less of the arena, which is why its mean is lower even though the pixel count is the same. The discarded run had a single 130.94 ms frame with 1.2 ms of sim and 1.9 ms of water work, which is the host stalling rather than frame work; the table keeps the worse of the two clean runs. These are numbers from one machine, with no profiler: they say the budget is survivable, not what the cost is on lower-end hardware.

## Controls

| Action | Input |
| :--- | :--- |
| Move placement cursor | `W` `A` `S` `D` or arrow keys |
| Rotate piece | `R` or `E` |
| Drop piece | `Space` or `Enter` |
| Toggle 16:9 / 9:16 framing | `T` or the HUD button |
| Ability 1 — Flash Freeze (10 s) | `1` |
| Ability 2 — Solar Ray (4 s) | `2` |
| Ability 3 — Seismic Anchor (12 s) | `3` |
| Pause / resume | `Esc` |
| Return to the menu (from the pause panel) | `M` |
| Restart after the run ends | `R` |
| Inject a test donation | `Tab` (debug shortcut, see the mock dock in the HUD) |

## Donor names on screen

Viewer-supplied names reach prop nameplates, gift alerts and the VIP throne, so they pass through `scripts/core/name_policy.gd` first:

- Names are stripped of control characters, zero-width and bidi-override characters, and collapsed whitespace, then clamped to 16 characters (`...` when trimmed). A name cannot reflow a plate, add a second line, or visually reorder itself.
- A blocklist is matched after folding case, punctuation, spacing, leet substitutions (`0 1 3 4 5 7 8 @ $`) and repeated letters, so `n i g g 3 r` is caught like any other spelling.
- Anything that matches is replaced with `Viewer` rather than masked, and the name itself is not written to the log.

The blocklist lives in `user://name_blocklist.txt` (`%APPDATA%\Godot\app_userdata\HydroHavoc\name_blocklist.txt` on Windows). It is created with a default list on first run and is plain text, one entry per line: `*term*` matches anywhere in a name, a bare `term` matches only the whole name. Substring entries can catch innocent words, so switch an entry to a bare word if that matters. Edit the file and restart, or delete it to restore the defaults.

## Running it

1. Install Godot 4.7.x with the Forward+ renderer (the project was last booted on 4.7.2). The main scene is the menu; a run starts from there.
2. Open `project.godot` in the editor once so resources are imported, or run the import step below.
3. Run the project (`F5`), or from a shell:

```bash
godot --path .
```

### Checking the scripts

`tools/check.sh` imports the project, parses every script with a real Godot binary, then runs the tests: `tests/sim_invariants.gd` (a seeded, scripted run that asserts water mass conservation, no non-finite field values, no leaked or orphaned props, and that the fixed-step sim's catch-up cap holds under a frame spike), `tests/boot_test.gd`, `tests/name_policy_test.gd`, `tests/prop_size.gd`, `tests/float_height.gd` and `tests/art_pass.gd`. A syntax error or a physics regression fails loudly instead of surfacing at runtime:

```bash
GODOT=/path/to/godot ./tools/check.sh
```

The last step is the rendered silhouette check, `tests/measure_props.gd`. It needs a real framebuffer, so the gate runs it when a display is available (Windows, or `DISPLAY`/`WAYLAND_DISPLAY` set) and prints `SKIP prop silhouettes: no display available` on headless CI, which stays green. On a desktop the pixels you actually ship are compared to the baseline every run; `MEASURE_PROPS=0` skips the step for a quick iteration and `MEASURE_PROPS=1` forces it.

## Project layout

```
.github/workflows/ci.yml      Godot import/parse/test gate
.github/workflows/deploy-web.yml  Web export and GitHub Pages deploy
scenes/main.tscn              Arena, camera rig, prop manager, HUD
scenes/ui/hud.tscn            Top bar, score, queue, ability buttons, mock dock
scripts/core/fluid_sim.gd     Heightfield water: flux advection, spill accounting, revision counter
scripts/core/game_manager.gd  Input, placement, scoring, abilities, hazards, quake
scripts/core/piece_manager.gd Piece templates, weighted queue, rotation
scripts/core/arena_maps.gd   Hand-built starting arenas and their per-run rotation
scripts/core/stream_event_manager.gd  Mock audience event hub (no network)
scripts/core/name_policy.gd   Donor-name clamp and blocklist for on-screen names
scripts/core/terrain_mesh_builder.gd  Terrain surface mesh
scripts/core/water_mesh_builder.gd    Water surface mesh
scripts/props/prop_manager.gd Spawning, splash waves, steam vaporisation
scripts/props/floating_prop.gd Buoyancy, drift, tilt, nameplate
scripts/ui/game_hud.gd        Meter/queue/cooldown updates, alerts
assets/shaders/               Terrain and water shaders
assets/textures/              Authored prop textures (duck rubber, crate wood, anchor iron)
tools/check.sh                Import, parse and test gate used locally and in CI
tests/art_pass.gd            Prop textures, wetness map, shoreline and water shader checks
tests/map_variety.gd          Arena layouts, starter pools and passive wave probes
```

## Verification status

Last checked on 2026-11-30 with Godot 4.7.2:

- `--headless --import` completed and all 31 scripts passed `--check-only`.
- Prop sizes are part of the gate: `tests/prop_size.gd` runs headless and compares each class's target height, fitted scale, seating and 720p projected extent against `tests/prop_size_baseline.json`, so a sizing change fails CI without a window.
- Boot, input and HUD are part of the gate: `tests/boot_test.gd` presses `ability_1`/`ability_2`/`ability_3` through the real `InputMap` and asserts each starts its cooldown (10/4/12 s), greys its HUD button and refuses to re-fire while cooling, then re-arms at zero; it lays the HUD out in a 1920x1080 SubViewport and asserts the water and drain meters clear the score box, and walks every runtime string for non-ASCII text.
- Float height is part of the gate too: `tests/float_height.gd` pins each class's submerge fraction, y offset and the resulting draft (`SUBMERGE_FRACTION * height - offset`: duck 0.33 m, crate 0.088 m, anchor 0.21 m, mascot 0.21 m), then settles each prop into a real 2 m basin of a real `FluidSim` through its own `_process` and checks the geometry lands there — including the anchor's bed clearance, and a second 4 m basin proving the anchor stops sinking with its crown still out of the water instead of disappearing under the surface.
- The art pass is part of the gate: `tests/art_pass.gd` (38 checks) asserts the three authored textures ship at 256x256 and are bound to the duck, crate and anchor, the terrain wetness map is a 32x32 texture with 68 wet cells at boot that moves when water is added, the planar reflection exists end to end — the shader uniform and its strength, a mirror camera rendering to a viewport, layer masks that skip the water and the nameplates, a texture actually handed to the water material, a reflection plane sitting on the starter pool that follows the surface when water is added, and the per-cell height scale applied to the mirror lookup — the terrain gets a 32x32 dampness map that keeps a drained cell dark and glossy before drying out, and the water shader carries the caustic light uniforms and generates its pattern from world position and time. The same file also reads README.md and fails if its dampness text stops matching the shipped map.
- Rendered silhouettes are pinned separately in `tests/prop_silhouette_720p.json` (duck 60x56, crate 42x58, anchor 75x88, mascot 78x97 px, nameplate line 26 px; the keyed captures hide the water, the terrain and the HUD, so each silhouette is the prop's own pixels against the flat sky rather than what the waterline or the wet band happens to leave showing). `tests/measure_props.gd` reproduces them to the pixel — it seeds the world, waits for the frame to stop changing, and four consecutive runs measured 0.0% drift — and it is the gate's last step wherever a display exists; headless runs skip it with a message instead of failing. The baseline also records the engine build, renderer, GPU and MSAA level that produced it. Pixel numbers are asserted only where a run matches that environment; anywhere else the harness prints a `SOFT COMPARISON` header listing every field that differs and reports `SOFT-PASS`/`SOFT-DIFF` without failing, so another GPU or a driver update cannot present itself as a prop-size regression.
- The frame budget was measured with `tools/bench.gd` (2026-11-30, RTX 4060 Laptop, Vulkan Forward+) at a saturated prop budget: 117-120 fps mean at 1920x1080 and 198-208 fps at 1080x1920, medians of 7.5-7.9 ms and 4.2-4.3 ms, 95th percentiles of 15.5-16.7 ms and 8.0-9.0 ms (one run on this host caught a 130 ms stall and was discarded). The bench also records, per frame, how many catch-up steps ran, how long they took, whether the water mesh was rebuilt and how long that took, and the nameplate-layout cost, so a tail can be attributed; the 4-step catch-up cap was never reached in these runs. It is not in the gate because timing depends on the machine.
- The Web export is published to GitHub Pages (2026-11-30): `.github/workflows/deploy-web.yml` exports the Web preset with Godot 4.7.2 and deploys the artifact, and the live URL was loaded in Chromium (Compatibility/WebGL 2, single-threaded) where the menu booted with no console errors, 4xx responses or failed requests, Start Run entered wave 1 with 16 pieces, and the arena, water and HUD rendered. The network log shows only `index.html`, `index.js`, `index.wasm` (served as `application/wasm`) and `index.pck`. Compatibility has no dependable depth read for the foam and its screen copy is white, so the web build sets `screen_mix` and `foam_strength` to 0.0 and the pool keeps its depth colour instead of turning milk-white; the desktop build keeps both. The planar reflection is not a screen-space effect, so it runs on WebGL 2 unchanged: the local web boot check saw the cursor's mirror in the pool with no console errors, and the engine reports the build as single-threaded. No build is committed and `build/` is gitignored. The earlier local check found one real defect: the bridge status line overflowed the stream dock and was clipped, which `tests/boot_test.gd` now asserts against.
- The live bridge is part of the gate: `tests/bridge_test.gd` starts the relay on loopback, connects the real scene to it, and delivers one event over the WebSocket and one as the HTTP POST a stream tool sends, then reads both back from the game's donor bookkeeping; it also checks a malformed body is refused with 400 and never reaches the game, and that the client notices the relay going away. 13 checks. No platform account is involved, which is the point: authentication lives in the stream tool.
- The shell is part of the gate: `tests/shell_test.gd` round-trips settings and bests through a scratch config file, checks the volume slider reaches the master bus, that every audio cue carries samples, that the menu's Start/Settings/Back buttons do what they say, that `Esc` pauses and resumes the run, and that a finished run writes its score to disk. 27 checks. The file itself is written to `user://hydro_havoc.cfg` (`%APPDATA%\Godot\app_userdata\HydroHavoc\hydro_havoc.cfg` on Windows).
- The arena rotation is part of the gate: `tests/map_variety.gd` pins the three hand-built maps (unique layouts, 28.8-43.2 L starter pools, dry rims, buildable cursor cell), probes each passively for a full 45 s wave at 0.7 and 1.5 L/s (wave 1 spills 27.6-28.4 L, under the 35 L drain; wave 5 spills 59.1-60.9 L, over it), and boots the scene to check that boot is the starter basin, each restart advances, the cycle wraps, props are cleared and the pool is replaced rather than added to. 41 checks.
- The run loop is part of the gate: `tests/run_loop_test.gd` drives the wave director with a fake clock (budgets, rain accrual, wave clear and bonus, break, win, loss, no placement after the end) and then boots the real scene to check that a frame's rain reaches the field and the conservation ledger, that a placement spends a piece, that crossing the drain threshold ends the run with the overlay, and that a restart begins a fresh run. 36 checks.
- A scripted windowed boot of `scenes/main.tscn` ran 37 assertions with 0 failures: all four prop classes spawned with distinct geometry, the top-bar meters were measured clear of the score box, abilities `1`/`2`/`3` bound to the expected keycodes and applied their cooldowns, and no non-ASCII text was left in runtime strings.

Not verified: the 9:16 HUD arrangement on a physical portrait display, any real platform API, and the wave ramp's difficulty with a human player.

## Repo notes

- No export is committed. `.github/workflows/deploy-web.yml` builds the Web export on every push to `main` and publishes it to GitHub Pages at <https://sleepydjeep.github.io/HydroHavoc/>; `build/` stays gitignored.
- CI (`.github/workflows/ci.yml`) pins Godot 4.7.2 and runs `tools/check.sh`. Bump `GODOT_VERSION` in both workflows when the engine is upgraded.
- Licence: MIT, see [LICENSE](LICENSE). Changes are listed in [CHANGELOG.md](CHANGELOG.md).
