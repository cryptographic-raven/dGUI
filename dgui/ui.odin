package darkwings_dgui

// Slate-like UI library, STANDALONE: imports nothing from the Darkwings engine.
// - All memory is provided by the host (a single block), no internal allocation.
// - Widget tree flattened into SoA arrays (parent / first_child / next_sibling).
// - Hybrid model: the host re-declares the tree every frame (immediate-style
//   API), the UI keeps per-ID state underneath (interaction.odin) and lays
//   out in separate passes, Slate-style: measure (bottom-up desired sizes)
//   then arrange (top-down rects), then the draw list is built.

// =============================================================================
// 1. DATA
// =============================================================================

UI_NODE_NONE :: Ui_Node(-1)

Ui_Node :: distinct i32

Ui_Rect :: struct {
	x, y, w, h: f32,
}

Ui_Color :: [4]u8

Ui_Axis :: enum u8 {
	Vertical,
	Horizontal,
}

Ui_Size_Mode :: enum u8 {
	Fixed, // size = size
	Fill,  // shares the parent's remaining space
	Fit,   // desired size of the content (text or children) + padding
}

Ui_Align :: enum u8 {
	Start,
	Center,
	End,
}

// Analytic shapes (mirrors the engine's Overlay_Shape order). Gradients and
// the checker use border_color as their second color.
Ui_Shape :: enum u8 {
	Rect,
	Triangle_Right,
	Triangle_Down,
	Check,
	Gradient_H,
	Gradient_V,
	Checker,
	Cross,
	Segment, // line along a quad diagonal (ui_custom_segment; `flip` picks the diagonal)
	Triangle_Up,
	Shadow, // soft drop shadow: a rounded box inset by `border_width` (blur) pixels, `radius` its corners
}

Ui_Draw_Kind :: enum u8 {
	Rect,  // solid / rounded / bordered rectangle
	Image, // rect textured with a host texture (color multiplies the texels)
	Glyph, // rect textured with an R8 coverage mask (text): color * coverage
}

// Host texture identifier (opaque to the UI: the host maps it to its own
// resources, e.g. a bindless index). UI_TEXTURE_NONE = untextured.
Ui_Texture :: distinct u32
UI_TEXTURE_NONE :: Ui_Texture(0)

UI_UV_FULL   :: [4]f32{0, 0, 1, 1}
UI_CLIP_NONE :: Ui_Rect{0, 0, 1e9, 1e9}

// POD output consumed by the host (one quad each; translated into the
// engine's overlay quads by the editor). Declaration order = draw order.
// 64 bytes: one cache line per command.
Ui_Draw_Cmd :: struct {
	rect:         Ui_Rect,
	uv:           [4]u16,  // unorm16 u0, v0, u1, v1 (Image / Glyph)
	clip:         Ui_Rect, // pixels outside are not drawn
	color:        Ui_Color,
	border_color: Ui_Color,
	radius:       f32,     // corner radius in pixels
	border_width: f32,     // border width in pixels (0 = none)
	texture:      Ui_Texture,
	kind:         Ui_Draw_Kind,
	shape:        Ui_Shape,
	flip:         bool,    // Segment: bottom-left -> top-right diagonal (default top-left -> bottom-right)
}
#assert(size_of(Ui_Draw_Cmd) == 64)

Ui_Node_Flag :: enum u8 {
	Clip_Children,    // descendants are clipped to this node's rect (panels)
	Clickable,        // takes part in hit-testing (hover, press, click, focus)
	Scroll_Y,         // vertical scroll container (implies Clip_Children)
	Scroll_Stick_End, // a Scroll_Y node scrolled to the end stays there as content grows (logs)
	Floating,         // placed at `offset` from the parent's padded origin, takes no layout space
	Popup,            // detached root drawn on the popup layer at `offset` (screen pixels)
	Hit_Expand,       // hit rect grown by UI_HIT_EXPAND px (thin splitters)
	Default_Open,     // the Open state flag starts set (collapsing headers)
	Window,           // detached root on the window layer at `offset` (screen pixels), stacked by `z`
	Icon_Large,       // the node's icon is drawn at the Large size (cards, tiles)
	Ellipsis,         // text wider than the node ends with an ellipsis; hovering it shows the full text in a tooltip
}
Ui_Node_Flags :: bit_set[Ui_Node_Flag; u16]

UI_HIT_EXPAND :: 3

// Single-glyph ellipsis ending truncated text (the font atlas packs U+2026).
UI_ELLIPSIS :: "…"

// Draw / hit order: every root has a 16-bit order key = layer << 12 | z,
// inherited by its descendants. Roots are drawn by increasing key, nodes of
// equal key in declaration order; hit-testing walks the same order backwards.
UI_LAYER_MAIN   :: 0 // the host's main tree
UI_LAYER_WINDOW :: 1 // floating windows (Window roots), stacked by z
UI_LAYER_POPUP  :: 2 // popups, above every window
UI_Z_MAX        :: 0x0FFF
UI_ORDER_MAX    :: 64 // distinct root keys sorted per frame (extra keys share the nearest lower rank)

ui_order_key :: #force_inline proc "contextless" (layer: u8, z: u16) -> u16 {
	return u16(layer) << 12 | min(z, UI_Z_MAX)
}

// Indexed style table entry (Ui_Style_Id 0 = no style). A style gives the
// base description of a node (ui_style_desc) and its state colors.
Ui_Style_Id :: distinct u8
UI_STYLE_NONE :: Ui_Style_Id(0)
UI_STYLE_MAX  :: 64

Ui_Style :: struct {
	color:        Ui_Color, // idle background
	hover_color:  Ui_Color, // alpha 0 = same as color
	active_color: Ui_Color, // while held; alpha 0 = hover_color
	border_color: Ui_Color,
	text_color:   Ui_Color,
	radius:       f32,
	border_width: f32,
	padding:      f32,
	spacing:      f32,
	font:         Ui_Font,
	text_align:   Ui_Align,
}

// Capacities of the host-provided block.
Ui_Config :: struct {
	node_capacity: i32,
	draw_capacity: i32, // draw commands (one per visible node + one per glyph)
	text_capacity: i32, // bytes of text declared per frame
	custom_capacity: i32, // draw commands of custom ranges per frame (ui_custom_*, graph canvas); 0 = none
}

// Text span inside the frame's text buffer.
Ui_Text_Span :: struct {
	offset, len: u32,
}

