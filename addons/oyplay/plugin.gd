@tool
extends EditorPlugin

## OY-Play SDK 插件：启用时注册自动加载单例 OYPlay（addons/oyplay/oyplay.gd），禁用时移除。

const AUTOLOAD_NAME := "OYPlay"


func _enter_tree() -> void:
	add_autoload_singleton(AUTOLOAD_NAME, "res://addons/oyplay/oyplay.gd")


func _exit_tree() -> void:
	remove_autoload_singleton(AUTOLOAD_NAME)
