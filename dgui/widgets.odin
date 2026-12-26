package darkwings_dgui

// Widgets: thin procedures over nodes + interaction. Immediate-style calls
// (`if ui_button(...)`), state kept by id in the UI. Each widget declares a
// handful of nodes and reads its interaction from the previous layout; no
// widget allocates or keeps pointers to host data after it returns.
//
// Colors come from ui_context.theme (the host replaces it to restyle every widget).
// Color pickers edit sRGB-encoded [0, 1] floats (what users type and see);
// the host converts to linear where the renderer needs it.

import "base:runtime"
import "core:strconv"

// =============================================================================
// Theme
// =============================================================================

Ui_Theme :: struct {
	font:           Ui_Font,
	font_bold:      Ui_Font,
	row_height:     f32,
	radius:         f32, // corner radius of buttons, fields and boxes (popups: + 1)
	label_width:    f32, // property label column
	indent:         f32, // tree depth step
	text:           Ui_Color,
	text_dim:       Ui_Color,
	text_muted:     Ui_Color,
	text_bright:    Ui_Color,
	field:          Ui_Color,
	field_hover:    Ui_Color,
	field_active:   Ui_Color,
	button:         Ui_Color,
	button_hover:   Ui_Color,
	button_active:  Ui_Color,
	accent:         Ui_Color,
	accent_hover:   Ui_Color,
	accent_text:    Ui_Color, // foreground on top of accent
	accent_secondary: Ui_Color,
	selection:      Ui_Color,
	hover:          Ui_Color,
	header:         Ui_Color,
	header_hover:   Ui_Color,
	separator:      Ui_Color,
	focus_border:   Ui_Color,
	splitter_hover: Ui_Color,
	popup:          Ui_Color,
	popup_border:   Ui_Color,
	panel:          Ui_Color, // dock window background
	tab_bar:        Ui_Color, // dock tab bars
	text_selection: Ui_Color,
	row_stripe:     Ui_Color, // every other row of a list (translucent: darkens any background)
	backdrop:       Ui_Color, // dims what is behind a modal dialog (translucent)
	axis:           [4]Ui_Color, // X / R, Y / G, Z / B, W / A tags
	error:          Ui_Color,    // error badges and outlines (graph nodes)
	shadow:         Ui_Color,    // drop shadow under popups, windows and tooltips (alpha 0 = none)
	shadow_blur:    f32,         // shadow softness in pixels, spread on every side
	shadow_offset:  f32,         // shadow drop below the surface in pixels
	// Host icons replacing the drawn triangles (0 = keep the triangles).
	icon_chevron_right: Ui_Icon,
	icon_chevron_down:  Ui_Icon,
	icon_sort_up:       Ui_Icon,
	icon_sort_down:     Ui_Icon,
	icon_error:         Ui_Icon, // graph node error badge (0 = a plain dot)
}

// Smoked Peat & Pale Lichen theme: peat-basalt and wet moss-slate stepped by
// luminance (sunken < frame < panel < elevated), pale lichen typography, dusty
// cobalt primary accent and oxidized bronze secondary accent. Contrast
// (WCAG 2.1): text ~10.5:1 and dim text ~6.2:1 on panels, accent_text on
// accent ~4.8:1. The editor overrides fonts and icons, not these colors.
UI_THEME_DEFAULT :: Ui_Theme{
	font = 0, font_bold = 0, row_height = 22, radius = 4, label_width = 92, indent = 14,
	text = {225, 232, 228, 255}, text_dim = {154, 168, 162, 255}, text_muted = {99, 114, 107, 255}, text_bright = {236, 242, 238, 255},
	field = {15, 18, 17, 255}, field_hover = {22, 26, 25, 255}, field_active = {11, 14, 13, 255},
	button = {43, 51, 48, 255}, button_hover = {55, 65, 61, 255}, button_active = {33, 39, 37, 255},
	accent = {91, 130, 150, 255}, accent_hover = {115, 155, 176, 255}, accent_text = {15, 18, 17, 255},
	accent_secondary = {156, 127, 78, 255},
	selection = {35, 51, 60, 255}, hover = {43, 51, 48, 255},
	header = {39, 46, 43, 255}, header_hover = {47, 55, 52, 255},
	separator = {43, 51, 48, 255}, focus_border = {75, 87, 82, 255}, splitter_hover = {96, 124, 140, 255},
	popup = {39, 46, 43, 255}, popup_border = {56, 66, 62, 255},
	panel = {30, 35, 33, 255}, tab_bar = {20, 24, 22, 255},
	text_selection = {91, 130, 150, 96},
	row_stripe = {8, 10, 9, 44},
	backdrop = {8, 10, 9, 150},
	axis = {{173, 87, 80, 255}, {100, 140, 107, 255}, {91, 130, 150, 255}, {154, 168, 162, 255}},
	error = {173, 87, 80, 255},
	shadow = {8, 10, 9, 145}, shadow_blur = 24, shadow_offset = 8,
}

// =============================================================================
// Basics
// =============================================================================

// Modal dialogs: declare ui_modal_backdrop over `area` (it dims it and
// swallows its clicks), then the dialog window at UI_Z_MAX. ui_modal_keys
// gives the dialog's keyboard: Enter = its default button, Escape = cancel.
UI_MODAL_BACKDROP_Z :: UI_Z_MAX - 1

ui_modal_backdrop :: proc "contextless" (ui_context: ^Ui_Context, key: string, area: Ui_Rect) {
	ui_leaf(ui_context, {key = key, flags = {.Window, .Clickable}, z = UI_MODAL_BACKDROP_Z, offset = {area.x, area.y},
	                     size_mode = {.Fixed, .Fixed}, size = {area.w, area.h}, color = ui_context.theme.backdrop})
}

// Neither key counts while a text field edits (Enter commits it, Escape
// cancels it) or when this frame's Escape closed a popup.
ui_modal_keys :: proc "contextless" (ui_context: ^Ui_Context) -> (accept, cancel: bool) {
	interaction_state := &ui_context.interaction
	keys := interaction_state.input.keys_pressed
	editing := interaction_state.edit_id != UI_ID_NONE || interaction_state.edit_commit_id != UI_ID_NONE

	accept = .Enter in keys && !editing
	cancel = .Escape in keys && !interaction_state.escape_used

	return
}

ui_label :: proc "contextless" (ui_context: ^Ui_Context, text: string, dim := false, icon: Ui_Icon = 0, icon_color: Ui_Color = {}) -> Ui_Node {
	theme := &ui_context.theme
	return ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, padding = 2, text = text,
	                     font = theme.font, text_color = theme.text_dim if dim else theme.text, icon = icon, icon_color = icon_color})
}

// Paragraph broken into lines at spaces so it fits the parent's width
// (measured on the previous frame: the first frame shows one line). A word
// wider than the whole width keeps its own line and is clipped. `align`
// .Center suits empty states and dialogs.
ui_label_wrapped :: proc "contextless" (ui_context: ^Ui_Context, key: string, text: string, key_index: u64 = 0, dim := false,
										align := Ui_Align.Start, font: Ui_Font = 0, color: Ui_Color = {}) -> Ui_Node {
	theme := &ui_context.theme
	text_font := font if font != 0 else theme.font
	text_color := color if color.a > 0 else (theme.text_dim if dim else theme.text)
	line_height := theme.row_height - 4

	node := ui_begin_node(ui_context, {key = key, key_index = key_index, axis = .Vertical, size_mode = {.Fill, .Fit}, padding = 2})
	defer ui_end_node(ui_context)

	width := ui_prev_rect(ui_context, node).w - 4
	if width <= 0 || ui_context.fonts == nil {
		ui_leaf(ui_context, {size_mode = {.Fill, .Fixed}, size = {0, line_height}, text = text, font = text_font, text_color = text_color, text_align = align})
		return node
	}

	line_start := 0
	line_end := 0 // end of the last word that fits on the current line

	for line_start < len(text) {
		next_space := line_end
		for next_space < len(text) && text[next_space] == ' ' do next_space += 1
		for next_space < len(text) && text[next_space] != ' ' do next_space += 1

		fits := ui_text_width(ui_context.fonts, text_font, text[line_start:next_space]) <= width
		if fits && next_space < len(text) {
			line_end = next_space
			continue
		}

		if fits || line_end == line_start do line_end = next_space
		ui_leaf(ui_context, {size_mode = {.Fill, .Fixed}, size = {0, line_height}, text = text[line_start:line_end], font = text_font,
							 text_color = text_color, text_align = align})

		line_start = line_end
		for line_start < len(text) && text[line_start] == ' ' do line_start += 1
		line_end = line_start
	}

	return node
}

