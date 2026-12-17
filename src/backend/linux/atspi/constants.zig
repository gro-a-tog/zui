//! AT-SPI's numbering of roles and states, and how a node of zui's tree maps
//! onto it. The numbers are those of `AtspiRole` and `AtspiStateType` in
//! at-spi2-core's `atspi-constants.h`, version 2.58, where a tool reads
//! them: a role is a `u32` on the wire, and the states are a set of bits
//! sent as two `u32`. The names are what `GetRoleName` answers and what a
//! `StateChanged` signal carries, which libatspi turns into an event name
//! such as `object:state-changed:focused`.
//!
//! Named constants with their wire values, as std/os/linux.zig keeps
//! the kernel's.

const std = @import("std");

const zui = @import("zui");
const accessibility = zui.accessibility;

/// A role as AT-SPI numbers it. Only the roles a zui node maps to are here.
pub const Role = enum(u32) {
    alert = 2,
    check_box = 7,
    dialog = 16,
    frame = 23,
    image = 27,
    label = 29,
    list = 31,
    list_item = 32,
    menu = 33,
    menu_bar = 34,
    menu_item = 35,
    page_tab = 37,
    page_tab_list = 38,
    panel = 39,
    password_text = 40,
    progress_bar = 42,
    button = 43,
    radio_button = 44,
    scroll_pane = 49,
    separator = 50,
    slider = 51,
    status_bar = 54,
    table = 55,
    table_cell = 56,
    toggle_button = 62,
    tool_bar = 63,
    tool_tip = 64,
    tree = 65,
    paragraph = 73,
    application = 75,
    entry = 79,
    heading = 83,
    link = 88,
    table_row = 90,
    tree_item = 91,
    grouping = 99,

    /// The name `GetRoleName` answers, as libatspi names the role: its
    /// words in lower case, apart.
    pub fn name(role: Role) []const u8 {
        return switch (role) {
            inline else => |tag| comptime spaced(@tagName(tag)),
        };
    }
};

/// The AT-SPI role of a zui node of `role`.
pub fn roleOf(role: accessibility.Role) Role {
    return switch (role) {
        .window => .frame,
        .generic => .panel,
        .group => .grouping,
        .label => .label,
        .heading => .heading,
        .paragraph => .paragraph,
        .button => .button,
        .toggle_button => .toggle_button,
        .check_box => .check_box,
        .radio_button => .radio_button,
        .link => .link,
        .image => .image,
        .text_input => .entry,
        .password_input => .password_text,
        .slider => .slider,
        .progress_bar => .progress_bar,
        .scroll_area => .scroll_pane,
        .list => .list,
        .list_item => .list_item,
        .table => .table,
        .row => .table_row,
        .cell => .table_cell,
        .tree => .tree,
        .tree_item => .tree_item,
        .tab_list => .page_tab_list,
        .tab => .page_tab,
        .tab_panel => .panel,
        .menu_bar => .menu_bar,
        .menu => .menu,
        .menu_item => .menu_item,
        .toolbar => .tool_bar,
        .dialog => .dialog,
        // Core-AAM 1.2 maps ARIA's `alertdialog` to ROLE_ALERT.
        .alert_dialog => .alert,
        .alert => .alert,
        .status => .status_bar,
        .tooltip => .tool_tip,
        .separator => .separator,
    };
}

/// Whether a node of `role` shows text that the `Text` interface reads,
/// which for every such role here is its name.
pub fn hasText(role: accessibility.Role) bool {
    return switch (role) {
        .label, .heading, .paragraph => true,
        else => false,
    };
}

/// The states of AT-SPI, one bit each, in the order of `AtspiStateType`, so
/// that the set read as a `u64` is what `GetState` sends.
pub const States = bitpack struct(u64) {
    invalid: bool = false,
    active: bool = false,
    armed: bool = false,
    busy: bool = false,
    checked: bool = false,
    collapsed: bool = false,
    defunct: bool = false,
    editable: bool = false,
    enabled: bool = false,
    expandable: bool = false,
    expanded: bool = false,
    focusable: bool = false,
    focused: bool = false,
    has_tooltip: bool = false,
    horizontal: bool = false,
    iconified: bool = false,
    modal: bool = false,
    multi_line: bool = false,
    multiselectable: bool = false,
    @"opaque": bool = false,
    pressed: bool = false,
    resizable: bool = false,
    selectable: bool = false,
    selected: bool = false,
    sensitive: bool = false,
    showing: bool = false,
    single_line: bool = false,
    stale: bool = false,
    transient: bool = false,
    vertical: bool = false,
    visible: bool = false,
    manages_descendants: bool = false,
    indeterminate: bool = false,
    required: bool = false,
    truncated: bool = false,
    animated: bool = false,
    invalid_entry: bool = false,
    supports_autocompletion: bool = false,
    selectable_text: bool = false,
    is_default: bool = false,
    visited: bool = false,
    checkable: bool = false,
    has_popup: bool = false,
    read_only: bool = false,
    _: u20 = 0,

    pub fn bits(states: States) u64 {
        return @bitCast(states);
    }

    /// The name a `StateChanged` signal carries for the state of bit
    /// `index`, as libatspi names it: its words apart, joined by hyphens.
    pub fn nameOf(index: u6) []const u8 {
        const names = comptime names: {
            const fields = @typeInfo(States).@"struct".field_names;
            var all: [fields.len - 1][]const u8 = undefined;
            for (fields[0 .. fields.len - 1], &all) |field, *out| out.* = hyphenated(field);
            break :names all;
        };
        return names[index];
    }
};

