package darkwings_dgui

// Interaction: stable IDs, persistent per-ID state, host input, hit-testing.
// Hybrid immediate / retained model (Phase 5 step 3):
// - The host declares the tree every frame. Each node gets a stable Ui_Id =
//   hash(parent id, key or sibling ordinal), so state survives across frames
//   without the host owning widget objects (immediate-mode identity, as in
//   Dear ImGui's ID stack, Omar Cornut).
// - State (last rect, scroll, open/closed) lives in an open-addressing hash
//   table (linear probing, power-of-two capacity, load <= 3/4). Two tables
//   are double-buffered: every frame the live entries are re-inserted into a
//   clean table, entries unseen for UI_STATE_KEEP_FRAMES are dropped. No
//   tombstones, no per-entry deletion, O(capacity) linear work per frame.
// - Hit-testing uses the PREVIOUS frame's layout with the CURRENT mouse
//   position (one frame of layout latency, invisible in practice; same
//   trade-off as Clay / egui), so a widget knows it was clicked while it is
//   being declared. The hit list follows the draw order, so the last hit
//   node under the cursor is the topmost one; only the topmost ROOT under the
//   cursor (window, popup or main tree) is hovered and scrolled.

Ui_Id :: distinct u64
UI_ID_NONE :: Ui_Id(0)

Ui_Mouse_Button :: enum u8 {
	Left,
	Right,
	Middle,
}
Ui_Mouse_Buttons :: bit_set[Ui_Mouse_Button; u8]

// Keys the UI reacts to (the host maps its own key codes).
Ui_Key :: enum u8 {
	Tab, Enter, Escape, Backspace, Delete,
	Left, Right, Up, Down, Home, End,
	A, C, D, F, V, X, Y, Z,
}
Ui_Keys :: bit_set[Ui_Key; u32]

Ui_Modifier :: enum u8 {
	Shift,
	Ctrl,
	Alt,
}
Ui_Modifiers :: bit_set[Ui_Modifier; u8]

UI_TEXT_INPUT_MAX :: 32

// Mouse cursor the UI asks the host to show this frame.
Ui_Cursor :: enum u8 {
	Arrow,
	Text,
	Hand,
	Resize_H,
	Resize_V,
}

UI_DOUBLE_CLICK_SECONDS :: 0.35
UI_DRAG_THRESHOLD       :: 3 // pixels before a press becomes a drag
UI_EDIT_CAPACITY        :: 256  // internal edit buffer (numeric fields, hex colors)
UI_CLIPBOARD_CAPACITY   :: 1024 // text copied this frame, handed to the host

// Flat per-frame input, filled by the host (no engine type crosses the boundary).
Ui_Input :: struct {
	time:         f64,              // seconds, monotonic (double clicks)
	clipboard:    string,           // host clipboard text, filled when Ctrl+V is pressed
	mouse_pos:    [2]f32,           // pixels, origin top-left
	mouse_down:   Ui_Mouse_Buttons, // held this frame (press / release derived by the UI)
	// Edges since the last frame the host saw, for a click whose press and
	// release both fell between two frames (`mouse_down` alone misses it).
	// Optional: hosts that leave them empty get presses derived from `mouse_down`.
	mouse_pressed:  Ui_Mouse_Buttons,
	mouse_released: Ui_Mouse_Buttons,
	wheel:        [2]f32,           // notches this frame, +y = scroll up
	keys_pressed: Ui_Keys,          // pressed this frame (auto-repeat included)
	modifiers:    Ui_Modifiers,
	text:         [UI_TEXT_INPUT_MAX]rune,
	text_count:   i32,
}

Ui_Interaction_Flag :: enum u8 {
	Hovered,  // cursor over the node (and no other node captures the mouse)
	Pressed,  // left button went down on it this frame
	Held,     // it holds the mouse capture (pressed earlier, not released yet)
	Released, // capture ended this frame (wherever the cursor is)
	Clicked,  // released over it after being pressed on it
	Focused,  // keyboard focus
	Double_Clicked,
	Right_Clicked, // right button went down over it (context menus)
}
Ui_Interaction :: bit_set[Ui_Interaction_Flag; u8]