// Placeholder filling a panel that has nothing to show: a large dim icon,
// a title and a wrapped hint, centered both ways. Declare any action
// buttons right after it returns, inside the returned column (call
// ui_end_node when done).
ui_empty_state_begin :: proc "contextless" (ui_context: ^Ui_Context, key: string, icon: Ui_Icon, title: string, message: string) -> Ui_Node {
	theme := &ui_context.theme

	ui_begin_node(ui_context, {axis = .Vertical, size_mode = {.Fill, .Fill}})
	ui_spacer(ui_context)
	column := ui_begin_node(ui_context, {axis = .Vertical, size_mode = {.Fill, .Fit}, padding = 24, spacing = 6})

	if icon != 0 do ui_leaf(ui_context, {flags = {.Icon_Large}, size_mode = {.Fill, .Fixed}, size = {0, 32}, icon = icon,
										 icon_color = theme.text_dim, text_align = .Center})
	ui_leaf(ui_context, {size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, text = title, font = theme.font_bold,
						 text_color = theme.text, text_align = .Center})
	if len(message) > 0 do ui_label_wrapped(ui_context, key, message, dim = true, align = .Center)

	return column
}

// Closes ui_empty_state_begin (the centered column and its filler).
ui_empty_state_end :: proc "contextless" (ui_context: ^Ui_Context) {
	ui_end_node(ui_context)
	ui_spacer(ui_context)
	ui_end_node(ui_context)
}

ui_separator :: proc "contextless" (ui_context: ^Ui_Context) {
	ui_leaf(ui_context, {size_mode = {.Fill, .Fixed}, size = {0, 1}, color = ui_context.theme.separator})
}

// Group divider inside a menu or popup: a 1 px line in the popup border
// color with 4 px of air above and below, inset from the menu edges.
ui_menu_separator :: proc "contextless" (ui_context: ^Ui_Context) {
	ui_begin_node(ui_context, {size_mode = {.Fill, .Fixed}, size = {0, 9}, padding = 4})
	ui_leaf(ui_context, {size_mode = {.Fill, .Fill}, color = ui_context.theme.popup_border})
	ui_end_node(ui_context)
}

// Fixed or flexible empty space.
ui_spacer :: proc "contextless" (ui_context: ^Ui_Context, size: f32 = 0) {
	mode := Ui_Size_Mode.Fill if size == 0 else .Fixed
	ui_leaf(ui_context, {size_mode = {mode, mode}, size = {size, size}})
}

// Background color of a clickable node from its interaction (also for
// host-defined widgets).
ui_state_color :: #force_inline proc "contextless" (interaction: Ui_Interaction, idle, hover, active: Ui_Color) -> Ui_Color {
	if .Held in interaction && .Hovered in interaction do return active
	if .Hovered in interaction || .Held in interaction do return hover

	return idle
}

// `width` 0 = fit the text; `fill` shares the parent's free width with the
// other filling siblings (a row of equal buttons). An icon with no text makes
// a square button: give it a `tooltip` (shown after a hover delay). `flat`
// buttons have no background until hovered (menu bars, status bars).
ui_button :: proc "contextless" (ui_context: ^Ui_Context, key: string, text: string, width: f32 = 0, key_index: u64 = 0, accent := false,
								 icon: Ui_Icon = 0, fill := false, tooltip := "", flat := false) -> bool {
	theme := &ui_context.theme
	square := len(text) == 0 && icon != 0
	node_width := theme.row_height if square else width
	node := ui_leaf(ui_context, {
		key = key, key_index = key_index, flags = {.Clickable, .Ellipsis},
		size_mode = {.Fill if fill else (.Fit if node_width == 0 else .Fixed), .Fixed}, size = {node_width, theme.row_height},
		padding = 0 if square else 10, radius = ui_context.theme.radius, text = text, font = theme.font, text_align = .Center,
		text_color = theme.accent_text if accent else theme.text, icon = icon,
	})
	interaction := ui_interaction(ui_context, node)
	idle := theme.accent if accent else (Ui_Color{} if flat else theme.button)
	ui_context.color[node] = ui_state_color(interaction, idle, theme.accent_hover if accent else theme.button_hover,
								  theme.selection if accent else theme.button_active)

	ui_tooltip(ui_context, node, tooltip)

	return .Clicked in interaction
}

// Drop-down / popup menu entry: a full-width row, text on the left, its
// `shortcut` (e.g. "Ctrl+S") dimmed on the right, hover highlight; `stripe`
// darkens every other row.
ui_menu_item :: proc "contextless" (ui_context: ^Ui_Context, key: string, text: string, key_index: u64 = 0,
                                    icon: Ui_Icon = 0, icon_color: Ui_Color = {}, stripe := false, accent := false, shortcut := "") -> bool {
	theme := &ui_context.theme
	text_color := theme.text_bright if accent else theme.text
	node: Ui_Node

	if len(shortcut) == 0 {
		node = ui_leaf(ui_context, {
			key = key, key_index = key_index, flags = {.Clickable, .Ellipsis},
			size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, padding = 8, radius = theme.radius,
			text = text, font = theme.font, text_color = text_color, icon = icon, icon_color = icon_color,
		})
	} else {
		// No row padding: it applies to both axes and would leave the text
		// leaves a few pixels tall (glyphs are clipped to their node). The
		// leaves carry the 8 px horizontal inset themselves.
		node = ui_begin_node(ui_context, {
			key = key, key_index = key_index, flags = {.Clickable}, axis = .Horizontal,
			size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, radius = theme.radius,
		})
			ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fill, .Fill}, padding = 8, text = text, font = theme.font, text_color = text_color,
			                     icon = icon, icon_color = icon_color})
			ui_leaf(ui_context, {size_mode = {.Fit, .Fill}, padding = 8, text = shortcut, font = theme.font, text_color = theme.text_muted, text_align = .End})
		ui_end_node(ui_context)
	}

	interaction := ui_interaction(ui_context, node)
	idle := theme.row_stripe if stripe else Ui_Color{}
	ui_context.color[node] = theme.selection if accent else ui_state_color(interaction, idle, theme.hover, theme.button_active)

	return .Clicked in interaction
}

// Drop-down field: the current value and a chevron; clicking toggles a popup
// (closed by a click outside it, Escape or ui_close_popup). While `open`,
// declare the content between ui_dropdown_popup_begin and ui_end_node.
// `width` 0 = fill the parent's free width; `dim` greys a placeholder text.
ui_dropdown :: proc "contextless" (ui_context: ^Ui_Context, key: string, text: string, key_index: u64 = 0, width: f32 = 0,
                                   dim := false) -> (button: Ui_Node, open: bool) {
	theme := &ui_context.theme

	button = ui_begin_node(ui_context, {key = key, key_index = key_index, flags = {.Clickable}, axis = .Horizontal,
	                             size_mode = {.Fill if width == 0 else .Fixed, .Fixed}, size = {width, theme.row_height}, radius = ui_context.theme.radius})
	ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fill, .Fill}, padding = 6, text = text, font = theme.font,
	              text_color = theme.text_dim if dim else theme.text})
	ui_leaf(ui_context, {size_mode = {.Fixed, .Fill}, size = {18, 0}, text_align = .Center, icon = theme.icon_chevron_down, icon_color = theme.text_dim})
	ui_end_node(ui_context)

	interaction := ui_interaction(ui_context, button)

	open = ui_popup_open(ui_context, button)

	if .Clicked in interaction {
		if open do ui_close_popup(ui_context)
		else do ui_open_popup(ui_context, button)
		open = !open
	}

	ui_context.color[button] = theme.button_active if open else ui_state_color(interaction, theme.button, theme.button_hover, theme.button_active)

	return
}