/// The AT-SPI states of a zui node. Every node is shown, visible and,
/// unless it is disabled, enabled and sensitive. The node of a window is
/// active while the window has the keyboard's focus, which its own state
/// `active` says.
pub fn statesOf(node: *const accessibility.Node, is_focused: bool) States {
    const disabled = node.states.contains(.disabled);
    return .{
        .active = node.states.contains(.active),
        .enabled = !disabled,
        .sensitive = !disabled,
        .showing = true,
        .visible = true,
        .checkable = node.states.contains(.checkable),
        .checked = node.states.contains(.checked),
        .indeterminate = node.states.contains(.mixed),
        .expandable = node.states.contains(.expandable),
        .expanded = node.states.contains(.expanded),
        .collapsed = node.states.contains(.expandable) and !node.states.contains(.expanded),
        .focusable = node.states.contains(.focusable),
        .focused = is_focused,
        .selectable = node.states.contains(.selectable),
        .selected = node.states.contains(.selected),
        .modal = node.states.contains(.modal),
    };
}

/// The name of an action, as `Action.GetName` answers and a tool asks for
/// it, which are those AccessKit gives.
pub fn actionName(action: accessibility.Action) []const u8 {
    return switch (action) {
        .click => "click",
        .focus => "focus",
    };
}

fn spaced(comptime tag: []const u8) []const u8 {
    comptime {
        var text: [tag.len]u8 = tag[0..tag.len].*;
        std.mem.replaceScalar(u8, &text, '_', ' ');
        const final = text;
        return &final;
    }
}

fn hyphenated(comptime tag: []const u8) []const u8 {
    comptime {
        var text: [tag.len]u8 = tag[0..tag.len].*;
        std.mem.replaceScalar(u8, &text, '_', '-');
        const final = text;
        return &final;
    }
}

const testing = std.testing;

test "the numbers the probe and libatspi agree on" {
    try testing.expectEqual(23, @backingInt(Role.frame));
    try testing.expectEqual(29, @backingInt(Role.label));
    try testing.expectEqual(43, @backingInt(Role.button));
    try testing.expectEqual(75, @backingInt(Role.application));
    try testing.expectEqualStrings("button", Role.button.name());
    try testing.expectEqualStrings("check box", Role.check_box.name());
    try testing.expectEqualStrings("page tab list", Role.page_tab_list.name());
}

test "a state's bit is its place in AtspiStateType" {
    try testing.expectEqual(1 << 1, (States{ .active = true }).bits());
    try testing.expectEqual(1 << 12, (States{ .focused = true }).bits());
    try testing.expectEqual(1 << 30, (States{ .visible = true }).bits());
    try testing.expectEqual(1 << 43, (States{ .read_only = true }).bits());
    try testing.expectEqualStrings("focused", States.nameOf(12));
    try testing.expectEqualStrings("manages-descendants", States.nameOf(31));
    try testing.expectEqualStrings("read-only", States.nameOf(43));
}

test "a button that has the focus" {
    var node: accessibility.Node = .{ .id = @fromBackingInt(3), .role = .button };
    node.states.insert(.focusable);
    const states = statesOf(&node, true);
    try testing.expect(states.focusable and states.focused and states.enabled and states.sensitive);
    try testing.expect(!states.active);
    node.states.insert(.disabled);
    try testing.expect(!statesOf(&node, false).enabled);
}

test "a password input is ROLE_PASSWORD_TEXT" {
    try testing.expectEqual(40, @backingInt(roleOf(.password_input)));
    try testing.expectEqualStrings("password text", roleOf(.password_input).name());
}

test "an alert dialog is ROLE_ALERT, and modal" {
    var node: accessibility.Node = .{ .id = @fromBackingInt(4), .role = .alert_dialog, .name = "Delete the file?" };
    node.states.insert(.modal);
    try testing.expectEqual(Role.alert, roleOf(node.role));
    try testing.expect(statesOf(&node, false).modal);
    node.states.remove(.modal);
    try testing.expect(!statesOf(&node, false).modal);
}
