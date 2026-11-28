extends Node

## OY-Play 游戏平台 SDK（Godot 4 自动加载单例，由 addons/oyplay/plugin.gd 注册为 OYPlay）。
## 实现 SDK/PROTOCOL.md「三、启动上下文」「3.1 SDK 登录」与「四、游戏运行时接口」。
##
## 用法：
##   func _ready() -> void:
##       OYPlay.initialize(42)  # 游戏内置的游戏 ID（与开发者中心一致）
##       if OYPlay.status != OYPlay.Status.READY:
##           # 未由客户端启动：先用缓存静默恢复，没恢复再弹出 SDK 自带登录界面
##           var restored := await OYPlay.login_restore()
##           if not restored.ok:
##               await OYPlay.login_interactive()
##       if OYPlay.status == OYPlay.Status.READY:
##           var session := await OYPlay.get_session()
##
## 所有异步方法返回字典 {ok: bool, status: int, message: String, data: Variant}，
## ok 为 true 时 data 为信封中的 data 字段（登录方法的返回见各自注释）。
## 会话 token 只保存在内存中：不写文件、不输出日志。SDK 登录缓存的是限定于本游戏的
## 「游戏登录凭证」——不是会话 token，也不是玩家的平台登录凭证（后者永远不会交给游戏）。

## SDK 状态，与 Unity SDK 同一套语义（协议「三」的判定伪代码）。
enum Status {
	NOT_LAUNCHED_BY_CLIENT, ## 未由 OY-Play 客户端启动（缺少 OY_LAUNCH_CONTEXT_VERSION）；只有这个状态下才能 SDK 登录
	UNSUPPORTED, ## 启动上下文版本不受本 SDK 支持，需更新 SDK
	UNAUTHENTICATED, ## 客户端未登录，提示玩家登录后重新启动游戏
	UNAVAILABLE, ## 平台功能暂不可用（会话换发失败、上下文不匹配、运行中 401/403 降级）
	READY, ## 就绪，可调用运行时接口
}

const STATUS_NAMES := {
	Status.NOT_LAUNCHED_BY_CLIENT: "NotLaunchedByClient",
	Status.UNSUPPORTED: "Unsupported",
	Status.UNAUTHENTICATED: "Unauthenticated",
	Status.UNAVAILABLE: "Unavailable",
	Status.READY: "Ready",
}

## 本 SDK 支持的启动上下文版本（协议「三」：仅语义不兼容时升版本）。
const SUPPORTED_CONTEXT_VERSIONS := ["1"]
## token 剩余有效期不足该秒数（含已过期）时自动续期（协议「4.1」建议 1 小时）。
const REFRESH_THRESHOLD_SECONDS := 3600.0
## 云存档合法模式（协议「4.2」）。
const CLOUD_MODES := ["auto", "disable"]
const REQUEST_TIMEOUT_SECONDS := 15.0

## 平台标识与端点（集中定义，平台改名或迁移时只改这里）。由 OY-Play 客户端启动时启动上下文的
## OY_API_BASE 始终优先；下面的默认值只用于未由客户端启动时的 SDK 登录，可用 initialize() 的 options 覆盖。
const PLATFORM_NAME := "OY-Play"
const DEFAULT_API_BASE := "https://play.airain.net/api/v1"
const DEFAULT_SITE_BASE := "https://play.airain.net"
const LOGIN_PATH := "/sdk-login"
## 本 SDK 的版本号，独立于协议版本；上报平台时写作 godot-<版本号>。
const SDK_VERSION := "0.2.0"
## SDK 登录缓存：每游戏一个文件，只存「游戏登录凭证」。
const LOGIN_CACHE_DIR := "user://oyplay/"
const LOGIN_CACHE_VERSION := 1

## SDK 自带文案（登录界面与错误提示共用），键为协议「3.1」的错误码或 login.* 界面文案键。
const LOGIN_TEXT_ZH := {
	"login_unavailable": "当前无法使用 OY-Play 登录",
	"login_in_progress": "已有一个登录流程正在进行",
	"cancelled": "已取消登录",
	"no_cached_login": "还没有登录 OY-Play",
	"expired": "配对码已过期，请重新发起登录",
	"denied": "你已在授权页拒绝了本次登录",
	"network_error": "网络连接失败，请检查网络后重试",
	"unexpected_response": "平台返回了无法识别的响应，请稍后重试",
	"login_invalid": "登录状态已失效，请重新登录",
	"game_not_in_library": "请先将本游戏加入 OY-Play 游戏库",
	"cdkey_required": "本游戏需要先在 OY-Play 兑换 CDKey 加入游戏库",
	"user_banned": "你的 OY-Play 账号已被封禁",
	"game_unavailable": "游戏当前不可用",
	"game_not_found": "游戏不存在或已下架",
	"rate_limited": "操作过于频繁，请稍后再试",
	"http_error": "请求失败（HTTP {status}），请稍后重试",
	"login.title": "登录 OY-Play",
	"login.hint": "在浏览器中确认授权，即可使用云存档等平台功能",
	"login.codeLabel": "配对码",
	"login.openBrowser": "打开浏览器并授权",
	"login.waiting": "等待你在浏览器中确认…",
	"login.manualHint": "浏览器没有打开？访问 {site} 并输入上面的配对码",
	"login.cancel": "取消",
	"login.retry": "重试",
	"login.startFailed": "无法发起登录：{message}",
	"login.failed": "登录失败：{message}",
}

