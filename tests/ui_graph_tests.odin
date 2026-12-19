package darkwings_tests

// dGUI graph canvas (dgui/graph.odin): validation, geometry, interaction, drawing.

import "core:math/linalg"
import "core:testing"
import ui "dgui:dgui"

// Two nodes: node 0 has 2 inputs + 1 output (pins 0, 1, 2), node 1 has 1 input (pin 3).
@(private = "file")
Graph_Fixture :: struct {
	pos:      [2][2]f32,
	title:    [2]string,
	color:    [2]ui.Ui_Color,
	first:    [2]u32,
	count:    [2]u32,
	selected: [2]bool,
	kind:     [4]ui.Ui_Graph_Pin_Kind,
	type:     [4]u16,
	output:   [4]bool,
	label:    [4]string,
	from:     [1]u32,
	to:       [1]u32,
	link_sel: [1]bool,
	colors:   [2]ui.Ui_Color,
}

@(private = "file")
graph_fixture :: proc(fixture: ^Graph_Fixture, links := 0) -> ui.Ui_Graph {
	fixture.pos = {{0, 0}, {300, 0}}
	fixture.title = {"Source", "Sink"}
	fixture.first = {0, 3}
	fixture.count = {3, 1}
	fixture.output = {false, false, true, false}
	fixture.kind = {.Exec, .Data, .Exec, .Exec}
	fixture.type = {0, 1, 0, 0}
	fixture.label = {"In", "Value", "Out", "In"}
	fixture.from, fixture.to = {2}, {3}
	fixture.colors = {{255, 255, 255, 255}, {80, 200, 80, 255}}
	return {node_pos = fixture.pos[:], node_title = fixture.title[:], node_color = fixture.color[:], node_pin_first = fixture.first[:],
	        node_pin_count = fixture.count[:], selected = fixture.selected[:], pin_kind = fixture.kind[:], pin_type = fixture.type[:],
	        pin_output = fixture.output[:], pin_label = fixture.label[:], link_from = fixture.from[:links], link_to = fixture.to[:links],
	        link_selected = fixture.link_sel[:links], type_colors = fixture.colors[:]}
}

@(test)
test_graph_valid_rejects_mismatch :: proc(t: ^testing.T) {
	fixture: Graph_Fixture
	g := graph_fixture(&fixture, 1)
	testing.expect(t, ui.ui_graph_valid(&g))

	bad := g
	bad.selected = fixture.selected[:1]
	testing.expect(t, !ui.ui_graph_valid(&bad), "selected length")
	fixture.first[1] = 2
	testing.expect(t, !ui.ui_graph_valid(&g), "pin ranges not contiguous")
	fixture.first[1] = 3
	fixture.output[1] = true // node 0: input, output, output -> fine
	testing.expect(t, ui.ui_graph_valid(&g))
	fixture.output = {false, true, false, false} // input after an output
	testing.expect(t, !ui.ui_graph_valid(&g), "input after output")
	fixture.output = {false, false, true, false}
	fixture.type[1] = 2
	testing.expect(t, !ui.ui_graph_valid(&g), "type out of range")
	fixture.type[1] = 1
	fixture.from = {3}
	testing.expect(t, !ui.ui_graph_valid(&g), "link from an input")
}

@(test)
test_graph_zoom_clamps_keeps_cursor :: proc(t: ^testing.T) {
	view := ui.Ui_Graph_View{pan = {10, 20}, zoom = 1}
	origin, cursor := [2]f32{100, 50}, [2]f32{300, 200}
	before := ui.ui_graph_to_graph(view, origin, cursor)

	ui.ui_graph_zoom_at(&view, origin, cursor, 2)
	ui.ui_graph_zoom_at(&view, origin, cursor, 1.5)
	testing.expect_value(t, view.zoom, f32(2))

	after := ui.ui_graph_to_graph(view, origin, cursor)
	testing.expect(t, linalg.length(after - before) < 1e-3, "cursor point kept")
	ui.ui_graph_zoom_at(&view, origin, cursor, 0.01)
	testing.expect_value(t, view.zoom, ui.UI_GRAPH_ZOOM_MIN)
}

