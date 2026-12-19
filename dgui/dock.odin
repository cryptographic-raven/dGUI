package darkwings_dgui

// Docking, after the Dear ImGui docking branch (Omar Cornut): tool windows
// live as tabs in the leaves of a binary dock tree (splits + tab bars);
// dragging a tab out of its bar tears the window off into a floating window
// (a Window root drawn above the main tree), dragging a floating window over
// a leaf shows drop targets (center = tab, left / right / top / bottom =
// split). Floating windows are dock trees themselves.
//
// Data layout: everything lives in one fixed-capacity, pointer-free struct
// owned by the host (no allocation). The persistent part (Ui_Dock_Layout) is
// plain old data: saving the layout is a header + a byte copy. Trees are SoA
// arrays indexed by i16; the handful of nodes / windows (<= 64 / 32) makes
// linear scans cheaper than maintaining per-leaf lists.
//
// Frame flow (host side):
//   ui_dock_space(ctx, d)                       // where the dock space goes
//   if n := ui_dock_window_begin(ctx, d, "Inspector", "Inspector"); n != UI_NODE_NONE {
//       ... content ...
//       ui_dock_window_end(ctx)
//   }
//   ui_dock_end(ctx, d)                         // drag & drop, drop targets
// The dock tree is declared first, each window's content is then appended to
// its content node with ui_push_parent. Structural edits (tear-off, docking,
// reordering) happen in ui_dock_end, after the declaration, so the declared
// tree always matches one consistent dock state (one frame of latency).

UI_DOCK_NODES_MAX   :: 64
UI_DOCK_WINDOWS_MAX :: 32
UI_DOCK_ROOTS_MAX   :: 16 // root 0 = the host's dock space, the others float
UI_DOCK_TITLE_MAX   :: 32
UI_DOCK_NONE        :: i16(-1)

UI_DOCK_TAB_HEIGHT     :: 24
UI_DOCK_UNDOCK_MARGIN  :: 12  // pixels the cursor may leave the tab bar before a tab tears off
UI_DOCK_TARGET_SIZE    :: 28  // drop target squares
UI_DOCK_TARGET_GAP     :: 4
UI_DOCK_GRIP           :: 5   // floating window resize strips
UI_DOCK_FLOAT_MIN      :: [2]f32{160, 90}
UI_DOCK_SPLIT_MIN      :: 60  // pixels kept for each side of a split

UI_DOCK_LAYOUT_MAGIC   :: u32(0x4B43_4F44) // "DOCK"
UI_DOCK_LAYOUT_VERSION :: u32(1)

Ui_Dock_Node_Kind :: enum u8 {
	Free,
	Leaf,  // tab bar + content of its active window
	Split, // two children along `axis`, child 0 takes `ratio` of the space
}

Ui_Dock_Target :: enum u8 {
	None,
	Center, // add as tabs
	Left,
	Right,
	Top,
	Bottom,
}

Ui_Dock_Placement :: enum u8 {
	Docked,   // first seen / reopened: attached to the main dock space
	Floating, // first seen: closed; reopened: floating dockable window (not docked onto main)
}

// Persistent dock state: POD, saved / restored as raw bytes.
Ui_Dock_Layout :: struct {
	// Dock tree nodes (SoA).
	node_kind:        [UI_DOCK_NODES_MAX]Ui_Dock_Node_Kind,
	node_axis:        [UI_DOCK_NODES_MAX]Ui_Axis,
	node_parent:      [UI_DOCK_NODES_MAX]i16,
	node_child:       [UI_DOCK_NODES_MAX][2]i16,
	node_ratio:       [UI_DOCK_NODES_MAX]f32, // split: share of child 0
	node_active:      [UI_DOCK_NODES_MAX]i16, // leaf: window shown
	// Tool windows (SoA), identified by the hash of their key.
	window_count:     i32,
	window_id:        [UI_DOCK_WINDOWS_MAX]Ui_Id,
	window_node:      [UI_DOCK_WINDOWS_MAX]i16, // leaf holding the window
	window_order:     [UI_DOCK_WINDOWS_MAX]i16, // tab order inside the leaf
	window_title_len: [UI_DOCK_WINDOWS_MAX]u8,
	window_title:     [UI_DOCK_WINDOWS_MAX][UI_DOCK_TITLE_MAX]u8,
	// Roots: 0 = dock space (placed by the host's layout), others float.
	root_node:        [UI_DOCK_ROOTS_MAX]i16, // UI_DOCK_NONE = free slot
	root_rect:        [UI_DOCK_ROOTS_MAX]Ui_Rect,
	root_z:           [UI_DOCK_ROOTS_MAX]u16,
	z_top:            u16,
	focus_node:       i16, // leaf last clicked (accent on its active tab)
}

Ui_Dock_Drag :: enum u8 {
	None,
	Tab,  // a tab is held: reorders inside its bar, tears off when leaving it
	Root, // a floating window is moved (drop targets shown)
}

Ui_Dock :: struct {
	using layout:    Ui_Dock_Layout,
	// Optional host icons. Maximizing changes only the displayed rectangle,
	// leaving the saved size and position available for Restore.
	close_icon, maximize_icon, restore_icon: Ui_Icon,
	maximized: [UI_DOCK_ROOTS_MAX]bool,
	close_window: i16,
	// Frame state (rebuilt by the declaration, never saved).
	frame:           u32,
	frames_declared: u32, // ui_dock_space calls since init / load (saturates at 2): grace frame of unseen windows
	window_seen:      [UI_DOCK_WINDOWS_MAX]u32,               // frame the host last declared the window
	window_placement: [UI_DOCK_WINDOWS_MAX]Ui_Dock_Placement, // default placement on first declaration / reopen
	window_content:   [UI_DOCK_WINDOWS_MAX]Ui_Node,           // content node of shown windows this frame
	window_icon:     [UI_DOCK_WINDOWS_MAX]Ui_Icon, // tab icon, from the last declaration
	window_tab_rect: [UI_DOCK_WINDOWS_MAX]Ui_Rect, // previous frame
	node_rect:       [UI_DOCK_NODES_MAX]Ui_Rect,   // leaf rects, previous frame
	node_bar_rect:   [UI_DOCK_NODES_MAX]Ui_Rect,
	root_ui:         [UI_DOCK_ROOTS_MAX]Ui_Node,
	space_rect:      Ui_Rect, // dock space, previous frame
	// Drag & drop.
	press_window:    i16, // tab pressed during the declaration
	press_root:      i16, // floating window bar pressed during the declaration
	drag:            Ui_Dock_Drag,
	drag_window:     i16,
	drag_root:       i16,
	drag_origin:     [2]f32,
	drag_grab:       [2]f32, // cursor - dragged origin
	target_node:     i16,
	target:          Ui_Dock_Target,
}

// =============================================================================
// Building (host: default layout, before the first frame)
// =============================================================================

