//! Tests of a paragraph's runs in columns: the block-level boxes and the
//! floats among them.

const std = @import("std");
const testing = std.testing;
const Core = @import("../Window.zig");
const Rect = @import("../geometry.zig").Rect;
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");

const Piece = union(enum) { text: []const u8, open: style.Box, open_paragraph: style.Box, close };

/// Whether the paragraph is a block in the columns or has them itself.
const Kind = enum { inside, itself };

/// Draws `pieces` in a paragraph in four columns, each 40 logical pixels wide,
/// which hold five of the glyphs 8 wide that the testing stack makes, and four
/// lines 16 high.
const Page = struct {
    pub const Props = struct { case: *const Case, kind: Kind };

    fn lengths(comptime fill: style.columns.Fill, comptime least: i32) *const style.Lengths {
        return &.{ .columns = .{ .column_count = 4, .column_fill = fill, .gap = .{ .px = 0 }, .orphans = least, .widows = least } };
    }

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const columns: style.Box = .{ .display = .block, .width = .{ .fixed = 160 }, .height = .{ .fixed = 64 }, .lengths = switch (props.case.fill) {
            inline else => |fill| switch (props.case.least) {
                inline 1, 2, 3 => |least| lengths(fill, least),
                else => unreachable,
            },
        } };
        const page = ui.open(if (props.kind == .inside) columns else .{ .display = .block });
        defer ui.close(page);
        ui.styleText(.{ .size = 16 });
        const p = ui.openParagraph(if (props.kind == .inside) .{ .display = .block } else columns, .{});
        defer ui.closeParagraph(p);
        var opened: [4]struct { node: Tape.Node, is_paragraph: bool } = undefined;
        var depth: usize = 0;
        for (props.case.pieces) |piece| switch (piece) {
            .text => |text| ui.write(text, .{}),
            .open => |box| {
                opened[depth] = .{ .node = ui.open(box), .is_paragraph = false };
                depth += 1;
            },
            .open_paragraph => |box| {
                opened[depth] = .{ .node = ui.openParagraph(box, .{}), .is_paragraph = true };
                depth += 1;
            },
            .close => {
                depth -= 1;
                const node = opened[depth].node;
                if (opened[depth].is_paragraph) ui.closeParagraph(node) else ui.close(node);
            },
        };
    }
};

fn block(height: f32, extra: style.Box) Piece {
    var declared = extra;
    declared.display = .block;
    declared.height = .{ .fixed = height };
    return .{ .open = declared };
}

const Case = struct {
    fill: style.columns.Fill = .auto,
    /// The orphans and the widows.
    least: u8 = 1,
    pieces: []const Piece,
    /// The parts of each element of `pieces`, in order, or null for one that
    /// is not compared.
    parts: []const ?[]const Rect,
};

/// Draws two frames of each case, with the paragraph in the columns and with
/// the columns its own, and compares the parts of each element.
fn expectParts(cases: []const Case) !void {
    var case = cases[0];
    for ([_]Kind{ .inside, .itself }) |kind| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{ .case = &case, .kind = kind }, .{});
        defer window.deinit();
        for (cases, 0..) |next, i| {
            case = next;
            for (0..2) |_| {
                window.invalidate();
                try window.frame();
                try expectCase(window.core.tapeOf(Core.root), case, i, kind);
            }
        }
    }
}

fn expectCase(tape: anytype, case: Case, i: usize, kind: Kind) !void {
    // The page, the paragraph and its anchor come first.
    const first = 3;
    const cut = &tape.columnScratch().?.cut;
    const rects = tape.nodes.items(.rect);
    errdefer std.debug.print("case {d} {t}\n", .{ i, kind });
    try testing.expectEqual(first + case.parts.len, rects.len);
    for (case.parts, first..) |parts, n| {
        const wanted = parts orelse continue;
        const fragments = cut.fragmentsOf(@intCast(n));
        errdefer std.debug.print("element {d}: {any}\n", .{ n - first, rects[n] });
        if (fragments.len == 0) {
            try testing.expectEqual(1, wanted.len);
            try testing.expectEqual(wanted[0], rects[n]);
            continue;
        }
        errdefer for (fragments) |fragment| std.debug.print("  {any}\n", .{fragment.rect});
        try testing.expectEqual(wanted.len, fragments.len);
        for (wanted, fragments) |rect, fragment| try testing.expectEqual(rect, fragment.rect);
    }
}

