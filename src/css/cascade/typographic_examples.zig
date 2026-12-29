//! What a sheet gives `::first-line` and `::first-letter` (css-pseudo-4
//! §2), as tests of what a user of zui sees: paragraphs declared in a
//! window on the testing backend, styled by a sheet read at run time, and
//! the first line and the first letter the cascade gave each.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const text = @import("../../text.zig");
const inline_layout = @import("../../layout/inline.zig");
const examples = @import("examples.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const Color = geometry.Color;

const lead: []const Tape.Class = &.{.fromName("lead")};
const outer: []const Tape.Class = &.{.fromName("outer")};

/// Two paragraphs, the second inside a block, each with a sentence.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const column = ui.open(.{});
        defer ui.close(column);
        {
            const p = ui.openParagraph(.{ .classes = lead }, .{});
            defer ui.closeParagraph(p);
            ui.write("The lead paragraph has a first line and a first letter.", .{});
        }
        const block = ui.open(.{ .classes = outer });
        defer ui.close(block);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("A paragraph inside a block.", .{});
    }
};

fn open(sheet: []const u8) !TestWindow {
    var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{ .sheet = sheet, .size = .{ .w = 400, .h = 300 } });
    errdefer window.deinit();
    try window.frame();
    return window;
}

/// What the cascade gave the paragraphs of the window's root view.
fn firstsOf(window: *const TestWindow) []const inline_layout.Firsts {
    const paragraphs = window.core.views.items(.tape)[Core.root].paragraphScratch().?;
    return paragraphs.firsts.items;
}

/// The element of the root view's first paragraph, and of its second.
fn paragraphNodes(window: *const TestWindow) [2]u32 {
    const declared = window.core.views.items(.tape)[Core.root].declaredParagraphs();
    return .{ declared[0].node, declared[1].node };
}

