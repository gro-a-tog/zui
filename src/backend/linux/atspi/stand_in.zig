//! A copy of the types that lane a11y-core puts in the core's
//! `src/accessibility.zig`, which a window hands its provider, taken from
//! that lane's branch at commit b669f1c. It stands in for
//! `zui.accessibility` until that lane lands on master, and the provider
//! then imports the core's and this file goes. Only what a provider reads
//! is here: the nodes, the update, the requests, and the tree that applies
//! updates.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;

/// The identity of a node: the key of the element it stands for, of the slot
/// that mounts its view, or of the window. It stays the same for as long as
/// the element is declared in the same place.
pub const Id = enum(u64) { _ };

/// The node of the window, at the root of every tree.
pub const window_id: Id = @fromBackingInt(1);

/// What a node is to a tool that reads the window. A provider maps each to
/// the role its platform names, such as AT-SPI's `ROLE_PUSH_BUTTON`.
pub const Role = enum(u8) {
    /// The window, at the root of the tree. No element has this role.
    window,
    /// A container that means nothing of its own: a mounted view whose slot
    /// declared no role. A provider may leave it out and hand its children
    /// to its parent.
    generic,
    /// Nodes that belong together.
    group,
    /// A text that names nothing around it. Every text a body declares is
    /// one, unless the element around it takes its name from its content.
    label,
    heading,
    paragraph,
    button,
    toggle_button,
    check_box,
    radio_button,
    link,
    image,
    text_input,
    slider,
    progress_bar,
    scroll_area,
    list,
    list_item,
    table,
    row,
    cell,
    tree,
    tree_item,
    tab_list,
    tab,
    tab_panel,
    menu_bar,
    menu,
    menu_item,
    toolbar,
    dialog,
    alert,
    status,
    tooltip,
    separator,

    /// Whether an element of this role that declares no name takes it from
    /// the texts inside it, as ARIA's roles that take their name from
    /// content do. Those texts are then no nodes of their own.
    pub fn namesFromContent(role: Role) bool {
        return switch (role) {
            .button, .toggle_button, .check_box, .radio_button, .link, .heading, .menu_item, .tab, .cell, .row, .tree_item, .tooltip => true,
            else => false,
        };
    }
};

/// A state of a node, as a tool reads it. Whether a node has the focus is no
/// state of its own: `Update.focus` says which node has it.
pub const State = enum {
    /// It can be checked, and `checked` or `mixed` says whether it is.
    checkable,
    checked,
    /// It cannot be used now.
    disabled,
    /// It shows or hides more, and `expanded` says which.
    expandable,
    expanded,
    /// It can take the keyboard's focus. zui knows it from `focusable`.
    focusable,
    /// It is neither checked nor unchecked, as a box that stands for
    /// several of which some are checked.
    mixed,
    /// It can be selected, and `selected` says whether it is.
    selectable,
    selected,
};

/// The states of a node, one bit each, as `Tape.Selectable.States` holds
/// those that selectors read.
pub const States = std.EnumSet(State);

/// What a tool can ask a node to do.
pub const Action = enum {
    /// What a click does. A body hears it from `Ui.wasClicked`. An element
    /// that declared `clickable` takes it.
    click,
    /// Takes the keyboard's focus. An element that declared `focusable`
    /// takes it.
    focus,
};

/// The actions a node takes.
pub const Actions = std.EnumSet(Action);

/// What a body says of an element with `Ui.describe`: what only the body
/// knows. Whether it can be clicked or focused, where it is and what is
/// One node of the tree, whole, as an update hands it over and a `Tree`
/// hands it back.
pub const Node = struct {
    id: Id,
    role: Role,
    /// What a tool reads for it, which is empty when it has none.
    name: []const u8 = "",
    states: States = .empty,
    actions: Actions = .empty,
    /// Its box in logical pixels, in the coordinates of the view it belongs
    /// to: the view whose tape declares the element, or for the node of a
    /// mounted view, the view that mounts it. The scroll containers of that
    /// view have moved it already.
    bounds: geometry.Rect = .{},
    /// Set on the node of the window and on that of a mounted view: where
    /// the view's own coordinates start, in the coordinates of `bounds`.
    /// The nodes under it are in the view's coordinates, down to the next
    /// node that sets one. Null for every other node, whose children share
    /// its coordinates.
    origin: ?geometry.Point = null,
    /// The nodes inside it, in the order a tool walks them, which is the
    /// order the body declared them in.
    children: []const Id = &.{},
};

