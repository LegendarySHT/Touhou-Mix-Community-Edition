shader_type canvas_item;

// Shader Gradient 实时渐变背景场：暗色/浅色素底上缓慢流动、呼吸的紫/青/粉网状光斑。

uniform vec4 color_bg : source_color = vec4(0.031, 0.035, 0.051, 1.0);
uniform vec4 color_violet : source_color = vec4(0.486, 0.361, 1.0, 1.0);
uniform vec4 color_cyan : source_color = vec4(0.133, 0.827, 0.933, 1.0);
uniform vec4 color_pink : source_color = vec4(0.957, 0.447, 0.714, 1.0);
uniform vec2 rect_size = vec2(1920.0, 1080.0);
uniform float flow_time = 0.0;
uniform float use_additive = 1.0;

varying vec2 v_local;

void vertex() {
	v_local = VERTEX;
}

void fragment() {
	vec2 uv = v_local / max(rect_size, vec2(1.0));
	float aspect = rect_size.x / max(rect_size.y, 1.0);
	vec2 p = vec2((uv.x - 0.5) * aspect, uv.y - 0.5);
	float t = flow_time * 0.22;

	// 平滑波纹域扭曲：让光斑边缘缓慢流动、避免噪声晶格折面
	vec2 q = p;
	q += vec2(sin(p.y * 2.4 + t * 0.9), cos(p.x * 2.1 - t * 0.7)) * 0.085;
	q += vec2(sin(p.x * 3.9 - p.y * 1.6 + t * 0.5), cos(p.y * 3.4 + p.x * 1.2 - t * 0.6)) * 0.04;

	// 三个缓慢漂移的光斑（参考布局：紫 28%/32%、青 74%/58%、粉 58%/80%）
	vec2 c_v = vec2((0.28 - 0.5) * aspect, 0.32 - 0.5) + 0.065 * vec2(sin(t * 0.55), cos(t * 0.48));
	vec2 c_c = vec2((0.74 - 0.5) * aspect, 0.58 - 0.5) + 0.055 * vec2(cos(t * 0.42), sin(t * 0.52));
	vec2 c_p = vec2((0.58 - 0.5) * aspect, 0.80 - 0.5) + 0.055 * vec2(sin(t * 0.38 + 1.0), cos(t * 0.34));

	float g_v = exp(-dot(q - c_v, q - c_v) * 2.6);
	float g_c = exp(-dot(q - c_c, q - c_c) * 3.4);
	float g_p = exp(-dot(q - c_p, q - c_p) * 3.6);

	// 大尺度缓慢起伏
	g_v *= 0.80 + 0.20 * sin(q.x * 2.6 + q.y * 1.8 + t * 0.9);
	g_c *= 0.80 + 0.20 * sin(q.x * 2.2 - q.y * 2.4 - t * 0.7 + 1.6);
	g_p *= 0.80 + 0.20 * sin(q.x * 1.8 + q.y * 2.8 + t * 0.6 + 3.1);

	vec3 col = color_bg.rgb;
	if (use_additive > 0.5) {
		col += color_violet.rgb * g_v * 0.92;
		col += color_cyan.rgb * g_c * 0.52;
		col += color_pink.rgb * g_p * 0.55;
	} else {
		col = mix(col, color_violet.rgb, clamp(g_v * 0.42, 0.0, 1.0));
		col = mix(col, color_cyan.rgb, clamp(g_c * 0.32, 0.0, 1.0));
		col = mix(col, color_pink.rgb, clamp(g_p * 0.26, 0.0, 1.0));
	}

	// 缓慢呼吸与轻微暗角
	col *= 0.94 + 0.06 * sin(flow_time * 0.26);
	float vig = smoothstep(0.35, 1.15, length(p * vec2(0.75, 1.05)));
	col *= mix(1.0, use_additive > 0.5 ? 0.70 : 0.94, vig);

	COLOR = vec4(col, 1.0);
}
