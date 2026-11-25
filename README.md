# OY-Play Godot SDK

面向桌面游戏（Windows / macOS / Linux）的 OY-Play 平台 SDK（Godot 4.x 插件，**兼容NextEngine 0.1.x**），实现 [OY-Play 游戏接入协议](../PROTOCOL.md)「三、启动上下文」与「四、游戏运行时接口」：

- 从环境变量解析启动上下文，得出五种状态（NotLaunchedByClient / Unsupported / Unauthenticated / Unavailable / Ready，与 Unity SDK 同一套语义）；
- 会话查询与自动续期（token 剩余不足 1 小时时调用 `session/refresh` 并替换内存 token）；
- 云存档 bootstrap / sync / mode，自动维护 `version` 冲突基准；
- 会话 token 只保存在内存，不写文件、不输出日志；
- 401/403 后状态自动降级为 Unavailable，停止调用平台接口。

支持的启动上下文版本：`1`。

## 安装

1. 把 `addons/oyplay/` 目录复制到你的 Godot 工程的 `res://addons/oyplay/`；
2. 编辑器 → 项目设置 → 插件（Plugins）→ 启用 "OY-Play SDK"；
3. 插件启用时会自动注册自动加载单例 `OYPlay`（禁用插件时自动移除）。

## 初始化与状态处理

游戏启动时（例如主场景 `_ready()`）调用一次：

```gdscript
func _ready() -> void:
	OYPlay.initialize(42)  # 游戏内置的游戏 ID，与开发者中心一致
	match OYPlay.status:
		OYPlay.Status.NOT_LAUNCHED_BY_CLIENT:
			print("未从 OY-Play 客户端启动，继续单机模式")
		OYPlay.Status.UNSUPPORTED:
			push_warning("启动上下文版本不受支持，请更新 OY-Play SDK")
		OYPlay.Status.UNAUTHENTICATED:
			print("请先登录 OY-Play 客户端后重新启动游戏")
		OYPlay.Status.UNAVAILABLE:
			print("平台功能暂不可用，游戏离线继续")
		OYPlay.Status.READY:
			_use_platform_features()
```

**不要因平台不可用而阻止游戏启动**：只有 `READY` 状态才调用平台接口，其余状态单机降级。运行中收到 401/403 后，SDK 会把 `status` 降级为 `UNAVAILABLE`（会话过期需玩家从客户端重新启动游戏）。

`OYPlay.status_name()` 返回与 Unity SDK 一致的可读状态名，便于日志。

## 商品、权益与 DRM 许可证

商品兑换在站点侧完成，游戏内只读与核销（协议「4.4」）：

```gdscript
# 本游戏已上架商品（含 durable/dlc 的 owned 标记）
var products := await OYPlay.products_list()

# 当前玩家的有效权益（消耗型每条对应一次待核销兑换）
var entitlements := await OYPlay.my_entitlements()

# 发放道具后核销一件消耗型权益（服务端权威）；无待核销时 ok=false 且 status=409
var consumed := await OYPlay.consume_entitlement(product_id)
```

DRM 许可证（协议「4.5」）：开发者在开发者中心为游戏配置 DRM 后可用；未开启时
`get_license()` 返回 `{ok:false, status:404, data:{error_code:"drm_disabled"}}`，游戏不应做任何门控。

```gdscript
var license := await OYPlay.get_license()  # 未过期缓存复用，剩余<1小时自动换新；只含权益清单
if license.ok:
	if OYPlay.has_product("level_pack_1"):
		# DLC 内容包（需持有权益）：短时效签名下载地址，游戏自行下载加载
		var pkg := await OYPlay.get_dlc_package_url(product_id)
```

- `license.data.test == true` 表示测试模式（该游戏全部已上架商品的调试权益）；许可证不含任何内容密钥。
- DLC 仅限无网页形态的游戏；内容包经 `get_dlc_package_url(product_id)` 下载，与许可证解耦。
- `license.data.offline_allowed == false` 时不要缓存到磁盘；过期许可证必须丢弃并重新在线换发。

## 会话与云存档

所有方法用 `await` 调用，返回字典 `{ok: bool, status: int, message: String, data: Variant}`（status 为 HTTP 状态码，ok 为 true 时 data 为信封 data 字段）：

```gdscript
func _use_platform_features() -> void:
	# 会话信息（每次请求前 SDK 会自动续期 token）
	var session := await OYPlay.get_session()
	if session.ok:
		print("玩家 %s（%d），会话类型 %s" % [
			session.data.player.nickname, session.data.player.id, session.data.kind])

	# 启动时拉取云存档（mode 为 disable 表示玩家关闭了云同步，不应再自动上传）
	var bootstrap := await OYPlay.cloud_load()
	if bootstrap.ok:
		if bootstrap.data.save != null:
			restore_from_cloud(bootstrap.data.save.data)  # 存档键值都在内存 Dictionary 里
			# bootstrap.data.save.version 是后续冲突比较的基准，SDK 已自动记录
		elif bootstrap.data.mode == "disable":
			print("玩家已关闭云同步")

	# 保存时上传（字符串键值对，服务端最终采用的存档在返回的 data 中，
	# 服务端胜时数据会被替换，必须以返回值覆盖本地）
	var result := await OYPlay.cloud_sync({"level": "3"})
	if result.ok:
		print("云端 version = %d" % result.data.version)

	# 切换云存档模式（auto / disable）
	var mode_result := await OYPlay.cloud_set_mode("disable")
```

冲突规则由服务端执行（客户端 version 大者胜，相同时 `recorded_at_ms` 新者胜，否则服务端胜），SDK 每次同步成功后自动把返回的 `version` 作为下次基准。`mode=disable` 时 sync 返回 409（ok=false, status=409）；存档序列化后超过 5 MiB 返回 413。

## 错误处理

`ok=false` 时按 `status`（HTTP 状态码）与 `message` 处理，语义见协议「4.3」：409 繁忙可稍后重试；413 存档过大；5xx 建议指数退避并继续离线运行；0 表示请求未能发出（网络错误或 SDK 未就绪）。

## 其他说明

- API 基址只来自启动上下文的 `OY_API_BASE` 环境变量（`OS.get_environment` 读取），SDK 不内置任何域名。
- `cloud_sync` 的 `data` 参数应为字符串键值对（协议规定 `map<string,string>`），非字符串值不会被转换。
- 创意工坊为协议预留能力，后续版本提供。
- 协议细节以 [PROTOCOL.md](../PROTOCOL.md) 为唯一规范。