// Empty dock: the dock space holds one empty leaf.
ui_dock_init :: proc "contextless" (dock: ^Ui_Dock) {
	dock^ = {}
	for i in 0 ..< UI_DOCK_NODES_MAX do ui_dock_node_reset(dock, i16(i), .Free)
	for &root in dock.root_node do root = UI_DOCK_NONE
	dock.root_node[0] = ui_dock_alloc_node(dock)
	dock.focus_node = UI_DOCK_NONE
	ui_dock_reset_frame(dock)
}

// Leaf at the top of the dock space (the starting point of a default layout).
ui_dock_space_node :: #force_inline proc "contextless" (dock: ^Ui_Dock) -> i16 {
	return dock.root_node[0]
}

// Splits leaf `node` along `axis`: its windows go to `first` (left / top),
// `first` takes `ratio` of the space. Returns UI_DOCK_NONE x2 when full.
ui_dock_split :: proc "contextless" (dock: ^Ui_Dock, node: i16, axis: Ui_Axis, ratio: f32) -> (first, second: i16) {
	if !ui_dock_valid(node) || dock.node_kind[node] != .Leaf do return UI_DOCK_NONE, UI_DOCK_NONE

	first_child := ui_dock_alloc_node(dock)
	second_child := ui_dock_alloc_node(dock)

	if first_child == UI_DOCK_NONE || second_child == UI_DOCK_NONE {
		if first_child != UI_DOCK_NONE do ui_dock_node_reset(dock, first_child, .Free)

		return UI_DOCK_NONE, UI_DOCK_NONE
	}

	for window in 0 ..< dock.window_count do if dock.window_node[window] == node do dock.window_node[window] = first_child
	dock.node_active[first_child] = dock.node_active[node]
	dock.node_kind[node]   = .Split
	dock.node_axis[node]   = axis
	dock.node_ratio[node]  = clamp(ratio, 0.05, 0.95)
	dock.node_child[node]  = {first_child, second_child}
	dock.node_active[node] = UI_DOCK_NONE
	dock.node_parent[first_child], dock.node_parent[second_child] = node, node

	return first_child, second_child
}

// Registers a window as a tab of leaf `node` (the host's default layout).
ui_dock_add_window :: proc "contextless" (dock: ^Ui_Dock, node: i16, key: string, title: string) -> i16 {
	if !ui_dock_valid(node) || dock.node_kind[node] != .Leaf do return UI_DOCK_NONE

	window := ui_dock_find_window(dock, ui_dock_window_id(key))
	if window == UI_DOCK_NONE do window = ui_dock_register(dock, key)
	if window == UI_DOCK_NONE do return UI_DOCK_NONE
	if dock.window_node[window] != UI_DOCK_NONE do ui_dock_remove_window(dock, window)

	ui_dock_set_title(dock, window, title)
	ui_dock_attach(dock, window, node)

	return window
}

// Leaf holding window `key`, UI_DOCK_NONE when the layout has no such window
// (e.g. a saved layout older than the window) or it floats.
ui_dock_window_leaf :: proc "contextless" (dock: ^Ui_Dock, key: string) -> i16 {
	window := ui_dock_find_window(dock, ui_dock_window_id(key))
	if window == UI_DOCK_NONE do return UI_DOCK_NONE

	node := dock.window_node[window]
	if !ui_dock_valid(node) || dock.node_kind[node] != .Leaf do return UI_DOCK_NONE

	return node
}

// Registered in the layout, open or closed (a saved layout keeps closed
// windows registered, so they stay closed across sessions).
ui_dock_window_known :: proc "contextless" (dock: ^Ui_Dock, key: string) -> bool {
	return ui_dock_find_window(dock, ui_dock_window_id(key)) != UI_DOCK_NONE
}

ui_dock_window_index :: proc "contextless" (dock: ^Ui_Dock, key: string) -> i16 {
	return ui_dock_find_window(dock, ui_dock_window_id(key))
}

ui_dock_hide_window :: proc "contextless" (dock: ^Ui_Dock, key: string) {
	window := ui_dock_find_window(dock, ui_dock_window_id(key))
	if window != UI_DOCK_NONE do ui_dock_set_window_open(dock, int(window), false)
}

// Registered and open: a tab of a leaf (shown or not) or a floating window.
ui_dock_window_open :: proc "contextless" (dock: ^Ui_Dock, key: string) -> bool {
	window := ui_dock_find_window(dock, ui_dock_window_id(key))

	return window != UI_DOCK_NONE && dock.window_node[window] != UI_DOCK_NONE
}

// Host "Windows" menu, by window index in [0, dock.window_count): the title and
// open state of window `window`; `declared` is false when the host stopped
// declaring it (e.g. a panel of an unloaded module).
ui_dock_window_info :: proc "contextless" (dock: ^Ui_Dock, window: int) -> (title: string, open: bool, declared: bool) {
	if window < 0 || window >= int(dock.window_count) do return

	seen := dock.window_seen[window]

	return ui_dock_title(dock, i16(window)), dock.window_node[window] != UI_DOCK_NONE, seen != 0 && dock.frame - seen <= 1
}

// Closes window `window` (it stays registered, hidden) or reopens it:
// `.Docked` attaches to the dock space's first leaf; `.Floating` opens as a
// centered floating dockable window (falling back to the dock space if all
// floating root slots are full).
ui_dock_set_window_open :: proc "contextless" (dock: ^Ui_Dock, window: int, open: bool) {
	if window < 0 || window >= int(dock.window_count) || (dock.window_node[window] != UI_DOCK_NONE) == open do return

	if open {
		if dock.window_placement[window] == .Floating {
			if ui_dock_undock(dock, i16(window), ui_dock_float_rect(dock)) != UI_DOCK_NONE do return
		}

		ui_dock_attach(dock, i16(window), ui_dock_first_leaf(dock, dock.root_node[0]))
	} else {
		ui_dock_remove_window(dock, i16(window))
	}
}

// Brings window `key` to the front: reopened when closed, made the shown tab
// of its leaf, its floating window raised. False when the layout does not
// know it yet (it appears, shown, the first time it is declared).
ui_dock_show_window :: proc "contextless" (dock: ^Ui_Dock, key: string) -> bool {
	window := ui_dock_find_window(dock, ui_dock_window_id(key))
	if window == UI_DOCK_NONE do return false

	leaf := dock.window_node[window]

	if !ui_dock_valid(leaf) {
		ui_dock_set_window_open(dock, int(window), true)
		return true
	}

	dock.node_active[leaf] = window

	if root := ui_dock_root_of(dock, leaf); root > 0 do ui_dock_raise(dock, root)

	return true
}

// =============================================================================
// Declaration (every frame)
// =============================================================================