// SoA tree: every field is an array indexed by Ui_Node.
// Hot/cold split by pass: measure / arrange read hierarchy + sizing, the
// draw pass reads rect / clip + style + text.
Ui_Context :: struct {
	// Hierarchy
	parent:       []Ui_Node,
	first_child:  []Ui_Node,
	last_child:   []Ui_Node,
	next_sibling: []Ui_Node,
	child_count:  []i32,
	// Identity / state
	id:           []Ui_Id,
	slot:         []i32, // state table slot, -1 = stateless node
	// Layout inputs
	axis:         []Ui_Axis,
	size_mode:    [][2]Ui_Size_Mode,
	size:         [][2]f32,
	padding:      []f32,
	spacing:      []f32,
	flags:        []Ui_Node_Flags,
	weight:       []f32,    // Fill share among Fill siblings (> 0)
	offset:       [][2]f32, // Floating / Popup / Window position
	order:        []u16,    // draw / hit order key (ui_order_key), inherited from the root
	root:         []Ui_Node, // root of the node's tree (itself for roots)
	content:      [][2]f32, // intrinsic content size (text), set at declaration
	// Style inputs (draw pass only)
	style:        []Ui_Style_Id,
	color:        []Ui_Color,
	border_color: []Ui_Color,
	radius:       []f32,
	border_width: []f32,
	texture:      []Ui_Texture,
	uv:           [][4]f32,
	shape:        []Ui_Shape,
	text:         []Ui_Text_Span,
	font:         []Ui_Font,
	text_color:   []Ui_Color,
	text_align:   []Ui_Align,
	icon:         []Ui_Icon,
	icon_color:   []Ui_Color,
	custom:       []Ui_Text_Span, // range in custom_cmds (ui_custom_begin), len 0 = none
	// Layout results
	desired:      [][2]f32, // measure pass: desired size (padding included)
	extent:       [][2]f32, // measure pass: content size (padding excluded)
	rect:         []Ui_Rect,
	clip:         []Ui_Rect, // clip rect applying to the node itself
	scroll_max:   []f32,     // arrange pass: scroll range of Scroll_Y nodes
	draw_order:   []Ui_Node, // layout: nodes sorted by (order rank, declaration)
	draw_rank:    []u8,      // scratch of the sort
	// Tooltip of the topmost truncated (Ellipsis) text under the mouse, chosen
	// while the draw commands are built and drawn last.
	tip_node:     Ui_Node,
	tip_rank:     u8,
	// Hint of the hovered widget (ui_tooltip), shown after UI_TOOLTIP_DELAY;
	// it wins over the truncated-text tooltip.
	hint_text:    Ui_Text_Span,
	block_rank:   i32,       // highest window / popup rank under the mouse (-1 = none)

	node_count:   i32,
	capacity:     i32,
	parent_stack: [64]Ui_Node,
	stack_depth:  i32,

	// Overflow: once the node pool or the parent stack is full, ui_begin_node
	// returns the sink node (index `capacity`, one extra row in every array):
	// widgets write into it harmlessly, it is never linked, laid out or drawn.
	// overflow_depth counts the sink's open begins so ui_end_node stays balanced.
	overflow_depth: i32,
	nodes_dropped:  i32, // nodes sent to the sink this frame (the host logs it)

	// Frame text: declared strings are copied here (the caller's strings
	// may be temporary), so draw commands stay valid until the next frame.
	text_buffer:  []u8,
	text_used:    u32,
	text_dropped: i32, // bytes truncated for lack of space (diagnostic)

	// Draw list: separate capacity (text emits one command per glyph).
	draw_cmds:    []Ui_Draw_Cmd,
	draw_count:   i32,
	draw_dropped: i32, // commands rejected for lack of space (diagnostic)

	// Custom ranges: node-local commands recorded while declaring, placed at
	// the node's rect when the draw list is built (layout runs after).
	custom_cmds:    []Ui_Draw_Cmd,
	custom_count:   i32,
	custom_dropped: i32,
	custom_node:    Ui_Node, // range being recorded, UI_NODE_NONE = none

	// Persistent state (double-buffered tables) and interaction.
	tables:       [2]Ui_State_Table,
	table_index:  u32,
	interaction:  Ui_Interaction_State,
	styles:       [UI_STYLE_MAX]Ui_Style,
	theme:        Ui_Theme, // widget colors / metrics (widgets.odin)

	fonts:        ^Ui_Font_Atlas, // host-owned, nil = no text
	root_rect:    Ui_Rect,
	table:        Ui_Table_State, // column list being declared (table.odin)
}

Ui_Node_Desc :: struct {
	// Identity: key (or the sibling ordinal when empty) + index, hashed with
	// the parent's id. Give a key to anything whose state must survive
	// reordering; use `key_index` for items generated in loops.
	key:          string,
	key_index:    u64,
	axis:         Ui_Axis,
	size_mode:    [2]Ui_Size_Mode,
	size:         [2]f32,
	padding:      f32,
	spacing:      f32,
	flags:        Ui_Node_Flags,
	weight:       f32,         // Fill share among Fill siblings (0 = 1)
	offset:       [2]f32,      // Floating: from the parent's padded origin; Popup / Window: screen pixels
	z:            u16,         // Window: stacking order among windows (0 ..= UI_Z_MAX)
	style:        Ui_Style_Id, // hover / active colors come from the style
	color:        Ui_Color,    // alpha 0 + no border = no background
	border_color: Ui_Color,
	radius:       f32,
	border_width: f32,
	texture:      Ui_Texture,
	uv:           [4]f32,      // {} = full texture
	shape:        Ui_Shape,    // analytic shape instead of a rectangle
	// Single-line text drawn inside the padded rect (copied at declaration).
	text:         string,
	font:         Ui_Font,
	text_color:   Ui_Color,    // alpha 0 = invisible text
	text_align:   Ui_Align,    // horizontal; text is always centered vertically
	icon:         Ui_Icon,     // drawn left of the text (Small size), 0 = none
	icon_color:   Ui_Color,    // alpha 0 = text_color
}

// =============================================================================
// 2. MEMORY
// =============================================================================

@(private = "file")
UI_ARRAY_ALIGN :: 64

// Single source of truth for the block layout: walked once with a nil base
// to size it (ui_required_memory), once with the real base to carve it.
@(private = "file")
Ui_Carver :: struct {
	base:   uintptr, // 0 = dry run (sizing)
	offset: int,
}

@(private = "file")
carve :: proc "contextless" (carver: ^Ui_Carver, destination: ^[]$T, count: int) {
	carver.offset = (carver.offset + UI_ARRAY_ALIGN - 1) & ~int(UI_ARRAY_ALIGN - 1)
	if carver.base != 0 do destination^ = ([^]T)(rawptr(carver.base + uintptr(carver.offset)))[:count]

	carver.offset += count * size_of(T)
}

// State table capacity: power of two >= 2 x node capacity (load <= 1/2 with
// every node stateful, room for entries kept from earlier frames).
@(private = "file")
ui_state_capacity :: proc "contextless" (config: Ui_Config) -> int {
	count := 64
	for count < 2 * int(config.node_capacity) do count *= 2

	return count
}

