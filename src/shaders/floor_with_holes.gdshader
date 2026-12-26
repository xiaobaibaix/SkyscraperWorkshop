shader_type spatial;
render_mode cull_back;

// 楼板带洞口材质：与 RoomUnit 深色地板同色，但会丢弃 world XZ 落在任意洞口矩形内的片元，
// 让楼层俯视时能透过楼梯间开口真正看到下一层的楼梯/地面（而不是用黑色方块盖住）。
uniform vec4 base_color : source_color = vec4(0.18, 0.2, 0.26, 1.0);
uniform float roughness : hint_range(0.0, 1.0) = 0.82;
uniform int hole_count = 0;
uniform vec4 holes[16];

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	for (int i = 0; i < 16; i++) {
		if (i >= hole_count) {
			break;
		}
		vec4 h = holes[i];
		if (world_pos.x >= h.x && world_pos.x <= h.z && world_pos.z >= h.y && world_pos.z <= h.w) {
			discard;
		}
	}
	ALBEDO = base_color.rgb;
	ROUGHNESS = roughness;
	METALLIC = 0.0;
}
