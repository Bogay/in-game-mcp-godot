extends RefCounted

func get_uri() -> String:
    return "fixture://dir_res"

func get_name() -> String:
    return "Dir Resource"

func read() -> Dictionary:
    return { "text": "hello_dir" }
