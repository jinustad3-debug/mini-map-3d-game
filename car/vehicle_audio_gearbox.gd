class_name VehicleAudioGearbox
extends Node

## Per-vehicle typed engine audio + multi-gear transmission controller.
## Automatically loads real .ogg/.wav clips from res://audio/vehicles/ when present;
## falls back seamlessly to distinct procedural AudioStreamWAV loops per vehicle profile
## with zero null crashes. Strict typed GDScript (no := Variant inference).

signal engine_state_changed(is_running: bool)
signal gear_changed(prev_gear: int, new_gear: int)

enum AudioProfile {
	VINTAGE_SEDAN,
	GT3_FLAT6,
	TURBO_INLINE6,
	UTILITY_DIESEL,
	COMPACT_HATCH,
	SUPER_BIKE,
}

const PROFILE_KEYS: Dictionary = {
	AudioProfile.VINTAGE_SEDAN: "vintage_sedan",
	AudioProfile.GT3_FLAT6: "gt3_flat6",
	AudioProfile.TURBO_INLINE6: "turbo_inline6",
	AudioProfile.UTILITY_DIESEL: "utility_diesel",
	AudioProfile.COMPACT_HATCH: "compact_hatch",
	AudioProfile.SUPER_BIKE: "super_bike",
}

const PROFILE_LABELS: Dictionary = {
	AudioProfile.VINTAGE_SEDAN: "Vintage Warm Sedan",
	AudioProfile.GT3_FLAT6: "GT3 Flat-6 Sport",
	AudioProfile.TURBO_INLINE6: "Turbo Inline-6 Sport",
	AudioProfile.UTILITY_DIESEL: "Utility Diesel Ambulance",
	AudioProfile.COMPACT_HATCH: "Compact 4-Cyl Hatch",
	AudioProfile.SUPER_BIKE: "Super Bike Inline-4",
}

const AUDIO_DIR: String = "res://audio/vehicles/"
const SAMPLE_RATE: int = 22050

@export_group("Audio Profile")
@export var profile: AudioProfile = AudioProfile.VINTAGE_SEDAN
@export var start_audio_path: String = ""
@export var start_end_sec: float = 3.60
@export var start_fade_out_sec: float = 0.25
@export var loop_fade_in_sec: float = 0.22
@export var start_volume_db: float = -6.0
@export var engine_volume_db: float = -10.0
@export var idle_volume_db: float = -15.0
@export var shift_volume_db: float = -7.0
@export var max_hearing_distance: float = 55.0
@export var start_pitch_scale: float = 1.0
@export var shift_pitch_scale: float = 1.0
@export var idle_rpm: float = 800.0
@export var max_rpm: float = 6500.0
@export var smooth_stop_duration: float = 0.0
@export var bus_name: StringName = &"Master"

@export_group("Multi-Gear Transmission")
@export var gear_count: int = 5
@export var current_gear: int = 1
@export var gear_ratios: Array[float] = [0.56, 0.92, 1.00, 0.88, 0.78]
@export var gear_upshift_speeds_kmh: Array[float] = []
@export var gear_min_hold_times_sec: Array[float] = []
@export var reverse_ratio: float = 0.58
@export var upshift_rpm: float = 0.84
@export var downshift_rpm: float = 0.34
@export var max_top_speed_kmh: float = 115.0
@export var boost_top_speed_kmh: float = 132.0
@export var max_reverse_speed_kmh: float = 34.0
@export var shift_cooldown: float = 1.05
@export var shift_jolt_duration: float = 0.30
@export var shift_jolt_strength: float = 0.62
@export var shift_brake_jolt_force: float = 22.0
@export var shift_pitch_jolt_strength: float = 480.0
@export var auto_transmission: bool = true

var _vehicle_body: Node3D = null
var _start_player: AudioStreamPlayer3D = null
var _engine_player: AudioStreamPlayer3D = null
var _shift_player: AudioStreamPlayer3D = null
var _pop_player: AudioStreamPlayer3D = null
var _hud_layer: CanvasLayer = null
var _hud_panel: PanelContainer = null
var _hud_speed_label: Label = null
var _hud_gear_label: Label = null
var _hud_meta_label: Label = null
var _hud_rpm_fill: ColorRect = null
var _hud_label: Label = null

var _rpm_ratio: float = 0.16
var _shift_timer: float = 0.0
var _gear_hold_timer: float = 0.0
var _jolt_timer: float = 0.0
var _jolt_dir: int = 0
var _pending_pitch_impulse: float = 0.0
var _pending_shift_shake: float = 0.0
var _active_shift_brake: float = 0.0
var _is_occupied: bool = false
var _starting_stage: bool = false
var _start_elapsed: float = 0.0
var _loop_fade_t: float = 1.0
var _using_fallback_engine: bool = false
var _using_fallback_shift: bool = false
var _using_start_clip: bool = false
var _last_printed_gear: int = 1
var _shift_audio_path: String = ""
var _stopping_fade_left: float = 0.0
var _stop_start_vol_db: float = -15.0

var _base_pitch: float = 0.78
var _max_pitch: float = 2.05
var _rev_response: float = 6.0