@(test)
test_graph_pin_pos :: proc(t: ^testing.T) {
	fixture: Graph_Fixture
	g := graph_fixture(&fixture)
	s := ui.UI_GRAPH_STYLE_METRICS
	p1 := ui.ui_graph_pin_pos(&g, &s, 1)
	testing.expect_value(t, p1, [2]f32{0, s.header_height + 1.5 * s.pin_spacing})

	p2 := ui.ui_graph_pin_pos(&g, &s, 2)
	testing.expect_value(t, p2, [2]f32{s.node_width, s.header_height + 0.5 * s.pin_spacing})

	p3 := ui.ui_graph_pin_pos(&g, &s, 3)
	testing.expect_value(t, p3, [2]f32{300, s.header_height + 0.5 * s.pin_spacing})

	size := ui.ui_graph_node_size(&g, &s, 0)
	testing.expect_value(t, size, [2]f32{s.node_width, s.header_height + 2 * s.pin_spacing})
}

@(test)
test_graph_wire_segments_range :: proc(t: ^testing.T) {
	testing.expect_value(t, ui.ui_graph_wire_segments(0), 16)
	testing.expect_value(t, ui.ui_graph_wire_segments(240), 30)
	testing.expect_value(t, ui.ui_graph_wire_segments(10000), 64)
}

@(test)
test_graph_bezier_ends :: proc(t: ^testing.T) {
	a, b := [2]f32{0, 0}, [2]f32{200, 100}
	testing.expect(t, linalg.length(ui.ui_graph_bezier(a, b, 0) - a) < 1e-4)
	testing.expect(t, linalg.length(ui.ui_graph_bezier(a, b, 1) - b) < 1e-4)

	mid := ui.ui_graph_bezier(a, b, 0.5)
	testing.expect(t, abs(mid.x - 100) < 1e-3 && abs(mid.y - 50) < 1e-3, "symmetric midpoint")
}

// =============================================================================
// Interaction: a 400 x 300 canvas at (0, 0), view at pan 0 / zoom 1, so
// canvas pixels = graph units. Pin 2 (node 0 output) at (160, 34), pin 3
// (node 1 input) at (300, 34), pin 0 (node 0 input) at (0, 34).
// =============================================================================

@(private = "file")
Graph_Ui :: struct {
	ctx:    ^ui.Ui_Context,
	memory: []byte,
	f:      Graph_Fixture,
	g:      ui.Ui_Graph,
	view:   ui.Ui_Graph_View,
	style:  ui.Ui_Graph_Style,
	edits:  [8]ui.Ui_Graph_Edit,
	cap:    int,
	allow:  bool,
}

@(private = "file")
graph_ui_make :: proc(links := 0, custom := i32(4096), atlas: ^ui.Ui_Font_Atlas = nil) -> ^Graph_Ui {
	graph_ui := new(Graph_Ui)
	config := ui.Ui_Config{node_capacity = 16, draw_capacity = 4096, text_capacity = 256, custom_capacity = custom} // text: tooltips

	graph_ui.ctx = new(ui.Ui_Context)
	graph_ui.memory = make([]byte, ui.ui_required_memory(config))
	assert(ui.ui_init(graph_ui.ctx, graph_ui.memory, config, atlas))
	graph_ui.g = graph_fixture(&graph_ui.f, links)
	graph_ui.view = {zoom = 1}
	graph_ui.style = ui.UI_GRAPH_STYLE_METRICS
	graph_ui.cap, graph_ui.allow = len(graph_ui.edits), true
	graph_frame(graph_ui, {mouse_pos = {-100, -100}}) // lays the canvas out (hit-testing uses the previous frame)

	return graph_ui
}

