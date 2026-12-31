//! A page as it was when a check asked something of it, in one window, with a
//! copy of the part of the page around the check's element for each text that
//! the check names. A copy that moves shows its first style in one frame and
//! its last in the next, where the clock has not moved: a page gives the motion
//! a delay that puts it halfway. Modelled on std/testing/Smith.zig, which stands
//! between a test and what it draws on.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const animation = zui.animation;
const css = zui.css;
const Style = css.cascade.Style;
const Styles = css.cascade.Styles;
const Rules = css.cascade.Rules;
const Document = @import("../Document.zig");
const Dom = @import("../Dom.zig");
const Page = @import("../Page.zig");
const declare = @import("../declare.zig");
const namespaces = @import("../namespaces.zig");
const run = @import("../run.zig");
const elsewhere = @import("elsewhere.zig");
const meaning = @import("meaning.zig");
const plain = @import("plain.zig");
const texts = @import("texts.zig");
const used = @import("used.zig");
const paint = zui.style.paint;
const Contour = paint.Contour;
const Tolerance = meaning.Tolerance;

/// Where a page is read from.
pub const Source = struct { gpa: Allocator, io: Io, root: Io.Dir, path: []const u8 };

pub const CopyError = Allocator.Error || error{ NoCopy, NoContainer };

/// What zui does with a declaration.
pub const Taken = enum {
    taken,
    /// It knows no property of the name.
    unknown,
    refused,
    /// Its element shows nothing.
    absent,
};

/// A look at what two copies compute.
pub const View = enum {
    /// What the cascade computes, with what other parts of zui read from the
    /// sheet itself.
    cascade,
    /// What the window holds once the restyle and the layout had it.
    shown,
    /// The same, with each share of a box as the pixels it comes to.
    used,
    /// What the element hands down.
    handed,
    /// Where the element and what is inside it stand.
    layout,
    /// What a motion shows.
    moved,
    /// What the element has of the property itself, or takes from around it.
    inherited,
};

/// A copy of the part of the page that holds an element.
pub const Copy = struct {
    node: Dom.Index,
    /// The declarations that follow the first ones, for a copy that moves.
    then: ?[]const u8 = null,
    /// Whether its last declaration is `revert-layer`, which `Page` carries out
    /// and then leaves out.
    is_rolled_back: bool = false,
    /// The place of the element on the tape, or null where it shows nothing.
    tape: ?u32 = null,
    /// The rule that its declarations became, or null for none.
    rule: ?u32 = null,
    /// What the cascade computes, and what the window then holds.
    computed: Style = undefined,
    shown: Style = undefined,
    handed: zui.style.Inherited.Resolved = undefined,
    matrix: zui.space.Mat4 = .identity,
    /// The caret and the accent color that a control in it takes.
    controls: Styles.ControlColors = .{},
    /// What it shows of the two that the layers of its parents say too.
    visibility: zui.style.Visibility = .visible,
    pointer_events: zui.style.PointerEvents = .auto,
    /// The radii that paint reads, as `cornersOf` gives them.
    corners: [4][4]f32 = undefined,
    basis: used.Basis = undefined,

    /// The one of `controls` that `name`, one of `Rules.control_colors`, sets.
    fn controlColor(copy: *const Copy, name: []const u8) ?zui.geometry.Color {
        return if (std.mem.eql(u8, name, "caret-color")) copy.controls.caret else copy.controls.accent;
    }
};

/// The properties that a motion writes where the layout and the paint read them.
/// Any other stands as the cascade has it.
const moved_properties: std.EnumSet(Style.Property) = found: {
    @setEvalBranchQuota(200_000);
    var set: std.EnumSet(Style.Property) = .empty;
    for (std.enums.values(Style.Property)) |property| {
        const name = @tagName(property);
        const is_named = @hasField(zui.style.Animatable, name) or css.Motions.Stepped.all.contains(property);
        if (is_named or css.Motions.isMoved(property)) set.insert(property);
    }
    break :found set;
};

/// The most frames a page is declared in before it stands, as `run.zig` has it.
const max_passes = 4;