/// What changed in a window's tree since the last update, as a window
/// pushes it to its provider after a frame. It owns no memory: what it
/// points at is good until the provider's `update` returns, so a provider
/// copies what it keeps, as `Tree.apply` does.
///
/// A node of `nodes` replaces the node with its id, or joins the tree. A
/// node that a node of `nodes` listed among its children before and that no
/// node of `nodes` lists now leaves the tree, with every node under it that
/// no node of `nodes` lists. Every other node stays as it was. This is the
/// rule of AccessKit's `TreeUpdate`. The first update after a tool starts
/// listening holds every node.
pub const Update = struct {
    nodes: []const Node,
    /// The node of the window, which every update names and none removes.
    root: Id = window_id,
    /// The node that has the keyboard's focus, or null when none has, or
    /// when the element that has it is no node.
    focus: ?Id,
};

/// An action that a tool asked of a node, which a provider hands its window.
pub const Request = struct {
    target: Id,
    action: Action,
};

/// What a provider that hears a tool on a thread of its own posts to the
/// window's wake queue after what `isActive` or `hasRequest` answers
/// changed. It names no view, so it runs no body, and it wakes the window's
/// loop, which then asks the window whether it needs a frame.
pub const wake_token: input.Wake.Token = @fromBackingInt(0);