@(private = "file")
graph_ui_free :: proc(graph_ui: ^Graph_Ui) {
	delete(graph_ui.memory); free(graph_ui.ctx); free(graph_ui)
}

@(private = "file")
graph_allow :: proc "contextless" (user: rawptr, out_pin, in_pin: u32) -> bool {
	return (^Graph_Ui)(user).allow
}

@(private = "file")
graph_frame :: proc(graph_ui: ^Graph_Ui, input: ui.Ui_Input) -> []ui.Ui_Graph_Edit {
	ui.ui_begin_frame(graph_ui.ctx, {0, 0, 400, 300}, input)
	ui.ui_begin_node(graph_ui.ctx, {size_mode = {.Fixed, .Fixed}, size = {400, 300}})

	n := ui.ui_graph(graph_ui.ctx, "graph", &graph_ui.g, &graph_ui.view, &graph_ui.style, graph_allow, graph_ui, graph_ui.edits[:graph_ui.cap])

	ui.ui_end_node(graph_ui.ctx)
	ui.ui_layout_system(graph_ui.ctx)
	ui.ui_build_draw_commands_system(graph_ui.ctx)

	return graph_ui.edits[:n]
}

// Press at `a`, move through the midpoint, release at `b`; edits of all frames.
@(private = "file")
graph_drag :: proc(graph_ui: ^Graph_Ui, a, b: [2]f32, button := ui.Ui_Mouse_Button.Left, mods := ui.Ui_Modifiers{}) -> (all: [dynamic]ui.Ui_Graph_Edit) {
	steps := [?]ui.Ui_Input{
		{mouse_pos = a, mouse_down = {button}, modifiers = mods},
		{mouse_pos = (a + b) * 0.5, mouse_down = {button}, modifiers = mods},
		{mouse_pos = b, mouse_down = {button}, modifiers = mods},
		{mouse_pos = b, modifiers = mods},
	}

	for s in steps do append(&all, ..graph_frame(graph_ui, s))

	return
}

@(test)
test_graph_link_drag :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)

	edits := graph_drag(graph_ui, {160, 34}, {301, 35})
	defer delete(edits)
	testing.expect_value(t, len(edits), 1)

	if len(edits) != 1 do return

	testing.expect_value(t, edits[0].kind, ui.Ui_Graph_Edit_Kind.Link)
	testing.expect_value(t, edits[0].a, u32(2))
	testing.expect_value(t, edits[0].b, u32(3))
	// Dragged from the input end: still reported output -> input.
	back := graph_drag(graph_ui, {300, 34}, {160, 34})
	defer delete(back)
	testing.expect(t, len(back) == 1 && back[0].a == 2 && back[0].b == 3, "input -> output drag")
}

@(test)
test_graph_link_rejects :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)

	same := graph_drag(graph_ui, {160, 34}, {0, 34}) // output -> input of the same node
	defer delete(same)
	testing.expect_value(t, len(same), 0)
	graph_ui.allow = false

	vetoed := graph_drag(graph_ui, {160, 34}, {300, 34})
	defer delete(vetoed)
	testing.expect_value(t, len(vetoed), 0)
	graph_ui.allow = true

	empty := graph_drag(graph_ui, {160, 34}, {250, 200}) // released on nothing: the add menu, to link a new node
	defer delete(empty)
	testing.expect(t, len(empty) == 1 && empty[0].kind == .Link_Menu && empty[0].a == 2, "link menu")
	if len(empty) == 1 do testing.expect_value(t, empty[0].at, [2]f32{250, 200})

	in_place := graph_drag(graph_ui, {160, 34}, {161, 34}) // a click on a pin, no drag: nothing
	defer delete(in_place)
	testing.expect_value(t, len(in_place), 0)
}