static func attach_to(
	vehicle: Node3D,
	p_profile: AudioProfile,
	p_top_speed_kmh: float,
	p_boost_speed_kmh: float,
	p_reverse_speed_kmh: float,
	p_gear_ratios: Array,
	p_jolt_strength: float = 0.45,
	p_engine_vol_db: float = -10.0,
	p_start_audio_path: String = "",
	p_start_end_sec: float = 3.60,
	p_shift_audio_path: String = "",
	p_upshift_speeds_kmh: Array = [],
	p_shift_cooldown: float = 0.90,
	p_min_hold_times_sec: Array = [],
	p_shift_brake_force: float = 0.0
) -> VehicleAudioGearbox:
	var existing: Node = vehicle.get_node_or_null("VehicleAudioGearbox")
	if existing is VehicleAudioGearbox:
		return existing as VehicleAudioGearbox
	var sys: VehicleAudioGearbox = VehicleAudioGearbox.new()
	sys.name = "VehicleAudioGearbox"
	sys.profile = p_profile
	sys.max_top_speed_kmh = float(p_top_speed_kmh)
	sys.boost_top_speed_kmh = float(p_boost_speed_kmh)
	sys.max_reverse_speed_kmh = float(p_reverse_speed_kmh)
	var typed_ratios: Array[float] = []
	for r: Variant in p_gear_ratios:
		typed_ratios.append(float(r))
	if typed_ratios.is_empty():
		typed_ratios = [0.56, 0.92, 1.00, 0.88, 0.78]
	sys.gear_ratios = typed_ratios
	sys.gear_count = maxi(1, typed_ratios.size())
	var typed_upshifts: Array[float] = []
	for sp: Variant in p_upshift_speeds_kmh:
		typed_upshifts.append(float(sp))
	sys.gear_upshift_speeds_kmh = typed_upshifts
	var typed_holds: Array[float] = []
	for ht: Variant in p_min_hold_times_sec:
		typed_holds.append(float(ht))
	sys.gear_min_hold_times_sec = typed_holds
	sys.shift_cooldown = maxf(0.45, float(p_shift_cooldown))
	sys.shift_jolt_strength = float(p_jolt_strength)
	sys.shift_brake_jolt_force = maxf(0.0, float(p_shift_brake_force))
	sys.engine_volume_db = float(p_engine_vol_db)
	sys.start_audio_path = p_start_audio_path
	sys.start_end_sec = float(p_start_end_sec)
	sys._shift_audio_path = p_shift_audio_path
	vehicle.add_child(sys)
	return sys


func _ready() -> void:
	_vehicle_body = get_parent() as Node3D
	_configure_profile_tuning()
	_setup_audio_players()
	_setup_hud()
	print("[VehicleAudioGearbox] '%s' -> profile='%s' | gears=%d | cap=%.0f km/h (boost %.0f) | start=%s | engine=%s | shift=%s" % [
		_vehicle_body.name if _vehicle_body != null else "Vehicle",
		get_profile_key(),
		gear_count,
		max_top_speed_kmh,
		boost_top_speed_kmh,
		("clip(%.2fs)" % start_end_sec) if _using_start_clip else "none",
		"asset" if not _using_fallback_engine else "procedural",
		"asset" if not _using_fallback_shift else "procedural",
	])


func _configure_profile_tuning() -> void:
	match profile:
		AudioProfile.VINTAGE_SEDAN:
			_base_pitch = 0.72
			_max_pitch = 1.85
			_rev_response = 5.2
		AudioProfile.GT3_FLAT6:
			_base_pitch = 0.88
			_max_pitch = 2.45
			_rev_response = 9.5
		AudioProfile.TURBO_INLINE6:
			_base_pitch = 0.80
			_max_pitch = 2.28
			_rev_response = 8.2
		AudioProfile.UTILITY_DIESEL:
			_base_pitch = 0.68
			_max_pitch = 1.62
			_rev_response = 4.5
		AudioProfile.COMPACT_HATCH:
			_base_pitch = 0.82
			_max_pitch = 2.02
			_rev_response = 6.5
		AudioProfile.SUPER_BIKE:
			_base_pitch = 0.90
			_max_pitch = 2.85
			_rev_response = 14.0


