shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_back, diffuse_burley, specular_schlick_ggx;

uniform vec4 water_color : source_color = vec4(0.10, 0.62, 0.86, 0.82);
uniform vec4 foam_color : source_color = vec4(0.88, 0.98, 1.0, 0.95);
uniform vec4 deep_color : source_color = vec4(0.05, 0.34, 0.62, 0.9);
uniform vec4 sky_color : source_color = vec4(0.42, 0.58, 0.80, 1.0);
uniform float metallic : hint_range(0.0, 1.0) = 0.1;
uniform float roughness : hint_range(0.0, 1.0) = 0.15;
uniform float wave_speed : hint_range(0.0, 5.0) = 1.2;
uniform float wave_amplitude : hint_range(0.0, 0.5) = 0.04;
// How thick the water column can be and still read as shoreline, in metres. Kept tight: the
// basin is only a few tenths of a metre deep in play, and a wide band turned the whole pool
// into milk.
uniform float foam_depth : hint_range(0.0, 1.0) = 0.16;
// How far the deep colour takes over, in metres of water column.
uniform float deep_depth : hint_range(0.2, 4.0) = 0.9;
// Fresnel sky tint at grazing angles, and how hard the refracted image bends at the surface.
uniform float reflection_strength : hint_range(0.0, 1.0) = 0.30;
uniform float refraction_strength : hint_range(0.0, 0.2) = 0.030;
// The screen copy and the depth buffer are not dependable on the Compatibility renderer the
// web build uses: the depth read comes back as a flat value, which turns the whole pool into
// foam. The web build therefore sets screen_mix and foam_strength to zero and keeps the
// depth-coloured surface; the desktop build leaves both on.
uniform float screen_mix : hint_range(0.0, 1.0) = 0.30;
uniform float foam_strength : hint_range(0.0, 1.0) = 1.0;
// The mirrored scene rendered by WaterReflection (a camera reflected through the water plane,
// half resolution). planar_strength is how much of the sky tint is replaced by that image; the
// mix itself is a base reflectivity plus a Fresnel term, so props stay visible in the pool at
// the default top-down camera instead of only at grazing angles.
uniform sampler2D reflection_texture : hint_default_black, filter_linear;
uniform float planar_strength : hint_range(0.0, 1.0) = 0.85;
// The mirror pass is rendered from one camera reflected through the pool's mean plane, but
// each fragment samples it as if it had been mirrored through a plane at its own surface
// height: the height offset below is that per-cell plane selection. A cell sitting on the
// mean plane samples exactly where the old screen UV did; a crest or trough pulls its own
// reflection back onto itself instead of leaving it on the averaged plane. The offset is
// bounded UV units, so the one rendered mirror cannot smear across the pool; the tilt of the
// facet beyond its height is still an approximation of the one-plane pass.
uniform float reflection_plane_y = 1.5;
uniform float reflection_height_scale : hint_range(0.0, 0.5) = 0.08;
// 1 applies the per-cell correction; 0 restores the old screen-UV sample. Both builds use the
// corrected path; the switch exists so a capture can prove the difference on one frozen frame.
uniform float reflection_projection : hint_range(0.0, 1.0) = 1.0;
// Caustic light: the bright filaments sunlight focuses through a moving surface. This is a
// procedural look, not a photon simulation - it rides on the water colour and is strongest
// over the shallow bank, where the pool floor is visible through the surface.
uniform vec4 caustic_color : source_color = vec4(0.72, 0.95, 1.0, 1.0);
uniform float caustic_strength : hint_range(0.0, 1.0) = 0.14;
uniform float caustic_scale : hint_range(0.2, 8.0) = 1.5;

// The only way to know where the water meets the bank: the scene's own depth buffer. The old
// foam was a band around the surface's UV rectangle, so it drew a rectangle along the edge of
// the water mesh instead of a shoreline, which is what read badly at the default camera.
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
// What is behind the surface, sampled with a normal-driven offset so the bank bends under the
// water instead of ending at a clean line. This is a refraction look, not a light simulation.
uniform sampler2D screen_texture : hint_screen_texture, filter_linear;

varying vec3 world_pos;

