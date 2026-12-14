extends Control

const SETTINGS_PATH = "user://audio_settings.cfg"

@onready var microphone_device: OptionButton = $Scroll/Margin/Content/MicrophoneDevice
@onready var speaker_device: OptionButton = $Scroll/Margin/Content/SpeakerDevice
@onready var microphone_volume: HSlider = $Scroll/Margin/Content/MicrophoneVolume
@onready var speaker_volume: HSlider = $Scroll/Margin/Content/SpeakerVolume
@onready var microphone_value: Label = $Scroll/Margin/Content/MicrophoneVolumeHeader/Value
@onready var speaker_value: Label = $Scroll/Margin/Content/SpeakerVolumeHeader/Value
@onready var status: Label = $Scroll/Margin/Content/Status
@onready var player: AudioStreamPlayer = $MicrophonePlayer

var microphone_bus: int
var selected_microphone: String = "Default"
var selected_speaker: String = "Default"
var settings := ConfigFile.new()
var loading_settings := true
var microphone_selection_generation := 0
var speaker_selection_generation := 0


func _ready() -> void:
	AudioServer.add_bus()
	microphone_bus = AudioServer.bus_count - 1
	AudioServer.set_bus_name(microphone_bus, "Microphone")
	player.bus = AudioServer.get_bus_name(microphone_bus)
	player.stream = AudioStreamMicrophone.new()
	settings.load(SETTINGS_PATH)
	var saved_microphone = str(settings.get_value("audio", "microphone_device", "Default"))
	var saved_speaker = str(settings.get_value("audio", "speaker_device", "Default"))
	if AudioServer.get_input_device_list().has(saved_microphone):
		selected_microphone = saved_microphone
	if AudioServer.get_output_device_list().has(saved_speaker):
		selected_speaker = saved_speaker
	_refresh_microphones()
	_refresh_speakers()
	microphone_device.get_popup().about_to_popup.connect(_refresh_microphones)
	speaker_device.get_popup().about_to_popup.connect(_refresh_speakers)
	microphone_volume.set_value_no_signal(float(settings.get_value("audio", "microphone_volume", 70.0)))
	speaker_volume.set_value_no_signal(float(settings.get_value("audio", "speaker_volume", 70.0)))
	_on_microphone_volume_changed(microphone_volume.value)
	_on_speaker_volume_changed(speaker_volume.value)
	loading_settings = false
	if not _uses_pulse_workaround():
		AudioServer.input_device = selected_microphone
		AudioServer.output_device = selected_speaker
	player.play()
	if _uses_pulse_workaround():
		_restore_pulse_devices(selected_microphone, selected_speaker)


func _uses_pulse_workaround() -> bool:
	var version = Engine.get_version_info()
	return AudioServer.get_driver_name() == "PulseAudio" and version.major == 4 and version.minor == 8


func _restore_pulse_devices(microphone: String, speaker: String) -> void:
	var microphone_generation = microphone_selection_generation
	var speaker_generation = speaker_selection_generation
	for attempt in range(10):
		await get_tree().create_timer(0.2).timeout
		if microphone_generation != microphone_selection_generation:
			break
		if _move_pulse_input(microphone):
			break
		if attempt == 9 and microphone != "Default":
			selected_microphone = "Default"
			_refresh_microphones()
			status.text = "Could not restore microphone. Please select it again."
	if speaker_generation == speaker_selection_generation:
		AudioServer.output_device = speaker


func _save_setting(key: String, value: Variant) -> void:
	if loading_settings:
		return
	settings.set_value("audio", key, value)
	var error = settings.save(SETTINGS_PATH)
	if error != OK:
		push_warning("Could not save audio settings: " + error_string(error))


func _fill_devices(menu: OptionButton, devices: PackedStringArray, current: String, kind: String) -> void:
	var descriptions = _device_descriptions(kind)
	menu.clear()
	menu.add_item("Default")
	menu.set_item_metadata(0, "Default")
	for device in devices:
		if device != "Default":
			var description: String = descriptions.get(device, device)
			var label = _fit_device_label(menu, description)
			menu.add_item(label)
			menu.set_item_metadata(menu.item_count - 1, device)
			menu.get_popup().set_item_tooltip(menu.item_count - 1, description)
	for index in range(menu.item_count):
		if menu.get_item_metadata(index) == current:
			menu.select(index)
			return
	menu.select(0)


func _device_descriptions(kind: String) -> Dictionary:
	var descriptions = {}
	if AudioServer.get_driver_name() != "PulseAudio":
		return descriptions
	var output: Array = []
	if OS.execute("pactl", ["--format=json", "list", kind], output, true) != 0:
		return descriptions
	var devices = JSON.parse_string(output[0])
	if devices is Array:
		for device in devices:
			descriptions[device.get("name", "")] = device.get("description", device.get("name", ""))
	return descriptions


func _fit_device_label(menu: OptionButton, label: String) -> String:
	var popup = menu.get_popup()
	var font = popup.get_theme_font("font")
	var font_size = popup.get_theme_font_size("font_size")
	var max_width = maxf(120.0, get_viewport_rect().size.x - 240.0)
	var result = label
	while result.length() > 1 and font.get_string_size(result, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x > max_width:
		result = result.substr(0, result.length() - 1)
	if result != label:
		result = result.substr(0, maxi(0, result.length() - 3)) + "..."
	return result


func _refresh_microphones() -> void:
	_fill_devices(microphone_device, AudioServer.get_input_device_list(), selected_microphone, "sources")


func _refresh_speakers() -> void:
	_fill_devices(speaker_device, AudioServer.get_output_device_list(), selected_speaker, "sinks")


func _on_microphone_device_selected(index: int) -> void:
	microphone_selection_generation += 1
	var device: String = microphone_device.get_item_metadata(index)
	if _uses_pulse_workaround():
		if not _move_pulse_input(device):
			status.text = "Could not change microphone. Please try again."
			_refresh_microphones()
			return
	else:
		AudioServer.input_device = device
	selected_microphone = device
	_save_setting("microphone_device", device)
	status.text = "Keep the microphone away from the speaker to avoid feedback."


func _move_pulse_input(device: String) -> bool:
	var output: Array = []
	if OS.execute("pactl", ["--format=json", "list", "source-outputs"], output, true) != 0:
		return false
	var streams = JSON.parse_string(output[0])
	if not streams is Array:
		return false
	for stream in streams:
		var properties: Dictionary = stream.get("properties", {})
		if str(properties.get("application.process.id", "")) == str(OS.get_process_id()):
			var source = "@DEFAULT_SOURCE@" if device == "Default" else device
			return OS.execute("pactl", ["move-source-output", str(stream["index"]), source], [], true) == 0
	return false


func _on_speaker_device_selected(index: int) -> void:
	speaker_selection_generation += 1
	selected_speaker = speaker_device.get_item_metadata(index)
	AudioServer.output_device = selected_speaker
	_save_setting("speaker_device", selected_speaker)


func _on_microphone_volume_changed(value: float) -> void:
	AudioServer.set_bus_volume_db(microphone_bus, linear_to_db(value / 100.0))
	microphone_value.text = "%d%%" % int(value)
	_save_setting("microphone_volume", value)


func _on_speaker_volume_changed(value: float) -> void:
	AudioServer.set_bus_volume_db(AudioServer.get_bus_index("Master"), linear_to_db(value / 100.0))
	speaker_value.text = "%d%%" % int(value)
	_save_setting("speaker_volume", value)