func _setup_audio_players() -> void:
	var key: String = get_profile_key()
	var resolved_bus: StringName = _ensure_bus(bus_name)

	# Stage 1: Reuse AudioStreamPlayer3D directly under the vehicle if placed in scene, else create
	var existing_start: Node = _vehicle_body.get_node_or_null("StartAudio3D") if _vehicle_body != null else null
	if existing_start is AudioStreamPlayer3D:
		_start_player = existing_start as AudioStreamPlayer3D
	else:
		_start_player = AudioStreamPlayer3D.new()
		_start_player.name = "StartAudio3D"
		add_child(_start_player)
	_start_player.unit_size = maxf(9.0, _start_player.unit_size)
	_start_player.max_distance = maxf(max_hearing_distance, _start_player.max_distance)
	_start_player.volume_db = start_volume_db
	_start_player.bus = resolved_bus

	var start_stream: AudioStream = _start_player.stream
	if start_stream == null:
		var start_candidates: Array[String] = []
		if start_audio_path != "":
			start_candidates.append(start_audio_path)
		start_candidates.append(AUDIO_DIR + key + "_start.ogg")
		start_candidates.append(AUDIO_DIR + key + "_start.wav")
		start_stream = _try_load_audio(start_candidates)
	if start_stream != null:
		_disable_loop_if_possible(start_stream)
		_start_player.stream = start_stream
		_using_start_clip = true
		var finished_cb: Callable = Callable(self, "_on_start_finished")
		if not _start_player.finished.is_connected(finished_cb):
			_start_player.finished.connect(finished_cb)
	else:
		_using_start_clip = false

	# Stage 2: Reuse EngineAudio3D directly under the vehicle if placed in scene, else create
	var existing_eng: Node = _vehicle_body.get_node_or_null("EngineAudio3D") if _vehicle_body != null else null
	if existing_eng is AudioStreamPlayer3D:
		_engine_player = existing_eng as AudioStreamPlayer3D
	else:
		_engine_player = AudioStreamPlayer3D.new()
		_engine_player.name = "EngineAudio3D"
		add_child(_engine_player)
	_engine_player.unit_size = maxf(9.0, _engine_player.unit_size)
	_engine_player.max_distance = maxf(max_hearing_distance, _engine_player.max_distance)
	_engine_player.volume_db = idle_volume_db
	_engine_player.bus = resolved_bus

	var eng_stream: AudioStream = _engine_player.stream
	if eng_stream == null:
		eng_stream = _try_load_audio([
			AUDIO_DIR + key + "_engine.ogg",
			AUDIO_DIR + key + "_engine.wav",
		])
	if eng_stream != null:
		_enable_loop_if_possible(eng_stream)
		_using_fallback_engine = false
	else:
		eng_stream = _synthesize_engine_loop(profile)
		_using_fallback_engine = true
	_engine_player.stream = eng_stream
	_engine_player.pitch_scale = _base_pitch

	# Stage 3: Reuse ShiftAudio3D directly under the vehicle if placed in scene, else create
	var existing_shift: Node = _vehicle_body.get_node_or_null("ShiftAudio3D") if _vehicle_body != null else null
	if existing_shift is AudioStreamPlayer3D:
		_shift_player = existing_shift as AudioStreamPlayer3D
	else:
		_shift_player = AudioStreamPlayer3D.new()
		_shift_player.name = "ShiftAudio3D"
		add_child(_shift_player)
	_shift_player.unit_size = maxf(8.0, _shift_player.unit_size)
	_shift_player.max_distance = maxf(35.0, _shift_player.max_distance)
	_shift_player.volume_db = shift_volume_db
	_shift_player.bus = resolved_bus

	var shift_stream: AudioStream = _shift_player.stream
	if shift_stream == null:
		var shift_candidates: Array[String] = []
		if _shift_audio_path != "":
			shift_candidates.append(_shift_audio_path)
		shift_candidates.append(AUDIO_DIR + key + "_shift.ogg")
		shift_candidates.append(AUDIO_DIR + key + "_shift.wav")
		shift_candidates.append(AUDIO_DIR + "common_shift.ogg")
		shift_candidates.append(AUDIO_DIR + "common_shift.wav")
		shift_stream = _try_load_audio(shift_candidates)
	if shift_stream != null:
		_disable_loop_if_possible(shift_stream)
		_using_fallback_shift = false
	else:
		shift_stream = _synthesize_shift_sound(profile)
		_using_fallback_shift = true
	_shift_player.stream = shift_stream

	# Stage 4: Crisp exhaust pop/crackle player for high-speed upshifts
	_pop_player = AudioStreamPlayer3D.new()
	_pop_player.name = "ExhaustPopAudio3D"
	_pop_player.unit_size = 11.0
	_pop_player.max_distance = max_hearing_distance
	_pop_player.volume_db = shift_volume_db + 1.5
	_pop_player.bus = resolved_bus
	_pop_player.stream = _synthesize_exhaust_pop(profile)
	add_child(_pop_player)


func _ensure_bus(target_bus: StringName) -> StringName:
	if target_bus == &"" or target_bus == &"Master":
		return &"Master"
	if AudioServer.get_bus_index(target_bus) < 0:
		var idx: int = AudioServer.bus_count
		AudioServer.add_bus(idx)
		AudioServer.set_bus_name(idx, String(target_bus))
		AudioServer.set_bus_send(idx, &"Master")
	return target_bus


func configure_tuning(
	p_idle_rpm: float,
	p_max_rpm: float,
	p_start_pitch: float,
	p_shift_pitch: float,
	p_upshift_rpm: float,
	p_smooth_stop_sec: float = 0.28,
	p_bus_name: StringName = &"Vehicles",
	p_max_distance: float = 65.0
) -> void:
	idle_rpm = p_idle_rpm
	max_rpm = p_max_rpm
	start_pitch_scale = p_start_pitch
	shift_pitch_scale = p_shift_pitch
	upshift_rpm = p_upshift_rpm
	smooth_stop_duration = maxf(0.0, p_smooth_stop_sec)
	max_hearing_distance = maxf(15.0, p_max_distance)
	bus_name = _ensure_bus(p_bus_name)
	for p: AudioStreamPlayer3D in [_start_player, _engine_player, _shift_player, _pop_player]:
		if p != null:
			p.bus = bus_name
			p.max_distance = max_hearing_distance


func _setup_hud() -> void:
	_hud_layer = CanvasLayer.new()
	_hud_layer.name = "GearboxHUD"
	_hud_layer.layer = 11
	add_child(_hud_layer)

	_hud_panel = PanelContainer.new()
	_hud_panel.name = "DigitalCluster"
	_hud_panel.anchor_left = 1.0
	_hud_panel.anchor_right = 1.0
	_hud_panel.anchor_top = 1.0
	_hud_panel.anchor_bottom = 1.0
	_hud_panel.offset_left = -250.0
	_hud_panel.offset_right = -20.0
	_hud_panel.offset_top = -126.0
	_hud_panel.offset_bottom = -18.0
	var style: StyleBoxFlat = StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.05, 0.07, 0.78)
	style.border_color = Color(0.28, 0.72, 1.0, 0.55)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(10)
	_hud_panel.add_theme_stylebox_override("panel", style)
	_hud_panel.visible = false
	_hud_layer.add_child(_hud_panel)

	var vbox: VBoxContainer = VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 4)
	_hud_panel.add_child(vbox)

	var top_row: HBoxContainer = HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 12)
	vbox.add_child(top_row)

	_hud_gear_label = Label.new()
	_hud_gear_label.text = "G1"
	_hud_gear_label.add_theme_font_size_override("font_size", 36)
	_hud_gear_label.add_theme_color_override("font_color", Color(1.0, 0.76, 0.18, 1.0))
	_hud_gear_label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.9))
	_hud_gear_label.add_theme_constant_override("outline_size", 4)
	top_row.add_child(_hud_gear_label)

	_hud_speed_label = Label.new()
	_hud_speed_label.text = "000 KM/H"
	_hud_speed_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hud_speed_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hud_speed_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_hud_speed_label.add_theme_font_size_override("font_size", 28)
	_hud_speed_label.add_theme_color_override("font_color", Color(0.95, 0.99, 1.0, 1.0))
	_hud_speed_label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.9))
	_hud_speed_label.add_theme_constant_override("outline_size", 4)
	top_row.add_child(_hud_speed_label)

	var rpm_bg: ColorRect = ColorRect.new()
	rpm_bg.custom_minimum_size = Vector2(226.0, 10.0)
	rpm_bg.color = Color(0.14, 0.16, 0.20, 0.95)
	vbox.add_child(rpm_bg)

	_hud_rpm_fill = ColorRect.new()
	_hud_rpm_fill.position = Vector2.ZERO
	_hud_rpm_fill.size = Vector2(40.0, 10.0)
	_hud_rpm_fill.color = Color(0.20, 0.92, 0.45, 1.0)
	rpm_bg.add_child(_hud_rpm_fill)

	_hud_meta_label = Label.new()
	_hud_meta_label.text = "AUTO  |  RPM 0%  |  vintage_sedan"
	_hud_meta_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hud_meta_label.add_theme_font_size_override("font_size", 11)
	_hud_meta_label.add_theme_color_override("font_color", Color(0.76, 0.84, 0.94, 0.88))
	vbox.add_child(_hud_meta_label)
	_hud_label = _hud_meta_label


