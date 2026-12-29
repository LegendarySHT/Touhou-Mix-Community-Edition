extends Control

class_name ParticleAdjust

## 判定类型切换时把当前判定类型回传给窗口（标题栏属于窗口，由窗口按模板和当前语言生成）
signal title_changed(judge_type: String)

# ===== 粒子设置页 =====
## 支持的判定类型（与配置键 {j}_spark_* 及 FlowArea spark 判定名一一对应）
const JUDGE_TYPES: Array[String] = ["Perfect", "Great", "Good", "Bad"]
## 粒子 preset 选项（索引 0=None，之后动态从 ParticleMGR 读取粒子包）
## 下拉项即粒子包完整名字（如 "BoxBurst [内置]"）；配置按名字读写而非索引，避免新增包时索引错位
## 每个下拉只列出声明了对应角色精灵图的粒子包：有 [base] 才进基础下拉，有 [emitter] 才进散射下拉
var _base_presets: Array[String] = ["None"]
var _emitter_presets: Array[String] = ["None"]
## 粒子预览场景（精灵图序列帧批绘节点）
var _particle_script: Script = preload("res://UI/Views/PlayView/particle_player.gd")
## 常驻批绘节点（预览粒子全部由单个 Control 统一绘制）
var _particle_drawer: Control = null
## 预览循环定时器
var _particle_preview_timer: Timer = null
## 粒子预览自动播放间隔（秒）
const _PARTICLE_PREVIEW_INTERVAL: float = 1.8
## 数值输入防抖定时器（连续输入时只保存 + 预览一次，避免逐字符写盘/重复实例化）
var _value_debounce_timer: Timer = null
const _VALUE_DEBOUNCE_SEC := 0.4

## 当前正在编辑的判定类型（Perfect / Great / Good / Bad）
## 由 PopupWindow.show_particle_adjust 传入，决定读写哪个 spark 配置字段
var _judge_type: String = "Perfect"

func _ready() -> void:
	# item_confirmed：拖拽滚动时不会误触发（item_selected 在拖拽时仍会发出）
	%BasicParticle.item_confirmed.connect(_on_preset_changed)
	%ParticleEmitter.item_confirmed.connect(_on_preset_changed)
	%TotalScaleEdit.text_changed.connect(_on_value_changed)
	%TotalAlphaEdit.text_changed.connect(_on_value_changed)
	%EmitterScaleEdit.text_changed.connect(_on_value_changed)
	# 判定类型切换按钮（同一 ButtonGroup，点击后切到对应判定类型）
	var judge_btns := [%Perfect, %Great, %Good, %Bad]
	for i in JUDGE_TYPES.size():
		judge_btns[i].pressed.connect(_on_judge_pressed.bind(JUDGE_TYPES[i]))
	# 常驻单个批绘节点，预览粒子由它统一绘制
	_particle_drawer = Control.new()
	_particle_drawer.set_script(_particle_script)
	%ParticlePreview.add_child(_particle_drawer)
	_init_particle_preview()
	_init_value_debounce()
	if I18n and not I18n.language_changed.is_connected(_on_language_changed):
		I18n.language_changed.connect(_on_language_changed)


## 语言切换后刷新判定类型切换状态与窗口标题
func _on_language_changed(_language_index: int) -> void:
	if is_inside_tree():
		_update_switch_buttons()


## 初始化数值防抖定时器（one-shot，连续输入只触发一次保存 + 预览）
func _init_value_debounce() -> void:
	_value_debounce_timer = Timer.new()
	_value_debounce_timer.one_shot = true
	_value_debounce_timer.wait_time = _VALUE_DEBOUNCE_SEC
	_value_debounce_timer.timeout.connect(_apply_values_debounced)
	add_child(_value_debounce_timer)

## 初始化粒子预览循环定时器（粒子由常驻批绘节点统一绘制，定时触发 spawn）
func _init_particle_preview() -> void:
	_particle_preview_timer = Timer.new()
	_particle_preview_timer.wait_time = _PARTICLE_PREVIEW_INTERVAL
	_particle_preview_timer.timeout.connect(_play_preview_particle)
	add_child(_particle_preview_timer)

## 由 PopupWindow.show_particle_adjust 调用：填充选项 + 选中当前配置值
## judge_type: 初始选中的判定类型（Perfect / Great / Good / Bad），弹窗内可随时切换
func init_adjust(judge_type: String = "Perfect") -> void:
	_judge_type = judge_type
	title_changed.emit(judge_type)
	# 刷新粒子样式选项（动态从 ParticleMGR 读取，支持外部导入的粒子包）
	_refresh_presets()
	_update_switch_buttons()
	_load_current_values()