test "a first line takes the font, color and background its rules give, and a first letter its box and its float" {
    var window = try open(
        \\.lead::first-line { color: #ff0000; font-size: 20px; font-weight: 700; background-color: #00ff00; padding: 9px }
        \\.lead::first-letter { float: left; padding: 2px; margin-right: 3px; border: 1px solid #0000ff; font-size: 2em }
    );
    defer window.deinit();
    const firsts = firstsOf(&window);
    try testing.expectEqual(1, firsts.len);
    try testing.expectEqual(paragraphNodes(&window)[0], firsts[0].node);
    const line = firsts[0].line.?;
    try testing.expectEqual(Color.rgb(0xff0000), line.look.color.?);
    try testing.expectEqual(20, line.look.size.?);
    try testing.expectEqual(.bold, line.look.weight.?);
    try testing.expectEqual(null, line.look.line_height);
    try testing.expectEqual(Color.rgb(0x00ff00), line.background);
    const letter = firsts[0].letter.?;
    try testing.expectEqual(.left, letter.float);
    try testing.expectEqual(geometry.Edges.all(2), letter.padding);
    try testing.expectEqual(3, letter.margin.right);
    try testing.expectEqual(geometry.Edges.all(1), letter.border_widths);
    try testing.expectEqual(Color.rgb(0x0000ff), letter.border_color);
    // The letter stands on the first line, whose size its `em` measures.
    try testing.expectEqual(40, letter.look.size.?);
    // Its color is the first line's, which it inherits and does not set.
    try testing.expectEqual(null, letter.look.color);
}

test "the text of a first line takes the fill its rules or its paragraph gives over the color of its rules" {
    const red = ".lead::first-line { color: #ff0000 }\n";
    inline for (.{
        .{ "", Color.rgb(0xff0000) },
        .{ ".lead { -webkit-text-fill-color: #00ff00 }", null },
        .{ ".lead::first-line { -webkit-text-fill-color: #0000ff }", Color.rgb(0x0000ff) },
        .{ ".lead { -webkit-text-fill-color: #00ff00 } .lead::first-line { -webkit-text-fill-color: currentcolor }", Color.rgb(0xff0000) },
    }) |case| {
        var window = try open(red ++ case[0]);
        defer window.deinit();
        try testing.expectEqual(@as(?Color, case[1]), firstsOf(&window)[0].line.?.look.color);
    }
}

test "a first line takes the slope and the variant of its font, and a first letter those of the line" {
    var window = try open(
        \\.lead { font-variant-numeric: tabular-nums }
        \\.lead::first-line { font-style: italic; font-variant-caps: small-caps }
        \\.lead::first-letter { font-style: normal; font-synthesis: none }
    );
    defer window.deinit();
    const firsts = firstsOf(&window);
    const line = firsts[0].line.?.look;
    try testing.expectEqual(true, line.italic.?);
    try testing.expectEqual(.small_caps, line.variant.?.features.caps);
    try testing.expectEqual(.tabular, line.variant.?.features.figure_spacing);
    const letter = firsts[0].letter.?.look;
    try testing.expectEqual(false, letter.italic.?);
    try testing.expectEqual(.small_caps, letter.variant.?.features.caps);
    try testing.expect(letter.variant.?.synthesis.no_weight);
}

test "each longhand of font-synthesis goes over the shorthand's value of it alone (css-fonts-4 §2.8.5)" {
    var window = try open(
        \\.lead { font-synthesis: weight position }
        \\.lead::first-line { font-synthesis-style: oblique-only; font-synthesis-weight: none }
        \\.lead::first-letter { font-synthesis-small-caps: auto; font-synthesis-position: none; font-synthesis-weight: initial }
    );
    defer window.deinit();
    const firsts = firstsOf(&window);
    try testing.expectEqual(text.Synthesis{ .no_weight = true, .no_small_caps = true, .oblique_only = true }, firsts[0].line.?.look.variant.?.synthesis);
    try testing.expectEqual(text.Synthesis{ .no_position = true, .oblique_only = true }, firsts[0].letter.?.look.variant.?.synthesis);
}

test "a first letter inherits what its paragraph computed, which is its parent (css-pseudo-4 §2.2)" {
    var window = try open(
        \\.lead { float: right; padding: 7px }
        \\.lead::first-letter { float: inherit; padding: inherit }
    );
    defer window.deinit();
    const letter = firstsOf(&window)[0].letter.?;
    try testing.expectEqual(.right, letter.float);
    try testing.expectEqual(geometry.Edges.all(7), letter.padding);
}

test "the space after a floated first letter goes from the start of its line where the paragraph collapses it (css-text-3 §4.1.2)" {
    const root: examples.Element = .{ .box = .{ .classes = examples.classes(&.{"p"}) }, .text = "A bc", .is_paragraph = true };
    const sheet = ".p { display: block; font-size: 10px } .p::first-letter { float: left; margin-right: 3px } ";
    const Case = struct { sheet: []const u8, starts: [3]f32 };
    for ([_]Case{
        .{ .sheet = sheet, .starts = .{ 0, 8, 13 } },
        .{ .sheet = sheet ++ ".p { white-space: normal }", .starts = .{ 0, 8, 13 } },
        .{ .sheet = sheet ++ ".p { white-space: pre-wrap }", .starts = .{ 0, 13, 18 } },
    }) |case| {
        var window = try examples.open(&root, case.sheet);
        defer window.deinit();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var starts: std.ArrayList(f32) = .empty;
        defer starts.deinit(testing.allocator);
        for (records) |record| if (record.kind == .glyph) try starts.append(testing.allocator, record.rect.x);
        std.mem.sort(f32, starts.items, {}, std.sort.asc(f32));
        try testing.expectEqualSlices(f32, &case.starts, starts.items);
    }
}

test "a block that starts with a paragraph hands its first line to that paragraph, and one that does not hands it to none" {
    var window = try open(
        \\.outer { display: block }
        \\.outer::first-line { color: #ff0000 }
        \\.outer::first-letter { color: #0000ff }
    );
    defer window.deinit();
    const firsts = firstsOf(&window);
    try testing.expectEqual(1, firsts.len);
    try testing.expectEqual(paragraphNodes(&window)[1], firsts[0].node);
    try testing.expectEqual(Color.rgb(0xff0000), firsts[0].line.?.look.color.?);
    try testing.expectEqual(Color.rgb(0x0000ff), firsts[0].letter.?.look.color.?);

    // A flex container is no block container, and has no first line.
    var flex = try open(
        \\.outer::first-line { color: #ff0000 }
    );
    defer flex.deinit();
    try testing.expectEqual(0, firstsOf(&flex).len);
}

/// A block that holds a box which the sheet hides, a box which it floats or
/// not, and then a paragraph.
const Preceded = struct {
    pub const Props = struct {};

    pub fn render(_: *Preceded, ui: *Ui, _: Props) !void {
        const block = ui.open(.{ .classes = outer });
        defer ui.close(block);
        ui.close(ui.open(.{ .display = .none }));
        ui.close(ui.open(.{ .classes = lead, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 } }));
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("A paragraph inside a block.", .{});
    }
};

test "a block hands its first line past a hidden box and a float, and past no box in its flow" {
    const sheets = [2][]const u8{
        ".outer { display: block } .lead { float: left } .outer::first-line { color: #ff0000 }",
        ".outer { display: block } .outer::first-line { color: #ff0000 }",
    };
    for (sheets, [2]usize{ 1, 0 }) |sheet, expected| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Preceded, .{}, .{ .sheet = sheet, .size = .{ .w = 400, .h = 300 } });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(expected, firstsOf(&window).len);
    }
}

/// A block whose paragraph sets its own color, in a language, and then one in
/// a box that a line holds.
const Nested = struct {
    pub const Props = struct {};

    pub fn render(_: *Nested, ui: *Ui, _: Props) !void {
        const block = ui.open(.{ .classes = outer, .attributes = &.{.{ .name = .named("lang"), .value = "nl-BE" }} });
        defer ui.close(block);
        const p = ui.openParagraph(.{ .classes = lead }, .{});
        defer ui.closeParagraph(p);
        const atomic = ui.open(.{ .display = .inline_block });
        defer ui.close(atomic);
        const inner = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(inner);
        ui.write("ijs", .{});
    }
};

test "the first line of a block is inside its paragraph, whose own values it goes over, and inside no box on that line (css-pseudo-4 §2.1.3, §2.2.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Nested, .{}, .{ .sheet =
        \\.outer { display: block }
        \\.outer::first-line { color: #ff0000 }
        \\.outer::first-letter { background-color: #00ff00; font-weight: bold }
        \\.lead { display: block; color: #0000ff }
        \\.lead::first-letter { font-size: 40px }
    , .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    try window.frame();
    const firsts = firstsOf(&window);
    try testing.expectEqual(1, firsts.len);
    try testing.expectEqual(Color.rgb(0xff0000), firsts[0].line.?.look.color.?);
    // The letter of the paragraph is inside the block's, and inherits its font.
    const letter = firsts[0].letter.?;
    try testing.expectEqual(.bold, letter.look.weight.?);
    try testing.expectEqual(40, letter.look.size.?);
    try testing.expect(letter.has_digraph);
}

test "a first line and a first letter take the pictures and the lines their rules give (css-pseudo-4 §2.1.2, §2.2.3)" {
    var window = try open(
        \\.lead::first-line { background-image: linear-gradient(#ff0000, #0000ff); text-decoration: underline }
        \\.lead::first-letter { background: linear-gradient(#ff0000, #0000ff), linear-gradient(#00ff00, #0000ff); text-decoration: line-through #00ff00 }
    );
    defer window.deinit();
    const firsts = firstsOf(&window);
    const line = firsts[0].line.?;
    try testing.expectEqual(1, line.backgrounds.len);
    try testing.expect(line.hasBackground());
    try testing.expect(line.decoration.?.line.underline);
    const letter = firsts[0].letter.?;
    try testing.expectEqual(2, letter.backgrounds.len);
    try testing.expect(letter.hasBox());
    try testing.expect(letter.decoration.?.line.line_through);
    try testing.expectEqual(Color.rgb(0x00ff00), letter.decoration.?.color.?);
}

/// How many records of `kind` the last frame drew.
fn countRecords(window: *TestWindow, kind: @import("../../scene.zig").Record.Kind) !usize {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var count: usize = 0;
    for (records) |record| count += @intFromBool(record.kind == kind);
    return count;
}

test "a hover that puts a gradient behind a first letter makes it a box, which goes with the hover" {
    var window = try open(".lead:hover::first-letter { background: linear-gradient(#ff0000, #0000ff) }");
    defer window.deinit();
    const rect = window.core.views.items(.tape)[Core.root].nodes.items(.rect)[paragraphNodes(&window)[0]];
    for (0..2) |_| {
        try testing.expectEqual(0, try countRecords(&window, .gradient));
        try window.dispatch(.{ .pointer_move = .{ .x = rect.x + 4, .y = rect.y + rect.h / 2 } });
        try window.frame();
        try testing.expectEqual(1, try countRecords(&window, .gradient));
        try window.dispatch(.pointer_leave);
        try window.frame();
    }
}

test "a faded paragraph fades as one picture where its first letter or its first line draws a box or lines (css-color-4 §3.3)" {
    inline for (.{
        .{ "::first-letter { color: #ff0000 }", 0 },
        .{ "::first-letter { background: #ff0000 }", 2 },
        .{ "::first-letter { text-decoration: underline }", 2 },
        .{ "::first-line { background: linear-gradient(#ff0000, #0000ff) }", 2 },
        .{ "::first-line { text-decoration: underline }", 2 },
    }) |case| {
        var window = try open(".lead { opacity: 0.5 } .lead" ++ case[0]);
        defer window.deinit();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var marks: usize = 0;
        for (records) |record| marks += @intFromBool(record.groupOf() != null);
        try testing.expectEqual(case[1], marks);
    }
}

test "vertical-align moves a first letter that has no background and no border (css-pseudo-4 §2.2.3)" {
    // How far below the letter's glyph the one after it is.
    var drops: [2]f32 = undefined;
    for (&drops, [_][]const u8{ "color: #ff0000", "color: #ff0000; vertical-align: super" }) |*drop, declared| {
        var buffer: [128]u8 = undefined;
        var window = try open(try std.mem.print(&buffer, ".lead::first-letter {{ {s} }}", .{declared}));
        defer window.deinit();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        const letter, const next = for (records, 0..) |record, i| {
            if (record.kind == .glyph and std.meta.eql(record.color, Color.rgb(0xff0000))) break .{ record, records[i + 1] };
        } else return error.TestUnexpectedResult;
        try testing.expectEqual(.glyph, next.kind);
        drop.* = next.rect.y - letter.rect.y;
    }
    try testing.expect(drops[1] > drops[0]);
}

test "a hover on a block's first line restyles it with no body, and a sheet without the pseudo-elements leaves none" {
    var window = try open(
        \\.lead::first-line { color: #ff0000 }
        \\.lead:hover::first-line { color: #0000ff }
    );
    defer window.deinit();
    const core = &window.core;
    try testing.expectEqual(Color.rgb(0xff0000), firstsOf(&window)[0].line.?.look.color.?);
    const renders = core.views.items(.renders)[Core.root];
    const rect = core.views.items(.tape)[Core.root].nodes.items(.rect)[paragraphNodes(&window)[0]];
    try window.dispatch(.{ .pointer_move = .{ .x = rect.x + 4, .y = rect.y + rect.h / 2 } });
    try window.frame();
    try testing.expectEqual(Color.rgb(0x0000ff), firstsOf(&window)[0].line.?.look.color.?);
    try testing.expectEqual(renders, core.views.items(.renders)[Core.root]);
    try window.dispatch(.pointer_leave);
    try window.frame();
    try testing.expectEqual(Color.rgb(0xff0000), firstsOf(&window)[0].line.?.look.color.?);
    try testing.expectEqual(renders, core.views.items(.renders)[Core.root]);

    try window.setSheet(".lead { color: #00ff00 }", null);
    try window.frame();
    try testing.expectEqual(0, firstsOf(&window).len);
}

test "the rules of a first line behind @media and @container apply while their condition holds, and follow it with no body" {
    var window = try open(
        \\.outer { container-type: inline-size; width: 100vw }
        \\@media (min-width: 500px) { .lead::first-line { color: #ff0000 } }
        \\@container (width > 600px) { .outer > *::first-letter { color: #0000ff } }
        \\@container (width > 99999px) { .outer > *::first-line { color: #00ff00 } }
    );
    defer window.deinit();
    try testing.expectEqual(0, firstsOf(&window).len);
    const renders = window.core.views.items(.renders)[Core.root];

    try window.resize(.{ .w = 560, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(1, firstsOf(&window).len);
    try testing.expectEqual(Color.rgb(0xff0000), firstsOf(&window)[0].line.?.look.color.?);

    try window.resize(.{ .w = 700, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(2, firstsOf(&window).len);
    try testing.expectEqual(null, firstsOf(&window)[1].line);
    try testing.expectEqual(Color.rgb(0x0000ff), firstsOf(&window)[1].letter.?.look.color.?);

    try window.resize(.{ .w = 400, .h = 300 }, 1);
    try window.frame();
    try testing.expectEqual(0, firstsOf(&window).len);
    try testing.expectEqual(renders, window.core.views.items(.renders)[Core.root]);
}

test "the nearest container of a first letter is the element that has it (css-conditional-5 §5)" {
    var window = try open(
        \\.outer { container-type: inline-size; width: 300px } .outer > * { container-type: inline-size; width: 100px }
        \\@container (width < 200px) { .outer > *::first-letter { color: #0000ff } .outer > * { color: #ff0000 } }
        \\@container (width > 200px) { .outer > *::first-line { color: #00ff00 } }
    );
    defer window.deinit();
    const firsts = firstsOf(&window);
    try testing.expectEqual(1, firsts.len);
    try testing.expectEqual(null, firsts[0].line);
    try testing.expectEqual(Color.rgb(0x0000ff), firsts[0].letter.?.look.color.?);
}