func _try_load_audio(paths: Array[String]) -> AudioStream:
	for path: String in paths:
		if ResourceLoader.exists(path):
			var res: Resource = ResourceLoader.load(path)
			if res is AudioStream:
				return res as AudioStream
	return null


func _enable_loop_if_possible(stream: AudioStream) -> void:
	if stream is AudioStreamWAV:
		var wav: AudioStreamWAV = stream as AudioStreamWAV
		wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
		if wav.loop_end <= wav.loop_begin:
			var bytes_per_frame: int = 2 * (2 if wav.stereo else 1)
			if wav.format == AudioStreamWAV.FORMAT_8_BITS:
				bytes_per_frame = (2 if wav.stereo else 1)
			if wav.format == AudioStreamWAV.FORMAT_IMA_ADPCM or wav.format == AudioStreamWAV.FORMAT_QOA:
				wav.loop_end = int(round(wav.get_length() * float(wav.mix_rate)))
			elif bytes_per_frame > 0 and wav.data.size() >= bytes_per_frame:
				wav.loop_begin = 0
				wav.loop_end = int(wav.data.size() / bytes_per_frame)
	elif stream is AudioStreamOggVorbis:
		var ogg: AudioStreamOggVorbis = stream as AudioStreamOggVorbis
		ogg.loop = true
	elif stream is AudioStreamMP3:
		var mp3: AudioStreamMP3 = stream as AudioStreamMP3
		mp3.loop = true


func _disable_loop_if_possible(stream: AudioStream) -> void:
	if stream is AudioStreamWAV:
		(stream as AudioStreamWAV).loop_mode = AudioStreamWAV.LOOP_DISABLED
	elif stream is AudioStreamOggVorbis:
		(stream as AudioStreamOggVorbis).loop = false
	elif stream is AudioStreamMP3:
		(stream as AudioStreamMP3).loop = false


func _synthesize_engine_loop(p_profile: AudioProfile) -> AudioStreamWAV:
	# Seamless 1-second 16-bit mono loop using integer harmonic cycles for pop-free looping
	var duration_sec: float = 1.0
	var count: int = int(SAMPLE_RATE * duration_sec)
	var data: PackedByteArray = PackedByteArray()
	data.resize(count * 2)

	var base_hz: float = 52.0
	var h2: float = 0.45
	var h3: float = 0.25
	var h4: float = 0.12
	var lfo_hz: float = 4.0
	var lfo_depth: float = 0.15
	var rasp: float = 0.08
	match p_profile:
		AudioProfile.VINTAGE_SEDAN:
			# Warm lower idle rumble, smooth mid-range, subtle exhaust hum
			base_hz = 52.0
			h2 = 0.50
			h3 = 0.24
			h4 = 0.08
			lfo_hz = 3.0
			lfo_depth = 0.18
			rasp = 0.05
		AudioProfile.GT3_FLAT6:
			# Sharp higher-RPM flat-6 boxer rasp
			base_hz = 76.0
			h2 = 0.35
			h3 = 0.42
			h4 = 0.28
			lfo_hz = 6.0
			lfo_depth = 0.12
			rasp = 0.18
		AudioProfile.TURBO_INLINE6:
			# Smooth inline-6 growl + subtle high-pitch turbo whistle harmonic
			base_hz = 64.0
			h2 = 0.38
			h3 = 0.44
			h4 = 0.18
			lfo_hz = 5.0
			lfo_depth = 0.14
			rasp = 0.11
		AudioProfile.UTILITY_DIESEL:
			# Deep chugging utility diesel rumble (sits cleanly under ambulance siren)
			base_hz = 42.0
			h2 = 0.55
			h3 = 0.30
			h4 = 0.14
			lfo_hz = 7.0
			lfo_depth = 0.28
			rasp = 0.14
		AudioProfile.COMPACT_HATCH:
			# Light buzzy 4-cyl commuter
			base_hz = 68.0
			h2 = 0.48
			h3 = 0.22
			h4 = 0.16
			lfo_hz = 4.0
			lfo_depth = 0.15
			rasp = 0.09
		AudioProfile.SUPER_BIKE:
			# High-revving inline-4 sportbike screamer
			base_hz = 112.0
			h2 = 0.34
			h3 = 0.48
			h4 = 0.30
			lfo_hz = 8.0
			lfo_depth = 0.10
			rasp = 0.16

	var seed_val: int = 1337 + int(p_profile) * 97
	for i: int in range(count):
		var t: float = float(i) / float(SAMPLE_RATE)
		var ph: float = TAU * base_hz * t
		var sig: float = sin(ph)
		sig += h2 * sin(ph * 2.0)
		sig += h3 * sin(ph * 3.0)
		sig += h4 * sin(ph * 4.0)
		if p_profile == AudioProfile.TURBO_INLINE6:
			sig += 0.09 * sin(TAU * 920.0 * t)
		elif p_profile == AudioProfile.GT3_FLAT6:
			sig += 0.14 * sin(ph * 6.0)
		elif p_profile == AudioProfile.SUPER_BIKE:
			sig += 0.16 * sin(ph * 5.0) + 0.08 * sin(ph * 8.0)
		# Gentle cyclic firing pulse
		var pulse: float = 1.0 - lfo_depth + lfo_depth * (0.5 + 0.5 * sin(TAU * lfo_hz * t))
		seed_val = (seed_val * 1103515245 + 12345) & 0x7fffffff
		var noise: float = (float(seed_val) / float(0x7fffffff) * 2.0 - 1.0) * rasp
		var sample_f: float = clampf((sig * 0.44 * pulse) + noise, -0.95, 0.95)
		var sample_i: int = int(sample_f * 32767.0)
		data[i * 2] = sample_i & 0xFF
		data[i * 2 + 1] = (sample_i >> 8) & 0xFF

	var wav: AudioStreamWAV = AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SAMPLE_RATE
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = count
	wav.data = data
	return wav


