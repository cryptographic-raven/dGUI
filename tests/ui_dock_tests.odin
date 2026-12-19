package darkwings_tests

// UI windows / draw order / Fill weights / ui_push_parent, and the docking
// layer (tabs, tear-off, docking back, splits, save / load).

import "core:testing"
import ui "dgui:dgui"

@(private = "file")
SCREEN :: ui.Ui_Rect{0, 0, 800, 600}

@(private = "file")
new_ctx :: proc() -> (ui_context: ^ui.Ui_Context, memory: []byte) {
	config := ui.Ui_Config{node_capacity = 512, draw_capacity = 1024, text_capacity = 4096}

	ui_context = new(ui.Ui_Context)
	memory = make([]byte, ui.ui_required_memory(config))
	assert(ui.ui_init(ui_context, memory, config))

	return
}

@(test)
ui_fill_weights_share_the_space :: proc(t: ^testing.T) {
	ui_context, memory := new_ctx()
	defer { delete(memory); free(ui_context) }
	ui.ui_begin_frame(ui_context, SCREEN)
	ui.ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fill}})

	a := ui.ui_leaf(ui_context, {size_mode = {.Fill, .Fill}, weight = 1})
	b := ui.ui_leaf(ui_context, {size_mode = {.Fill, .Fill}, weight = 3})

	ui.ui_end_node(ui_context)
	ui.ui_layout_system(ui_context)
	testing.expect_value(t, ui_context.rect[a].w, 200)
	testing.expect_value(t, ui_context.rect[b].w, 600)
	testing.expect_value(t, ui_context.rect[b].x, 200)
}

@(test)
ui_push_parent_appends_children :: proc(t: ^testing.T) {
	ui_context, memory := new_ctx()
	defer { delete(memory); free(ui_context) }
	ui.ui_begin_frame(ui_context, SCREEN)
	ui.ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fill}})

	left := ui.ui_leaf(ui_context, {axis = .Vertical, size_mode = {.Fill, .Fill}, padding = 10})

	ui.ui_leaf(ui_context, {size_mode = {.Fill, .Fill}})
	ui.ui_end_node(ui_context)
	testing.expect(t, ui.ui_push_parent(ui_context, left))

	child := ui.ui_leaf(ui_context, {size_mode = {.Fill, .Fixed}, size = {0, 20}})

	ui.ui_end_node(ui_context)
	ui.ui_layout_system(ui_context)
	testing.expect_value(t, ui_context.parent[child], left)
	testing.expect_value(t, ui_context.rect[child], ui.Ui_Rect{10, 10, 380, 20})
	testing.expect(t, !ui.ui_push_parent(ui_context, ui.UI_NODE_NONE))
}

// Main tree: a full-screen button and a scroll list. Two windows on top.
@(private = "file")
declare_windows :: proc(ui_context: ^ui.Ui_Context, input: ui.Ui_Input, z_a, z_b: u16) -> (main_button, list, a_button, b_button: ui.Ui_Node) {
	ui.ui_begin_frame(ui_context, SCREEN, input)
	ui.ui_begin_node(ui_context, {axis = .Vertical, size_mode = {.Fill, .Fill}})
	main_button = ui.ui_leaf(ui_context, {key = "main", flags = {.Clickable}, size_mode = {.Fill, .Fixed}, size = {0, 300}, color = {1, 1, 1, 255}})
	list = ui.ui_begin_node(ui_context, {key = "list", flags = {.Scroll_Y}, axis = .Vertical, size_mode = {.Fill, .Fill}})
	for _ in 0 ..< 20 do ui.ui_leaf(ui_context, {size_mode = {.Fill, .Fixed}, size = {0, 50}, color = {2, 2, 2, 255}})
	ui.ui_end_node(ui_context)
	ui.ui_end_node(ui_context)
	// Window A covers x 100..300, B covers x 200..400 (overlap 200..300).
	ui.ui_begin_node(ui_context, {key = "win_a", flags = {.Window}, z = z_a, offset = {100, 100}, size_mode = {.Fixed, .Fixed}, size = {200, 400}, color = {3, 3, 3, 255}})
	a_button = ui.ui_leaf(ui_context, {key = "a", flags = {.Clickable}, size_mode = {.Fill, .Fixed}, size = {0, 50}, color = {4, 4, 4, 255}})
	ui.ui_end_node(ui_context)
	ui.ui_begin_node(ui_context, {key = "win_b", flags = {.Window}, z = z_b, offset = {200, 100}, size_mode = {.Fixed, .Fixed}, size = {200, 400}, color = {5, 5, 5, 255}})
	b_button = ui.ui_leaf(ui_context, {key = "b", flags = {.Clickable}, size_mode = {.Fill, .Fixed}, size = {0, 50}, color = {6, 6, 6, 255}})
	ui.ui_end_node(ui_context)
	ui.ui_layout_system(ui_context)

	return
}