// Square icon button toggling a popup menu (default icon: a chevron). While
// `open`, declare the menu between ui_dropdown_popup_begin and ui_end_node.
ui_menu_button :: proc "contextless" (ui_context: ^Ui_Context, key: string, key_index: u64 = 0, icon: Ui_Icon = 0,
                                      tooltip := "") -> (button: Ui_Node, open: bool) {
	theme := &ui_context.theme

	button = ui_leaf(ui_context, {key = key, key_index = key_index, flags = {.Clickable}, size_mode = {.Fixed, .Fixed},
	                       size = {theme.row_height, theme.row_height}, text_align = .Center, radius = theme.radius,
	                       icon = icon if icon != 0 else theme.icon_chevron_down, icon_color = theme.text_dim})

	interaction := ui_interaction(ui_context, button)
	open = ui_popup_open(ui_context, button)

	if .Clicked in interaction {
		if open do ui_close_popup(ui_context)
		else do ui_open_popup(ui_context, button)
		open = !open
	}

	ui_context.color[button] = theme.button_active if open else ui_state_color(interaction, {}, theme.button_hover, theme.button_active)
	ui_tooltip(ui_context, button, tooltip)

	return
}

// Popup of a ui_dropdown: under its button, at least as wide (`width`), kept
// on screen (above the button when `height` does not fit below). `height`
// 0 = fit the content. Close with ui_end_node.
ui_dropdown_popup_begin :: proc "contextless" (ui_context: ^Ui_Context, button: Ui_Node, width: f32 = 0, height: f32 = 0) -> Ui_Node {
	theme := &ui_context.theme
	anchor := ui_prev_rect(ui_context, button)
	root := ui_context.root_rect
	node_width := max(width, anchor.w)
	position := [2]f32{anchor.x, anchor.y + anchor.h + 2}
	position.x = clamp(position.x, root.x + 4, max(root.x + root.w - node_width - 4, root.x + 4))

	if height > 0 && position.y + height > root.y + root.h do position.y = max(anchor.y - height - 2, root.y + 4)

	return ui_begin_node(ui_context, {key = "dropdown_popup", flags = {.Popup, .Clickable}, offset = position, axis = .Vertical,
	                           size_mode = {.Fixed, .Fixed if height > 0 else .Fit}, size = {node_width, height}, padding = 1,
	                           color = theme.popup, border_color = theme.popup_border, border_width = 1, radius = ui_context.theme.radius + 1})
}

// Label column of a property row; the caller declares the value widget(s)
// next, then calls ui_property_end. `stripe` darkens every other row.
ui_property_begin :: proc "contextless" (ui_context: ^Ui_Context, label: string, stripe := false) {
	theme := &ui_context.theme
	ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, spacing = 6,
	                    color = theme.row_stripe if stripe else {}})
	ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fixed, .Fill}, size = {theme.label_width, 0}, padding = 2, text = label, font = theme.font, text_color = theme.text_dim})
}

ui_property_end :: proc "contextless" (ui_context: ^Ui_Context) {
	ui_end_node(ui_context)
}

// `mixed`: the edited items disagree; shows a dash, a click sets true.
ui_checkbox :: proc "contextless" (ui_context: ^Ui_Context, key: string, value: ^bool, label := "", key_index: u64 = 0, mixed := false) -> (changed: bool) {
	theme := &ui_context.theme

	BOX :: 14

	row := ui_begin_node(ui_context, {key = key, key_index = key_index, flags = {.Clickable}, axis = .Horizontal,
	                            size_mode = {.Fit, .Fixed}, size = {0, theme.row_height}, spacing = 6, padding = (theme.row_height - BOX) / 2})

	interaction := ui_interaction(ui_context, row)

	if .Clicked in interaction {
		value^ = true if mixed else !value^
		changed = true
	}

	checked := value^ && !mixed
	hovered := .Hovered in interaction || .Held in interaction
	box_color := (theme.accent_hover if hovered else theme.accent) if checked else (theme.field_hover if hovered else theme.field)
	box := ui_begin_node(ui_context, {size_mode = {.Fixed, .Fixed}, size = {BOX, BOX}, color = box_color, radius = ui_context.theme.radius,
	                           border_width = 0 if checked else 1, border_color = theme.focus_border if hovered else theme.separator})

	if mixed && !changed do ui_leaf(ui_context, {flags = {.Floating}, offset = {3, BOX / 2 - 1}, size_mode = {.Fixed, .Fixed}, size = {BOX - 6, 2}, color = theme.text_bright})
	if checked || (mixed && changed) do ui_leaf(ui_context, {flags = {.Floating}, offset = {2, 2}, size_mode = {.Fixed, .Fixed}, size = {BOX - 4, BOX - 4}, shape = .Check, color = theme.accent_text})

	ui_end_node(ui_context)
	_ = box

	if len(label) > 0 do ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fit, .Fixed}, size = {0, BOX}, text = label, font = theme.font, text_color = theme.text})

	ui_end_node(ui_context)

	return
}

UI_PROGRESS_STRIPE_FRACTION :: 0.3 // indeterminate stripe width / bar width
UI_PROGRESS_STRIPE_PERIOD   :: 1.5 // seconds for the stripe to cross the bar

// Horizontal progress bar, `label` centered over it. `fraction` is clamped to
// [0, 1]; a negative one means "unknown" (a stripe sweeping the bar, driven by
// Ui_Input.time). `width` 0 fills the parent: the fill then follows last
// frame's width (one frame late on the first one).
ui_progress_bar :: proc "contextless" (ui_context: ^Ui_Context, key: string, fraction: f32, label := "", width: f32 = 0, key_index: u64 = 0) -> Ui_Node {
	theme := &ui_context.theme
	height := theme.row_height

	node := ui_leaf(ui_context, {
		key = key, key_index = key_index, flags = {.Ellipsis},
		size_mode = {.Fill if width == 0 else .Fixed, .Fixed}, size = {width, height},
		radius = ui_context.theme.radius, color = theme.button, text = label, font = theme.font, text_align = .Center, text_color = theme.text_bright,
	})

	bar_width := width if width > 0 else ui_prev_rect(ui_context, node).w
	if bar_width <= 0 do return node

	fill_x, fill_width: f32

	if fraction < 0 {
		// Stripe enters on the left and leaves on the right: x in [-stripe, bar_width].
		stripe := bar_width * UI_PROGRESS_STRIPE_FRACTION
		phase := f32(ui_input(ui_context).time / UI_PROGRESS_STRIPE_PERIOD)
		phase -= f32(int(phase))
		fill_x, fill_width = phase * (bar_width + stripe) - stripe, stripe
	} else {
		fill_width = bar_width * clamp(fraction, 0, 1)
	}

	if fill_width <= 0 do return node

	ui_custom_begin(ui_context, node)
	ui_custom_push(ui_context, Ui_Draw_Cmd{rect = {fill_x, 0, fill_width, height}, color = theme.accent, radius = ui_context.theme.radius, kind = .Rect})
	ui_custom_end(ui_context)

	return node
}

// =============================================================================
// Text editing (shared by text fields, numeric fields and hex colors)
// =============================================================================

@(private)
ui_prev_rune_start :: proc "contextless" (text: []u8, i: int) -> int {
	j := i - 1
	for j > 0 && (text[j] & 0xC0) == 0x80 do j -= 1

	return max(j, 0)
}

@(private)
ui_next_rune_start :: proc "contextless" (text: []u8, i: int) -> int {
	j := i + 1
	for j < len(text) && (text[j] & 0xC0) == 0x80 do j += 1

	return min(j, len(text))
}

// Byte offset of the character boundary closest to `x` (pixels from the text start).
@(private)
ui_text_index_at :: proc "contextless" (ui_context: ^Ui_Context, font: Ui_Font, text: string, x: f32) -> int {
	if ui_context.fonts == nil || i32(font) >= ui_context.fonts.font_count do return 0

	advance := &ui_context.fonts.advance[font]
	pen := f32(0)

	for codepoint, i in text {
		glyph_width := advance[ui_glyph_slot(codepoint)]
		if x < pen + glyph_width * 0.5 do return i

		pen += glyph_width
	}

	return len(text)
}

