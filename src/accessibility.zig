//! What a tool that reads a window sees of it, such as a screen reader, and
//! how a window hands that over.
//!
//! A tool sees a tree of nodes: the window at the root, and under it what
//! the views declared that means something to a reader. A body says what an
//! element is with `Ui.describe`. A text is a label by itself, unless the
//! element around it takes its name from its content, as a button takes its
//! name from the word on it. A mounted view is a node of its own, the node of
//! the slot that mounts it, so that a view that renders alone changes only
//! its own part of the tree.
//!
//! A window speaks through its backend's provider, which `backend.zig`
//! describes. After each frame in which something a reader sees changed,
//! the window pushes an `Update` that holds only the nodes of the views laid
//! out or scrolled since the last one. The provider keeps the tree, as
//! `Tree` does, and answers the tool from it. An action the tool invokes
//! comes back as a `Request`, and reaches the body that declared the element
//! as a click does, so `Ui.wasClicked` answers it. While no tool listens a
//! window does none of this: `Ui.describe` returns at once, no row is
//! written, and nothing is built.
//!
//! This is AccessKit's model, a push of incremental updates that a provider
//! applies to a tree it keeps, as `docs/research/accessibility.md` chose in
//! its sections 3 and 4. A node is a plain value that names what is of
//! variable size by slices, and the nodes of one update sit in one list, as
//! `nodes` does in std/zig/Ast.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const event_pass = @import("event_pass.zig");
const focus = @import("focus.zig");
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const input = @import("input.zig");
const Layer = @import("overlay/Layer.zig");
const Pointer = @import("Pointer.zig");
const Tape = @import("Tape.zig");
const view = @import("view.zig");
const visibility = @import("visibility.zig");
const Core = @import("Window.zig");

/// The identity of a node: the key of the element it stands for, of the slot
/// that mounts its view, or of the window. It stays the same for as long as
/// the element is declared in the same place.
pub const Id = Tape.Key;

/// The node of the window, at the root of every tree.
pub const window_id: Id = Core.root_key;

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
    /// A text input that hides what it holds, as a password field does:
    /// AccessKit's `PasswordInput`. Its text is the mask it shows.
    password_input,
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
    /// A dialog that asks about something urgent, as a question of
    /// src/dialog.zig does: ARIA's `alertdialog`.
    alert_dialog,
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
    /// The window has the keyboard's focus, so it is the one its user works
    /// in. Only the node of the window has it, and only while
    /// `setWindowFocused` says so.
    active,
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
    /// It keeps the user inside it while it shows, as a modal dialog does:
    /// ARIA's `aria-modal`.
    modal,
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
/// inside it, zui knows from the element itself.
pub const Description = struct {
    role: Role,
    /// What a tool reads for the element. Null takes the name from the texts
    /// inside it when its role takes its name from its content, and leaves
    /// it with none otherwise. An element with no text, such as a button
    /// that shows an icon, names itself here.
    name: ?[]const u8 = null,
    disabled: bool = false,
    /// Whether it is checked, for an element that can be. Null for one that
    /// cannot.
    checked: ?Checked = null,
    /// Whether it shows what it holds, for an element that shows or hides
    /// more. Null for one that does not.
    expanded: ?bool = null,
    /// Whether it is selected, for an element that can be. Null for one
    /// that cannot.
    selected: ?bool = null,
    /// Whether it keeps the user inside it while it shows.
    modal: bool = false,

    pub const Checked = enum { off, on, mixed };

    /// The states the description declares.
    pub fn states(description: Description) States {
        var set: States = .empty;
        set.setPresent(.disabled, description.disabled);
        if (description.checked) |checked| {
            set.insert(.checkable);
            set.setPresent(.checked, checked == .on);
            set.setPresent(.mixed, checked == .mixed);
        }
        if (description.expanded) |expanded| {
            set.insert(.expandable);
            set.setPresent(.expanded, expanded);
        }
        if (description.selected) |selected| {
            set.insert(.selectable);
            set.setPresent(.selected, selected);
        }
        set.setPresent(.modal, description.modal);
        return set;
    }
};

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
    /// The node that has the keyboard's focus, or null when none has, when
    /// the element that has it is no node, or when the window itself does
    /// not have the keyboard's focus.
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
    by_id: std.hash_map.Auto(Id, u32) = .empty,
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

    /// Prints the tree from the window down, a node to a line, indented by
    /// two spaces for each level: its role, its name, its states with the
    /// focus among them, its box in the window's coordinates, and its
    /// actions. A line reads as one of the research's reader,
    /// `.audit/probes/accessibility/read-tree.py`, so that the core's tests
    /// and a proof through a real screen reader's library read alike.
    pub fn format(tree: *const Tree, writer: *Writer) Writer.Error!void {
        const root = tree.root orelse return;
        try tree.writeNode(writer, root, 0);
    }

    fn writeNode(tree: *const Tree, writer: *Writer, id: Id, depth: usize) Writer.Error!void {
        const node = tree.get(id) orelse return;
        try writer.splatByteAll(' ', depth * 2);
        try writer.print("{t} '{s}' [", .{ node.role, node.name });
        var first = true;
        // The states in the order of their names, as the reader sorts them.
        inline for (@typeInfo(State).@"enum".field_names) |name| {
            const state = @field(State, name);
            if (state == .mixed and tree.focus == id) try writeState(writer, &first, "focused");
            if (node.states.contains(state)) try writeState(writer, &first, name);
        }
        const box = tree.windowBounds(id).?;
        try writer.print("] at {d},{d} {d}x{d}", .{ box.x, box.y, box.w, box.h });
        var it = node.actions.iterator();
        if (node.actions.count() != 0) try writer.writeAll(" actions=");
        var after = false;
        while (it.next()) |action| {
            if (after) try writer.writeByte(',');
            try writer.print("{t}", .{action});
            after = true;
        }
        try writer.writeByte('\n');
        for (node.children) |child| try tree.writeNode(writer, child, depth + 1);
    }

    fn writeState(writer: *Writer, first: *bool, name: []const u8) Writer.Error!void {
        if (!first.*) try writer.writeByte(',');
        try writer.writeAll(name);
        first.* = false;
    }
};