const LOGIN_TEXT_EN := {
	"login_unavailable": "OY-Play sign-in is not available right now",
	"login_in_progress": "Another sign-in is already in progress",
	"cancelled": "Sign-in cancelled",
	"no_cached_login": "Not signed in to OY-Play yet",
	"expired": "The pairing code expired. Please start again.",
	"denied": "You declined this sign-in on the authorization page",
	"network_error": "Network error. Check your connection and try again.",
	"unexpected_response": "The platform returned an unexpected response. Please try again later.",
	"login_invalid": "Your sign-in is no longer valid. Please sign in again.",
	"game_not_in_library": "Add this game to your OY-Play library first",
	"cdkey_required": "This game must be redeemed with a CDKey on OY-Play before signing in",
	"user_banned": "Your OY-Play account has been banned",
	"game_unavailable": "This game is currently unavailable",
	"game_not_found": "Game not found or taken down",
	"rate_limited": "Too many requests. Please try again later.",
	"http_error": "Request failed (HTTP {status}). Please try again later.",
	"login.title": "Sign in to OY-Play",
	"login.hint": "Approve in your browser to enable cloud saves and other platform features",
	"login.codeLabel": "Pairing code",
	"login.openBrowser": "Open browser and approve",
	"login.waiting": "Waiting for approval in your browser…",
	"login.manualHint": "Browser didn't open? Visit {site} and enter the pairing code above",
	"login.cancel": "Cancel",
	"login.retry": "Retry",
	"login.startFailed": "Couldn't start sign-in: {message}",
	"login.failed": "Sign-in failed: {message}",
}

## SDK 自带登录面板（相对路径预载载入，插件装在任何目录下都能找到）。
const LOGIN_PANEL := preload("oyplay_login_panel.gd")

## 一次浏览器授权结束（成功、拒绝、过期、失败或取消）时发出；游戏自绘界面时配合 login_wait() 使用。
signal login_finished(prompt_id: int, result: Dictionary)

## SDK 当前状态（Status 枚举）；initialize 之前为 NOT_LAUNCHED_BY_CLIENT。
var status: int = Status.NOT_LAUNCHED_BY_CLIENT
## 玩家在平台选择的语言（如 zh-CN）；未提供时为空字符串（SDK 登录时按系统语言回落）。
var locale: String = ""

var _game_id := 0
var _api_base := ""
var _session_token := ""  # 仅内存，不落盘、不打日志
var _token_expires_at := 0.0
var _save_version := 0
var _session_from_sdk_login := false

# SDK 登录配置：游戏内置的游戏 ID，以及未由客户端启动时使用的平台端点。
var _expected_game_id := 0
var _login_api_base := ""
var _site_base := ""
# 进行中的浏览器授权：prompt_id -> 提示信息（与 login_begin_browser() 的返回值是同一个字典）。
var _login_prompts := {}
# 本次运行的设备标识：首次需要时从缓存读出或生成，之后保持不变（申请配对与保存缓存用的是同一个）。
var _device_id := ""
var _login_next_prompt_id := 0