fn at(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

test "a break goes through a block among the runs of a paragraph, and the lines around it go on after it (css-break-3 §3)" {
    try expectParts(&.{
        .{
            .pieces = &.{ .{ .text = "aa" }, block(100, .{}), .close, .{ .text = "bb" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{ at(0, 16, 40, 48), at(40, 0, 40, 52) }, &.{at(80, 0, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .open = .{ .display = .@"inline", .position = .relative } }, .{ .text = "aa" }, block(100, .{}), .close, .{ .text = "bb" }, .close, .{ .text = " cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(0, 0, 16, 16)}, &.{ at(0, 16, 40, 48), at(40, 0, 40, 52) }, &.{at(80, 0, 16, 16)}, &.{at(96, 0, 24, 16)} },
        },
        .{
            .pieces = &.{ block(100, .{}), .close, .{ .text = "bb" } },
            .parts = &.{ &.{ at(0, 0, 40, 64), at(40, 0, 40, 36) }, &.{at(40, 36, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa" }, block(40, .{}), .close, block(40, .{}), .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(0, 16, 40, 40)}, &.{ at(0, 56, 40, 8), at(40, 0, 40, 32) }, &.{at(40, 32, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa bb cc" }, block(32, .{}), .close, .{ .text = "bb" } },
            .parts = &.{ null, &.{at(0, 32, 40, 32)}, &.{at(40, 0, 16, 16)} },
        },
    });
}

test "a block among the runs of a paragraph breaks between its lines, stays whole where it asks to, and goes where a break is forced (css-break-3 §3.1, §3.2)" {
    const avoiding: style.Lengths = .{ .columns = .{ .break_inside = .avoid } };
    const before: style.Lengths = .{ .columns = .{ .break_before = .column } };
    const after: style.Lengths = .{ .columns = .{ .break_after = .column } };
    try expectParts(&.{
        .{
            .pieces = &.{ .{ .text = "aa" }, .{ .open_paragraph = .{ .display = .block } }, .{ .text = "bb bb bb bb bb bb bb bb" }, .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{ at(0, 16, 40, 48), at(40, 0, 40, 16) }, null, &.{at(0, 0, 88, 64)}, &.{at(40, 16, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa" }, block(60, .{ .lengths = &avoiding }), .close, .{ .text = "bb" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(40, 0, 40, 60)}, &.{at(80, 0, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa" }, block(20, .{ .lengths = &before }), .close, .{ .text = "bb" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(40, 0, 40, 20)}, &.{at(40, 20, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa" }, block(20, .{ .lengths = &after }), .close, .{ .text = "bb" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(0, 16, 40, 20)}, &.{at(40, 0, 16, 16)} },
        },
        // No break comes before what is first in the columns.
        .{
            .pieces = &.{ block(20, .{ .lengths = &before }), .close, .{ .text = "bb" } },
            .parts = &.{ &.{at(0, 0, 40, 20)}, &.{at(0, 20, 16, 16)} },
        },
    });
}

test "the end of a column cuts off the margin of a block among the runs of a paragraph (css-break-3 §5.2)" {
    try expectParts(&.{
        .{
            .pieces = &.{ .{ .text = "aa bb" }, block(20, .{ .margin = .{ .top = .{ .fixed = 44 } } }), .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 40, 16)}, &.{ at(0, 60, 40, 4), at(40, 0, 40, 16) }, &.{at(40, 16, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa bb" }, block(20, .{ .margin = .{ .top = .{ .fixed = 60 } } }), .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 40, 16)}, &.{at(40, 0, 40, 20)}, &.{at(40, 20, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa" }, block(40, .{ .margin = .{ .bottom = .{ .fixed = 20 } } }), .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(0, 16, 40, 40)}, &.{at(40, 0, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa" }, block(20, .{ .margin = .{ .bottom = .{ .fixed = 20 } } }), .close, block(20, .{ .margin = .{ .top = .{ .fixed = 10 } } }), .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(0, 16, 40, 20)}, &.{ at(0, 56, 40, 8), at(40, 0, 40, 12) }, &.{at(40, 12, 16, 16)} },
        },
        // The margin of the last block of a paragraph is at the end of it, or
        // inside one that no margin leaves.
        .{
            .pieces = &.{ .{ .open_paragraph = .{ .display = .block } }, .{ .text = "aa" }, block(40, .{ .margin = .{ .bottom = .{ .fixed = 20 } } }), .close, .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 40, 56)}, null, &.{at(0, 0, 16, 16)}, &.{at(0, 16, 40, 40)}, &.{at(40, 0, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .open_paragraph = .{ .display = .flow_root } }, .{ .text = "aa" }, block(40, .{ .margin = .{ .bottom = .{ .fixed = 20 } } }), .close, .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 40, 64)}, null, &.{at(0, 0, 16, 16)}, &.{at(0, 16, 40, 40)}, &.{at(40, 0, 16, 16)} },
        },
    });
}

test "the margins of the first and the last block of a paragraph collapse with its own in columns (CSS 2.2 §8.3.1)" {
    const margins: style.Box = .{ .margin = .{ .top = .{ .fixed = 30 }, .bottom = .{ .fixed = 30 } } };
    const around: Piece = .{ .open_paragraph = .{ .display = .block, .margin = .{ .top = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } } } };
    try expectParts(&.{
        .{
            .pieces = &.{ .{ .text = "aa" }, around, block(20, margins), .close, .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{ at(0, 46, 40, 18), at(40, 0, 40, 2) }, null, &.{ at(0, 46, 40, 18), at(40, 0, 40, 2) }, &.{at(40, 32, 16, 16)} },
        },
        // The end of the column cuts the one that they come to.
        .{
            .pieces = &.{ .{ .text = "aa" }, around, block(10, margins), .close, .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(0, 46, 40, 10)}, null, &.{at(0, 46, 40, 10)}, &.{at(40, 0, 16, 16)} },
        },
        // A margin that goes past the column takes a paragraph with it whose
        // block has no height.
        .{
            .pieces = &.{ .{ .open_paragraph = .{ .display = .block } }, block(0, .{ .margin = .{ .top = .{ .fixed = 70 } } }), .close, .close },
            .parts = &.{ &.{at(40, 0, 40, 0)}, null, &.{at(40, 0, 40, 0)} },
        },
    });
}

test "a block among the runs of a paragraph goes on beside a float in the next column (CSS 2.2 §9.5)" {
    const float: Piece = .{ .open = .{ .display = .block, .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 100 } } };
    try expectParts(&.{
        .{
            .pieces = &.{ float, .close, .{ .text = "aa" }, .{ .open_paragraph = .{ .display = .block } }, .{ .text = "bb bb bb bb bb" }, .close, .{ .text = "cc" } },
            .parts = &.{ &.{ at(0, 0, 16, 64), at(40, 0, 16, 36) }, &.{at(16, 0, 16, 16)}, &.{ at(0, 16, 40, 48), at(40, 0, 40, 32) }, null, null, &.{at(56, 32, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa" }, block(20, .{}), .close, .{ .open = .{ .display = .block, .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 40 } } }, .close, block(20, .{}), .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(0, 16, 40, 20)}, &.{ at(0, 36, 16, 28), at(40, 0, 16, 12) }, &.{at(0, 36, 40, 20)}, &.{at(56, 0, 16, 16)} },
        },
    });
}

test "a block in an inline box counts as a line of its paragraph for the orphans and the widows, and one straight in the paragraph parts its lines (css-break-3 §3.3)" {
    // A line that wraps is as wide as its space is too.
    const span: Piece = .{ .open = .{ .display = .@"inline" } };
    const three = "bbbbb bbbbb bbbbb";
    const five = "aaaaa aaaaa aaaaa aaaaa aaaaa";
    try expectParts(&.{
        .{
            .least = 2,
            .pieces = &.{ span, .{ .text = "aa" }, block(32, .{}), .close, .{ .text = three }, .close },
            .parts = &.{ null, null, &.{at(0, 16, 40, 32)}, &.{at(0, 0, 88, 64)} },
        },
        .{
            .least = 2,
            .pieces = &.{ .{ .text = "aa" }, block(32, .{}), .close, .{ .text = three } },
            .parts = &.{ null, &.{at(0, 16, 40, 32)}, &.{at(40, 0, 48, 48)} },
        },
        .{
            .least = 2,
            .pieces = &.{ span, block(48, .{}), .close, .{ .text = three }, .close },
            .parts = &.{ null, &.{at(0, 0, 40, 48)}, &.{at(0, 0, 88, 64)} },
        },
        .{
            .least = 2,
            .pieces = &.{ block(48, .{}), .close, .{ .text = three } },
            .parts = &.{ &.{at(0, 0, 40, 48)}, &.{at(40, 0, 48, 48)} },
        },
        // No break leaves three above it, so the last one is taken.
        .{
            .least = 3,
            .pieces = &.{ span, block(48, .{}), .close, .{ .text = three }, .close },
            .parts = &.{ null, &.{at(0, 0, 40, 48)}, &.{at(0, 0, 88, 64)} },
        },
        .{
            .least = 2,
            .pieces = &.{ span, .{ .text = "aa" }, block(96, .{}), .close, .{ .text = "bbbbb bbbbb" }, .close },
            .parts = &.{ null, null, &.{ at(0, 16, 40, 48), at(40, 0, 40, 48) }, &.{at(40, 0, 88, 64)} },
        },
        .{
            .least = 2,
            .pieces = &.{ .{ .text = "aa" }, block(96, .{}), .close, .{ .text = "bbbbb bbbbb" } },
            .parts = &.{ null, &.{ at(0, 16, 40, 48), at(40, 0, 40, 48) }, &.{at(80, 0, 48, 32)} },
        },
        // The widows after the break are a line and the block.
        .{
            .least = 2,
            .pieces = &.{ span, .{ .text = five }, block(16, .{}), .close, .close },
            .parts = &.{ null, null, &.{at(40, 16, 40, 16)} },
        },
        .{
            .least = 3,
            .pieces = &.{ span, .{ .text = five }, block(16, .{}), .close, .close },
            .parts = &.{ null, null, &.{at(40, 32, 40, 16)} },
        },
        .{
            .least = 2,
            .pieces = &.{ .{ .text = five }, block(16, .{}), .close },
            .parts = &.{ null, &.{at(40, 32, 40, 16)} },
        },
        // A block that starts a column takes a line with it.
        .{
            .least = 2,
            .pieces = &.{ span, .{ .text = "aaaaa aaaaa aaaaa aaaaa" }, block(16, .{}), .close, .close },
            .parts = &.{ null, null, &.{at(40, 16, 40, 16)} },
        },
        .{
            .least = 2,
            .pieces = &.{ .{ .text = "aaaaa aaaaa aaaaa aaaaa" }, block(16, .{}), .close },
            .parts = &.{ null, &.{at(40, 0, 40, 16)} },
        },
        .{
            .pieces = &.{ span, .{ .text = "aa" }, block(0, .{}), .close, block(0, .{}), .close, .close },
            .parts = &.{ null, null, &.{at(0, 16, 40, 0)}, &.{at(0, 16, 40, 0)} },
        },
        // The block above a line does not go with it.
        .{
            .least = 2,
            .pieces = &.{ span, .{ .text = "aa" }, block(16, .{}), .close, block(32, .{}), .close, .{ .text = "bb" }, .close },
            .parts = &.{ null, null, &.{at(0, 16, 40, 16)}, &.{at(0, 32, 40, 32)}, &.{at(40, 0, 16, 16)} },
        },
        // So does one with no height.
        .{
            .pieces = &.{ block(36, .{}), .close, span, block(20, .{ .margin = .{ .bottom = .{ .fixed = 10 } } }), .close, block(0, .{}), .close, .close },
            .parts = &.{ &.{at(0, 0, 40, 36)}, null, &.{at(0, 36, 40, 20)}, &.{at(40, 0, 40, 0)} },
        },
        .{
            .least = 2,
            .pieces = &.{ block(30, .{}), .close, span, .{ .text = "aaaaa bbbbb" }, block(0, .{ .margin = .{ .top = .{ .fixed = 10 } } }), .close, .close },
            .parts = &.{ &.{at(0, 0, 40, 30)}, null, &.{at(40, 0, 48, 32)}, &.{at(40, 42, 40, 0)} },
        },
    });
}

test "text in a float among the lines goes to a later column with the float (css-break-3 §3)" {
    const float: Piece = .{ .open_paragraph = .{ .display = .block, .float = .left, .width = .{ .fixed = 16 } } };
    try expectParts(&.{
        .{
            .pieces = &.{ .{ .text = "aaaaa aaaaa aaaaa aaaaa aaaaa " }, float, .{ .text = "bb" }, .close, .{ .text = "cc" } },
            .parts = &.{ null, &.{at(40, 16, 16, 16)}, null, &.{at(40, 16, 16, 16)}, &.{at(56, 16, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .text = "aa" }, block(60, .{}), .close, float, .{ .text = "bb" }, .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{ at(0, 16, 40, 48), at(40, 0, 40, 12) }, &.{at(40, 12, 16, 16)}, null, &.{at(40, 12, 16, 16)}, &.{at(56, 12, 16, 16)} },
        },
    });
}

test "a break goes through blocks inside a block among the runs, and past the end of a height it declares (css-break-3 §3, §5.1)" {
    const before: style.Lengths = .{ .columns = .{ .break_before = .column } };
    try expectParts(&.{
        .{
            .pieces = &.{ .{ .text = "aa" }, .{ .open = .{ .display = .block, .padding = .{ .top = 5 } } }, block(80, .{}), .close, .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{ at(0, 16, 40, 48), at(40, 0, 40, 37) }, &.{ at(0, 21, 40, 43), at(40, 0, 40, 37) }, &.{at(40, 37, 16, 16)} },
        },
        .{
            .pieces = &.{ .{ .open_paragraph = .{ .display = .block, .height = .{ .fixed = 30 } } }, .{ .text = "aa" }, block(100, .{}), .close, .close, .{ .text = "cc" } },
            .parts = &.{ &.{at(0, 0, 40, 30)}, null, &.{at(0, 0, 16, 16)}, &.{ at(0, 16, 40, 48), at(40, 0, 40, 52) }, &.{at(0, 30, 16, 16)} },
        },
        // The break before the first block of a paragraph is the one before
        // the paragraph.
        .{
            .pieces = &.{ .{ .text = "aa" }, .{ .open_paragraph = .{ .display = .block } }, block(20, .{ .lengths = &before }), .close, .{ .text = "bb" }, .close },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{at(40, 0, 40, 36)}, null, &.{at(40, 0, 40, 20)}, &.{at(40, 20, 16, 16)} },
        },
    });
}

test "columns balance with a block among the runs of a paragraph (css-multicol-1 §7.1)" {
    try expectParts(&.{
        .{
            .fill = .balance,
            .pieces = &.{ .{ .text = "aa" }, block(100, .{}), .close, .{ .text = "bb" } },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{ at(0, 16, 40, 17), at(40, 0, 40, 33), at(80, 0, 40, 33), at(120, 0, 40, 17) }, &.{at(120, 17, 16, 16)} },
        },
        // The margin under the last block counts too.
        .{
            .fill = .balance,
            .pieces = &.{ .{ .text = "aa" }, block(64, .{ .margin = .{ .bottom = .{ .fixed = 32 } } }), .close },
            .parts = &.{ &.{at(0, 0, 16, 16)}, &.{ at(0, 16, 40, 12), at(40, 0, 40, 28), at(80, 0, 40, 24) } },
        },
    });
}

test "lines that a float pushes down from the top of a column break there with too few of them, since nothing can move (css-break-3 §3.3)" {
    const three = "bbbbb bbbbb bbbbb";
    try expectParts(&.{
        .{
            .least = 2,
            .pieces = &.{ .{ .open = .{ .display = .block, .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 150 } } }, .close, .{ .text = three } },
            .parts = &.{ &.{ at(0, 0, 16, 64), at(40, 0, 16, 64), at(80, 0, 16, 22) }, &.{at(80, 0, 88, 54)} },
        },
        .{
            .least = 2,
            .pieces = &.{ .{ .open = .{ .display = .block, .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 40 } } }, .close, .{ .text = three } },
            .parts = &.{ &.{at(0, 0, 16, 40)}, &.{at(0, 0, 88, 56)} },
        },
    });
}

test "lines that a float held down go up again in a column that the float does not reach (CSS 2.2 §9.5)" {
    const float: Piece = .{ .open = .{ .display = .block, .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 24 } } };
    const inner: Piece = .{ .open_paragraph = .{ .display = .block } };
    try expectParts(&.{
        .{
            .least = 2,
            .pieces = &.{ block(16, .{}), .close, float, .close, inner, .{ .text = "bbbbb bbbbb bbbbb" }, .close },
            .parts = &.{ null, &.{at(0, 16, 16, 24)}, &.{at(40, 0, 40, 48)}, null, &.{at(40, 0, 48, 48)} },
        },
        .{
            .least = 3,
            .pieces = &.{ block(16, .{}), .close, float, .close, inner, .{ .text = "aa\nbbbbb bbbbb bbbbb" }, .close },
            .parts = &.{ null, &.{at(0, 16, 16, 24)}, &.{at(40, 0, 40, 64)}, null, &.{at(40, 0, 48, 64)} },
        },
        .{
            .pieces = &.{ block(16, .{}), .close, float, .close, inner, .{ .text = "bbbbb bbbbb bbbbb" }, .close },
            .parts = &.{ null, &.{at(0, 16, 16, 24)}, &.{ at(0, 16, 40, 48), at(40, 0, 40, 32) }, null, &.{at(0, 0, 88, 56)} },
        },
    });
}