@(test)
test_graph_link_drop_on_node_body :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)

	edits := graph_drag(graph_ui, {160, 34}, {420, 30}) // the Sink's body, away from its pin
	defer delete(edits)
	testing.expect(t, len(edits) == 1 && edits[0].kind == .Link && edits[0].a == 2 && edits[0].b == 3, "linked to the node's free pin")
}

@(test)
test_graph_frame_eases_and_shortcuts :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)

	click := graph_drag(graph_ui, {380, 20}, {380, 20}) // selects (and focuses) the Sink
	defer delete(click)
	testing.expect(t, graph_ui.f.selected[1] && !graph_ui.f.selected[0], "sink selected")

	// F: the Sink (300..460 x 0..44) centered in the 400 x 300 canvas, zoom capped at 1.
	graph_frame(graph_ui, {mouse_pos = {380, 20}, keys_pressed = {.F}})
	testing.expect_value(t, graph_ui.view.goal_zoom, f32(1))
	testing.expect_value(t, graph_ui.view.goal_pan, [2]f32{180, -128})
	testing.expect_value(t, graph_ui.view.pan, [2]f32{0, 0}) // no time elapsed yet

	time := 1.0 / 60.0
	graph_frame(graph_ui, {mouse_pos = {380, 20}, time = time})
	testing.expect(t, graph_ui.view.pan.x > 0 && graph_ui.view.pan.x < 180, "eases, not jumps")

	for _ in 0 ..< 30 {
		time += 0.1
		graph_frame(graph_ui, {mouse_pos = {380, 20}, time = time})
	}

	testing.expect_value(t, graph_ui.view.pan, [2]f32{180, -128})

	// A tool setting the view itself cancels the animation.
	graph_ui.view.pan = {7, 7}
	graph_frame(graph_ui, {mouse_pos = {380, 20}, time = time + 1})
	testing.expect_value(t, graph_ui.view.pan, [2]f32{7, 7})

	duplicate := graph_frame(graph_ui, {mouse_pos = {380, 20}, modifiers = {.Ctrl}, keys_pressed = {.D}})
	testing.expect(t, len(duplicate) == 1 && duplicate[0].kind == .Duplicate, "Ctrl+D")

	cut := graph_frame(graph_ui, {mouse_pos = {380, 20}, modifiers = {.Ctrl}, keys_pressed = {.X}})
	testing.expect(t, len(cut) == 2 && cut[0].kind == .Copy && cut[1].kind == .Delete_Selected, "Ctrl+X = copy + delete")

	paste := graph_frame(graph_ui, {mouse_pos = {380, 20}, modifiers = {.Ctrl}, keys_pressed = {.V}})
	testing.expect(t, len(paste) == 1 && paste[0].kind == .Paste, "Ctrl+V")
	if len(paste) == 1 do testing.expect_value(t, paste[0].at, [2]f32{387, 27}) // cursor in graph space
}

@(test)
test_graph_box_select :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)
	graph_ui.f.selected[0] = true

	edits := graph_drag(graph_ui, {250, 200}, {390, 10}) // crosses node 1 only
	defer delete(edits)
	testing.expect_value(t, len(edits), 0)
	testing.expect_value(t, graph_ui.f.selected, [2]bool{false, true})
	// Shift adds.
	more := graph_drag(graph_ui, {20, 200}, {60, 30}, mods = {.Shift})
	defer delete(more)
	testing.expect_value(t, graph_ui.f.selected, [2]bool{true, true})
}

@(test)
test_graph_move_delta :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)
	graph_ui.view.zoom = 2 // canvas pixels / 2 = graph units

	edits := graph_drag(graph_ui, {50, 10}, {110, 50})
	defer delete(edits)
	testing.expect_value(t, graph_ui.f.selected, [2]bool{true, false})
	testing.expect_value(t, len(edits), 1)

	if len(edits) != 1 do return

	testing.expect_value(t, edits[0].kind, ui.Ui_Graph_Edit_Kind.Move_Nodes)
	testing.expect_value(t, edits[0].delta, [2]f32{30, 20})
	testing.expect_value(t, graph_ui.f.pos[0], [2]f32{0, 0}) // the tool applies the move
}

