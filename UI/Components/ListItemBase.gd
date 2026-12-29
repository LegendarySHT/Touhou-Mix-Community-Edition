## UI列表项的基类
## 所有列表项（专辑、歌曲、MIDI）都应继承此类
extends Control

class_name ListItemBase

## 列表项所代表的数据ID
var item_id: String = ""

## 列表项的索引
var item_index: int = -1

## 列表项类型（"album"、"song"、"midi"等）
var item_type: String = ""

## 列表项的按钮
var button

## 选中动画相关
var _enable_ani: bool = false
var _item_btn: Button
## 列表项动画状态：静止（选中时循环浮动）/ 按压 / 松手回弹
enum AnimState { RESTING, PRESSED, RELEASING }
var _anim_state: AnimState = AnimState.RESTING
var _scale_tween: Tween
var _float_tween: Tween
var _is_selected: bool = false

## 是否被选中（赋值时同步静止态动画）
var is_selected: bool:
	get:
		return _is_selected
	set(value):
		if _is_selected == value:
			return
		_is_selected = value
		if _enable_ani and _anim_state == AnimState.RESTING and is_inside_tree():
			_start_resting_animation()

var _mouse_press: bool = false
var _mouse_press_pos:Vector2 = Vector2.ZERO

var _pass_focus: bool = false

var parent_node: Node = null

signal btn_toggled(toggled_on: bool)
signal btn_confirmed(index: int)

## 初始化函数
func enable_selected_animation(btn: Button, parent) -> void:
	init_btn(btn, parent)
	_enable_ani = true
	offset_transform_enabled = true

func init_btn(btn: Button, parent) -> void:
	if _item_btn:
		return

	_item_btn = btn
	parent_node = parent
	
	# 连接按钮信号
	_item_btn.button_down.connect(_on_button_down)
	_item_btn.button_up.connect(_on_button_up)
	_item_btn.toggled.connect(_on_toggled)

	if parent.has_method("on_item_button_confirmed"):
		btn_confirmed.connect(parent.on_item_button_confirmed)
	if has_method("on_item_button_toggled"):
		btn_toggled.connect(self.on_item_button_toggled)

	# 自动选择聚焦的项
	button.focus_entered.connect(_on_focus_entered)

func _on_focus_entered():
	if _pass_focus:
		_pass_focus = false
		return

	# 焦点落到未选中的项上时把它选中（列表整体由焦点路由接管时走 select，
	# 这里是鼠标点击、以及焦点被引擎自带导航移动时的兜底）。
	var list = parent_node
	var snapped_off_target := false
	if list is BaseScrollList and list.is_snapping() \
			and list.selected_item >= 0 \
			and not list.is_item_visible(list.selected_item):
		snapped_off_target = true

	await get_tree().process_frame
	if not button.button_pressed and _mouse_press_pos == Vector2.ZERO:
		if snapped_off_target:
			return  # 进入焦点时吸附目标未进视口，忽略本次按键选择
		if is_instance_valid(parent_node):
			parent_node.select_item(item_index)

func _kill_tween(tween: Tween) -> void:
	if tween != null and tween.is_valid():
		tween.kill()

func _on_button_down():
	_mouse_press_pos = get_global_mouse_position()
	_mouse_press = true
	if not _enable_ani:
		return
	_kill_tween(_scale_tween)
	_kill_tween(_float_tween)
	_scale_tween = null
	_float_tween = null
	_anim_state = AnimState.PRESSED
	_scale_tween = AniMGR.create_managed_tween(self)
	_scale_tween.tween_property(self, "offset_transform_scale", Vector2(0.96, 0.96), 0.07).set_ease(Tween.EASE_OUT)

func _on_button_up():
	clear_mouse_press_state()
	if not _enable_ani:
		return
	_play_release_animation()

