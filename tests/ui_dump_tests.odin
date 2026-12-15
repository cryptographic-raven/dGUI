package darkwings_tests

// dGUI tree dump (live attach `ui_tree`): a read-only walk of the last
// laid-out frame.

import "core:testing"
import ui "dgui:dgui"

@(private = "file")
DUMP_TTF :: #load("assets/fonts/selawik_regular.ttf")

@(private = "file")
Dump_Record :: struct {
	depth:     int,
	text:      string,
	clickable: bool,
	width:     f32,
}

@(private = "file")
Dump_Probe :: struct {
	records: [dynamic]Dump_Record,
	leaves:  int,
}

@(test)
ui_dump_tree_lists_widgets :: proc(t: ^testing.T) {
	atlas := new(ui.Ui_Font_Atlas)
	defer free(atlas)
	pixels := make([]u8, 512 * 512)
	defer delete(pixels)

	fonts := [?]ui.Ui_Font_Desc{{ttf = DUMP_TTF, size = 13}}
	testing.expect(t, ui.ui_font_atlas_build(atlas, pixels, 512, 512, fonts[:]))

	config := ui.Ui_Config{node_capacity = 64, draw_capacity = 256, text_capacity = 1024}
	ctx := new(ui.Ui_Context)
	defer free(ctx)
	memory := make([]byte, ui.ui_required_memory(config))
	defer delete(memory)
	testing.expect(t, ui.ui_init(ctx, memory, config, atlas))

	ui.ui_begin_frame(ctx, {0, 0, 400, 300}, {mouse_pos = {390, 290}})
	ui.ui_begin_node(ctx, {axis = .Vertical, size_mode = {.Fixed, .Fit}, size = {200, 0}})
	ui.ui_label(ctx, "Inspector")
	ui.ui_button(ctx, "save", "Save")
	ui.ui_end_node(ctx)
	ui.ui_layout_system(ctx)

	probe: Dump_Probe
	defer delete(probe.records)

	visit :: proc(user: rawptr, entry: ui.Ui_Dump_Node) -> bool {
		probe := (^Dump_Probe)(user)
		append(&probe.records, Dump_Record{depth = entry.depth, text = entry.text, clickable = entry.clickable, width = entry.rect.w})
		return true
	}
	leave :: proc(user: rawptr, entry: ui.Ui_Dump_Node) -> bool {
		(^Dump_Probe)(user).leaves += 1
		return true
	}

	ui.ui_dump_tree(ctx, visit, leave, &probe)

	testing.expect_value(t, probe.leaves, len(probe.records))
	testing.expect(t, len(probe.records) >= 3, "column, label and button")
	testing.expect_value(t, probe.records[0].depth, 0)
	testing.expect_value(t, probe.records[0].width, 200)

	label_found, button_found: bool
	for record in probe.records {
		if record.text == "Inspector" do label_found = record.depth > 0 && !record.clickable
		if record.text == "Save" do button_found = record.depth > 0 && record.clickable
	}

	testing.expect(t, label_found, "label listed below the column, not clickable")
	testing.expect(t, button_found, "button listed below the column, clickable")
}