@(test)
ui_windows_stack_by_z_and_block_the_main_tree :: proc(t: ^testing.T) {
	ui_context, memory := new_ctx()
	defer { delete(memory); free(ui_context) }

	// A above B although declared first.
	declare_windows(ui_context, {mouse_pos = {250, 120}}, 2, 1)

	_, _, a, b := declare_windows(ui_context, {mouse_pos = {250, 120}}, 2, 1)
	it_a, it_b := ui.ui_interaction(ui_context, a), ui.ui_interaction(ui_context, b)
	testing.expect(t, .Hovered in it_a)
	testing.expect(t, .Hovered not_in it_b)

	cmds := ui.ui_build_draw_commands_system(ui_context)
	// Draw order: main tree (color 1, 2), then B (5, 6), then A (3, 4).
	last := cmds[len(cmds) - 1].color.r
	testing.expect_value(t, last, 4)
	testing.expect_value(t, cmds[0].color.r, 1)

	// Raising B swaps them.
	_, _, a, b = declare_windows(ui_context, {mouse_pos = {250, 120}}, 1, 2)
	_, _, a, b = declare_windows(ui_context, {mouse_pos = {250, 120}}, 1, 2)
	testing.expect(t, .Hovered in ui.ui_interaction(ui_context, b))
	testing.expect(t, .Hovered not_in ui.ui_interaction(ui_context, a))

	// Empty part of a window: the main button under it is not hovered,
	// and the UI owns the mouse.
	m, _, _, _ := declare_windows(ui_context, {mouse_pos = {150, 250}}, 1, 2)
	m, _, _, _ = declare_windows(ui_context, {mouse_pos = {150, 250}}, 1, 2)
	testing.expect(t, .Hovered not_in ui.ui_interaction(ui_context, m))
	testing.expect(t, ui.ui_wants_mouse(ui_context))
	m, _, _, _ = declare_windows(ui_context, {mouse_pos = {600, 250}}, 1, 2)
	testing.expect(t, .Hovered in ui.ui_interaction(ui_context, m))
}

@(test)
ui_wheel_scrolls_only_the_hovered_root :: proc(t: ^testing.T) {
	ui_context, memory := new_ctx()
	defer { delete(memory); free(ui_context) }
	// Over window A, above the main scroll list: the list does not scroll.
	_, list, _, _ := declare_windows(ui_context, {mouse_pos = {150, 450}}, 1, 2)
	_, list, _, _ = declare_windows(ui_context, {mouse_pos = {150, 450}, wheel = {0, -1}}, 1, 2)
	_, list, _, _ = declare_windows(ui_context, {mouse_pos = {150, 450}}, 1, 2)
	first := ui_context.first_child[list]
	testing.expect_value(t, ui_context.rect[first].y, 300)
	// Beside the windows: it does.
	declare_windows(ui_context, {mouse_pos = {600, 450}, wheel = {0, -1}}, 1, 2)
	_, list, _, _ = declare_windows(ui_context, {mouse_pos = {600, 450}}, 1, 2)
	first = ui_context.first_child[list]
	testing.expect(t, ui_context.rect[first].y < 300)
}

// =============================================================================
// Docking
// =============================================================================

