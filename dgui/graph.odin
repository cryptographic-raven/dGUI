package darkwings_dgui

import "core:math"

// Generic node-graph canvas (animation graphs, visual scripting, materials).
// The caller owns the graph as SoA slices and passes them every frame; the
// canvas is a view: it writes only `selected` and the view, and reports the
// rest as edits the tool applies (and records for its undo). Nodes and wires
// are custom draw commands of one canvas node, not layout nodes, so hundreds
// of nodes cost no layout work. Wires: cubic Bezier with horizontal tangents
// (Unreal / Blender style), flattened into Segment capsules.

Ui_Graph_Pin_Kind :: enum u8 { Exec, Data }

// Node preview, under the pins (Unreal's node thumbnails): the tool fills it
// from its node's data every frame. Folded: the area is hidden, the fold
// strip stays.
Ui_Graph_Preview_Kind :: enum u8 {
	None,   // no preview, no fold strip
	Folded,
	Color,  // `color`, opaque swatch
	Image,  // `texture`, centered square (UI_TEXTURE_NONE = an empty frame)
	Uv,     // UV gradient (red = u, green = v), repeated `tiling` times
}

Ui_Graph_Preview :: struct {
	kind:    Ui_Graph_Preview_Kind,
	color:   Ui_Color,
	texture: Ui_Texture,
	tiling:  [2]f32,
}

Ui_Graph_Mode :: enum u8 { None, Pan, Pan_Menu, Move, Box, Link } // Pan_Menu: right button, a menu if released unmoved

// Persistent, owned by the caller (saved with the tool's layout). The fields
// after `zoom` are the canvas' drag state: keep them, never edit them.
Ui_Graph_View :: struct {
	pan:   [2]f32,        // graph-space point at the canvas origin
	zoom:  f32,           // UI_GRAPH_ZOOM_MIN .. UI_GRAPH_ZOOM_MAX (0 = 1)
	mode:  Ui_Graph_Mode,
	pin:   u32,           // Link: pin the drag started from
	start: [2]f32,        // canvas-local press point
	moved: [2]f32,        // Move: graph-space delta of this drag so far

	// Eased view: wheel zoom and framing set a goal the canvas moves toward
	// each frame. `shown_*` = what the canvas last wrote: a tool that sets pan
	// or zoom itself cancels the animation.
	goal_pan:   [2]f32,
	goal_zoom:  f32,
	shown_pan:  [2]f32,
	shown_zoom: f32,
	time:       f64, // input time of the last frame
}

UI_GRAPH_ZOOM_MIN :: f32(0.25)
UI_GRAPH_ZOOM_MAX :: f32(2)
UI_GRAPH_EASE_RATE :: f32(18)    // 1 / s: the view covers ~95% of the way to its goal in 1 / 6 s
UI_GRAPH_FRAME_MARGIN :: f32(48) // pixels around framed nodes (F, Home)

// Pins are grouped per node, in node order, inputs before outputs:
// node_pin_first[n] = sum of the previous counts (checked by ui_graph_valid).
Ui_Graph :: struct {
	// nodes (SoA)
	node_pos:       [][2]f32, // graph space, top-left
	node_title:     []string,
	node_color:     []Ui_Color, // header color
	node_pin_first: []u32,
	node_pin_count: []u32,
	selected:       []bool,     // written by the canvas
	// pins (SoA)
	pin_kind:       []Ui_Graph_Pin_Kind,
	pin_type:       []u16,      // index into type_colors
	pin_output:     []bool,
	pin_label:      []string,
	// links (SoA): output pin -> input pin
	link_from:      []u32,
	link_to:        []u32,
	link_selected:  []bool,     // optional (len 0 or len(link_from)), written by the canvas
	type_colors:    []Ui_Color,
	arrows:         bool,       // arrowhead at each wire's midpoint (state machine transitions)
	node_preview:   []Ui_Graph_Preview, // optional (len 0 or len(node_pos))
	// Optional (len 0 or len(node_pos)): a non-empty string marks the node as
	// faulty (error badge on its header, error outline) and is the badge's
	// tooltip. The strings are the tool's, read this frame only.
	node_error:     []string,
}

Ui_Graph_Edit_Kind :: enum u8 {
	Move_Nodes,      // selected nodes moved by `delta` (graph space); sent once, on release
	Link,            // a = output pin, b = input pin
	Unlink,          // a = link index
	Delete_Selected, // selected nodes and selected links
	Add_Node_Menu,   // `at` = graph-space point the menu was asked at
	Open_Node,       // a = node (double-click on its body)
	Link_Menu,       // a link dropped on empty canvas: a = pin dragged from, `at` = graph-space drop point
	Copy,            // Ctrl+C (Ctrl+X sends Copy then Delete_Selected)
	Paste,           // Ctrl+V: `at` = graph-space point under the cursor
	Duplicate,       // Ctrl+D
	Toggle_Preview,  // a = node (click on its fold strip)
	Pin_Menu,        // right-click on a pin: a = pin, `at` = graph-space click point
}

Ui_Graph_Edit :: struct {
	kind:  Ui_Graph_Edit_Kind,
	a, b:  u32,
	delta: [2]f32,
	at:    [2]f32,
}

Ui_Graph_Can_Link :: #type proc "contextless" (user: rawptr, out_pin, in_pin: u32) -> bool

// Fonts the caller registered for the canvas and their pixel sizes: text at
// zoom uses the size nearest to text_size * zoom (no atlas rebuild at
// runtime). No fonts = no text.
Ui_Graph_Style :: struct {
	fonts:         []Ui_Font,
	font_sizes:    []f32,
	text_size:     f32, // at zoom 1
	node_width:    f32,
	header_height: f32,
	pin_spacing:   f32,
	pin_radius:    f32,
	preview_height: f32, // node preview area (graph units), between the pins and the fold strip
}

UI_GRAPH_STYLE_METRICS :: Ui_Graph_Style{text_size = 13, node_width = 160, header_height = 24, pin_spacing = 20, pin_radius = 5, preview_height = 112}

UI_GRAPH_FOLD_STRIP :: f32(14)    // graph units: the fold arrow's strip at the bottom of a node with a preview
UI_GRAPH_PREVIEW_PAD :: f32(8)    // graph units around the preview area
UI_GRAPH_UV_CELLS :: 8            // UV preview: cells per side

// =============================================================================
// Validation (O(nodes + pins + links), once per frame)
// =============================================================================

ui_graph_valid :: proc "contextless" (graph: ^Ui_Graph) -> bool {
	if graph == nil do return false

	node := len(graph.node_pos)
	if len(graph.node_title) != node || len(graph.node_color) != node || len(graph.node_pin_first) != node ||
	   len(graph.node_pin_count) != node || len(graph.selected) != node {
		return false
	}

	pin_count := len(graph.pin_kind)
	if len(graph.pin_type) != pin_count || len(graph.pin_output) != pin_count || len(graph.pin_label) != pin_count do return false
	if len(graph.link_from) != len(graph.link_to) do return false
	if len(graph.link_selected) != 0 && len(graph.link_selected) != len(graph.link_from) do return false
	if len(graph.node_preview) != 0 && len(graph.node_preview) != node do return false
	if len(graph.node_error) != 0 && len(graph.node_error) != node do return false

	next := u64(0)

	for i in 0 ..< node {
		if u64(graph.node_pin_first[i]) != next do return false

		end := next + u64(graph.node_pin_count[i])
		if end > u64(pin_count) do return false

		outputs := false

		for k in next ..< end {
			if graph.pin_output[k] do outputs = true
			else if outputs do return false // an input after an output
		}

		next = end
	}

	if next != u64(pin_count) do return false

	for pin_type in graph.pin_type do if int(pin_type) >= len(graph.type_colors) do return false

	for from, i in graph.link_from {
		to := graph.link_to[i]
		if int(from) >= pin_count || int(to) >= pin_count || !graph.pin_output[from] || graph.pin_output[to] do return false
	}

	return true
}