## 初始化：从环境变量解析启动上下文（协议「三」），按判定伪代码得出状态。
## expected_game_id 为游戏内置的游戏 ID；大于 0 时要求与 OY_GAME_ID 一致
## （防止误用其他游戏的上下文），不一致判定为 UNAVAILABLE。
## options 可省略，只在未由客户端启动、走 SDK 登录时生效：
##   api_base（默认 DEFAULT_API_BASE）、site_base（默认 DEFAULT_SITE_BASE），联调本地环境时传入。
func initialize(expected_game_id: int, options: Dictionary = {}) -> void:
	locale = ""
	_expected_game_id = expected_game_id
	var option_api_base := str(options.get("api_base", ""))
	var option_site_base := str(options.get("site_base", ""))
	_login_api_base = (option_api_base if not option_api_base.is_empty() else DEFAULT_API_BASE).rstrip("/")
	_device_id = ""  # 缓存按游戏分文件，换了游戏 ID 要重新读取
	_site_base = (option_site_base if not option_site_base.is_empty() else DEFAULT_SITE_BASE).rstrip("/")
	var context_version := _env("OY_LAUNCH_CONTEXT_VERSION")
	if context_version.is_empty():
		_enter_status(Status.NOT_LAUNCHED_BY_CLIENT)
		return
	if not SUPPORTED_CONTEXT_VERSIONS.has(context_version):
		_enter_status(Status.UNSUPPORTED)
		return
	var session_status := _env("OY_SESSION_STATUS")
	if session_status == "unauthenticated":
		_enter_status(Status.UNAUTHENTICATED)
		return
	var token := _env("OY_SESSION")
	if session_status != "ok" or token.is_empty():
		_enter_status(Status.UNAVAILABLE)
		return
	var game_id_text := _env("OY_GAME_ID")
	if not game_id_text.is_valid_int():
		# 运行时接口路径需要游戏 ID，缺失或非法视为不可用。
		_enter_status(Status.UNAVAILABLE)
		return
	if expected_game_id > 0 and game_id_text.to_int() != expected_game_id:
		_enter_status(Status.UNAVAILABLE)
		return
	var api_base := _env("OY_API_BASE")
	if api_base.is_empty():
		# 协议未覆盖的防御性降级：缺少 OY_API_BASE 时无法调用运行时接口。
		_enter_status(Status.UNAVAILABLE)
		return
	_game_id = game_id_text.to_int()
	_api_base = api_base.rstrip("/")
	_session_token = token
	var expires_text := _env("OY_SESSION_EXPIRES_AT")
	_token_expires_at = float(expires_text) if expires_text.is_valid_float() else 0.0
	_save_version = 0
	locale = _env("OY_LOCALE")
	status = Status.READY


## 状态的可读名称（与 Unity SDK 枚举名一致），便于日志与调试。
func status_name() -> String:
	return String(STATUS_NAMES.get(status, "Unknown"))


## GET /runtime/games/{gameId}/session：当前会话信息（玩家、会话类型、会话绝对过期时间）。
func get_session() -> Dictionary:
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	return await _request_json(HTTPClient.METHOD_GET, _runtime_path("/session"), "")


## GET /runtime/games/{gameId}/bootstrap：读取玩家信息、云存档模式与当前存档。
## 尚无存档时 data.save 为 null；data.mode 为 disable 表示玩家关闭了云同步，不应再自动上传。
func cloud_load() -> Dictionary:
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	var result: Dictionary = await _request_json(HTTPClient.METHOD_GET, _runtime_path("/bootstrap"), "")
	if result["ok"] and result["data"] is Dictionary:
		var save = result["data"].get("save")
		if save is Dictionary:
			# 以服务端存档的 version 作为后续冲突比较基准。
			_save_version = int(save.get("version", _save_version))
		else:
			_save_version = 0
	return result


## POST /runtime/games/{gameId}/sync：上传本地存档（字符串键值对，序列化后不超过 5 MiB），
## 返回服务端最终采用的存档（data 即存档对象）。SDK 自动携带最近一次已知的云端 version
## 作为冲突比较基准并在成功后更新；调用方必须以返回的 data 覆盖本地存档（服务端胜时数据会被替换）。
## 玩家已关闭云同步（mode=disable）时服务端返回 409。
func cloud_sync(data: Dictionary) -> Dictionary:
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	var payload := {
		"data": data,
		"version": _save_version,
		"recorded_at_ms": int(Time.get_unix_time_from_system() * 1000.0),
	}
	var result: Dictionary = await _request_json(HTTPClient.METHOD_POST, _runtime_path("/sync"), JSON.stringify(payload))
	if result["ok"] and result["data"] is Dictionary:
		_save_version = int(result["data"].get("version", _save_version))
	return result


## PUT /runtime/games/{gameId}/mode：设置云存档模式（auto / disable），返回最终生效的模式（data.mode）。
func cloud_set_mode(mode: String) -> Dictionary:
	if not CLOUD_MODES.has(mode):
		return _fail(0, "云存档模式必须是 auto 或 disable")
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	return await _request_json(HTTPClient.METHOD_PUT, _runtime_path("/mode"), JSON.stringify({"mode": mode}))


## ── SDK 登录（协议「3.1」）────────────────────────────────────────────
##
## 仅在游戏未由 OY-Play 客户端启动（NOT_LAUNCHED_BY_CLIENT）时可用；客户端启动始终是第一优先级。
## 登录方法的返回值：成功时 ok=true、data={"player": {id, nickname}}；失败或取消时 ok=false、
## data={"error_code": String, "cancelled": bool}，message 是可直接展示给玩家的提示。


## SDK 登录是否可用（未由客户端启动，且内置游戏 ID 有效）。
func login_is_available() -> bool:
	return status == Status.NOT_LAUNCHED_BY_CLIENT and _expected_game_id > 0


## 是否有浏览器授权正在进行。
func login_is_in_progress() -> bool:
	return not _login_prompts.is_empty()


## 本地是否有登录缓存（已登录时同样为 true）。存在不代表仍有效，以 login_restore() 的结果为准。
func login_has_cache() -> bool:
	return _expected_game_id > 0 and not _login_load_cache().is_empty()