@(test)
test_graph_edit_cap :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make(links = 1)
	defer graph_ui_free(graph_ui)
	graph_ui.cap = 0

	none := graph_drag(graph_ui, {160, 34}, {300, 34})
	defer delete(none)
	testing.expect_value(t, len(none), 0)
	graph_ui.cap = 1

	unlink := graph_drag(graph_ui, {300, 34}, {300, 34}, mods = {.Alt}) // Alt+click: unlink
	defer delete(unlink)
	testing.expect(t, len(unlink) == 1 && unlink[0].kind == .Unlink && unlink[0].a == 0, "unlink link 0")
	// Invalid graph: nothing.
	graph_ui.g.selected = graph_ui.f.selected[:1]

	bad := graph_drag(graph_ui, {160, 34}, {300, 34})
	defer delete(bad)
	testing.expect_value(t, len(bad), 0)
}

@(test)
test_graph_right_click_menu :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)
	graph_ui.view.pan = {100, 0}

	click := graph_drag(graph_ui, {200, 150}, {200, 150}, .Right)
	defer delete(click)
	testing.expect(t, len(click) == 1 && click[0].kind == .Add_Node_Menu, "menu edit")

	if len(click) == 1 do testing.expect_value(t, click[0].at, [2]f32{300, 150})

	pan := graph_drag(graph_ui, {200, 150}, {150, 100}, .Right) // dragged: pans, no menu
	defer delete(pan)
	testing.expect_value(t, len(pan), 0)
	testing.expect_value(t, graph_ui.view.pan, [2]f32{150, 50})

	// Right-click on pin 2 (graph (160, 34), screen (10, -16) -> pan back to 0 first).
	graph_ui.view.pan = {0, 0}
	pin_click := graph_drag(graph_ui, {160, 34}, {160, 34}, .Right)
	defer delete(pin_click)
	testing.expect(t, len(pin_click) == 1 && pin_click[0].kind == .Pin_Menu && pin_click[0].a == 2, "right-click on pin emits Pin_Menu")
}

// =============================================================================
// Drawing
// =============================================================================

@(private = "file")
GRAPH_TTF :: #load("assets/fonts/selawik_regular.ttf")

@(private = "file")
graph_count :: proc(graph_ui: ^Graph_Ui, kind: ui.Ui_Draw_Kind, shape: ui.Ui_Shape) -> (n: int) {
	for c in graph_ui.ctx.custom_cmds[:graph_ui.ctx.custom_count] do if c.kind == kind && (kind == .Glyph || c.shape == shape) do n += 1

	return
}

@(test)
test_graph_culls_offscreen :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make(links = 1)
	defer graph_ui_free(graph_ui)
	graph_frame(graph_ui, {mouse_pos = {-100, -100}})

	near := int(graph_ui.ctx.custom_count)

	testing.expect(t, graph_count(graph_ui, .Rect, .Segment) > 0, "wire drawn")
	testing.expect(t, graph_count(graph_ui, .Rect, .Triangle_Right) > 0, "exec pins drawn")
	graph_ui.view.pan = {5000, 5000}
	graph_frame(graph_ui, {mouse_pos = {-100, -100}})
	testing.expect_value(t, graph_count(graph_ui, .Rect, .Segment), 0)
	testing.expect_value(t, graph_count(graph_ui, .Rect, .Triangle_Right), 0)
	testing.expect(t, int(graph_ui.ctx.custom_count) < near, "fewer commands")
}