// =============================================================================
// Geometry (graph space <-> canvas-local pixels)
// =============================================================================

ui_graph_zoom :: #force_inline proc "contextless" (view: Ui_Graph_View) -> f32 {
	return view.zoom if view.zoom > 0 else 1
}

ui_graph_to_screen :: #force_inline proc "contextless" (view: Ui_Graph_View, origin, p: [2]f32) -> [2]f32 {
	return origin + (p - view.pan) * ui_graph_zoom(view)
}

ui_graph_to_graph :: #force_inline proc "contextless" (view: Ui_Graph_View, origin, screen_point: [2]f32) -> [2]f32 {
	return (screen_point - origin) / ui_graph_zoom(view) + view.pan
}

// Zoom by `factor`, clamped, keeping the graph point under `cursor` in place.
ui_graph_zoom_at :: proc "contextless" (view: ^Ui_Graph_View, origin, cursor: [2]f32, factor: f32) {
	graph_point := ui_graph_to_graph(view^, origin, cursor)

	view.zoom = clamp(ui_graph_zoom(view^) * factor, UI_GRAPH_ZOOM_MIN, UI_GRAPH_ZOOM_MAX)
	view.pan = graph_point - (cursor - origin) / view.zoom
}

// Node owning `pin` (last node whose first pin is <= pin: zero-pin nodes
// sharing the same first are skipped). Graph must be valid.
ui_graph_pin_node :: proc "contextless" (graph: ^Ui_Graph, pin: u32) -> int {
	lo, hi := 0, len(graph.node_pin_first)

	for lo < hi {
		mid := (lo + hi) / 2
		if graph.node_pin_first[mid] <= pin do lo = mid + 1
		else do hi = mid
	}

	return lo - 1
}

@(private = "file")
graph_inputs :: #force_inline proc "contextless" (graph: ^Ui_Graph, node: int) -> u32 {
	first, count := graph.node_pin_first[node], graph.node_pin_count[node]
	inputs := u32(0)
	for k in first ..< first + count do inputs += 0 if graph.pin_output[k] else 1

	return inputs
}

// Graph-space size: header + one row per pin pair (+ the preview area and
// its fold strip).
ui_graph_node_size :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, node: int) -> [2]f32 {
	inputs := graph_inputs(graph, node)
	rows := max(inputs, graph.node_pin_count[node] - inputs)
	height := style.header_height + f32(rows) * style.pin_spacing
	preview := graph_preview_kind(graph, node)

	if preview != .None do height += UI_GRAPH_FOLD_STRIP
	if preview != .None && preview != .Folded do height += style.preview_height + UI_GRAPH_PREVIEW_PAD

	return {style.node_width, height}
}

@(private = "file")
graph_preview_kind :: #force_inline proc "contextless" (graph: ^Ui_Graph, node: int) -> Ui_Graph_Preview_Kind {
	return graph.node_preview[node].kind if len(graph.node_preview) > 0 else .None
}

// True when graph point `point` is on the fold strip of `node`.
@(private = "file")
graph_hit_fold :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, node: int, point: [2]f32) -> bool {
	if graph_preview_kind(graph, node) == .None do return false

	bottom := graph.node_pos[node].y + ui_graph_node_size(graph, style, node).y

	return point.y >= bottom - UI_GRAPH_FOLD_STRIP && point.y < bottom
}

// The node's error message, "" when it has none.
ui_graph_node_error :: proc "contextless" (graph: ^Ui_Graph, node: int) -> string {
	return graph.node_error[node] if len(graph.node_error) > 0 else ""
}

UI_GRAPH_ERROR_BADGE_INSET :: f32(4) // graph units between the badge and the header's top / right edges

// Graph-space rect of the error badge: a square at the right end of the
// header, inset on every side.
ui_graph_error_badge_rect :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, node: int) -> Ui_Rect {
	side := max(style.header_height - 2 * UI_GRAPH_ERROR_BADGE_INSET, 1)
	position := graph.node_pos[node]

	return {position.x + style.node_width - UI_GRAPH_ERROR_BADGE_INSET - side, position.y + UI_GRAPH_ERROR_BADGE_INSET, side, side}
}

// Node whose error badge is under graph point `point` (the topmost node
// there), -1 when none: its message is the canvas tooltip.
ui_graph_hit_error_badge :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, point: [2]f32) -> int {
	node := graph_hit_node(graph, style, point)
	if node < 0 || ui_graph_node_error(graph, node) == "" do return -1

	badge := ui_graph_error_badge_rect(graph, style, node)
	if point.x < badge.x || point.y < badge.y || point.x >= badge.x + badge.w || point.y >= badge.y + badge.h do return -1

	return node
}

// Graph-space pin center: inputs on the left edge, outputs on the right one.
ui_graph_pin_pos :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, pin: u32) -> [2]f32 {
	node := ui_graph_pin_node(graph, pin)
	first := graph.node_pin_first[node]
	row, x := pin - first, f32(0)

	if graph.pin_output[pin] {
		row -= graph_inputs(graph, node)
		x = style.node_width
	}

	return graph.node_pos[node] + {x, style.header_height + (f32(row) + 0.5) * style.pin_spacing}
}

// Segments to flatten a wire of `length` screen pixels into.
UI_GRAPH_WIRE_MAX_SEGMENTS :: 64

ui_graph_wire_segments :: #force_inline proc "contextless" (length: f32) -> int {
	return int(clamp(length / 8, 16, UI_GRAPH_WIRE_MAX_SEGMENTS))
}

// Wire from output `a` to input `b`: horizontal tangents, length from the
// horizontal gap (backward wires still loop out).
ui_graph_bezier :: proc "contextless" (a, b: [2]f32, t: f32) -> [2]f32 {
	l := max(50, abs(b.x - a.x) * 0.5)
	c1, c2 := a + {l, 0}, b - {l, 0}
	u := 1 - t

	return u * u * u * a + 3 * u * u * t * c1 + 3 * u * t * t * c2 + t * t * t * b
}

// =============================================================================
// Canvas
// =============================================================================

UI_GRAPH_PIN_SLOP :: f32(4)  // extra pick radius around pins, pixels
UI_GRAPH_WIRE_PICK :: f32(6) // wire pick distance, pixels