## 用缓存的登录凭证静默恢复会话：不显示任何界面。没有缓存、凭证已失效（本地缓存随之清除）、
## 游戏不在玩家游戏库或网络异常时返回失败，不中断游戏。
func login_restore() -> Dictionary:
	if status == Status.READY:
		return {"ok": true, "status": 200, "message": "ok", "data": {"player": {}}}
	if not login_is_available():
		return _login_fail(0, "login_unavailable", false)
	var cache := _login_load_cache()
	if cache.is_empty():
		return _login_fail(0, "no_cached_login", false)
	var cache_game_id := _expected_game_id
	var headers := PackedStringArray(["X-OY-Game-Login: " + str(cache.get("credential", ""))])
	var payload := {"platform": _login_platform(), "sdk_version": "godot-%s" % SDK_VERSION}
	var result: Dictionary = await _http_json(
		HTTPClient.METHOD_POST,
		_login_api_base + "/sdk/games/%d/session" % _expected_game_id,
		headers,
		JSON.stringify(payload))
	if not result["ok"]:
		# 401：凭证无效、过期或已被吊销，丢弃缓存（下次走交互式登录）；403（不在库、封禁）时凭证仍有效，保留缓存。
		if int(result["status"]) == 401:
			_login_delete_cache()
		return _login_from_http(result)
	var data = result["data"]
	if not (data is Dictionary) or not (data.get("session") is Dictionary) or str(data["session"].get("session_token", "")).is_empty():
		return _login_fail(0, "unexpected_response", false)
	var applied: Dictionary = _login_apply(cache_game_id, data.get("login"), data.get("session"), data.get("player"))
	if not applied["ok"]:
		return applied
	_login_save_cache(str(cache.get("credential", "")), data.get("login"), data.get("player"))
	return applied


## 交互式登录：显示 SDK 自带登录面板，等待玩家在浏览器完成授权；失败时可重试，直到成功或玩家取消。
func login_interactive() -> Dictionary:
	if status == Status.READY:
		return {"ok": true, "status": 200, "message": "ok", "data": {"player": {}}}
	if not login_is_available():
		return _login_fail(0, "login_unavailable", false)
	var panel: CanvasLayer = LOGIN_PANEL.new(self)
	add_child(panel)
	var result: Dictionary = await panel.run()
	panel.queue_free()
	return result


## 发起浏览器授权（供游戏自绘界面）：向平台申请配对码并在后台开始轮询。
## 成功时返回 ok=true，data 为提示信息 {poll_id, user_code, verification_url, manual_url,
## expires_at, interval}，把它交给 login_wait() 等待结果；玩家关闭界面时调用 login_cancel()。
## 同一时间只允许一个登录流程。平台不可达时返回 network_error。
func login_begin_browser() -> Dictionary:
	if not login_is_available():
		return _login_fail(0, "login_unavailable", false)
	if login_is_in_progress():
		return _login_fail(0, "login_in_progress", false)
	var payload := {
		"device_id": _login_device_id(),
		"device_name": _login_device_name(),
		"platform": _login_platform(),
		"sdk_version": "godot-%s" % SDK_VERSION,
	}
	var result: Dictionary = await _http_json(
		HTTPClient.METHOD_POST,
		_login_api_base + "/sdk/games/%d/login/requests" % _expected_game_id,
		PackedStringArray(),
		JSON.stringify(payload))
	if not result["ok"]:
		return _login_from_http(result)
	var data = result["data"]
	if not (data is Dictionary) or str(data.get("request_token", "")).is_empty() or str(data.get("user_code", "")).is_empty():
		return _login_fail(0, "unexpected_response", false)
	_login_next_prompt_id += 1
	var prompt := {
		"poll_id": _login_next_prompt_id,
		"game_id": _expected_game_id,
		"request_token": str(data.get("request_token", "")),
		"user_code": str(data.get("user_code", "")),
		"verification_url": _login_verification_url(data),
		"manual_url": "",
		# 下限 1 秒：平台若下发 0 会让轮询变成死循环
		"expires_at": int(Time.get_unix_time_from_system()) + maxi(1, int(data.get("expires_in", 300))),
		"interval": maxi(1, int(data.get("interval", 3))),
	}
	prompt["manual_url"] = prompt["verification_url"].split("?")[0]
	_login_prompts[int(prompt["poll_id"])] = prompt
	_login_poll(int(prompt["poll_id"]))  # 不 await：后台轮询，结果经 login_wait() 领取
	return {"ok": true, "status": 200, "message": "pending", "data": prompt}


## 等待 login_begin_browser() 发起的浏览器授权结束，返回值同 login_restore()。
## 每个登录流程的结果只能领取一次。
func login_wait(prompt: Dictionary) -> Dictionary:
	var prompt_id := int(prompt.get("poll_id", 0))
	while _login_prompts.has(prompt_id):
		var finished: Array = await login_finished
		if int(finished[0]) == prompt_id:
			return finished[1]
	# 不在进行中且没有领到结果（例如已被 login_cancel() 取消）：按取消处理
	return _login_fail(0, "cancelled", true)