/// What a window keeps to tell a tool what changed: what each view held
/// when it was last sent, what the last update said of the focus, and the
/// memory an update is built in, which the next update reuses.
///
/// A view is sent again when it rendered, was laid out in another space,
/// or scrolled since it was last sent, which are the ways its nodes change.
/// The build finds those views by comparing what each holds with what it
/// held then, so that nothing on the frame path pays for it while no tool
/// listens.
///
/// A build walks the tape of each view it sends once, in declaration order,
/// with a stack of the nodes that are open there, and gathers the children
/// and the texts of each node above it on the stack until the node closes.
/// It keeps that scratch between builds, as std/zig/Ast.zig's parser keeps
/// its scratch between the nodes it parses.
pub const Recorder = struct {
    /// The views the update under way sends, by row.
    views: std.bit_set.Dynamic = .{},
    /// What each view held when it was last sent, by row, or null for a
    /// view not sent since a tool started listening.
    sent: std.ArrayList(?Sent) = .empty,
    /// The scale of the last update. A new scale lays out every view.
    scale: f32 = 0,
    /// Whether the next update holds every view: a tool has just started
    /// listening, or the last update did not reach it.
    is_full: bool = false,
    /// The element that had the focus when the last update was built.
    focused: ?Pointer.Ref = null,
    /// What the node of the window is named: its title, as `setWindowName`
    /// last said.
    window_name: std.ArrayList(u8) = .empty,
    /// Whether the window has the keyboard's focus, as `setWindowFocused`
    /// last said. A window whose platform never says keeps it.
    is_window_focused: bool = true,
    /// Whether the window's name or focus changed since the last update,
    /// which the next one then tells with the node of the window.
    is_window_changed: bool = false,
    nodes: std.ArrayList(Node) = .empty,
    /// For each node of `nodes`: where its children are in `ids`, and where
    /// its name is in `bytes` when several texts were joined for it.
    runs: std.ArrayList(Runs) = .empty,
    ids: std.ArrayList(Id) = .empty,
    bytes: std.ArrayList(u8) = .empty,
    /// The nodes open in the tape being walked, innermost last.
    stack: std.ArrayList(Open) = .empty,
    /// The children found so far of the open nodes. A node's children come
    /// after its own id, which its parent found.
    found: std.ArrayList(Id) = .empty,
    /// The texts found so far that name an open node.
    texts: std.ArrayList([]const u8) = .empty,
    /// The slots of the view being walked, as indexes into its tape.
    slots: std.ArrayList(u32) = .empty,

    pub const empty: Recorder = .{};

    /// What a view held when it was sent: whose view it was, how many times
    /// its body had run, the space it was laid out in, and a hash of where
    /// its scroll containers stood.
    const Sent = struct {
        key: Tape.Key,
        renders: u32,
        space: view.Space,
        scrolled: u64,
        /// What its slot hands it, which hides its elements or shows them
        /// with no render.
        inherited: visibility.Visibility,

        fn of(core: *const Core, index: u32) Sent {
            const views = core.views.slice();
            return .{
                .key = views.items(.key)[index],
                .renders = views.items(.renders)[index],
                .space = views.items(.space)[index],
                .scrolled = scrollHash(core, index),
                .inherited = visibility.inheritedBy(core, index),
            };
        }
    };

    const Run = struct { start: u32 = 0, len: u32 = 0 };

    const Runs = struct {
        children: Run = .{},
        name: ?Run = null,
    };

    const Open = struct {
        /// The node, as an index into `nodes`.
        node: u32,
        /// One past the last element of the tape inside it.
        end: u32,
        /// Whether the texts inside it name it, and are no nodes.
        takes_text: bool,
        found_start: u32,
        texts_start: u32,
    };

    /// A node as a walk opens it.
    const Opened = struct {
        node: Node,
        takes_text: bool = false,
    };

    const Mode = enum {
        /// The view's nodes, and the nodes of the views it mounts that are
        /// not sent themselves.
        whole,
        /// The view's own node alone, for a view that is not sent itself
        /// although the view that mounts it is.
        own,
    };

    pub fn deinit(recorder: *Recorder, gpa: Allocator) void {
        recorder.views.deinit(gpa);
        recorder.sent.deinit(gpa);
        recorder.nodes.deinit(gpa);
        recorder.runs.deinit(gpa);
        recorder.ids.deinit(gpa);
        recorder.bytes.deinit(gpa);
        recorder.stack.deinit(gpa);
        recorder.found.deinit(gpa);
        recorder.texts.deinit(gpa);
        recorder.slots.deinit(gpa);
        recorder.window_name.deinit(gpa);
        recorder.* = undefined;
    }

    /// Forgets what was sent, as when a tool starts or stops listening. The
    /// window's name and focus stay, since they are the window's own.
    pub fn reset(recorder: *Recorder) void {
        recorder.sent.clearRetainingCapacity();
        recorder.is_full = false;
        recorder.focused = null;
        recorder.is_window_changed = false;
    }

    /// Whether the next update has anything to say that no frame brings
    /// about: every view for a tool that started listening, a move of the
    /// focus, or a change of the window's name or of its own focus, none of
    /// which renders anything.
    pub fn hasChanges(recorder: *const Recorder, core: *const Core) bool {
        return recorder.is_full or recorder.is_window_changed or !std.meta.eql(recorder.focused, core.focused);
    }

    /// Builds what changed since the last update, or returns null when
    /// nothing a tool reads did. The update points into the window's tapes
    /// and into this recorder, and is good until the window changes.
    pub fn build(recorder: *Recorder, core: *const Core) Allocator.Error!?Update {
        const gpa = core.gpa;
        const views = core.views.slice();
        if (recorder.views.bit_length < views.len) try recorder.views.resize(gpa, views.len, false);
        if (recorder.sent.items.len < views.len) try recorder.sent.appendNTimes(gpa, null, views.len - recorder.sent.items.len);
        recorder.views.unsetAll();
        if (core.scene.scale != recorder.scale) recorder.is_full = true;
        for (recorder.sent.items[0..views.len], 0..) |sent, i| {
            const index: u32 = @intCast(i);
            if (!isLive(core, index)) continue;
            if (recorder.is_full or !std.meta.eql(sent, @as(?Sent, .of(core, index)))) recorder.views.set(index);
        }
        if (recorder.views.findFirstSet() == null and !recorder.is_window_changed and std.meta.eql(recorder.focused, core.focused)) return null;

        recorder.nodes.clearRetainingCapacity();
        recorder.runs.clearRetainingCapacity();
        recorder.ids.clearRetainingCapacity();
        recorder.bytes.clearRetainingCapacity();
        recorder.stack.clearRetainingCapacity();
        recorder.found.clearRetainingCapacity();
        recorder.texts.clearRetainingCapacity();
        var marked = recorder.views.iterator(.{});
        while (marked.next()) |index| try recorder.walk(core, @intCast(index), .whole);
        // A new name or focus of the window's own is the node of the window
        // alone, when the root view is not sent anyway.
        if (recorder.is_window_changed and !recorder.views.isSet(Core.root)) try recorder.walk(core, Core.root, .own);
        // The lists are whole only now, and a slice taken earlier would have
        // moved with them.
        for (recorder.nodes.items, recorder.runs.items) |*node, run| {
            node.children = recorder.ids.items[run.children.start..][0..run.children.len];
            if (run.name) |name| node.name = recorder.bytes.items[name.start..][0..name.len];
        }
        // Noted only once the update is whole, so that a build that fails
        // sends the same views the next time.
        marked = recorder.views.iterator(.{});
        while (marked.next()) |index| recorder.sent.items[index] = .of(core, @intCast(index));
        recorder.scale = core.scene.scale;
        recorder.is_full = false;
        recorder.is_window_changed = false;
        recorder.focused = core.focused;
        return .{ .nodes = recorder.nodes.items, .focus = focusOf(core) };
    }

    /// Adds the nodes of view `index` as `mode` says.
    fn walk(recorder: *Recorder, core: *const Core, index: u32, mode: Mode) Allocator.Error!void {
        const gpa = core.gpa;
        const scale = core.scene.scale;
        const tape = &core.views.items(.tape)[index];
        const elements = tape.nodes.slice();
        const kinds = elements.items(.kind);
        const ends = elements.items(.end);
        const keys = elements.items(.key);
        const payloads = elements.items(.payload);
        const records = tape.accessibles.items;
        const len: u32 = @intCast(elements.len);

        const own = viewNode(core, index);
        try recorder.open(gpa, own, len);
        if (mode == .whole) recorder.slots.clearRetainingCapacity();
        const inherited = visibility.inheritedBy(core, index);
        const hides = !inherited.isShown() or visibility.hasHidden(tape);
        var record: usize = 0;
        var n: u32 = 0;
        while (n < len) {
            try recorder.closeBefore(gpa, n);
            // A walk that skips what is inside a node skips its records.
            while (record < records.len and records[record].node < n) record += 1;
            // A hidden element is no node, and what shows inside it goes to
            // the node around it. A hidden slot whose view shows something
            // stays, as a node that `viewNode` leaves bare.
            if (hides and visibility.isHiddenUnder(tape, n, inherited) and !isShownSlot(core, tape, n)) {
                n += 1;
                continue;
            }
            switch (kinds[n]) {
                .slot => {
                    try recorder.found.append(gpa, keys[n]);
                    if (mode == .whole) try recorder.slots.append(gpa, n);
                    n += 1;
                },
                .text => {
                    const bytes = tape.textBytes(tape.texts.items[payloads[n]]);
                    if (recorder.stack.items[recorder.stack.items.len - 1].takes_text) {
                        try recorder.texts.append(gpa, bytes);
                    } else {
                        try recorder.found.append(gpa, keys[n]);
                        if (mode == .whole) try recorder.add(gpa, .{ .id = keys[n], .role = .label, .name = bytes, .bounds = boundsOf(tape, n, scale) });
                    }
                    n += 1;
                },
                .box, .icon => {
                    if (record == records.len or records[record].node != n) {
                        n += 1;
                        continue;
                    }
                    try recorder.found.append(gpa, keys[n]);
                    if (mode == .own) {
                        n = ends[n];
                        continue;
                    }
                    try recorder.open(gpa, elementNode(tape, n, scale), ends[n]);
                    n += 1;
                },
            }
        }
        try recorder.closeBefore(gpa, len);
        if (mode == .own) return;
        for (recorder.slots.items) |slot| {
            const child = payloads[slot];
            if (!isChild(core, index, child) or recorder.views.isSet(child)) continue;
            try recorder.walk(core, child, .own);
        }
    }

    /// Adds `opened` and leaves it open until the walk reaches `end`.
    fn open(recorder: *Recorder, gpa: Allocator, opened: Opened, end: u32) Allocator.Error!void {
        try recorder.stack.append(gpa, .{
            .node = @intCast(recorder.nodes.items.len),
            .end = end,
            .takes_text = opened.takes_text,
            .found_start = @intCast(recorder.found.items.len),
            .texts_start = @intCast(recorder.texts.items.len),
        });
        try recorder.add(gpa, opened.node);
    }

    fn add(recorder: *Recorder, gpa: Allocator, node: Node) Allocator.Error!void {
        try recorder.nodes.append(gpa, node);
        try recorder.runs.append(gpa, .{});
    }

    /// Closes every open node that ends at or before element `n`.
    fn closeBefore(recorder: *Recorder, gpa: Allocator, n: u32) Allocator.Error!void {
        while (recorder.stack.items.len != 0) {
            const innermost = recorder.stack.items[recorder.stack.items.len - 1];
            if (innermost.end > n) return;
            try recorder.close(gpa, innermost);
            recorder.stack.items.len -= 1;
        }
    }

    /// Gives an open node the children and the texts found inside it.
    fn close(recorder: *Recorder, gpa: Allocator, opened: Open) Allocator.Error!void {
        const children = recorder.found.items[opened.found_start..];
        recorder.runs.items[opened.node].children = .{ .start = @intCast(recorder.ids.items.len), .len = @intCast(children.len) };
        try recorder.ids.appendSlice(gpa, children);
        recorder.found.shrinkRetainingCapacity(opened.found_start);
        if (!opened.takes_text) return;
        const texts = recorder.texts.items[opened.texts_start..];
        defer recorder.texts.shrinkRetainingCapacity(opened.texts_start);
        switch (texts.len) {
            0 => {},
            // A tape's bytes stay where they are while the update is built.
            1 => recorder.nodes.items[opened.node].name = texts[0],
            else => {
                const start = recorder.bytes.items.len;
                for (texts, 0..) |text, i| {
                    if (i != 0) try recorder.bytes.append(gpa, ' ');
                    try recorder.bytes.appendSlice(gpa, text);
                }
                recorder.runs.items[opened.node].name = .{ .start = @intCast(start), .len = @intCast(recorder.bytes.items.len - start) };
            },
        }
    }
};

