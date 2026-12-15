package darkwings_tests

// dGUI progress bar (ui_progress_bar): fill width from the fraction, clamping,
// indeterminate stripe.

import "core:testing"
import ui "dgui:dgui"

// Lays out one 200-px bar at `fraction` and returns the frame's draw commands.
@(private = "file")
progress_commands :: proc(ui_context: ^ui.Ui_Context, fraction: f32, time: f64 = 0) -> []ui.Ui_Draw_Cmd {
	ui.ui_begin_frame(ui_context, {0, 0, 300, 100}, {time = time})

	ui.ui_begin_node(ui_context, {size_mode = {.Fixed, .Fixed}, size = {300, 100}})
	ui.ui_progress_bar(ui_context, "progress", fraction, "", 200)
	ui.ui_end_node(ui_context)

	ui.ui_layout_system(ui_context)

	return ui.ui_build_draw_commands_system(ui_context)
}

@(test)
progress_bar_fill_width :: proc(t: ^testing.T) {
	config := ui.Ui_Config{node_capacity = 16, draw_capacity = 16, custom_capacity = 8}
	ui_context := new(ui.Ui_Context)
	memory := make([]byte, ui.ui_required_memory(config))
	defer { delete(memory); free(ui_context) }

	testing.expect(t, ui.ui_init(ui_context, memory, config))

	fill_width :: proc(commands: []ui.Ui_Draw_Cmd) -> f32 {
		if len(commands) < 2 do return -1

		return commands[1].rect.w // [0] = track, [1] = fill
	}

	testing.expect_value(t, fill_width(progress_commands(ui_context, 0.25)), 50)
	testing.expect_value(t, fill_width(progress_commands(ui_context, 1.5)), 200)

	empty := progress_commands(ui_context, 0)
	testing.expect_value(t, len(empty), 1) // track only

	// Indeterminate: a stripe narrower than the bar, moving with time.
	stripe_a := progress_commands(ui_context, -0.1, 0.25)
	testing.expect_value(t, len(stripe_a), 2)

	if len(stripe_a) != 2 do return

	stripe_x := stripe_a[1].rect.x
	testing.expect(t, stripe_a[1].rect.w > 0 && stripe_a[1].rect.w < 200)

	stripe_b := progress_commands(ui_context, -0.1, 0.5)
	testing.expect(t, len(stripe_b) == 2 && stripe_b[1].rect.x != stripe_x)
}