@(private = "file")
Dock_Fixture :: struct {
	ctx:     ^ui.Ui_Context,
	memory:  []byte,
	dock:    ui.Ui_Dock,
	content: [3]ui.Ui_Node, // per window this frame (NONE = hidden)
}

@(private = "file")
DOCK_KEYS :: [3]string{"a", "b", "c"}

// Left leaf: tabs a, b. Right leaf: c.
@(private = "file")
dock_fixture :: proc() -> ^Dock_Fixture {
	fixture := new(Dock_Fixture)
	fixture.ctx, fixture.memory = new_ctx()

	dock := &fixture.dock
	ui.ui_dock_init(dock)

	left, right := ui.ui_dock_split(dock, ui.ui_dock_space_node(dock), .Horizontal, 0.5)
	ui.ui_dock_add_window(dock, left, "a", "Alpha")
	ui.ui_dock_add_window(dock, left, "b", "Beta")
	ui.ui_dock_add_window(dock, right, "c", "Gamma")
	dock.node_active[left] = 0 // show a

	return fixture
}

@(private = "file")
dock_fixture_free :: proc(fixture: ^Dock_Fixture) {
	delete(fixture.memory)
	free(fixture.ctx)
	free(fixture)
}

@(private = "file")
dock_frame :: proc(fixture: ^Dock_Fixture, mouse: [2]f32, down := false) {
	c := fixture.ctx
	input := ui.Ui_Input{mouse_pos = mouse}
	if down do input.mouse_down = {.Left}

	ui.ui_begin_frame(c, SCREEN, input)
	ui.ui_dock_space(c, &fixture.dock)

	keys := DOCK_KEYS

	for key, i in keys {
		fixture.content[i] = ui.ui_dock_window_begin(c, &fixture.dock, key, key)
		if fixture.content[i] != ui.UI_NODE_NONE do ui.ui_dock_window_end(c)
	}

	ui.ui_dock_end(c, &fixture.dock)
	ui.ui_layout_system(c)
}

@(private = "file")
center :: proc(r: ui.Ui_Rect) -> [2]f32 {
	return {r.x + r.w / 2, r.y + r.h / 2}
}

@(test)
ui_dock_shows_the_active_tab_in_each_leaf :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)
	dock_frame(fixture, {})
	dock_frame(fixture, {})
	testing.expect(t, fixture.content[0] != ui.UI_NODE_NONE)
	testing.expect(t, fixture.content[1] == ui.UI_NODE_NONE) // hidden tab
	testing.expect(t, fixture.content[2] != ui.UI_NODE_NONE)

	ra, rc := fixture.ctx.rect[fixture.content[0]], fixture.ctx.rect[fixture.content[2]]
	testing.expect_value(t, ra.y, ui.UI_DOCK_TAB_HEIGHT)
	testing.expect(t, ra.x == 0 && rc.x > 390 && rc.x < 410)

	// Clicking tab b shows it.
	tab_b := center(fixture.dock.window_tab_rect[1])
	dock_frame(fixture, tab_b)
	dock_frame(fixture, tab_b, true)
	dock_frame(fixture, tab_b)
	dock_frame(fixture, tab_b)
	testing.expect(t, fixture.content[1] != ui.UI_NODE_NONE)
	testing.expect(t, fixture.content[0] == ui.UI_NODE_NONE)
}