/// The tree a tool reads, as a provider keeps it: the nodes of every update
/// it was handed, applied in order by the rule `Update` states. A provider
/// answers a tool from it, and a test reads it.
///
/// The nodes are rows of one list, found by id through a hash map. A row
/// whose node left keeps its memory for the next node that takes it, as a
/// destroyed view's row does in Window.zig and a freed item does in
/// std/heap/memory_pool.zig, so `apply` allocates only when the tree holds
/// more nodes, or a node a longer name or more children, than before.
pub const Tree = struct {
    rows: std.ArrayList(Row) = .empty,
    /// Rows whose node left. It has room for every row, so that a node can
    /// leave without allocating.
    free: std.ArrayList(u32) = .empty,
    by_id: std.AutoHashMapUnmanaged(Id, u32) = .empty,
    /// The node of the window, once an update named it.
    root: ?Id = null,
    focus: ?Id = null,
    /// The rows that the update under way took from their parents, which
    /// leave unless a node of the update lists them again.
    dropped: std.ArrayList(u32) = .empty,

    const Row = struct {
        id: Id,
        role: Role,
        states: States,
        actions: Actions,
        bounds: geometry.Rect,
        origin: ?geometry.Point,
        /// The row of the node that lists this one, or `no_row`.
        parent: u32,
        name: std.ArrayList(u8),
        children: std.ArrayList(Id),
    };

    const no_row = std.math.maxInt(u32);

    pub const empty: Tree = .{};

    pub fn deinit(tree: *Tree, gpa: Allocator) void {
        for (tree.rows.items) |*row| {
            row.name.deinit(gpa);
            row.children.deinit(gpa);
        }
        tree.rows.deinit(gpa);
        tree.free.deinit(gpa);
        tree.by_id.deinit(gpa);
        tree.dropped.deinit(gpa);
        tree.* = undefined;
    }

    /// Takes every node out, and keeps the memory.
    pub fn clear(tree: *Tree) void {
        tree.by_id.clearRetainingCapacity();
        tree.free.clearRetainingCapacity();
        for (0..tree.rows.items.len) |index| tree.free.appendAssumeCapacity(@intCast(index));
        tree.root = null;
        tree.focus = null;
    }

    /// Applies `update` by the rule `Update` states. When it fails, the tree
    /// is left empty, so the next update must hold every node.
    pub fn apply(tree: *Tree, gpa: Allocator, update: *const Update) Allocator.Error!void {
        errdefer tree.clear();
        tree.dropped.clearRetainingCapacity();
        // Each node takes the place of the one with its id, which lets go of
        // its children for now.
        for (update.nodes) |node| {
            const index = try tree.rowFor(gpa, node.id);
            for (tree.rows.items[index].children.items) |child| {
                const at = tree.by_id.get(child) orelse continue;
                if (tree.rows.items[at].parent != index) continue;
                tree.rows.items[at].parent = no_row;
                try tree.dropped.append(gpa, at);
            }
            const row = &tree.rows.items[index];
            row.role = node.role;
            row.states = node.states;
            row.actions = node.actions;
            row.bounds = node.bounds;
            row.origin = node.origin;
            row.name.clearRetainingCapacity();
            try row.name.appendSlice(gpa, node.name);
            row.children.clearRetainingCapacity();
            try row.children.appendSlice(gpa, node.children);
        }
        // Then every node takes its children back, wherever they were.
        for (update.nodes) |node| {
            const index = tree.by_id.get(node.id).?;
            for (node.children) |child| {
                const at = tree.by_id.get(child) orelse continue;
                tree.rows.items[at].parent = index;
            }
        }
        tree.root = update.root;
        for (tree.dropped.items) |index| tree.leaveIfDropped(index);
        tree.focus = update.focus;
    }

    /// The row of the node with `id`, which is a new one when the tree has
    /// no such node.
    fn rowFor(tree: *Tree, gpa: Allocator, id: Id) Allocator.Error!u32 {
        const entry = try tree.by_id.getOrPut(gpa, id);
        if (entry.found_existing) return entry.value_ptr.*;
        errdefer tree.by_id.removeByPtr(entry.key_ptr);
        const index = tree.free.pop() orelse index: {
            try tree.rows.ensureUnusedCapacity(gpa, 1);
            try tree.free.ensureTotalCapacity(gpa, tree.rows.items.len + 1);
            tree.rows.appendAssumeCapacity(.{
                .id = id,
                .role = .generic,
                .states = .empty,
                .actions = .empty,
                .bounds = .{},
                .origin = null,
                .parent = no_row,
                .name = .empty,
                .children = .empty,
            });
            break :index @as(u32, @intCast(tree.rows.items.len - 1));
        };
        entry.value_ptr.* = index;
        tree.rows.items[index].id = id;
        tree.rows.items[index].parent = no_row;
        return index;
    }

    /// Takes row `index` out of the tree, with every row under it that no
    /// other node took, when no node lists it.
    fn leaveIfDropped(tree: *Tree, index: u32) void {
        const row = &tree.rows.items[index];
        if (row.parent != no_row or row.id == tree.root) return;
        // A row that left earlier in this update, and maybe took another node.
        if (tree.by_id.get(row.id) != index) return;
        _ = tree.by_id.remove(row.id);
        tree.free.appendAssumeCapacity(index);
        for (row.children.items) |child| {
            const at = tree.by_id.get(child) orelse continue;
            if (tree.rows.items[at].parent != index) continue;
            tree.rows.items[at].parent = no_row;
            tree.leaveIfDropped(at);
        }
    }

    /// How many nodes the tree holds.
    pub fn count(tree: *const Tree) usize {
        return tree.by_id.count();
    }

    /// The node with `id`, or null when the tree has none. Its name and its
    /// children are good until the next `apply`.
    pub fn get(tree: *const Tree, id: Id) ?Node {
        const row = &tree.rows.items[tree.by_id.get(id) orelse return null];
        return .{
            .id = row.id,
            .role = row.role,
            .name = row.name.items,
            .states = row.states,
            .actions = row.actions,
            .bounds = row.bounds,
            .origin = row.origin,
            .children = row.children.items,
        };
    }

    /// The node that lists `id` among its children, or null for the window
    /// and for a node the tree does not hold.
    pub fn parentOf(tree: *const Tree, id: Id) ?Id {
        const parent = tree.rows.items[tree.by_id.get(id) orelse return null].parent;
        if (parent == no_row) return null;
        return tree.rows.items[parent].id;
    }

    /// Where `id` stands among the children of its parent, or null for the
    /// window and for a node the tree does not hold.
    pub fn indexInParent(tree: *const Tree, id: Id) ?usize {
        const parent = tree.parentOf(id) orelse return null;
        return std.mem.findScalar(Id, tree.get(parent).?.children, id);
    }

    /// The box of node `id` in the window's coordinates, in logical pixels:
    /// its bounds moved by the origin of every node above it that sets one.
    pub fn windowBounds(tree: *const Tree, id: Id) ?geometry.Rect {
        var index = tree.by_id.get(id) orelse return null;
        var rect = tree.rows.items[index].bounds;
        while (tree.rows.items[index].parent != no_row) {
            index = tree.rows.items[index].parent;
            const origin = tree.rows.items[index].origin orelse continue;
            rect.x += origin.x;
            rect.y += origin.y;
        }
        return rect;
    }
};
