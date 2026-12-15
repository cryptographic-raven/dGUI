package darkwings_dgui

// Column list: a header of sortable, resizable column titles above a
// vertical scroll of fixed-height rows. Generic (no notion of what the rows
// are): the host keeps its data, sorts it when `sort` changes and declares
// only the rows ui_table_rows_visible returns (virtualized list: spacers
// stand for the rows outside the viewport, so thousands of rows cost a
// screenful of nodes). One table is declared at a time.
//
//   if ui_table_begin(ctx, "files", columns[:], &sort) do resort()
//   first, last := ui_table_rows_visible(ctx, count)
//   for i in first ..< last {
//       r := ui_table_row(ctx, i, selected = i == sel)
//       ui_table_cell(ctx, 0, name[i]); ui_table_cell(ctx, 1, size[i])
//       ui_table_row_end(ctx)
//   }
//   ui_table_end(ctx)

Ui_Table_Column :: struct {
	title:     string,
	width:     f32, // pixels (the last column fills the remaining width)
	min_width: f32,
}

Ui_Table_Sort :: struct {
	column:     int,
	descending: bool,
}

Ui_Row_Result :: struct {
	clicked:        bool,
	double_clicked: bool,
	right_clicked:  bool,
	node:           Ui_Node,
}

// Declaration state between ui_table_begin and ui_table_end.
Ui_Table_State :: struct {
	columns:   []Ui_Table_Column,
	body:      Ui_Node,
	row_count: int,
	last:      int,
}

UI_TABLE_GRIP :: 1 // column separator width (Hit_Expand makes it easy to grab)

// Header row + start of the scrolling body. Returns true when a click on a
// title changed `sort` (same column: order reversed; other column: ascending).
ui_table_begin :: proc "contextless" (ui_context: ^Ui_Context, key: string, columns: []Ui_Table_Column, sort: ^Ui_Table_Sort) -> (sort_changed: bool) {
	theme := &ui_context.theme

	ui_begin_node(ui_context, {key = key, axis = .Vertical, size_mode = {.Fill, .Fill}})

	header := ui_begin_node(ui_context, {key = "header", axis = .Horizontal, size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}, color = theme.header})

	for &column, i in columns {
		last := i == len(columns) - 1
		cell := ui_begin_node(ui_context, {key = "col", key_index = u64(i), axis = .Horizontal,
		                            size_mode = {.Fill if last else .Fixed, .Fill}, size = {column.width, 0}})
		title := ui_begin_node(ui_context, {key = "title", flags = {.Clickable}, axis = .Horizontal, size_mode = {.Fill, .Fill}, padding = 4})
		interaction := ui_interaction(ui_context, title)
		ui_context.color[title] = theme.header_hover if .Hovered in interaction else {}

		if .Clicked in interaction {
			if sort.column == i do sort.descending = !sort.descending
			else do sort^ = {column = i}
			sort_changed = true
		}

		ui_leaf(ui_context, {size_mode = {.Fill, .Fill}, text = column.title, font = theme.font_bold, text_color = theme.text})

		if sort.column == i {
			// Sort arrow: up = ascending, down = descending (shapes, the font
			// has no arrow glyphs).
			if icon := theme.icon_sort_down if sort.descending else theme.icon_sort_up; icon != 0 {
				ui_leaf(ui_context, {size_mode = {.Fixed, .Fill}, size = {16, 0}, text_align = .Center, icon = icon, icon_color = theme.text_dim})
			} else {
				ui_leaf(ui_context, {size_mode = {.Fixed, .Fixed}, size = {8, 6}, shape = .Triangle_Down if sort.descending else .Triangle_Up,
				              color = theme.text_dim})
			}
		}

		ui_end_node(ui_context)
		ui_end_node(ui_context)

		if !last {
			if ui_splitter(ui_context, "grip", &column.width, .Horizontal, min_size = max(column.min_width, 16)) {
				column.width = max(column.width, column.min_width)
			}
		}

		_ = cell
	}

	ui_end_node(ui_context)
	_ = header

	body := ui_begin_node(ui_context, {key = "body", flags = {.Scroll_Y}, axis = .Vertical, size_mode = {.Fill, .Fill}})
	ui_context.table = {columns = columns, body = body}

	return
}