@(private = "file")
ui_carve_all :: proc "contextless" (ui_context: ^Ui_Context, carver: ^Ui_Carver, config: Ui_Config) {
	count := int(config.node_capacity) + 1 // + the overflow sink
	carve(carver, &ui_context.parent,       count)
	carve(carver, &ui_context.first_child,  count)
	carve(carver, &ui_context.last_child,   count)
	carve(carver, &ui_context.next_sibling, count)
	carve(carver, &ui_context.child_count,  count)
	carve(carver, &ui_context.id,           count)
	carve(carver, &ui_context.slot,         count)
	carve(carver, &ui_context.axis,         count)
	carve(carver, &ui_context.size_mode,    count)
	carve(carver, &ui_context.size,         count)
	carve(carver, &ui_context.padding,      count)
	carve(carver, &ui_context.spacing,      count)
	carve(carver, &ui_context.flags,        count)
	carve(carver, &ui_context.weight,       count)
	carve(carver, &ui_context.offset,       count)
	carve(carver, &ui_context.order,        count)
	carve(carver, &ui_context.root,         count)
	carve(carver, &ui_context.content,      count)
	carve(carver, &ui_context.style,        count)
	carve(carver, &ui_context.color,        count)
	carve(carver, &ui_context.border_color, count)
	carve(carver, &ui_context.radius,       count)
	carve(carver, &ui_context.border_width, count)
	carve(carver, &ui_context.texture,      count)
	carve(carver, &ui_context.uv,           count)
	carve(carver, &ui_context.shape,        count)
	carve(carver, &ui_context.text,         count)
	carve(carver, &ui_context.font,         count)
	carve(carver, &ui_context.text_color,   count)
	carve(carver, &ui_context.text_align,   count)
	carve(carver, &ui_context.icon,         count)
	carve(carver, &ui_context.icon_color,   count)
	carve(carver, &ui_context.custom,       count)
	carve(carver, &ui_context.desired,      count)
	carve(carver, &ui_context.extent,       count)
	carve(carver, &ui_context.rect,         count)
	carve(carver, &ui_context.clip,         count)
	carve(carver, &ui_context.scroll_max,   count)
	carve(carver, &ui_context.draw_order,   count)
	carve(carver, &ui_context.draw_rank,    count)
	carve(carver, &ui_context.text_buffer,  int(config.text_capacity))
	carve(carver, &ui_context.draw_cmds,    int(config.draw_capacity))
	carve(carver, &ui_context.custom_cmds,  int(config.custom_capacity))

	interaction_state := &ui_context.interaction
	carve(carver, &interaction_state.hit_ids,    count)
	carve(carver, &interaction_state.hit_rects,  count)
	carve(carver, &interaction_state.hit_kind,   count)
	carve(carver, &interaction_state.hit_layer,  count)
	carve(carver, &interaction_state.hit_root,   count)
	carve(carver, &interaction_state.hit_ratio,  count)

	state_capacity := ui_state_capacity(config)

	for &table in ui_context.tables {
		carve(carver, &table.ids,        state_capacity)
		carve(carver, &table.rect,       state_capacity)
		carve(carver, &table.scroll,     state_capacity)
		carve(carver, &table.flags,      state_capacity)
		carve(carver, &table.last_frame, state_capacity)
		table.mask = u32(state_capacity - 1)
	}
}

// Bytes required for `config`: the host allocates this block itself.
ui_required_memory :: proc "contextless" (config: Ui_Config) -> int {
	dummy: Ui_Context
	carver := Ui_Carver{}
	ui_carve_all(&dummy, &carver, config)

	return carver.offset + UI_ARRAY_ALIGN // the block itself may be unaligned
}

// Carves the `memory` block into SoA arrays (64-byte aligned). No allocation
// afterwards. `fonts` may be nil (no text) and can be set later.
ui_init :: proc "contextless" (ui_context: ^Ui_Context, memory: []byte, config: Ui_Config, fonts: ^Ui_Font_Atlas = nil) -> bool {
	if config.node_capacity <= 0 || config.draw_capacity < 0 || config.text_capacity < 0 || config.custom_capacity < 0 do return false
	if len(memory) < ui_required_memory(config) do return false

	ui_context^ = {}

	base := uintptr(raw_data(memory))
	aligned := (base + UI_ARRAY_ALIGN - 1) & ~uintptr(UI_ARRAY_ALIGN - 1)
	carver := Ui_Carver{base = aligned}
	ui_carve_all(ui_context, &carver, config)
	for &byte in memory do byte = 0 // empty state tables, zeroed arrays

	ui_context.capacity = config.node_capacity
	ui_context.custom_node = UI_NODE_NONE
	ui_context.fonts    = fonts
	ui_context.theme    = UI_THEME_DEFAULT

	return true
}

// Registers style `id` (1 ..< UI_STYLE_MAX).
ui_set_style :: proc "contextless" (ui_context: ^Ui_Context, id: Ui_Style_Id, style: Ui_Style) {
	if id != UI_STYLE_NONE && int(id) < UI_STYLE_MAX do ui_context.styles[id] = style
}

// Node description pre-filled from a style; the caller sets sizing, text, key...
ui_style_desc :: proc "contextless" (ui_context: ^Ui_Context, id: Ui_Style_Id) -> Ui_Node_Desc {
	style := ui_context.styles[id] if int(id) < UI_STYLE_MAX else Ui_Style{}

	return Ui_Node_Desc{
		style = id, color = style.color, border_color = style.border_color, text_color = style.text_color,
		radius = style.radius, border_width = style.border_width, padding = style.padding, spacing = style.spacing,
		font = style.font, text_align = style.text_align,
	}
}

// =============================================================================
// 3. DECLARATION
// =============================================================================

// Starts a frame: processes `input` against the previous layout (hover,
// clicks, capture, wheel) so widgets can query their interaction while
// being declared.
ui_begin_frame :: proc "contextless" (ui_context: ^Ui_Context, viewport: Ui_Rect, input: Ui_Input = {}) {
	ui_context.node_count   = 0
	ui_context.stack_depth  = 0
	ui_context.overflow_depth, ui_context.nodes_dropped = 0, 0
	ui_context.draw_count   = 0
	ui_context.draw_dropped = 0
	ui_context.text_used    = 0
	ui_context.text_dropped = 0
	ui_context.hint_text    = {}
	ui_context.custom_count, ui_context.custom_dropped, ui_context.custom_node = 0, 0, UI_NODE_NONE
	ui_context.interaction.state_dropped = 0
	ui_context.root_rect    = viewport
	ui_process_input(ui_context, input)
}