## 切换判定类型：先保存当前判定类型的设置，再载入目标判定类型并预览一次
func _on_judge_pressed(judge_type: String) -> void:
	if _judge_type == judge_type:
		return
	_save_current()
	_judge_type = judge_type
	_update_switch_buttons()
	_load_current_values()
	_play_preview_particle()

## 更新切换按钮的选中态与窗口标题（与 _judge_type 一致）
func _update_switch_buttons() -> void:
	var judge_btns := [%Perfect, %Great, %Good, %Bad]
	for i in JUDGE_TYPES.size():
		judge_btns[i].button_pressed = (JUDGE_TYPES[i] == _judge_type)
	title_changed.emit(_judge_type)

## 从配置读取当前判定类型的数值填充到控件（临时断开信号避免回环）
func _load_current_values() -> void:
	var jl := _judge_type.to_lower()
	# 基础粒子 preset（配置存粒子包名字，找不到回退 None=索引0）
	var preset_name: String = ServiceHub.config.get_string(jl + "_spark_preset", "")
	%BasicParticle.selected = _preset_index_of(preset_name, _base_presets)
	# 散射粒子 preset
	var emitter_name: String = ServiceHub.config.get_string(jl + "_spark_emitter", "")
	%ParticleEmitter.selected = _preset_index_of(emitter_name, _emitter_presets)
	# 三个数值（临时断开信号避免回环）
	%TotalScaleEdit.text_changed.disconnect(_on_value_changed)
	%TotalScaleEdit.text = str(ServiceHub.config.get_int(jl + "_spark_scaling", 100))
	%TotalScaleEdit.text_changed.connect(_on_value_changed)
	%TotalAlphaEdit.text_changed.disconnect(_on_value_changed)
	%TotalAlphaEdit.text = str(ServiceHub.config.get_int(jl + "_spark_alpha", 100))
	%TotalAlphaEdit.text_changed.connect(_on_value_changed)
	%EmitterScaleEdit.text_changed.disconnect(_on_value_changed)
	%EmitterScaleEdit.text = str(ServiceHub.config.get_int(jl + "_spark_emitter_scaling", 150))
	%EmitterScaleEdit.text_changed.connect(_on_value_changed)

## 刷新粒子包选项列表（索引 0=None，1 起按 ParticleMGR 扫描顺序）
## 基础下拉只列声明了 [base] 的包，散射下拉只列声明了 [emitter] 的包；
## 两种角色都声明的包（复合包）会同时出现在两个下拉
func _refresh_presets() -> void:
	_base_presets = ["None"]
	_emitter_presets = ["None"]
	for pack_key in ServiceHub.particle.get_particle_list_for_role(ServiceHub.particle.ROLE_BASE):
		_base_presets.append(pack_key)
	for pack_key in ServiceHub.particle.get_particle_list_for_role(ServiceHub.particle.ROLE_EMITTER):
		_emitter_presets.append(pack_key)
	_fill_btn(%BasicParticle, _base_presets)
	_fill_btn(%ParticleEmitter, _emitter_presets)

## 用指定选项列表填充一个 OptionButton
func _fill_btn(btn: OptionButton, list: Array) -> void:
	btn.clear()
	var idx := 0
	for pack_name in list:
		btn.add_item(I18n.resource_display_name(str(pack_name)))
		# 粒子包名为数据，不参与自动翻译（内置后缀已按当前语言拼好）
		btn.set_item_auto_translate_mode(idx, Control.AUTO_TRANSLATE_MODE_DISABLED)
		idx += 1

## 读取百分比数值输入（非法回退默认值）
func _read_pct(edit: LineEdit, default: int) -> int:
	var text := edit.text
	return int(text) if text.is_valid_int() else default

## 配置中存的是粒子包名字（如 "Diamond-Rainbow [内置]"），转成对应角色下拉的索引；找不到 → 0(None)
func _preset_index_of(preset_name: String, list: Array) -> int:
	if preset_name.is_empty():
		return 0
	var idx := list.find(preset_name)
	return idx if idx >= 0 else 0