// Replaces [lo, hi) of buf[:length^] by `insert` (truncated to capacity at a
// code point boundary). Returns the end of the inserted text.
@(private)
ui_text_replace :: proc "contextless" (buffer: []u8, length: ^int, lo, hi: int, insert: string) -> int {
	tail := length^ - hi
	room := len(buffer) - (lo + tail)
	count := min(len(insert), max(room, 0))
	for count > 0 && count < len(insert) && (insert[count] & 0xC0) == 0x80 do count -= 1
	copy(buffer[lo + count:], buffer[hi:length^]) // memmove semantics
	copy(buffer[lo:], insert[:count])
	length^ = lo + count + tail

	return lo + count
}

// Applies this frame's mouse and keyboard input to the field `node` editing
// buf[:length^]. Single line: Enter submits.
@(private)
ui_text_edit_update :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node, buffer: []u8, length: ^int) -> (changed, submitted: bool) {
	interaction_state := &ui_context.interaction
	input := &interaction_state.input
	interaction := ui_interaction(ui_context, node)
	ctrl  := .Ctrl in input.modifiers
	shift := .Shift in input.modifiers

	interaction_state.edit_cursor = clamp(interaction_state.edit_cursor, 0, length^)
	interaction_state.edit_anchor = clamp(interaction_state.edit_anchor, 0, length^)

	// Mouse: press places the caret (shift extends), drag selects, double click selects all.
	if .Held in interaction {
		rect := ui_prev_rect(ui_context, node)
		index := ui_text_index_at(ui_context, ui_context.font[node], string(buffer[:length^]), input.mouse_pos.x - (rect.x + ui_context.padding[node]))
		interaction_state.edit_cursor = index

		if .Pressed in interaction && !shift do interaction_state.edit_anchor = index
	}

	if .Double_Clicked in interaction {
		interaction_state.edit_anchor, interaction_state.edit_cursor = 0, length^
	}

	lo, hi := min(interaction_state.edit_cursor, interaction_state.edit_anchor), max(interaction_state.edit_cursor, interaction_state.edit_anchor)
	keys := input.keys_pressed

	if ctrl && .A in keys {
		interaction_state.edit_anchor, interaction_state.edit_cursor = 0, length^
		lo, hi = 0, length^
	}

	if ctrl && (.C in keys || .X in keys) && hi > lo {
		count := min(hi - lo, UI_CLIPBOARD_CAPACITY)
		copy(interaction_state.clipboard_out[:], buffer[lo:lo + count])
		interaction_state.clipboard_out_len, interaction_state.clipboard_out_set = count, true

		if .X in keys {
			interaction_state.edit_cursor = ui_text_replace(buffer, length, lo, hi, "")
			interaction_state.edit_anchor = interaction_state.edit_cursor
			changed = true
		}
	}

	if ctrl && .V in keys && len(input.clipboard) > 0 {
		paste := input.clipboard
		for character, i in paste do if character == '\n' || character == '\r' { paste = paste[:i]; break } // single line
		interaction_state.edit_cursor = ui_text_replace(buffer, length, lo, hi, paste)
		interaction_state.edit_anchor = interaction_state.edit_cursor
		changed = true
	}

	// Typed characters replace the selection.
	for k in 0 ..< int(input.text_count) {
		enc: [4]u8
		size := ui_utf8_encode(enc[:], input.text[k])

		lo, hi = min(interaction_state.edit_cursor, interaction_state.edit_anchor), max(interaction_state.edit_cursor, interaction_state.edit_anchor)
		interaction_state.edit_cursor = ui_text_replace(buffer, length, lo, hi, string(enc[:size]))
		interaction_state.edit_anchor = interaction_state.edit_cursor
		changed = true
	}

	lo, hi = min(interaction_state.edit_cursor, interaction_state.edit_anchor), max(interaction_state.edit_cursor, interaction_state.edit_anchor)

	text := buffer[:length^]

	if .Backspace in keys || .Delete in keys {
		if hi == lo {
			if .Backspace in keys do lo = ui_prev_rune_start(text, lo)
			else do hi = ui_next_rune_start(text, hi)
		}

		if hi > lo {
			interaction_state.edit_cursor = ui_text_replace(buffer, length, lo, hi, "")
			interaction_state.edit_anchor = interaction_state.edit_cursor
			changed = true
		}
	}

	text = buffer[:length^]

	move := -1
	if .Left in keys  do move = lo if hi > lo && !shift else ui_prev_rune_start(text, interaction_state.edit_cursor)
	if .Right in keys do move = hi if hi > lo && !shift else ui_next_rune_start(text, interaction_state.edit_cursor)
	if .Home in keys  do move = 0
	if .End in keys   do move = length^

	if move >= 0 {
		interaction_state.edit_cursor = move

		if !shift do interaction_state.edit_anchor = move
	}

	submitted = .Enter in keys

	return
}

// Selection highlight and caret over the edited field `node` (text drawn by the
// node itself, left-aligned).
@(private)
ui_text_edit_decorate :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node, text: string) {
	interaction_state := &ui_context.interaction
	theme := &ui_context.theme
	font := ui_context.font[node]
	lo, hi := min(interaction_state.edit_cursor, interaction_state.edit_anchor), max(interaction_state.edit_cursor, interaction_state.edit_anchor)
	lo, hi = clamp(lo, 0, len(text)), clamp(hi, 0, len(text))
	x0 := ui_text_width(ui_context.fonts, font, text[:lo])

	if hi > lo {
		x1 := ui_text_width(ui_context.fonts, font, text[:hi])
		ui_leaf(ui_context, {flags = {.Floating}, offset = {x0, 0}, size_mode = {.Fixed, .Fill}, size = {x1 - x0, 0}, color = theme.text_selection})
	}

	cursor_x := ui_text_width(ui_context.fonts, font, text[:clamp(interaction_state.edit_cursor, 0, len(text))])
	ui_leaf(ui_context, {flags = {.Floating}, offset = {f32(int(cursor_x)), 0}, size_mode = {.Fixed, .Fill}, size = {1, 0}, color = theme.text_bright})
}

@(private)
ui_utf8_encode :: proc "contextless" (destination: []u8, codepoint: rune) -> int {
	switch {
	case codepoint < 0x80:
		destination[0] = u8(codepoint); return 1
	case codepoint < 0x800:
		destination[0] = u8(0xC0 | codepoint >> 6); destination[1] = u8(0x80 | codepoint & 0x3F); return 2
	case codepoint < 0x10000:
		destination[0] = u8(0xE0 | codepoint >> 12); destination[1] = u8(0x80 | (codepoint >> 6) & 0x3F); destination[2] = u8(0x80 | codepoint & 0x3F); return 3
	}

	destination[0] = u8(0xF0 | codepoint >> 18); destination[1] = u8(0x80 | (codepoint >> 12) & 0x3F); destination[2] = u8(0x80 | (codepoint >> 6) & 0x3F); destination[3] = u8(0x80 | codepoint & 0x3F)

	return 4
}

// Single-line text field editing the host buffer `buf[:length^]` in place.
// `changed`: the text changed this frame; `submitted`: Enter was pressed.
// `start` begins editing it now (e.g. Ctrl+F on a search field).
ui_text_field :: proc "contextless" (ui_context: ^Ui_Context, key: string, buffer: []u8, length: ^int, hint := "", key_index: u64 = 0,
                                     start := false) -> (changed, submitted: bool) {
	changed, submitted, _, _ = ui_text_field_node(ui_context, key, buffer, length, hint, key_index, start)

	return
}

// How an edit ended this frame: Enter, focus moved elsewhere, or Escape.
Ui_Edit_End :: enum u8 { None, Submitted, Committed, Cancelled }

// Text field for inline edits (renaming a list item): `start` enters edit
// mode from code with all the text selected; `end` tells the host whether
// to apply (Submitted / Committed) or discard (Cancelled) the text.
ui_edit_field :: proc "contextless" (ui_context: ^Ui_Context, key: string, buffer: []u8, length: ^int, start := false, key_index: u64 = 0, hint := "") -> (end: Ui_Edit_End, editing: bool) {
	_, _, end, editing = ui_text_field_node(ui_context, key, buffer, length, hint, key_index, start)

	return
}