// Scroll offset and visible height (last frame) of a Scroll_Y node, for
// virtualized lists / grids declared outside the table. view is 0 on the first frame.
ui_scroll_view :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> (scroll, view: f32) {
	if node == UI_NODE_NONE || ui_context.slot[node] < 0 do return

	return max(ui_state(ui_context).scroll[ui_context.slot[node]].y, 0), ui_prev_rect(ui_context, node).h
}

// Rows to declare this frame, [first, last), from the body's scroll offset
// and last frame's height; declares the spacer standing for rows above.
ui_table_rows_visible :: proc "contextless" (ui_context: ^Ui_Context, row_count: int) -> (first, last: int) {
	table := &ui_context.table
	row_height := ui_context.theme.row_height
	scroll, view: f32

	if table.body != UI_NODE_NONE && ui_context.slot[table.body] >= 0 {
		scroll = max(ui_state(ui_context).scroll[ui_context.slot[table.body]].y, 0)
		view = ui_prev_rect(ui_context, table.body).h
	}

	if view <= 0 do view = 64 * row_height // first frame: a generous screenful

	first = clamp(int(scroll / row_height), 0, row_count)
	last = clamp(first + int(view / row_height) + 2, first, row_count)

	if first > 0 do ui_leaf(ui_context, {key = "above", size_mode = {.Fill, .Fixed}, size = {0, f32(first) * row_height}})

	table.row_count, table.last = row_count, last

	return
}

// Starts row `index`; declare one ui_table_cell per column, then ui_table_row_end.
ui_table_row :: proc "contextless" (ui_context: ^Ui_Context, index: int, selected: bool) -> (result: Ui_Row_Result) {
	theme := &ui_context.theme
	row := ui_begin_node(ui_context, {key = "row", key_index = u64(index), flags = {.Clickable}, axis = .Horizontal,
	                           size_mode = {.Fill, .Fixed}, size = {0, theme.row_height}})

	interaction := ui_interaction(ui_context, row)
	ui_context.color[row] = theme.selection if selected else ui_state_color(interaction, {}, theme.hover, theme.hover)
	result = {
		clicked        = .Clicked in interaction,
		double_clicked = .Double_Clicked in interaction,
		right_clicked  = .Right_Clicked in interaction,
		node           = row,
	}

	return
}

// One cell, as wide as its column (title + grip) so cells line up with the header.
ui_table_cell :: proc "contextless" (ui_context: ^Ui_Context, column: int, text: string, color: Ui_Color = {}, icon: Ui_Icon = 0, icon_color: Ui_Color = {}) {
	theme := &ui_context.theme
	columns := ui_context.table.columns
	last := column >= len(columns) - 1
	width := columns[column].width + UI_TABLE_GRIP if column < len(columns) else 0
	ui_leaf(ui_context, {size_mode = {.Fill if last else .Fixed, .Fill}, size = {width, 0}, padding = 4, text = text, font = theme.font,
	              text_color = color if color.a != 0 else theme.text, flags = {.Clip_Children}, icon = icon, icon_color = icon_color})
}

ui_table_row_end :: #force_inline proc "contextless" (ui_context: ^Ui_Context) {
	ui_end_node(ui_context)
}

// Spacer for the rows below, closes the body and the table. Returns the body
// (scroll container) node.
ui_table_end :: proc "contextless" (ui_context: ^Ui_Context) -> Ui_Node {
	table := &ui_context.table
	below := table.row_count - table.last
	if below > 0 do ui_leaf(ui_context, {key = "below", size_mode = {.Fill, .Fixed}, size = {0, f32(below) * ui_context.theme.row_height}})

	ui_end_node(ui_context) // body
	ui_end_node(ui_context) // table

	body := table.body

	table^ = {}

	return body
}