/// A hash of where the scroll containers of view `index` stand, which is 0
/// for a view that has none.
fn scrollHash(core: *const Core, index: u32) u64 {
    var hash: u64 = 0;
    for (core.views.items(.tape)[index].clips.items) |clip| {
        if (clip.scroll == .none) continue;
        const placed = clip.placed(core.scene.scale);
        hash = std.hash.Wyhash.hash(hash, std.mem.asBytes(&placed));
    }
    return hash;
}

/// Whether row `index` holds a view, and not one that was destroyed.
fn isLive(core: *const Core, index: u32) bool {
    return core.by_key.get(core.views.items(.key)[index]) == index;
}

/// Whether `child`, which a slot of view `parent` names, is a view that
/// `parent` mounts. A body that failed in a mount leaves a slot that names
/// none.
fn isChild(core: *const Core, parent: u32, child: u32) bool {
    return child != Core.root and child < core.views.len and core.views.items(.parent)[child] == parent and isLive(core, child);
}

/// Whether element `n` of `tape` is a slot whose view shows something
/// though the slot is hidden, as `visibility.showsAny` says.
fn isShownSlot(core: *const Core, tape: *const Tape, n: u32) bool {
    const nodes = tape.nodes.slice();
    if (nodes.items(.kind)[n] != .slot) return false;
    const child = nodes.items(.payload)[n];
    return child != Core.root and child < core.views.len and visibility.showsAny(core, child);
}