// Opens a node; nodes declared afterwards become its children until
// ui_end_node. When the node pool or the parent stack is full it returns
// the overflow sink instead (see Ui_Context.overflow_depth): the node is
// dropped, but callers and widgets keep working and begin / end stay paired.
ui_begin_node :: proc "contextless" (ui_context: ^Ui_Context, desc: Ui_Node_Desc) -> Ui_Node {
	if ui_context.overflow_depth > 0 || ui_context.node_count >= ui_context.capacity || int(ui_context.stack_depth) >= len(ui_context.parent_stack) {
		return ui_overflow_begin(ui_context)
	}

	node := Ui_Node(ui_context.node_count)

	ui_context.node_count += 1

	enclosing := ui_context.stack_depth > 0 ? ui_context.parent_stack[ui_context.stack_depth - 1] : UI_NODE_NONE
	// Popups and windows are detached roots (own layout, own draw / hit
	// order) whose identity still derives from where they are declared.
	detached := desc.flags & {.Popup, .Window} != {}
	parent := enclosing if !detached else UI_NODE_NONE
	ui_context.parent[node]       = parent
	ui_context.first_child[node]  = UI_NODE_NONE
	ui_context.last_child[node]   = UI_NODE_NONE
	ui_context.next_sibling[node] = UI_NODE_NONE
	ui_context.child_count[node]  = 0
	ui_context.axis[node]         = desc.axis
	ui_context.size_mode[node]    = desc.size_mode
	ui_context.size[node]         = desc.size
	ui_context.padding[node]      = desc.padding
	ui_context.spacing[node]      = desc.spacing
	ui_context.flags[node]        = desc.flags + ({.Clip_Children} if .Scroll_Y in desc.flags else {})
	ui_context.weight[node]       = desc.weight if desc.weight > 0 else 1
	ui_context.offset[node]       = desc.offset

	switch {
	case .Popup in desc.flags:     ui_context.order[node] = ui_order_key(UI_LAYER_POPUP, desc.z)
	case .Window in desc.flags:    ui_context.order[node] = ui_order_key(UI_LAYER_WINDOW, desc.z)
	case enclosing != UI_NODE_NONE: ui_context.order[node] = ui_context.order[enclosing]
	case:                          ui_context.order[node] = ui_order_key(UI_LAYER_MAIN, desc.z)
	}

	ui_context.root[node]         = ui_context.root[parent] if parent != UI_NODE_NONE else node
	ui_context.shape[node]        = desc.shape
	ui_context.style[node]        = desc.style if int(desc.style) < UI_STYLE_MAX else UI_STYLE_NONE
	ui_context.color[node]        = desc.color
	ui_context.border_color[node] = desc.border_color
	ui_context.radius[node]       = desc.radius
	ui_context.border_width[node] = desc.border_width
	ui_context.texture[node]      = desc.texture
	ui_context.uv[node]           = desc.uv if desc.uv != {} else UI_UV_FULL
	ui_context.font[node]         = desc.font if int(desc.font) < UI_FONT_MAX else 0 // indexes fixed per-font tables
	ui_context.text_color[node]   = desc.text_color
	ui_context.text_align[node]   = desc.text_align
	ui_context.icon[node]         = desc.icon
	ui_context.icon_color[node]   = desc.icon_color
	ui_context.custom[node]       = {}
	ui_context.text[node]         = ui_copy_text(ui_context, desc.text)
	ui_context.content[node]      = ui_node_content(ui_context, node)

	// Identity: key, or the ordinal among siblings, chained to the parent.
	ordinal: i32 = 0
	seed := UI_ID_SEED

	if enclosing != UI_NODE_NONE {
		ordinal = ui_context.child_count[enclosing]
		ui_context.child_count[enclosing] += 1
		seed = ui_context.id[enclosing]
	}

	discriminator := desc.key_index if len(desc.key) > 0 else u64(ordinal) << 32 | desc.key_index
	ui_context.id[node] = ui_hash_id(seed, desc.key, discriminator)

	// State slot for nodes that interact or were given a key explicitly.
	ui_context.slot[node] = -1

	if len(desc.key) > 0 || desc.flags & {.Clickable, .Scroll_Y} != {} {
		state := ui_state(ui_context)
		slot, inserted := ui_state_find_or_insert(state, ui_context.id[node])

		if slot >= 0 {
			if inserted {
				state.rect[slot], state.scroll[slot] = {}, {}
				state.flags[slot] = {.Open} if .Default_Open in desc.flags else {}
			}

			state.last_frame[slot] = ui_context.interaction.frame
		} else {
			ui_context.interaction.state_dropped += 1
		}

		ui_context.slot[node] = slot
	}

	if parent != UI_NODE_NONE {
		if ui_context.last_child[parent] == UI_NODE_NONE {
			ui_context.first_child[parent] = node
		} else {
			ui_context.next_sibling[ui_context.last_child[parent]] = node
		}

		ui_context.last_child[parent] = node
	}

	ui_context.parent_stack[ui_context.stack_depth] = node
	ui_context.stack_depth += 1

	return node
}

ui_end_node :: proc "contextless" (ui_context: ^Ui_Context) {
	if ui_context.overflow_depth > 0 {
		ui_context.overflow_depth -= 1
		return
	}

	if ui_context.stack_depth > 0 do ui_context.stack_depth -= 1
}

// The sink: a node index past node_count, so every pass (layout, draw,
// hit test, interaction, state) ignores it. Reset to a neutral, unlinked
// leaf on each use; widgets may overwrite its fields, nothing reads them.
@(private = "file")
ui_overflow_begin :: proc "contextless" (ui_context: ^Ui_Context) -> Ui_Node {
	sink := Ui_Node(ui_context.capacity)

	ui_context.parent[sink]       = UI_NODE_NONE
	ui_context.first_child[sink]  = UI_NODE_NONE
	ui_context.last_child[sink]   = UI_NODE_NONE
	ui_context.next_sibling[sink] = UI_NODE_NONE
	ui_context.child_count[sink]  = 0
	ui_context.slot[sink]         = -1
	ui_context.root[sink]         = sink

	ui_context.overflow_depth += 1
	ui_context.nodes_dropped += 1

	return sink
}

// Reopens a node declared earlier this frame: nodes declared until the
// matching ui_end_node are appended to its children (a docking layout
// declares its content areas first, the host fills them afterwards).
// Children keep larger indices than their parent, so the passes still hold.
ui_push_parent :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> bool {
	if node == UI_NODE_NONE || node >= Ui_Node(ui_context.node_count) || int(ui_context.stack_depth) >= len(ui_context.parent_stack) do return false

	ui_context.parent_stack[ui_context.stack_depth] = node
	ui_context.stack_depth += 1

	return true
}

// Declares a node without children.
ui_leaf :: #force_inline proc "contextless" (ui_context: ^Ui_Context, desc: Ui_Node_Desc) -> Ui_Node {
	node := ui_begin_node(ui_context, desc)

	ui_end_node(ui_context)

	return node
}

// Sets / replaces the text of a node declared this frame (widgets decide
// their text after querying their interaction).
ui_set_node_text :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node, text: string) {
	if node == UI_NODE_NONE do return

	ui_context.text[node] = ui_copy_text(ui_context, text)
	ui_context.content[node] = ui_node_content(ui_context, node)
}

// Content size of a node's icon + gap + text (one line).
@(private)
ui_node_content :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> (content: [2]f32) {
	has_text := ui_context.text[node].len > 0

	if has_text {
		content = {ui_text_width(ui_context.fonts, ui_context.font[node], ui_node_text(ui_context, node)), ui_font_line_height(ui_context.fonts, ui_context.font[node])}
	}

	size := Ui_Icon_Size.Large if .Icon_Large in ui_context.flags[node] else .Small

	if _, ok := ui_icon_quad(ui_context.fonts, ui_context.icon[node], size); ok {
		content.x += ui_context.fonts.icon_advance[size][ui_context.icon[node] - 1] + (UI_ICON_GAP if has_text else 0)
		content.y = max(content.y, ui_context.fonts.icon_sizes[size])
	}

	return
}

// Text of a node (view into the frame text buffer, valid until the next frame).
ui_node_text :: #force_inline proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> string {
	span := ui_context.text[node]

	return string(ui_context.text_buffer[span.offset:][:span.len])
}

UI_TOOLTIP_DELAY :: 0.5 // seconds of steady hover before a hint shows

// Hint shown next to the cursor once `node` has been hovered for
// UI_TOOLTIP_DELAY (not while a node holds the mouse). Call after declaring
// the node; icon-only buttons should always have one.
ui_tooltip :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node, text: string) {
	if len(text) == 0 || node < 0 || i32(node) >= ui_context.node_count do return

	interaction_state := &ui_context.interaction
	if ui_context.id[node] != interaction_state.hover_id || interaction_state.active_id != UI_ID_NONE do return
	if interaction_state.input.time - interaction_state.hover_since < UI_TOOLTIP_DELAY do return

	ui_context.hint_text = ui_copy_text(ui_context, text)
}