// Declares the canvas (fills the parent) and returns the edits of this frame
// written into `edits` (extra edits are dropped). An invalid graph draws
// nothing and returns 0. `can_link` may be nil (any output -> input of
// another node links).
ui_graph :: proc "contextless" (ui_context: ^Ui_Context, key: string, graph: ^Ui_Graph, view: ^Ui_Graph_View, style: ^Ui_Graph_Style,
                                can_link: Ui_Graph_Can_Link, user: rawptr, edits: []Ui_Graph_Edit) -> (count: int) {
	node := ui_begin_node(ui_context, {key = key, size_mode = {.Fill, .Fill}, flags = {.Clickable, .Clip_Children}, color = graph_darken(ui_context.theme.field, 4)})

	defer ui_end_node(ui_context)

	if node == UI_NODE_NONE || !ui_graph_valid(graph) || view == nil || style == nil do return 0
	if view.zoom <= 0 do view.zoom = 1

	rect := ui_prev_rect(ui_context, node)
	count = graph_interact(ui_context, node, {rect.x, rect.y}, {rect.w, rect.h}, graph, view, style, can_link, user, edits)

	// Hover feedback while the cursor is on the canvas or a drag runs.
	pointer := ui_context.interaction.hover_id == ui_context.id[node] || view.mode != .None

	ui_custom_begin(ui_context, node)
	graph_draw(ui_context, {rect.w, rect.h}, ui_context.interaction.input.mouse_pos - {rect.x, rect.y}, pointer, graph, view^, style, can_link, user)
	ui_custom_end(ui_context)

	// The error badge's tooltip (only when idle: a drag hides it).
	if pointer && view.mode == .None {
		mouse_graph := ui_graph_to_graph(view^, {rect.x, rect.y}, ui_context.interaction.input.mouse_pos)
		error_node := ui_graph_hit_error_badge(graph, style, mouse_graph)
		if error_node >= 0 do ui_tooltip(ui_context, node, graph.node_error[error_node])
	}

	if view.mode != .Move do view.moved = {}

	view.shown_pan, view.shown_zoom = view.pan, view.zoom

	return
}

@(private = "file")
graph_push :: #force_inline proc "contextless" (edits: []Ui_Graph_Edit, count: ^int, edit: Ui_Graph_Edit) {
	if count^ < len(edits) {
		edits[count^] = edit
		count^ += 1
	}
}

// Topmost pin within the pick radius of graph point `point`, -1 when none.
@(private = "file")
graph_hit_pin :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, point: [2]f32, radius: f32) -> int {
	#reverse for position, node in graph.node_pos {
		first, count := graph.node_pin_first[node], graph.node_pin_count[node]
		if count == 0 do continue

		size := ui_graph_node_size(graph, style, node)
		if point.x < position.x - radius || point.x > position.x + size.x + radius || point.y < position.y || point.y > position.y + size.y do continue

		inputs, outputs := 0, 0

		for k in first ..< first + count {
			pin_center: [2]f32

			if graph.pin_output[k] {
				pin_center = position + {style.node_width, style.header_height + (f32(outputs) + 0.5) * style.pin_spacing}
				outputs += 1
			} else {
				pin_center = position + {0, style.header_height + (f32(inputs) + 0.5) * style.pin_spacing}
				inputs += 1
			}

			delta := point - pin_center
			if delta.x * delta.x + delta.y * delta.y <= radius * radius do return int(k)
		}
	}

	return -1
}

// Topmost node containing graph point `point`, -1 when none.
@(private = "file")
graph_hit_node :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, point: [2]f32) -> int {
	#reverse for position, node in graph.node_pos {
		size := ui_graph_node_size(graph, style, node)
		if point.x >= position.x && point.y >= position.y && point.x < position.x + size.x && point.y < position.y + size.y do return node
	}

	return -1
}

// Topmost link whose wire passes within `radius` of graph point `point` (the
// curve flattened as drawn), -1 when none.
@(private = "file")
graph_hit_link :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, point: [2]f32, radius: f32, zoom: f32) -> int {
	#reverse for from, i in graph.link_from {
		wire_start, wire_end := ui_graph_pin_pos(graph, style, from), ui_graph_pin_pos(graph, style, graph.link_to[i])
		tangent_length := max(50, abs(wire_end.x - wire_start.x) * 0.5)
		if point.x < min(wire_start.x, wire_end.x - tangent_length) - radius || point.x > max(wire_start.x + tangent_length, wire_end.x) + radius ||
		   point.y < min(wire_start.y, wire_end.y) - radius || point.y > max(wire_start.y, wire_end.y) + radius {
			continue
		}

		d := wire_end - wire_start
		count := ui_graph_wire_segments(math.sqrt(d.x * d.x + d.y * d.y) * zoom)
		previous_point := wire_start

		for k in 1 ..= count {
			next_point := ui_graph_bezier(wire_start, wire_end, f32(k) / f32(count))
			segment := next_point - previous_point
			t := clamp(linalg_dot(point - previous_point, segment) / max(linalg_dot(segment, segment), 1e-6), 0, 1)
			offset := point - (previous_point + segment * t)
			if linalg_dot(offset, offset) <= radius * radius do return i

			previous_point = next_point
		}
	}

	return -1
}

@(private = "file")
linalg_dot :: #force_inline proc "contextless" (a, b: [2]f32) -> f32 { return a.x * b.x + a.y * b.y }