Ui_State_Flag :: enum u8 {
	Open,   // tree nodes / collapsible headers
	At_End, // Scroll_Y node scrolled to its end (stick-to-end logs)
}
Ui_State_Flags :: bit_set[Ui_State_Flag; u8]

UI_STATE_KEEP_FRAMES :: 3600 // ~1 min at 60 Hz: collapsed subtrees keep their state
UI_SCROLL_STEP       :: 40   // pixels per wheel notch
UI_SCROLLBAR_WIDTH   :: 6
UI_SCROLLBAR_GRAB    :: 4    // extra grab width left of the thumb

// One state table (SoA). Slot i is empty when ids[i] == UI_ID_NONE.
Ui_State_Table :: struct {
	ids:        []Ui_Id,
	rect:       []Ui_Rect, // rect of the last frame the ID was laid out
	scroll:     [][2]f32,
	flags:      []Ui_State_Flags,
	last_frame: []u32,
	count:      i32,
	mask:       u32, // capacity - 1
}

Ui_Hit_Kind :: enum u8 {
	Click,  // clickable node: hover, press, click
	Scroll, // Scroll_Y container: wheel target
	Block,  // window / popup root: hides what is behind it
	Scrollbar, // scroll container's thumb (same id as the container): drag to scroll
}

// Interaction state carried across frames.
Ui_Interaction_State :: struct {
	frame:       u32,
	input:       Ui_Input,
	prev_down:   Ui_Mouse_Buttons,
	prev_mouse:  [2]f32,
	pressed:     Ui_Mouse_Buttons, // went down this frame
	released:    Ui_Mouse_Buttons, // went up this frame
	hover_id:    Ui_Id,
	hover_since: f64, // input.time when hover_id last changed (tooltip delay)
	active_id:   Ui_Id, // mouse capture (left button)
	focus_id:    Ui_Id,
	clicked_id:  Ui_Id, // this frame
	released_id: Ui_Id, // this frame
	drag_origin: [2]f32,
	state_dropped: i32, // IDs that found no state slot (table full)
	hover_layer: u8,
	hover_root:  Ui_Id, // root (main tree, window, popup) topmost under the cursor
	drag_moved:  bool, // the capture moved more than UI_DRAG_THRESHOLD since the press
	double_clicked_id: Ui_Id,
	right_clicked_id:  Ui_Id,
	last_click_id:     Ui_Id,
	last_click_time:   f64,
	// Popups: one open at a time, owned by the widget that opened it.
	popup_id:    Ui_Id,
	popup_hsv:   [3]f32, // color picker: hue kept while saturation / value are 0
	// Text editing: one field edits at a time (the focused one).
	edit_id:        Ui_Id,  // field currently editing
	edit_commit_id: Ui_Id,  // field whose edit ended (focus lost / Enter): apply this frame
	edit_cancel:    bool,   // ended with Escape: discard instead of applying
	escape_used:    bool,   // this frame's Escape canceled an edit or closed a popup (modals ignore it)
	edit_cursor:    int,    // byte offsets into the edited text
	edit_anchor:    int,
	edit_buf:       [UI_EDIT_CAPACITY]u8, // for fields without a host buffer
	edit_len:       int,
	cursor:         Ui_Cursor,
	clipboard_out:     [UI_CLIPBOARD_CAPACITY]u8,
	clipboard_out_len: int,
	clipboard_out_set: bool,
	// Hit list of the previous layout, in draw order: clickable nodes and
	// scroll containers with their visible (clipped) rect.
	hit_ids:     []Ui_Id,
	hit_rects:   []Ui_Rect,
	hit_kind:    []Ui_Hit_Kind,
	hit_layer:   []u8,
	hit_root:    []Ui_Id,
	hit_ratio:   []f32, // Scrollbar hits: scroll pixels per thumb pixel
	hit_count:   i32,
	// Scrollbar drag: container being dragged and its scroll / thumb ratio.
	sb_id:       Ui_Id,
	sb_ratio:    f32,
}