// Declares the dock space (a Fill node at the current position of the
// host's tree) and the floating windows. Returns the dock space node.
ui_dock_space :: proc "contextless" (ui_context: ^Ui_Context, dock: ^Ui_Dock) -> Ui_Node {
	ui_dock_reset_frame(dock)
	dock.frame = ui_context.interaction.frame
	if dock.frames_declared < 2 do dock.frames_declared += 1

	space := ui_begin_node(ui_context, {key = "dock_space", size_mode = {.Fill, .Fill}})
	dock.space_rect = ui_prev_rect(ui_context, space)
	dock.root_ui[0] = space
	ui_dock_declare_node(ui_context, dock, dock.root_node[0], 0, 1)
	ui_end_node(ui_context)

	theme := &ui_context.theme

	// Keep absent modules in the saved layout without covering the workspace.
	visible: [UI_DOCK_ROOTS_MAX]bool
	for i in 0 ..< i16(dock.window_count) {
		if dock.window_node[i] == UI_DOCK_NONE || !ui_dock_window_alive(dock, i) do continue
		if root := ui_dock_root_of(dock, dock.window_node[i]); root > 0 do visible[root] = true
	}
	for root in 1 ..< i16(UI_DOCK_ROOTS_MAX) {
		if !visible[root] do continue

		if !dock.maximized[root] do ui_dock_clamp_float(dock, root)

		rect := ui_dock_display_rect(dock, root)
		window := ui_begin_node(ui_context, {
			key = "dock_window", key_index = u64(root), flags = {.Window, .Clip_Children}, z = dock.root_z[root],
			offset = {rect.x, rect.y}, size_mode = {.Fixed, .Fixed}, size = {rect.w, rect.h},
			axis = .Vertical, padding = 1, color = theme.panel, border_color = theme.popup_border, border_width = 1, radius = theme.radius + 1,
		})
		dock.root_ui[root] = window
		ui_dock_declare_node(ui_context, dock, dock.root_node[root], root, 1)
		if !dock.maximized[root] do ui_dock_resize_grips(ui_context, dock, root)
		ui_end_node(ui_context)
	}

	return space
}

// Opens the content of window `key` when it is the shown tab of its leaf:
// returns its content node (already pushed as parent, close it with
// ui_dock_window_end) or UI_NODE_NONE (hidden tab: declare nothing).
// A `.Docked` window seen for the first time is added to the dock space;
// a `.Floating` window is registered closed and opens floating when shown.
// `transparent`: no background (e.g. a 3D viewport showing through).
ui_dock_window_begin :: proc "contextless" (ui_context: ^Ui_Context, dock: ^Ui_Dock, key: string, title: string,
                                            transparent := false, icon: Ui_Icon = 0, placement: Ui_Dock_Placement = .Docked) -> Ui_Node {
	window := ui_dock_find_window(dock, ui_dock_window_id(key))

	if window == UI_DOCK_NONE {
		window = ui_dock_register(dock, key)
		if window == UI_DOCK_NONE do return UI_NODE_NONE

		if placement == .Docked {
			ui_dock_attach(dock, window, ui_dock_first_leaf(dock, dock.root_node[0]))
		}
	}

	dock.window_placement[window] = placement
	ui_dock_set_title(dock, window, title)
	dock.window_icon[window] = icon
	dock.window_seen[window] = dock.frame

	node := dock.window_content[window]
	if node == UI_NODE_NONE do return UI_NODE_NONE
	if transparent do ui_context.color[node] = {}

	ui_push_parent(ui_context, node)

	return node
}

ui_dock_window_end :: #force_inline proc "contextless" (ui_context: ^Ui_Context) {
	ui_end_node(ui_context)
}

// After the windows: starts / continues / ends drags (tear-off, moving,
// docking, tab reordering), raises pressed floating windows, and declares the
// drop target overlay. Call before ui_layout_system.
ui_dock_end :: proc "contextless" (ui_context: ^Ui_Context, dock: ^Ui_Dock) {
	interaction_state := &ui_context.interaction
	mouse := interaction_state.input.mouse_pos
	// Removing a leaf can collapse its parent. Wait until declaration ends.
	if dock.close_window != UI_DOCK_NONE {
		ui_dock_set_window_open(dock, int(dock.close_window), false)
		dock.drag, dock.target = .None, .None
		return
	}

	if .Left in interaction_state.pressed {
		for root in 1 ..< i16(UI_DOCK_ROOTS_MAX) {
			if dock.root_node[root] != UI_DOCK_NONE && dock.root_ui[root] != UI_NODE_NONE && ui_context.id[dock.root_ui[root]] == interaction_state.hover_root do ui_dock_raise(dock, root)
		}

		if leaf, _ := ui_dock_leaf_at(dock, mouse, UI_DOCK_NONE); leaf != UI_DOCK_NONE do dock.focus_node = leaf
	}

	if dock.press_window != UI_DOCK_NONE {
		window := dock.press_window
		tab := dock.window_tab_rect[window]

		dock.drag, dock.drag_window, dock.drag_origin = .Tab, window, mouse
		dock.drag_grab = mouse - {tab.x, tab.y}
	} else if dock.press_root != UI_DOCK_NONE {
		root := dock.press_root
		dock.drag, dock.drag_root, dock.drag_origin = .Root, root, mouse
		dock.drag_grab = mouse - {dock.root_rect[root].x, dock.root_rect[root].y}
	}

	if .Left not_in interaction_state.input.mouse_down {
		// Release: dock the dragged window on the target chosen last frame.
		if dock.drag == .Root && dock.target != .None && dock.root_node[dock.drag_root] != UI_DOCK_NONE {
			ui_dock_merge(dock, dock.drag_root, dock.target_node, dock.target)
		}

		dock.drag, dock.target, dock.target_node = .None, .None, UI_DOCK_NONE
		return
	}

	switch dock.drag {
	case .None:
	case .Tab:
		window := dock.drag_window
		leaf := dock.window_node[window] if ui_dock_valid(window) else UI_DOCK_NONE

		if leaf == UI_DOCK_NONE {
			dock.drag = .None
			break
		}

		delta := mouse - dock.drag_origin
		if abs(delta.x) <= UI_DRAG_THRESHOLD && abs(delta.y) <= UI_DRAG_THRESHOLD do break

		root := ui_dock_root_of(dock, leaf)
		tabs: [UI_DOCK_WINDOWS_MAX]i16
		count := ui_dock_tabs(dock, leaf, &tabs)

		// The only tab of a floating window moves the whole window.
		if root > 0 && dock.node_parent[leaf] == UI_DOCK_NONE && count == 1 {
			if dock.maximized[root] do break
			dock.drag, dock.drag_root = .Root, root
			dock.drag_grab = mouse - {dock.root_rect[root].x, dock.root_rect[root].y}
			break
		}

		bar := dock.node_bar_rect[leaf]
		margin := f32(UI_DOCK_UNDOCK_MARGIN)

		if ui_contains({bar.x - margin, bar.y - margin, bar.w + 2 * margin, bar.h + 2 * margin}, mouse) {
			ui_dock_reorder(dock, window, tabs[:count], mouse.x)
			break
		}

		// Tear off: a floating window the size of the leaf, its tab under the cursor.
		size := [2]f32{dock.node_rect[leaf].w, dock.node_rect[leaf].h}
		size = {clamp(size.x, 240, 560), clamp(size.y, 160, 480)}
		grab := [2]f32{min(dock.drag_grab.x, size.x - 24), min(dock.drag_grab.y, UI_DOCK_TAB_HEIGHT - 2)}
		position := mouse - grab

		if new_root := ui_dock_undock(dock, window, {position.x, position.y, size.x, size.y}); new_root != UI_DOCK_NONE {
			dock.drag, dock.drag_root, dock.drag_grab = .Root, new_root, grab
		}
	case .Root:
		root := dock.drag_root

		if dock.root_node[root] == UI_DOCK_NONE {
			dock.drag = .None
			break
		}

		dock.root_rect[root].x = mouse.x - dock.drag_grab.x
		dock.root_rect[root].y = mouse.y - dock.drag_grab.y
		ui_dock_drop_targets(ui_context, dock, root, mouse)
	}
}

