extends RefCounted
## Local, once-only attempts. No server state, player identifier or advertising value.
const FIRST := "first_match_complete"
const PRACTICE := "first_practice_clear"
const RETURN := "return_match_complete"


static func allowed_build(platform: String, store: bool, debug: bool, automated: bool) -> bool:
	return platform in ["Android", "iOS"] and store and not debug and not automated


static func versus_result(mode: String, finish: Dictionary) -> String:
	for key in ["winner", "seat"]:
		if typeof(finish.get(key)) != TYPE_INT or finish[key] not in [0, 1]:
			return ""
	if mode == "local":
		return "p1_win" if finish.winner == 0 else "p2_win"
	if mode in ["solo", "online"]:
		return "win" if finish.winner == finish.seat else "loss"
	return ""


## The opaque rack reference binds the input, session and end signal. Never include it in an event.
static func eligible(session: Dictionary, result: String, finish: Dictionary) -> bool:
	if session.get("rack") == null or session.get("rack") != finish.get("rack"):
		return false
	if not is_true(finish.get("local_stroke")) or typeof(finish.get("shots")) != TYPE_INT or finish.shots <= 0:
		return false
	var mode: String = session.mode
	var opponent: String = session.opponent
	if mode == "practice":
		return opponent == "none" and result == "cleared" and is_true(finish.get("rack_cleared"))
	if not is_true(finish.get("rules_end")) or finish.get("why") != "eight_ball":
		return false
	if result.is_empty() or result != versus_result(mode, finish):
		return false
	if opponent != "human" and finish.seat != 0:
		return false
	return (mode == "local" and opponent == "local") or (mode == "solo" and opponent == "cpu") \
		or (mode == "online" and opponent in ["human", "bot"])


static func is_true(value: Variant) -> bool:
	return typeof(value) == TYPE_BOOL and value


## Use UTC calendar days. The historical one-byte marker still suppresses duplicates.
## Its date is unknown, so it cannot establish a later-day return.
static func claim(folder: String, practice: bool, day: int) -> String:
	if day <= 0:
		return ""
	var event := PRACTICE if practice else FIRST
	var path := folder.path_join("evg_" + event + "_v1")
	if not practice and FileAccess.file_exists(path):
		var first := FileAccess.open(path, FileAccess.READ)
		if first == null or first.get_length() != 4:
			return ""
		var first_day := first.get_32()
		first.close()
		if first_day <= 0 or day <= first_day:
			return ""
		event = RETURN
		path = folder.path_join("evg_" + RETURN + "_v1")
	if FileAccess.file_exists(path):
		return ""
	# Single main-thread writer. Publish only a complete, verified marker before calling Firebase.
	var tmp := path + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return ""
	f.store_32(day)
	f.flush()
	var ok := f.get_error() == OK
	f.close()
	var check := FileAccess.open(tmp, FileAccess.READ)
	if not ok or check == null or check.get_length() != 4 or check.get_32() != day:
		return ""
	check.close()
	if DirAccess.rename_absolute(tmp, path) != OK:
		return ""
	return event