// =============================================================================
// IDs
// =============================================================================

UI_ID_SEED :: Ui_Id(0x9E37_79B9_7F4A_7C15)

// FNV-1a 64 over the key bytes (Fowler, Noll, Vo), seeded with the parent's
// id, then mixed with an integer discriminator through the splitmix64
// finalizer (Steele et al. 2014) for good avalanche on sequential indices.
ui_hash_id :: proc "contextless" (seed: Ui_Id, key: string, index: u64) -> Ui_Id {
	hash := u64(seed) ~ 0xCBF2_9CE4_8422_2325

	for i in 0 ..< len(key) {
		hash = (hash ~ u64(key[i])) * 0x0000_0100_0000_01B3
	}

	hash ~= index + 0x9E37_79B9_7F4A_7C15
	hash = (hash ~ (hash >> 30)) * 0xBF58_476D_1CE4_E5B9
	hash = (hash ~ (hash >> 27)) * 0x94D0_49BB_1331_11EB
	hash ~= hash >> 31

	return Ui_Id(hash | 1) // never UI_ID_NONE
}

// =============================================================================
// State table
// =============================================================================

@(private)
ui_state_find_or_insert :: proc "contextless" (table: ^Ui_State_Table, id: Ui_Id) -> (slot: i32, inserted: bool) {
	i := u32(id) & table.mask

	for {
		current := table.ids[i]
		if current == id do return i32(i), false

		if current == UI_ID_NONE {
			if u32(table.count + 1) * 4 > (table.mask + 1) * 3 do return -1, false // keep load <= 3/4

			table.ids[i] = id
			table.count += 1
			return i32(i), true
		}

		i = (i + 1) & table.mask
	}
}

// Re-inserts the live entries of `src` into the cleared `dst`.
@(private)
ui_state_rebuild :: proc "contextless" (destination, source: ^Ui_State_Table, frame: u32) {
	for &id in destination.ids do id = UI_ID_NONE
	destination.count = 0

	for i in 0 ..= source.mask {
		id := source.ids[i]
		if id == UI_ID_NONE || frame - source.last_frame[i] > UI_STATE_KEEP_FRAMES do continue

		slot, _ := ui_state_find_or_insert(destination, id)
		if slot < 0 do break

		destination.rect[slot]       = source.rect[i]
		destination.scroll[slot]     = source.scroll[i]
		destination.flags[slot]      = source.flags[i]
		destination.last_frame[slot] = source.last_frame[i]
	}
}

// Live state table of this frame.
ui_state :: #force_inline proc "contextless" (ui_context: ^Ui_Context) -> ^Ui_State_Table {
	return &ui_context.tables[ui_context.table_index]
}

// =============================================================================
// Frame input
// =============================================================================

@(private)
ui_contains :: #force_inline proc "contextless" (r: Ui_Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h
}

