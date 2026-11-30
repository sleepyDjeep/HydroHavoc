shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_back, diffuse_burley, specular_schlick_ggx;

uniform vec4 water_color : source_color = vec4(0.10, 0.62, 0.86, 0.82);
uniform vec4 foam_color : source_color = vec4(0.88, 0.98, 1.0, 0.95);
uniform vec4 deep_color : source_color = vec4(0.05, 0.34, 0.62, 0.9);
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

// The only way to know where the water meets the bank: the scene's own depth buffer. The old
// foam was a band around the surface's UV rectangle, so it drew a rectangle along the edge of
// the water mesh instead of a shoreline, which is what read badly at the default camera.
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;

void vertex() {
	// Gentle wave displacement
	float wave1 = sin(VERTEX.x * 2.5 + TIME * wave_speed) * cos(VERTEX.z * 2.5 + TIME * wave_speed * 0.8);
	float wave2 = sin(VERTEX.x * 4.0 - TIME * wave_speed * 1.2) * 0.5;
	VERTEX.y += (wave1 + wave2) * wave_amplitude;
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

	ALBEDO = mix(base, foam_color.rgb, foam * 0.85);
	ALPHA = max(mix(water_color.a, deep_color.a, depth_mix), foam * 0.75);
	METALLIC = metallic;
	ROUGHNESS = roughness;
	SPECULAR = 0.6;
}