@(test)
ui_dock_floating_controls :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)
	dock := &fixture.dock
	dock.close_icon, dock.maximize_icon, dock.restore_icon = 1, 2, 3
	dock_frame(fixture, {})
	dock_frame(fixture, {})
	p := center(dock.window_tab_rect[1])
	dock_frame(fixture, p)
	dock_frame(fixture, p, true)
	for k in 1 ..= 10 do dock_frame(fixture, p + {f32(k) * 20, f32(k) * 25}, true)
	r := dock.drag_root
	if !testing.expect(t, r > 0) do return
	dock_frame(fixture, p + {200, 250})
	dock_frame(fixture, {})
	ctx := fixture.ctx
	original := ctx.rect[dock.root_ui[r]]
	dock.root_rect[r] = {-90, 100, 1200, 900}
	dock_frame(fixture, {})
	testing.expect_value(t, ctx.rect[dock.root_ui[r]], SCREEN)
	dock.root_rect[r] = original
	dock_frame(fixture, {})
	// A module missing from this project must not leave a blank floating window.
	dock.window_seen[1] = 0
	dock_frame(fixture, {})
	testing.expect_value(t, dock.root_ui[r], ui.UI_NODE_NONE)
	dock_frame(fixture, {})
	testing.expect(t, fixture.content[1] != ui.UI_NODE_NONE)
	offsets := [3]f32{1.5, 1.5, 0.5}
	for offset, i in offsets {
		rect := ctx.rect[dock.root_ui[r]]
		button := [2]f32{rect.x + rect.w - 1 - offset * ctx.theme.row_height, rect.y + 12}
		dock_frame(fixture, button)
		dock_frame(fixture, button, true)
		dock_frame(fixture, button)
		dock_frame(fixture, {})
		if i == 0 do testing.expect_value(t, ctx.rect[dock.root_ui[r]], SCREEN)
		if i == 1 do testing.expect_value(t, ctx.rect[dock.root_ui[r]], original)
	}
	testing.expect(t, !ui.ui_dock_window_open(dock, "b"))
	ui.ui_dock_show_window(dock, "b")
	dock_frame(fixture, {})
	testing.expect(t, fixture.content[1] != ui.UI_NODE_NONE)
}

@(test)
ui_dock_tears_off_and_docks_back :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	dock := &fixture.dock

	dock_frame(fixture, {})
	dock_frame(fixture, {})

	left := dock.window_node[1]

	// Drag tab b down into the middle of the right leaf: it tears off.
	p := center(dock.window_tab_rect[1])
	dock_frame(fixture, p)
	dock_frame(fixture, p, true)
	for k in 1 ..= 10 do dock_frame(fixture, p + {f32(k) * 20, f32(k) * 25}, true)
	testing.expect_value(t, dock.drag, ui.Ui_Dock_Drag.Root)

	r := dock.drag_root
	testing.expect(t, r > 0 && dock.root_node[r] != ui.UI_DOCK_NONE)
	testing.expect(t, dock.window_node[1] != left)
	testing.expect(t, fixture.content[1] != ui.UI_NODE_NONE) // shown in its floating window

	// Release in the open: it stays floating.
	q := p + {200, 250}
	dock_frame(fixture, q)
	dock_frame(fixture, q)
	testing.expect(t, dock.root_node[r] != ui.UI_DOCK_NONE)

	// Drag it by its single tab onto the center target of the right leaf.
	tab := center(dock.window_tab_rect[1])
	dock_frame(fixture, tab, true)

	right := dock.window_node[2]
	target := center(dock.node_rect[right])
	for k in 1 ..= 8 do dock_frame(fixture, tab + (target - tab) * f32(k) / 8, true)
	dock_frame(fixture, target, true)
	testing.expect_value(t, dock.target, ui.Ui_Dock_Target.Center)
	dock_frame(fixture, target)
	testing.expect_value(t, dock.root_node[r], ui.UI_DOCK_NONE)
	testing.expect_value(t, dock.window_node[1], right)
	testing.expect_value(t, dock.node_active[right], i16(1))
	dock_frame(fixture, target)
	testing.expect(t, fixture.content[1] != ui.UI_NODE_NONE)
	testing.expect(t, fixture.content[2] == ui.UI_NODE_NONE)
}

