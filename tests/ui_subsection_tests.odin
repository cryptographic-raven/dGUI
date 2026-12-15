package darkwings_tests

// Sub-section headers (ui_collapsing_header depth > 0) and indented rows.

import "core:testing"
import ui "dgui:dgui"

@(test)
ui_subsection_header_and_rows_are_indented :: proc(t: ^testing.T) {
	config := ui.Ui_Config{node_capacity = 512, draw_capacity = 1024, text_capacity = 4096}
	ui_context := new(ui.Ui_Context)
	memory := make([]byte, ui.ui_required_memory(config))
	defer { delete(memory); free(ui_context) }

	if !testing.expect(t, ui.ui_init(ui_context, memory, config)) do return

	ui.ui_begin_frame(ui_context, {0, 0, 400, 300})
	ui.ui_begin_node(ui_context, {axis = .Vertical, size_mode = {.Fill, .Fill}})

	section, sub_section: ui.Ui_Node
	_ = ui.ui_collapsing_header(ui_context, "section", "Component", out_node = &section)
	_ = ui.ui_collapsing_header(ui_context, "sub_section", "Advanced", out_node = &sub_section, depth = 1)

	ui.ui_indent_begin(ui_context, 1)
	row := ui.ui_leaf(ui_context, {size_mode = {.Fill, .Fixed}, size = {0, 20}})
	ui.ui_indent_end(ui_context)

	ui.ui_end_node(ui_context)
	ui.ui_layout_system(ui_context)

	indent := ui_context.theme.indent

	// First child of a header row: the arrow (top level) or the indent spacer (sub-section).
	testing.expect_value(t, ui_context.rect[section + 1].x, ui_context.rect[section].x)
	testing.expect_value(t, ui_context.rect[sub_section + 1].w, indent)
	testing.expect_value(t, ui_context.rect[sub_section + 2].x, ui_context.rect[sub_section].x + indent)

	testing.expect_value(t, ui_context.rect[row].x, indent)
	testing.expect_value(t, ui_context.rect[row].w, 400 - indent)
}