// =============================================================================
// Persistence
// =============================================================================

@(private = "file")
Ui_Dock_File_Header :: struct {
	magic, version, size, reserved: u32,
}

ui_dock_saved_size :: #force_inline proc "contextless" () -> int {
	return size_of(Ui_Dock_File_Header) + size_of(Ui_Dock_Layout)
}

// Writes the layout into `buffer`; returns the byte count (0 when too small).
ui_dock_save :: proc "contextless" (dock: ^Ui_Dock, buffer: []u8) -> int {
	total := ui_dock_saved_size()
	if len(buffer) < total do return 0

	header := Ui_Dock_File_Header{UI_DOCK_LAYOUT_MAGIC, UI_DOCK_LAYOUT_VERSION, u32(size_of(Ui_Dock_Layout)), 0}
	copy(buffer, ([^]u8)(&header)[:size_of(header)])
	copy(buffer[size_of(header):], ([^]u8)(&dock.layout)[:size_of(Ui_Dock_Layout)])

	return total
}

// Restores a layout written by ui_dock_save. Rejects (and leaves `dock`
// untouched) wrong headers and any inconsistent tree: a damaged file can
// never make the dock walk out of bounds or loop.
ui_dock_load :: proc "contextless" (dock: ^Ui_Dock, data: []u8) -> bool {
	if len(data) != ui_dock_saved_size() do return false

	header: Ui_Dock_File_Header
	copy(([^]u8)(&header)[:size_of(header)], data)

	if header.magic != UI_DOCK_LAYOUT_MAGIC || header.version != UI_DOCK_LAYOUT_VERSION || header.size != u32(size_of(Ui_Dock_Layout)) do return false

	layout: Ui_Dock_Layout
	copy(([^]u8)(&layout)[:size_of(layout)], data[size_of(header):])

	if !ui_dock_layout_valid(&layout) do return false

	dock.layout = layout
	dock.maximized = {}
	dock.window_seen = {}
	dock.frames_declared = 0
	dock.drag, dock.target = .None, .None
	ui_dock_reset_frame(dock)

	return true
}

// =============================================================================
// Internals: declaration
// =============================================================================

@(private = "file")
ui_dock_reset_frame :: proc "contextless" (dock: ^Ui_Dock) {
	for &node in dock.window_content do node = UI_NODE_NONE
	for &node in dock.root_ui do node = UI_NODE_NONE
	dock.press_window, dock.press_root = UI_DOCK_NONE, UI_DOCK_NONE
	dock.close_window = UI_DOCK_NONE
}

@(private = "file")
ui_dock_declare_node :: proc "contextless" (ui_context: ^Ui_Context, dock: ^Ui_Dock, node: i16, root: i16, weight: f32) {
	if !ui_dock_valid(node) do return

	theme := &ui_context.theme

	#partial switch dock.node_kind[node] {
	case .Split:
		axis  := dock.node_axis[node]
		ratio := dock.node_ratio[node]
		box := ui_begin_node(ui_context, {key = "dock_split", key_index = u64(node), axis = axis, size_mode = {.Fill, .Fill}, weight = weight})

		ui_dock_declare_node(ui_context, dock, dock.node_child[node][0], root, ratio)

		horizontal := axis == .Horizontal
		// A gutter between panels (the window background shows through), lit
		// in the accent color while hovered or dragged.
		splitter := ui_leaf(ui_context, {key = "dock_splitter", flags = {.Clickable, .Hit_Expand},
							size_mode = {.Fixed, .Fill} if horizontal else {.Fill, .Fixed}, size = {UI_DOCK_GUTTER, UI_DOCK_GUTTER}, radius = UI_DOCK_GUTTER * 0.5})

		interaction := ui_interaction(ui_context, splitter)
		ui_context.color[splitter] = theme.accent if .Held in interaction || .Hovered in interaction else {}

		if .Hovered in interaction || .Held in interaction do ui_set_cursor(ui_context, .Resize_H if horizontal else .Resize_V)

		if .Held in interaction {
			drag_delta := ui_drag_delta(ui_context, splitter)
			rect := ui_prev_rect(ui_context, box)
			extent := (rect.w if horizontal else rect.h) - UI_DOCK_GUTTER
			delta  := drag_delta.x if horizontal else drag_delta.y

			if extent > 0 && delta != 0 {
				lo := clamp(UI_DOCK_SPLIT_MIN / extent, 0.02, 0.5)
				dock.node_ratio[node] = clamp(ratio + delta / extent, lo, 1 - lo)
			}
		}

		ui_dock_declare_node(ui_context, dock, dock.node_child[node][1], root, 1 - ratio)
		ui_end_node(ui_context)
	case .Leaf:
		leaf := ui_begin_node(ui_context, {key = "dock_leaf", key_index = u64(node), axis = .Vertical, size_mode = {.Fill, .Fill},
		                            weight = weight, flags = {.Clip_Children}})
		dock.node_rect[node] = ui_prev_rect(ui_context, leaf)

		floating := root > 0
		bar := ui_begin_node(ui_context, {key = "dock_bar", axis = .Horizontal, size_mode = {.Fill, .Fixed}, size = {0, UI_DOCK_TAB_HEIGHT},
								   color = theme.tab_bar, radius = theme.radius, flags = {.Clickable} if floating else {}})
		dock.node_bar_rect[node] = ui_prev_rect(ui_context, bar)

		if floating && !dock.maximized[root] && .Pressed in ui_interaction(ui_context, bar) do dock.press_root = root

		tabs: [UI_DOCK_WINDOWS_MAX]i16
		count := ui_dock_tabs(dock, node, &tabs)
		// Shown window: the active one if the host still declares it.
		active := dock.node_active[node]

		if !ui_dock_valid(active) || dock.window_node[active] != node || !ui_dock_window_alive(dock, active) {
			active = UI_DOCK_NONE

			for window in tabs[:count] do if ui_dock_window_alive(dock, window) {
				active = window
				break
			}

			dock.node_active[node] = active
		}

		controls := active != UI_DOCK_NONE && dock.close_icon != 0
		if controls {
			ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fill}, flags = {.Clip_Children}})
		}
		for window in tabs[:count] {
			if !ui_dock_window_alive(dock, window) do continue

			tab := ui_begin_node(ui_context, {key = "dock_tab", key_index = u64(dock.window_id[window]), flags = {.Clickable},
			                           size_mode = {.Fit, .Fill}})
			dock.window_tab_rect[window] = ui_prev_rect(ui_context, tab)

			interaction := ui_interaction(ui_context, tab)

			if .Pressed in interaction {
				dock.node_active[node], active = window, window
				dock.press_window = window
			}

			shown := window == active
			ui_context.color[tab] = theme.panel if shown else (theme.hover if .Hovered in interaction else {})
			ui_leaf(ui_context, {size_mode = {.Fit, .Fill}, padding = 10, text = ui_dock_title(dock, window), font = theme.font,
			              text_color = theme.text_bright if shown else theme.text_dim, icon = dock.window_icon[window]})

			if shown && node == dock.focus_node {
				ui_leaf(ui_context, {flags = {.Floating}, size_mode = {.Fill, .Fixed}, size = {0, 2}, color = theme.accent})
			}

			ui_end_node(ui_context)
		}

		if controls {
			ui_end_node(ui_context)
			if floating && dock.maximize_icon != 0 {
				full := dock.maximized[root]
				if ui_button(ui_context, "dock_maximize", "", icon = dock.restore_icon if full else dock.maximize_icon,
				             tooltip = "Restore" if full else "Maximize", flat = true) {
					dock.maximized[root] = !full
					ui_dock_raise(dock, root)
				}
			}
			if ui_button(ui_context, "dock_close", "", icon = dock.close_icon, tooltip = "Close active panel", flat = true) do dock.close_window = active
		}
		ui_end_node(ui_context) // bar

		content := ui_leaf(ui_context, {key = "dock_content", axis = .Vertical, size_mode = {.Fill, .Fill}, color = theme.panel, radius = theme.radius,
										flags = {.Clip_Children}})
		if active != UI_DOCK_NONE do dock.window_content[active] = content

		ui_end_node(ui_context) // leaf
	}
}