@(test)
test_graph_draws_wire_segments :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make(links = 1)
	defer graph_ui_free(graph_ui)
	graph_ui.f.pos[1] = {400, 0} // wire 160 -> 400: 240 px
	graph_frame(graph_ui, {mouse_pos = {-100, -100}})
	testing.expect_value(t, graph_count(graph_ui, .Rect, .Segment), 60) // 30 outline + 30 core
	// Budget too small for full wires: 4 segments.
	small := graph_ui_make(links = 1, custom = 120)
	defer graph_ui_free(small)
	small.f.pos[1] = {400, 0}
	graph_frame(small, {mouse_pos = {-100, -100}})
	testing.expect_value(t, graph_count(small, .Rect, .Segment), 4)
}

@(test)
test_graph_hides_pin_labels_zoomed_out :: proc(t: ^testing.T) {
	atlas := new(ui.Ui_Font_Atlas)
	defer free(atlas)

	pixels := make([]u8, 512 * 512)
	defer delete(pixels)

	fonts := [?]ui.Ui_Font_Desc{{ttf = GRAPH_TTF, size = 8}, {ttf = GRAPH_TTF, size = 10}, {ttf = GRAPH_TTF, size = 13}}
	testing.expect(t, ui.ui_font_atlas_build(atlas, pixels, 512, 512, fonts[:]))

	graph_ui := graph_ui_make(atlas = atlas)
	defer graph_ui_free(graph_ui)

	font_ids := [?]ui.Ui_Font{0, 1, 2}
	sizes := [?]f32{8, 10, 13}
	graph_ui.style.fonts, graph_ui.style.font_sizes = font_ids[:], sizes[:]
	graph_frame(graph_ui, {mouse_pos = {-100, -100}})
	testing.expect_value(t, graph_count(graph_ui, .Glyph, .Rect), len("Source") + len("Sink") + len("InValueOutIn"))

	// Intermediate zoom: pin labels hidden, node titles still fit and draw.
	graph_ui.view.zoom = 0.52
	graph_frame(graph_ui, {mouse_pos = {-100, -100}})
	testing.expect_value(t, graph_count(graph_ui, .Glyph, .Rect), len("Source") + len("Sink"))

	// Far zoom-out: node titles also hide so they never overflow shrunken headers.
	graph_ui.view.zoom = 0.35
	graph_frame(graph_ui, {mouse_pos = {-100, -100}})
	testing.expect_value(t, graph_count(graph_ui, .Glyph, .Rect), 0)
}

// A faulty node: its badge (header's right end, (140, 4) 16 x 16 at zoom 1)
// is hit-tested and shows the error as the canvas tooltip after the delay.
@(test)
test_graph_node_error_badge :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)

	node_error := [2]string{"Math: cannot combine float2 and float3", ""}
	graph_ui.g.node_error = node_error[:1]
	testing.expect(t, !ui.ui_graph_valid(&graph_ui.g), "wrong length")
	graph_ui.g.node_error = node_error[:]
	testing.expect(t, ui.ui_graph_valid(&graph_ui.g))

	testing.expect_value(t, ui.ui_graph_hit_error_badge(&graph_ui.g, &graph_ui.style, {148, 12}), 0)
	testing.expect_value(t, ui.ui_graph_hit_error_badge(&graph_ui.g, &graph_ui.style, {20, 12}), -1) // title, not the badge
	testing.expect_value(t, ui.ui_graph_hit_error_badge(&graph_ui.g, &graph_ui.style, {448, 12}), -1) // node 1 has no error

	badge := [2]f32{148, 12}
	graph_frame(graph_ui, {time = 0.1, mouse_pos = badge})
	graph_frame(graph_ui, {time = 0.1 + ui.UI_TOOLTIP_DELAY, mouse_pos = badge})
	testing.expect_value(t, int(graph_ui.ctx.hint_text.len), len(node_error[0]))

	graph_frame(graph_ui, {time = 0.2 + ui.UI_TOOLTIP_DELAY, mouse_pos = {20, 40}}) // node body: no tooltip
	testing.expect_value(t, int(graph_ui.ctx.hint_text.len), 0)
}