@(private)
ui_text_field_node :: proc "contextless" (ui_context: ^Ui_Context, key: string, buffer: []u8, length: ^int, hint: string, key_index: u64,
                                          start: bool) -> (changed, submitted: bool, end: Ui_Edit_End, editing: bool) {
	theme := &ui_context.theme
	interaction_state := &ui_context.interaction
	node := ui_begin_node(ui_context, {key = key, key_index = key_index, flags = {.Clickable, .Clip_Children},
	                         size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, padding = 6, radius = ui_context.theme.radius,
	                         font = theme.font, text_color = theme.text})

	id := ui_context.id[node]
	interaction := ui_interaction(ui_context, node)

	if start {
		// A new edit: an end left by an earlier one (field not declared
		// when it ended) is stale.
		if interaction_state.edit_commit_id == id do interaction_state.edit_commit_id, interaction_state.edit_cancel = UI_ID_NONE, false

		if interaction_state.edit_id != id {
			interaction_state.edit_id, interaction_state.focus_id = id, id
			interaction_state.edit_anchor, interaction_state.edit_cursor = 0, length^
		}
	}

	if interaction_state.edit_commit_id == id {
		end = .Cancelled if interaction_state.edit_cancel else .Committed
		interaction_state.edit_commit_id, interaction_state.edit_cancel = UI_ID_NONE, false
	}

	if .Pressed in interaction && interaction_state.edit_id != id {
		interaction_state.edit_id, interaction_state.focus_id = id, id
		interaction_state.edit_anchor = interaction_state.edit_cursor
	}

	editing = interaction_state.edit_id == id

	if editing {
		changed, submitted = ui_text_edit_update(ui_context, node, buffer, length)

		if submitted {
			interaction_state.edit_id, interaction_state.focus_id = UI_ID_NONE, UI_ID_NONE
			end = .Submitted
		}
	}

	if .Hovered in interaction || editing do ui_set_cursor(ui_context, .Text)

	ui_context.color[node] = theme.field_active if editing else (theme.field_hover if .Hovered in interaction else theme.field)
	ui_context.border_color[node], ui_context.border_width[node] = theme.accent, 1 if editing else 0

	text := string(buffer[:length^])

	if len(text) == 0 && !editing && len(hint) > 0 {
		ui_set_node_text(ui_context, node, hint)
		ui_context.text_color[node] = theme.text_dim
	} else {
		ui_set_node_text(ui_context, node, text)
	}

	if editing && interaction_state.edit_id == id do ui_text_edit_decorate(ui_context, node, text)

	ui_end_node(ui_context)
	editing = interaction_state.edit_id == id

	return
}

// =============================================================================
// Numeric fields
// =============================================================================

// Plain number text: no leading "+" (strconv always writes a sign) and no
// "-0.00" when a tiny negative value rounds to zero at this precision.
@(private)
ui_format_float :: proc "contextless" (buffer: []u8, value: f32, decimals: int) -> string {
	context = runtime.default_context()

	text := strconv.write_float(buffer, f64(value), 'f', decimals, 32)
	if len(text) == 0 || (text[0] != '+' && text[0] != '-') do return text

	digits := text[1:]
	if text[0] == '+' do return digits

	for character in digits {
		if character != '0' && character != '.' do return text
	}

	return digits
}

@(private)
ui_parse_float :: proc "contextless" (text: string) -> (f32, bool) {
	context = runtime.default_context()

	return strconv.parse_f32(text)
}

// Drag horizontally to change the value (Shift = x0.1, Ctrl = x10); click
// without dragging or double click to type it, Enter / focus loss applies,
// Escape cancels. `min_v < max_v` clamps. `tag` draws a colored axis tag.
// `mixed`: the edited items disagree; shows a dash (U+2014) and typing
// starts empty; a drag moves from `value` (the active item's).
// `suffix`: unit drawn after the value ("12.50 m"), never part of the typed text.
ui_drag_float :: proc "contextless" (ui_context: ^Ui_Context, key: string, value: ^f32, speed: f32 = 0.01,
                                     min_v: f32 = 0, max_v: f32 = 0, decimals := 2, key_index: u64 = 0,
                                     tag: Ui_Color = {}, mixed := false, suffix := "") -> (changed: bool) {
	theme := &ui_context.theme
	interaction_state := &ui_context.interaction
	node := ui_begin_node(ui_context, {key = key, key_index = key_index, flags = {.Clickable, .Clip_Children},
	                         size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, padding = 6, radius = ui_context.theme.radius,
	                         font = theme.font, text_color = theme.text, text_align = .Center})

	id := ui_context.id[node]
	interaction := ui_interaction(ui_context, node)

	clamp_v :: #force_inline proc "contextless" (value, lo, hi: f32) -> f32 { return clamp(value, lo, hi) if lo < hi else value }

	// An edit ended (focus lost) while this field was editing.
	if interaction_state.edit_commit_id == id {
		if !interaction_state.edit_cancel {
			if parsed, ok := ui_parse_float(string(interaction_state.edit_buf[:interaction_state.edit_len])); ok {
				value^ = clamp_v(parsed, min_v, max_v)
				changed = true
			}
		}

		interaction_state.edit_commit_id, interaction_state.edit_cancel = UI_ID_NONE, false
	}

	// Click without drag, or double click: start typing.
	if interaction_state.edit_id != id && ((.Clicked in interaction && !interaction_state.drag_moved) || .Double_Clicked in interaction) {
		buffer: [64]u8
		text := "" if mixed else ui_format_float(buffer[:], value^, decimals)
		interaction_state.edit_len = copy(interaction_state.edit_buf[:], text)
		interaction_state.edit_id, interaction_state.focus_id = id, id
		interaction_state.edit_anchor, interaction_state.edit_cursor = 0, interaction_state.edit_len
	}

	if interaction_state.edit_id == id {
		_, submitted := ui_text_edit_update(ui_context, node, interaction_state.edit_buf[:], &interaction_state.edit_len)

		if submitted {
			if parsed, ok := ui_parse_float(string(interaction_state.edit_buf[:interaction_state.edit_len])); ok {
				value^ = clamp_v(parsed, min_v, max_v)
				changed = true
			}

			interaction_state.edit_id, interaction_state.focus_id = UI_ID_NONE, UI_ID_NONE
		}
	}

	if interaction_state.edit_id == id {
		ui_context.color[node] = theme.field_active
		ui_context.border_color[node], ui_context.border_width[node] = theme.accent, 1
		ui_context.text_align[node] = .Start

		text := string(interaction_state.edit_buf[:interaction_state.edit_len])
		ui_set_node_text(ui_context, node, text)
		ui_text_edit_decorate(ui_context, node, text)
		ui_set_cursor(ui_context, .Text)
	} else {
		if .Held in interaction && interaction_state.drag_moved {
			delta := ui_drag_delta(ui_context, node).x

			if delta != 0 {
				step := speed
				if .Shift in interaction_state.input.modifiers do step *= 0.1
				if .Ctrl in interaction_state.input.modifiers do step *= 10

				value^ = clamp_v(value^ + delta * step, min_v, max_v)
				changed = true
			}
		}

		if .Hovered in interaction || .Held in interaction do ui_set_cursor(ui_context, .Resize_H)

		ui_context.color[node] = ui_state_color(interaction, theme.field, theme.field_hover, theme.field_active)

		buffer: [64]u8
		text := "—" if mixed && !changed else ui_format_float(buffer[:], value^, decimals)

		suffixed: [96]u8
		if len(suffix) > 0 && !(mixed && !changed) do text = ui_join_suffix(suffixed[:], text, suffix)

		ui_set_node_text(ui_context, node, text)
	}

	if tag.a > 0 do ui_leaf(ui_context, {flags = {.Floating}, offset = {-6, -6}, size_mode = {.Fixed, .Fixed}, size = {2, theme.row_height}, color = tag})

	ui_end_node(ui_context)

	return
}

// "12.50" + "m" -> "12.50 m" (display only: typing edits the bare number).
@(private = "file")
ui_join_suffix :: proc "contextless" (buffer: []u8, text, suffix: string) -> string {
	length := copy(buffer, text)
	if length < len(buffer) {
		buffer[length] = ' '
		length += 1
	}
	length += copy(buffer[length:], suffix)

	return string(buffer[:length])
}