## 松开/取消按压时的回弹动画；结束后选中项恢复循环浮动，未选中项回到常态
func _play_release_animation() -> void:
	_kill_tween(_scale_tween)
	_kill_tween(_float_tween)
	_float_tween = null
	_anim_state = AnimState.RELEASING
	_scale_tween = AniMGR.create_managed_tween(self)
	_scale_tween.tween_property(self, "offset_transform_scale", Vector2(1.03, 1.03), 0.06).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_BOUNCE)
	_scale_tween.tween_property(self, "offset_transform_scale", Vector2(0.98, 0.98), 0.34).set_ease(Tween.EASE_IN_OUT)
	_scale_tween.finished.connect(func () -> void:
		_scale_tween = null
		_anim_state = AnimState.RESTING
		_start_resting_animation()
	)

## 进入静止态：选中项循环浮动，未选中项平稳回到原尺寸
func _start_resting_animation() -> void:
	_kill_tween(_scale_tween)
	_kill_tween(_float_tween)
	_scale_tween = null
	_float_tween = null
	if _is_selected:
		_float_tween = AniMGR.create_managed_tween(self)
		_float_tween.set_loops()
		_float_tween.tween_property(self, "offset_transform_scale", Vector2(1.01, 1.01), 0.8).set_ease(Tween.EASE_IN_OUT)
		_float_tween.tween_property(self, "offset_transform_scale", Vector2(0.99, 0.99), 0.8).set_ease(Tween.EASE_IN_OUT)
	else:
		_scale_tween = AniMGR.create_managed_tween(self)
		_scale_tween.tween_property(self, "offset_transform_scale", Vector2.ONE, 0.2).set_ease(Tween.EASE_IN_OUT)

## 列表滚动或拖拽会清掉按钮内部按压状态但不发 button_up，
## 需要主动结束按压动画，避免列表项停在缩小态
func _notification(what: int) -> void:
	if what == NOTIFICATION_SCROLL_BEGIN or what == NOTIFICATION_DRAG_BEGIN:
		if _mouse_press:
			clear_mouse_press_state()
			_cancel_press_animation()
	elif what == NOTIFICATION_VISIBILITY_CHANGED:
		if not is_visible_in_tree() and _mouse_press:
			clear_mouse_press_state()
			_cancel_press_animation()
	elif what == NOTIFICATION_EXIT_TREE:
		_kill_tween(_scale_tween)
		_kill_tween(_float_tween)
		_scale_tween = null
		_float_tween = null
		_anim_state = AnimState.RESTING
		clear_mouse_press_state()
		offset_transform_scale = Vector2.ONE

func _cancel_press_animation() -> void:
	if _enable_ani:
		_play_release_animation()

## 池化复用时彻底复位按压、回弹、浮动动画与选中态
func reset_animation_state() -> void:
	_kill_tween(_scale_tween)
	_kill_tween(_float_tween)
	_scale_tween = null
	_float_tween = null
	_anim_state = AnimState.RESTING
	_is_selected = false
	_pass_focus = false
	clear_mouse_press_state()
	offset_transform_scale = Vector2.ONE

func _on_toggled(toggled_on: bool):
	# 切换选中状态
	var dis = get_global_mouse_position().distance_to(_mouse_press_pos)
	var final: bool = false
	if dis < 30 or not _mouse_press:
		final = toggled_on

	var temp = is_selected
	is_selected = final
	_pass_focus = final
	# 仅鼠标驱动的选中才抢焦点回选中项：键盘导航时焦点已经在该项上（_on_focus_entered 触发的选中），
	# 抢焦点会把焦点从新聚焦的项拉回选中项，导致按键选择回退/来回跳（吸附动画中尤其明显）
	var was_mouse_press := _mouse_press
	await get_tree().process_frame
	if is_selected and was_mouse_press and self != get_viewport().gui_get_focus_owner():
		button.grab_focus()
	_mouse_press_pos = Vector2.ZERO
	_mouse_press = false

	if final and temp:
		btn_confirmed.emit(item_index)
	else:
		btn_toggled.emit(final)

## 程序化选中前清理残留的鼠标按压标记
func clear_mouse_press_state() -> void:
	_mouse_press = false
	_mouse_press_pos = Vector2.ZERO

## 虚函数：初始化列表项
func initialize(id: String, type: String) -> void:
	item_id = id
	item_type = type