// Mouse -> view / selection / edits. `origin`: canvas top-left on screen.
@(private = "file")
graph_interact :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node, origin, size: [2]f32, graph: ^Ui_Graph, view: ^Ui_Graph_View,
                                      style: ^Ui_Graph_Style, can_link: Ui_Graph_Can_Link, user: rawptr,
                                      edits: []Ui_Graph_Edit) -> (count: int) {
	interaction_state := &ui_context.interaction
	input := &interaction_state.input
	interaction := ui_interaction(ui_context, node)
	hovered := interaction_state.hover_id == ui_context.id[node]
	mouse := input.mouse_pos - origin // canvas-local

	graph_animate(view, input.time)

	// The wheel zooms the goal: steps accumulate while the view eases.
	if hovered && input.wheel.y != 0 {
		goal := Ui_Graph_View{pan = view.goal_pan, zoom = view.goal_zoom}
		ui_graph_zoom_at(&goal, {}, mouse, math.pow(f32(1.15), clamp(input.wheel.y, -10, 10)))
		view.goal_pan, view.goal_zoom = goal.pan, goal.zoom
	}

	mouse_graph := ui_graph_to_graph(view^, {}, mouse)
	zoom := view.zoom

	// Pan: middle drag, or right drag (a right click that does not move opens the add menu).
	if view.mode == .None && hovered {
		// The press frame moves nothing: prev_mouse may be far (last motion outside).
		if .Middle in interaction_state.pressed do view.mode, view.start = .Pan, mouse
		else if .Right in interaction_state.pressed do view.mode, view.start = .Pan_Menu, mouse
	} else if view.mode == .Pan || view.mode == .Pan_Menu {
		pan_delta := (input.mouse_pos - interaction_state.prev_mouse) / view.zoom
		view.pan -= pan_delta
		view.goal_pan -= pan_delta
	}

	if view.mode == .Pan || view.mode == .Pan_Menu {
		button := Ui_Mouse_Button.Middle if view.mode == .Pan else .Right

		if button in interaction_state.released {
			delta := mouse - view.start

			if view.mode == .Pan_Menu && abs(delta.x) <= UI_DRAG_THRESHOLD && abs(delta.y) <= UI_DRAG_THRESHOLD {
				at_graph := ui_graph_to_graph(view^, {}, view.start)
				pin := graph_hit_pin(graph, style, at_graph, (style.pin_radius * zoom + UI_GRAPH_PIN_SLOP) / zoom)
				if pin >= 0 {
					graph_push(edits, &count, {kind = .Pin_Menu, a = u32(pin), at = at_graph})
				} else {
					graph_push(edits, &count, {kind = .Add_Node_Menu, at = at_graph})
				}
			}

			view.mode = .None
		}

		return
	}

	if .Pressed in interaction {
		view.start = mouse

		pin := graph_hit_pin(graph, style, mouse_graph, (style.pin_radius * zoom + UI_GRAPH_PIN_SLOP) / zoom)
		hit := graph_hit_node(graph, style, mouse_graph) if pin < 0 else -1
		link := graph_hit_link(graph, style, mouse_graph, UI_GRAPH_WIRE_PICK / zoom, zoom) if pin < 0 && hit < 0 && len(graph.link_selected) > 0 else -1
		additive := input.modifiers & {.Ctrl, .Shift} != {}
		if link < 0 && !additive do for &selected in graph.link_selected do selected = false
		if hit >= 0 && .Double_Clicked in interaction do graph_push(edits, &count, {kind = .Open_Node, a = u32(hit)})

		switch {
		case hit >= 0 && graph_hit_fold(graph, style, hit, mouse_graph):
			graph_push(edits, &count, {kind = .Toggle_Preview, a = u32(hit)})
		case pin >= 0 && .Alt in input.modifiers:
			for from, i in graph.link_from {
				if int(from) == pin || int(graph.link_to[i]) == pin do graph_push(edits, &count, {kind = .Unlink, a = u32(i)})
			}
		case pin >= 0:
			view.mode, view.pin = .Link, u32(pin)
		case hit >= 0:
			if .Ctrl in input.modifiers do graph.selected[hit] = !graph.selected[hit]
			else if !graph.selected[hit] {
				if .Shift not_in input.modifiers do for &selected in graph.selected do selected = false

				graph.selected[hit] = true
			}

			if graph.selected[hit] do view.mode, view.moved = .Move, {}
		case link >= 0:
			if .Ctrl in input.modifiers do graph.link_selected[link] = !graph.link_selected[link]
			else {
				for &selected in graph.selected do selected = false
				for &selected in graph.link_selected do selected = false
				graph.link_selected[link] = true
			}
		case:
			if !additive do for &selected in graph.selected do selected = false

			view.mode = .Box
		}
	}

	switch view.mode {
	case .None, .Pan, .Pan_Menu:
	case .Move:
		view.moved = (mouse - view.start) / zoom
	case .Box, .Link:
	}

	if .Left in interaction_state.released {
		switch view.mode {
		case .None, .Pan, .Pan_Menu:
		case .Move:
			if view.moved != {} do graph_push(edits, &count, {kind = .Move_Nodes, delta = view.moved})
		case .Box:
			box_start, box_end := ui_graph_to_graph(view^, {}, view.start), mouse_graph
			lo, hi := [2]f32{min(box_start.x, box_end.x), min(box_start.y, box_end.y)}, [2]f32{max(box_start.x, box_end.x), max(box_start.y, box_end.y)}

			for position, node_index in graph.node_pos {
				node_size := ui_graph_node_size(graph, style, node_index)
				if position.x < hi.x && position.y < hi.y && position.x + node_size.x > lo.x && position.y + node_size.y > lo.y do graph.selected[node_index] = true
			}
		case .Link:
			to := graph_hit_pin(graph, style, mouse_graph, (style.pin_radius * zoom + UI_GRAPH_PIN_SLOP) / zoom)

			// Dropped on a node body: its best pin. On empty canvas, after a real
			// drag: the add menu, to create a node already linked (Unreal).
			if to < 0 {
				target := graph_hit_node(graph, style, mouse_graph)
				dragged := mouse - view.start

				if target >= 0 {
					to = graph_node_pin_for(graph, target, view.pin, can_link, user)
				} else if abs(dragged.x) > UI_DRAG_THRESHOLD || abs(dragged.y) > UI_DRAG_THRESHOLD {
					graph_push(edits, &count, {kind = .Link_Menu, a = view.pin, at = mouse_graph})
				}
			}

			if to >= 0 && graph_pins_compatible(graph, view.pin, u32(to), can_link, user) {
				out, in_pin := view.pin, u32(to)
				if !graph.pin_output[out] do out, in_pin = in_pin, out

				graph_push(edits, &count, {kind = .Link, a = out, b = in_pin})
			}
		}

		view.mode = .None // `moved` kept for this frame's drawing (the tool applies the edit after)
	}

	if .Focused in interaction {
		keys := input.keys_pressed
		ctrl := .Ctrl in input.modifiers

		if .Delete in keys do graph_push(edits, &count, {kind = .Delete_Selected})
		if .Home in keys do graph_frame(graph, style, view, size, selected_only = false)

		if ctrl {
			if .A in keys do for &selected in graph.selected do selected = true
			if .C in keys || .X in keys do graph_push(edits, &count, {kind = .Copy})
			if .X in keys do graph_push(edits, &count, {kind = .Delete_Selected})
			if .V in keys do graph_push(edits, &count, {kind = .Paste, at = mouse_graph})
			if .D in keys do graph_push(edits, &count, {kind = .Duplicate})
		} else if .F in keys {
			graph_frame(graph, style, view, size, selected_only = true)
		}
	}

	return
}

// True when a link may join pins `from` and `to` (either order): an output
// and an input of two different nodes the tool accepts.
@(private = "file")
graph_pins_compatible :: proc "contextless" (graph: ^Ui_Graph, from, to: u32, can_link: Ui_Graph_Can_Link, user: rawptr) -> bool {
	if from == to || graph.pin_output[from] == graph.pin_output[to] do return false

	out, in_pin := from, to
	if !graph.pin_output[out] do out, in_pin = in_pin, out

	return ui_graph_pin_node(graph, out) != ui_graph_pin_node(graph, in_pin) && (can_link == nil || can_link(user, out, in_pin))
}

// The pin of `node` a link dragged from `from` joins when dropped on the
// node's body: the first compatible free pin of the same type, else the first
// compatible free pin, else the first compatible one; -1 when none. Inputs
// are free when unlinked; outputs always are (they feed many inputs).
@(private = "file")
graph_node_pin_for :: proc "contextless" (graph: ^Ui_Graph, node: int, from: u32, can_link: Ui_Graph_Can_Link, user: rawptr) -> int {
	pin_free :: proc "contextless" (graph: ^Ui_Graph, pin: u32) -> bool {
		if graph.pin_output[pin] do return true

		for to in graph.link_to do if to == pin do return false

		return true
	}

	first, count := graph.node_pin_first[node], graph.node_pin_count[node]
	free_any, compatible_any := -1, -1

	for pin in first ..< first + count {
		if !graph_pins_compatible(graph, from, pin, can_link, user) do continue

		free := pin_free(graph, pin)
		if free && graph.pin_type[pin] == graph.pin_type[from] do return int(pin)
		if free && free_any < 0 do free_any = int(pin)
		if compatible_any < 0 do compatible_any = int(pin)
	}

	return free_any if free_any >= 0 else compatible_any
}

// Sets the view goal that fits the selected nodes in the canvas (every node
// when none is selected or `selected_only` is false), zoom capped at 1.
@(private = "file")
graph_frame :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, view: ^Ui_Graph_View, size: [2]f32, selected_only: bool) {
	any_selected := false
	if selected_only do for selected in graph.selected do any_selected ||= selected

	lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	framed := 0

	for position, node in graph.node_pos {
		if any_selected && !graph.selected[node] do continue

		node_end := position + ui_graph_node_size(graph, style, node)
		lo = {min(lo.x, position.x), min(lo.y, position.y)}
		hi = {max(hi.x, node_end.x), max(hi.y, node_end.y)}
		framed += 1
	}

	room := size - 2 * UI_GRAPH_FRAME_MARGIN
	if framed == 0 || room.x <= 0 || room.y <= 0 do return

	extent := hi - lo
	zoom := clamp(min(room.x / max(extent.x, 1), room.y / max(extent.y, 1)), UI_GRAPH_ZOOM_MIN, 1)

	view.goal_zoom = zoom
	view.goal_pan = (lo + hi) * 0.5 - size * 0.5 / zoom
}

