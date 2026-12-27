shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

uniform sampler2D road_trimsheet : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D detail_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D detail_normal_rough : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;

uniform vec4 asphalt_tint : source_color = vec4(0.86, 0.87, 0.89, 1.0);
uniform float detail_uv_scale = 0.22;
uniform float grain_strength : hint_range(0.0, 0.5) = 0.16;
uniform float normal_strength : hint_range(0.0, 1.5) = 0.42;
uniform float base_roughness : hint_range(0.5, 1.0) = 0.84;
uniform float roughness_variation : hint_range(0.0, 0.35) = 0.14;
uniform float specular_level : hint_range(0.0, 0.6) = 0.24;

varying vec2 v_world_xz;

void vertex() {
	vec4 wp = MODEL_MATRIX * vec4(VERTEX, 1.0);
	v_world_xz = wp.xz;
}

void fragment() {
	vec4 trim = texture(road_trimsheet, UV);
	vec2 w_uv = v_world_xz * detail_uv_scale;
	vec3 det_alb = texture(detail_albedo, w_uv).rgb;
	vec4 det_nrm_rgh = texture(detail_normal_rough, w_uv);

	// Detect painted lane markings / shoulders vs dark asphalt by luminance
	float lum = dot(trim.rgb, vec3(0.299, 0.587, 0.114));
	float marking_mask = smoothstep(0.30, 0.55, lum);

	// Subtle world-space aggregate grain on asphalt without stretching on curves
	float grain = (dot(det_alb, vec3(0.333)) - 0.5) * 2.0;
	vec3 asphalt_col = trim.rgb * asphalt_tint.rgb * (1.0 + grain * grain_strength);

	// Subtle tire-wear / edge darkening across lane UVs
	float wear = 1.0 - 0.05 * sin(v_world_xz.x * 0.17 + v_world_xz.y * 0.13);
	asphalt_col *= wear;

	ALBEDO = mix(asphalt_col, trim.rgb, marking_mask);
	NORMAL_MAP = det_nrm_rgh.rgb;
	NORMAL_MAP_DEPTH = normal_strength * (1.0 - marking_mask * 0.55);

	float rgh_detail = mix(base_roughness - 0.08, base_roughness + 0.08, det_nrm_rgh.a);
	ROUGHNESS = clamp(mix(base_roughness, rgh_detail, roughness_variation), 0.72, 0.94);
	SPECULAR = specular_level;
	METALLIC = 0.0;
}