@(test)
test_graph_valid_link_selected_len :: proc(t: ^testing.T) {
	fixture: Graph_Fixture
	g := graph_fixture(&fixture, 1)
	testing.expect(t, ui.ui_graph_valid(&g))
	g.link_selected = {}
	testing.expect(t, ui.ui_graph_valid(&g), "optional")
	g.link_selected = fixture.selected[:2]
	testing.expect(t, !ui.ui_graph_valid(&g), "wrong length")
}

@(test)
test_graph_double_click_opens_node :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)

	all: [dynamic]ui.Ui_Graph_Edit
	defer delete(all)

	steps := [?]ui.Ui_Input{
		{mouse_pos = {80, 12}, mouse_down = {.Left}, time = 1},
		{mouse_pos = {80, 12}, time = 1.05},
		{mouse_pos = {80, 12}, mouse_down = {.Left}, time = 1.1},
		{mouse_pos = {80, 12}, time = 1.15},
	}

	for s in steps do append(&all, ..graph_frame(graph_ui, s))
	testing.expect_value(t, len(all), 1)

	if len(all) != 1 do return

	testing.expect_value(t, all[0].kind, ui.Ui_Graph_Edit_Kind.Open_Node)
	testing.expect_value(t, all[0].a, u32(0))
}

@(test)
test_graph_click_selects_link :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make(links = 1)
	defer graph_ui_free(graph_ui)
	graph_ui.f.selected[1] = true

	mid := ui.ui_graph_bezier({160, 34}, {300, 34}, 0.5)
	on := graph_drag(graph_ui, mid + {0, 3}, mid + {0, 3})
	defer delete(on)
	testing.expect_value(t, graph_ui.f.link_sel[0], true)
	testing.expect_value(t, graph_ui.f.selected, [2]bool{false, false})

	off := graph_drag(graph_ui, {380, 280}, {380, 280})
	defer delete(off)
	testing.expect_value(t, graph_ui.f.link_sel[0], false)
}

@(test)
test_graph_draws_arrows :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make(links = 1)
	defer graph_ui_free(graph_ui)
	graph_frame(graph_ui, {mouse_pos = {-100, -100}})

	plain := graph_ui.ctx.custom_count

	graph_ui.g.arrows = true
	graph_frame(graph_ui, {mouse_pos = {-100, -100}})
	testing.expect_value(t, graph_ui.ctx.custom_count, plain + 2)
}

@(test)
test_graph_node_preview_and_fold :: proc(t: ^testing.T) {
	graph_ui := graph_ui_make()
	defer graph_ui_free(graph_ui)

	previews := [2]ui.Ui_Graph_Preview{{kind = .Color, color = {255, 0, 0, 255}}, {}}
	graph_ui.g.node_preview = previews[:]
	style := ui.UI_GRAPH_STYLE_METRICS

	// Source: 2 pin rows (64) + preview (8 + 112) + fold strip (14).
	testing.expect_value(t, ui.ui_graph_node_size(&graph_ui.g, &style, 0).y, f32(198))
	testing.expect_value(t, ui.ui_graph_node_size(&graph_ui.g, &style, 1).y, f32(44)) // no preview: unchanged

	fold := graph_drag(graph_ui, {80, 190}, {80, 190}) // on the fold strip
	defer delete(fold)
	testing.expect(t, len(fold) == 1 && fold[0].kind == .Toggle_Preview && fold[0].a == 0, "fold strip click")
	testing.expect(t, !graph_ui.f.selected[0], "a fold click does not select")

	previews[0].kind = .Folded
	testing.expect_value(t, ui.ui_graph_node_size(&graph_ui.g, &style, 0).y, f32(78)) // the strip stays

	graph_ui.g.node_preview = previews[:1]
	testing.expect(t, !ui.ui_graph_valid(&graph_ui.g), "preview length must match the nodes")
}