// Runs at the start of the frame: state table swap, mouse transitions,
// hit-test against the previous layout, capture / focus / click, wheel.
@(private)
ui_process_input :: proc "contextless" (ui_context: ^Ui_Context, input: Ui_Input) {
	interaction_state := &ui_context.interaction
	interaction_state.frame += 1
	interaction_state.prev_mouse = interaction_state.input.mouse_pos
	interaction_state.prev_down  = interaction_state.input.mouse_down
	interaction_state.input      = input
	interaction_state.pressed    = (input.mouse_down - interaction_state.prev_down) + input.mouse_pressed
	interaction_state.released   = (interaction_state.prev_down - input.mouse_down) + input.mouse_released
	interaction_state.clicked_id  = UI_ID_NONE
	interaction_state.released_id = UI_ID_NONE
	interaction_state.double_clicked_id = UI_ID_NONE
	interaction_state.right_clicked_id = UI_ID_NONE
	interaction_state.cursor = .Arrow
	interaction_state.clipboard_out_set = false

	source := &ui_context.tables[ui_context.table_index]

	ui_context.table_index ~= 1
	ui_state_rebuild(&ui_context.tables[ui_context.table_index], source, interaction_state.frame)

	state := ui_state(ui_context)

	// Topmost clickable / innermost scroll container under the cursor, both
	// inside the topmost root under it: a window or popup hides everything
	// behind it (no hover, no wheel scrolling through it).
	hover, scroll_target, top_root := UI_ID_NONE, UI_ID_NONE, UI_ID_NONE
	bar_id, bar_ratio := UI_ID_NONE, f32(0)
	top_layer := -1

	for i := interaction_state.hit_count - 1; i >= 0; i -= 1 {
		if !ui_contains(interaction_state.hit_rects[i], input.mouse_pos) do continue
		if top_layer < 0 do top_layer, top_root = int(interaction_state.hit_layer[i]), interaction_state.hit_root[i]
		if interaction_state.hit_root[i] != top_root do continue

		switch interaction_state.hit_kind[i] {
		case .Click:  if hover == UI_ID_NONE do hover = interaction_state.hit_ids[i]
		case .Scroll: if scroll_target == UI_ID_NONE do scroll_target = interaction_state.hit_ids[i]
		case .Scrollbar: if bar_id == UI_ID_NONE do bar_id, bar_ratio = interaction_state.hit_ids[i], interaction_state.hit_ratio[i]
		case .Block:
		}

		if hover != UI_ID_NONE && scroll_target != UI_ID_NONE && bar_id != UI_ID_NONE do break
	}

	interaction_state.hover_layer = u8(max(top_layer, 0))
	interaction_state.hover_root  = top_root

	if interaction_state.active_id != UI_ID_NONE {
		delta := input.mouse_pos - interaction_state.drag_origin
		if abs(delta.x) > UI_DRAG_THRESHOLD || abs(delta.y) > UI_DRAG_THRESHOLD do interaction_state.drag_moved = true
	}

	// While a node holds the capture, no other node is hovered.
	if interaction_state.active_id != UI_ID_NONE && hover != interaction_state.active_id do hover = UI_ID_NONE

	if hover != interaction_state.hover_id do interaction_state.hover_since = input.time

	interaction_state.hover_id = hover

	if .Right in interaction_state.pressed do interaction_state.right_clicked_id = hover

	// Both edges in one frame: a tap (up before) presses then releases; a
	// held button released and pressed again (fast double click) releases
	// the old capture first.
	release_first := .Left in interaction_state.prev_down
	if release_first do ui_release_left(interaction_state, hover)

	if .Left in interaction_state.pressed {
		// Clicking outside the open popup (and not on its owner) closes it.
		if interaction_state.popup_id != UI_ID_NONE && top_layer < UI_LAYER_POPUP && hover != interaction_state.popup_id do interaction_state.popup_id = UI_ID_NONE

		if hover != UI_ID_NONE && hover == interaction_state.last_click_id && input.time - interaction_state.last_click_time < UI_DOUBLE_CLICK_SECONDS {
			interaction_state.double_clicked_id = hover
			interaction_state.last_click_id = UI_ID_NONE
		} else {
			interaction_state.last_click_id, interaction_state.last_click_time = hover, input.time
		}

		interaction_state.sb_id, interaction_state.sb_ratio = bar_id, bar_ratio // grabbing a scrollbar thumb
		interaction_state.active_id   = hover
		interaction_state.drag_origin = input.mouse_pos
		interaction_state.drag_moved  = false
		// The drag delta starts at the press: motion before it is not dragged.
		interaction_state.prev_mouse  = input.mouse_pos
		// Clicks inside the edited field keep editing (cursor placement).
		if interaction_state.edit_id == UI_ID_NONE || hover != interaction_state.edit_id do interaction_state.focus_id = hover
	}

	if !release_first do ui_release_left(interaction_state, hover)

	interaction_state.escape_used = false

	if .Escape in input.keys_pressed {
		if interaction_state.edit_id != UI_ID_NONE {
			interaction_state.edit_cancel, interaction_state.escape_used = true, true
		} else if interaction_state.popup_id != UI_ID_NONE {
			interaction_state.popup_id, interaction_state.escape_used = UI_ID_NONE, true
		}

		interaction_state.focus_id = UI_ID_NONE
	}

	// Focus left the edited field: the field applies (or cancels) its edit
	// when it is declared this frame.
	if interaction_state.edit_id != UI_ID_NONE && interaction_state.focus_id != interaction_state.edit_id {
		interaction_state.edit_commit_id = interaction_state.edit_id
		interaction_state.edit_id = UI_ID_NONE
	}

	// Thumb drag: the offset follows the mouse until the button is released.
	if .Left not_in input.mouse_down do interaction_state.sb_id = UI_ID_NONE

	if interaction_state.sb_id != UI_ID_NONE {
		if slot, _ := ui_state_find_or_insert(state, interaction_state.sb_id); slot >= 0 {
			scroll_delta := input.mouse_pos.y - interaction_state.prev_mouse.y
			state.scroll[slot].y += scroll_delta * interaction_state.sb_ratio // clamped by the arrange pass

			if scroll_delta < 0 do state.flags[slot] -= {.At_End}
		}
	}

	if input.wheel.y != 0 && scroll_target != UI_ID_NONE {
		if slot, _ := ui_state_find_or_insert(state, scroll_target); slot >= 0 {
			state.scroll[slot].y -= input.wheel.y * UI_SCROLL_STEP // clamped by the arrange pass
			// Scrolling up leaves the end: stick-to-end lists must stop following.
			if input.wheel.y > 0 do state.flags[slot] -= {.At_End}
		}
	}
}