// Three drag fields with X / Y / Z tags.
// `mixed`: one bit per axis whose items disagree.
ui_drag_vec3 :: proc "contextless" (ui_context: ^Ui_Context, key: string, value: ^[3]f32, speed: f32 = 0.01, decimals := 2, key_index: u64 = 0, mixed: u8 = 0) -> (changed: bool) {
	theme := &ui_context.theme
	ui_begin_node(ui_context, {key = key, key_index = key_index, axis = .Horizontal, size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, spacing = 4})

	for i in 0 ..< 3 {
		if ui_drag_float(ui_context, "c", &value[i], speed, decimals = decimals, key_index = u64(i), tag = theme.axis[i], mixed = mixed & (1 << u8(i)) != 0) do changed = true
	}

	ui_end_node(ui_context)

	return
}

// =============================================================================
// Trees, headers, scrolling, splitters
// =============================================================================

@(private)
ui_arrow :: proc "contextless" (ui_context: ^Ui_Context, open: bool, color: Ui_Color) {
	row_height := ui_context.theme.row_height

	if icon := ui_context.theme.icon_chevron_down if open else ui_context.theme.icon_chevron_right; icon != 0 {
		ui_leaf(ui_context, {flags = {.Floating}, size_mode = {.Fixed, .Fixed}, size = {16, row_height}, text_align = .Center, icon = icon, icon_color = color})
		return
	}

	size := [2]f32{8, 6} if open else [2]f32{6, 8}
	ui_leaf(ui_context, {flags = {.Floating}, offset = {(16 - size.x) / 2, (row_height - size.y) / 2}, size_mode = {.Fixed, .Fixed}, size = size,
	              shape = .Triangle_Down if open else .Triangle_Right, color = color})
}

Ui_Tree_Result :: struct {
	open:           bool,
	clicked:        bool, // row clicked (select)
	double_clicked: bool,
	node:           Ui_Node,
}

// One tree row. The caller declares the children (with depth + 1) when
// `open` and the item is not a leaf. Open state is kept by the UI, or by the
// host when `open_state` is given (state rebuilt from data, e.g. a folder
// tree rescanned from disk).
ui_tree_node :: proc "contextless" (ui_context: ^Ui_Context, key: string, label: string, depth: int, leaf := false,
                                    selected := false, key_index: u64 = 0, open_state: ^bool = nil,
                                    icon: Ui_Icon = 0, icon_color: Ui_Color = {}, stripe := false, secondary := false,
                                    text_color: Ui_Color = {}) -> (result: Ui_Tree_Result) {
	theme := &ui_context.theme
	row := ui_begin_node(ui_context, {key = key, key_index = key_index, flags = {.Clickable}, axis = .Horizontal,
	                           size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}})

	interaction := ui_interaction(ui_context, row)

	result.node = row
	result.clicked = .Clicked in interaction
	result.double_clicked = .Double_Clicked in interaction

	open := open_state^ if open_state != nil else ui_is_open(ui_context, row)

	if result.double_clicked && !leaf {
		open = !open
		ui_set_open(ui_context, row, open)
	}

	ui_context.color[row] = theme.selection if selected else ui_state_color(interaction, theme.row_stripe if stripe else {}, theme.hover, theme.hover)
	// Multi-selection: selected rows other than the active one are dimmer.
	if selected && secondary do ui_context.color[row].a = u8(u16(theme.selection.a) * 140 / 255)

	ui_leaf(ui_context, {size_mode = {.Fixed, .Fill}, size = {4 + f32(depth) * theme.indent, 0}})

	if leaf {
		ui_leaf(ui_context, {size_mode = {.Fixed, .Fill}, size = {16, 0}})
	} else {
		arrow := ui_begin_node(ui_context, {key = "arrow", flags = {.Clickable}, size_mode = {.Fixed, .Fill}, size = {16, 0}})

		if ui_clicked(ui_context, arrow) {
			open = !open
			ui_set_open(ui_context, row, open)
		}

		ui_arrow(ui_context, open, theme.text_bright if .Hovered in ui_interaction(ui_context, arrow) else theme.text_dim)
		ui_end_node(ui_context)
	}

	ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fill, .Fill}, padding = 2, text = label, font = theme.font,
	              text_color = text_color if text_color.a != 0 else (theme.text_bright if selected else theme.text), icon = icon, icon_color = icon_color})
	ui_end_node(ui_context)

	if open_state != nil do open_state^ = open

	result.open = open && !leaf

	return
}

// Section header (inspector components), open by default.
ui_collapsing_header :: proc "contextless" (ui_context: ^Ui_Context, key: string, label: string, key_index: u64 = 0, icon: Ui_Icon = 0, out_node: ^Ui_Node = nil,
                                            default_open := true, depth := 0) -> bool {
	open := ui_collapsing_header_begin(ui_context, key, label, key_index, icon, out_node, default_open, depth)
	ui_end_node(ui_context)

	return open
}

// ui_collapsing_header that leaves its row open: declare trailing widgets
// (e.g. a ui_menu_button at the right end), then close it with ui_end_node.
// A click on a trailing widget does not toggle the header. `default_open`:
// state before the first click (rarely used sections start closed).
// `depth` > 0: a sub-section inside another one (e.g. a component's field
// group): indented by depth * theme.indent, no bar unless hovered, regular
// font. Indent its rows to match with ui_indent_begin / ui_indent_end.
ui_collapsing_header_begin :: proc "contextless" (ui_context: ^Ui_Context, key: string, label: string, key_index: u64 = 0, icon: Ui_Icon = 0, out_node: ^Ui_Node = nil,
                                                  default_open := true, depth := 0) -> bool {
	theme := &ui_context.theme
	flags: Ui_Node_Flags = {.Clickable, .Default_Open} if default_open else {.Clickable}
	row := ui_begin_node(ui_context, {key = key, key_index = key_index, flags = flags, axis = .Horizontal,
	                           size_mode = {.Fill, .Fixed}, size = {0, theme.row_height + 2}})

	if out_node != nil do out_node^ = row // context menus (Right_Clicked)

	interaction := ui_interaction(ui_context, row)
	open := ui_is_open(ui_context, row)

	if .Clicked in interaction {
		open = !open
		ui_set_open(ui_context, row, open)
	}

	sub_section := depth > 0

	if sub_section {
		ui_context.color[row] = theme.header_hover if .Hovered in interaction else {}
		ui_leaf(ui_context, {size_mode = {.Fixed, .Fill}, size = {f32(depth) * theme.indent, 0}})
	} else {
		ui_context.color[row] = theme.header_hover if .Hovered in interaction else theme.header
	}

	ui_begin_node(ui_context, {size_mode = {.Fixed, .Fill}, size = {18, 0}})
	ui_arrow(ui_context, open, theme.text_dim)
	ui_end_node(ui_context)
	ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fill, .Fill}, text = label, font = theme.font if sub_section else theme.font_bold,
	                     text_color = theme.text, icon = icon, icon_color = theme.text_dim})

	return open
}

// Rows indented by depth * theme.indent (the content of a sub-section opened
// with ui_collapsing_header(depth = depth)). `spacing`: between the rows, as
// in the parent. Close with ui_indent_end.
ui_indent_begin :: proc "contextless" (ui_context: ^Ui_Context, depth: int, spacing: f32 = 4) {
	theme := &ui_context.theme
	ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fit}})
	ui_leaf(ui_context, {size_mode = {.Fixed, .Fixed}, size = {f32(depth) * theme.indent, 0}})
	ui_begin_node(ui_context, {axis = .Vertical, size_mode = {.Fill, .Fit}, spacing = spacing})
}

ui_indent_end :: proc "contextless" (ui_context: ^Ui_Context) {
	ui_end_node(ui_context)
	ui_end_node(ui_context)
}

// Vertical scroll area; close with ui_end_node. `stick_end`: follows new
// content while scrolled to the end (logs).
ui_begin_scroll :: proc "contextless" (ui_context: ^Ui_Context, key: string, stick_end := false, padding: f32 = 2, spacing: f32 = 0) -> Ui_Node {
	flags: Ui_Node_Flags = {.Scroll_Y}
	if stick_end do flags += {.Scroll_Stick_End}

	return ui_begin_node(ui_context, {key = key, flags = flags, axis = .Vertical, size_mode = {.Fill, .Fill}, padding = padding, spacing = spacing})
}

