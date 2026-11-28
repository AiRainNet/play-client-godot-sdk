extends CanvasLayer

## OY-Play SDK 自带登录面板（协议「3.1」）：模态显示配对码与「打开浏览器并授权」按钮，
## 等待玩家在浏览器完成授权。由 OYPlay.login_interactive() 创建并在结束后释放；
## 整个面板用代码构建，不需要场景文件，样式跟随项目主题。
##
## 游戏想用自己的界面时不需要本面板：用 OYPlay.login_begin_browser() / login_wait() / login_cancel()。

## 玩家在「重试 / 取消」之间做了选择。
signal choice_made

const OVERLAY_COLOR := Color(0.08, 0.09, 0.12, 0.55)
const PANEL_SIZE := Vector2(560, 356)

var _sdk: Node
var _hint: Label
var _code_label: Label
var _code: Label
var _status: Label
var _manual: Label
var _primary: Button
# 进行中的浏览器授权提示（login_begin_browser() 返回的 data）；_prompt_active 为 true 时主按钮用于打开浏览器。
var _prompt := {}
var _prompt_active := false
var _choice := false


func _init(sdk: Node) -> void:
	_sdk = sdk
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS  # 暂停中也能登录
	visible = false
	_build()


## 运行完整的交互式登录：申请配对 → 展示配对码 → 等待授权；失败时可重试，直到成功或玩家取消。
## 返回值同 OYPlay.login_restore()。
func run() -> Dictionary:
	visible = true
	while true:
		_show_progress()
		var begun: Dictionary = await _sdk.login_begin_browser()
		if not begun["ok"]:
			# 平台不可达或响应不完整：让玩家重试
			var message := _text("login.startFailed").replace("{message}", str(begun["message"]))
			if not await _ask(message):
				return _finish(_sdk.login_failure("network_error", str(begun["message"])))
			continue
		var prompt: Dictionary = begun["data"]
		_show_prompt(prompt)
		var result: Dictionary = await _sdk.login_wait(prompt)
		if result["ok"] or result["data"]["cancelled"]:
			return _finish(result)
		var failure := _text("login.failed").replace("{message}", str(result["message"]))
		if not await _ask(failure):
			return _finish(result)
	# 循环只经 return 退出，不会执行到这里
	return _finish(_sdk.login_failure("cancelled"))


func _process(_delta: float) -> void:
	if not visible or not _prompt_active or _prompt.is_empty():
		return
	var remaining := maxi(0, int(_prompt.get("expires_at", 0)) - int(Time.get_unix_time_from_system()))
	_status.text = "%s (%02d:%02d)" % [_text("login.waiting"), int(remaining / 60.0), remaining % 60]


func _on_primary_pressed() -> void:
	if _prompt_active:
		_sdk.login_open_browser(_prompt)
		return
	_resolve(true)


func _on_cancel_pressed() -> void:
	if _prompt_active:
		_sdk.login_cancel(_prompt)
		return
	_resolve(false)


## 把面板切换为「一条消息 + 重试/取消」；返回 true 表示玩家选择重试。
func _ask(message: String) -> bool:
	_show_message(message)
	_choice = false
	await choice_made
	return _choice


func _resolve(retry: bool) -> void:
	_choice = retry
	choice_made.emit()


func _finish(result: Dictionary) -> Dictionary:
	visible = false
	return result


func _text(key: String) -> String:
	return _sdk.login_text(key)


# ── 界面状态 ──────────────────────────────────────────────────────────

func _show_progress() -> void:
	_prompt_active = false
	_prompt = {}
	_hint.text = _text("login.hint")
	_code_label.visible = false
	_code.visible = false
	_manual.visible = false
	_status.visible = true
	_status.text = "…"
	_set_primary(_text("login.openBrowser"), false)


func _show_prompt(prompt: Dictionary) -> void:
	_prompt = prompt
	_prompt_active = true
	_hint.text = _text("login.hint")
	_code_label.visible = true
	_code.visible = true
	_code.text = str(prompt.get("user_code", ""))
	_manual.visible = true
	_manual.text = _text("login.manualHint").replace("{site}", str(prompt.get("manual_url", "")))
	_status.visible = true
	_set_primary(_text("login.openBrowser"), true)


func _show_message(message: String) -> void:
	_prompt_active = false
	_prompt = {}
	_hint.text = message
	_code_label.visible = false
	_code.visible = false
	_manual.visible = false
	_status.visible = false
	_set_primary(_text("login.retry"), true)


func _set_primary(label: String, enabled: bool) -> void:
	_primary.text = label
	_primary.disabled = not enabled


# ── 界面构建（纯代码，全部使用容器布局）────────────────────────────────

func _build() -> void:
	var overlay := ColorRect.new()
	overlay.name = "Overlay"
	overlay.color = OVERLAY_COLOR
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 拦截对游戏界面的点击
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)

	var center := CenterContainer.new()
	center.name = "Center"
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(center)

	# 固定面板高度：各状态切换控件显隐时面板不跳动
	var panel := PanelContainer.new()
	panel.custom_minimum_size = PANEL_SIZE
	center.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 32)
	margin.add_theme_constant_override("margin_top", 26)
	margin.add_theme_constant_override("margin_right", 32)
	margin.add_theme_constant_override("margin_bottom", 26)
	panel.add_child(margin)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	margin.add_child(column)

	var title := _label(column, "login.title", 22, HORIZONTAL_ALIGNMENT_LEFT, false)
	title.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_hint = _label(column, "login.hint", 14, HORIZONTAL_ALIGNMENT_LEFT, true)
	_hint.custom_minimum_size = Vector2(0, 44)
	_code_label = _label(column, "login.codeLabel", 12, HORIZONTAL_ALIGNMENT_CENTER, false)
	_code = _label(column, "", 40, HORIZONTAL_ALIGNMENT_CENTER, false)
	_status = _label(column, "login.waiting", 13, HORIZONTAL_ALIGNMENT_CENTER, false)
	_manual = _label(column, "login.manualHint", 12, HORIZONTAL_ALIGNMENT_CENTER, true)
	_manual.custom_minimum_size = Vector2(0, 44)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	row.size_flags_vertical = Control.SIZE_SHRINK_END
	column.add_child(row)

	var cancel := Button.new()
	cancel.name = "CancelButton"
	cancel.text = _text("login.cancel")
	cancel.custom_minimum_size = Vector2(176, 40)
	cancel.add_theme_font_size_override("font_size", 15)
	cancel.pressed.connect(_on_cancel_pressed)
	row.add_child(cancel)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)

	_primary = Button.new()
	_primary.name = "PrimaryButton"
	_primary.custom_minimum_size = Vector2(320, 40)
	_primary.add_theme_font_size_override("font_size", 15)
	_primary.pressed.connect(_on_primary_pressed)
	row.add_child(_primary)


func _label(parent: Node, key: String, font_size: int, alignment: HorizontalAlignment, wrap: bool) -> Label:
	var label := Label.new()
	label.text = _text(key)
	label.horizontal_alignment = alignment
	label.add_theme_font_size_override("font_size", font_size)
	if wrap:
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(label)
	return label