@(private = "file")
ui_dock_display_rect :: proc "contextless" (dock: ^Ui_Dock, root: i16) -> Ui_Rect {
	if dock.maximized[root] && dock.space_rect.w > 0 && dock.space_rect.h > 0 do return dock.space_rect
	return dock.root_rect[root]
}

// Floating window resize strips (right, bottom, corner), declared last so
// they win over the content under them.
@(private = "file")
ui_dock_resize_grips :: proc "contextless" (ui_context: ^Ui_Context, dock: ^Ui_Dock, root: i16) {
	rect := dock.root_rect[root]
	grip_size := f32(UI_DOCK_GRIP)
	inner := [2]f32{rect.w - 2, rect.h - 2}

	Grip :: struct { offset, size: [2]f32, resize: [2]f32, cursor: Ui_Cursor }

	grips := [3]Grip{
		{{inner.x - grip_size, 0},             {grip_size, inner.y},     {1, 0}, .Resize_H},
		{{0, inner.y - grip_size},             {inner.x, grip_size},     {0, 1}, .Resize_V},
		{{inner.x - 2 * grip_size, inner.y - 2 * grip_size}, {2 * grip_size, 2 * grip_size}, {1, 1}, .Resize_H},
	}

	for grip, k in grips {
		node := ui_leaf(ui_context, {key = "dock_grip", key_index = u64(k), flags = {.Floating, .Clickable},
		                   offset = grip.offset, size_mode = {.Fixed, .Fixed}, size = grip.size})

		interaction := ui_interaction(ui_context, node)
		if .Hovered in interaction || .Held in interaction do ui_set_cursor(ui_context, grip.cursor)

		if .Held in interaction {
			drag_delta := ui_drag_delta(ui_context, node)
			dock.root_rect[root].w = max(dock.root_rect[root].w + drag_delta.x * grip.resize.x, UI_DOCK_FLOAT_MIN.x)
			dock.root_rect[root].h = max(dock.root_rect[root].h + drag_delta.y * grip.resize.y, UI_DOCK_FLOAT_MIN.y)
		}
	}
}

// Keeps a floating window reachable: its bar stays inside the dock space.
@(private = "file")
ui_dock_clamp_float :: proc "contextless" (dock: ^Ui_Dock, root: i16) {
	space := dock.space_rect
	rect := &dock.root_rect[root]
	rect.w = max(rect.w, UI_DOCK_FLOAT_MIN.x)
	rect.h = max(rect.h, UI_DOCK_FLOAT_MIN.y)

	if space.w <= 0 || space.h <= 0 do return

	rect.w = min(rect.w, space.w)
	rect.h = min(rect.h, space.h)
	rect.x = clamp(rect.x, space.x, space.x + space.w - rect.w)
	rect.y = clamp(rect.y, space.y, space.y + space.h - rect.h)
}

// Drop targets of the leaf under the cursor (outside the dragged window):
// five squares around its center, plus a preview of the docked area.
@(private = "file")
ui_dock_drop_targets :: proc "contextless" (ui_context: ^Ui_Context, dock: ^Ui_Dock, dragged: i16, mouse: [2]f32) {
	dock.target, dock.target_node = .None, UI_DOCK_NONE

	leaf, _ := ui_dock_leaf_at(dock, mouse, dragged)
	if leaf == UI_DOCK_NONE do return

	leaf_rect := dock.node_rect[leaf]
	if leaf_rect.w <= 0 || leaf_rect.h <= 0 do return

	tabs: [UI_DOCK_WINDOWS_MAX]i16
	empty := ui_dock_tabs(dock, leaf, &tabs) == 0

	S :: f32(UI_DOCK_TARGET_SIZE)

	step := S + UI_DOCK_TARGET_GAP
	center := [2]f32{leaf_rect.x + leaf_rect.w / 2, leaf_rect.y + leaf_rect.h / 2}
	sides := !empty && leaf_rect.w >= 3 * step && leaf_rect.h >= 3 * step
	squares := [Ui_Dock_Target][2]f32{
		.None   = {},
		.Center = center,
		.Left   = {center.x - step, center.y},
		.Right  = {center.x + step, center.y},
		.Top    = {center.x, center.y - step},
		.Bottom = {center.x, center.y + step},
	}

	for target in Ui_Dock_Target.Center ..= Ui_Dock_Target.Bottom {
		if target != .Center && !sides do continue

		square := squares[target]
		if ui_contains({square.x - S / 2, square.y - S / 2, S, S}, mouse) do dock.target = target
	}

	if dock.target != .None do dock.target_node = leaf

	// Overlay: a non-interactive window above every other window.
	theme := &ui_context.theme
	screen := ui_context.root_rect
	ui_begin_node(ui_context, {flags = {.Window}, z = UI_Z_MAX, offset = {screen.x, screen.y}, size_mode = {.Fill, .Fill}})

	if dock.target != .None {
		frac := ui_dock_split_fraction(dock, dragged, leaf, dock.target)
		drop_rect := leaf_rect

		switch dock.target {
		case .None, .Center:
		case .Left:   drop_rect.w *= frac
		case .Right:  drop_rect.x += drop_rect.w * (1 - frac); drop_rect.w *= frac
		case .Top:    drop_rect.h *= frac
		case .Bottom: drop_rect.y += drop_rect.h * (1 - frac); drop_rect.h *= frac
		}

		preview := theme.accent
		preview.a = 64
		ui_leaf(ui_context, {flags = {.Floating}, offset = {drop_rect.x - screen.x, drop_rect.y - screen.y}, size_mode = {.Fixed, .Fixed}, size = {drop_rect.w, drop_rect.h},
		              color = preview, border_color = theme.accent, border_width = 1})
	}

	for target in Ui_Dock_Target.Center ..= Ui_Dock_Target.Bottom {
		if target != .Center && !sides do continue

		square := squares[target]
		hot := target == dock.target

		ui_leaf(ui_context, {flags = {.Floating}, offset = {square.x - S / 2 - screen.x, square.y - S / 2 - screen.y}, size_mode = {.Fixed, .Fixed}, size = {S, S},
		              color = theme.accent if hot else theme.popup, border_color = theme.accent, border_width = 1, radius = 2})
		// Glyph: the docked half (sides) or a tab-sized block (center).
		inset := [4]f32{6, 6, S - 12, S - 12}

		switch target {
		case .None, .Center:
		case .Left:   inset.z = (S - 12) / 2
		case .Right:  inset.x += (S - 12) / 2; inset.z = (S - 12) / 2
		case .Top:    inset.w = (S - 12) / 2
		case .Bottom: inset.y += (S - 12) / 2; inset.w = (S - 12) / 2
		}

		glyph := theme.text_bright if hot else theme.accent
		glyph.a = 200
		ui_leaf(ui_context, {flags = {.Floating}, offset = {square.x - S / 2 - screen.x + inset.x, square.y - S / 2 - screen.y + inset.y}, size_mode = {.Fixed, .Fixed},
		              size = {inset.z, inset.w}, color = glyph})
	}

	ui_end_node(ui_context)
}

