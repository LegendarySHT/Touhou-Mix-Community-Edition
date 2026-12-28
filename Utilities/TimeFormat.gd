## 时间显示与解析工具
## 服务端时间统一按 UTC 传输，界面展示时按设备本地时区换算。
class_name TimeFormat
extends RefCounted

## 解析 ISO 8601 时间字符串为 Unix 时间戳（UTC 秒）。
## 支持 "YYYY-MM-DD[T| ]HH:MM[:SS[.fff]][Z|±HH:MM]"；无时区后缀时按 UTC 处理。
## 解析失败返回 -1。
static func parse_iso8601(raw: String) -> int:
	var text := raw.strip_edges()
	if text.is_empty():
		return -1
	var offset_minutes := 0
	if text.ends_with("Z") or text.ends_with("z"):
		text = text.substr(0, text.length() - 1).strip_edges()
	else:
		var sign_pos := -1
		for i in range(text.length() - 1, 9, -1):
			var c := text[i]
			if c == "+" or c == "-":
				sign_pos = i
				break
		if sign_pos > 0:
			var zone_sign := 1 if text[sign_pos] == "+" else -1
			var zone_text := text.substr(sign_pos + 1).strip_edges().replace(":", "")
			text = text.substr(0, sign_pos).strip_edges()
			if zone_text.is_empty() or not zone_text.is_valid_int():
				return -1
			var zone_hour := 0
			var zone_minute := 0
			if zone_text.length() == 2:
				zone_hour = zone_text.to_int()
			elif zone_text.length() == 4:
				zone_hour = zone_text.substr(0, 2).to_int()
				zone_minute = zone_text.substr(2, 2).to_int()
			else:
				return -1
			if zone_hour > 23 or zone_minute > 59:
				return -1
			offset_minutes = zone_sign * (zone_hour * 60 + zone_minute)

	var date_part := text
	var time_part := ""
	var sep_pos := text.find("T")
	if sep_pos < 0:
		sep_pos = text.find(" ")
	if sep_pos >= 0:
		date_part = text.substr(0, sep_pos)
		time_part = text.substr(sep_pos + 1).strip_edges()

	var date_parts := date_part.split("-")
	if date_parts.size() != 3:
		return -1
	for part in date_parts:
		if part.is_empty() or not part.is_valid_int():
			return -1
	var year := date_parts[0].to_int()
	var month := date_parts[1].to_int()
	var day := date_parts[2].to_int()
	if year < 1970 or month < 1 or month > 12:
		return -1
	if day < 1 or day > _days_in_month(year, month):
		return -1

	var hour := 0
	var minute := 0
	var second := 0
	if not time_part.is_empty():
		var dot := time_part.find(".")
		if dot >= 0:
			time_part = time_part.substr(0, dot)
		var time_parts := time_part.split(":")
		if time_parts.size() < 2 or time_parts.size() > 3:
			return -1
		for part in time_parts:
			if part.is_empty() or not part.is_valid_int():
				return -1
		hour = time_parts[0].to_int()
		minute = time_parts[1].to_int()
		if time_parts.size() == 3:
			second = time_parts[2].to_int()
		if hour > 23 or minute > 59 or second > 59:
			return -1

	var unix_time := Time.get_unix_time_from_datetime_dict({
		"year": year, "month": month, "day": day,
		"hour": hour, "minute": minute, "second": second,
	})
	return int(unix_time) - offset_minutes * 60


## Unix 时间戳按设备本地时区格式化为 "YYYY-MM-DD HH:MM"（with_seconds 为 true 时带秒）
static func format_local(unix_seconds: int, with_seconds: bool = false) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	var dt := Time.get_datetime_dict_from_unix_time(unix_seconds + bias * 60)
	if with_seconds:
		return "%04d-%02d-%02d %02d:%02d:%02d" % [
			int(dt.get("year", 0)), int(dt.get("month", 0)), int(dt.get("day", 0)),
			int(dt.get("hour", 0)), int(dt.get("minute", 0)), int(dt.get("second", 0)),
		]
	return "%04d-%02d-%02d %02d:%02d" % [
		int(dt.get("year", 0)), int(dt.get("month", 0)), int(dt.get("day", 0)),
		int(dt.get("hour", 0)), int(dt.get("minute", 0)),
	]


## Unix 时间戳按设备本地时区格式化为 "YYYY-MM-DD"
static func format_local_date(unix_seconds: int) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	var dt := Time.get_datetime_dict_from_unix_time(unix_seconds + bias * 60)
	return "%04d-%02d-%02d" % [
		int(dt.get("year", 0)), int(dt.get("month", 0)), int(dt.get("day", 0)),
	]


static func _days_in_month(year: int, month: int) -> int:
	const DAYS := [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	if month == 2 and (year % 400 == 0 or (year % 4 == 0 and year % 100 != 0)):
		return 29
	return DAYS[month - 1]