// Copies `text` into the frame text buffer; truncated at a UTF-8 boundary when full.
@(private = "file")
ui_copy_text :: proc "contextless" (ui_context: ^Ui_Context, text: string) -> Ui_Text_Span {
	if len(text) == 0 do return {}

	free_bytes := len(ui_context.text_buffer) - int(ui_context.text_used)
	count := min(len(text), free_bytes)
	for count > 0 && count < len(text) && (text[count] & 0xC0) == 0x80 do count -= 1 // never split a code point

	if count < len(text) do ui_context.text_dropped += i32(len(text) - count)
	if count == 0 do return {}

	span := Ui_Text_Span{ui_context.text_used, u32(count)}

	copy(ui_context.text_buffer[ui_context.text_used:], text[:count])
	ui_context.text_used += u32(count)

	return span
}

// =============================================================================
// 4. LAYOUT
// =============================================================================

// Layout = measure, arrange, then publish rects to the state table and the
// hit list used by the next frame's input.
ui_layout_system :: proc "contextless" (ui_context: ^Ui_Context) {
	ui_measure_pass(ui_context)
	ui_arrange_pass(ui_context)
	ui_sort_draw_order(ui_context)
	ui_publish_layout(ui_context)
}

// Bottom-up desired sizes. Children always have larger indices than their
// parent (declaration order), so a reverse linear walk sees every child
// before its parent: no recursion, no stack.
// Desired size per axis: Fixed = size; Fit / Fill = content + padding, where
// content is the node's text, or its children (sum along the main axis plus
// gaps, max across).
@(private = "file")
ui_measure_pass :: proc "contextless" (ui_context: ^Ui_Context) {
	for i := ui_context.node_count - 1; i >= 0; i -= 1 {
		node := Ui_Node(i)
		content := ui_context.content[node]

		if first := ui_context.first_child[node]; first != UI_NODE_NONE {
			main := ui_context.axis[node] == .Horizontal ? 0 : 1
			sum, cross, flow := f32(0), f32(0), 0

			for child := first; child != UI_NODE_NONE; child = ui_context.next_sibling[child] {
				if .Floating in ui_context.flags[child] do continue // takes no layout space

				desired := ui_context.desired[child]
				sum  += desired[main]
				cross = max(cross, desired[1 - main])
				flow += 1
			}

			sum += ui_context.spacing[node] * f32(max(flow - 1, 0))

			child_content: [2]f32
			child_content[main], child_content[1 - main] = sum, cross
			content = {max(content.x, child_content.x), max(content.y, child_content.y)}
		}

		ui_context.extent[node] = content

		pad := 2 * ui_context.padding[node]

		for axis in 0 ..< 2 {
			ui_context.desired[node][axis] = ui_context.size[node][axis] if ui_context.size_mode[node][axis] == .Fixed else content[axis] + pad
		}
	}
}

// Top-down arrange. Nodes are created parent-before-child, so a linear walk
// 0..node_count places a parent's rect before its children's.
@(private = "file")
ui_arrange_pass :: proc "contextless" (ui_context: ^Ui_Context) {
	for i in 0 ..< ui_context.node_count {
		node := Ui_Node(i)

		if ui_context.parent[node] == UI_NODE_NONE {
			rect := ui_context.root_rect
			if ui_context.flags[node] & {.Popup, .Window} != {} do rect.x, rect.y = ui_context.offset[node].x, ui_context.offset[node].y
			if ui_context.size_mode[node][0] != .Fill do rect.w = ui_context.desired[node][0]
			if ui_context.size_mode[node][1] != .Fill do rect.h = ui_context.desired[node][1]

			ui_context.rect[node] = rect
			ui_context.clip[node] = UI_CLIP_NONE
		}

		ui_arrange_children(ui_context, node)
	}
}

@(private = "file")
ui_arrange_children :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) {
	ui_context.scroll_max[node] = 0

	first := ui_context.first_child[node]
	if first == UI_NODE_NONE do return

	pad   := ui_context.padding[node]
	gap   := ui_context.spacing[node]
	inner := ui_context.rect[node]
	inner.x += pad; inner.y += pad
	inner.w = max(inner.w - 2 * pad, 0)
	inner.h = max(inner.h - 2 * pad, 0)

	// Children inherit this node's clip, narrowed to its rect when it clips.
	child_clip := ui_context.clip[node]
	if .Clip_Children in ui_context.flags[node] do child_clip = ui_rect_intersect(child_clip, ui_context.rect[node])

	// Vertical scrolling: clamp the stored offset to the overflow, reserve
	// the scrollbar's width so it never covers the content.
	scroll := f32(0)

	if .Scroll_Y in ui_context.flags[node] && ui_context.slot[node] >= 0 {
		overflow := max(ui_context.extent[node].y - inner.h, 0)
		ui_context.scroll_max[node] = overflow

		state := ui_state(ui_context)
		scroll_offset := &state.scroll[ui_context.slot[node]]
		at_end := &state.flags[ui_context.slot[node]]
		if .Scroll_Stick_End in ui_context.flags[node] && .At_End in at_end^ do scroll_offset.y = overflow

		scroll_offset.y = clamp(scroll_offset.y, 0, overflow)
		if scroll_offset.y >= overflow - 0.5 do at_end^ += {.At_End}
		else do at_end^ -= {.At_End}
		scroll = f32(int(scroll_offset.y)) // whole pixels: crisp text while scrolling

		if overflow > 0 do inner.w = max(inner.w - UI_SCROLLBAR_WIDTH - 2, 0)
	}

	main := ui_context.axis[node] == .Horizontal ? 0 : 1
	main_avail := main == 0 ? inner.w : inner.h

	// Space taken by Fixed / Fit children, total weight of Fill children.
	taken_total  := f32(0)
	fill_weight  := f32(0)
	flow_count   := 0
	last_fill    := UI_NODE_NONE

	for child := first; child != UI_NODE_NONE; child = ui_context.next_sibling[child] {
		if .Floating in ui_context.flags[child] do continue

		flow_count += 1

		if ui_context.size_mode[child][main] == .Fill {
			fill_weight += ui_context.weight[child]
			last_fill = child
		} else {
			taken_total += ui_context.desired[child][main]
		}
	}

	gaps := gap * f32(max(flow_count - 1, 0))
	fill_space := max(main_avail - taken_total - gaps, 0)
	// Fill sizes are whole pixels; the last Fill child takes the remainder,
	// so weighted splits never leave a sub-pixel seam.
	fill_scale := fill_space / fill_weight if fill_weight > 0 else 0
	fill_left  := fill_space

	cursor := main == 0 ? inner.x : inner.y - scroll
	cross_full := main == 0 ? inner.h : inner.w

	for child := first; child != UI_NODE_NONE; child = ui_context.next_sibling[child] {
		if .Floating in ui_context.flags[child] {
			// Overlay child: parent's padded origin + offset, Fill = inner size.
			width := inner.w if ui_context.size_mode[child][0] == .Fill else ui_context.desired[child][0]
			height := inner.h if ui_context.size_mode[child][1] == .Fill else ui_context.desired[child][1]
			ui_context.rect[child] = Ui_Rect{inner.x + ui_context.offset[child].x, inner.y + ui_context.offset[child].y - scroll, width, height}
			ui_context.clip[child] = child_clip
			continue
		}

		main_size := ui_context.desired[child][main]

		if ui_context.size_mode[child][main] == .Fill {
			main_size = fill_left if child == last_fill else min(f32(int(ui_context.weight[child] * fill_scale)), fill_left)
			fill_left -= main_size
		}

		cross_size := ui_context.size_mode[child][1 - main] == .Fill ? cross_full : ui_context.desired[child][1 - main]

		if main == 0 {
			ui_context.rect[child] = Ui_Rect{cursor, inner.y, main_size, cross_size}
		} else {
			ui_context.rect[child] = Ui_Rect{inner.x, cursor, cross_size, main_size}
		}

		ui_context.clip[child] = child_clip
		cursor += main_size + gap
	}
}