pub fn Stage(comptime Backend: type) type {
    return struct {
        const Self = @This();
        const Window = zui.Window(Backend);
        const Core = @FieldType(Window, "core");

        arena: Allocator,
        source: Source,
        text_options: zui.text.System(Backend.Text).Options,
        dom: Dom,
        copies: std.ArrayList(Copy) = .empty,
        by_key: std.array_hash_map.String(void) = .empty,
        /// What the page has in its body, and the copy of one of those that
        /// `wholeWith` made last.
        parts: []const Dom.Index = &.{},
        counted: ?Dom.Index = null,
        /// The last copy of each part of the page, by the part.
        last: std.array_hash_map.Auto(Dom.Index, Dom.Index) = .empty,
        /// The element that stands for one in no page, and the one around the
        /// copies of the page's template.
        loose: ?Dom.Index = null,
        moving: ?Dom.Index = null,
        /// Rules beside the page's own.
        rules_added: std.ArrayList(u8) = .empty,
        /// What `isKnown` found, by the property.
        known: std.array_hash_map.String(bool) = .empty,
        /// What `supports` found, by the declaration.
        supported: std.array_hash_map.String(bool) = .empty,

        page: Page = undefined,
        plan: declare.Plan = undefined,
        context: void = {},
        window: Window = undefined,
        /// Why the cascade skips each declaration, or null where it does not.
        skips: []const ?Rules.Skipped.Reason = &.{},
        /// Whether each declaration waits for an element to compute it.
        waits: []const bool = &.{},

        pub fn init(arena: Allocator, source: Source, text_options: zui.text.System(Backend.Text).Options, state: *const Document) Allocator.Error!Self {
            var stage: Self = .{ .arena = arena, .source = source, .text_options = text_options, .dom = try .init(arena, state) };
            const body = stage.bodyOf() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.NoCopy, error.NoContainer => return stage,
            };
            var parts: std.ArrayList(Dom.Index) = .empty;
            var child = stage.dom.firstChild(body);
            while (child) |node| : (child = stage.dom.next(node)) try parts.append(arena, node);
            stage.parts = parts.items;
            return stage;
        }

        pub fn deinit(stage: *Self) void {
            stage.window.deinit();
            stage.page.deinit();
        }

        // The copies.

        fn bodyOf(stage: *Self) CopyError!Dom.Index {
            const dom = &stage.dom;
            const root = dom.root orelse return error.NoCopy;
            var child = dom.firstChild(root);
            while (child) |node| : (child = dom.next(node)) if (dom.isHtml(node, "body")) return node;
            // A script of the head runs before the parser meets the body.
            const made = try dom.createElement("body");
            dom.insert(made, root, null) catch return error.NoCopy;
            return made;
        }

        /// A `div` at the end of the body, once.
        fn boxIn(stage: *Self, kept: *?Dom.Index) CopyError!Dom.Index {
            if (kept.*) |node| return node;
            const made = try stage.dom.createElement("div");
            stage.dom.insert(made, try stage.bodyOf(), null) catch return error.NoCopy;
            kept.* = made;
            return made;
        }

        /// The element that stands for a new `div` that a page puts nowhere.
        pub fn looseOf(stage: *Self) CopyError!Dom.Index {
            return stage.boxIn(&stage.loose);
        }

        /// The copy in which `target` declares `style` and `#container`, around
        /// it, declares `around` after its own.
        pub fn copyOf(stage: *Self, target: Dom.Index, style: []const u8, around: ?[]const u8) CopyError!u32 {
            const arena = stage.arena;
            const key = try arena.print("{d}\x00{s}\x00{s}", .{ target, style, around orelse "\x01" });
            const entry = try stage.by_key.getOrPut(arena, key);
            if (entry.found_existing) return @intCast(entry.index);
            errdefer _ = stage.by_key.pop();
            const dom = &stage.dom;
            const body = try stage.bodyOf();
            var part = target;
            while (true) {
                const up = dom.parentOf(part) orelse return error.NoCopy;
                if (up == body) break;
                part = up;
            }
            // A copy beside others stands at another place among its siblings.
            const is_counted = std.mem.find(u8, style, "sibling-") != null;
            const made = if (is_counted) try stage.wholeWith(part) else try dom.clone(part, true);
            const own = if (is_counted) stage.counted.? else made;
            const node = counterpart(dom, part, own, target);
            if (around) |declarations| {
                const container = counterpart(dom, part, own, containerOf(dom, part, target) orelse return error.NoContainer);
                try dom.setAttribute(container, "style", try arena.print("{s}; {s}", .{ dom.attribute(container, "style") orelse "", declarations }));
            }
            try dom.setAttribute(node, "style", style);
            const before = try stage.last.getOrPut(arena, part);
            dom.insert(made, body, dom.next(if (before.found_existing) before.value_ptr.* else part)) catch return error.NoCopy;
            before.value_ptr.* = made;
            try stage.copies.append(arena, .{ .node = node, .is_rolled_back = std.ascii.endsWithIgnoreCase(style, ": revert-layer") });
            return @intCast(entry.index);
        }

        /// A `div` with a copy of everything that the page has in `body`, the one
        /// of `part` in `counted`.
        fn wholeWith(stage: *Self, part: Dom.Index) CopyError!Dom.Index {
            const dom = &stage.dom;
            const made = try dom.createElement("div");
            stage.counted = null;
            for (stage.parts) |other| {
                const copy = try dom.clone(other, true);
                if (other == part) stage.counted = copy;
                dom.insert(copy, made, null) catch return error.NoCopy;
            }
            if (stage.counted == null) {
                const copy = try dom.clone(part, true);
                stage.counted = copy;
                dom.insert(copy, made, null) catch return error.NoCopy;
            }
            return made;
        }

        /// The copy of the page's `#target-template` whose `.target` declares
        /// `first`, and then `then` where it is given, as
        /// `createTargetContainer` of `interpolation-testcommon.js` has it. A page
        /// without a template has an element named `name`. `needs_text` gives an
        /// element with nothing inside it a text, since a color shows only there.
        pub fn movingOf(stage: *Self, name: []const u8, needs_text: bool, first: []const u8, then: ?[]const u8) CopyError!u32 {
            return stage.comingOf(name, needs_text, first, then, null);
        }

        /// `movingOf` for one whose transitions start from the declarations `start`,
        /// in a rule inside `@starting-style`, where there are any.
        pub fn comingOf(stage: *Self, name: []const u8, needs_text: bool, first: []const u8, then: ?[]const u8, start: ?[]const u8) CopyError!u32 {
            const arena = stage.arena;
            const key = try arena.print("\x02{s}\x00{}\x00{s}\x00{s}\x00{s}", .{ name, needs_text, first, then orelse "\x01", start orelse "\x01" });
            const entry = try stage.by_key.getOrPut(arena, key);
            if (entry.found_existing) return @intCast(entry.index);
            errdefer _ = stage.by_key.pop();
            const dom = &stage.dom;
            const around = try stage.boxIn(&stage.moving);
            const found = withAttribute(dom, "id", "target-template");
            const container = try dom.createElement(if (found == null) name else "div");
            try dom.setAttribute(container, "class", "container");
            if (found) |template| {
                var child = dom.firstChild(template);
                while (child) |node| : (child = dom.next(node)) dom.insert(try dom.clone(node, true), container, null) catch return error.NoCopy;
            }
            const box = try dom.createElement("div");
            dom.insert(container, box, null) catch return error.NoCopy;
            dom.insert(box, around, null) catch return error.NoCopy;
            var target = container;
            var at = dom.after(container, container);
            while (at) |node| : (at = dom.after(node, container)) if (hasClass(dom, node, "target")) {
                target = node;
                break;
            };
            if (needs_text and dom.firstChild(target) == null) dom.insert(try dom.createText("T"), target, null) catch return error.NoCopy;
            // The page's own `actual` and `expected` only tell the two apart to
            // a person.
            try addClass(dom, arena, target, "target actual");
            try addClass(dom, arena, dom.parentOf(target).?, "parent");
            try dom.setAttribute(target, "style", first);
            if (start) |declarations| {
                const class = try arena.print("start-{d}", .{entry.index});
                try addClass(dom, arena, target, class);
                try stage.rules_added.print(arena, "@starting-style {{ .{s} {{ {s} }} }}\n", .{ class, declarations });
            }
            try stage.copies.append(arena, .{ .node = target, .then = then });
            return @intCast(entry.index);
        }

        fn addClass(dom: *Dom, arena: Allocator, node: Dom.Index, name: []const u8) Allocator.Error!void {
            try dom.setAttribute(node, "class", if (dom.attribute(node, "class")) |own| try arena.print("{s} {s}", .{ own, name }) else name);
        }

        fn hasClass(dom: *const Dom, node: Dom.Index, name: []const u8) bool {
            if (dom.kindOf(node) != .element) return false;
            var classes = std.mem.tokenizeAny(u8, dom.attribute(node, "class") orelse return false, " \t\n\r\x0c");
            while (classes.next()) |class| if (std.mem.eql(u8, class, name)) return true;
            return false;
        }

        fn withAttribute(dom: *const Dom, name: []const u8, value: []const u8) ?Dom.Index {
            const root = dom.root orelse return null;
            var at: ?Dom.Index = root;
            while (at) |node| : (at = dom.after(node, root)) {
                if (dom.kindOf(node) != .element) continue;
                if (std.mem.eql(u8, dom.attribute(node, name) orelse continue, value)) return node;
            }
            return null;
        }

        /// The node of the tree of `made`, a copy of that of `part`, that
        /// `node` is in the latter.
        fn counterpart(dom: *const Dom, part: Dom.Index, made: Dom.Index, node: Dom.Index) Dom.Index {
            var from: ?Dom.Index = part;
            var to: ?Dom.Index = made;
            while (from.? != node) {
                from = dom.after(from.?, part);
                to = dom.after(to.?, made);
            }
            return to.?;
        }

        fn containerOf(dom: *const Dom, part: Dom.Index, target: Dom.Index) ?Dom.Index {
            var at: ?Dom.Index = target;
            while (at) |node| : (at = if (node == part) null else dom.parentOf(node)) {
                if (dom.attribute(node, "id")) |id| if (std.mem.eql(u8, id, "container") and node != target) return node;
            }
            return null;
        }

        // The window.

        /// Shows the page with its copies, and reads what each computes.
        pub fn show(stage: *Self) !void {
            const arena = stage.arena;
            const source = stage.source;
            if (stage.rules_added.items.len != 0) if (stage.dom.root) |root| {
                // A sheet of the page, whose urls are relative to it.
                const sheet = try stage.dom.createElement("style");
                stage.dom.insert(try stage.dom.createText(stage.rules_added.items), sheet, null) catch return error.NoCopy;
                stage.dom.insert(sheet, root, null) catch return error.NoCopy;
            };
            const has_moves = for (stage.copies.items) |*copy| {
                if (copy.then != null) break true;
            } else false;
            const first = try stage.document();
            if (has_moves) {
                for (stage.copies.items) |*copy| if (copy.then) |style| try stage.dom.setAttribute(copy.node, "style", style);
                const then = stage.document() catch |err| {
                    var made = first;
                    made.deinit(source.gpa);
                    return err;
                };
                stage.page = try .initStages(source.gpa, source.io, source.root, source.path, &.{ .{ .document = first, .time = 0 }, .{ .document = then, .time = 0 } }, 0);
            } else stage.page = try .init(source.gpa, source.io, source.root, source.path, first);
            errdefer stage.page.deinit();
            const page = &stage.page;
            stage.plan = try .init(arena, if (has_moves) &page.earlier[0] else page);
            stage.window = try .initShared(source.gpa, source.io, &stage.context, declare.Root, .{ .plan = &stage.plan }, .{ .size = run.size, .background = .rgb(0xffffff) }, stage.text_options);
            const window = &stage.window;
            errdefer window.deinit();
            window.core.scene.images.dir = source.root;
            const agent = if (page.has_namespaces) namespaces.html_ua_sheet else run.ua_sheet;
            try window.setSheet(try std.mem.concat(arena, u8, &.{ agent, "\n", page.sheet }), null);
            try stage.settle();
            if (has_moves) {
                stage.plan = try .init(arena, page);
                // As an event does whose handler changes what the page shows.
                window.core.allowKeep(0);
                window.invalidate();
                try stage.settle();
            }
            try stage.read();
        }

        fn document(stage: *Self) !Document {
            return stage.dom.document(stage.source.gpa, stage.dom.root.?) catch |err| switch (err) {
                error.NoElement => unreachable,
                error.OutOfMemory => error.OutOfMemory,
            };
        }

        fn settle(stage: *Self) !void {
            const window = &stage.window;
            try window.frame();
            for (1..max_passes) |_| {
                if (!try stage.plan.update(stage.arena, &window.core)) break;
                window.invalidate();
                try window.frame();
            }
        }

        fn read(stage: *Self) !void {
            const arena = stage.arena;
            const core = &stage.window.core;
            const styles = core.styles.?;
            const sheet = &styles.rules.sheet;
            const page_document = &stage.page.document;

            const skips = try arena.alloc(?Rules.Skipped.Reason, sheet.declarations.len);
            @memset(skips, null);
            for (styles.rules.skipped) |skipped| skips[skipped.declaration] = skipped.reason;
            stage.skips = skips;
            const waits = try arena.alloc(bool, sheet.declarations.len);
            @memset(waits, false);
            for (styles.rules.contextual) |contextual| waits[contextual.declaration] = true;
            stage.waits = waits;
            const rules = try stage.styleRules();

            const places = try arena.alloc(Document.Index, stage.dom.nodes.items.len);
            @memset(places, std.math.maxInt(Document.Index));
            for (0..page_document.len()) |i| if (page_document.origin(@intCast(i))) |node| {
                places[node] = @intCast(i);
            };
            const tape = &core.views.items(.tape)[0];
            const nodes = tape.nodes.slice();
            for (stage.copies.items) |*copy| {
                const place = places[copy.node];
                if (place == std.math.maxInt(Document.Index)) continue;
                if (stage.page.styles.get(place)) |number| {
                    if (number < rules.len) copy.rule = rules[number];
                }
                const node = stage.plan.tape_nodes[place];
                if (node == declare.Plan.no_node) continue;
                copy.tape = node;
                const element: css.tree.Element = .{ .view = 0, .node = node };
                copy.computed = try compute(arena, styles, core, element);
                copy.shown = try zui.inspect.origins.computedOf(arena, core, element);
                if (tape.decorOf(node)) |decor| {
                    try showPlaces(arena, &copy.shown, &tape.decors.items[decor]);
                    try showImages(arena, &copy.shown, &tape.decors.items[decor]);
                    try showLayers(arena, &copy.shown, &tape.decors.items[decor]);
                    if (tape.decors.items[decor].effect.images) |images| try copy.shown.setBorderImages(arena, images);
                }
                if (tape.anchors()) |declared| if (declared.find(node)) |entry| try copy.shown.setRare(arena, .anchoring, entry.properties);
                if (tape.text_shadows) |shadows| try copy.shown.set(arena, .text_shadow, .{ .text_shadows = shadows.around(tape, node).list() });
                copy.handed = core.groups.get(styles.groupAt(0, node).?);
                const spacing = core.groups.spacingOf(copy.handed.spacing);
                try Styles.attachSpacing(&copy.shown, arena, &spacing);
                try copy.shown.set(arena, .font_family, .{ .font_family = copy.handed.font.family });
                try copy.shown.set(arena, .font_weight, .{ .weight = copy.handed.font.weight });
                try copy.shown.set(arena, .font_style, .{ .font_style = .{ .italic = copy.handed.font.italic, .oblique = spacing.variant.oblique } });
                try showLines(arena, &copy.shown, tape, node);
                try showColumns(arena, &copy.shown, tape, node);
                // What `currentcolor` is.
                copy.computed.color = copy.computed.color orelse copy.handed.color;
                copy.visibility = zui.visibility.visibilityUnder(tape, node, .visible);
                copy.pointer_events = if (zui.hit.isPassedOver(tape, node, .auto)) .none else .auto;
                if (movedColor(&core.scene.animations, tape, nodes.items(.key)[node])) |color| copy.shown.color = color;
                if (tape.transforms) |transforms| for (transforms.items) |*transform| {
                    if (transform.node == node) copy.matrix = animation.shownOf(&core.scene.animations, tape, transform);
                };
                copy.controls = styles.controlColorsOf(core, 0, node, copy.handed.color);
                copy.corners = cornersOf(tape, node);
                const rect = nodes.items(.rect)[node];
                const position = copy.computed.get(.position).position;
                const is_placed = position == .absolute or position == .fixed;
                var parent = nodes.items(.parent)[node];
                while (is_placed and parent != nodes.items(.parent)[parent]) : (parent = nodes.items(.parent)[parent]) {
                    const above = try compute(arena, styles, core, .{ .view = 0, .node = parent });
                    const will = above.get(.will_change).will_change;
                    if (above.get(.position).position != .static or will.contains_absolute or will.contains_fixed or will.transforms) break;
                }
                const around = nodes.items(.rect)[parent];
                const padding: zui.geometry.Edges = if (is_placed) .{} else nodes.items(.layout)[parent].padding;
                copy.basis = .{
                    .around = .{ .w = around.w - padding.left - padding.right, .h = around.h - padding.top - padding.bottom },
                    .own = .{ .w = rect.w, .h = rect.h },
                    .font_size = copy.handed.size,
                };
            }
        }

        /// Has `shown` say which lines the element at `node` has, and how far its
        /// underline moves, by what it declares or by what the nearest element
        /// around it does.
        fn showLines(arena: Allocator, shown: *Style, tape: *const zui.Tape, node: u32) Allocator.Error!void {
            const parents = tape.nodes.items(.parent);
            const declared = tape.decorations orelse return;
            var at = node;
            var under: zui.style.TextDecoration = .{ .line = .{} };
            while (true) : (at = parents[at]) {
                if (tape.decorOf(at)) |decor| {
                    const index = tape.decors.items[decor].effect.text_decoration;
                    if (index != 0) {
                        const own = declared.entries.items[index - 1].declared;
                        if (at == node) {
                            try shown.set(arena, .text_decoration_line, .{ .decoration_lines = own.line });
                            try shown.set(arena, .text_decoration_style, .{ .decoration_style = own.style });
                            try shown.set(arena, .text_decoration_thickness, .{ .decoration_thickness = own.thickness });
                        }
                        under.underline_offset = under.underline_offset orelse own.underline_offset;
                        under.underline_position = under.underline_position orelse own.underline_position;
                        under.skip_ink = under.skip_ink orelse own.skip_ink;
                    }
                }
                if (parents[at] == at) break;
            }
            try shown.set(arena, .text_underline_offset, .{ .underline_offset = under.underline_offset orelse .auto });
            try shown.set(arena, .text_underline_position, .{ .underline_position = under.underline_position orelse .auto });
            try shown.set(arena, .text_decoration_skip_ink, .{ .skip_ink = under.skip_ink orelse .auto });
        }

        /// Has `shown` say how the element at `node` breaks its content and how a
        /// table of it looks, by what its record for the layout holds, and by those
        /// of the nearest elements around it where it inherits.
        fn showColumns(arena: Allocator, shown: *Style, tape: *const zui.Tape, node: u32) Allocator.Error!void {
            const parents = tape.nodes.items(.parent);
            var columns: zui.style.columns.Columns = .{};
            var own = shown.rare(.table).*;
            var at = node;
            while (true) : (at = parents[at]) {
                const record = Style.Records.of(tape, at).flexbox orelse zui.Tape.RareLayout{ .node = at };
                const table = &record.table;
                if (table.has_border_collapse) own.border_collapse = own.border_collapse orelse table.border_collapse;
                if (table.has_caption_side) own.caption_side = own.caption_side orelse table.caption_side;
                if (table.has_empty_cells) own.empty_cells = own.empty_cells orelse table.empty_cells;
                const lengths = tape.lengthsOf(&record);
                if (lengths) |found| {
                    if (at == node) columns = found.columns;
                    columns.orphans = columns.orphans orelse found.columns.orphans;
                    columns.widows = columns.widows orelse found.columns.widows;
                }
                if (parents[at] == at) break;
            }
            columns.orphans = columns.orphans orelse 2;
            columns.widows = columns.widows orelse 2;
            own.border_collapse = own.border_collapse orelse .separate;
            own.caption_side = own.caption_side orelse .top;
            own.empty_cells = own.empty_cells orelse .show;
            try shown.setRare(arena, .table, own);
            try shown.setRare(arena, .columns, .of(&columns));
        }

        /// Has `shown` name the images that `decor` draws.
        fn showImages(arena: Allocator, shown: *Style, decor: *const zui.Tape.Decor) Allocator.Error!void {
            shown.gradient = decor.gradient;
            const layers = [_]struct { Style.Property, []const paint.Background }{
                .{ .background_image, decor.effect.backgrounds },
                .{ .mask_image, if (decor.effect.images) |images| images.mask else &.{} },
            };
            for (layers) |of| {
                const images = try arena.alloc(paint.Image, of[1].len);
                for (images, of[1]) |*image, *layer| image.* = layer.unplaced();
                try shown.set(arena, of[0], .{ .images = images });
            }
        }

        /// Has `shown` say of each layer that `decor` draws how it repeats, which
        /// box it fills and is placed in, and how it blends.
        fn showLayers(arena: Allocator, shown: *Style, decor: *const zui.Tape.Decor) Allocator.Error!void {
            const masks: []const paint.Background = if (decor.effect.images) |images| images.mask else &.{};
            try showParts(arena, shown, decor.effect.backgrounds, .{ .background_clip = .clip, .background_origin = .origin, .background_attachment = .attachment, .background_blend_mode = .blend });
            try showParts(arena, shown, masks, .{ .mask_clip = .clip, .mask_origin = .origin, .mask_mode = .mode, .mask_composite = .composite });
            for ([_]Style.Property{ .background_repeat, .mask_repeat }, [_][]const paint.Background{ decor.effect.backgrounds, masks }) |property, layers| {
                const repeats = try arena.alloc(std.meta.Child(@FieldType(Style.Value, "repeats")), layers.len);
                for (repeats, layers) |*repeat, *layer| repeat.* = .{ .x = layer.repeat_x, .y = layer.repeat_y };
                try shown.set(arena, property, .{ .repeats = repeats });
            }
        }

        /// Has each property that `parts` names list the field it gives of each of
        /// `layers`.
        fn showParts(arena: Allocator, shown: *Style, layers: []const paint.Background, comptime parts: anytype) Allocator.Error!void {
            inline for (@typeInfo(@TypeOf(parts)).@"struct".field_names) |name| {
                const field = @tagName(@field(parts, name));
                const list = try arena.alloc(@FieldType(paint.Background, field), layers.len);
                for (list, layers) |*part, *layer| part.* = @field(layer, field);
                try shown.set(arena, @field(Style.Property, name), .of([]const @FieldType(paint.Background, field), list));
            }
        }

        /// Has `shown` say where the layers of the background and of the mask and
        /// the picture that `decor` holds stand, and what `clip` cuts away, which a
        /// style read from it keeps elsewhere.
        fn showPlaces(arena: Allocator, shown: *Style, decor: *const zui.Tape.Decor) Allocator.Error!void {
            const layers = decor.effect.backgrounds;
            const positions = try arena.alloc(paint.AnyPosition, layers.len);
            const across = try arena.alloc(paint.AnyDistance, layers.len);
            const down = try arena.alloc(paint.AnyDistance, layers.len);
            const sizes = try arena.alloc(paint.LayerSize, layers.len);
            for (layers, positions, across, down, sizes) |*layer, *position, *x, *y, *size| {
                position.* = layer.place();
                x.* = position.x;
                y.* = position.y;
                size.* = layer.size;
            }
            try shown.set(arena, .background_position, .{ .positions = positions });
            try shown.set(arena, .background_position_x, .{ .layer_offsets = across });
            try shown.set(arena, .background_position_y, .{ .layer_offsets = down });
            try shown.set(arena, .background_size, .{ .layer_sizes = sizes });
            if (decor.effect.clip_path) |clip| if (clip.is_clip) try shown.set(arena, .clip, .{ .clip_path = clip });
            if (decor.effect.images) |images| if (images.mask.len != 0) {
                const places = try arena.alloc(paint.AnyPosition, images.mask.len);
                for (places, images.mask) |*place, *layer| place.* = layer.place();
                try shown.set(arena, .mask_position, .{ .positions = places });
            };
            const picture = decor.image orelse return;
            const at: paint.Position = .{
                .x = .{ .px = picture.position.x.fixed, .percent = picture.position.x.percent },
                .y = .{ .px = picture.position.y.fixed, .percent = picture.position.y.percent },
            };
            const given = if (decor.effect.images) |images| images.object_position else null;
            const seen = if (decor.effect.images) |images| images.view_box else null;
            try shown.set(arena, .object_view_box, .{ .basic_shape = seen });
            try shown.set(arena, .image_rendering, .{ .rendering = picture.rendering });
            try shown.set(arena, .image_orientation, .{ .turn = if (decor.effect.images) |images| images.turn else .from_image });
            try shown.set(arena, .object_position, .{ .place = if (given) |place| place.* else .of(at) });
        }

        /// The two radii of each corner of element `node`, in the order of
        /// `geometry.Corners`, each in a box of a width and a height of 100 and in
        /// one of 1000, which tell a length from a percentage.
        fn cornersOf(tape: *const zui.Tape, node: u32) [4][4]f32 {
            const box = tape.nodes.items(.paint)[node].radius;
            const own: [4]f32 = .{ box.top_left, box.top_right, box.bottom_right, box.bottom_left };
            const contour: ?Contour = if (tape.decorOf(node)) |decor| if (tape.decors.items[decor].effect.images) |images| images.contour else null else null;
            var corners: [4][4]f32 = undefined;
            for (&corners, own, 0..) |*corner, px, i| {
                const given: Contour.AnyRadius = if (contour) |shape| shape.radii[i] else .box;
                corner.* = switch (given) {
                    .box => @splat(px),
                    .radius => |radius| .{ radius.x.resolve(100), radius.y.resolve(100), radius.x.resolve(1000), radius.y.resolve(1000) },
                    .calculated => |radius| .{ radius.x.resolve(100), radius.y.resolve(100), radius.x.resolve(1000), radius.y.resolve(1000) },
                };
                for (corner) |*length| length.* = @max(0, length.*);
            }
            return corners;
        }

        /// The rule of the window's sheet that each `style` attribute became, by
        /// its number, or null for one that became none.
        fn styleRules(stage: *Self) Allocator.Error![]const ?u32 {
            const sheet = &stage.window.core.styles.?.rules.sheet;
            var rules: std.ArrayList(?u32) = .empty;
            const start = "[" ++ Page.style_attribute ++ "=\"";
            for (sheet.rules, 0..) |rule, i| {
                if (rule.kind != .style or rule.prelude.len() == 0) continue;
                const prelude = sheet.source[sheet.tokens[rule.prelude.start].loc.start..sheet.tokens[rule.prelude.end - 1].loc.end];
                if (!std.mem.startsWith(u8, prelude, start)) continue;
                const digits = prelude[start.len..std.mem.findScalarPos(u8, prelude, start.len, '"').?];
                const number = std.fmt.parseInt(u32, digits, 10) catch continue;
                while (rules.items.len <= number) try rules.append(stage.arena, null);
                rules.items[number] = @intCast(i);
            }
            return rules.items;
        }

        /// The color that a motion of the element with `key` gives its text, or
        /// null where none does.
        fn movedColor(table: *const animation.Table, tape: *const zui.Tape, key: zui.Tape.Key) ?zui.geometry.Color {
            const shown = if (animation.isHeld(table, key, .initOne(.color))) animation.heldColor(table, tape, key) else moving: {
                const entry = table.entries.getPtr(.{ .element = key, .property = .color }) orelse return null;
                break :moving entry.value.property.at(table.now);
            };
            return if (shown.class == .discrete) null else animation.colorOf(shown.vector, 0);
        }

        /// What the cascade computes for `element`, before the restyle turns it
        /// into what the layout takes.
        fn compute(arena: Allocator, styles: *Styles, core: *const Core, element: css.tree.Element) Allocator.Error!Style {
            var entries: std.ArrayList(u32) = .empty;
            for (styles.matched.rulesOf(element)) |entry| if (styles.isApplying(core, element, entry)) try entries.append(arena, entry);
            const declared = try styles.bodyDeclared(core, arena, element);
            const above = css.tree.parent(core, element);
            const around: zui.style.Inherited.Resolved = if (above) |up| core.groups.get(styles.groupAt(up.view, up.node).?) else .{};
            var parent: Styles.Parent = .init(styles, core, element, around, styles.customsOf(element));
            parent.arena = arena;
            // What an element takes from around it past the text groups.
            const text_align = if (above != null and styles.rules.sets.contains(.text_align)) (try compute(arena, styles, core, above.?)).text_align else .start;
            const own: Styles.Own = .init(.empty, text_align);
            parent.own = &own;
            var computed: Style = undefined;
            try Styles.cascade(&styles.rules, entries.items, &declared, &parent, &computed);
            if (parent.failure) |failure| return failure;
            return computed;
        }

        // What zui takes.

        /// The last declaration of `property` that `copy` makes, or null where
        /// zui's parser kept none.
        pub fn declarationIn(stage: *const Self, copy: *const Copy, property: []const u8) ?u32 {
            const sheet = &stage.window.core.styles.?.rules.sheet;
            const rule = sheet.rules[copy.rule orelse return null];
            const name = css.properties.lookup(property) orelse return null;
            var at = rule.declarations.end;
            while (at > rule.declarations.start) {
                at -= 1;
                const declaration = sheet.declarations[at];
                if (declaration.property != name) continue;
                switch (name) {
                    .custom, .vendor, .descriptor => {},
                    else => return at,
                }
                if (std.ascii.eqlIgnoreCase(sheet.tokens[declaration.name].loc.slice(sheet.source), property)) return at;
            }
            return null;
        }

        /// What zui does with the value that `copy` gives `property`.
        pub fn takes(stage: *Self, copy: *const Copy, property: []const u8) Allocator.Error!Taken {
            if (!try stage.isKnown(property)) return .unknown;
            if (copy.tape == null) return .absent;
            const at = stage.declarationIn(copy, property) orelse return if (copy.is_rolled_back) .taken else .refused;
            // One that waits is invalid too where no element could compute it.
            return switch (stage.skips[at] orelse return if (!stage.waits[at] or try stage.supports(property, stage.textOf(at))) .taken else .refused) {
                .custom, .context => .taken,
                .value, .condition, .starting => .refused,
                .property => if (elsewhere.isRead(stage.window.core.styles.?, at) or try stage.supports(property, stage.textOf(at))) .taken else .refused,
            };
        }

        fn textOf(stage: *const Self, at: u32) []const u8 {
            const sheet = &stage.window.core.styles.?.rules.sheet;
            const value = sheet.declarations[at].value;
            return if (value.start == value.end) "" else sheet.source[sheet.tokens[value.start].loc.start..sheet.tokens[value.end - 1].loc.end];
        }

        /// Whether zui knows the property `name`, and does something with it: its
        /// cascade lists each other one among the errors of the sheet.
        pub fn isKnown(stage: *Self, name: []const u8) Allocator.Error!bool {
            const property = css.properties.lookup(name) orelse return false;
            if (property == .custom) return true;
            if (property == .vendor or property == .descriptor) return false;
            const arena = stage.arena;
            const entry = try stage.known.getOrPut(arena, name);
            if (entry.found_existing) return entry.value_ptr.*;
            errdefer _ = stage.known.pop();
            const rules = try arena.create(Rules);
            try rules.init(arena, try arena.print("a {{ {s}: initial }}", .{name}), null);
            entry.value_ptr.* = for (rules.sheet.errors) |one| {
                if (one.tag == .unmapped_property) break false;
            } else true;
            return entry.value_ptr.*;
        }

        /// What `@supports (name: value)` says.
        pub fn supports(stage: *Self, name: []const u8, value: []const u8) Allocator.Error!bool {
            const arena = stage.arena;
            if (!try texts.isValue(arena, value)) return false;
            const entry = try stage.supported.getOrPut(arena, try arena.print("{s}:{s}", .{ name, value }));
            if (entry.found_existing) return entry.value_ptr.*;
            errdefer _ = stage.supported.pop();
            const source = try std.mem.concatWithSentinel(arena, u8, &.{ "@supports (", name, ":", value, ") { a { top: 0 } }" }, 0);
            const sheet: css.Sheet = try .parseRecovering(arena, source);
            entry.value_ptr.* = sheet.rules.len == 2 and try Rules.Supports.decide(arena, &sheet, 0);
            return entry.value_ptr.*;
        }

        // What the copies say.

        /// Whether `a` and `b` mean the same in `view`. `property` is what the
        /// check is about.
        pub fn isSame(stage: *Self, view: View, a: *const Copy, b: *const Copy, property: []const u8, tolerance: Tolerance) Allocator.Error!bool {
            if (a == b) return true;
            switch (view) {
                .cascade => return try stage.isSameStyle(&a.computed, &b.computed, property, tolerance) and std.mem.eql(u8, try stage.apartOf(a, property), try stage.apartOf(b, property)),
                .shown => return stage.isSameStyle(&a.shown, &b.shown, property, tolerance),
                .used => {
                    if (!std.mem.eql(u8, try stage.apartAs(a, property, .resolved), try stage.apartAs(b, property, .resolved))) return false;
                    for (std.enums.values(Style.Property)) |part| {
                        if (try stage.isSameProperty(&a.computed, &b.computed, part, tolerance)) continue;
                        if (!stage.isSameLength(a, b, part, a.computed.get(part), b.computed.get(part))) return false;
                    }
                    return true;
                },
                .handed => {
                    var x = a.handed;
                    var y = b.handed;
                    x.spacing = .none;
                    y.spacing = .none;
                    const groups = &stage.window.core.groups;
                    return meaning.isNear(x, y, tolerance) and meaning.isNear(groups.spacingOf(a.handed.spacing), groups.spacingOf(b.handed.spacing), tolerance);
                },
                .layout => return stage.isSameLayout(a, b),
                .inherited => {
                    for (Style.propertiesOf(property)) |part| {
                        const x = try stage.inheritedOf(a, part);
                        const y = try stage.inheritedOf(b, part);
                        // The tape says of a box no more than that it scrolls.
                        if (isScroller(x.get(part)) and isScroller(y.get(part))) continue;
                        if (!try stage.isSameProperty(&x, &y, part, tolerance)) return false;
                    }
                    return true;
                },
                .moved => {
                    if (Rules.controlColorOf(property)) |name| return meaning.isNear(a.controlColor(name), b.controlColor(name), tolerance);
                    if (isTransform(property)) return meaning.isNear(a.matrix, b.matrix, .{ .absolute = @max(tolerance.absolute, 0.01) });
                    for (Style.propertiesOf(property)) |part| switch (part) {
                        .visibility => if (a.visibility != b.visibility) return false,
                        .pointer_events => if (a.pointer_events != b.pointer_events) return false,
                        .radius => if (!meaning.isNear(a.corners, b.corners, tolerance)) return false,
                        .radius_top_left, .radius_top_right, .radius_bottom_right, .radius_bottom_left => {
                            const corner = @backingInt(part) - @backingInt(Style.Property.radius_top_left);
                            if (!meaning.isNear(a.corners[corner], b.corners[corner], tolerance)) return false;
                        },
                        else => {
                            const of_a, const of_b = if (moved_properties.contains(part)) .{ &a.shown, &b.shown } else .{ &a.computed, &b.computed };
                            if (try stage.isSameProperty(of_a, of_b, part, tolerance)) continue;
                            if (!stage.isSameLength(a, b, part, of_a.get(part), of_b.get(part))) return false;
                        },
                    };
                    return true;
                },
            }
        }

        /// The style that gives `copy` its value of `property`: its own, or the
        /// one of the nearest element around it that has one.
        fn inheritedOf(stage: *Self, copy: *const Copy, property: Style.Property) Allocator.Error!Style {
            const core = &stage.window.core;
            const parents = core.views.items(.tape)[0].nodes.items(.parent);
            const none: Style = .{};
            var node = copy.tape.?;
            var own = copy.computed;
            while (parents[node] != node) {
                const value = own.get(property);
                if (value != .inherit and !(property.isInherited() and meaning.isNear(value, none.get(property), .{}))) break;
                node = parents[node];
                own = try compute(stage.arena, core.styles.?, core, .{ .view = 0, .node = node });
            }
            return own;
        }

        fn isScroller(value: Style.Value) bool {
            return value == .overflow and (value.overflow == .scroll or value.overflow == .auto);
        }

        /// Whether two values of `property` come to the same pixels. A length
        /// below zero where none may be is 0, as the layout has to have it.
        fn isSameLength(stage: *const Self, a: *const Copy, b: *const Copy, property: Style.Property, of_a: Style.Value, of_b: Style.Value) bool {
            var x = used.lengthsOf(property, of_a, a.basis) orelse return false;
            var y = used.lengthsOf(property, of_b, b.basis) orelse return false;
            var is_cut = false;
            if (!used.isSigned(property)) for ([_]*[4]f32{ &x, &y }) |lengths| for (lengths) |*length| if (length.* < 0) {
                length.* = 0;
                is_cut = true;
            };
            return meaning.isNear(x, y, .{ .absolute = 0.01 }) and (!is_cut or stage.isSameLayout(a, b));
        }

        /// Whether zui moves the property `name`, by a value between two or by a
        /// flip from one to the other.
        pub fn moves(name: []const u8) bool {
            if (isTransform(name) or Rules.controlColorOf(name) != null) return true;
            for (Style.propertiesOf(name)) |part| if (moved_properties.contains(part)) return true;
            return false;
        }

        /// Whether the property `name` turns or moves the plane of its element.
        pub fn isTransform(name: []const u8) bool {
            for ([_][]const u8{ "transform", "-webkit-transform", "translate", "rotate", "scale" }) |other| if (std.mem.eql(u8, name, other)) return true;
            return std.mem.eql(u8, name, "offset") or std.mem.startsWith(u8, name, "offset-");
        }

        /// Whether two styles are the same, of which one declares `name`:
        /// what differs most often is looked at first.
        fn isSameStyle(stage: *Self, a: *const Style, b: *const Style, name: []const u8, tolerance: Tolerance) Allocator.Error!bool {
            for (Style.propertiesOf(name)) |property| if (!try stage.isSameProperty(a, b, property, tolerance)) return false;
            for (std.enums.values(Style.Property)) |property| if (!try stage.isSameProperty(a, b, property, tolerance)) return false;
            return true;
        }

        pub fn isSameProperty(stage: *Self, a: *const Style, b: *const Style, property: Style.Property, tolerance: Tolerance) Allocator.Error!bool {
            const x = a.get(property);
            const y = b.get(property);
            if (meaning.isNear(x, y, tolerance)) return true;
            if (x != .corners or y != .corners) return meaning.isNear(try plain.plainOf(stage.arena, a, property), try plain.plainOf(stage.arena, b, property), tolerance);
            // A number below zero names the radii of a corner.
            const radii = &stage.window.core.styles.?.rules.corner_radii;
            return inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }) |corner| {
                const p = @field(x.corners, corner);
                const q = @field(y.corners, corner);
                if ((p < 0) != (q < 0)) break false;
                if (!(if (p < 0) meaning.isNear(radii.radiusOf(p), radii.radiusOf(q), tolerance) else meaning.isNear(p, q, tolerance))) break false;
            } else true;
        }

        /// What zui keeps of `copy`'s declaration of `property` outside the
        /// style of an element, in words.
        pub fn apartOf(stage: *Self, copy: *const Copy, property: []const u8) Allocator.Error![]const u8 {
            return stage.apartAs(copy, property, .computed);
        }

        fn apartAs(stage: *Self, copy: *const Copy, property: []const u8, form: elsewhere.Form) Allocator.Error![]const u8 {
            const at = stage.declarationIn(copy, property) orelse return "";
            return elsewhere.describe(stage.arena, &stage.window.core, copy.tape.?, at, form);
        }

        /// The same of the longhand `longhand` alone, which `copy` declares
        /// through the shorthand `property` or itself.
        pub fn apartIn(stage: *Self, copy: *const Copy, property: []const u8, longhand: []const u8) Allocator.Error![]const u8 {
            const own = stage.declarationIn(copy, longhand);
            const at = if (own) |one| @max(one, stage.declarationIn(copy, property) orelse one) else stage.declarationIn(copy, property) orelse return "";
            return elsewhere.describeLonghand(stage.arena, &stage.window.core, copy.tape.?, at, longhand);
        }

        /// Whether the element and everything inside it stand where they do in
        /// the other copy.
        fn isSameLayout(stage: *const Self, a: *const Copy, b: *const Copy) bool {
            const nodes = stage.window.core.views.items(.tape)[0].nodes.slice();
            const rects = nodes.items(.rect);
            const ends = nodes.items(.end);
            const len = ends[a.tape.?] - a.tape.?;
            if (ends[b.tape.?] - b.tape.? != len) return false;
            const x = rects[nodes.items(.parent)[a.tape.?]];
            const y = rects[nodes.items(.parent)[b.tape.?]];
            return for (rects[a.tape.?..][0..len], rects[b.tape.?..][0..len]) |p, q| {
                if (!meaning.isNear([4]f32{ p.x - x.x, p.y - x.y, p.w, p.h }, [4]f32{ q.x - y.x, q.y - y.y, q.w, q.h }, .{ .absolute = 0.02 })) break false;
            } else true;
        }

        /// The first properties that `a` and `b` differ in, in words.
        pub fn difference(stage: *Self, view: View, a: *const Copy, b: *const Copy, property: []const u8) Allocator.Error![]const u8 {
            var out: Io.Writer.Allocating = .init(stage.arena);
            stage.writeDifference(&out.writer, view, a, b, property) catch return error.OutOfMemory;
            return out.written();
        }

        fn writeDifference(stage: *Self, w: *Io.Writer, view: View, a: *const Copy, b: *const Copy, property: []const u8) !void {
            if (view == .moved) if (Rules.controlColorOf(property)) |name| return w.print("{any} not {any}", .{ a.controlColor(name), b.controlColor(name) });
            if (view == .moved and isTransform(property)) return w.print("matrix {any} not {any}", .{ a.matrix, b.matrix });
            if (view == .moved) {
                if (a.visibility != b.visibility) try w.print("{t} not {t} ", .{ a.visibility, b.visibility });
                if (a.pointer_events != b.pointer_events) try w.print("{t} not {t} ", .{ a.pointer_events, b.pointer_events });
                if (std.mem.find(u8, property, "radius") != null) return w.print("corners {any} not {any}", .{ a.corners, b.corners });
            }
            var count: usize = 0;
            for (if (view == .moved) Style.propertiesOf(property) else std.enums.values(Style.Property)) |part| {
                const of_a, const of_b = if (view == .moved and moved_properties.contains(part)) .{ &a.shown, &b.shown } else .{ &a.computed, &b.computed };
                if (try stage.isSameProperty(of_a, of_b, part, .{})) continue;
                count += 1;
                if (count > 3) break;
                try w.print("{t}: ", .{part});
                try stage.writeValue(w, of_a, part);
                try w.writeAll(" not ");
                try stage.writeValue(w, of_b, part);
                try w.writeAll("; ");
            }
            const x = try stage.apartOf(a, property);
            const y = try stage.apartOf(b, property);
            if (!std.mem.eql(u8, x, y)) try w.print("{s} not {s}", .{ x, y });
        }

        fn writeValue(stage: *Self, w: *Io.Writer, style: *const Style, property: Style.Property) Io.Writer.Error!void {
            const value = style.get(property);
            if (value != .corners) return meaning.write(w, value);
            const radii = &stage.window.core.styles.?.rules.corner_radii;
            inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }) |corner| {
                const radius = @field(value.corners, corner);
                if (radius < 0) try meaning.write(w, radii.radiusOf(radius)) else try w.print("{d}", .{radius});
                try w.writeAll(" ");
            }
        }
    };
}