## 取消进行中的浏览器授权（玩家关闭了登录界面）。
func login_cancel(prompt: Dictionary) -> void:
	var prompt_id := int(prompt.get("poll_id", 0))
	if _login_prompts.has(prompt_id):
		_finish_login_prompt(prompt_id, _login_fail(0, "cancelled", true))


## 在系统默认浏览器中打开授权确认页（配合 login_begin_browser() 的提示信息使用）。
func login_open_browser(prompt: Dictionary) -> void:
	var url := str(prompt.get("verification_url", ""))
	if not url.is_empty():
		OS.shell_open(url)


## 注销 SDK 登录：向平台吊销本设备的游戏登录凭证（经它换发的会话随之失效）并清除本地缓存，
## SDK 回到未登录状态。只作用于 SDK 登录——由客户端启动注入的会话由客户端管理，本方法不改动它。
## 返回的 data.handled 表示是否处理了一次 SDK 登录。平台不可达时只清除本地缓存，平台侧凭证在过期前
## 仍有效，可在站点的「游戏登录授权」中撤销。
func login_logout() -> Dictionary:
	var cache := _login_load_cache()
	var handled := not cache.is_empty() or _session_from_sdk_login
	if not handled:
		return {"ok": true, "status": 200, "message": "ok", "data": {"handled": false}}
	if not cache.is_empty():
		var headers := PackedStringArray(["X-OY-Game-Login: " + str(cache.get("credential", ""))])
		# 网络异常或凭证已失效：本地缓存照常清除
		var _revoke: Dictionary = await _http_json(
			HTTPClient.METHOD_DELETE,
			_login_api_base + "/sdk/games/%d/login" % _expected_game_id,
			headers,
			"")
		_login_delete_cache()
	if _session_from_sdk_login:
		_session_token = ""
		_token_expires_at = 0.0
		_save_version = 0
		_session_from_sdk_login = false
		status = Status.NOT_LAUNCHED_BY_CLIENT
	return {"ok": true, "status": 200, "message": "ok", "data": {"handled": true}}


## 取 SDK 自带文案（登录界面与错误提示共用；语言同 locale，未由客户端启动时按系统语言回落）。
## 未知键返回空串。占位符（{site} / {message} / {status}）由调用方用 String.replace 填充。
func login_text(key: String) -> String:
	var table: Dictionary = LOGIN_TEXT_ZH if _ui_locale() == "zh-CN" else LOGIN_TEXT_EN
	return str(table.get(key, ""))


## 生成一个登录失败结果（游戏用自己的界面实现登录流程时使用）。message 省略时用 SDK 自带提示。
func login_failure(code: String, message: String = "") -> Dictionary:
	var result := _login_fail(0, code, false)
	if not message.is_empty():
		result["message"] = message
	return result


## ── 商品与权益（协议「4.4」）──────────────────────────────────────────

## GET /runtime/games/{gameId}/products：本游戏已上架商品（含 durable/dlc 的 owned 标记）。
## 兑换在站点侧完成，游戏侧只读与核销。
func products_list() -> Dictionary:
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	return await _request_json(HTTPClient.METHOD_GET, _runtime_path("/products"), "")


## GET /runtime/games/{gameId}/entitlements：当前玩家有效权益（消耗型为待核销条目）。
func my_entitlements() -> Dictionary:
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	return await _request_json(HTTPClient.METHOD_GET, _runtime_path("/entitlements"), "")


## POST /runtime/games/{gameId}/entitlements/{productId}/consume：核销一件消耗型权益
## （服务端权威：游戏发放道具后调用）。无待核销权益时 ok=false 且 status=409。
func consume_entitlement(product_id: int) -> Dictionary:
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	return await _request_json(HTTPClient.METHOD_POST, _runtime_path("/entitlements/%d/consume" % product_id), "{}")


## GET /runtime/games/{gameId}/products/{productId}/dlc/download：获取 DLC 内容包的短时效
## 签名下载地址（需持有该 DLC 有效权益；未持有 ok=false 且 status=403/dlc_not_entitled）。
## 平台不接触任何内容密钥；OY-Play 客户端统一下载管理上线前，桌面游戏可用该地址自行下载。
func get_dlc_package_url(product_id: int) -> Dictionary:
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	return await _request_json(HTTPClient.METHOD_GET, _runtime_path("/products/%d/dlc/download" % product_id), "")


## ── DRM 许可证（协议「4.5」）─────────────────────────────────────────
## 最近一次许可证（仅内存；只含权益清单，不含任何内容密钥）。
var _license: Dictionary = {}


