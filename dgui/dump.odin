package darkwings_dgui

// Read-only walk of the last laid-out frame (tools: live attach `ui_tree`,
// tests). Valid between a frame's layout and the next ui_begin: nodes,
// rects and text are kept until then. No allocation.

Ui_Dump_Node :: struct {
	node:      Ui_Node,
	depth:     int,
	id:        Ui_Id,
	text:      string, // "" when the node shows no text
	rect:      Ui_Rect,
	clickable: bool,
}

// Return false to skip the node's children.
Ui_Dump_Visit :: #type proc(user: rawptr, entry: Ui_Dump_Node) -> bool

// Visits every root tree depth-first, in declaration order. A node's
// `on_leave` call (when not nil) follows its last descendant.
ui_dump_tree :: proc(ctx: ^Ui_Context, visit: Ui_Dump_Visit, on_leave: Ui_Dump_Visit, user: rawptr) {
	for node in 0 ..< Ui_Node(ctx.node_count) {
		if ctx.parent[node] == UI_NODE_NONE do ui_dump_subtree(ctx, node, 0, visit, on_leave, user)
	}
}

@(private = "file")
ui_dump_subtree :: proc(ctx: ^Ui_Context, node: Ui_Node, depth: int, visit, on_leave: Ui_Dump_Visit, user: rawptr) {
	entry := Ui_Dump_Node{
		node      = node,
		depth     = depth,
		id        = ctx.id[node],
		text      = ui_node_text(ctx, node),
		rect      = ctx.rect[node],
		clickable = .Clickable in ctx.flags[node],
	}

	if visit(user, entry) {
		for child := ctx.first_child[node]; child != UI_NODE_NONE; child = ctx.next_sibling[child] {
			ui_dump_subtree(ctx, child, depth + 1, visit, on_leave, user)
		}
	}

	if on_leave != nil do on_leave(user, entry)
}