// Draggable 1 px separator resizing the panel it follows (`sign` = +1) or
// precedes (`sign` = -1) along the parent's axis. `parent_axis` is the axis
// of the container holding the panels.
ui_splitter :: proc "contextless" (ui_context: ^Ui_Context, key: string, size: ^f32, parent_axis: Ui_Axis, sign: f32 = 1,
                                   min_size: f32 = 80, max_size: f32 = 2000, thickness: f32 = 1) -> (changed: bool) {
	theme := &ui_context.theme
	horizontal := parent_axis == .Horizontal
	node := ui_leaf(ui_context, {key = key, flags = {.Clickable, .Hit_Expand},
	                   size_mode = {.Fixed, .Fill} if horizontal else {.Fill, .Fixed}, size = {thickness, thickness}})

	interaction := ui_interaction(ui_context, node)
	ui_context.color[node] = theme.accent if .Held in interaction || .Hovered in interaction else theme.separator

	if .Hovered in interaction || .Held in interaction do ui_set_cursor(ui_context, .Resize_H if horizontal else .Resize_V)

	if .Held in interaction {
		drag := ui_drag_delta(ui_context, node)
		delta := drag.x if horizontal else drag.y

		if delta != 0 {
			size^ = clamp(size^ + delta * sign, min_size, max_size)
			changed = true
		}
	}

	return
}

// =============================================================================
// Color picker
// =============================================================================

ui_rgb_to_hsv :: proc "contextless" (c: [3]f32) -> [3]f32 {
	mx := max(c.r, c.g, c.b)
	mn := min(c.r, c.g, c.b)
	d := mx - mn
	h: f32

	if d > 0 {
		if mx == c.r {
			h = (c.g - c.b) / d + (6 if c.g < c.b else 0)
		} else if mx == c.g {
			h = (c.b - c.r) / d + 2
		} else {
			h = (c.r - c.g) / d + 4
		}

		h /= 6
	}

	return {h, d / mx if mx > 0 else 0, mx}
}

ui_hsv_to_rgb :: proc "contextless" (hsv: [3]f32) -> [3]f32 {
	h := (hsv.x - f32(int(hsv.x))) * 6
	s, v := hsv.y, hsv.z
	i := int(h)
	f := h - f32(i)
	p, q, t := v * (1 - s), v * (1 - s * f), v * (1 - s * (1 - f))

	switch i % 6 {
	case 0: return {v, t, p}
	case 1: return {q, v, p}
	case 2: return {p, v, t}
	case 3: return {p, q, v}
	case 4: return {t, p, v}
	}

	return {v, p, q}
}

@(private)
ui_color_u8 :: #force_inline proc "contextless" (color: [4]f32) -> Ui_Color {
	return {u8(clamp(color.r, 0, 1) * 255 + 0.5), u8(clamp(color.g, 0, 1) * 255 + 0.5), u8(clamp(color.b, 0, 1) * 255 + 0.5), u8(clamp(color.a, 0, 1) * 255 + 0.5)}
}

@(private)
UI_CHECKER_LIGHT :: Ui_Color{150, 150, 155, 255}
@(private)
UI_CHECKER_DARK  :: Ui_Color{90, 90, 95, 255}

// Color with alpha shown over a checkerboard.
@(private)
ui_color_swatch :: proc "contextless" (ui_context: ^Ui_Context, desc: Ui_Node_Desc, color: Ui_Color) -> Ui_Node {
	node_desc := desc
	node_desc.shape, node_desc.color, node_desc.border_color = .Checker, UI_CHECKER_LIGHT, UI_CHECKER_DARK

	node := ui_begin_node(ui_context, node_desc)

	ui_leaf(ui_context, {flags = {.Floating}, offset = {-node_desc.padding, -node_desc.padding}, size_mode = {.Fill, .Fill}, color = color})
	ui_end_node(ui_context)

	return node
}

@(private)
ui_format_hex :: proc "contextless" (buffer: []u8, color: Ui_Color, alpha: bool) -> string {
	HEX := "0123456789ABCDEF"

	buffer[0] = '#'

	count := 1

	for k in 0 ..< (4 if alpha else 3) {
		buffer[count], buffer[count + 1] = HEX[color[k] >> 4], HEX[color[k] & 15]
		count += 2
	}

	return string(buffer[:count])
}

@(private)
ui_parse_hex :: proc "contextless" (text: string, out: ^[4]f32) -> bool {
	digits := text[1:] if len(text) > 0 && text[0] == '#' else text
	if len(digits) != 6 && len(digits) != 8 do return false

	digit :: proc "contextless" (character: u8) -> (u8, bool) {
		switch character {
		case '0' ..= '9': return character - '0', true
		case 'a' ..= 'f': return character - 'a' + 10, true
		case 'A' ..= 'F': return character - 'A' + 10, true
		}

		return 0, false
	}

	for k in 0 ..< len(digits) / 2 {
		hi, high_ok := digit(digits[2 * k])
		lo, low_ok := digit(digits[2 * k + 1])
		if !high_ok || !low_ok do return false

		out[k] = f32(hi << 4 | lo) / 255
	}

	return true
}

UI_PICKER_WIDTH :: 236

// Swatch + hex; clicking opens a popup with a saturation / value square,
// hue bar, alpha bar (when `alpha`), RGBA fields and an editable hex code.
// `mixed`: the edited items disagree; the hex text shows a dash.
ui_color_edit :: proc "contextless" (ui_context: ^Ui_Context, key: string, color: ^[4]f32, alpha := true, key_index: u64 = 0, mixed := false) -> (changed: bool) {
	theme := &ui_context.theme
	interaction_state := &ui_context.interaction

	ui_begin_node(ui_context, {key = key, key_index = key_index, axis = .Horizontal, size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, spacing = 8})

	shown := color^
	if !alpha do shown.a = 1

	swatch := ui_color_swatch(ui_context, {key = "swatch", flags = {.Clickable}, size_mode = {.Fixed, .Fill}, size = {44, 0}}, ui_color_u8(shown))
	open := ui_popup_open(ui_context, swatch)

	if ui_clicked(ui_context, swatch) {
		if open {
			ui_close_popup(ui_context)
		} else {
			ui_open_popup(ui_context, swatch)

			hsv := ui_rgb_to_hsv(color.rgb)
			interaction_state.popup_hsv = hsv
		}

		open = !open
	}

	hex: [16]u8
	ui_leaf(ui_context, {size_mode = {.Fill, .Fill}, padding = 2, text = "—" if mixed else ui_format_hex(hex[:], ui_color_u8(color^), alpha), font = theme.font, text_color = theme.text_dim})

	if open {
		// Below the swatch, kept on screen (flipped above when needed).
		anchor := ui_prev_rect(ui_context, swatch)
		position := [2]f32{anchor.x, anchor.y + anchor.h + 4}
		root := ui_context.root_rect
		position.x = clamp(position.x, root.x + 4, root.x + root.w - UI_PICKER_WIDTH - 4)
		POPUP_H :: 300

		if position.y + POPUP_H > root.y + root.h do position.y = max(anchor.y - POPUP_H - 4, root.y + 4)
		if ui_color_picker_popup(ui_context, color, alpha, position) do changed = true
	}

	ui_end_node(ui_context)

	return
}