## GET /runtime/games/{gameId}/license：换发许可证。未过期缓存直接复用（force_refresh
## 除外）；剩余不足 1 小时自动换新。游戏未开启 DRM 时返回 ok=false 且 data.error_code
## ="drm_disabled"，游戏不应做任何门控。
func get_license(force_refresh := false) -> Dictionary:
	var now := Time.get_unix_time_from_system()
	if not force_refresh and not _license.is_empty():
		var expires_at := float(_license.get("expires_at", 0.0))
		if expires_at - now > REFRESH_THRESHOLD_SECONDS:
			return {"ok": true, "status": 200, "message": "cached", "data": _license}
	var failure: Dictionary = await _preflight()
	if not failure.is_empty():
		return failure
	var result: Dictionary = await _request_json(HTTPClient.METHOD_GET, _runtime_path("/license"), "")
	if result["ok"] and result["data"] is Dictionary:
		_license = result["data"]
	elif int(result["status"]) == 404:
		# 会话已按路径校验过游戏，license 404 即 DRM 未开启（协议「4.5」）
		_license = {}
		return {"ok": false, "status": 404, "message": "DRM 未开启", "data": {"error_code": "drm_disabled"}}
	return result


## 基于最近一次许可证同步查询：玩家是否拥有指定 sku 的权益（无许可证时 false）。
func has_product(sku: String) -> bool:
	if _license.is_empty() or not (_license.get("products") is Array):
		return false
	for product in _license["products"]:
		if product is Dictionary and str(product.get("sku", "")) == sku:
			return true
	return false


## 请求前置检查：未就绪直接失败；token 剩余不足 1 小时时先自动续期。
func _preflight() -> Dictionary:
	if status != Status.READY:
		return _fail(0, "OY-Play SDK 未就绪（%s），无法调用平台接口" % status_name())
	var refresh_failure: Dictionary = await _refresh()
	if not refresh_failure.is_empty():
		return refresh_failure
	return {}


## token 剩余不足 1 小时（含已过期）时调用 session/refresh 并替换内存 token（协议「4.1」：
## 必须持未过期的 token 续期；过期后续期会得到 401，需重新取得会话）。
func _refresh() -> Dictionary:
	if _token_expires_at - Time.get_unix_time_from_system() >= REFRESH_THRESHOLD_SECONDS:
		return {}
	var result: Dictionary = await _request_json(HTTPClient.METHOD_POST, _runtime_path("/session/refresh"), "{}")
	if not result["ok"]:
		return result
	if result["data"] is Dictionary and result["data"].get("session") is Dictionary:
		var session: Dictionary = result["data"]["session"]
		var token := str(session.get("session_token", ""))
		if token.is_empty():
			return _fail(int(result["status"]), "会话续期响应缺少 session_token")
		_session_token = token
		_token_expires_at = float(session.get("expires_at", 0))
		return {}
	return _fail(int(result["status"]), "会话续期响应缺少 session 数据")


## 发送一次运行时请求并解析信封（协议「二」「四」）：HTTP 2xx 且 code==1 才算成功。
## 自动带会话 token，并在 401/403 时结束当前会话。
func _request_json(method: int, path: String, body: String) -> Dictionary:
	var headers := PackedStringArray([
		"Content-Type: application/json",
		"X-OY-Game-Session: " + _session_token,
	])
	var result: Dictionary = await _http_json(method, _api_base + path, headers, body)
	_handle_auth_failure(int(result["status"]))
	return result


## 发送一次 HTTP 请求并解析信封（协议「二」「四」）：HTTP 2xx 且 code==1 才算成功；
## 鉴权头由调用方给定。失败时若平台返回了 error_code，放在 data.error_code。
func _http_json(method: int, url: String, headers: PackedStringArray, body: String) -> Dictionary:
	var http := HTTPRequest.new()
	http.timeout = REQUEST_TIMEOUT_SECONDS
	# 暂停时网络请求照常推进（例如游戏在暂停菜单里发起 SDK 登录）
	http.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(http)
	var error := http.request(url, headers, method, body)
	if error != OK:
		http.queue_free()
		return _fail(0, "HTTP 请求发起失败: %s" % error_string(error))
	var parts: Array = await http.request_completed
	http.queue_free()
	var result_code: int = parts[0]
	var response_code: int = parts[1]
	var body_bytes: PackedByteArray = parts[3]
	if result_code != HTTPRequest.RESULT_SUCCESS:
		return _fail(0, "HTTP 请求失败（result=%d）" % result_code)
	var parsed = JSON.parse_string(body_bytes.get_string_from_utf8())
	var http_ok := response_code >= 200 and response_code < 300
	if http_ok and parsed is Dictionary and int(parsed.get("code", 0)) == 1:
		return {
			"ok": true,
			"status": response_code,
			"message": str(parsed.get("message", "ok")),
			"data": parsed.get("data"),
		}
	var message := "HTTP %d" % response_code
	if parsed is Dictionary and not str(parsed.get("message", "")).is_empty():
		message = str(parsed.get("message", message))
	var data = null
	if parsed is Dictionary and not str(parsed.get("error_code", "")).is_empty():
		data = {"error_code": str(parsed.get("error_code", ""))}
	return _fail(response_code, message, data)