/// The node of view `index`: the window's for the root, named by its title
/// and active while it has the keyboard's focus, and for any other view,
/// that of the slot that mounts it, whose role is `generic` unless the slot
/// described itself. A hidden slot is a bare `generic` node, which holds
/// what shows of its view.
fn viewNode(core: *const Core, index: u32) Recorder.Opened {
    if (index == Core.root) return .{ .node = .{
        .id = window_id,
        .role = .window,
        .name = core.accessible.window_name.items,
        .states = if (core.accessible.is_window_focused) .initOne(.active) else .empty,
        .bounds = .{ .w = core.scene.viewport.w, .h = core.scene.viewport.h },
        .origin = .{},
    } };
    const views = core.views.slice();
    const parent = &views.items(.tape)[views.items(.parent)[index]];
    const slot = views.items(.slot)[index];
    var opened = elementNode(parent, slot, core.scene.scale);
    if (!visibility.inheritedBy(core, index).isShown()) opened = .{ .node = .{ .id = opened.node.id, .role = .generic, .bounds = opened.node.bounds } };
    const padding = parent.nodes.items(.layout)[slot].padding;
    opened.node.origin = .{ .x = opened.node.bounds.x + padding.left, .y = opened.node.bounds.y + padding.top };
    return opened;
}

/// The node of element `n` of `tape`, with what it described, the actions
/// its target takes, and its box.
fn elementNode(tape: *const Tape, n: u32, scale: f32) Recorder.Opened {
    var opened: Recorder.Opened = .{ .node = .{ .id = tape.nodes.items(.key)[n], .role = .generic, .bounds = boundsOf(tape, n, scale) } };
    if (tape.accessibleOf(n)) |at| {
        const record = tape.accessibles.items[at];
        opened.node.role = record.role;
        opened.node.states = record.states;
        if (tape.accessibleName(record)) |name| {
            opened.node.name = name;
        } else {
            opened.takes_text = record.role.namesFromContent();
        }
    }
    if (tape.targetOf(n)) |at| {
        const flags = tape.targets.items[at].flags;
        opened.node.actions.setPresent(.click, flags.clickable);
        opened.node.actions.setPresent(.focus, flags.focusable);
        if (flags.focusable) opened.node.states.insert(.focusable);
    }
    return opened;
}

/// The box of element `n` in its view's coordinates, where the scroll
/// containers around it moved it.
fn boundsOf(tape: *const Tape, n: u32, scale: f32) geometry.Rect {
    var rect = tape.nodes.items(.rect)[n];
    const moved = hit.shift(tape, n, scale);
    rect.x -= moved.x;
    rect.y -= moved.y;
    return rect;
}

/// The node that has the focus: the focused element, when it is a node and
/// the window has the keyboard's focus. A window the user does not work in
/// has no focused node, as a tool reads it.
fn focusOf(core: *const Core) ?Id {
    if (!core.accessible.is_window_focused) return null;
    const ref = core.focused orelse return null;
    const at = Pointer.locate(core, ref) orelse return null;
    const tape = &core.views.items(.tape)[at.view];
    const n = tape.targets.items[at.target].node;
    if (tape.nodes.items(.kind)[n] == .slot or tape.accessibleOf(n) != null) return ref.element;
    return null;
}

/// Starts or stops speaking for `core` to a tool, as the window's provider
/// says whether one listens. A tool that starts listening finds no records
/// in the tapes, since none are written while nobody listens, so every view
/// renders once, and the next update holds every view.
pub fn setListening(core: *Core, on: bool) void {
    if (core.is_accessible == on) return;
    core.is_accessible = on;
    core.accessible.reset();
    if (!on) return;
    core.accessible.is_full = true;
    var live = core.by_key.valueIterator();
    while (live.next()) |index| core.invalidate(index.*);
}

/// Names the node of `core`'s window `name`, which is the window's title. It
/// keeps a copy. A tool that listens hears the new name in the next update,
/// which runs no body.
pub fn setWindowName(core: *Core, name: []const u8) Allocator.Error!void {
    const recorder = &core.accessible;
    if (std.mem.eql(u8, recorder.window_name.items, name)) return;
    recorder.window_name.clearRetainingCapacity();
    try recorder.window_name.appendSlice(core.gpa, name);
    recorder.is_window_changed = true;
}

/// Says whether `core`'s window has the keyboard's focus, as its platform
/// reports it with a `focus` event, which the window's `dispatch` hands on
/// here. While it has, the node of the window is active, and while it has
/// not, no node is focused. A tool that listens hears of a change in the
/// next update, which runs no body.
pub fn setWindowFocused(core: *Core, is_focused: bool) void {
    const recorder = &core.accessible;
    if (recorder.is_window_focused == is_focused) return;
    recorder.is_window_focused = is_focused;
    recorder.is_window_changed = true;
}

/// Runs the action that `request` asks of its node. A click reaches the
/// body that declared the element as a click of the pointer does, so
/// `Ui.wasClicked` answers it, and `focus` gives the element the focus. A
/// request for a node that is gone, or for an action that its element does
/// not take, does nothing.
pub fn perform(core: *Core, request: Request) Allocator.Error!void {
    const views = core.views.slice();
    // While a modal dialog shows, a tool reaches nothing outside it, as the
    // pointer and the keys reach nothing.
    const modal = if (core.overlays.open.items.len != 0) Layer.modalOf(core) else null;
    for (views.items(.tape), views.items(.key), 0..) |*tape, view_key, i| {
        const index: u32 = @intCast(i);
        if (!isLive(core, index)) continue;
        const keys = tape.nodes.items(.key);
        for (tape.targets.items) |target| {
            if (keys[target.node] != request.target) continue;
            if (modal) |entry| {
                const at = Pointer.locate(core, .{ .view = view_key, .element = request.target }) orelse return;
                if (!Layer.holds(core, entry, at)) return;
            }
            switch (request.action) {
                .click => if (target.flags.clickable) try event_pass.run(core, index, .{ .click = request.target }),
                .focus => if (target.flags.focusable) focus.set(core, .{ .view = view_key, .element = request.target }),
            }
            return;
        }
    }
}

const testing = std.testing;

fn testId(n: u64) Id {
    return @fromBackingInt(n);
}