// Moves pan / zoom toward the goal, frame-rate independent. Zoom eases in log
// space around the one graph point that has the same screen position in the
// current and the goal view, so that point stays still and the motion reads
// as a single zoom (a plain pan when the zooms match).
@(private = "file")
graph_animate :: proc "contextless" (view: ^Ui_Graph_View, time: f64) {
	delta_time := f32(clamp(time - view.time, 0, 0.1))
	view.time = time

	if view.goal_zoom <= 0 || view.pan != view.shown_pan || view.zoom != view.shown_zoom {
		view.goal_pan, view.goal_zoom = view.pan, ui_graph_zoom(view^)
		return
	}

	from_zoom, to_zoom := ui_graph_zoom(view^), view.goal_zoom
	pan_gap := (view.goal_pan - view.pan) * to_zoom // pixels

	if abs(to_zoom - from_zoom) < 1e-4 * to_zoom && abs(pan_gap.x) < 0.25 && abs(pan_gap.y) < 0.25 {
		view.pan, view.zoom = view.goal_pan, to_zoom
		return
	}

	blend := 1 - math.exp(-UI_GRAPH_EASE_RATE * delta_time)
	new_zoom := math.exp(math.lerp(math.ln(from_zoom), math.ln(to_zoom), blend))

	if abs(to_zoom - from_zoom) > 1e-3 * to_zoom {
		fixed := (view.pan * from_zoom - view.goal_pan * to_zoom) / (from_zoom - to_zoom)
		view.pan = fixed - (fixed - view.pan) * from_zoom / new_zoom
	} else {
		view.pan += (view.goal_pan - view.pan) * blend
	}

	view.zoom = new_zoom
}

// =============================================================================
// Drawing (canvas-local pixels; the custom range clips to the canvas)
// =============================================================================
// Order: grid, wires, nodes (body, header, pins, text), box. Everything off
// the canvas is culled with one AABB test. When the custom budget cannot hold
// full wires, they drop to 4 segments (fewer dropped nodes; the host sees any
// overflow in draw_dropped).

UI_GRAPH_GRID_MINOR  :: f32(16)   // graph units
UI_GRAPH_GRID_MAJOR  :: f32(128)
UI_GRAPH_GRID_MIN_PX :: f32(8)    // minor lines closer than this are skipped
UI_GRAPH_TITLE_ZOOM  :: f32(0.45) // node titles hidden below
UI_GRAPH_TITLE_FADE  :: f32(0.62) // node titles fade smoothly down to TITLE_ZOOM
UI_GRAPH_LABEL_ZOOM  :: f32(0.55) // pin labels hidden below
UI_GRAPH_LABEL_FADE  :: f32(0.72) // pin labels fade smoothly down to LABEL_ZOOM

@(private = "file")
graph_rect :: #force_inline proc "contextless" (ui_context: ^Ui_Context, rect: Ui_Rect, color: Ui_Color, radius: f32 = 0,
                                              border: Ui_Color = {}, border_width: f32 = 0, shape := Ui_Shape.Rect) {
	ui_custom_push(ui_context, {rect = rect, color = color, border_color = border, radius = radius, border_width = border_width,
	                     kind = .Rect, shape = shape})
}

@(private = "file")
graph_visible :: #force_inline proc "contextless" (lo, hi, size: [2]f32) -> bool {
	return hi.x >= 0 && hi.y >= 0 && lo.x <= size.x && lo.y <= size.y
}

// Text as custom glyph commands, cut at limit_x with "..." when truncated.
@(private = "file")
graph_text :: proc "contextless" (ui_context: ^Ui_Context, font: Ui_Font, text: string, x, baseline, limit_x: f32, color: Ui_Color) -> f32 {
	if color.a == 0 || x >= limit_x do return x

	atlas := ui_context.fonts
	full_width := ui_text_width(atlas, font, text)
	pen := x

	if x + full_width <= limit_x {
		for character in text {
			glyph := ui_glyph_slot(character)
			quad := atlas.quads[font][glyph]
			if quad.x1 > quad.x0 {
				ui_custom_push(ui_context, {rect = {pen + quad.x0, baseline + quad.y0, quad.x1 - quad.x0, quad.y1 - quad.y0}, uv = quad.uv,
				                     color = color, texture = atlas.texture, kind = .Glyph})
			}
			pen += atlas.advance[font][glyph]
		}
		return pen
	}

	dot_glyph := ui_glyph_slot('.')
	dot_advance := atlas.advance[font][dot_glyph]
	dots_width := 3 * dot_advance
	if x + dots_width > limit_x do return x

	cut_x := limit_x - dots_width
	for character in text {
		glyph := ui_glyph_slot(character)
		advance := atlas.advance[font][glyph]
		if pen + advance > cut_x do break

		quad := atlas.quads[font][glyph]
		if quad.x1 > quad.x0 {
			ui_custom_push(ui_context, {rect = {pen + quad.x0, baseline + quad.y0, quad.x1 - quad.x0, quad.y1 - quad.y0}, uv = quad.uv,
			                     color = color, texture = atlas.texture, kind = .Glyph})
		}
		pen += advance
	}

	dot_quad := atlas.quads[font][dot_glyph]
	for _ in 0 ..< 3 {
		if dot_quad.x1 > dot_quad.x0 {
			ui_custom_push(ui_context, {rect = {pen + dot_quad.x0, baseline + dot_quad.y0, dot_quad.x1 - dot_quad.x0, dot_quad.y1 - dot_quad.y0}, uv = dot_quad.uv,
			                     color = color, texture = atlas.texture, kind = .Glyph})
		}
		pen += dot_advance
	}

	return pen
}

@(private = "file")
graph_grid :: proc "contextless" (ui_context: ^Ui_Context, size: [2]f32, view: Ui_Graph_View, step: f32, color: Ui_Color) {
	pixel_step := step * view.zoom
	if pixel_step < UI_GRAPH_GRID_MIN_PX do return

	fade := clamp((pixel_step - UI_GRAPH_GRID_MIN_PX) / UI_GRAPH_GRID_MIN_PX, 0, 1)
	line_color := graph_with_alpha(color, fade)
	if line_color.a == 0 do return

	x := (math.ceil(view.pan.x / step) * step - view.pan.x) * view.zoom
	for ; x < size.x; x += pixel_step do graph_rect(ui_context, {math.floor(x), 0, 1, size.y}, line_color)

	y := (math.ceil(view.pan.y / step) * step - view.pan.y) * view.zoom
	for ; y < size.y; y += pixel_step do graph_rect(ui_context, {0, math.floor(y), size.x, 1}, line_color)
}

@(private = "file")
graph_lighten :: #force_inline proc "contextless" (color: Ui_Color, amount: u8) -> Ui_Color {
	return {u8(min(int(color.r) + int(amount), 255)), u8(min(int(color.g) + int(amount), 255)), u8(min(int(color.b) + int(amount), 255)), color.a}
}

@(private = "file")
graph_darken :: #force_inline proc "contextless" (color: Ui_Color, amount: u8) -> Ui_Color {
	return {u8(max(int(color.r) - int(amount), 0)), u8(max(int(color.g) - int(amount), 0)), u8(max(int(color.b) - int(amount), 0)), color.a}
}

@(private = "file")
graph_with_alpha :: #force_inline proc "contextless" (color: Ui_Color, factor: f32) -> Ui_Color {
	return {color.r, color.g, color.b, u8(clamp(f32(color.a) * factor, 0, 255))}
}