// Stores this frame's rects in the state table and rebuilds the hit list
// (clickables and scroll containers, visible rect only, draw order).
@(private = "file")
ui_publish_layout :: proc "contextless" (ui_context: ^Ui_Context) {
	state := ui_state(ui_context)
	interaction_state := &ui_context.interaction
	interaction_state.hit_count = 0

	for i in 0 ..< ui_context.node_count {
		if slot := ui_context.slot[i]; slot >= 0 do state.rect[slot] = ui_context.rect[i]
	}

	// Hit list in draw order. Window / popup roots with state block the
	// cursor over their whole rect (nothing behind them is hovered).
	for i in ui_context.draw_order[:ui_context.node_count] {
		if ui_context.slot[i] < 0 do continue

		kind: Ui_Hit_Kind

		switch {
		case .Clickable in ui_context.flags[i]: kind = .Click
		case .Scroll_Y in ui_context.flags[i]:  kind = .Scroll
		case ui_context.parent[i] == UI_NODE_NONE && ui_context.flags[i] & {.Popup, .Window} != {}: kind = .Block
		case: continue
		}

		rect := ui_context.rect[i]
		if .Hit_Expand in ui_context.flags[i] do rect = {rect.x - UI_HIT_EXPAND, rect.y - UI_HIT_EXPAND, rect.w + 2 * UI_HIT_EXPAND, rect.h + 2 * UI_HIT_EXPAND}

		visible := ui_rect_intersect(rect, ui_context.clip[i])
		if visible.w <= 0 || visible.h <= 0 do continue

		interaction_state.hit_ids[interaction_state.hit_count]   = ui_context.id[i]
		interaction_state.hit_rects[interaction_state.hit_count] = visible
		interaction_state.hit_kind[interaction_state.hit_count]  = kind
		interaction_state.hit_layer[interaction_state.hit_count] = u8(ui_context.order[i] >> 12)
		interaction_state.hit_root[interaction_state.hit_count]  = ui_context.id[ui_context.root[i]]
		interaction_state.hit_ratio[interaction_state.hit_count] = 0
		interaction_state.hit_count += 1

		// Scrollbar thumb: grabbed to drag the container's scroll offset.
		if kind == .Scroll && ui_context.scroll_max[i] > 0 && int(interaction_state.hit_count) < len(interaction_state.hit_ids) {
			thumb, ratio := ui_scrollbar_thumb(ui_context, Ui_Node(i))
			thumb.x -= UI_SCROLLBAR_GRAB // wider than the drawn thumb: easier to grab
			thumb.w += UI_SCROLLBAR_GRAB
			thumb = ui_rect_intersect(thumb, ui_context.clip[i])
			if thumb.w <= 0 || thumb.h <= 0 do continue

			interaction_state.hit_ids[interaction_state.hit_count]   = ui_context.id[i]
			interaction_state.hit_rects[interaction_state.hit_count] = thumb
			interaction_state.hit_kind[interaction_state.hit_count]  = .Scrollbar
			interaction_state.hit_layer[interaction_state.hit_count] = u8(ui_context.order[i] >> 12)
			interaction_state.hit_root[interaction_state.hit_count]  = ui_context.id[ui_context.root[i]]
			interaction_state.hit_ratio[interaction_state.hit_count] = ratio
			interaction_state.hit_count += 1
		}
	}
}

// Stable counting sort of the nodes by the rank of their order key: the
// distinct root keys (a handful: main tree, each window, popups) are sorted
// into a small table, every node is ranked by binary search, then one count
// pass + one placement pass. O(n log k), no allocation.
@(private = "file")
ui_sort_draw_order :: proc "contextless" (ui_context: ^Ui_Context) {
	count := int(ui_context.node_count)
	keys: [UI_ORDER_MAX]u16
	key_count := 0

	for i in 0 ..< count {
		if ui_context.parent[i] != UI_NODE_NONE do continue

		k := ui_context.order[i]
		j := key_count
		for j > 0 && keys[j - 1] > k do j -= 1

		if j > 0 && keys[j - 1] == k do continue
		if key_count == UI_ORDER_MAX do continue // saturated: shares a lower rank

		copy(keys[j + 1:key_count + 1], keys[j:key_count])
		keys[j] = k
		key_count += 1
	}

	counts: [UI_ORDER_MAX + 1]i32

	for i in 0 ..< count {
		k := ui_context.order[i]
		lo, hi := 0, key_count // rank = number of keys <= k, minus one

		for lo < hi {
			mid := (lo + hi) / 2
			if keys[mid] <= k do lo = mid + 1
			else do hi = mid
		}

		rank := u8(max(lo - 1, 0))
		ui_context.draw_rank[i] = rank
		counts[rank + 1] += 1
	}

	for key in 1 ..= key_count do counts[key] += counts[key - 1]

	for i in 0 ..< count {
		key := ui_context.draw_rank[i]
		ui_context.draw_order[counts[key]] = Ui_Node(i)
		counts[key] += 1
	}
}

// [0, 1] UVs -> unorm16 (1/65535 texel precision on a 64K atlas: exact enough).
ui_uv_unorm16 :: #force_inline proc "contextless" (uv: [4]f32) -> [4]u16 {
	scaled := uv * 65535 + 0.5

	return {u16(clamp(scaled[0], 0, 65535)), u16(clamp(scaled[1], 0, 65535)), u16(clamp(scaled[2], 0, 65535)), u16(clamp(scaled[3], 0, 65535))}
}

ui_rect_intersect :: #force_inline proc "contextless" (a, b: Ui_Rect) -> Ui_Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)

	return Ui_Rect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

// =============================================================================
// 5. DRAW LIST
// =============================================================================

// Appends one draw command; dropped (and counted) when the list is full,
// skipped when it is entirely clipped.
ui_push_draw_cmd :: #force_inline proc "contextless" (ui_context: ^Ui_Context, cmd: Ui_Draw_Cmd) {
	rect, custom := cmd.rect, cmd.clip
	if rect.x >= custom.x + custom.w || rect.y >= custom.y + custom.h || rect.x + rect.w <= custom.x || rect.y + rect.h <= custom.y do return

	if int(ui_context.draw_count) >= len(ui_context.draw_cmds) {
		ui_context.draw_dropped += 1
		return
	}

	ui_context.draw_cmds[ui_context.draw_count] = cmd
	ui_context.draw_count += 1
}

