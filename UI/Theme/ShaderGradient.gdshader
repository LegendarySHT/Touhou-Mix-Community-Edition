shader_type canvas_item;

// Shader Gradient 实时渐变背景场：按主题色衍生的主色与冷/暖邻近色在暗色/浅色素底上缓慢流动。

uniform vec4 color_bg : source_color = vec4(0.031, 0.035, 0.051, 1.0);
uniform vec4 color_primary : source_color = vec4(0.486, 0.361, 1.0, 1.0);
uniform vec4 color_secondary : source_color = vec4(0.133, 0.827, 0.933, 1.0);
uniform vec4 color_tertiary : source_color = vec4(0.957, 0.447, 0.714, 1.0);
uniform vec2 rect_size = vec2(1920.0, 1080.0);
uniform float flow_time = 0.0;
uniform float use_additive = 1.0;
// 可选暗化/判定闪光合成（默认 alpha 0 不生效；游玩页背景通过它复用同一层，避免额外全屏遮罩）
uniform vec4 dim_color : source_color = vec4(0.0, 0.0, 0.0, 0.0);
uniform vec4 flash_color : source_color = vec4(1.0);
uniform float flash_progress : hint_range(0.0, 1.0) = 0.0;
uniform float flash_radius : hint_range(0.3, 1.5) = 0.85;

varying vec2 v_local;
varying vec4 v_modulate;

void vertex() {
	v_local = VERTEX;
	v_modulate = COLOR;
}

void fragment() {
	vec2 uv = v_local / max(rect_size, vec2(1.0));
	float aspect = rect_size.x / max(rect_size.y, 1.0);
	vec2 p = vec2((uv.x - 0.5) * aspect, uv.y - 0.5);
	float t = flow_time * 0.22;

	// 平滑波纹域扭曲：让光斑边缘缓慢流动、避免噪声晶格折面
	vec2 q = p;
	q += vec2(sin(p.y * 2.4 + t * 0.9), cos(p.x * 2.1 - t * 0.7)) * 0.10;
	q += vec2(sin(p.x * 3.9 - p.y * 1.6 + t * 0.5), cos(p.y * 3.4 + p.x * 1.2 - t * 0.6)) * 0.045;

	// 三个缓慢漂移的光斑（主色 28%/32%、冷邻近色 74%/58%、暖邻近色 58%/80%）
	vec2 c_v = vec2((0.28 - 0.5) * aspect, 0.32 - 0.5) + 0.065 * vec2(sin(t * 0.55), cos(t * 0.48));
	vec2 c_c = vec2((0.74 - 0.5) * aspect, 0.58 - 0.5) + 0.055 * vec2(cos(t * 0.42), sin(t * 0.52));
	vec2 c_p = vec2((0.58 - 0.5) * aspect, 0.80 - 0.5) + 0.055 * vec2(sin(t * 0.38 + 1.0), cos(t * 0.34));

	// 柔和衰减用多项式近似，避免每像素多个 exp
	float dv = clamp(1.0 - dot(q - c_v, q - c_v) * 0.95, 0.0, 1.0);
	float dc = clamp(1.0 - dot(q - c_c, q - c_c) * 1.25, 0.0, 1.0);
	float dp = clamp(1.0 - dot(q - c_p, q - c_p) * 1.35, 0.0, 1.0);
	float g_v = dv * dv * dv * (dv * (dv * 6.0 - 15.0) + 10.0);
	float g_c = dc * dc * dc * (dc * (dc * 6.0 - 15.0) + 10.0);
	float g_p = dp * dp * dp * (dp * (dp * 6.0 - 15.0) + 10.0);

	// 大尺度缓慢起伏
	g_v *= 0.82 + 0.18 * sin(q.x * 2.6 + q.y * 1.8 + t * 0.9);
	g_c *= 0.82 + 0.18 * sin(q.x * 2.2 - q.y * 2.4 - t * 0.7 + 1.6);
	g_p *= 0.82 + 0.18 * sin(q.x * 1.8 + q.y * 2.8 + t * 0.6 + 3.1);

	vec3 col = color_bg.rgb;
	if (use_additive > 0.5) {
		col += color_primary.rgb * g_v * 0.92;
		col += color_secondary.rgb * g_c * 0.52;
		col += color_tertiary.rgb * g_p * 0.55;
	} else {
		col = mix(col, color_primary.rgb, clamp(g_v * 0.42, 0.0, 1.0));
		col = mix(col, color_secondary.rgb, clamp(g_c * 0.32, 0.0, 1.0));
		col = mix(col, color_tertiary.rgb, clamp(g_p * 0.26, 0.0, 1.0));
	}

	// 缓慢呼吸与轻微暗角
	col *= 0.94 + 0.06 * sin(flow_time * 0.26);
	float vig = smoothstep(0.35, 1.15, length(p * vec2(0.75, 1.05)));
	col *= mix(1.0, use_additive > 0.5 ? 0.70 : 0.94, vig);

	// 先收敛到可显示范围，避免叠加光斑超过 1 时暗化被高亮分量抵消
	col = clamp(col, 0.0, 1.0);

	// 暗化 + 判定闪光：只有当配置了暗化或正在闪光时才做合成
	vec4 layer = dim_color;
	if (flash_progress > 0.0) {
		float dist = length(UV - vec2(0.5, 0.5));
		float radial = 1.0 - smoothstep(flash_radius * 0.35, flash_radius, dist);
		layer = mix(dim_color, flash_color, flash_progress * radial);
	}
	if (layer.a > 0.0) {
		col = mix(col, layer.rgb, layer.a);
	}
	COLOR = vec4(col, 1.0) * v_modulate;
}