@(private = "file")
graph_wire :: proc "contextless" (ui_context: ^Ui_Context, size, wire_start, wire_end: [2]f32, zoom: f32, exec: bool, color: Ui_Color, low_budget: bool,
                                  selected := false, hovered := false, arrow := false, attached := false, dimmed := false) {
	tangent_length := max(50, abs(wire_end.x - wire_start.x) * 0.5 / zoom) * zoom // ui_graph_bezier's tangent, in pixels
	lo := [2]f32{min(wire_start.x, wire_end.x - tangent_length), min(wire_start.y, wire_end.y)}
	hi := [2]f32{max(wire_start.x + tangent_length, wire_end.x), max(wire_start.y, wire_end.y)}
	if !graph_visible(lo, hi, size) do return

	d := wire_end - wire_start
	count := 4 if low_budget else ui_graph_wire_segments(math.sqrt(d.x * d.x + d.y * d.y))
	width := max((2.6 if exec else 2.1) * zoom, 1.35) + (1.25 if selected || hovered else (0.5 if attached else 0))

	color := graph_lighten(color, 52) if hovered else (graph_lighten(color, 24) if attached else color)
	if !selected && !hovered && !attached {
		color.a = u8(f32(color.a) * (0.55 if dimmed else 0.88))
	}

	// Bezier in pixels = the graph-space curve scaled (tangent length scales with zoom).
	points: [UI_GRAPH_WIRE_MAX_SEGMENTS + 1][2]f32
	control_start, control_end := wire_start + {tangent_length, 0}, wire_end - {tangent_length, 0}

	for i in 0 ..= count {
		t := f32(i) / f32(count)
		u := 1 - t
		points[i] = u * u * u * wire_start + 3 * u * u * t * control_start + 3 * u * t * t * control_end + t * t * t * wire_end
	}

	// A dark outline under the wire keeps it readable over the grid and over
	// crossing wires (Blender's node editor).
	if !low_budget {
		for i in 1 ..= count do ui_custom_segment(ui_context, points[i - 1], points[i], width + 2, {0, 0, 0, 110})
	}

	for i in 1 ..= count do ui_custom_segment(ui_context, points[i - 1], points[i], width, color)

	if arrow {
		// Chevron at t = 0.5 along the tangent B'(0.5) = 0.75 (c1 - a) + 1.5 (c2 - c1) + 0.75 (b - c2).
		mid := 0.125 * wire_start + 0.375 * control_start + 0.375 * control_end + 0.125 * wire_end
		tangent := 0.75 * [2]f32{tangent_length, 0} + 1.5 * (d - {2 * tangent_length, 0}) + 0.75 * [2]f32{tangent_length, 0}
		tangent_norm := math.sqrt(tangent.x * tangent.x + tangent.y * tangent.y)
		if tangent_norm < 1e-4 do return

		back := -tangent / tangent_norm * (8 * zoom)

		C, S :: f32(0.8660254), f32(0.5) // cos / sin 30 degrees
		ui_custom_segment(ui_context, mid, mid + {back.x * C - back.y * S, back.x * S + back.y * C}, width, color)
		ui_custom_segment(ui_context, mid, mid + {back.x * C + back.y * S, -back.x * S + back.y * C}, width, color)
	}
}

UI_GRAPH_PIN_BITS :: 4096 // pins tracked as linked / free; later pins draw as linked

// Custom commands a frame may need: wire = outline + core segments (+ arrow),
// node = shadow, body, header, separator, error badge, pins with halos, text.
@(private = "file")
UI_GRAPH_COMMANDS_PER_LINK :: 2 * UI_GRAPH_WIRE_MAX_SEGMENTS + 2
@(private = "file")
UI_GRAPH_COMMANDS_PER_NODE :: 50 + UI_GRAPH_UV_CELLS * UI_GRAPH_UV_CELLS

