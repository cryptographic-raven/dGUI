package darkwings_tests

// UI icon set (lot D): host-given code points rasterized into the glyph
// atlas, drawn left of a node's text with their own color. Selawik's 'A'
// and 'B' stand in for icon glyphs.

import "core:math"
import "core:testing"
import ui "dgui:dgui"

@(private = "file")
ICON_TEST_TTF :: #load("assets/fonts/selawik_regular.ttf")

@(private = "file")
make_icon_atlas :: proc(with_icons := true) -> (atlas: ^ui.Ui_Font_Atlas, pixels: []u8) {
	atlas = new(ui.Ui_Font_Atlas)
	pixels = make([]u8, 512 * 512)

	fonts := [?]ui.Ui_Font_Desc{{ttf = ICON_TEST_TTF, size = 13}}
	codepoints := [?]rune{'A', 'B', 'C', 'D'}
	set := ui.Ui_Icon_Set_Desc{ttf = ICON_TEST_TTF, codepoints = codepoints[:], sizes = {.Small = 16, .Large = 24}}
	ok := ui.ui_font_atlas_build(atlas, pixels, 512, 512, fonts[:], &set if with_icons else nil)
	assert(ok)
	atlas.texture = ui.Ui_Texture(7)

	return
}

@(private = "file")
make_icon_ui :: proc(atlas: ^ui.Ui_Font_Atlas) -> (ui_context: ^ui.Ui_Context, memory: []byte) {
	config := ui.Ui_Config{node_capacity = 32, draw_capacity = 256, text_capacity = 1024}

	ui_context = new(ui.Ui_Context)
	memory = make([]byte, ui.ui_required_memory(config))
	assert(ui.ui_init(ui_context, memory, config, atlas))

	return
}

@(private = "file")
WHITE :: ui.Ui_Color{255, 255, 255, 255}

@(test)
ui_icon_set_builds_and_measures :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas()
	defer { delete(pixels); free(atlas) }
	testing.expect_value(t, atlas.icon_count, i32(4))

	small, ok_small := ui.ui_icon_quad(atlas, 1, .Small)
	large, ok_large := ui.ui_icon_quad(atlas, 1, .Large)
	testing.expect(t, ok_small && ok_large)
	testing.expect(t, small.x1 > small.x0 && small.y1 > small.y0, "non-empty quad")
	testing.expect(t, small.x0 == math.round(small.x0) && small.y0 == math.round(small.y0), "whole pixels")
	testing.expect(t, large.x1 - large.x0 > small.x1 - small.x0, "Large is bigger")

	_, ok_out := ui.ui_icon_quad(atlas, 5, .Small)
	_, ok_none := ui.ui_icon_quad(atlas, 0, .Small)
	testing.expect(t, !ok_out && !ok_none)
}

@(test)
ui_icon_set_missing_codepoint_fails :: proc(t: ^testing.T) {
	atlas := new(ui.Ui_Font_Atlas)
	defer free(atlas)

	pixels := make([]u8, 512 * 512)
	defer delete(pixels)

	fonts := [?]ui.Ui_Font_Desc{{ttf = ICON_TEST_TTF, size = 13}}
	codepoints := [?]rune{'A', 0xE000} // Selawik has no glyph at U+E000
	set := ui.Ui_Icon_Set_Desc{ttf = ICON_TEST_TTF, codepoints = codepoints[:], sizes = {.Small = 16, .Large = 24}}
	testing.expect(t, !ui.ui_font_atlas_build(atlas, pixels, 512, 512, fonts[:], &set))
}

@(test)
ui_node_fit_width_includes_icon :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas()
	defer { delete(pixels); free(atlas) }

	ui_context, memory := make_icon_ui(atlas)
	defer { delete(memory); free(ui_context) }
	ui.ui_begin_frame(ui_context, {0, 0, 400, 100})

	both := ui.ui_leaf(ui_context, {size_mode = {.Fit, .Fit}, icon = 1, text = "ab", text_color = WHITE})
	alone := ui.ui_leaf(ui_context, {size_mode = {.Fit, .Fit}, icon = 1, text_color = WHITE})

	ui.ui_layout_system(ui_context)

	advance := atlas.icon_advance[.Small][0]
	testing.expect_value(t, ui_context.content[both].x, advance + ui.UI_ICON_GAP + ui.ui_text_width(atlas, 0, "ab"))
	testing.expect_value(t, ui_context.content[alone].x, advance)
}

@(test)
ui_icon_aligns_with_text_group :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas()
	defer { delete(pixels); free(atlas) }

	ui_context, memory := make_icon_ui(atlas)
	defer { delete(memory); free(ui_context) }
	ui.ui_begin_frame(ui_context, {0, 0, 400, 100})
	ui.ui_leaf(ui_context, {size_mode = {.Fixed, .Fixed}, size = {200, 22}, text_align = .Center, icon = 1, text = "ab", text_color = WHITE})
	ui.ui_layout_system(ui_context)

	cmds := ui.ui_build_draw_commands_system(ui_context)
	testing.expect_value(t, len(cmds), 3) // icon + 'a' + 'b'

	if len(cmds) != 3 do return

	advance := atlas.icon_advance[.Small][0]
	group := advance + ui.UI_ICON_GAP + ui.ui_text_width(atlas, 0, "ab")
	q, _ := ui.ui_icon_quad(atlas, 1, .Small)
	cell_x := math.round((200 - group) * 0.5)
	testing.expect(t, abs(cmds[0].rect.x - (cell_x + q.x0)) <= 1, "icon at the group start")
	testing.expect(t, cmds[1].rect.x >= cell_x + advance + ui.UI_ICON_GAP - 1, "text after the icon and the gap")
}