fn expectTree(tree: *const Tree, expected: []const u8) !void {
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try writer.print("{f}", .{tree});
    try testing.expectEqualStrings(expected, writer.buffered());
}

test "a tree applies whole nodes, and a node no update lists any more leaves with what is under it" {
    const gpa = testing.allocator;
    var tree: Tree = .empty;
    defer tree.deinit(gpa);

    try tree.apply(gpa, &.{ .focus = testId(3), .nodes = &.{
        .{ .id = window_id, .role = .window, .bounds = .{ .w = 100, .h = 50 }, .origin = .{}, .children = &.{ testId(2), testId(4) } },
        .{ .id = testId(2), .role = .group, .bounds = .{ .x = 10, .y = 10, .w = 40, .h = 30 }, .children = &.{testId(3)} },
        .{ .id = testId(3), .role = .button, .name = "Save", .bounds = .{ .x = 12, .y = 12, .w = 20, .h = 10 }, .states = .initOne(.focusable), .actions = .initMany(&.{ .click, .focus }) },
        .{ .id = testId(4), .role = .generic, .bounds = .{ .x = 50, .y = 0, .w = 50, .h = 50 }, .origin = .{ .x = 52, .y = 2 }, .children = &.{testId(5)} },
        .{ .id = testId(5), .role = .label, .name = "in a view", .bounds = .{ .x = 1, .y = 1, .w = 30, .h = 8 } },
    } });
    try expectTree(&tree,
        \\window '' [] at 0,0 100x50
        \\  group '' [] at 10,10 40x30
        \\    button 'Save' [focusable,focused] at 12,12 20x10 actions=click,focus
        \\  generic '' [] at 50,0 50x50
        \\    label 'in a view' [] at 53,3 30x8
        \\
    );
    try testing.expectEqual(testId(2), tree.parentOf(testId(3)));
    try testing.expectEqual(1, tree.indexInParent(testId(4)));
    try testing.expectEqual(null, tree.parentOf(window_id));

    // The group stops listing the button, and the label moves to the group.
    try tree.apply(gpa, &.{ .focus = null, .nodes = &.{
        .{ .id = testId(2), .role = .group, .bounds = .{ .x = 10, .y = 10, .w = 40, .h = 30 }, .children = &.{testId(5)} },
        .{ .id = testId(4), .role = .generic, .bounds = .{ .x = 50, .y = 0, .w = 50, .h = 50 }, .origin = .{ .x = 52, .y = 2 } },
    } });
    try testing.expectEqual(null, tree.get(testId(3)));
    try testing.expectEqual(testId(2), tree.parentOf(testId(5)));
    try testing.expectEqual(4, tree.count());

    // The window stops listing the group, which takes the label with it.
    try tree.apply(gpa, &.{ .focus = null, .nodes = &.{
        .{ .id = window_id, .role = .window, .bounds = .{ .w = 100, .h = 50 }, .origin = .{}, .children = &.{testId(4)} },
    } });
    try expectTree(&tree,
        \\window '' [] at 0,0 100x50
        \\  generic '' [] at 50,0 50x50
        \\
    );
    try testing.expectEqual(2, tree.count());
}

test "a tree reuses the rows of nodes that left, and a warm update allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var tree: Tree = .empty;
    defer tree.deinit(gpa);

    const window: Node = .{ .id = window_id, .role = .window, .origin = .{}, .children = &.{testId(7)} };
    try tree.apply(gpa, &.{ .focus = null, .nodes = &.{ window, .{ .id = testId(7), .role = .label, .name = "seven" } } });
    const other: Node = .{ .id = window_id, .role = .window, .origin = .{}, .children = &.{testId(8)} };
    try tree.apply(gpa, &.{ .focus = null, .nodes = &.{ other, .{ .id = testId(8), .role = .label, .name = "eight" } } });

    const before = failing.allocations;
    for (0..8) |round| {
        const next: Node = if (round % 2 == 0) window else other;
        const label: Node = .{ .id = next.children[0], .role = .label, .name = "five!" };
        try tree.apply(gpa, &.{ .focus = null, .nodes = &.{ next, label } });
        try testing.expectEqual(2, tree.count());
    }
    try testing.expectEqual(before, failing.allocations);
}

test "a tree that fails to apply an update is left empty" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 3 });
    const gpa = failing.allocator();
    var tree: Tree = .empty;
    defer tree.deinit(gpa);
    const nodes = [_]Node{
        .{ .id = window_id, .role = .window, .origin = .{}, .children = &.{testId(2)} },
        .{ .id = testId(2), .role = .label, .name = "a name long enough to need room" },
    };
    try testing.expectError(error.OutOfMemory, tree.apply(gpa, &.{ .focus = null, .nodes = &nodes }));
    try testing.expectEqual(0, tree.count());
    failing.fail_index = std.math.maxInt(usize);
    try tree.apply(gpa, &.{ .focus = null, .nodes = &nodes });
    try testing.expectEqual(2, tree.count());
}

test Description {
    const box: Description = .{ .role = .check_box, .checked = .mixed, .disabled = true };
    try testing.expect(box.states().eql(.initMany(&.{ .checkable, .mixed, .disabled })));
    const plain: Description = .{ .role = .button };
    try testing.expect(plain.states().eql(.empty));
    try testing.expect(Role.button.namesFromContent());
    try testing.expect(!Role.list_item.namesFromContent());
}

const Harness = @import("testing/Harness.zig");
const Ui = @import("Ui.zig");

/// The button of `docs/design.md`, which says once what it is.
fn button(ui: *Ui, label: []const u8, id: Tape.Id) bool {
    const node = ui.open(.{
        .id = id,
        .padding = .symmetric(12, 6),
        .radius = .all(6),
        .background = .rgb(0x2563eb),
        .hover = .{ .background = .rgb(0x1d4ed8) },
        .active = .{ .background = .rgb(0x1e40af) },
        .focus = .{ .border_color = .rgb(0x93c5fd) },
        .clickable = true,
        .focusable = true,
    });
    defer ui.close(node);
    ui.describe(node, .{ .role = .button });
    ui.write(label, .{});
    return ui.wasClicked(node);
}

/// The counter of `docs/design.md`.
const Counter = struct {
    count: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Counter, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .gap = 12 });
        defer ui.close(root);
        ui.print("Clicked {d} times", .{self.count}, .{ .size = 18 });
        if (button(ui, "Increment", .named("increment"))) self.count += 1;
    }
};

const increment: Harness.Accessible = .{ .role = .button, .name = "Increment" };

fn openCounter(harness: *Harness) !*Harness.Driver {
    return harness.openWindow(Counter, .{}, .{ .size = .{ .w = 300, .h = 200 } });
}