// Ends the left-button capture: released_id, and clicked_id when the cursor
// is still over the pressed node.
@(private = "file")
ui_release_left :: proc "contextless" (interaction_state: ^Ui_Interaction_State, hover: Ui_Id) {
	if .Left not_in interaction_state.released || interaction_state.active_id == UI_ID_NONE do return

	interaction_state.released_id = interaction_state.active_id
	if hover == interaction_state.active_id do interaction_state.clicked_id = interaction_state.active_id

	interaction_state.active_id = UI_ID_NONE
}

// =============================================================================
// Queries (valid while declaring: they use this frame's input)
// =============================================================================

ui_interaction :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> Ui_Interaction {
	if node < 0 || i32(node) >= ui_context.node_count do return {} // NONE, or a stale index from an earlier frame

	interaction_state := &ui_context.interaction
	id := ui_context.id[node]
	flags: Ui_Interaction
	if id == interaction_state.hover_id    do flags += {.Hovered}
	if id == interaction_state.active_id   do flags += {.Held}
	if id == interaction_state.focus_id    do flags += {.Focused}
	if id == interaction_state.clicked_id  do flags += {.Clicked}
	if id == interaction_state.released_id do flags += {.Released}
	if id == interaction_state.active_id && .Left in interaction_state.pressed do flags += {.Pressed}
	if id == interaction_state.double_clicked_id do flags += {.Double_Clicked}
	if id == interaction_state.right_clicked_id do flags += {.Right_Clicked}

	return flags
}

ui_clicked :: #force_inline proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> bool {
	return .Clicked in ui_interaction(ui_context, node)
}