@(test)
ui_icon_missing_draws_nothing :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas(with_icons = false)
	defer { delete(pixels); free(atlas) }

	ui_context, memory := make_icon_ui(atlas)
	defer { delete(memory); free(ui_context) }
	ui.ui_begin_frame(ui_context, {0, 0, 400, 100})

	n := ui.ui_leaf(ui_context, {size_mode = {.Fit, .Fit}, icon = 1, text = "ab", text_color = WHITE})

	ui.ui_layout_system(ui_context)
	testing.expect_value(t, ui_context.content[n].x, ui.ui_text_width(atlas, 0, "ab"))
	testing.expect_value(t, len(ui.ui_build_draw_commands_system(ui_context)), 2)
}

@(test)
ui_icon_is_clipped_with_its_node :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas()
	defer { delete(pixels); free(atlas) }

	ui_context, memory := make_icon_ui(atlas)
	defer { delete(memory); free(ui_context) }

	tint := ui.Ui_Color{200, 180, 100, 255}
	// Out of the clipping parent: neither icon nor text.
	ui.ui_begin_frame(ui_context, {0, 0, 400, 100})
	ui.ui_begin_node(ui_context, {size_mode = {.Fixed, .Fixed}, size = {100, 30}, flags = {.Clip_Children}})
		ui.ui_leaf(ui_context, {flags = {.Floating}, offset = {0, 60}, size_mode = {.Fixed, .Fixed}, size = {100, 22}, icon = 1, text = "ab", text_color = WHITE})
	ui.ui_end_node(ui_context)
	ui.ui_layout_system(ui_context)
	testing.expect_value(t, len(ui.ui_build_draw_commands_system(ui_context)), 0)

	// Visible: same clip as the text; own color, or the text color when unset.
	for icon_color in ([2]ui.Ui_Color{tint, {}}) {
		ui.ui_begin_frame(ui_context, {0, 0, 400, 100})
		ui.ui_leaf(ui_context, {size_mode = {.Fixed, .Fixed}, size = {100, 22}, icon = 1, icon_color = icon_color, text = "ab", text_color = WHITE})
		ui.ui_layout_system(ui_context)

		cmds := ui.ui_build_draw_commands_system(ui_context)
		testing.expect_value(t, len(cmds), 3)

		if len(cmds) != 3 do continue

		testing.expect_value(t, cmds[0].clip, cmds[1].clip)
		testing.expect_value(t, cmds[0].color, icon_color if icon_color.a > 0 else WHITE)
		testing.expect_value(t, cmds[0].kind, ui.Ui_Draw_Kind.Glyph)
	}
}

// ---- Widgets (Task 2) --------------------------------------------------------

@(private = "file")
icon_frame :: proc(ui_context: ^ui.Ui_Context, body: proc(c: ^ui.Ui_Context)) -> []ui.Ui_Draw_Cmd {
	ui.ui_begin_frame(ui_context, {0, 0, 400, 200})
	ui.ui_begin_node(ui_context, {axis = .Vertical, size_mode = {.Fill, .Fill}})
	body(ui_context)
	ui.ui_end_node(ui_context)
	ui.ui_layout_system(ui_context)

	return ui.ui_build_draw_commands_system(ui_context)
}

@(private = "file")
has_icon_cmd :: proc(atlas: ^ui.Ui_Font_Atlas, cmds: []ui.Ui_Draw_Cmd, icon: ui.Ui_Icon) -> bool {
	q, _ := ui.ui_icon_quad(atlas, icon, .Small)
	for c in cmds do if c.kind == .Glyph && c.uv == q.uv do return true

	return false
}

@(private = "file")
has_shape_cmd :: proc(cmds: []ui.Ui_Draw_Cmd, shape: ui.Ui_Shape) -> bool {
	for c in cmds do if c.shape == shape do return true

	return false
}