test "a screen reader reads the counter's window, label and button, and invoking the button counts" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const counter = try openCounter(&harness);
    try counter.enableAccessibility();
    try counter.expectAccessible(
        \\window '' [active] at 0,0 300x200
        \\  label 'Clicked 0 times' [] at 0,71 135x19
        \\  button 'Increment' [focusable] at 0,102 87x27 actions=click,focus
        \\
    );
    try counter.invoke(increment, .click);
    try counter.expectAccessible(
        \\window '' [active] at 0,0 300x200
        \\  label 'Clicked 1 times' [] at 0,71 135x19
        \\  button 'Increment' [focusable] at 0,102 87x27 actions=click,focus
        \\
    );
}

test "a hover sends no node, and a move of the focus sends the focus alone" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const counter = try openCounter(&harness);
    try counter.enableAccessibility();
    const provider = &counter.window.accessibility;
    const updates = provider.updates;

    try counter.hover(.{ .id = .named("increment") });
    try testing.expectEqual(1, counter.lastFrame().frames);
    try testing.expectEqual(1, counter.lastFrame().stats.records_patched);
    try testing.expectEqual(0, counter.lastFrame().accessibility_nodes);
    try testing.expectEqual(updates, provider.updates);

    try counter.key("tab");
    try testing.expectEqual(updates + 1, provider.updates);
    try testing.expectEqual(0, counter.lastFrame().accessibility_nodes);
    try testing.expectEqual(0, counter.lastFrame().stats.views_rendered);
    try testing.expectEqual(try counter.findAccessible(increment), provider.tree.focus);
}

test "the node of the window takes the window's title as its name" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const counter = try harness.openWindow(Counter, .{}, .{ .title = "Counter", .size = .{ .w = 300, .h = 200 } });
    try counter.enableAccessibility();
    try counter.expectAccessible(
        \\window 'Counter' [active] at 0,0 300x200
        \\  label 'Clicked 0 times' [] at 0,71 135x19
        \\  button 'Increment' [focusable] at 0,102 87x27 actions=click,focus
        \\
    );
    try testing.expectEqual(window_id, try counter.findAccessible(.{ .role = .window, .name = "Counter" }));

    // A new name is the node of the window alone, and runs no body.
    try setWindowName(&counter.window.core, "Counted");
    try counter.settle();
    try testing.expectEqual(1, counter.lastFrame().accessibility_nodes);
    try testing.expectEqual(0, counter.lastFrame().stats.views_rendered);
    try testing.expectEqualStrings("Counted", counter.window.accessibility.tree.get(window_id).?.name);
    try testing.expectEqual(3, counter.window.accessibility.tree.count());
}

test "the window is active while it has the keyboard's focus, and no node is focused while it has not" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const counter = try harness.openWindow(Counter, .{}, .{ .title = "Counter", .size = .{ .w = 300, .h = 200 } });
    try counter.enableAccessibility();
    try counter.key("tab");
    try counter.expectAccessible(
        \\window 'Counter' [active] at 0,0 300x200
        \\  label 'Clicked 0 times' [] at 0,71 135x19
        \\  button 'Increment' [focusable,focused] at 0,102 87x27 actions=click,focus
        \\
    );

    // The user turns to another window. The tool hears it from the node of
    // the window alone, and no body runs for it.
    setWindowFocused(&counter.window.core, false);
    try counter.settle();
    try testing.expectEqual(1, counter.lastFrame().accessibility_nodes);
    try testing.expectEqual(0, counter.lastFrame().stats.views_rendered);
    try counter.expectAccessible(
        \\window 'Counter' [] at 0,0 300x200
        \\  label 'Clicked 0 times' [] at 0,71 135x19
        \\  button 'Increment' [focusable] at 0,102 87x27 actions=click,focus
        \\
    );
    // The element keeps the focus, which shows again when the window has it.
    try testing.expect(try counter.isFocused(.{ .id = .named("increment") }));

    setWindowFocused(&counter.window.core, true);
    try counter.settle();
    try testing.expectEqual(1, counter.lastFrame().accessibility_nodes);
    try counter.expectAccessible(
        \\window 'Counter' [active] at 0,0 300x200
        \\  label 'Clicked 0 times' [] at 0,71 135x19
        \\  button 'Increment' [focusable,focused] at 0,102 87x27 actions=click,focus
        \\
    );

    // A tool that starts listening to a window without the focus reads it
    // so from the first update.
    setWindowFocused(&counter.window.core, false);
    try counter.disableAccessibility();
    try counter.enableAccessibility();
    try testing.expect(!counter.window.accessibility.tree.get(window_id).?.states.contains(.active));
    try testing.expectEqual(null, counter.window.accessibility.tree.focus);
}

/// A label that reads "On" or "Off", and a button that switches it. Each
/// text is shaped once, so a warm click shapes nothing new, where a counter
/// shapes the line of each new count.
const Switch = struct {
    on: bool = false,

    pub const Props = struct {};

    pub fn render(self: *Switch, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .gap = 12 });
        defer ui.close(root);
        ui.write(if (self.on) "On" else "Off", .{});
        if (button(ui, "Switch", .named("switch"))) self.on = !self.on;
    }
};

test "with no tool listening a window writes no record and builds nothing, and a warm frame allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const switcher = try harness.openWindow(Switch, .{}, .{});
    const tape = switcher.window.core.tapeOf(Core.root);
    // The first clicks shape both texts and grow what an event pass keeps.
    for (0..2) |_| try switcher.click(.{ .id = .named("switch") });
    for (0..4) |_| {
        try switcher.click(.{ .id = .named("switch") });
        try testing.expectEqual(1, switcher.lastFrame().stats.views_rendered);
        try testing.expectEqual(0, switcher.lastFrame().allocations);
        try testing.expectEqual(0, switcher.lastFrame().accessibility_nodes);
        try testing.expectEqual(0, tape.accessibles.items.len);
    }
    try testing.expectEqual(0, switcher.window.accessibility.updates);
    try testing.expectEqual(0, switcher.window.core.accessible.nodes.capacity);

    // The same body writes its record once a tool listens.
    try switcher.enableAccessibility();
    try testing.expectEqual(1, tape.accessibles.items.len);
    try testing.expectEqual(.button, tape.accessibles.items[0].role);
}

test "a warm frame with a tool listening allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const switcher = try harness.openWindow(Switch, .{}, .{});
    try switcher.enableAccessibility();
    const target: Harness.Accessible = .{ .role = .button, .name = "Switch" };
    for (0..2) |_| try switcher.click(.{ .id = .named("switch") });
    for (0..2) |_| try switcher.invoke(target, .click);
    for (0..4) |_| {
        try switcher.invoke(target, .click);
        try testing.expectEqual(0, switcher.lastFrame().allocations);
        try testing.expectEqual(3, switcher.lastFrame().accessibility_nodes);
        try switcher.click(.{ .id = .named("switch") });
        try testing.expectEqual(0, switcher.lastFrame().allocations);
    }
    _ = try switcher.findAccessible(.{ .role = .label, .name = "Off" });
}