func _synthesize_shift_sound(p_profile: AudioProfile) -> AudioStreamWAV:
	# Tactile two-stage mechanical "khachak-khachak" gear-shift AudioStreamWAV (300 ms)
	var duration_sec: float = 0.30
	var count: int = int(SAMPLE_RATE * duration_sec)
	var data: PackedByteArray = PackedByteArray()
	data.resize(count * 2)

	var snap1_hz: float = 1950.0
	var clunk1_hz: float = 210.0
	var snap2_hz: float = 1680.0
	var clunk2_hz: float = 155.0
	if p_profile == AudioProfile.GT3_FLAT6:
		snap1_hz = 2250.0
		clunk1_hz = 260.0
		snap2_hz = 1980.0
		clunk2_hz = 190.0
	elif p_profile == AudioProfile.TURBO_INLINE6:
		snap1_hz = 2100.0
		clunk1_hz = 235.0
		snap2_hz = 1820.0
		clunk2_hz = 175.0
	elif p_profile == AudioProfile.UTILITY_DIESEL:
		snap1_hz = 1520.0
		clunk1_hz = 165.0
		snap2_hz = 1320.0
		clunk2_hz = 128.0
	elif p_profile == AudioProfile.SUPER_BIKE:
		snap1_hz = 2550.0
		clunk1_hz = 310.0
		snap2_hz = 2300.0
		clunk2_hz = 240.0

	var seed_val: int = 96123 + int(p_profile) * 71
	for i: int in range(count):
		var t: float = float(i) / float(SAMPLE_RATE)
		var sig: float = 0.0
		if t < 0.135:
			var snap1: float = exp(-t * 95.0) * (0.55 * sin(TAU * snap1_hz * t) + 0.38 * sin(TAU * 820.0 * t))
			seed_val = (seed_val * 1103515245 + 12345) & 0x7fffffff
			var n1: float = (float(seed_val) / float(0x7fffffff) * 2.0 - 1.0) * exp(-t * 110.0) * 0.42
			sig += snap1 + n1
			if t >= 0.048:
				var ct1: float = t - 0.048
				var clunk1: float = exp(-ct1 * 46.0) * (0.62 * sin(TAU * clunk1_hz * ct1) + 0.28 * sin(TAU * 445.0 * ct1))
				seed_val = (seed_val * 1103515245 + 12345) & 0x7fffffff
				var cn1: float = (float(seed_val) / float(0x7fffffff) * 2.0 - 1.0) * exp(-ct1 * 70.0) * 0.26
				sig += clunk1 + cn1
		if t >= 0.160:
			var lt2: float = t - 0.160
			var snap2: float = exp(-lt2 * 85.0) * (0.50 * sin(TAU * snap2_hz * lt2) + 0.42 * sin(TAU * 690.0 * lt2))
			seed_val = (seed_val * 1103515245 + 12345) & 0x7fffffff
			var n2: float = (float(seed_val) / float(0x7fffffff) * 2.0 - 1.0) * exp(-lt2 * 100.0) * 0.40
			sig += snap2 + n2
			if t >= 0.205:
				var ct2: float = t - 0.205
				var clunk2: float = exp(-ct2 * 38.0) * (0.72 * sin(TAU * clunk2_hz * ct2) + 0.32 * sin(TAU * 330.0 * ct2))
				seed_val = (seed_val * 1103515245 + 12345) & 0x7fffffff
				var cn2: float = (float(seed_val) / float(0x7fffffff) * 2.0 - 1.0) * exp(-ct2 * 60.0) * 0.24
				sig += clunk2 + cn2
		if t > duration_sec - 0.012:
			sig *= (duration_sec - t) / 0.012
		var sample_f: float = clampf(sig * 0.85, -0.92, 0.92)
		var sample_i: int = int(sample_f * 32767.0)
		data[i * 2] = sample_i & 0xFF
		data[i * 2 + 1] = (sample_i >> 8) & 0xFF

	var wav: AudioStreamWAV = AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SAMPLE_RATE
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
	wav.data = data
	return wav


