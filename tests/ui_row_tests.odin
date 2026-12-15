package darkwings_tests

// Striped rows, full-width menu items and filling buttons (editor polish).

import "core:testing"
import ui "dgui:dgui"

@(private = "file")
ROW_TTF :: #load("assets/fonts/selawik_regular.ttf")

@(private = "file")
Row_Fixture :: struct {
	atlas:  ^ui.Ui_Font_Atlas,
	pixels: []u8,
	ctx:    ^ui.Ui_Context,
	memory: []byte,
}

@(private = "file")
row_fixture :: proc() -> (fixture: Row_Fixture) {
	fixture.atlas = new(ui.Ui_Font_Atlas)
	fixture.pixels = make([]u8, 512 * 512)

	fonts := [?]ui.Ui_Font_Desc{{ttf = ROW_TTF, size = 13}}
	assert(ui.ui_font_atlas_build(fixture.atlas, fixture.pixels, 512, 512, fonts[:]))

	config := ui.Ui_Config{node_capacity = 64, draw_capacity = 256, text_capacity = 1024}

	fixture.ctx = new(ui.Ui_Context)
	fixture.memory = make([]byte, ui.ui_required_memory(config))
	assert(ui.ui_init(fixture.ctx, fixture.memory, config, fixture.atlas))

	return
}

@(private = "file")
row_fixture_free :: proc(fixture: Row_Fixture) {
	delete(fixture.memory); free(fixture.ctx); delete(fixture.pixels); free(fixture.atlas)
}

// A 200 px wide column at (0, 0); the mouse far away (nothing hovered).
@(private = "file")
row_frame :: proc(ui_context: ^ui.Ui_Context, body: proc(ui_context: ^ui.Ui_Context)) {
	ui.ui_begin_frame(ui_context, {0, 0, 400, 300}, {mouse_pos = {390, 290}})
	ui.ui_begin_node(ui_context, {axis = .Vertical, size_mode = {.Fixed, .Fit}, size = {200, 0}})
	body(ui_context)
	ui.ui_end_node(ui_context)
	ui.ui_layout_system(ui_context)
}

@(private = "file")
first_glyph_x :: proc(cmds: []ui.Ui_Draw_Cmd) -> f32 {
	for c in cmds do if c.kind == .Glyph do return c.rect.x

	return -1
}

@(test)
ui_menu_item_fills_the_width_and_aligns_left :: proc(t: ^testing.T) {
	fixture := row_fixture()
	defer row_fixture_free(fixture)
	row_frame(fixture.ctx, proc(ui_context: ^ui.Ui_Context) { ui.ui_menu_item(ui_context, "item", "Open") })

	cmds := ui.ui_build_draw_commands_system(fixture.ctx)
	x := first_glyph_x(cmds)
	testing.expect(t, x >= 6 && x <= 12, "text starts near the left edge")

	row := fixture.ctx.rect[1]
	testing.expect_value(t, row.w, 200)
	testing.expect_value(t, row.h, fixture.ctx.theme.row_height)
}

@(test)
ui_rows_stripe_every_other_line :: proc(t: ^testing.T) {
	fixture := row_fixture()
	defer row_fixture_free(fixture)

	th := &fixture.ctx.theme
	testing.expect(t, th.row_stripe.a > 0, "default theme has a stripe color")
	row_frame(fixture.ctx, proc(ui_context: ^ui.Ui_Context) {
		ui.ui_menu_item(ui_context, "m", "a", key_index = 0)
		ui.ui_menu_item(ui_context, "m", "b", key_index = 1, stripe = true)
		ui.ui_tree_node(ui_context, "t", "c", 0, leaf = true, key_index = 0)
		ui.ui_tree_node(ui_context, "t", "d", 0, leaf = true, key_index = 1, stripe = true)
		ui.ui_property_begin(ui_context, "e")
		ui.ui_property_end(ui_context)
		ui.ui_property_begin(ui_context, "f", stripe = true)
		ui.ui_property_end(ui_context)
	})
	stripes := 0
	for command in ui.ui_build_draw_commands_system(fixture.ctx) do if command.kind == .Rect && command.color == th.row_stripe do stripes += 1
	testing.expect_value(t, stripes, 3)
	// Selection wins over the stripe.
	row_frame(fixture.ctx, proc(ui_context: ^ui.Ui_Context) { ui.ui_tree_node(ui_context, "t", "d", 0, leaf = true, selected = true, stripe = true) })
	for command in ui.ui_build_draw_commands_system(fixture.ctx) do testing.expect(t, command.color != th.row_stripe || command.kind != .Rect, "selected row not striped")
}

@(test)
ui_buttons_fill_their_row :: proc(t: ^testing.T) {
	fixture := row_fixture()
	defer row_fixture_free(fixture)
	row_frame(fixture.ctx, proc(ui_context: ^ui.Ui_Context) {
		ui.ui_begin_node(ui_context, {axis = .Horizontal, size_mode = {.Fill, .Fit}, spacing = 8})
		ui.ui_button(ui_context, "a", "Save", fill = true)
		ui.ui_button(ui_context, "b", "Don't Save", fill = true)
		ui.ui_end_node(ui_context)
	})
	widths: [dynamic]f32
	defer delete(widths)
	for command in ui.ui_build_draw_commands_system(fixture.ctx) do if command.kind == .Rect do append(&widths, command.rect.w)
	testing.expect_value(t, len(widths), 2)

	if len(widths) == 2 {
		testing.expect_value(t, widths[0], 96)
		testing.expect_value(t, widths[1], 96)
	}
}