/// A list of two panels, each a view in a slot that describes itself as an
/// item of the list, with a label and a button.
const Panels = struct {
    pub const Props = struct {};

    pub fn render(_: *Panels, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .id = .named("panels"), .direction = .row, .gap = 10, .padding = .all(5) });
        defer ui.close(list);
        ui.describe(list, .{ .role = .list });
        for ("ab") |name| {
            const slot = ui.mount(Panel, .{ .name = name }, .{ .id = .index(name), .padding = .all(4) });
            ui.describe(slot, .{ .role = .list_item });
        }
    }

    const Panel = struct {
        count: u32 = 0,

        pub const Props = struct { name: u8 };

        pub fn render(self: *Panel, ui: *Ui, props: Panel.Props) !void {
            const column = ui.open(.{ .gap = 4 });
            defer ui.close(column);
            ui.print("Panel {c} {d}", .{ props.name, self.count }, .{});
            if (button(ui, "Add", .named("add"))) self.count += 1;
        }
    };
};

test "a view that renders sends its own nodes, and a view beside it only its slot's" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const panels = try harness.openWindow(Panels, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try panels.enableAccessibility();
    try panels.expectAccessible(
        \\window '' [active] at 0,0 300x100
        \\  list '' [] at 0,0 162x64
        \\    list_item '' [] at 5,5 71x54
        \\      label 'Panel a 0' [] at 9,9 63x15
        \\      button 'Add' [focusable] at 9,28 45x27 actions=click,focus
        \\    list_item '' [] at 86,5 71x54
        \\      label 'Panel b 0' [] at 90,9 63x15
        \\      button 'Add' [focusable] at 90,28 45x27 actions=click,focus
        \\
    );
    try testing.expectError(error.AmbiguousTarget, panels.invoke(.{ .role = .button, .name = "Add" }, .click));

    // The click runs the list and the first panel. The list sends the
    // window, itself and the second panel's slot, and the first panel its
    // slot, its label and its button. The second panel's label and button
    // stay as they were.
    try panels.click(.{ .id = .named("add"), .in = .index('a') });
    try testing.expectEqual(2, panels.lastFrame().stats.views_rendered);
    try testing.expectEqual(6, panels.lastFrame().accessibility_nodes);
    try panels.expectAccessible(
        \\window '' [active] at 0,0 300x100
        \\  list '' [] at 0,0 162x64
        \\    list_item '' [] at 5,5 71x54
        \\      label 'Panel a 1' [] at 9,9 63x15
        \\      button 'Add' [focusable,focused] at 9,28 45x27 actions=click,focus
        \\    list_item '' [] at 86,5 71x54
        \\      label 'Panel b 0' [] at 90,9 63x15
        \\      button 'Add' [focusable] at 90,28 45x27 actions=click,focus
        \\
    );
}

/// Elements that name themselves in each of the ways a body can.
const Named = struct {
    pub const Props = struct { second_name: bool = false };

    pub fn render(_: *Named, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .gap = 2 });
        defer ui.close(root);
        {
            const save = ui.open(.{ .id = .named("save"), .direction = .row, .gap = 4, .clickable = true });
            defer ui.close(save);
            ui.describe(save, .{ .role = .button });
            ui.write("Save", .{});
            ui.write("all", .{});
        }
        {
            const close = ui.open(.{ .id = .named("close"), .clickable = true });
            defer ui.close(close);
            ui.describe(close, .{ .role = .button, .name = "Close the window" });
            ui.icon(@import("icon.zig").set.close, .{});
        }
        {
            const box = ui.open(.{ .id = .named("dark"), .focusable = true });
            defer ui.close(box);
            ui.describe(box, .{ .role = .check_box, .name = "Dark", .checked = .on });
            ui.write("Dark mode", .{});
            if (props.second_name) ui.describe(box, .{ .role = .check_box, .name = "Night", .checked = .mixed });
        }
        {
            const group = ui.open(.{ .id = .named("group") });
            defer ui.close(group);
            ui.write("Before", .{});
            ui.describe(group, .{ .role = .group, .expanded = false });
        }
    }
};

test "a text names the element around it, several join, and an element that names itself keeps its texts as labels" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const named = try harness.openWindow(Named, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try named.enableAccessibility();
    try named.expectAccessible(
        \\window '' [active] at 0,0 200x100
        \\  button 'Save all' [] at 0,0 53x15 actions=click
        \\  button 'Close the window' [] at 0,17 14x14 actions=click
        \\  check_box 'Dark' [checkable,checked,focusable] at 0,33 63x15 actions=focus
        \\    label 'Dark mode' [] at 0,33 63x15
        \\  group '' [expandable] at 0,50 42x15
        \\    label 'Before' [] at 0,50 42x15
        \\
    );
}

test "a second description replaces the first" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const named = try harness.openWindow(Named, .{ .second_name = true }, .{ .size = .{ .w = 200, .h = 100 } });
    try named.enableAccessibility();
    const tree = &named.window.accessibility.tree;
    const box = tree.get(try named.findAccessible(.{ .role = .check_box, .name = "Night" })).?;
    try testing.expect(box.states.eql(.initMany(&.{ .checkable, .mixed, .focusable })));
    try testing.expectError(error.TargetNotFound, named.findAccessible(.{ .role = .check_box, .name = "Dark" }));
}

/// Five lines in a scroll container 40 high, which runs no body when it
/// scrolls.
const Scrolled = struct {
    pub const Props = struct {};

    pub fn render(_: *Scrolled, ui: *Ui, _: Props) !void {
        const list = ui.scroll(.{ .id = .named("lines"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 } });
        defer ui.close(list);
        for (0..5) |line| ui.print("Line {d}", .{line}, .{});
    }
};

test "a scroll that runs no body sends the nodes of its view where they moved" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const scrolled = try harness.openWindow(Scrolled, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    try scrolled.enableAccessibility();
    try scrolled.expectAccessible(
        \\window '' [active] at 0,0 100x100
        \\  label 'Line 0' [] at 0,0 42x15
        \\  label 'Line 1' [] at 0,15 42x15
        \\  label 'Line 2' [] at 0,30 42x15
        \\  label 'Line 3' [] at 0,45 42x15
        \\  label 'Line 4' [] at 0,60 42x15
        \\
    );
    try scrolled.scroll(.{ .id = .named("lines") }, .{ .y = 20 });
    try testing.expectEqual(0, scrolled.lastFrame().stats.views_rendered);
    try testing.expectEqual(6, scrolled.lastFrame().accessibility_nodes);
    try scrolled.expectAccessible(
        \\window '' [active] at 0,0 100x100
        \\  label 'Line 0' [] at 0,-20 42x15
        \\  label 'Line 1' [] at 0,-5 42x15
        \\  label 'Line 2' [] at 0,10 42x15
        \\  label 'Line 3' [] at 0,25 42x15
        \\  label 'Line 4' [] at 0,40 42x15
        \\
    );
}