## 401（会话无效/过期/被吊销）与 403（游戏不可用）后结束当前会话，停止调用平台接口：
## 客户端启动的会话降级为 UNAVAILABLE（需从客户端重新启动）；SDK 登录的会话回到未登录状态，
## 游戏可再调用 login_restore() / login_interactive()。
func _handle_auth_failure(response_code: int) -> void:
	if response_code != 401 and response_code != 403:
		return
	_session_token = ""
	_token_expires_at = 0.0
	if _session_from_sdk_login:
		_save_version = 0
		_session_from_sdk_login = false
		status = Status.NOT_LAUNCHED_BY_CLIENT
	else:
		status = Status.UNAVAILABLE


## 进入非就绪状态并清空内存中的会话数据。
func _enter_status(new_status: int) -> void:
	status = new_status
	_game_id = 0
	_api_base = ""
	_session_token = ""
	_token_expires_at = 0.0
	_save_version = 0
	_session_from_sdk_login = false


func _runtime_path(suffix: String) -> String:
	return "/runtime/games/%d%s" % [_game_id, suffix]


func _fail(response_code: int, message: String, data: Variant = null) -> Dictionary:
	return {"ok": false, "status": response_code, "message": message, "data": data}


func _env(name: String) -> String:
	if not OS.has_environment(name):
		return ""
	return OS.get_environment(name).strip_edges()


## ── SDK 登录的内部实现 ────────────────────────────────────────────────

## 后台轮询配对结果：pending / denied / approved；网络错误、5xx 与限流继续轮询到截止时间，
## 其余 4xx 为终态。流程被 login_cancel() 取消后，恢复执行时发现提示已不在进行中，直接返回。
func _login_poll(prompt_id: int) -> void:
	var prompt: Dictionary = _login_prompts[prompt_id]
	var url := _login_api_base + "/sdk/games/%d/login/poll" % _expected_game_id
	var body := JSON.stringify({"request_token": prompt.get("request_token", "")})
	var headers := PackedStringArray(["Content-Type: application/json"])
	while _login_prompts.has(prompt_id):
		if Time.get_unix_time_from_system() >= float(prompt.get("expires_at", 0)):
			_finish_login_prompt(prompt_id, _login_fail(0, "expired", false))
			return
		await get_tree().create_timer(float(prompt.get("interval", 3)), true, false, true).timeout
		if not _login_prompts.has(prompt_id):
			return
		var result: Dictionary = await _http_json(HTTPClient.METHOD_POST, url, headers, body)
		if not _login_prompts.has(prompt_id):
			return
		if not result["ok"]:
			var code := int(result["status"])
			if code >= 400 and code < 500 and code != 429 and code != 408:
				_finish_login_prompt(prompt_id, _login_from_http(result))
				return
			continue
		var data = result["data"]
		var state := str(data["status"]) if data is Dictionary and data.has("status") else ""
		if state == "pending" or state.is_empty():
			continue
		if state == "denied":
			_finish_login_prompt(prompt_id, _login_fail(0, "denied", false))
			return
		if state == "approved":
			_finish_login_prompt(
				prompt_id,
				_login_apply(int(prompt.get("game_id", 0)), data.get("login", {}), data.get("session", {}), data.get("player", {})))
			return
		_finish_login_prompt(prompt_id, _login_fail(0, "unexpected_response", false))
		return


## 结束一次浏览器授权：记录结果并发信号，等待中的 login_wait() 随即返回。
func _finish_login_prompt(prompt_id: int, result: Dictionary) -> void:
	_login_prompts.erase(prompt_id)
	login_finished.emit(prompt_id, result)


## 把平台为 game_id 换发的会话写入内存并进入就绪；带了登录凭证时（浏览器授权成功）写入本地缓存。
func _login_apply(game_id: int, login, session, player) -> Dictionary:
	if not (session is Dictionary) or str(session.get("session_token", "")).is_empty():
		return _login_fail(0, "unexpected_response", false)
	if status != Status.NOT_LAUNCHED_BY_CLIENT or game_id != _expected_game_id:
		# 换会话期间游戏被重新初始化（例如切换场景后重置了 SDK）：会话属于发起时的游戏，放弃本次结果
		return _login_fail(0, "login_unavailable", false)
	_game_id = _expected_game_id
	_api_base = _login_api_base
	_session_token = str(session.get("session_token", ""))
	_token_expires_at = float(session.get("expires_at", 0))
	_save_version = 0
	_session_from_sdk_login = true
	status = Status.READY
	if locale.is_empty():
		locale = _system_locale()
	if login is Dictionary and not str(login.get("credential", "")).is_empty():
		_login_save_cache(str(login.get("credential", "")), login, player)
	return {"ok": true, "status": 200, "message": "ok", "data": {"player": player if player is Dictionary else {}}}