@(private = "file")
graph_draw :: proc "contextless" (ui_context: ^Ui_Context, size, mouse: [2]f32, pointer: bool, graph: ^Ui_Graph, view: Ui_Graph_View, style: ^Ui_Graph_Style,
                                  can_link: Ui_Graph_Can_Link, user: rawptr) {
	theme := &ui_context.theme
	zoom := view.zoom
	moving := view.moved != {}

	graph_grid(ui_context, size, view, UI_GRAPH_GRID_MINOR, {255, 255, 255, 6})
	graph_grid(ui_context, size, view, UI_GRAPH_GRID_MAJOR, {255, 255, 255, 13})

	// Subtle origin axes for spatial orientation when panning.
	origin_screen := ui_graph_to_screen(view, {}, {0, 0})
	if origin_screen.x >= 0 && origin_screen.x < size.x do graph_rect(ui_context, {math.floor(origin_screen.x), 0, 1, size.y}, {255, 255, 255, 20})
	if origin_screen.y >= 0 && origin_screen.y < size.y do graph_rect(ui_context, {0, math.floor(origin_screen.y), size.x, 1}, {255, 255, 255, 20})

	// Screen position of a pin, following a node being dragged.
	pin_screen :: proc "contextless" (graph: ^Ui_Graph, style: ^Ui_Graph_Style, view: Ui_Graph_View, pin: u32, moving: bool) -> [2]f32 {
		pin_position := ui_graph_pin_pos(graph, style, pin)
		if moving && graph.selected[ui_graph_pin_node(graph, pin)] do pin_position += view.moved

		return ui_graph_to_screen(view, {}, pin_position)
	}

	// What the cursor is over: a pin, else a node, else (idle) a wire. While a
	// link is dragged, `link_target` is the pin a release would join.
	mouse_graph := ui_graph_to_graph(view, {}, mouse)
	hover_pin, hover_node, hover_link, link_target := -1, -1, -1, -1

	if pointer && (view.mode == .None || view.mode == .Link) {
		hover_pin = graph_hit_pin(graph, style, mouse_graph, (style.pin_radius * zoom + UI_GRAPH_PIN_SLOP) / zoom)
		if hover_pin < 0 do hover_node = graph_hit_node(graph, style, mouse_graph)
		if view.mode == .None && hover_pin < 0 && hover_node < 0 do hover_link = graph_hit_link(graph, style, mouse_graph, UI_GRAPH_WIRE_PICK / zoom, zoom)
	}

	if view.mode == .Link {
		if hover_pin >= 0 && graph_pins_compatible(graph, view.pin, u32(hover_pin), can_link, user) {
			link_target = hover_pin
		} else if hover_node >= 0 {
			link_target = graph_node_pin_for(graph, hover_node, view.pin, can_link, user)
		}
	}

	linked: [UI_GRAPH_PIN_BITS / 64]u64

	for from, i in graph.link_from {
		to := graph.link_to[i]
		if from < UI_GRAPH_PIN_BITS do linked[from / 64] |= 1 << (from % 64)
		if to < UI_GRAPH_PIN_BITS do linked[to / 64] |= 1 << (to % 64)
	}

	white := Ui_Color{226, 230, 238, 255} // exec wires / pins: crisp soft white
	free_cmds := len(ui_context.custom_cmds) - int(ui_context.custom_count)
	low_budget := free_cmds < len(graph.link_from) * UI_GRAPH_COMMANDS_PER_LINK + len(graph.node_pos) * UI_GRAPH_COMMANDS_PER_NODE

	any_node_selected := false
	for sel in graph.selected do if sel { any_node_selected = true; break }

	for from, i in graph.link_from {
		to := graph.link_to[i]
		exec := graph.pin_kind[from] == .Exec
		selected := len(graph.link_selected) > 0 && graph.link_selected[i]
		attached := any_node_selected && (graph.selected[ui_graph_pin_node(graph, from)] || graph.selected[ui_graph_pin_node(graph, to)])
		color := theme.accent if selected else white if exec else graph.type_colors[graph.pin_type[from]]
		graph_wire(ui_context, size, pin_screen(graph, style, view, from, moving), pin_screen(graph, style, view, to, moving), zoom, exec, color,
		           low_budget, selected, i == hover_link, graph.arrows, attached, any_node_selected)
	}

	// The dragged link snaps to the pin a release would join.
	if view.mode == .Link {
		loose_end := pin_screen(graph, style, view, u32(link_target), false) if link_target >= 0 else mouse
		wire_start, wire_end := pin_screen(graph, style, view, view.pin, false), loose_end
		if !graph.pin_output[view.pin] do wire_start, wire_end = wire_end, wire_start

		exec := graph.pin_kind[view.pin] == .Exec
		graph_wire(ui_context, size, wire_start, wire_end, zoom, exec, white if exec else graph.type_colors[graph.pin_type[view.pin]], low_budget,
		           hovered = link_target >= 0)
	}

	// Largest font fitting within want * 1.12 (falls back to smallest), so
	// zooming out never snaps up to an oversized font.
	font, font_ok := Ui_Font(0), false

	if ui_context.fonts != nil && len(style.fonts) > 0 && len(style.font_sizes) == len(style.fonts) {
		want := style.text_size * zoom
		best_fit := f32(-1)
		smallest_size := f32(1e9)
		smallest_font := style.fonts[0]

		for font_size, i in style.font_sizes {
			if font_size < smallest_size {
				smallest_size = font_size
				smallest_font = style.fonts[i]
			}
			if font_size <= want * 1.12 && font_size > best_fit {
				best_fit = font_size
				font = style.fonts[i]
			}
		}

		if best_fit < 0 do font = smallest_font
		font_ok = true
	}

	header := style.header_height * zoom
	pin_r := max(style.pin_radius * zoom, 1.5)
	ring := max(1.5 * zoom, 1.25) // free data pins: a ring this thick

	metrics := ui_context.fonts.metrics[font] if font_ok else {}
	// Never draw titles or pin labels that no longer fit vertically inside
	// their header / row, and fade them smoothly as the user zooms out.
	titles := font_ok && zoom >= UI_GRAPH_TITLE_ZOOM && metrics.line_height <= header - 1.5
	labels := font_ok && zoom >= UI_GRAPH_LABEL_ZOOM && metrics.line_height <= style.pin_spacing * zoom
	title_alpha := clamp((zoom - UI_GRAPH_TITLE_ZOOM) / (UI_GRAPH_TITLE_FADE - UI_GRAPH_TITLE_ZOOM), 0, 1)
	label_alpha := clamp((zoom - UI_GRAPH_LABEL_ZOOM) / (UI_GRAPH_LABEL_FADE - UI_GRAPH_LABEL_ZOOM), 0, 1)

	for position, node in graph.node_pos {
		node_position := position + view.moved if moving && graph.selected[node] else position
		lo := ui_graph_to_screen(view, {}, node_position)
		node_size := ui_graph_node_size(graph, style, node) * zoom
		if !graph_visible(lo - pin_r * 2, lo + node_size + pin_r * 2, size) do continue

		selected := graph.selected[node]
		hovered := node == hover_node || (link_target >= 0 && ui_graph_pin_node(graph, u32(link_target)) == node)
		faulty := ui_graph_node_error(graph, node) != ""

		// Soft drop shadow (1 cheap layer when zoomed far out to avoid muddy blobs).
		shadow_layers := 3 if zoom >= 0.5 else 1
		for layer in 1 ..= shadow_layers {
			spread := f32(layer) * 2.2 * zoom
			alpha := u8(44 / layer)
			graph_rect(ui_context, {lo.x - spread, lo.y - spread + 3 * zoom, node_size.x + 2 * spread, node_size.y + 2 * spread}, {0, 0, 0, alpha})
		}

		// Soft outer selection halo.
		if selected {
			glow := max(3 * zoom, 2)
			graph_rect(ui_context, {lo.x - glow, lo.y - glow, node_size.x + 2 * glow, node_size.y + 2 * glow}, {theme.accent.r, theme.accent.g, theme.accent.b, 42})
		}

		// Selection wins over the error outline; the badge still shows the fault.
		border := theme.popup_border
		if hovered do border = graph_lighten(theme.popup_border, 46)
		if faulty do border = theme.error
		if selected do border = theme.accent

		body_color := graph_lighten(theme.popup, 4) if hovered && !selected else theme.popup
		graph_rect(ui_context, {lo.x, lo.y, node_size.x, node_size.y}, body_color, 0, border, 2 if selected || faulty else 1)

		header_color := graph.node_color[node] if graph.node_color[node].a > 0 else theme.header
		if hovered do header_color = graph_lighten(header_color, 12)
		header_top := graph_lighten(header_color, 14)
		header_bot := graph_darken(header_color, 14)
		header_h := max(header - 1, 1)

		graph_rect(ui_context, {lo.x + 1, lo.y + 1, node_size.x - 2, header_h}, header_top, 0, header_bot, 0, .Gradient_V)
		if zoom >= 0.5 && node_size.x > 4 {
			graph_rect(ui_context, {lo.x + 1, lo.y + 1, node_size.x - 2, 1}, {255, 255, 255, 28}) // subtle top bevel
		}
		graph_rect(ui_context, {lo.x + 1, lo.y + header - 1, node_size.x - 2, 1}, {0, 0, 0, 96}) // header / body edge

		title_limit := lo.x + node_size.x - 6 * zoom

		if faulty {
			badge := graph_draw_error_badge(ui_context, graph, style, view, node, node_position, theme)
			title_limit = badge.x - 3 * zoom
		}

		if titles {
			baseline := lo.y + (header - metrics.line_height) * 0.5 + metrics.ascent
			title_color := graph_with_alpha(theme.text_bright, title_alpha)
			graph_text(ui_context, font, graph.node_title[node], lo.x + 8 * zoom, baseline, title_limit, title_color)
		}

		first, count := graph.node_pin_first[node], graph.node_pin_count[node]
		node_in_count := int(graph_inputs(graph, node))
		node_out_count := int(count) - node_in_count
		inputs, outputs := 0, 0
		row_h := style.pin_spacing * zoom

		for k in first ..< first + count {
			out := graph.pin_output[k]
			row := outputs if out else inputs

			if out do outputs += 1
			else do inputs += 1

			pin_center := lo + {node_size.x if out else 0, header + (f32(row) + 0.5) * row_h}
			color := white if graph.pin_kind[k] == .Exec else graph.type_colors[graph.pin_type[k]]

			// While linking, the pins the link cannot join fade out.
			incompatible := view.mode == .Link && k != view.pin && !graph_pins_compatible(graph, view.pin, k, can_link, user)
			if incompatible do color.a = 64

			focus := int(k) == hover_pin || int(k) == link_target
			r := pin_r * 1.35 if focus else pin_r

			// Subtle row tint on hovered / target pin for comfortable targeting.
			if focus {
				half_w := node_size.x * 0.5
				row_x := (lo.x + half_w) if out else (lo.x + 1)
				graph_rect(ui_context, {row_x, pin_center.y - row_h * 0.45, half_w - 1, row_h * 0.9}, {color.r, color.g, color.b, 24})
				graph_rect(ui_context, {pin_center.x - 2 * r, pin_center.y - 2 * r, 4 * r, 4 * r}, {color.r, color.g, color.b, 56}, 2 * r)
			}

			is_linked := k >= UI_GRAPH_PIN_BITS || linked[k / 64] & (1 << (k % 64)) != 0 || (view.mode == .Link && k == view.pin)
			pin_outline := max(1.25 * zoom, 1)

			if graph.pin_kind[k] == .Exec {
				exec_color := color
				if !is_linked && !focus && !incompatible do exec_color.a = 185
				graph_rect(ui_context, {pin_center.x - r, pin_center.y - r, 2 * r, 2 * r}, exec_color, shape = .Triangle_Right)
			} else {
				// Dark backing ring keeps colored pins crisp over the node border and wires.
				outer := r + pin_outline
				graph_rect(ui_context, {pin_center.x - outer, pin_center.y - outer, 2 * outer, 2 * outer}, {12, 13, 16, 200}, outer)
				// Linked pins are filled, free ones a ring (Unreal / Blender).
				graph_rect(ui_context, {pin_center.x - r, pin_center.y - r, 2 * r, 2 * r}, color, r)

				if !is_linked && r > ring + 0.5 {
					inner := r - ring
					graph_rect(ui_context, {pin_center.x - inner, pin_center.y - inner, 2 * inner, 2 * inner}, body_color, inner)
				}
			}

			if labels && len(graph.pin_label[k]) > 0 {
				baseline := pin_center.y - metrics.line_height * 0.5 + metrics.ascent
				gap := pin_r + 5 * zoom
				base_label_color := theme.text_bright if focus else theme.text
				label_color := graph_with_alpha(base_label_color, label_alpha * (0.4 if incompatible else 1.0))
				paired := row < node_in_count && row < node_out_count

				if out {
					min_x := (lo.x + node_size.x * 0.5 + 4 * zoom) if paired else (lo.x + 6 * zoom)
					max_x := pin_center.x - gap
					label_width := ui_text_width(ui_context.fonts, font, graph.pin_label[k])
					start_x := max(max_x - label_width, min_x)
					graph_text(ui_context, font, graph.pin_label[k], start_x, baseline, max_x, label_color)
				} else {
					max_x := (lo.x + node_size.x * 0.5 - 4 * zoom) if paired else (lo.x + node_size.x - 6 * zoom)
					graph_text(ui_context, font, graph.pin_label[k], pin_center.x + gap, baseline, max_x, label_color)
				}
			}
		}

		if graph_preview_kind(graph, node) != .None do graph_draw_preview(ui_context, graph.node_preview[node], lo, node_size, zoom, style.preview_height * zoom, theme)
	}

	if view.mode == .Box {
		box_start, box_end := view.start, mouse
		lo := [2]f32{min(box_start.x, box_end.x), min(box_start.y, box_end.y)}
		graph_rect(ui_context, {lo.x, lo.y, abs(box_end.x - box_start.x), abs(box_end.y - box_start.y)}, {theme.accent.r, theme.accent.g, theme.accent.b, 40}, 0, theme.accent, 1)
	}
}