/// A line, a sticky header and four more lines in a scroll container 40
/// high.
const StickyLines = struct {
    pub const Props = struct {};

    pub fn render(_: *StickyLines, ui: *Ui, _: Props) !void {
        const list = ui.scroll(.{ .id = .named("lines"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 } });
        defer ui.close(list);
        ui.print("Line 0", .{}, .{});
        {
            const head = ui.open(.{ .position = .sticky, .inset = &.{ .top = .{ .fixed = 0 } } });
            defer ui.close(head);
            ui.print("Head", .{}, .{});
        }
        for (1..5) |line| ui.print("Line {d}", .{line}, .{});
    }
};

test "a sticky element's node stands where its inset holds it through a scroll" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const scrolled = try harness.openWindow(StickyLines, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    try scrolled.enableAccessibility();
    try scrolled.scroll(.{ .id = .named("lines") }, .{ .y = 20 });
    // The header lies 15 down, and the scroll would show it 5 above the
    // top, where its inset holds it at 0.
    try scrolled.expectAccessible(
        \\window '' [active] at 0,0 100x100
        \\  label 'Line 0' [] at 0,-20 42x15
        \\  label 'Head' [] at 0,0 28x15
        \\  label 'Line 1' [] at 0,10 42x15
        \\  label 'Line 2' [] at 0,25 42x15
        \\  label 'Line 3' [] at 0,40 42x15
        \\  label 'Line 4' [] at 0,55 42x15
        \\
    );
}

test "a tool that stops listening hears nothing, and one that starts again reads the whole tree" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const counter = try openCounter(&harness);
    try counter.enableAccessibility();
    try testing.expectEqual(1, counter.lastFrame().stats.views_rendered);
    try testing.expectEqual(3, counter.lastFrame().accessibility_nodes);
    try counter.disableAccessibility();
    const updates = counter.window.accessibility.updates;

    try counter.click(.{ .id = .named("increment") });
    try testing.expectEqual(updates, counter.window.accessibility.updates);
    try testing.expectEqual(0, counter.window.core.tapeOf(Core.root).accessibles.items.len);

    // Every view renders again for the tool that comes back.
    try counter.enableAccessibility();
    try testing.expectEqual(1, counter.lastFrame().stats.views_rendered);
    try testing.expectEqual(3, counter.lastFrame().accessibility_nodes);
    try counter.expectAccessible(
        \\window '' [active] at 0,0 300x200
        \\  label 'Clicked 1 times' [] at 0,71 135x19
        \\  button 'Increment' [focusable,focused] at 0,102 87x27 actions=click,focus
        \\
    );
}

test "a tool moves the focus to a node that takes it, and asks in vain of one that does not" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const named = try harness.openWindow(Named, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try named.enableAccessibility();
    try named.invoke(.{ .role = .check_box, .name = "Dark" }, .focus);
    try testing.expect(try named.isFocused(.{ .id = .named("dark") }));
    try testing.expectEqual(try named.findAccessible(.{ .role = .check_box, .name = "Dark" }), named.window.accessibility.tree.focus);
    try testing.expectEqual(0, named.lastFrame().stats.views_rendered);

    // The button takes no focus, and the label is no element that acts.
    try named.invoke(.{ .role = .button, .name = "Save all" }, .focus);
    try named.invoke(.{ .role = .label, .name = "Before" }, .click);
    try testing.expect(try named.isFocused(.{ .id = .named("dark") }));
    try testing.expectEqual(0, named.lastFrame().stats.event_passes);
}

test "an update that does not reach the provider makes the next one hold every node" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const panels = try harness.openWindow(Panels, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try panels.enableAccessibility();
    panels.window.accessibility.refusals = 1;
    try testing.expectError(error.OutOfMemory, panels.click(.{ .id = .named("add"), .in = .index('b') }));
    try testing.expectEqual(0, panels.window.accessibility.tree.count());

    try panels.settle();
    try testing.expectEqual(0, panels.lastFrame().stats.views_rendered);
    try testing.expectEqual(8, panels.lastFrame().accessibility_nodes);
    try testing.expectEqual(8, panels.window.accessibility.tree.count());
    _ = try panels.findAccessible(.{ .role = .label, .name = "Panel b 1" });
    _ = try panels.findAccessible(.{ .role = .label, .name = "Panel a 0" });
}

/// A view mounted in a slot with padding that describes nothing, inside an
/// element with padding.
const Wrapped = struct {
    pub const Props = struct {};

    pub fn render(_: *Wrapped, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .padding = .all(10) });
        defer ui.close(root);
        _ = ui.mount(Inner, .{}, .{ .id = .named("inner"), .padding = .all(3) });
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            ui.write("Inside", .{});
        }
    };
};

test "a mounted view whose slot describes nothing is a generic node, and its nodes sit where the slot puts them" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const wrapped = try harness.openWindow(Wrapped, .{}, .{ .size = .{ .w = 100, .h = 50 } });
    try wrapped.enableAccessibility();
    try wrapped.expectAccessible(
        \\window '' [active] at 0,0 100x50
        \\  generic '' [] at 10,10 48x21
        \\    label 'Inside' [] at 13,13 42x15
        \\
    );
    const tree = &wrapped.window.accessibility.tree;
    const inner = tree.parentOf(try wrapped.findAccessible(.{ .role = .label, .name = "Inside" })).?;
    try testing.expectEqual(geometry.Point{ .x = 13, .y = 13 }, tree.get(inner).?.origin);
    try testing.expectEqual(geometry.Rect{ .w = 42, .h = 15 }, tree.get(tree.get(inner).?.children[0]).?.bounds);
}

test "a resize that runs no body sends the nodes of the views it lays out" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const counter = try openCounter(&harness);
    try counter.enableAccessibility();
    try counter.act(&.{.{ .resize = .{ .size = .{ .w = 300, .h = 300 }, .scale = 1 } }});
    try testing.expectEqual(0, counter.lastFrame().stats.views_rendered);
    try testing.expectEqual(3, counter.lastFrame().accessibility_nodes);
    try counter.expectAccessible(
        \\window '' [active] at 0,0 300x300
        \\  label 'Clicked 0 times' [] at 0,121 135x19
        \\  button 'Increment' [focusable] at 0,152 87x27 actions=click,focus
        \\
    );
}