## 播放一次预览粒子（在 ParticlePreview 中心，使用当前选中的预设与数值）
## 由常驻批绘节点直接 spawn，粒子内部 _process/_draw 统一推进绘制
func _play_preview_particle() -> void:
	if not is_visible_in_tree():
		return
	# base 与 emitter 都为 None 时不播放
	var base_idx: int = %BasicParticle.selected
	var emitter_idx: int = %ParticleEmitter.selected
	if base_idx == 0 and emitter_idx == 0:
		return
	var base_key: String = _base_presets[base_idx] if base_idx > 0 else ""
	var emitter_key: String = _emitter_presets[emitter_idx] if emitter_idx > 0 else ""
	# 数值预换算为倍率/不透明度再传 spawn（spawn 内部不再除 100）
	var scale_mult := float(_read_pct(%TotalScaleEdit, 100)) / 100.0
	var alpha := clampf(float(_read_pct(%TotalAlphaEdit, 100)) / 100.0, 0.0, 1.0)
	var emitter_scale_mult := float(_read_pct(%EmitterScaleEdit, 150)) / 100.0
	# 单节点批绘：直接 spawn，粒子由内部 _process/_draw 统一推进绘制
	# Node2D 在 Control 下的 position 以左上角为原点，Panel size=500x500 → 中心 250,250
	_particle_drawer.spawn(base_key, emitter_key, %ParticlePreview.size / 2.0,
		scale_mult, alpha, emitter_scale_mult)

## 启动粒子预览循环
func start_preview() -> void:
	if _particle_preview_timer:
		_particle_preview_timer.start()
	# 立即播放一次
	_play_preview_particle()

## 停止粒子预览循环
## 同时清空残留粒子：弹窗关闭后无需继续推进/绘制预览粒子，避免空跑 _process 直到自然衰减
func stop_preview() -> void:
	if _particle_preview_timer and not _particle_preview_timer.is_stopped():
		_particle_preview_timer.stop()
	if _particle_drawer:
		_particle_drawer.clear()

## 将当前所有控件值写入对应判定类型的配置字段（set_value_and_notify 即时应用 + 热更新）
func _save_current() -> void:
	var jl := _judge_type.to_lower()
	ServiceHub.config.set_value_and_notify(jl + "_spark_preset", _base_presets[%BasicParticle.selected])
	ServiceHub.config.set_value_and_notify(jl + "_spark_emitter", _emitter_presets[%ParticleEmitter.selected])
	ServiceHub.config.set_value_and_notify(jl + "_spark_scaling", _read_pct(%TotalScaleEdit, 100))
	ServiceHub.config.set_value_and_notify(jl + "_spark_alpha", _read_pct(%TotalAlphaEdit, 100))
	ServiceHub.config.set_value_and_notify(jl + "_spark_emitter_scaling", _read_pct(%EmitterScaleEdit, 150))

## 切换基础/散射粒子下拉：即时保存到对应判定类型的配置字段并播放一次预览
func _on_preset_changed(_index: int) -> void:
	_save_current()
	_play_preview_particle()

## 数值输入修改：重启防抖定时器，停顿后统一保存 + 播放预览
func _on_value_changed(_new_text: String) -> void:
	_value_debounce_timer.start()

## 防抖触发：将当前数值保存到对应判定类型的配置字段并播放一次预览
func _apply_values_debounced() -> void:
	_save_current()
	# 弹窗已关闭时不再重复播放预览（配置保存本身无副作用）
	if is_visible_in_tree():
		_play_preview_particle()

## 返回当前全部四种判定类型的粒子设置（供 PopupWindow.show_particle_adjust 返回）
## 结构：{"by_judge": {"Perfect": {...}, "Great": {...}, ...}}
## 读取前先强制保存当前判定类型（其控件值可能仍处于防抖计时中未落库）；
## 其它判定类型在切换离开时已通过 _on_judge_pressed → _save_current 落库
func get_result() -> Dictionary:
	_save_current()
	var by_judge: Dictionary = {}
	for judge in JUDGE_TYPES:
		var jl := judge.to_lower()
		by_judge[judge] = {
			"preset": ServiceHub.config.get_string(jl + "_spark_preset", ""),
			"emitter": ServiceHub.config.get_string(jl + "_spark_emitter", ""),
			"scaling": ServiceHub.config.get_int(jl + "_spark_scaling", 100),
			"alpha": ServiceHub.config.get_int(jl + "_spark_alpha", 100),
			"emitter_scaling": ServiceHub.config.get_int(jl + "_spark_emitter_scaling", 150),
		}
	return {"by_judge": by_judge}