// Emits draw commands in draw order (roots by order key, then declaration
// order: parents below children): the
// node's background / border / image, its scrollbar, then its text glyphs.
// Nodes with nothing visible are pure layout containers and emit nothing.
// Background color follows the interaction state through the node's style.
ui_build_draw_commands_system :: proc "contextless" (ui_context: ^Ui_Context) -> []Ui_Draw_Cmd {
	ui_context.draw_count = 0
	ui_context.draw_dropped = ui_context.custom_dropped

	hover_id, active_id := ui_context.interaction.hover_id, ui_context.interaction.active_id

	ui_context.tip_node, ui_context.block_rank = UI_NODE_NONE, -1

	mouse := ui_context.interaction.input.mouse_pos

	for node in ui_context.draw_order[:ui_context.node_count] {
		i := node

		if ui_context.parent[i] == UI_NODE_NONE && ui_context.flags[i] & {.Popup, .Window} != {} && ui_contains(ui_context.rect[i], mouse) {
			ui_context.block_rank = max(ui_context.block_rank, i32(ui_context.draw_rank[i]))
		}

		color := ui_context.color[i]

		if style_id := ui_context.style[i]; style_id != UI_STYLE_NONE {
			style := &ui_context.styles[style_id]
			hover := style.hover_color if style.hover_color.a > 0 else color

			if ui_context.id[i] == active_id {
				color = style.active_color if style.active_color.a > 0 else hover
			} else if ui_context.id[i] == hover_id {
				color = hover
			}
		}

		// Floating surfaces (menus, popups, windows, toasts) cast a soft shadow
		// so they read as layers above the docked panels.
		if ui_context.parent[i] == UI_NODE_NONE && ui_context.flags[i] & {.Popup, .Window} != {} {
			ui_emit_shadow(ui_context, ui_context.rect[i], ui_context.radius[i])
		}

		textured := ui_context.texture[i] != UI_TEXTURE_NONE
		bordered := ui_context.border_width[i] > 0 && ui_context.border_color[i].a > 0

		if color.a > 0 || bordered {
			ui_push_draw_cmd(ui_context, Ui_Draw_Cmd{
				rect         = ui_context.rect[i],
				uv           = ui_uv_unorm16(ui_context.uv[i]),
				clip         = ui_context.clip[i],
				color        = color,
				border_color = ui_context.border_color[i],
				radius       = ui_context.radius[i],
				border_width = ui_context.border_width[i] if bordered else 0,
				texture      = ui_context.texture[i],
				kind         = .Image if textured else .Rect,
				shape        = ui_context.shape[i],
			})
		}

		if ui_context.custom[i].len > 0 do ui_emit_custom(ui_context, node)
		if ui_context.scroll_max[i] > 0 do ui_emit_scrollbar(ui_context, node)
		if (ui_context.text[i].len > 0 && ui_context.text_color[i].a > 0) || ui_context.icon[i] != 0 do ui_emit_text(ui_context, node)
	}

	if ui_context.hint_text.len > 0 && ui_context.fonts != nil {
		hint := string(ui_context.text_buffer[ui_context.hint_text.offset:][:ui_context.hint_text.len])
		ui_emit_tooltip(ui_context, ui_context.theme.font, hint, mouse)
	} else if ui_context.tip_node != UI_NODE_NONE && i32(ui_context.tip_rank) >= ui_context.block_rank {
		tip_node := ui_context.tip_node
		ui_emit_tooltip(ui_context, ui_context.font[tip_node], ui_node_text(ui_context, tip_node), mouse)
	}

	return ui_context.draw_cmds[:ui_context.draw_count]
}

// Drop shadow under `rect`, offset down by theme.shadow_offset and spread by
// theme.shadow_blur on every side (none when the blur or the color is zero).
@(private = "file")
ui_emit_shadow :: proc "contextless" (ui_context: ^Ui_Context, rect: Ui_Rect, radius: f32) {
	theme := &ui_context.theme
	blur := theme.shadow_blur
	if blur <= 0 || theme.shadow.a == 0 do return

	spread := Ui_Rect{rect.x - blur, rect.y - blur + theme.shadow_offset, rect.w + blur * 2, rect.h + blur * 2}
	ui_push_draw_cmd(ui_context, Ui_Draw_Cmd{rect = spread, clip = UI_CLIP_NONE, color = theme.shadow, radius = radius,
									  border_width = blur, kind = .Rect, shape = .Shadow})
}

// The node's custom range, moved to its rect and clipped to it.
@(private = "file")
ui_emit_custom :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) {
	rect := ui_context.rect[node]
	clip := ui_rect_intersect(ui_context.clip[node], rect)
	span := ui_context.custom[node]

	for cmd in ui_context.custom_cmds[span.offset:][:span.len] {
		custom := cmd
		custom.rect.x += rect.x
		custom.rect.y += rect.y
		custom.clip = clip
		ui_push_draw_cmd(ui_context, custom)
	}
}

// `text` (a widget hint or the full text of a truncated node) in a small box
// next to the cursor, on top of everything (drawn last, unclipped, kept
// inside the viewport).
@(private = "file")
ui_emit_tooltip :: proc "contextless" (ui_context: ^Ui_Context, font: Ui_Font, text: string, mouse: [2]f32) {
	atlas := ui_context.fonts
	theme := &ui_context.theme
	metrics := atlas.metrics[font]
	box := Ui_Rect{0, 0, ui_text_width(atlas, font, text) + 12, metrics.line_height + 8}
	viewport := ui_context.root_rect
	box.x = max(viewport.x, min(mouse.x + 14, viewport.x + viewport.w - box.w))
	box.y = max(viewport.y, min(mouse.y + 20, viewport.y + viewport.h - box.h))
	ui_emit_shadow(ui_context, box, theme.radius)
	ui_push_draw_cmd(ui_context, Ui_Draw_Cmd{rect = box, clip = UI_CLIP_NONE, color = theme.popup, border_color = theme.popup_border,
									  border_width = 1, radius = theme.radius, kind = .Rect})

	baseline := f32(int(box.y + (box.h - metrics.line_height) * 0.5 + metrics.ascent + 0.5))
	ui_emit_glyphs(ui_context, font, text, box.x + 6, baseline, theme.text, UI_CLIP_NONE, -1)
}

// Glyph commands of `text` from `pen_x`; stops before the glyph that would
// cross `limit_x` (< 0 = no limit). Returns the final pen position.
@(private = "file")
ui_emit_glyphs :: proc "contextless" (ui_context: ^Ui_Context, font: Ui_Font, text: string, pen_x, baseline: f32, color: Ui_Color,
                                      clip: Ui_Rect, limit_x: f32) -> f32 {
	atlas := ui_context.fonts
	advance := &atlas.advance[font]
	quads := &atlas.quads[font]
	pen := pen_x

	for character in text {
		glyph := ui_glyph_slot(character)
		if limit_x >= 0 && pen + advance[glyph] > limit_x do break

		quad := quads[glyph]

		if quad.x1 > quad.x0 {
			ui_push_draw_cmd(ui_context, Ui_Draw_Cmd{
				rect    = {pen + quad.x0, baseline + quad.y0, quad.x1 - quad.x0, quad.y1 - quad.y0},
				uv      = quad.uv,
				clip    = clip,
				color   = color,
				texture = atlas.texture,
				kind    = .Glyph,
			})
		}

		pen += advance[glyph]
	}

	return pen
}

UI_SCROLLBAR_COLOR :: Ui_Color{255, 255, 255, 40}

