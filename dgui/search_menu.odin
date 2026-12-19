package darkwings_dgui

// Search menu: a floating window with a title, a search field and one
// compact row per item (small icon, name, dim subtitle on the right). Used
// for "Add component", "Add node", "Create" lists. The caller owns the state
// (fixed capacity, no allocation), opens it at a screen point and declares
// the matching rows each frame between begin / end, optionally under section
// headers. One row is highlighted: Up / Down move it (the list scrolls to
// keep it visible), typing resets it to the first row, Enter picks it, a
// click picks the clicked row. Escape or a click outside closes the menu.

UI_SEARCH_MENU_SIZE :: [2]f32{320, 420}
UI_SEARCH_MENU_ROW_H :: 26
UI_SEARCH_MENU_ICON :: 18
UI_SEARCH_MENU_SUBTITLE_W :: 110
UI_SEARCH_MENU_HEADER_H :: 22
UI_SEARCH_FILTER_BYTES :: 64

Ui_Search_Menu :: struct {
	open:      bool,
	start:     bool, // focus the search field on the first frame
	submitted: bool, // Enter this frame: the highlighted row is picked
	follow:    bool, // the keyboard moved the highlight: scroll it into view
	pos:       [2]f32,

	node: Ui_Node, // window
	list: Ui_Node, // scroll container of the rows

	listed:      int, // rows declared this frame
	listed_last: int, // rows declared last frame (bounds the highlight)
	highlight:   int, // index of the highlighted row among the rows listed

	filter:      [UI_SEARCH_FILTER_BYTES]u8,
	filter_len:  int,
	filter_hash: u64, // detects a filter edit (the highlight returns to the first row)
}

ui_search_menu_open :: proc "contextless" (menu: ^Ui_Search_Menu, position: [2]f32) {
	menu.open, menu.start, menu.pos = true, true, position
	menu.node, menu.list = UI_NODE_NONE, UI_NODE_NONE
	menu.filter_len, menu.filter_hash = 0, 0
	menu.highlight, menu.listed_last = 0, 0
}

// Declares the window when open (close it with ui_search_menu_end). Returns
// false, declaring nothing, when closed or closing this frame. Declare after
// the panels so it stays on top.
ui_search_menu_begin :: proc "contextless" (ui_context: ^Ui_Context, menu: ^Ui_Search_Menu, key: string, title: string,
                                            hint := "Search...", size := UI_SEARCH_MENU_SIZE) -> bool {
	if !menu.open do return false

	interaction_state := &ui_context.interaction
	keys := interaction_state.input.keys_pressed

	if .Escape in keys {
		menu.open = false
		return false
	}

	if .Left in interaction_state.pressed && menu.node != UI_NODE_NONE {
		if rect := ui_prev_rect(ui_context, menu.node); rect.w > 0 && !ui_contains(rect, interaction_state.input.mouse_pos) {
			menu.open = false
			return false
		}
	}

	theme := &ui_context.theme
	root := ui_context.root_rect
	menu_position := [2]f32{
		clamp(menu.pos.x, root.x, max(root.x, root.x + root.w - size.x)),
		clamp(menu.pos.y, root.y, max(root.y, root.y + root.h - size.y)),
	}

	menu.node = ui_begin_node(ui_context, {key = key, flags = {.Window, .Clickable}, z = UI_Z_MAX, offset = menu_position, axis = .Vertical,
	                             size_mode = {.Fixed, .Fixed}, size = size, padding = 8, spacing = 6,
	                             color = theme.popup, border_color = theme.popup_border, border_width = 1, radius = ui_context.theme.radius + 1})
	ui_label(ui_context, title)

	end, _ := ui_edit_field(ui_context, "search_menu_filter", menu.filter[:], &menu.filter_len, start = menu.start, hint = hint)

	filter_hash := search_menu_hash(ui_search_menu_filter(menu))
	if filter_hash != menu.filter_hash do menu.highlight = 0
	menu.filter_hash = filter_hash

	last_row := max(menu.listed_last - 1, 0)
	if .Down in keys do menu.highlight, menu.follow = menu.highlight + 1, true
	if .Up in keys do menu.highlight, menu.follow = menu.highlight - 1, true
	menu.highlight = clamp(menu.highlight, 0, last_row)

	menu.start = false
	menu.submitted = end == .Submitted
	menu.listed = 0
	menu.list = ui_begin_scroll(ui_context, "search_menu_list", spacing = 1)

	return true
}

// The current search text.
ui_search_menu_filter :: proc "contextless" (menu: ^Ui_Search_Menu) -> string {
	return string(menu.filter[:menu.filter_len])
}

// True when `text` contains the search text (ASCII case-insensitive).
ui_search_menu_match :: proc "contextless" (menu: ^Ui_Search_Menu, text: string) -> bool {
	filter := ui_search_menu_filter(menu)
	if len(filter) == 0 do return true

	lower :: #force_inline proc "contextless" (character: u8) -> u8 { return character + 32 if character >= 'A' && character <= 'Z' else character }

	outer: for i in 0 ..= len(text) - len(filter) {
		for j in 0 ..< len(filter) do if lower(text[i + j]) != lower(filter[j]) do continue outer
		return true
	}

	return false
}

