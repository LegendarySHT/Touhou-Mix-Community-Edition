shader_type canvas_item;

// 毛玻璃面板填充：模糊并染色屏幕下方内容，叠加细描边、顶部高光、底部强调线和柔和阴影。

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform vec4 tint : source_color = vec4(0.031, 0.035, 0.051, 0.55);
uniform vec4 fill : source_color = vec4(1.0, 1.0, 1.0, 0.05);
uniform vec4 border_color : source_color = vec4(1.0, 1.0, 1.0, 0.12);
uniform vec4 accent_color : source_color = vec4(0.0, 0.0, 0.0, 0.0);
uniform vec4 shadow_color : source_color = vec4(0.0, 0.0, 0.0, 0.45);
uniform vec2 rect_size = vec2(100.0, 100.0);
uniform float radius = 4.0;
uniform float border_width = 1.0;
uniform float blur_lod = 2.5;
uniform float accent_bottom = 0.0;
uniform float shadow_size = 0.0;

varying vec2 v_local;
varying vec4 v_color;

void vertex() {
	v_local = VERTEX;
	v_color = COLOR;
}

float sd_round_rect(vec2 p, vec2 b, float r) {
	vec2 q = abs(p) - (b - vec2(r));
	return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

void fragment() {
	vec2 half_size = rect_size * 0.5;
	float r = min(radius, min(half_size.x, half_size.y));
	float dist = sd_round_rect(v_local - half_size, half_size, r);
	if (dist > 0.0) {
		float shadow_alpha = 0.0;
		if (shadow_size > 0.0) {
			shadow_alpha = pow(clamp(1.0 - dist / shadow_size, 0.0, 1.0), 2.0) * shadow_color.a;
		}
		COLOR = vec4(shadow_color.rgb, shadow_alpha * v_color.a);
	} else {
		vec3 blurred = textureLod(screen_texture, SCREEN_UV, blur_lod).rgb;
		vec3 col = blurred * (1.0 - tint.a) + tint.rgb * tint.a;
		col = mix(col, fill.rgb, fill.a);
		// 顶部微高光
		float ny = v_local.y / max(rect_size.y, 1.0);
		col += vec3(1.0) * 0.028 * (1.0 - smoothstep(0.0, 0.45, ny));
		// 底部强调细线
		if (accent_bottom > 0.0 && v_local.y > rect_size.y - accent_bottom) {
			col = mix(col, accent_color.rgb, accent_color.a);
		}
		// 内缘 1px 描边
		float edge = step(-border_width, dist);
		col = mix(col, border_color.rgb, edge * border_color.a);
		float alpha = 1.0 - smoothstep(-0.75, 0.25, dist);
		COLOR = vec4(col, alpha * v_color.a);
	}
}