void vertex() {
	// Gentle wave displacement
	float wave1 = sin(VERTEX.x * 2.5 + TIME * wave_speed) * cos(VERTEX.z * 2.5 + TIME * wave_speed * 0.8);
	float wave2 = sin(VERTEX.x * 4.0 - TIME * wave_speed * 1.2) * 0.5;
	VERTEX.y += (wave1 + wave2) * wave_amplitude;
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

// Two warped sine fields, folded into thin bright filaments: the classic cheap caustic look.
// It scrolls with TIME, so the light moves even when the surface itself is calm.
float caustic_pattern(vec2 p) {
	vec2 q = p + 0.30 * vec2(sin(p.y * 1.3 + TIME * 0.6), cos(p.x * 1.1 - TIME * 0.8));
	float a = sin(q.x * 2.1 + TIME * 0.9) * sin(q.y * 1.7 - TIME * 1.1);
	float b = sin((q.x - q.y) * 1.4 + TIME * 0.7);
	// Fold two waves into thin zero-crossings, then keep only the sharpest ones: a sparse
	// few filaments rather than a net over the whole pool.
	float lines = abs(a * 0.85 + b * 0.45);
	return pow(1.0 - clamp(lines, 0.0, 1.0), 9.0);
}

void fragment() {
	// Animated surface normals for water ripple
	float ripple1 = sin(UV.x * 30.0 + TIME * wave_speed * 2.0) * cos(UV.y * 30.0 + TIME * wave_speed);
	float ripple2 = cos(UV.x * 20.0 - TIME * wave_speed) * sin(UV.y * 25.0 + TIME * wave_speed * 1.5);
	vec3 norm_offset = vec3(ripple1 * 0.08, 1.0, ripple2 * 0.08);
	NORMAL = normalize(NORMAL + norm_offset);

	// Water column between this fragment and whatever is behind it, in metres.
	float raw_depth = texture(depth_texture, SCREEN_UV).r;
	vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw_depth, 1.0);
	view.xyz /= view.w;
	float thickness = max(-view.z + VERTEX.z, 0.0);

	// Thinner water means more of it is broken up against the bank, so the foam is keyed to
	// the column rather than to the mesh edge.
	float foam = 1.0 - smoothstep(0.0, foam_depth, thickness);
	// Churn so the band is a ragged wash rather than a clean gradient.
	float churn = 0.5 + 0.5 * sin(UV.x * 46.0 + TIME * 1.7) * cos(UV.y * 39.0 - TIME * 1.3);
	foam *= mix(0.6, 1.0, churn);

	// Capped: a full switch to the deep colour made a two-metre basin read as a navy hole
	// rather than the bright pool the art direction asks for.
	float depth_mix = smoothstep(0.0, deep_depth, thickness) * 0.7;
	vec3 shallow = mix(water_color.rgb, foam_color.rgb, 0.12);
	vec3 base = mix(shallow, deep_color.rgb, depth_mix);

	// Refraction: bend the opaque scene under the surface by the ripple normal, strongest in
	// the shallow bank where the distortion has something to show. Then a Fresnel sky tint,
	// so the pool brightens towards the horizon instead of staying a flat cyan.
	vec2 refract_uv = SCREEN_UV + NORMAL.xz * refraction_strength * clamp(thickness, 0.0, 0.8);
	vec3 behind = texture(screen_texture, refract_uv).rgb;
	vec3 surface = mix(base, behind, screen_mix);
	float facing = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
	float fresnel = pow(1.0 - facing, 5.0);
	// The reflection camera is a proper (not winding-flipped) camera, so its image is mirrored
	// on x relative to the water fragment; flip the sample back. Sampling at SCREEN_UV lines
	// the mirrored geometry up with the prop standing above it.
	vec2 screen_uv = vec2(1.0 - SCREEN_UV.x, SCREEN_UV.y);
	vec2 cell_uv = screen_uv;
	cell_uv.y += (world_pos.y - reflection_plane_y) * reflection_height_scale;
	vec2 mirror_uv = mix(screen_uv, cell_uv, reflection_projection);
	vec3 mirrored = texture(reflection_texture, mirror_uv).rgb;
	vec3 reflection = mix(sky_color.rgb, mirrored, planar_strength);
	float reflectivity = clamp(0.35 + 0.65 * fresnel, 0.0, 1.0) * reflection_strength;
	surface = mix(surface, reflection, reflectivity);

	// Caustics across the pool, biased towards the shallow bank where the bed shows through
	// and suppressed under foam so the shoreline stays a clean white wash.
	float caustic = caustic_pattern(world_pos.xz * caustic_scale);
	// Broad patches moving slowly across the pool, so the filaments appear in pools of light
	// rather than at even strength everywhere.
	float patches = 0.35 + 0.65 * (0.5 + 0.5 * sin(world_pos.x * 0.6 + TIME * 0.18)
		* cos(world_pos.z * 0.5 - TIME * 0.22));
	float shallow_bias = 0.55 + 0.45 * (1.0 - smoothstep(0.1, 1.2, thickness));
	surface += caustic_color.rgb * caustic * caustic_strength * patches * shallow_bias
		* (1.0 - foam * 0.6);

	ALBEDO = mix(surface, foam_color.rgb, foam * 0.7 * foam_strength);
	ALPHA = max(mix(water_color.a, deep_color.a, depth_mix), foam * 0.75 * foam_strength);
	METALLIC = metallic;
	ROUGHNESS = roughness;
	SPECULAR = 0.6;
}