// Call once before the first matching item. Search bypasses closed groups
// without changing their state or adding headers to keyboard navigation.
ui_search_menu_group :: proc "contextless" (ctx: ^Ui_Context, menu: ^Ui_Search_Menu, key: u64, title: string,
                                           expanded: ^bool, right, down: Ui_Icon, color: Ui_Color) -> bool {
	if menu.filter_len > 0 {
		ui_search_menu_header(ctx, title)
		return true
	}
	index := menu.listed
	if menu.highlight == index {
		keys := ctx.interaction.input.keys_pressed
		if .Right in keys do expanded^ = true
		if .Left in keys do expanded^ = false
	}
	if ui_search_menu_row(ctx, menu, key, title, "", down if expanded^ else right, color) {
		expanded^ = !expanded^
		menu.highlight = index
		menu.submitted = false
		menu.start = true
	}
	return expanded^
}

// Section title above the rows that follow (not a row: never highlighted).
ui_search_menu_header :: proc "contextless" (ui_context: ^Ui_Context, text: string) {
	theme := &ui_context.theme
	ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fill, .Fixed}, size = {0, UI_SEARCH_MENU_HEADER_H}, padding = 4, text = text,
	              font = theme.font_bold, text_color = theme.text_dim})
}

// One row; true when picked (clicked, or highlighted when Enter is pressed).
// The caller closes the menu (`menu.open = false`) once it acts on a pick.
ui_search_menu_row :: proc "contextless" (ui_context: ^Ui_Context, menu: ^Ui_Search_Menu, key_index: u64, title: string,
                                          subtitle := "", icon: Ui_Icon = 0, icon_color: Ui_Color = {}) -> bool {
	theme := &ui_context.theme

	row_index := menu.listed
	menu.listed += 1
	highlighted := row_index == menu.highlight

	row := ui_begin_node(ui_context, {key = "search_menu_row", key_index = key_index, flags = {.Clickable}, axis = .Horizontal,
	                           size_mode = {.Fill, .Fixed}, size = {0, UI_SEARCH_MENU_ROW_H}, padding = 4, spacing = 8, radius = 3})

	interaction := ui_interaction(ui_context, row)
	ui_context.color[row] = theme.selection if highlighted else theme.hover if .Hovered in interaction else Ui_Color{}

	ui_leaf(ui_context, {size_mode = {.Fixed, .Fixed}, size = {UI_SEARCH_MENU_ICON, UI_SEARCH_MENU_ICON}, icon = icon, icon_color = icon_color,
	              text_align = .Center})
	ui_label(ui_context, title)

	if len(subtitle) > 0 {
		ui_leaf(ui_context, {flags = {.Ellipsis}, size_mode = {.Fixed, .Fixed}, size = {UI_SEARCH_MENU_SUBTITLE_W, theme.row_height}, padding = 2,
		              text = subtitle, font = theme.font, text_color = theme.text_dim, text_align = .End})
	}

	ui_end_node(ui_context)

	if highlighted && menu.follow do search_menu_scroll_into_view(ui_context, menu, row)

	return .Clicked in interaction || (highlighted && menu.submitted)
}

ui_search_menu_end :: proc "contextless" (ui_context: ^Ui_Context, menu: ^Ui_Search_Menu, empty_text := "No match") {
	if menu.listed == 0 do ui_label(ui_context, empty_text, dim = true)

	ui_end_node(ui_context) // list
	ui_end_node(ui_context) // window

	menu.listed_last = menu.listed
	menu.submitted = false
	menu.follow = false
}

// Scrolls the list so `row` (at its last-frame position) is fully visible.
// The arrange pass clamps the offset to the list's overflow.
@(private = "file")
search_menu_scroll_into_view :: proc "contextless" (ui_context: ^Ui_Context, menu: ^Ui_Search_Menu, row: Ui_Node) {
	row_rect, list_rect := ui_prev_rect(ui_context, row), ui_prev_rect(ui_context, menu.list)
	if row_rect.h <= 0 || list_rect.h <= 0 do return

	scroll := &ui_state(ui_context).scroll[ui_context.slot[menu.list]]

	if row_rect.y < list_rect.y {
		scroll.y -= list_rect.y - row_rect.y
	} else if row_rect.y + row_rect.h > list_rect.y + list_rect.h {
		scroll.y += row_rect.y + row_rect.h - (list_rect.y + list_rect.h)
	}
}

// FNV-1a of the search text (64-bit).
@(private = "file")
search_menu_hash :: proc "contextless" (text: string) -> u64 {
	hash := u64(0xcbf29ce484222325)
	for character in transmute([]u8)text do hash = (hash ~ u64(character)) * 0x100000001b3

	return hash
}