// Thumb rect and the scroll pixels per thumb pixel (drag ratio).
@(private = "file")
ui_scrollbar_thumb :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) -> (rect: Ui_Rect, ratio: f32) {
	node_rect      := ui_context.rect[node]
	pad    := ui_context.padding[node]
	track  := max(node_rect.h - 2 * pad, 1)
	total  := track + ui_context.scroll_max[node]
	thumb  := max(track * track / total, 16)
	travel := max(track - thumb, 1)
	offset := ui_state(ui_context).scroll[ui_context.slot[node]].y / ui_context.scroll_max[node] * travel

	return {node_rect.x + node_rect.w - pad - UI_SCROLLBAR_WIDTH, node_rect.y + pad + offset, UI_SCROLLBAR_WIDTH, thumb}, ui_context.scroll_max[node] / travel
}

// Thumb only (no track): proportional to the visible fraction.
@(private = "file")
ui_emit_scrollbar :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) {
	thumb, _ := ui_scrollbar_thumb(ui_context, node)

	ui_push_draw_cmd(ui_context, Ui_Draw_Cmd{
		rect   = thumb,
		clip   = ui_context.clip[node],
		color  = UI_SCROLLBAR_COLOR,
		radius = UI_SCROLLBAR_WIDTH / 2,
		kind   = .Rect,
	})
}

// One Glyph command per visible glyph, clipped to the node's own rect (text
// never spills out of its widget). Baseline snapped to whole pixels; the
// pen advances in sub-pixel steps (2x horizontal oversampling).
@(private = "file")
ui_emit_text :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) {
	atlas := ui_context.fonts
	if atlas == nil do return

	font := ui_context.font[node]
	has_text := ui_context.text[node].len > 0 && i32(font) < atlas.font_count
	icon_size := Ui_Icon_Size.Large if .Icon_Large in ui_context.flags[node] else .Small
	icon_quad, has_icon := ui_icon_quad(atlas, ui_context.icon[node], icon_size)
	if !has_text && !has_icon do return

	pad   := ui_context.padding[node]
	rect     := ui_context.rect[node]
	inner := Ui_Rect{rect.x + pad, rect.y + pad, max(rect.w - 2 * pad, 0), max(rect.h - 2 * pad, 0)}
	width := ui_context.content[node].x // icon + gap + text: aligned as one group

	pen_x := inner.x

	switch ui_context.text_align[node] {
	case .Start:
	case .Center: pen_x += (inner.w - width) * 0.5
	case .End:    pen_x += inner.w - width
	}

	clip := ui_rect_intersect(ui_context.clip[node], rect)
	if clip.w <= 0 || clip.h <= 0 do return // scrolled out: skip every glyph
	// Ellipsis: text wider than the node starts at the left edge and ends with an ellipsis.
	truncated := false

	if has_text && .Ellipsis in ui_context.flags[node] && width > inner.w + 0.5 {
		truncated = true
		pen_x = inner.x

		if ui_contains(clip, ui_context.interaction.input.mouse_pos) {
			ui_context.tip_node, ui_context.tip_rank = node, ui_context.draw_rank[node]
		}
	}

	pen_x = f32(int(pen_x + 0.5))

	if has_icon {
		icon := ui_context.icon[node]
		icon_color := ui_context.icon_color[node] if ui_context.icon_color[node].a > 0 else ui_context.text_color[node]
		cell_y := f32(int(inner.y + (inner.h - atlas.icon_sizes[icon_size]) * 0.5 + 0.5))

		if icon_color.a > 0 && icon_quad.x1 > icon_quad.x0 {
			ui_push_draw_cmd(ui_context, Ui_Draw_Cmd{
				rect    = {pen_x + icon_quad.x0, cell_y + icon_quad.y0, icon_quad.x1 - icon_quad.x0, icon_quad.y1 - icon_quad.y0},
				uv      = icon_quad.uv,
				clip    = clip,
				color   = icon_color,
				texture = atlas.texture,
				kind    = .Glyph,
			})
		}

		pen_x += atlas.icon_advance[icon_size][icon - 1] + (UI_ICON_GAP if has_text else 0)
	}

	if !has_text || ui_context.text_color[node].a == 0 do return

	metrics        := atlas.metrics[font]
	baseline := f32(int(inner.y + (inner.h - metrics.line_height) * 0.5 + metrics.ascent + 0.5))
	color    := ui_context.text_color[node]
	advance  := &atlas.advance[font]

	if truncated {
		ellipsis_width := advance[ui_glyph_slot(0x2026)]
		end := ui_emit_glyphs(ui_context, font, ui_node_text(ui_context, node), pen_x, baseline, color, clip, inner.x + inner.w - ellipsis_width)
		ui_emit_glyphs(ui_context, font, UI_ELLIPSIS, end, baseline, color, clip, -1)
		return
	}

	ui_emit_glyphs(ui_context, font, ui_node_text(ui_context, node), pen_x, baseline, color, clip, -1)
}

// =============================================================================
// 6. CUSTOM DRAW RANGES
// =============================================================================
// Commands a widget draws itself inside one node (graph canvas wires, grids):
// recorded while declaring in node-local pixels (origin = the node's
// top-left), placed and clipped to the node's rect when the draw list is
// built, after its background and before its text. One range per node (a
// second begin replaces it); budget = Ui_Config.custom_capacity.

ui_custom_begin :: proc "contextless" (ui_context: ^Ui_Context, node: Ui_Node) {
	if node == UI_NODE_NONE || i32(node) >= ui_context.node_count {
		ui_context.custom_node = UI_NODE_NONE
		return
	}

	ui_context.custom_node = node
	ui_context.custom[node] = {offset = u32(ui_context.custom_count)}
}

// False (and counted in draw_dropped) when the budget is spent or no range is open.
ui_custom_push :: proc "contextless" (ui_context: ^Ui_Context, cmd: Ui_Draw_Cmd) -> bool {
	node := ui_context.custom_node
	if node == UI_NODE_NONE do return false

	if int(ui_context.custom_count) >= len(ui_context.custom_cmds) {
		ui_context.custom_dropped += 1
		return false
	}

	ui_context.custom_cmds[ui_context.custom_count] = cmd
	ui_context.custom_count += 1
	ui_context.custom[node].len += 1

	return true
}

ui_custom_end :: proc "contextless" (ui_context: ^Ui_Context) {
	ui_context.custom_node = UI_NODE_NONE
}

// Antialiased line a -> b (node-local), round caps, as the engine's
// render_push_overlay_segment: the box inflated by thickness / 2 + 1 px, the
// capsule drawn along the matching diagonal (SDF segment, Quilez).
ui_custom_segment :: proc "contextless" (ui_context: ^Ui_Context, segment_start, segment_end: [2]f32, thickness: f32, color: Ui_Color) -> bool {
	width := clamp(thickness, 1, 255)
	pad := width * 0.5 + 1
	lo := [2]f32{min(segment_start.x, segment_end.x), min(segment_start.y, segment_end.y)} - pad
	hi := [2]f32{max(segment_start.x, segment_end.x), max(segment_start.y, segment_end.y)} + pad
	return ui_custom_push(ui_context, Ui_Draw_Cmd{rect = {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}, color = color, border_width = width,
	                                       kind = .Rect, shape = .Segment, flip = (segment_start.x < segment_end.x) != (segment_start.y < segment_end.y)})
}