@(test)
ui_button_icon_only_is_square :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas()
	defer { delete(pixels); free(atlas) }

	ui_context, memory := make_icon_ui(atlas)
	defer { delete(memory); free(ui_context) }

	cmds := icon_frame(ui_context, proc(ui_state: ^ui.Ui_Context) { ui.ui_button(ui_state, "b", "", icon = 1) })
	testing.expect_value(t, len(cmds), 2) // background + icon

	if len(cmds) != 2 do return

	h := ui_context.theme.row_height
	bg, icon := cmds[0].rect, cmds[1].rect
	testing.expect_value(t, bg.w, h)
	testing.expect_value(t, bg.h, h)
	testing.expect(t, abs((icon.x + icon.w / 2) - (bg.x + bg.w / 2)) <= 1.5, "icon centered horizontally")
	testing.expect(t, abs((icon.y + icon.h / 2) - (bg.y + bg.h / 2)) <= 1.5, "icon centered vertically")

	cmds = icon_frame(ui_context, proc(ui_state: ^ui.Ui_Context) {
		ui.ui_button(ui_state, "with", "Go", icon = 1)
		ui.ui_button(ui_state, "without", "Go")
	})
	widths: [dynamic]f32
	defer delete(widths)
	for command in cmds do if command.kind == .Rect do append(&widths, command.rect.w)
	testing.expect_value(t, len(widths), 2)

	if len(widths) == 2 do testing.expect_value(t, widths[0] - widths[1], atlas.icon_advance[.Small][0] + ui.UI_ICON_GAP)
}

@(test)
ui_tree_and_header_use_theme_chevrons :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas()
	defer { delete(pixels); free(atlas) }

	ui_context, memory := make_icon_ui(atlas)
	defer { delete(memory); free(ui_context) }
	closed :: proc(ui_state: ^ui.Ui_Context) {
		open := false
		ui.ui_tree_node(ui_state, "tree", "Folder", 0, open_state = &open)
	}

	opened :: proc(ui_state: ^ui.Ui_Context) {
		open := true
		ui.ui_tree_node(ui_state, "tree", "Folder", 0, open_state = &open)
	}

	// Default theme: triangles.
	cmds := icon_frame(ui_context, closed)
	testing.expect(t, has_shape_cmd(cmds, .Triangle_Right), "triangle without theme icons")
	ui_context.theme.icon_chevron_right, ui_context.theme.icon_chevron_down = 2, 3
	cmds = icon_frame(ui_context, closed)
	testing.expect(t, has_icon_cmd(atlas, cmds, 2) && !has_shape_cmd(cmds, .Triangle_Right), "closed: chevron right")
	cmds = icon_frame(ui_context, opened)
	testing.expect(t, has_icon_cmd(atlas, cmds, 3) && !has_shape_cmd(cmds, .Triangle_Down), "open: chevron down")
	cmds = icon_frame(ui_context, proc(ui_state: ^ui.Ui_Context) { ui.ui_collapsing_header(ui_state, "h", "Header") }) // open by default
	testing.expect(t, has_icon_cmd(atlas, cmds, 3), "header uses the chevron")
	cmds = icon_frame(ui_context, proc(ui_state: ^ui.Ui_Context) { ui.ui_tree_node(ui_state, "row", "Item", 0, leaf = true, icon = 4) })
	testing.expect(t, has_icon_cmd(atlas, cmds, 4), "tree row icon")
}

@(test)
ui_table_sort_arrow_uses_theme_icons :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas()
	defer { delete(pixels); free(atlas) }

	ui_context, memory := make_icon_ui(atlas)
	defer { delete(memory); free(ui_context) }
	ui_context.theme.icon_sort_up, ui_context.theme.icon_sort_down = 2, 3
	@(static) sort: ui.Ui_Table_Sort
	table :: proc(ui_state: ^ui.Ui_Context) {
		columns := [?]ui.Ui_Table_Column{{title = "Name", width = 100}, {title = "Size", width = 60}}
		ui.ui_table_begin(ui_state, "t", columns[:], &sort)
		ui.ui_table_rows_visible(ui_state, 1)
		ui.ui_table_row(ui_state, 0, false)
		ui.ui_table_cell(ui_state, 0, "file", icon = 4)
		ui.ui_table_cell(ui_state, 1, "1 KB")
		ui.ui_table_row_end(ui_state)
		ui.ui_table_end(ui_state)
	}

	sort = {column = 0}

	cmds := icon_frame(ui_context, table)
	testing.expect(t, has_icon_cmd(atlas, cmds, 2) && !has_icon_cmd(atlas, cmds, 3), "ascending: sort up")
	testing.expect(t, has_icon_cmd(atlas, cmds, 4), "cell icon")
	testing.expect(t, !has_shape_cmd(cmds, .Triangle_Up), "no triangle")
	sort = {column = 0, descending = true}
	cmds = icon_frame(ui_context, table)
	testing.expect(t, has_icon_cmd(atlas, cmds, 3) && !has_icon_cmd(atlas, cmds, 2), "descending: sort down")
}

@(test)
ui_label_takes_an_icon :: proc(t: ^testing.T) {
	atlas, pixels := make_icon_atlas()
	defer { delete(pixels); free(atlas) }

	ui_context, memory := make_icon_ui(atlas)
	defer { delete(memory); free(ui_context) }

	cmds := icon_frame(ui_context, proc(ui_state: ^ui.Ui_Context) { ui.ui_label(ui_state, "x", icon = 2, icon_color = {1, 2, 3, 255}) })
	testing.expect(t, has_icon_cmd(atlas, cmds, 2))

	if len(cmds) > 0 do testing.expect_value(t, cmds[0].color, ui.Ui_Color{1, 2, 3, 255})
}