// The error badge at the right end of the header: the theme's error icon
// on a dark disc (readable over any header color), or a plain error-colored
// dot when there is no icon or the zoomed badge is smaller than the icon.
// Returns the badge's canvas-local rect.
@(private = "file")
graph_draw_error_badge :: proc "contextless" (ui_context: ^Ui_Context, graph: ^Ui_Graph, style: ^Ui_Graph_Style, view: Ui_Graph_View, node: int,
                                              node_position: [2]f32, theme: ^Ui_Theme) -> Ui_Rect {
	badge_graph := ui_graph_error_badge_rect(graph, style, node)
	badge_graph.x += node_position.x - graph.node_pos[node].x // follows a node being dragged
	badge_graph.y += node_position.y - graph.node_pos[node].y

	corner := ui_graph_to_screen(view, {}, {badge_graph.x, badge_graph.y})
	side := badge_graph.w * view.zoom
	badge := Ui_Rect{corner.x, corner.y, side, side}

	atlas := ui_context.fonts
	icon_quad, has_icon := ui_icon_quad(atlas, theme.icon_error, .Small)

	if !has_icon || atlas.icon_sizes[.Small] > side + 2 {
		dot := side * 0.6
		graph_rect(ui_context, {badge.x + (side - dot) * 0.5, badge.y + (side - dot) * 0.5, dot, dot}, theme.error, dot * 0.5, {0, 0, 0, 140}, 1)
		return badge
	}

	graph_rect(ui_context, badge, {0, 0, 0, 120}, side * 0.5)

	// Centered on the icon's em cell, as ui_emit_text places icons.
	cell := atlas.icon_sizes[.Small]
	pen := [2]f32{math.floor(badge.x + (side - cell) * 0.5 + 0.5), math.floor(badge.y + (side - cell) * 0.5 + 0.5)}
	ui_custom_push(ui_context, {rect = {pen.x + icon_quad.x0, pen.y + icon_quad.y0, icon_quad.x1 - icon_quad.x0, icon_quad.y1 - icon_quad.y0}, uv = icon_quad.uv,
	                     color = theme.error, texture = atlas.texture, kind = .Glyph})

	return badge
}

// The preview area (bottom of the node, above the fold strip) and the fold
// arrow: down = open, right = folded.
@(private = "file")
graph_draw_preview :: proc "contextless" (ui_context: ^Ui_Context, preview: Ui_Graph_Preview, lo, node_size: [2]f32, zoom, preview_height: f32, theme: ^Ui_Theme) {
	strip := UI_GRAPH_FOLD_STRIP * zoom
	arrow := 4 * zoom
	arrow_center := [2]f32{lo.x + node_size.x * 0.5, lo.y + node_size.y - strip * 0.5}
	shape := Ui_Shape.Triangle_Right if preview.kind == .Folded else .Triangle_Down
	graph_rect(ui_context, {arrow_center.x - arrow, arrow_center.y - arrow, 2 * arrow, 2 * arrow}, theme.text_dim, shape = shape)

	if preview.kind == .Folded do return

	// preview_height above the strip (the PREVIEW_PAD added to the node's
	// height separates it from the last pin row).
	pad := UI_GRAPH_PREVIEW_PAD * zoom
	area := Ui_Rect{lo.x + pad, lo.y + node_size.y - strip - preview_height, node_size.x - 2 * pad, preview_height}

	switch preview.kind {
	case .None, .Folded:
	case .Color:
		graph_rect(ui_context, area, {preview.color.r, preview.color.g, preview.color.b, 255}, 0, {0, 0, 0, 120}, 1)
	case .Image:
		side := min(area.w, area.h)
		square := Ui_Rect{area.x + (area.w - side) * 0.5, area.y, side, side}
		graph_rect(ui_context, area, {0, 0, 0, 90})

		if preview.texture != UI_TEXTURE_NONE {
			ui_custom_push(ui_context, {rect = square, uv = {0, 0, 65535, 65535}, color = {255, 255, 255, 255}, texture = preview.texture, kind = .Image})
		}
	case .Uv:
		cell := [2]f32{area.w / UI_GRAPH_UV_CELLS, area.h / UI_GRAPH_UV_CELLS}

		for row in 0 ..< UI_GRAPH_UV_CELLS {
			for column in 0 ..< UI_GRAPH_UV_CELLS {
				u := (f32(column) + 0.5) / UI_GRAPH_UV_CELLS * max(preview.tiling.x, 0)
				v := (f32(row) + 0.5) / UI_GRAPH_UV_CELLS * max(preview.tiling.y, 0)
				red, green := u - math.floor(u), v - math.floor(v)
				graph_rect(ui_context, {area.x + f32(column) * cell.x, area.y + f32(row) * cell.y, cell.x + 0.5, cell.y + 0.5}, {u8(red * 255), u8(green * 255), 0, 255})
			}
		}
	}
}