// =============================================================================
// Internals: tree edits
// =============================================================================

@(private = "file")
ui_dock_valid :: #force_inline proc "contextless" (i: i16) -> bool {
	return i >= 0 && i < UI_DOCK_NODES_MAX
}

@(private = "file")
ui_dock_window_id :: #force_inline proc "contextless" (key: string) -> Ui_Id {
	return ui_hash_id(UI_ID_SEED, key, 0x646F_636B) // "dock"
}

@(private = "file")
ui_dock_find_window :: proc "contextless" (dock: ^Ui_Dock, id: Ui_Id) -> i16 {
	for window in 0 ..< dock.window_count do if dock.window_id[window] == id do return i16(window)

	return UI_DOCK_NONE
}

@(private = "file")
ui_dock_register :: proc "contextless" (dock: ^Ui_Dock, key: string) -> i16 {
	if dock.window_count >= UI_DOCK_WINDOWS_MAX do return UI_DOCK_NONE

	window := i16(dock.window_count)

	dock.window_count += 1
	dock.window_id[window] = ui_dock_window_id(key)
	dock.window_node[window] = UI_DOCK_NONE
	dock.window_content[window] = UI_NODE_NONE

	return window
}

@(private = "file")
ui_dock_set_title :: proc "contextless" (dock: ^Ui_Dock, window: i16, title: string) {
	count := min(len(title), UI_DOCK_TITLE_MAX)
	for count > 0 && count < len(title) && (title[count] & 0xC0) == 0x80 do count -= 1 // whole code points
	copy(dock.window_title[window][:], title[:count])
	dock.window_title_len[window] = u8(count)
}

@(private = "file")
ui_dock_title :: #force_inline proc "contextless" (dock: ^Ui_Dock, window: i16) -> string {
	return string(dock.window_title[window][:dock.window_title_len[window]])
}

// Declared by the host this frame or the previous one (declaration order
// between the dock space and the windows makes "this frame" one frame late).
// A window not seen yet counts as alive during the first frame after init /
// load only (the tab bar is declared before the windows, so the saved
// active tab survives it). Afterwards it is a stale tab of the layout (e.g. a
// panel of a module the project no longer loads): hidden, but kept in the
// layout so it returns with its module.
@(private = "file")
ui_dock_window_alive :: #force_inline proc "contextless" (dock: ^Ui_Dock, window: i16) -> bool {
	seen := dock.window_seen[window]
	if seen == 0 do return dock.frames_declared <= 1

	return dock.frame - seen <= 1
}

@(private = "file")
ui_dock_node_reset :: proc "contextless" (dock: ^Ui_Dock, node: i16, kind: Ui_Dock_Node_Kind) {
	dock.node_kind[node]   = kind
	dock.node_axis[node]   = .Horizontal
	dock.node_parent[node] = UI_DOCK_NONE
	dock.node_child[node]  = {UI_DOCK_NONE, UI_DOCK_NONE}
	dock.node_ratio[node]  = 0.5
	dock.node_active[node] = UI_DOCK_NONE
}

@(private = "file")
ui_dock_alloc_node :: proc "contextless" (dock: ^Ui_Dock) -> i16 {
	for i in 0 ..< i16(UI_DOCK_NODES_MAX) {
		if dock.node_kind[i] == .Free {
			ui_dock_node_reset(dock, i, .Leaf)
			return i
		}
	}

	return UI_DOCK_NONE
}

@(private = "file")
ui_dock_root_of :: proc "contextless" (dock: ^Ui_Dock, node: i16) -> i16 {
	top := node
	for k := 0; k < UI_DOCK_NODES_MAX && dock.node_parent[top] != UI_DOCK_NONE; k += 1 do top = dock.node_parent[top]
	for root in 0 ..< i16(UI_DOCK_ROOTS_MAX) do if dock.root_node[root] == top do return root

	return UI_DOCK_NONE
}

@(private = "file")
ui_dock_first_leaf :: proc "contextless" (dock: ^Ui_Dock, node: i16) -> i16 {
	current := node
	for k := 0; k < UI_DOCK_NODES_MAX && ui_dock_valid(current) && dock.node_kind[current] == .Split; k += 1 do current = dock.node_child[current][0]

	return current
}

// Windows of leaf `node` in tab order (insertion sort, <= 32 items).
@(private = "file")
ui_dock_tabs :: proc "contextless" (dock: ^Ui_Dock, node: i16, out: ^[UI_DOCK_WINDOWS_MAX]i16) -> int {
	count := 0

	for window in 0 ..< i16(dock.window_count) {
		if dock.window_node[window] != node do continue

		j := count

		for j > 0 && dock.window_order[out[j - 1]] > dock.window_order[window] {
			out[j] = out[j - 1]
			j -= 1
		}

		out[j] = window
		count += 1
	}

	return count
}

// Appends window `window` as the last tab of `leaf` and shows it.
@(private = "file")
ui_dock_attach :: proc "contextless" (dock: ^Ui_Dock, window: i16, leaf: i16) {
	if !ui_dock_valid(leaf) do return

	tabs: [UI_DOCK_WINDOWS_MAX]i16
	count := ui_dock_tabs(dock, leaf, &tabs)
	dock.window_order[window] = dock.window_order[tabs[count - 1]] + 1 if count > 0 else 0
	dock.window_node[window] = leaf
	dock.node_active[leaf] = window

	// Shown from now on even if the host declares it later this frame (a tab
	// added or reopened mid-session is not a stale one).
	if dock.frame != 0 do dock.window_seen[window] = dock.frame
}