func _synthesize_exhaust_pop(p_profile: AudioProfile) -> AudioStreamWAV:
	# Short aggressive exhaust backfire pop + twin crackle (0.28s)
	var duration_sec: float = 0.28
	var count: int = int(SAMPLE_RATE * duration_sec)
	var data: PackedByteArray = PackedByteArray()
	data.resize(count * 2)
	var seed_val: int = 7711 + int(p_profile) * 31
	for i: int in range(count):
		var t: float = float(i) / float(SAMPLE_RATE)
		var sig: float = 0.0
		# Main pop bang at 0.00s
		var bang1: float = exp(-t * 36.0) * sin(TAU * 135.0 * t * (1.0 - t * 1.1))
		seed_val = (seed_val * 1103515245 + 12345) & 0x7fffffff
		var noise1: float = (float(seed_val) / float(0x7fffffff) * 2.0 - 1.0) * exp(-t * 52.0) * 0.65
		sig += bang1 * 0.85 + noise1
		# Secondary crackle pop at 0.105s
		if t >= 0.105:
			var ct: float = t - 0.105
			var bang2: float = exp(-ct * 44.0) * sin(TAU * 168.0 * ct)
			seed_val = (seed_val * 1103515245 + 12345) & 0x7fffffff
			var noise2: float = (float(seed_val) / float(0x7fffffff) * 2.0 - 1.0) * exp(-ct * 60.0) * 0.55
			sig += bang2 * 0.68 + noise2
		var sample_f: float = clampf(sig * 0.82, -0.95, 0.95)
		var sample_i: int = int(sample_f * 32767.0)
		data[i * 2] = sample_i & 0xFF
		data[i * 2 + 1] = (sample_i >> 8) & 0xFF

	var wav: AudioStreamWAV = AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SAMPLE_RATE
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
	wav.data = data
	return wav


func set_occupied(occupied: bool) -> void:
	if occupied == _is_occupied:
		return
	_is_occupied = occupied
	_stopping_fade_left = 0.0
	var car_name: String = _vehicle_body.name if _vehicle_body != null else "Vehicle"
	if _hud_panel != null:
		_hud_panel.visible = occupied
	if occupied:
		# Always force Gear 1 on enter/start with clean zeroed hold timer
		current_gear = 1
		_last_printed_gear = 1
		_rpm_ratio = 0.15
		_shift_timer = 0.5
		_gear_hold_timer = 0.0
		_jolt_timer = 0.0
		_active_shift_brake = 0.0
		_pending_pitch_impulse = 0.0
		if _using_start_clip and _start_player != null and _start_player.stream != null:
			_starting_stage = true
			_start_elapsed = 0.0
			_loop_fade_t = 0.0
			_start_player.volume_db = start_volume_db
			_start_player.pitch_scale = start_pitch_scale
			_start_player.play(0.0)
			print("[AUDIO] %s playing: " % car_name, _start_player.stream.resource_path)
			if _engine_player != null and _engine_player.playing:
				_engine_player.stop()
		else:
			_starting_stage = false
			_loop_fade_t = 1.0
			if _engine_player != null and _engine_player.stream != null and not _engine_player.playing:
				_engine_player.volume_db = idle_volume_db
				_engine_player.play()
				print("[AUDIO] %s playing: " % car_name, _engine_player.stream.resource_path)
		engine_state_changed.emit(true)
	else:
		_starting_stage = false
		_start_elapsed = 0.0
		_loop_fade_t = 0.0
		if _start_player != null and _start_player.playing:
			_start_player.stop()
		if smooth_stop_duration > 0.0 and _engine_player != null and _engine_player.playing:
			_stopping_fade_left = smooth_stop_duration
			_stop_start_vol_db = _engine_player.volume_db
		elif _engine_player != null and _engine_player.playing:
			_engine_player.stop()
		engine_state_changed.emit(false)


func _on_start_finished() -> void:
	if not _is_occupied or not _starting_stage:
		return
	_begin_engine_loop()


func _begin_engine_loop() -> void:
	_starting_stage = false
	_loop_fade_t = 0.0
	if _engine_player != null and _engine_player.stream != null and not _engine_player.playing:
		_engine_player.volume_db = idle_volume_db - 18.0
		_engine_player.pitch_scale = _base_pitch
		_engine_player.play()
		var car_name: String = _vehicle_body.name if _vehicle_body != null else "Vehicle"
		print("[AUDIO] %s playing: " % car_name, _engine_player.stream.resource_path)


func _process(delta: float) -> void:
	if not _is_occupied:
		if _stopping_fade_left > 0.0 and _engine_player != null:
			_stopping_fade_left = maxf(0.0, _stopping_fade_left - delta)
			var t: float = 1.0 - (_stopping_fade_left / maxf(0.05, smooth_stop_duration))
			_engine_player.volume_db = lerpf(_stop_start_vol_db, -48.0, t)
			_engine_player.pitch_scale = lerpf(_engine_player.pitch_scale, _base_pitch * 0.65, minf(1.0, 5.0 * delta))
			if _stopping_fade_left <= 0.0 and _engine_player.playing:
				_engine_player.stop()
		return
	if _starting_stage:
		_start_elapsed += delta
		var limit_sec: float = start_end_sec
		if limit_sec > 0.0 and _start_player != null:
			var play_pos: float = _start_player.get_playback_position()
			var cur_pos: float = maxf(play_pos, _start_elapsed)
			var fade_start: float = maxf(0.1, limit_sec - start_fade_out_sec)
			if cur_pos >= fade_start:
				var fade_t: float = clampf((cur_pos - fade_start) / maxf(0.05, start_fade_out_sec), 0.0, 1.0)
				_start_player.volume_db = lerpf(start_volume_db, -42.0, fade_t)
				if _engine_player != null and _engine_player.stream != null and not _engine_player.playing:
					_engine_player.volume_db = idle_volume_db - 18.0
					_engine_player.pitch_scale = _base_pitch
					_engine_player.play()
					var car_name: String = _vehicle_body.name if _vehicle_body != null else "Vehicle"
					print("[AUDIO] %s playing: " % car_name, _engine_player.stream.resource_path)
				_loop_fade_t = fade_t
			if cur_pos >= limit_sec:
				if _start_player.playing:
					_start_player.stop()
				_starting_stage = false
				_loop_fade_t = maxf(_loop_fade_t, 0.75)
		elif _start_player == null or not _start_player.playing:
			_begin_engine_loop()
	elif _loop_fade_t < 1.0:
		_loop_fade_t = minf(1.0, _loop_fade_t + delta / maxf(0.05, loop_fade_in_sec))