// Mouse motion this frame while `node` holds the capture (drag widgets).
ui_drag_delta :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> [2]f32 {
	interaction_state := &ui_context.interaction
	if node == UI_NODE_NONE || ui_context.id[node] != interaction_state.active_id || interaction_state.active_id == UI_ID_NONE do return {}

	return interaction_state.input.mouse_pos - interaction_state.prev_mouse
}

ui_input :: #force_inline proc "contextless" (ui_context: ^Ui_Context) -> ^Ui_Input {
	return &ui_context.interaction.input
}

// True when the UI owns the mouse this frame: a node is hovered or holds
// the capture, or the cursor is over a window / popup. The host routes the
// mouse to the scene otherwise.
ui_wants_mouse :: #force_inline proc "contextless" (ui_context: ^Ui_Context) -> bool {
	interaction_state := &ui_context.interaction

	return interaction_state.hover_id != UI_ID_NONE || interaction_state.active_id != UI_ID_NONE || interaction_state.hover_layer > UI_LAYER_MAIN
}

// Root topmost under the cursor this frame (compare with ui_context.id of a root
// node, e.g. to raise a window when it is pressed).
ui_hover_root :: #force_inline proc "contextless" (ui_context: ^Ui_Context) -> Ui_Id {
	return ui_context.interaction.hover_root
}

// Persistent open / closed flag of a node with state (tree nodes, headers).
ui_is_open :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> bool {
	if node == UI_NODE_NONE || ui_context.slot[node] < 0 do return false

	return .Open in ui_state(ui_context).flags[ui_context.slot[node]]
}

ui_set_open :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node, open: bool) {
	if node == UI_NODE_NONE || ui_context.slot[node] < 0 do return

	flags := &ui_state(ui_context).flags[ui_context.slot[node]]
	if open do flags^ += {.Open}
	else do flags^ -= {.Open}
}

ui_set_focus :: #force_inline proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) {
	ui_context.interaction.focus_id = ui_context.id[node] if node != UI_NODE_NONE else UI_ID_NONE
}

// True when a text field has the keyboard: the host should not run its own
// shortcuts on typed keys.
ui_wants_keyboard :: #force_inline proc "contextless" (ui_context: ^Ui_Context) -> bool {
	return ui_context.interaction.edit_id != UI_ID_NONE
}

// Cursor requested by the widgets this frame.
ui_cursor :: #force_inline proc "contextless" (ui_context: ^Ui_Context) -> Ui_Cursor {
	return ui_context.interaction.cursor
}

ui_set_cursor :: #force_inline proc "contextless" (ui_context: ^Ui_Context, cursor: Ui_Cursor) {
	ui_context.interaction.cursor = cursor
}

// Text copied / cut this frame (the host puts it on the OS clipboard).
ui_clipboard_out :: proc "contextless" (ui_context: ^Ui_Context) -> (text: string, ok: bool) {
	interaction_state := &ui_context.interaction
	if !interaction_state.clipboard_out_set do return "", false

	return string(interaction_state.clipboard_out[:interaction_state.clipboard_out_len]), true
}

// Last frame's rect of a node with state (for widgets mapping the mouse
// onto their area while being declared, e.g. color pickers, sliders).
ui_prev_rect :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> Ui_Rect {
	if node == UI_NODE_NONE || ui_context.slot[node] < 0 do return {}

	return ui_state(ui_context).rect[ui_context.slot[node]]
}

ui_popup_open :: #force_inline proc "contextless" (ui_context: ^Ui_Context, owner: Ui_Node) -> bool {
	return owner != UI_NODE_NONE && ui_context.interaction.popup_id == ui_context.id[owner]
}

ui_open_popup :: proc "contextless" (ui_context: ^Ui_Context, owner: Ui_Node) {
	if owner != UI_NODE_NONE do ui_context.interaction.popup_id = ui_context.id[owner]
}

ui_close_popup :: #force_inline proc "contextless" (ui_context: ^Ui_Context) {
	ui_context.interaction.popup_id = UI_ID_NONE
}
