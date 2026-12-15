package darkwings_tests

// dGUI per-node custom draw ranges (ui_custom_*): node-local commands placed
// and clipped at build time, capacity, segment quads.

import "core:testing"
import ui "dgui:dgui"

@(private = "file")
make_custom_ui :: proc(custom: i32) -> (ui_context: ^ui.Ui_Context, memory: []byte) {
	config := ui.Ui_Config{node_capacity = 16, draw_capacity = 16, custom_capacity = custom}

	ui_context = new(ui.Ui_Context)
	memory = make([]byte, ui.ui_required_memory(config))
	ok := ui.ui_init(ui_context, memory, config)
	assert(ok)

	return
}

@(private = "file")
RED :: ui.Ui_Color{255, 0, 0, 255}

@(test)
test_custom_range_offset_clip :: proc(t: ^testing.T) {
	ctx, memory := make_custom_ui(8)
	defer { delete(memory); free(ctx) }
	ui.ui_begin_frame(ctx, {0, 0, 300, 200})

	root := ui.ui_begin_node(ctx, {size_mode = {.Fixed, .Fixed}, size = {300, 200}})
	node := ui.ui_begin_node(ctx, {flags = {.Floating}, offset = {50, 40}, size_mode = {.Fixed, .Fixed}, size = {100, 100},
	                               color = {1, 2, 3, 255}})
	ui.ui_custom_begin(ctx, node)
	testing.expect(t, ui.ui_custom_push(ctx, {rect = {10, 10, 20, 20}, color = RED, kind = .Rect}))
	testing.expect(t, ui.ui_custom_push(ctx, {rect = {90, 90, 30, 30}, color = RED, kind = .Rect})) // crosses the node edge
	ui.ui_custom_end(ctx)
	ui.ui_end_node(ctx)
	ui.ui_end_node(ctx)
	_ = root
	ui.ui_layout_system(ctx)

	cmds := ui.ui_build_draw_commands_system(ctx)
	testing.expect_value(t, len(cmds), 3)

	if len(cmds) != 3 do return

	testing.expect_value(t, cmds[0].color, ui.Ui_Color{1, 2, 3, 255}) // background first

	node_rect := ui.Ui_Rect{50, 40, 100, 100}

	testing.expect_value(t, cmds[1].rect, ui.Ui_Rect{60, 50, 20, 20})
	testing.expect_value(t, cmds[1].clip, node_rect)
	testing.expect_value(t, cmds[2].rect, ui.Ui_Rect{140, 130, 30, 30})
	testing.expect_value(t, cmds[2].clip, node_rect)
}

@(test)
test_custom_overflow_counts_dropped :: proc(t: ^testing.T) {
	ctx, memory := make_custom_ui(2)
	defer { delete(memory); free(ctx) }
	ui.ui_begin_frame(ctx, {0, 0, 100, 100})

	node := ui.ui_begin_node(ctx, {size_mode = {.Fixed, .Fixed}, size = {100, 100}})
	ui.ui_custom_begin(ctx, node)
	testing.expect(t, ui.ui_custom_push(ctx, {rect = {0, 0, 10, 10}, color = RED}))
	testing.expect(t, ui.ui_custom_push(ctx, {rect = {10, 0, 10, 10}, color = RED}))
	testing.expect(t, !ui.ui_custom_push(ctx, {rect = {20, 0, 10, 10}, color = RED}))
	ui.ui_custom_end(ctx)
	ui.ui_end_node(ctx)
	ui.ui_layout_system(ctx)

	cmds := ui.ui_build_draw_commands_system(ctx)
	testing.expect_value(t, len(cmds), 2)
	testing.expect_value(t, ctx.draw_dropped, 1)
	// No range open: rejected.
	testing.expect(t, !ui.ui_custom_push(ctx, {rect = {0, 0, 1, 1}, color = RED}))
}

@(test)
test_custom_segment_flip :: proc(t: ^testing.T) {
	ctx, memory := make_custom_ui(4)
	defer { delete(memory); free(ctx) }
	ui.ui_begin_frame(ctx, {0, 0, 100, 100})

	node := ui.ui_begin_node(ctx, {size_mode = {.Fixed, .Fixed}, size = {100, 100}})
	ui.ui_custom_begin(ctx, node)
	testing.expect(t, ui.ui_custom_segment(ctx, {0, 10}, {10, 0}, 2, RED))
	testing.expect(t, ui.ui_custom_segment(ctx, {20, 20}, {30, 30}, 2, RED))
	ui.ui_custom_end(ctx)
	ui.ui_end_node(ctx)
	ui.ui_layout_system(ctx)

	cmds := ui.ui_build_draw_commands_system(ctx)
	testing.expect_value(t, len(cmds), 2)

	if len(cmds) != 2 do return

	testing.expect(t, cmds[0].flip)
	testing.expect(t, !cmds[1].flip)
	testing.expect_value(t, cmds[0].shape, ui.Ui_Shape.Segment)
	testing.expect_value(t, cmds[0].border_width, f32(2))
	testing.expect_value(t, cmds[1].rect, ui.Ui_Rect{18, 18, 14, 14}) // inflated by thickness / 2 + 1
}