func handle_manual_shift_input(event: InputEvent) -> bool:
	if not _is_occupied or not (event is InputEventKey):
		return false
	var key_ev: InputEventKey = event as InputEventKey
	if not key_ev.pressed or key_ev.echo:
		return false
	if key_ev.keycode == KEY_M:
		auto_transmission = not auto_transmission
		return true
	if key_ev.keycode == KEY_Q:
		_request_shift(current_gear - 1)
		return true
	if key_ev.keycode == KEY_X:
		_request_shift(current_gear + 1)
		return true
	return false


func _get_gear_max_speed_kmh(gear: int, is_boost: bool) -> float:
	if gear <= -1:
		return max_reverse_speed_kmh
	var g: int = clampi(gear, 1, gear_count)
	var boost_scale: float = (boost_top_speed_kmh / maxf(1.0, max_top_speed_kmh)) if is_boost else 1.0
	if not gear_upshift_speeds_kmh.is_empty() and g - 1 < gear_upshift_speeds_kmh.size():
		return gear_upshift_speeds_kmh[g - 1] * boost_scale
	var cap: float = boost_top_speed_kmh if is_boost else max_top_speed_kmh
	var band_frac: float = float(g) / float(maxi(1, gear_count))
	return cap * lerpf(0.22, 1.0, band_frac * band_frac * 0.45 + band_frac * 0.55)


func _get_min_hold_for_gear(gear: int) -> float:
	var idx: int = clampi(gear - 1, 0, maxi(0, gear_min_hold_times_sec.size() - 1))
	if not gear_min_hold_times_sec.is_empty() and idx < gear_min_hold_times_sec.size():
		return maxf(0.3, gear_min_hold_times_sec[idx])
	return shift_cooldown


func _request_shift(new_gear: int) -> void:
	# Strictly shift one gear at a time (never jump 1 -> 5!)
	var step_dir: int = 1 if new_gear > current_gear else -1
	var prev_gear: int = current_gear
	var clamped: int = clampi(current_gear + step_dir, 1, gear_count)
	if clamped == current_gear or _shift_timer > 0.0:
		return
	var held_sec: float = _gear_hold_timer
	_jolt_dir = step_dir
	current_gear = clamped
	_shift_timer = maxf(0.45, shift_cooldown * 0.55)
	_gear_hold_timer = 0.0
	_jolt_timer = shift_jolt_duration
	# Subtle clamped pitch impulse (slight nose-dip on upshift, light blip on downshift)
	_pending_pitch_impulse = -shift_pitch_jolt_strength if _jolt_dir > 0 else shift_pitch_jolt_strength * 0.50
	_pending_shift_shake = 1.0 if _jolt_dir > 0 else 0.55
	if _jolt_dir > 0:
		_rpm_ratio = maxf(0.28, _rpm_ratio - 0.42)
	else:
		_rpm_ratio = minf(0.90, _rpm_ratio + 0.24)
	if _shift_player != null and _shift_player.stream != null:
		_shift_player.pitch_scale = shift_pitch_scale * (1.0 if _jolt_dir > 0 else 0.90)
		_shift_player.play()
	if _pop_player != null and _pop_player.stream != null and _jolt_dir > 0:
		_pop_player.pitch_scale = (0.92 + float(current_gear) * 0.04) * (1.22 if profile == AudioProfile.SUPER_BIKE else 1.0)
		_pop_player.play()
	if current_gear != _last_printed_gear:
		_last_printed_gear = current_gear
		print("[GEAR] G%d->G%d (hold=%.1fs, jolt)" % [prev_gear, current_gear, held_sec])
	gear_changed.emit(prev_gear, current_gear)


func consume_shift_pitch_impulse() -> float:
	var imp: float = _pending_pitch_impulse
	_pending_pitch_impulse = 0.0
	return imp


func consume_shift_shake() -> float:
	var sh: float = _pending_shift_shake
	_pending_shift_shake = 0.0
	return sh


func get_shift_brake_force() -> float:
	return _active_shift_brake


