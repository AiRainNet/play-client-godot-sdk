extends Node

## OY-Play 游戏平台 SDK（Godot 4 自动加载单例，由 addons/oyplay/plugin.gd 注册为 OYPlay）。
## 实现 SDK/PROTOCOL.md「三、启动上下文」与「四、游戏运行时接口」。
##
## 用法：
##   func _ready() -> void:
##       OYPlay.initialize(42)  # 游戏内置的游戏 ID（与开发者中心一致）
##       if OYPlay.status == OYPlay.Status.READY:
##           var session := await OYPlay.get_session()
##
## 所有异步方法返回字典 {ok: bool, status: int, message: String, data: Variant}，
## ok 为 true 时 data 为信封中的 data 字段。
## 会话 token 只保存在内存中：不写文件、不输出日志。

## SDK 状态，与 Unity SDK 同一套语义（协议「三」的判定伪代码）。
enum Status {
	NOT_LAUNCHED_BY_CLIENT, ## 未由 OY-Play 客户端启动（缺少 OY_LAUNCH_CONTEXT_VERSION）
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

## SDK 当前状态（Status 枚举）；initialize 之前为 NOT_LAUNCHED_BY_CLIENT。
var status: int = Status.NOT_LAUNCHED_BY_CLIENT
## 玩家在平台选择的语言（如 zh-CN）；未提供时为空字符串。
var locale: String = ""

var _game_id := 0
var _api_base := ""
var _session_token := ""  # 仅内存，不落盘、不打日志
var _token_expires_at := 0.0
var _save_version := 0


## 初始化：从环境变量解析启动上下文（协议「三」），按判定伪代码得出状态。
## expected_game_id 为游戏内置的游戏 ID；大于 0 时要求与 OY_GAME_ID 一致
## （防止误用其他游戏的上下文），不一致判定为 UNAVAILABLE。
func initialize(expected_game_id: int) -> void:
	locale = ""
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
## 必须持未过期的 token 续期；过期后续期会得到 401，需玩家从客户端重新启动游戏）。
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
func _request_json(method: int, path: String, body: String) -> Dictionary:
	var http := HTTPRequest.new()
	http.timeout = REQUEST_TIMEOUT_SECONDS
	add_child(http)
	var headers := PackedStringArray([
		"Content-Type: application/json",
		"X-OY-Game-Session: " + _session_token,
	])
	var error := http.request(_api_base + path, headers, method, body)
	if error != OK:
		http.queue_free()
		return _fail(0, "HTTP 请求发起失败: %s" % error_string(error))
	var parts: Array = await http.request_completed
	http.queue_free()
	var result_code: int = parts[0]
	var response_code: int = parts[1]
	var body_bytes: PackedByteArray = parts[3]
	if result_code != HTTPRequest.RESULT_SUCCESS:
		return _fail(response_code, "HTTP 请求失败（result=%d）" % result_code)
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
	_handle_auth_failure(response_code)
	return _fail(response_code, message)


## 401（会话无效/过期/被吊销）与 403（游戏不可用）后降级为 UNAVAILABLE，停止调用平台接口。
func _handle_auth_failure(response_code: int) -> void:
	if response_code == 401 or response_code == 403:
		status = Status.UNAVAILABLE
		_session_token = ""
		_token_expires_at = 0.0


## 进入非就绪状态并清空内存中的会话数据。
func _enter_status(new_status: int) -> void:
	status = new_status
	_game_id = 0
	_api_base = ""
	_session_token = ""
	_token_expires_at = 0.0
	_save_version = 0


func _runtime_path(suffix: String) -> String:
	return "/runtime/games/%d%s" % [_game_id, suffix]


func _fail(response_code: int, message: String) -> Dictionary:
	return {"ok": false, "status": response_code, "message": message, "data": null}


func _env(name: String) -> String:
	if not OS.has_environment(name):
		return ""
	return OS.get_environment(name).strip_edges()