@(test)
ui_dock_side_target_splits_the_leaf :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	dock := &fixture.dock

	dock_frame(fixture, {})
	dock_frame(fixture, {})
	// Tear b off, then drop it on the bottom target of the right leaf.
	p := center(dock.window_tab_rect[1])
	dock_frame(fixture, p)
	dock_frame(fixture, p, true)
	for k in 1 ..= 6 do dock_frame(fixture, p + {0, f32(k) * 40}, true)
	testing.expect_value(t, dock.drag, ui.Ui_Dock_Drag.Root)

	right := dock.window_node[2]
	target := center(dock.node_rect[right]) + {0, ui.UI_DOCK_TARGET_SIZE + ui.UI_DOCK_TARGET_GAP}
	dock_frame(fixture, target, true)
	dock_frame(fixture, target, true)
	testing.expect_value(t, dock.target, ui.Ui_Dock_Target.Bottom)
	dock_frame(fixture, target)

	split := dock.node_parent[dock.window_node[1]]
	testing.expect_value(t, dock.node_kind[split], ui.Ui_Dock_Node_Kind.Split)
	testing.expect_value(t, dock.node_axis[split], ui.Ui_Axis.Vertical)
	testing.expect_value(t, dock.node_child[split][1], dock.window_node[1])
	testing.expect_value(t, dock.node_child[split][0], right)
	dock_frame(fixture, {})
	dock_frame(fixture, {})

	rb, rc := fixture.ctx.rect[fixture.content[1]], fixture.ctx.rect[fixture.content[2]]
	testing.expect(t, rb.y > rc.y && rb.x == rc.x)
	// Every window still shown: a (left), b and c (right, split).
	for n in fixture.content do testing.expect(t, n != ui.UI_NODE_NONE)
}

@(test)
ui_dock_emptied_leaf_collapses :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	dock := &fixture.dock

	dock_frame(fixture, {})
	dock_frame(fixture, {})
	// Tear c (alone in the right leaf) off: the split collapses to the left leaf.
	p := center(dock.window_tab_rect[2])
	dock_frame(fixture, p)
	dock_frame(fixture, p, true)
	for k in 1 ..= 6 do dock_frame(fixture, p + {-f32(k) * 30, f32(k) * 40}, true)

	space := ui.ui_dock_space_node(dock)
	testing.expect_value(t, dock.node_kind[space], ui.Ui_Dock_Node_Kind.Leaf)
	testing.expect_value(t, dock.window_node[0], space)
	dock_frame(fixture, {})
	dock_frame(fixture, {})
	testing.expect_value(t, fixture.ctx.rect[fixture.content[0]].w, 800)
}

// A window's icon shows in its tab (frame state: the saved layout is unchanged).
@(test)
ui_dock_tab_shows_window_icon :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	before := make([]u8, ui.ui_dock_saved_size())
	defer delete(before)
	ui.ui_dock_save(&fixture.dock, before)

	for _ in 0 ..< 2 {
		c := fixture.ctx
		ui.ui_begin_frame(c, SCREEN, {})
		ui.ui_dock_space(c, &fixture.dock)

		if ui.ui_dock_window_begin(c, &fixture.dock, "a", "Alpha", icon = 5) != ui.UI_NODE_NONE do ui.ui_dock_window_end(c)
		if ui.ui_dock_window_begin(c, &fixture.dock, "c", "Gamma") != ui.UI_NODE_NONE do ui.ui_dock_window_end(c)

		ui.ui_dock_end(c, &fixture.dock)
		ui.ui_layout_system(c)
	}

	found := false
	for n in 0 ..< int(fixture.ctx.node_count) do if fixture.ctx.icon[n] == 5 do found = true
	testing.expect(t, found, "tab label carries the icon")

	after := make([]u8, ui.ui_dock_saved_size())
	defer delete(after)
	ui.ui_dock_save(&fixture.dock, after)

	same := true
	for b, i in before do if after[i] != b do same = false
	testing.expect(t, same, "saved layout unchanged by icons")
}

// A host adds a window that an older saved layout lacks next to another one.
@(test)
ui_dock_window_leaf_finds_the_tab_leaf :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	dock := &fixture.dock
	left := ui.ui_dock_window_leaf(dock, "a")
	testing.expect(t, left != ui.UI_DOCK_NONE)
	testing.expect_value(t, ui.ui_dock_window_leaf(dock, "b"), left)
	testing.expect(t, ui.ui_dock_window_leaf(dock, "c") != left)
	testing.expect_value(t, ui.ui_dock_window_leaf(dock, "missing"), ui.UI_DOCK_NONE)
	ui.ui_dock_add_window(dock, ui.ui_dock_window_leaf(dock, "c"), "files", "Files")
	testing.expect_value(t, ui.ui_dock_window_leaf(dock, "files"), ui.ui_dock_window_leaf(dock, "c"))
}