func update_transmission(
	forward_speed_mps: float,
	throttle: float,
	is_boost: bool,
	delta: float
) -> float:
	var speed_kmh: float = absf(forward_speed_mps) * 3.6
	_shift_timer = maxf(0.0, _shift_timer - delta)
	_jolt_timer = maxf(0.0, _jolt_timer - delta)
	_active_shift_brake = 0.0

	var reversing: bool = (forward_speed_mps < -1.2) or (throttle < -0.1 and forward_speed_mps <= 1.5)
	if reversing:
		current_gear = -1
		_gear_hold_timer = 0.0
		var rev_norm: float = clampf(speed_kmh / maxf(1.0, max_reverse_speed_kmh), 0.0, 1.0)
		var target_rev_rpm: float = lerpf(0.18, 0.72, rev_norm) + absf(throttle) * 0.14
		_rpm_ratio = lerpf(_rpm_ratio, clampf(target_rev_rpm, 0.14, 0.96), minf(1.0, _rev_response * delta))
		_update_engine_audio(absf(throttle), delta)
		_update_hud(speed_kmh)
		return reverse_ratio

	if current_gear < 1:
		current_gear = 1
		_gear_hold_timer = 0.0

	# Track active throttle hold time in the current gear (pauses on coast, decays gently on brake)
	if throttle > 0.20 and forward_speed_mps > 0.5:
		_gear_hold_timer += delta
	elif throttle < -0.10:
		_gear_hold_timer = maxf(0.0, _gear_hold_timer - delta * 2.5)

	var gear_top: float = _get_gear_max_speed_kmh(current_gear, is_boost)
	var prev_top: float = 0.0 if current_gear <= 1 else _get_gear_max_speed_kmh(current_gear - 1, is_boost)
	var gear_span: float = maxf(6.0, gear_top - prev_top * 0.45)
	var target_rpm: float = 0.15 + clampf((speed_kmh - prev_top * 0.45) / gear_span, 0.0, 0.92)
	if absf(throttle) > 0.05:
		target_rpm += 0.08 * throttle
	else:
		target_rpm = maxf(0.14, target_rpm * 0.80)
	_rpm_ratio = lerpf(_rpm_ratio, clampf(target_rpm, 0.14, 1.0), minf(1.0, _rev_response * delta))

	var min_hold: float = _get_min_hold_for_gear(current_gear)
	if auto_transmission and _shift_timer <= 0.0:
		if current_gear < gear_count and _gear_hold_timer >= min_hold and speed_kmh >= gear_top * 0.88 and _rpm_ratio >= upshift_rpm and throttle > 0.20:
			_request_shift(current_gear + 1)
		elif current_gear > 1 and speed_kmh < prev_top * 0.68:
			_request_shift(current_gear - 1)

	# Compute gear torque multiplier: Gear 1 sluggish crawl -> Gear 5 strong cruise
	var g_idx: int = clampi(current_gear - 1, 0, gear_ratios.size() - 1)
	var mult: float = gear_ratios[g_idx] if not gear_ratios.is_empty() else 1.0

	# Shift brake-jolt: brief damped braking + torque cut, then smooth re-engage pulse
	if _jolt_timer > 0.0:
		var prog: float = 1.0 - (_jolt_timer / maxf(0.01, shift_jolt_duration))
		if prog < 0.46:
			var dip_t: float = sin((prog / 0.46) * PI)
			mult *= lerpf(1.0, maxf(0.0, 1.0 - shift_jolt_strength * 1.65), dip_t)
			if shift_brake_jolt_force > 0.0:
				_active_shift_brake = clampf(shift_brake_jolt_force * dip_t * (1.0 if _jolt_dir > 0 else 0.55), 0.0, 32.0)
		else:
			var kick: float = 1.0 + shift_jolt_strength * 0.26 * sin(((prog - 0.46) / 0.54) * PI)
			mult *= kick

	_update_engine_audio(maxf(0.0, throttle), delta)
	_update_hud(speed_kmh)
	return mult


func _update_engine_audio(load_val: float, delta: float) -> void:
	if _engine_player == null or not _is_occupied:
		return
	if _starting_stage and _loop_fade_t <= 0.01:
		return
	if not _engine_player.playing:
		_engine_player.play()
	var target_pitch: float = lerpf(_base_pitch, _max_pitch, _rpm_ratio)
	_engine_player.pitch_scale = lerpf(_engine_player.pitch_scale, target_pitch, minf(1.0, 12.0 * delta))
	var base_target_vol: float = lerpf(idle_volume_db, engine_volume_db, clampf(_rpm_ratio * 0.75 + load_val * 0.45, 0.0, 1.0))
	var target_vol: float = lerpf(idle_volume_db - 18.0, base_target_vol, clampf(_loop_fade_t, 0.0, 1.0))
	_engine_player.volume_db = lerpf(_engine_player.volume_db, target_vol, minf(1.0, 9.0 * delta))


func _update_hud(speed_kmh: float) -> void:
	if not _is_occupied or _hud_panel == null:
		return
	var mode_str: String = "AUTO" if auto_transmission else "MAN"
	var rpm_pct: int = int(round(_rpm_ratio * 100.0))
	var spd_int: int = int(round(speed_kmh))
	if _hud_gear_label != null:
		_hud_gear_label.text = "G%s" % get_gear_label()
		if _rpm_ratio >= 0.85:
			_hud_gear_label.add_theme_color_override("font_color", Color(1.0, 0.28, 0.22, 1.0))
		else:
			_hud_gear_label.add_theme_color_override("font_color", Color(1.0, 0.78, 0.18, 1.0))
	if _hud_speed_label != null:
		_hud_speed_label.text = "%03d KM/H" % spd_int
	if _hud_rpm_fill != null:
		_hud_rpm_fill.size.x = clampf(_rpm_ratio * 226.0, 4.0, 226.0)
		if _rpm_ratio >= 0.85:
			_hud_rpm_fill.color = Color(1.0, 0.24, 0.18, 1.0)
		elif _rpm_ratio >= 0.62:
			_hud_rpm_fill.color = Color(1.0, 0.74, 0.16, 1.0)
		else:
			_hud_rpm_fill.color = Color(0.20, 0.92, 0.45, 1.0)
	if _hud_meta_label != null:
		_hud_meta_label.text = "%s  |  RPM %d%%  |  %s" % [mode_str, rpm_pct, get_profile_key()]


func get_active_top_speed_kmh(is_boost: bool) -> float:
	return boost_top_speed_kmh if is_boost else max_top_speed_kmh


func get_gear_label() -> String:
	if current_gear <= -1:
		return "R"
	return str(current_gear)


func get_rpm_ratio() -> float:
	return _rpm_ratio


func get_rpm_value() -> float:
	return lerpf(idle_rpm, max_rpm, clampf(_rpm_ratio, 0.0, 1.0))


func get_profile_key() -> String:
	return String(PROFILE_KEYS.get(profile, "vintage_sedan"))


func get_profile_label() -> String:
	return String(PROFILE_LABELS.get(profile, "Vintage Warm Sedan"))


func get_debug_readout() -> String:
	return "gear=%s rpm=%.2f profile=%s" % [get_gear_label(), _rpm_ratio, get_profile_key()]