// Puts `new_node` where `old` sits (its parent's child slot, or a root).
@(private = "file")
ui_dock_replace :: proc "contextless" (dock: ^Ui_Dock, old, new_node: i16) {
	parent := dock.node_parent[old]
	dock.node_parent[new_node] = parent

	if parent != UI_DOCK_NONE {
		slot := 0 if dock.node_child[parent][0] == old else 1
		dock.node_child[parent][slot] = new_node
	} else {
		for &root in dock.root_node do if root == old do root = new_node
	}
}

// Detaches window `window`; an emptied leaf collapses (its sibling takes the
// parent split's place), an emptied floating window disappears. The dock
// space keeps an empty leaf.
@(private = "file")
ui_dock_remove_window :: proc "contextless" (dock: ^Ui_Dock, window: i16) {
	leaf := dock.window_node[window]

	dock.window_node[window] = UI_DOCK_NONE

	if !ui_dock_valid(leaf) do return

	tabs: [UI_DOCK_WINDOWS_MAX]i16

	if count := ui_dock_tabs(dock, leaf, &tabs); count > 0 {
		if dock.node_active[leaf] == window do dock.node_active[leaf] = tabs[0]

		return
	}

	dock.node_active[leaf] = UI_DOCK_NONE

	parent := dock.node_parent[leaf]

	if parent == UI_DOCK_NONE {
		root := ui_dock_root_of(dock, leaf)

		if root > 0 {
			dock.root_node[root] = UI_DOCK_NONE
			ui_dock_node_reset(dock, leaf, .Free)
		}

		return
	}

	sibling := dock.node_child[parent][1] if dock.node_child[parent][0] == leaf else dock.node_child[parent][0]
	ui_dock_replace(dock, parent, sibling)

	if dock.focus_node == leaf do dock.focus_node = UI_DOCK_NONE

	ui_dock_node_reset(dock, leaf, .Free)
	ui_dock_node_reset(dock, parent, .Free)
}

@(private = "file")
ui_dock_raise :: proc "contextless" (dock: ^Ui_Dock, root: i16) {
	if dock.root_z[root] == dock.z_top && dock.z_top > 0 do return

	if dock.z_top >= UI_Z_MAX - 1 {
		// Renumber 1..k keeping the stacking order (rare).
		next: u16 = 0

		for {
			lowest, raised := u16(0xFFFF), i16(-1)

			for i in 1 ..< i16(UI_DOCK_ROOTS_MAX) {
				if dock.root_node[i] != UI_DOCK_NONE && dock.root_z[i] > next && dock.root_z[i] < lowest do lowest, raised = dock.root_z[i], i
			}

			if raised < 0 do break

			next = lowest
			dock.root_z[raised] = 0xFFFF // marked, renumbered below
		}

		k: u16 = 0

		for i in 1 ..< i16(UI_DOCK_ROOTS_MAX) {
			if dock.root_node[i] != UI_DOCK_NONE && dock.root_z[i] == 0xFFFF {
				k += 1
				dock.root_z[i] = k
			}
		}

		dock.z_top = k
	}

	dock.z_top += 1
	dock.root_z[root] = dock.z_top
}

// Default rect for a newly opened floating tool window: centered in the dock
// space, cascaded by one title bar plus a margin per open floating window so
// every title and close button stays visible.
UI_DOCK_FLOAT_CASCADE :: 36

// Space between docked panels (and the splitter's grab width).
UI_DOCK_GUTTER :: 4

@(private = "file")
ui_dock_float_rect :: proc "contextless" (dock: ^Ui_Dock) -> Ui_Rect {
	space := dock.space_rect
	width, height := f32(460), f32(540)
	if space.w <= 0 || space.h <= 0 do return {120, 80, width, height}

	width  = min(width,  max(UI_DOCK_FLOAT_MIN.x, space.w - 48))
	height = min(height, max(UI_DOCK_FLOAT_MIN.y, space.h - 48))

	floating_count := 0
	for i in 1 ..< UI_DOCK_ROOTS_MAX do if dock.root_node[i] != UI_DOCK_NONE do floating_count += 1

	cascade := f32((floating_count % 6) * UI_DOCK_FLOAT_CASCADE)
	x := space.x + (space.w - width) * 0.5 + cascade
	y := space.y + (space.h - height) * 0.5 + cascade

	return {x, y, width, height}
}

// Tears window `window` off into a new floating window at `rect`.
@(private = "file")
ui_dock_undock :: proc "contextless" (dock: ^Ui_Dock, window: i16, rect: Ui_Rect) -> i16 {
	root := UI_DOCK_NONE

	for i in 1 ..< i16(UI_DOCK_ROOTS_MAX) do if dock.root_node[i] == UI_DOCK_NONE {
		root = i
		break
	}

	if root == UI_DOCK_NONE do return UI_DOCK_NONE

	node := ui_dock_alloc_node(dock)
	if node == UI_DOCK_NONE do return UI_DOCK_NONE

	ui_dock_remove_window(dock, window)
	dock.root_node[root] = node
	dock.maximized[root] = false
	dock.root_rect[root] = rect
	ui_dock_attach(dock, window, node)
	dock.focus_node = node
	ui_dock_raise(dock, root)

	return root
}

// Share of the target leaf given to a window docked on one of its sides:
// the dragged window's size, between a fifth and a half.
@(private = "file")
ui_dock_split_fraction :: proc "contextless" (dock: ^Ui_Dock, dragged, leaf: i16, target: Ui_Dock_Target) -> f32 {
	leaf_rect, dragged_rect := dock.node_rect[leaf], dock.root_rect[dragged]
	horizontal := target == .Left || target == .Right
	full := leaf_rect.w if horizontal else leaf_rect.h
	size := dragged_rect.w if horizontal else dragged_rect.h

	return clamp(size / full, 0.2, 0.5) if full > 0 else 0.5
}