@(test)
ui_dock_layout_round_trips_and_rejects_damage :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	buffer := make([]u8, ui.ui_dock_saved_size())
	defer delete(buffer)

	n := ui.ui_dock_save(&fixture.dock, buffer)
	testing.expect_value(t, n, len(buffer))

	g := new(ui.Ui_Dock)
	defer free(g)
	ui.ui_dock_init(g)
	testing.expect(t, ui.ui_dock_load(g, buffer))
	testing.expect_value(t, g.window_count, 3)
	testing.expect(t, g.layout == fixture.dock.layout)

	// Damaged copies are rejected and leave the dock untouched.
	testing.expect(t, !ui.ui_dock_load(g, buffer[:n - 1]))

	bad := make([]u8, n)
	defer delete(bad)
	copy(bad, buffer)
	bad[0] ~= 0xFF // magic
	testing.expect(t, !ui.ui_dock_load(g, bad))

	h := new(ui.Ui_Dock)
	defer free(h)
	h^ = fixture.dock

	space := ui.ui_dock_space_node(h)
	h.node_child[space][1] = 63 // a free node
	ui.ui_dock_save(h, bad)
	testing.expect(t, !ui.ui_dock_load(g, bad))
	h^ = fixture.dock
	h.node_parent[space] = h.node_child[space][0] // cycle
	ui.ui_dock_save(h, bad)
	testing.expect(t, !ui.ui_dock_load(g, bad))
	testing.expect(t, g.layout == fixture.dock.layout)
}

@(test)
ui_dock_close_reopen_survives_save :: proc(t: ^testing.T) {
	d := new(ui.Ui_Dock)
	defer free(d)
	ui.ui_dock_init(d)

	left, right := ui.ui_dock_split(d, ui.ui_dock_space_node(d), .Horizontal, 0.5)
	a := int(ui.ui_dock_add_window(d, left, "a", "A"))

	ui.ui_dock_add_window(d, right, "b", "B")
	ui.ui_dock_set_window_open(d, a, false)

	_, open, _ := ui.ui_dock_window_info(d, a)
	testing.expect(t, !open)
	testing.expect(t, ui.ui_dock_window_known(d, "a"))
	testing.expect_value(t, ui.ui_dock_window_leaf(d, "a"), ui.UI_DOCK_NONE)
	// Closed stays closed after a save / load round trip.
	buffer := make([]u8, ui.ui_dock_saved_size())
	defer delete(buffer)
	testing.expect(t, ui.ui_dock_save(d, buffer) > 0)

	d2 := new(ui.Ui_Dock)
	defer free(d2)
	testing.expect(t, ui.ui_dock_load(d2, buffer))
	_, open, _ = ui.ui_dock_window_info(d2, a)
	testing.expect(t, !open)
	// Reopened as the shown tab of the dock space's first leaf.
	ui.ui_dock_set_window_open(d2, a, true)
	testing.expect(t, ui.ui_dock_window_leaf(d2, "a") != ui.UI_DOCK_NONE)
	testing.expect_value(t, int(d2.node_active[ui.ui_dock_window_leaf(d2, "a")]), a)
}

// A saved tab the host never declares (a panel of a module the project no
// longer loads) shows during the first frame only (the saved active tab
// survives the tab bar declared before the windows), then is hidden: its
// leaf shows another window, and the layout keeps it for when it returns.
@(test)
ui_dock_hides_a_never_declared_tab_after_the_first_frame :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	dock := &fixture.dock
	left := ui.ui_dock_window_leaf(dock, "a")
	ghost := ui.ui_dock_add_window(dock, left, "ghost", "Ghost") // added last: the active tab of the left leaf

	dock_frame(fixture, {})
	testing.expect_value(t, dock.node_active[left], ghost) // grace frame: the saved active tab is kept

	dock_frame(fixture, {})
	dock_frame(fixture, {})
	testing.expect(t, dock.node_active[left] != ghost)
	testing.expect(t, fixture.content[0] != ui.UI_NODE_NONE) // "a" shown instead
	testing.expect_value(t, ui.ui_dock_window_leaf(dock, "ghost"), left) // still in the layout
}