## 生成登录失败结果：message 为可直接展示给玩家的提示。
func _login_fail(http_status: int, code: String, cancelled: bool) -> Dictionary:
	return {
		"ok": false,
		"status": http_status,
		"message": login_text(code),
		"data": {"error_code": code, "cancelled": cancelled},
	}


## 把平台的非成功响应转成登录失败结果：网络失败记为 network_error，其余沿用平台 error_code。
func _login_from_http(result: Dictionary) -> Dictionary:
	var http_status := int(result["status"])
	var code := ""
	if http_status == 0:
		code = "network_error"
	elif result["data"] is Dictionary:
		code = str(result["data"].get("error_code", ""))
	if code.is_empty():
		code = "http_%d" % http_status
	var message := login_text(code)
	if code.begins_with("http_"):
		message = login_text("http_error").replace("{status}", str(http_status))
	if message.is_empty():
		message = str(result.get("message", ""))
	return {
		"ok": false,
		"status": http_status,
		"message": message,
		"data": {"error_code": code, "cancelled": false},
	}


## 拼接授权确认页地址：优先使用平台下发的站内路径（必须以单个 / 开头，拒绝 //host 这类
## 协议相对地址），否则用配对码拼接 SDK 内置的确认页路径。
func _login_verification_url(data: Dictionary) -> String:
	var raw_path = data.get("verification_path")
	var path := str(raw_path) if raw_path is String else ""
	if path.begins_with("/") and not path.begins_with("//"):
		return _site_base + path
	return _site_base + LOGIN_PATH + "?code=" + str(data.get("user_code", "")).uri_encode()


## 读取登录缓存；文件不存在、无法读取或内容不合法时返回空字典。
func _login_load_cache() -> Dictionary:
	var path := LOGIN_CACHE_DIR + "login-%d.json" % _expected_game_id
	if not FileAccess.file_exists(path):
		return {}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var parsed = JSON.parse_string(file.get_as_text())
	file.close()
	if not (parsed is Dictionary):
		return {}
	if int(parsed.get("v", 0)) != LOGIN_CACHE_VERSION:
		return {}
	if int(parsed.get("game_id", 0)) != _expected_game_id or str(parsed.get("credential", "")).is_empty():
		return {}
	return parsed


## 写入登录缓存（先写临时文件再替换，避免写入中断留下半截文件）。失败时静默：本次登录只在内存中有效。
func _login_save_cache(credential: String, login, player) -> void:
	var record := {
		"v": LOGIN_CACHE_VERSION,
		"game_id": _expected_game_id,
		"device_id": _login_device_id(),
		"device_name": _login_device_name(),
		"credential": credential,
		"expires_at": float(login.get("expires_at", 0)) if login is Dictionary else 0.0,
		"player": player if player is Dictionary else {},
	}
	var _mkdir_error := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(LOGIN_CACHE_DIR))
	var path := LOGIN_CACHE_DIR + "login-%d.json" % _expected_game_id
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(record))
	file.close()
	# 覆盖写入正式文件；任一步失败都保留旧缓存（下次恢复会因凭证失效重新登录）
	if DirAccess.copy_absolute(path + ".tmp", path) != OK:
		DirAccess.remove_absolute(path + ".tmp")
		return
	var _remove_error := DirAccess.remove_absolute(path + ".tmp")


func _login_delete_cache() -> void:
	var path := LOGIN_CACHE_DIR + "login-%d.json" % _expected_game_id
	if FileAccess.file_exists(path):
		var _remove_error := DirAccess.remove_absolute(path)


## 设备标识：沿用已有缓存里的随机 ID，没有则新生成，并在本次运行中保持不变。不是硬件指纹，清除缓存即更换。
func _login_device_id() -> String:
	if _device_id.is_empty():
		_device_id = str(_login_load_cache().get("device_id", ""))
		if _device_id.is_empty():
			_device_id = Crypto.new().generate_random_bytes(16).hex_encode()
	return _device_id


## 设备名（本机名称），展示在平台授权确认页与授权管理页，帮助玩家辨认是哪台设备在登录。
func _login_device_name() -> String:
	var name := OS.get_environment("COMPUTERNAME")
	if name.is_empty():
		name = OS.get_environment("HOSTNAME")
	return name.strip_edges().left(64)


## 上报平台的平台标识，与 OY-Play 客户端的取值一致（windows / macos / linux）。
func _login_platform() -> String:
	match OS.get_name():
		"Windows":
			return "windows"
		"macOS":
			return "macos"
		"Linux":
			return "linux"
		_:
			return "unknown"


## 界面语言：OY_LOCALE 优先；未由客户端启动时按系统语言回落到平台支持的两种语言之一。
func _ui_locale() -> String:
	return locale if not locale.is_empty() else _system_locale()


func _system_locale() -> String:
	return "zh-CN" if OS.get_locale_language() == "zh" else "en-US"