// Docks floating window `root` into `leaf`: as tabs (center) or by splitting
// the leaf (sides; the floating window's tree moves in as one subtree).
@(private = "file")
ui_dock_merge :: proc "contextless" (dock: ^Ui_Dock, root: i16, leaf: i16, target: Ui_Dock_Target) {
	top := dock.root_node[root]

	if !ui_dock_valid(leaf) || dock.node_kind[leaf] != .Leaf || ui_dock_root_of(dock, leaf) == root do return

	if target == .Center {
		shown := dock.node_active[ui_dock_first_leaf(dock, top)]
		tabs: [UI_DOCK_WINDOWS_MAX]i16

		for window in 0 ..< i16(dock.window_count) {
			if node := dock.window_node[window]; node != UI_DOCK_NONE && ui_dock_root_of(dock, node) == root {
				// Tab order: after the leaf's own tabs.
				count := ui_dock_tabs(dock, leaf, &tabs)
				dock.window_order[window] = dock.window_order[tabs[count - 1]] + 1 if count > 0 else 0
				dock.window_node[window] = leaf
			}
		}

		// Free the floating tree (nodes still rooted at `top`).
		in_tree: [UI_DOCK_NODES_MAX]bool
		for i in 0 ..< i16(UI_DOCK_NODES_MAX) do in_tree[i] = dock.node_kind[i] != .Free && ui_dock_root_of(dock, i) == root
		for i in 0 ..< i16(UI_DOCK_NODES_MAX) do if in_tree[i] do ui_dock_node_reset(dock, i, .Free)
		dock.root_node[root] = UI_DOCK_NONE

		if shown != UI_DOCK_NONE do dock.node_active[leaf] = shown

		dock.focus_node = leaf
		return
	}

	split := ui_dock_alloc_node(dock)
	if split == UI_DOCK_NONE do return

	frac := ui_dock_split_fraction(dock, root, leaf, target)

	ui_dock_replace(dock, leaf, split)
	dock.root_node[root] = UI_DOCK_NONE

	new_first := target == .Left || target == .Top

	dock.node_kind[split]  = .Split
	dock.node_axis[split]  = .Horizontal if target == .Left || target == .Right else .Vertical
	dock.node_child[split] = {top, leaf} if new_first else {leaf, top}
	dock.node_ratio[split] = frac if new_first else 1 - frac
	dock.node_parent[top], dock.node_parent[leaf] = split, split
	dock.focus_node = ui_dock_first_leaf(dock, top)
}

// Moves the dragged tab past a neighbor once the cursor crosses the
// neighbor's center (the swapped neighbor's center ends up on the far
// side of the cursor: no oscillation between frames).
@(private = "file")
ui_dock_reorder :: proc "contextless" (dock: ^Ui_Dock, window: i16, tabs: []i16, x: f32) {
	tab_index := -1
	for tab, i in tabs do if tab == window do tab_index = i

	if tab_index < 0 do return

	if tab_index + 1 < len(tabs) {
		next_tab := tabs[tab_index + 1]
		rect := dock.window_tab_rect[next_tab]

		if x > rect.x + rect.w / 2 {
			dock.window_order[window], dock.window_order[next_tab] = dock.window_order[next_tab], dock.window_order[window]
			return
		}
	}

	if tab_index > 0 {
		next_tab := tabs[tab_index - 1]
		rect := dock.window_tab_rect[next_tab]
		if x < rect.x + rect.w / 2 do dock.window_order[window], dock.window_order[next_tab] = dock.window_order[next_tab], dock.window_order[window]
	}
}

// Leaf under `point` in the topmost dock root containing it (floating windows by
// z, then the dock space), skipping root `exclude`. Uses last frame's rects.
@(private = "file")
ui_dock_leaf_at :: proc "contextless" (dock: ^Ui_Dock, point: [2]f32, exclude: i16) -> (leaf, root: i16) {
	root = UI_DOCK_NONE

	best: i32 = -1

	for candidate in 1 ..< i16(UI_DOCK_ROOTS_MAX) {
		if candidate == exclude || dock.root_ui[candidate] == UI_NODE_NONE || dock.root_node[candidate] == UI_DOCK_NONE || !ui_contains(ui_dock_display_rect(dock, candidate), point) do continue
		if i32(dock.root_z[candidate]) > best do best, root = i32(dock.root_z[candidate]), candidate
	}

	if root == UI_DOCK_NONE && exclude != 0 && ui_contains(dock.space_rect, point) do root = 0
	if root == UI_DOCK_NONE do return UI_DOCK_NONE, UI_DOCK_NONE

	for i in 0 ..< i16(UI_DOCK_NODES_MAX) {
		if dock.node_kind[i] == .Leaf && ui_contains(dock.node_rect[i], point) && ui_dock_root_of(dock, i) == root do return i, root
	}

	return UI_DOCK_NONE, root
}

// Structural validation of a loaded layout (bounds, parent links, no cycles).
@(private = "file")
ui_dock_layout_valid :: proc "contextless" (layout: ^Ui_Dock_Layout) -> bool {
	in_range :: #force_inline proc "contextless" (i: i16, count: int) -> bool { return i >= 0 && int(i) < count }

	if layout.window_count < 0 || layout.window_count > UI_DOCK_WINDOWS_MAX do return false

	for i in 0 ..< UI_DOCK_NODES_MAX {
		kind := layout.node_kind[i]
		if u8(kind) > u8(Ui_Dock_Node_Kind.Split) || u8(layout.node_axis[i]) > u8(Ui_Axis.Horizontal) do return false
		if kind == .Free do continue

		parent := layout.node_parent[i]
		if parent != UI_DOCK_NONE && (!in_range(parent, UI_DOCK_NODES_MAX) || layout.node_kind[parent] != .Split) do return false
		if parent != UI_DOCK_NONE && layout.node_child[parent][0] != i16(i) && layout.node_child[parent][1] != i16(i) do return false

		switch kind {
		case .Free:
		case .Split:
			if !(layout.node_ratio[i] >= 0.02 && layout.node_ratio[i] <= 0.98) do return false

			for child in layout.node_child[i] {
				if !in_range(child, UI_DOCK_NODES_MAX) || layout.node_kind[child] == .Free || layout.node_parent[child] != i16(i) do return false
			}
		case .Leaf:
			active := layout.node_active[i]
			if active != UI_DOCK_NONE && !in_range(active, int(layout.window_count)) do return false
		}

		// Parent chain terminates (no cycle).
		current, steps := i16(i), 0

		for layout.node_parent[current] != UI_DOCK_NONE {
			current = layout.node_parent[current]
			steps += 1
			if steps > UI_DOCK_NODES_MAX do return false
		}
	}

	for window in 0 ..< int(layout.window_count) {
		node := layout.window_node[window]
		if node != UI_DOCK_NONE && (!in_range(node, UI_DOCK_NODES_MAX) || layout.node_kind[node] != .Leaf) do return false
		if int(layout.window_title_len[window]) > UI_DOCK_TITLE_MAX do return false
	}

	if !in_range(layout.root_node[0], UI_DOCK_NODES_MAX) do return false

	for root in 0 ..< UI_DOCK_ROOTS_MAX {
		node := layout.root_node[root]
		if node == UI_DOCK_NONE do continue
		if !in_range(node, UI_DOCK_NODES_MAX) || layout.node_kind[node] == .Free || layout.node_parent[node] != UI_DOCK_NONE do return false

		root_rect := layout.root_rect[root]
		if root > 0 && !(root_rect.w >= 0 && root_rect.h >= 0 && root_rect.w < 1e5 && root_rect.h < 1e5 && abs(root_rect.x) < 1e5 && abs(root_rect.y) < 1e5) do return false
	}

	if layout.focus_node != UI_DOCK_NONE && !in_range(layout.focus_node, UI_DOCK_NODES_MAX) do return false

	return true
}