// A tab added mid-session (opening a document) is shown even though the host
// declares it after the tab bar of that frame.
@(test)
ui_dock_shows_a_tab_added_mid_session :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	dock := &fixture.dock
	c := fixture.ctx
	left := ui.ui_dock_window_leaf(dock, "a")

	dock_frame(fixture, {})
	dock_frame(fixture, {})

	late := ui.UI_DOCK_NONE
	shown := false

	for frame in 0 ..< 3 {
		ui.ui_begin_frame(c, SCREEN, {})
		ui.ui_dock_space(c, dock)

		for key in DOCK_KEYS {
			if ui.ui_dock_window_begin(c, dock, key, key) != ui.UI_NODE_NONE do ui.ui_dock_window_end(c)
		}

		if frame == 0 do late = ui.ui_dock_add_window(dock, left, "late", "Late") // e.g. a double click in a panel

		if content := ui.ui_dock_window_begin(c, dock, "late", "Late"); content != ui.UI_NODE_NONE {
			shown = true
			ui.ui_dock_window_end(c)
		}

		ui.ui_dock_end(c, dock)
		ui.ui_layout_system(c)
	}

	testing.expect_value(t, dock.node_active[left], late)
	testing.expect(t, shown)
}

@(test)
ui_dock_floating_placement_opens_undocked :: proc(t: ^testing.T) {
	fixture := dock_fixture()
	defer dock_fixture_free(fixture)

	c, dock := fixture.ctx, &fixture.dock
	SCREEN := ui.Ui_Rect{0, 0, 1000, 700}

	// First declaration with .Floating registers closed (not docked onto root 0).
	ui.ui_begin_frame(c, SCREEN, {})
	ui.ui_dock_space(c, dock)
	for key in DOCK_KEYS {
		if ui.ui_dock_window_begin(c, dock, key, key) != ui.UI_NODE_NONE do ui.ui_dock_window_end(c)
	}
	if ui.ui_dock_window_begin(c, dock, "physics", "Physics", placement = .Floating) != ui.UI_NODE_NONE {
		ui.ui_dock_window_end(c)
	}
	ui.ui_dock_end(c, dock)
	ui.ui_layout_system(c)

	testing.expect(t, ui.ui_dock_window_known(dock, "physics"), "registered in dock")
	testing.expect(t, !ui.ui_dock_window_open(dock, "physics"), "starts closed")

	// Showing it opens a floating root (> 0), not docked onto the main space.
	testing.expect(t, ui.ui_dock_show_window(dock, "physics"))
	testing.expect(t, ui.ui_dock_window_open(dock, "physics"), "now open")

	floating_roots := 0
	for root in 1 ..< ui.UI_DOCK_ROOTS_MAX do if dock.root_node[root] != ui.UI_DOCK_NONE do floating_roots += 1
	testing.expect_value(t, floating_roots, 1)

	// Next frame declares its content inside the floating root.
	shown := false
	ui.ui_begin_frame(c, SCREEN, {})
	ui.ui_dock_space(c, dock)
	for key in DOCK_KEYS {
		if ui.ui_dock_window_begin(c, dock, key, key) != ui.UI_NODE_NONE do ui.ui_dock_window_end(c)
	}
	if ui.ui_dock_window_begin(c, dock, "physics", "Physics", placement = .Floating) != ui.UI_NODE_NONE {
		shown = true
		ui.ui_dock_window_end(c)
	}
	ui.ui_dock_end(c, dock)
	ui.ui_layout_system(c)

	testing.expect(t, shown, "floating window draws its content")
}