@(private)
ui_color_picker_popup :: proc "contextless" (ui_context: ^Ui_Context, color: ^[4]f32, alpha: bool, position: [2]f32) -> (changed: bool) {
	theme := &ui_context.theme
	interaction_state := &ui_context.interaction
	hsv := &interaction_state.popup_hsv

	// The color changed elsewhere (RGB fields, hex, host): resync, keeping
	// the hue when it is undefined (gray).
	if ui_hsv_to_rgb(hsv^) != color.rgb {
		current_hsv := ui_rgb_to_hsv(color.rgb)
		if current_hsv.y > 0 && current_hsv.z > 0 do hsv.x = current_hsv.x

		hsv.y, hsv.z = current_hsv.y, current_hsv.z
	}

	ui_begin_node(ui_context, {key = "picker", flags = {.Popup, .Clickable}, offset = position, axis = .Vertical,
	                    size_mode = {.Fixed, .Fit}, size = {UI_PICKER_WIDTH, 0}, padding = 8, spacing = 8,
	                    color = theme.popup, border_color = theme.popup_border, border_width = 1, radius = ui_context.theme.radius + 1})
	SQUARE :: 150
	BAR    :: 16
	ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fixed}, size = {0, SQUARE}, spacing = 8})
		// Saturation (x) / value (y): white -> hue, then transparent -> black.
		pure := ui_hsv_to_rgb({hsv.x, 1, 1})
		hue_color := ui_color_u8({pure.r, pure.g, pure.b, 1})
		sv_square := ui_begin_node(ui_context, {key = "sv", flags = {.Clickable}, size_mode = {.Fill, .Fill}, shape = .Gradient_H,
		                          color = {255, 255, 255, 255}, border_color = hue_color})
			ui_leaf(ui_context, {flags = {.Floating}, size_mode = {.Fill, .Fill}, shape = .Gradient_V, color = {0, 0, 0, 0}, border_color = {0, 0, 0, 255}})

			rect := ui_prev_rect(ui_context, sv_square)

			if .Held in ui_interaction(ui_context, sv_square) && rect.w > 0 && rect.h > 0 {
				mouse := interaction_state.input.mouse_pos
				hsv.y = clamp((mouse.x - rect.x) / rect.w, 0, 1)
				hsv.z = 1 - clamp((mouse.y - rect.y) / rect.h, 0, 1)
				changed = true
			}

			ui_leaf(ui_context, {flags = {.Floating}, offset = {hsv.y * rect.w - 6, (1 - hsv.z) * rect.h - 6}, size_mode = {.Fixed, .Fixed}, size = {12, 12},
			              radius = 6, border_width = 2, border_color = {255, 255, 255, 255}})
		ui_end_node(ui_context)
		// Hue bar: six gradient segments.
		hue_bar := ui_begin_node(ui_context, {key = "hue", flags = {.Clickable}, axis = .Vertical, size_mode = {.Fixed, .Fill}, size = {BAR, 0}})
			STOPS :: [7]Ui_Color{{255, 0, 0, 255}, {255, 255, 0, 255}, {0, 255, 0, 255}, {0, 255, 255, 255}, {0, 0, 255, 255}, {255, 0, 255, 255}, {255, 0, 0, 255}}

			stops := STOPS
			for k in 0 ..< 6 do ui_leaf(ui_context, {size_mode = {.Fill, .Fill}, shape = .Gradient_V, color = stops[k], border_color = stops[k + 1]})

			hue_rect := ui_prev_rect(ui_context, hue_bar)

			if .Held in ui_interaction(ui_context, hue_bar) && hue_rect.h > 0 {
				hsv.x = clamp((interaction_state.input.mouse_pos.y - hue_rect.y) / hue_rect.h, 0, 0.9999)
				changed = true
			}

			ui_leaf(ui_context, {flags = {.Floating}, offset = {-2, hsv.x * hue_rect.h - 1}, size_mode = {.Fixed, .Fixed}, size = {BAR + 4, 3}, color = {255, 255, 255, 255}})
		ui_end_node(ui_context)

		// Alpha bar: opaque (top) -> transparent over a checkerboard.
		if alpha {
			alpha_bar := ui_begin_node(ui_context, {key = "alpha", flags = {.Clickable}, size_mode = {.Fixed, .Fill}, size = {BAR, 0},
			                          shape = .Checker, color = UI_CHECKER_LIGHT, border_color = UI_CHECKER_DARK})
				opaque := ui_color_u8({color.r, color.g, color.b, 1})
				clear := opaque
				clear.a = 0
				ui_leaf(ui_context, {flags = {.Floating}, size_mode = {.Fill, .Fill}, shape = .Gradient_V, color = opaque, border_color = clear})

				alpha_rect := ui_prev_rect(ui_context, alpha_bar)

				if .Held in ui_interaction(ui_context, alpha_bar) && alpha_rect.h > 0 {
					color.a = 1 - clamp((interaction_state.input.mouse_pos.y - alpha_rect.y) / alpha_rect.h, 0, 1)
					changed = true
				}

				ui_leaf(ui_context, {flags = {.Floating}, offset = {-2, (1 - color.a) * alpha_rect.h - 1}, size_mode = {.Fixed, .Fixed}, size = {BAR + 4, 3}, color = {255, 255, 255, 255}})
			ui_end_node(ui_context)
		}
	ui_end_node(ui_context)

	if changed do color.rgb = ui_hsv_to_rgb(hsv^)

	// RGBA fields, 0..1 sRGB.
	ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, spacing = 4})

	for k in 0 ..< (4 if alpha else 3) {
		if ui_drag_float(ui_context, "rgba", &color[k], 0.002, 0, 1, decimals = 3, key_index = u64(k), tag = theme.axis[k]) do changed = true
	}

	ui_end_node(ui_context)

	// Hex code, editable.
	ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, spacing = 8})
		ui_leaf(ui_context, {size_mode = {.Fit, .Fill}, padding = 2, text = "Hex", font = theme.font, text_color = theme.text_dim})

		if ui_hex_field(ui_context, color, alpha) do changed = true
		// Preview: new color over a checkerboard.
		ui_color_swatch(ui_context, {size_mode = {.Fixed, .Fill}, size = {44, 0}}, ui_color_u8(color^))
	ui_end_node(ui_context)
	ui_end_node(ui_context)

	return
}

// Hex code field using the UI's internal edit buffer.
@(private)
ui_hex_field :: proc "contextless" (ui_context: ^Ui_Context, color: ^[4]f32, alpha: bool) -> (changed: bool) {
	theme := &ui_context.theme
	interaction_state := &ui_context.interaction
	node := ui_begin_node(ui_context, {key = "hex", flags = {.Clickable, .Clip_Children}, size_mode = {.Fill, .Fill}, padding = 6, radius = ui_context.theme.radius,
	                         font = theme.font, text_color = theme.text})

	id := ui_context.id[node]
	interaction := ui_interaction(ui_context, node)

	apply :: proc "contextless" (interaction_state: ^Ui_Interaction_State, color: ^[4]f32, alpha: bool) -> bool {
		edited_color := color^
		if !ui_parse_hex(string(interaction_state.edit_buf[:interaction_state.edit_len]), &edited_color) do return false
		if !alpha do edited_color.a = color.a

		color^ = edited_color
		return true
	}

	if interaction_state.edit_commit_id == id {
		if !interaction_state.edit_cancel && apply(interaction_state, color, alpha) do changed = true

		interaction_state.edit_commit_id, interaction_state.edit_cancel = UI_ID_NONE, false
	}

	if .Pressed in interaction && interaction_state.edit_id != id {
		buffer: [16]u8
		interaction_state.edit_len = copy(interaction_state.edit_buf[:], ui_format_hex(buffer[:], ui_color_u8(color^), alpha))
		interaction_state.edit_id, interaction_state.focus_id = id, id
		interaction_state.edit_anchor, interaction_state.edit_cursor = 0, interaction_state.edit_len
	}

	if interaction_state.edit_id == id {
		_, submitted := ui_text_edit_update(ui_context, node, interaction_state.edit_buf[:], &interaction_state.edit_len)

		if submitted {
			if apply(interaction_state, color, alpha) do changed = true

			interaction_state.edit_id, interaction_state.focus_id = UI_ID_NONE, UI_ID_NONE
		}
	}

	editing := interaction_state.edit_id == id
	ui_context.color[node] = theme.field_active if editing else (theme.field_hover if .Hovered in interaction else theme.field)
	ui_context.border_color[node], ui_context.border_width[node] = theme.accent, 1 if editing else 0

	if .Hovered in interaction || editing do ui_set_cursor(ui_context, .Text)

	if editing {
		text := string(interaction_state.edit_buf[:interaction_state.edit_len])
		ui_set_node_text(ui_context, node, text)
		ui_text_edit_decorate(ui_context, node, text)
	} else {
		buffer: [16]u8
		ui_set_node_text(ui_context, node, ui_format_hex(buffer[:], ui_color_u8(color^), alpha))
	}

	ui_end_node(ui_context)

	return
}
