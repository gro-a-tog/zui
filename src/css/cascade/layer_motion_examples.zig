//! Motions of `background-position`, `background-size` and `object-position`,
//! which move by their computed values, those of a background layer by layer
//! (css-backgrounds-3 §the-background-position, css-images-3
//! §the-object-position).

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const image = @import("../../image.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const Dial = font_size_examples.Dial;
const stepTo = font_size_examples.stepTo;
const Element = examples.Element;
const classes = examples.classes;

/// A motion of 4 seconds and what `reads` is one, two and three seconds into it,
/// as WebKitGTK computes it: against 100 pixels, where each of four layers is
/// along one axis, the width and the height of each of two, or where a picture
/// is across and down. A size of `auto` is -1, of `contain` -2 and of `cover`
/// -3.
const Case = struct {
    reads: style.Animatable = .background_position_x,
    /// The keyframes of the element, and of an animation over it.
    frames: []const u8 = "",
    second: []const u8 = "",
    /// What its starting style declares.
    start: []const u8 = "",
    /// What its own rule declares, and that of the card around it.
    own: []const u8 = "",
    around: []const u8 = "",
    shows: [3][4]f32,
};

const cases = [_]Case{
    .{ .frames = "to { background-position: 80px 80px, 80px 80px, 80px 80px, 80px 80px }", .own = "background-position: 40px 40px, 20px 20px", .shows = .{ .{ 50, 35, 50, 35 }, .{ 60, 50, 60, 50 }, .{ 70, 65, 70, 65 } } },
    .{ .frames = "from { background-position: initial } to { background-position: 80px 40px }", .own = "background-position: 40px 40px", .shows = .{ .{ 20, 20, 20, 20 }, .{ 40, 40, 40, 40 }, .{ 60, 60, 60, 60 } } },
    .{ .frames = "from { background-position: inherit } to { background-position: 80px 40px }", .around = "background-position: 60px 60px", .shows = .{ .{ 65, 65, 65, 65 }, .{ 70, 70, 70, 70 }, .{ 75, 75, 75, 75 } } },
    .{ .reads = .background_position_y, .frames = "from { background-position: unset } to { background-position: 80px 40px }", .own = "background-position: 40px 40px", .shows = .{ .{ 10, 10, 10, 10 }, .{ 20, 20, 20, 20 }, .{ 30, 30, 30, 30 } } },
    .{ .frames = "from { background-position: top 0px left 0px } to { background-position: left 80px top 80px }", .shows = .{ .{ 20, 20, 20, 20 }, .{ 40, 40, 40, 40 }, .{ 60, 60, 60, 60 } } },
    .{ .frames = "from { background-position: 0px 0px, 80px 0px } to { background-position: 40px 40px, 80px 80px, 0px 80px }", .own = "background-image: linear-gradient(red, blue), linear-gradient(red, blue), linear-gradient(red, blue), linear-gradient(red, blue)", .shows = .{ .{ 10, 80, 0, 70 }, .{ 20, 80, 0, 60 }, .{ 30, 80, 0, 50 } } },
    .{ .reads = .background_position_y, .frames = "from { background-position: 0px 0px, 80px 0px } to { background-position: 40px 40px, 80px 80px, 0px 80px }", .own = "background-image: linear-gradient(red, blue), linear-gradient(red, blue), linear-gradient(red, blue)", .shows = .{ .{ 10, 20, 20, 10 }, .{ 20, 40, 40, 20 }, .{ 30, 60, 60, 30 } } },
    .{ .frames = "from { background-position: 200% 0 } to { background-position: -200% 0 }", .own = "background: linear-gradient(90deg, red, blue, red) 0 0 / 200% 100%", .shows = .{ .{ 100, 100, 100, 100 }, .{ 0, 0, 0, 0 }, .{ -100, -100, -100, -100 } } },
    .{ .frames = "from { background-position: right 10px bottom 20% } to { background-position: center }", .shows = .{ .{ 80, 80, 80, 80 }, .{ 70, 70, 70, 70 }, .{ 60, 60, 60, 60 } } },
    .{ .reads = .background_position_y, .frames = "from { background-position: right 10px bottom 20% } to { background-position: center }", .shows = .{ .{ 72.5, 72.5, 72.5, 72.5 }, .{ 65, 65, 65, 65 }, .{ 57.5, 57.5, 57.5, 57.5 } } },
    .{ .frames = "from { background-position-x: initial } to { background-position-x: right }", .shows = .{ .{ 25, 25, 25, 25 }, .{ 50, 50, 50, 50 }, .{ 75, 75, 75, 75 } } },
    .{ .frames = "from { background-position-x: 30px, 40px } to { background-position-x: 50px, 60px, 70px }", .own = "background-image: linear-gradient(red, blue), linear-gradient(red, blue), linear-gradient(red, blue)", .shows = .{ .{ 35, 45, 40, 35 }, .{ 40, 50, 50, 40 }, .{ 45, 55, 60, 45 } } },
    .{ .reads = .background_position_y, .frames = "from { background-position-x: 30px } to { background-position-x: 50px }", .own = "background-position: 4px 6px", .shows = .{ .{ 6, 6, 6, 6 }, .{ 6, 6, 6, 6 }, .{ 6, 6, 6, 6 } } },
    .{ .reads = .background_position_y, .frames = "from { background-position-y: 1em } to { background-position-y: var(--to) }", .own = "font-size: 10px; --to: 50px", .shows = .{ .{ 20, 20, 20, 20 }, .{ 30, 30, 30, 30 }, .{ 40, 40, 40, 40 } } },
    .{ .frames = "from { background-position: min(20%, 30px) 0 } to { background-position: max(40%, 10px) 0 }", .shows = .{ .{ 25, 25, 25, 25 }, .{ 30, 30, 30, 30 }, .{ 35, 35, 35, 35 } } },
    .{ .frames = "from { background-position: 60px 160px } to { background-position: 160px 260px }", .own = "background-position: 40px 140px; animation-composition: add", .shows = .{ .{ 125, 125, 125, 125 }, .{ 150, 150, 150, 150 }, .{ 175, 175, 175, 175 } } },
    .{ .frames = "from { background-position: left 60% top 80%, top 180% left 160% } to { background-position: right 80% bottom 40% }", .own = "background-position: top 20% left 40%; animation-composition: add", .shows = .{ .{ 90, 165, 90, 165 }, .{ 80, 130, 80, 130 }, .{ 70, 95, 70, 95 } } },
    .{ .frames = "from { background-position: 0 0 } to { background-position: 80px 0 }", .second = "from { background-position: min(10%, 20px) 0 } to { background-position: 40px 0 }", .own = "animation-composition: replace, accumulate", .shows = .{ .{ 37.5, 37.5, 37.5, 37.5 }, .{ 65, 65, 65, 65 }, .{ 92.5, 92.5, 92.5, 92.5 } } },
    .{ .frames = "from { background-position: 0 0 } to { background-position: 40px 40px }", .own = "background-position: 8px 8px !important", .shows = .{ .{ 8, 8, 8, 8 }, .{ 8, 8, 8, 8 }, .{ 8, 8, 8, 8 } } },
    .{ .frames = "from { background-position: 0 0 } to { background-position: 40px 40px }", .own = "background-position-x: 8px !important", .shows = .{ .{ 8, 8, 8, 8 }, .{ 8, 8, 8, 8 }, .{ 8, 8, 8, 8 } } },
    .{ .reads = .background_position_y, .frames = "from { background-position: 0 0 } to { background-position: 40px 40px }", .own = "background-position-x: 8px !important", .shows = .{ .{ 10, 10, 10, 10 }, .{ 20, 20, 20, 20 }, .{ 30, 30, 30, 30 } } },
    .{ .frames = "from { background: red 40px 0 } to { background: blue }", .own = "background-position: 8px 8px", .shows = .{ .{ 30, 30, 30, 30 }, .{ 20, 20, 20, 20 }, .{ 10, 10, 10, 10 } } },
    .{ .frames = "from { background-position: 0 0 } 50% { background-position: 80px 0 } to { background-position: 20px 0 }", .shows = .{ .{ 40, 40, 40, 40 }, .{ 80, 80, 80, 80 }, .{ 50, 50, 50, 50 } } },
    .{ .start = "background-position: 0 0", .own = "background-position: 40px 40px", .shows = .{ .{ 10, 10, 10, 10 }, .{ 20, 20, 20, 20 }, .{ 30, 30, 30, 30 } } },
    .{ .start = "background-position: 1em 0, 2em 0", .own = "font-size: 10px; background-position: max(50%, 10px) 0", .shows = .{ .{ 20, 27.5, 20, 27.5 }, .{ 30, 35, 30, 35 }, .{ 40, 42.5, 40, 42.5 } } },
    .{ .start = "background-position: 0 0", .own = "background-position: 40px 40px; transition-property: background-position-y", .shows = .{ .{ 40, 40, 40, 40 }, .{ 40, 40, 40, 40 }, .{ 40, 40, 40, 40 } } },
    .{ .reads = .background_position_y, .start = "background-position-y: 80px", .own = "background-position: 40px 40px; transition-property: background", .shows = .{ .{ 70, 70, 70, 70 }, .{ 60, 60, 60, 60 }, .{ 50, 50, 50, 50 } } },
    .{ .start = "background-position: 0 0", .own = "background-position: 40px 40px; transition-property: background-size", .shows = .{ .{ 40, 40, 40, 40 }, .{ 40, 40, 40, 40 }, .{ 40, 40, 40, 40 } } },
    .{ .reads = .background_size, .frames = "to { background-size: 20px 20px, 0px 0px }", .own = "background-size: 10px 10px", .shows = .{ .{ 12.5, 12.5, 7.5, 7.5 }, .{ 15, 15, 5, 5 }, .{ 17.5, 17.5, 2.5, 2.5 } } },
    .{ .reads = .background_size, .frames = "from { background-size: initial } to { background-size: 20px 20px, 0px 0px }", .shows = .{ .{ -1, -1, -1, -1 }, .{ 20, 20, 0, 0 }, .{ 20, 20, 0, 0 } } },
    .{ .reads = .background_size, .frames = "from { background-size: inherit } to { background-size: 20px 20px, 0px 0px }", .around = "background-size: 100px 100px", .shows = .{ .{ 80, 80, 75, 75 }, .{ 60, 60, 50, 50 }, .{ 40, 40, 25, 25 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 0px auto, 0px 0px } to { background-size: 40px auto, 40px 40px }", .shows = .{ .{ 10, -1, 10, 10 }, .{ 20, -1, 20, 20 }, .{ 30, -1, 30, 30 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 0px 20px, contain } to { background-size: 40px 60px, contain }", .shows = .{ .{ 10, 30, -2, -2 }, .{ 20, 40, -2, -2 }, .{ 30, 50, -2, -2 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 0px 20px, contain } to { background-size: 40px 60px, cover }", .shows = .{ .{ 0, 20, -2, -2 }, .{ 40, 60, -3, -3 }, .{ 40, 60, -3, -3 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 0px auto, 0px 0px } to { background-size: auto 40px, 40px 40px }", .shows = .{ .{ 0, -1, 0, 0 }, .{ -1, 40, 40, 40 }, .{ -1, 40, 40, 40 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 0px } to { background-size: 80px }", .shows = .{ .{ 20, -1, 20, -1 }, .{ 40, -1, 40, -1 }, .{ 60, -1, 60, -1 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 0px 0px, 80px 0px } to { background-size: 40px 40px, 80px 80px, 0px 80px }", .own = "background-image: linear-gradient(red, blue), linear-gradient(red, blue), linear-gradient(red, blue)", .shows = .{ .{ 10, 10, 80, 20 }, .{ 20, 20, 80, 40 }, .{ 30, 30, 80, 60 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 10px 50% } to { background-size: 100% 20px }", .shows = .{ .{ 32.5, 42.5, 32.5, 42.5 }, .{ 55, 35, 55, 35 }, .{ 77.5, 27.5, 77.5, 27.5 } } },
    .{ .reads = .background_size, .frames = "from { background-size: min(50%, 20px) 0 } to { background-size: 60px max(10%, 40px) }", .shows = .{ .{ 30, 10, 30, 10 }, .{ 40, 20, 40, 20 }, .{ 50, 30, 50, 30 } } },
    .{ .reads = .background_size, .frames = "from { background-size: min(50%, 20px) } to { background-size: 60px }", .shows = .{ .{ 30, -1, 30, -1 }, .{ 40, -1, 40, -1 }, .{ 50, -1, 50, -1 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 60px 60px, 260px 260px } to { background-size: 160px 160px }", .own = "background-size: 40px 40px; animation-composition: add", .shows = .{ .{ 125, 125, 275, 275 }, .{ 150, 150, 250, 250 }, .{ 175, 175, 225, 225 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 40px 80px, 180% 160% } to { background-size: 80% 40% }", .own = "background-size: 20% 40%; animation-composition: accumulate", .shows = .{ .{ 70, 110, 175, 170 }, .{ 80, 100, 150, 140 }, .{ 90, 90, 125, 110 } } },
    .{ .reads = .background_size, .frames = "from { background-size: 100px 150px } to { background-size: 200px 250px }", .own = "background-size: auto, contain; animation-composition: add", .shows = .{ .{ 125, 175, 125, 175 }, .{ 150, 200, 150, 200 }, .{ 175, 225, 175, 225 } } },
    .{ .reads = .background_size, .frames = "to { background-size: auto 200px, contain }", .own = "background-size: auto 100px, contain", .shows = .{ .{ -1, 125, -2, -2 }, .{ -1, 150, -2, -2 }, .{ -1, 175, -2, -2 } } },
    .{ .reads = .background_size, .start = "background-size: 0 0", .own = "background-size: 40px 80px", .shows = .{ .{ 10, 20, 10, 20 }, .{ 20, 40, 20, 40 }, .{ 30, 60, 30, 60 } } },
    .{ .reads = .background_size, .start = "background-size: 0 0", .own = "background-size: cover", .shows = .{ .{ -3, -3, -3, -3 }, .{ -3, -3, -3, -3 }, .{ -3, -3, -3, -3 } } },
    .{ .reads = .background_size, .start = "background-size: 0 0", .own = "background-size: cover; transition-behavior: allow-discrete", .shows = .{ .{ 0, 0, 0, 0 }, .{ -3, -3, -3, -3 }, .{ -3, -3, -3, -3 } } },
    .{ .reads = .background_size, .start = "background-size: 50%", .own = "background-size: 100%", .shows = .{ .{ 62.5, -1, 62.5, -1 }, .{ 75, -1, 75, -1 }, .{ 87.5, -1, 87.5, -1 } } },
    .{ .reads = .object_position, .frames = "to { object-position: left top }", .own = "object-position: 40px 60px", .shows = .{ .{ 30, 45, 0, 0 }, .{ 20, 30, 0, 0 }, .{ 10, 15, 0, 0 } } },
    .{ .reads = .object_position, .frames = "from { object-position: initial } to { object-position: center top }", .shows = .{ .{ 50, 37.5, 0, 0 }, .{ 50, 25, 0, 0 }, .{ 50, 12.5, 0, 0 } } },
    .{ .reads = .object_position, .frames = "from { object-position: 20px 20px } to { object-position: 100px 60% }", .shows = .{ .{ 40, 30, 0, 0 }, .{ 60, 40, 0, 0 }, .{ 80, 50, 0, 0 } } },
    .{ .reads = .object_position, .frames = "from { object-position: left 60% top 80% } to { object-position: right 80% bottom 40% }", .own = "object-position: top 20% left 40%; animation-composition: add", .shows = .{ .{ 90, 95, 0, 0 }, .{ 80, 90, 0, 0 }, .{ 70, 85, 0, 0 } } },
    .{ .reads = .object_position, .start = "object-position: 0 1em", .own = "font-size: 10px; object-position: 100% 50px", .shows = .{ .{ 25, 20, 0, 0 }, .{ 50, 30, 0, 0 }, .{ 75, 40, 0, 0 } } },
    .{ .reads = .object_position, .start = "object-position: 0 0", .own = "object-position: 100% 50px; transition-property: background-position", .shows = .{ .{ 100, 50, 0, 0 }, .{ 100, 50, 0, 0 }, .{ 100, 50, 0, 0 } } },
    .{ .reads = .object_position, .frames = "from { object-position: min(50%, 20px) 0 } to { object-position: 60px max(10%, 40px) }", .shows = .{ .{ 30, 10, 0, 0 }, .{ 40, 20, 0, 0 }, .{ 50, 30, 0, 0 } } },
    .{ .reads = .object_position, .frames = "from { object-position: 10px 10px } to { object-position: min(50%, 20px) 0 }", .own = "object-position: min(10%, 40px) 0; animation-composition: add", .shows = .{ .{ 22.5, 7.5, 0, 0 }, .{ 25, 5, 0, 0 }, .{ 27.5, 2.5, 0, 0 } } },
    .{ .reads = .object_position, .start = "object-position: 0 0", .own = "object-position: min(100%, 40px) max(20%, 40px)", .shows = .{ .{ 10, 10, 0, 0 }, .{ 20, 20, 0, 0 }, .{ 30, 30, 0, 0 } } },
    .{ .reads = .object_position, .start = "object-position: clamp(10px, 80%, 40px) 0", .own = "object-position: 80px 40px", .shows = .{ .{ 50, 10, 0, 0 }, .{ 60, 20, 0, 0 }, .{ 70, 30, 0, 0 } } },
};

const page_sheet =
    \\.page { display: block; width: 400px }
    \\.card { width: 400px; height: 60px }
    \\.shown { display: block; width: 80px; height: 40px; background-image: linear-gradient(red, blue), linear-gradient(red, blue); animation: 4s linear paused }
    \\.started { transition: all 4000s linear }
    \\
;

test "background-position, background-size and object-position move by their computed values, layer by layer (css-backgrounds-3 §the-background-position)" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var sheet: std.Io.Writer.Allocating = .init(arena);
    const out = &sheet.writer;
    try out.writeAll(page_sheet);
    const picture = try image.encodePng(arena, 1, 1, &.{ 255, 0, 0, 255 });
    var cards: std.ArrayList(Element) = .empty;
    for (&cases, 0..) |*case, i| {
        try out.print("@keyframes first{d} {{ {s} }} @keyframes second{d} {{ {s} }} .around{d} {{ {s} }} ", .{ i, case.frames, i, case.second, i, case.around });
        try out.print(".shown{d} {{ ", .{i});
        if (case.frames.len != 0) try out.print("animation-name: first{d}", .{i});
        if (case.second.len != 0) try out.print(", second{d}", .{i});
        try out.print("; {s} }} @starting-style {{ .shown{d} {{ {s} }} }}\n", .{ case.own, i, case.start });
        for (1..4) |second| {
            const list = try arena.dupe(Tape.Class, &.{ .fromName("shown"), .fromName(try arena.print("shown{d}", .{i})), .fromName(try arena.print("at{d}", .{second})), .fromName(if (case.start.len != 0) "started" else "animated") });
            const shown = try arena.create(Element);
            shown.* = .{ .box = .{ .classes = list }, .picture = if (case.reads == .object_position) picture else null };
            const around = try arena.dupe(Tape.Class, &.{ .fromName("card"), .fromName(try arena.print("around{d}", .{i})) });
            try cards.append(arena, .{ .box = .{ .id = .index(cards.items.len), .classes = around }, .children = shown[0..1] });
        }
    }
    for (1..4) |second| try out.print(".at{d} {{ animation-delay: -{d}s; transition-delay: -{d}000s }}\n", .{ second, second, second });

    var window = try examples.open(&.{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = cards.items }, sheet.written());
    defer window.deinit();
    var node = examples.find(&window, .named("page")) + 2;
    var differ: usize = 0;
    for (&cases) |*case| for (case.shows) |wanted| {
        const shown = shownOf(&window, node, case.reads);
        const is_same = for (wanted, shown) |a, b| {
            if (@abs(a - b) > 0.06) break false;
        } else true;
        if (!is_same) {
            differ += 1;
            std.debug.print("{t} | {s} | {s} | {s} | {s}: {any} is not {any}\n", .{ case.reads, case.frames, case.second, case.start, case.own, shown, wanted });
        }
        node += 2;
    };
    try testing.expectEqual(0, differ);
}

/// What `property` of element `node` is, as a case has it.
fn shownOf(window: *const TestWindow, node: u32, property: style.Animatable) [4]f32 {
    const tape = &window.core.views.items(.tape)[0];
    const decor = &tape.decors.items[tape.decorOf(node).?];
    if (property == .object_position) {
        if (decor.effect.images) |images| if (images.object_position) |at| return .{ at.x.resolve(100), at.y.resolve(100), 0, 0 };
        const at = decor.image.?.position;
        return .{ at.x.resolve(100, 0), at.y.resolve(100, 0), 0, 0 };
    }
    const alone = [1]style.Background{.{ .image = .none }};
    const layers = if (decor.gradient != null) &alone else decor.effect.backgrounds;
    var shown: [4]f32 = undefined;
    for (&shown, 0..) |*number, i| {
        const layer = &layers[(if (property == .background_size) i / 2 else i) % layers.len];
        const at = layer.place();
        number.* = switch (property) {
            .background_position_x => at.x.resolve(100),
            .background_position_y => at.y.resolve(100),
            else => switch (layer.size) {
                .contain => -2,
                .cover => -3,
                .size => |size| (if (i % 2 == 0) size.width else size.height).resolve(100) orelse -1,
            },
        };
    }
    return shown;
}

test "zoom multiplies the lengths of layers in motion, and not their shares (css-viewport-1 §zoom-property)" {
    var window = try examples.open(&.{ .box = .{ .id = .named("shown"), .classes = classes(&.{"shown"}) } },
        \\.shown { width: 80px; height: 40px; zoom: 2; background-image: linear-gradient(red, blue), linear-gradient(red, blue); animation: move 4s linear -1s paused }
        \\@keyframes move { from { background-position: 0 0, 10% 0; background-size: 0 } to { background-position: 40px 0, max(20px, 50%) 0; background-size: 80px } }
    );
    defer window.deinit();
    const node = examples.find(&window, .named("shown"));
    try testing.expectEqual([4]f32{ 20, 20, 20, 20 }, shownOf(&window, node, .background_position_x));
    try testing.expectEqual([4]f32{ 40, -1, 40, -1 }, shownOf(&window, node, .background_size));
}

test "eight layers move each by itself, and an element with more moves none" {
    const gpa = testing.allocator;
    const images: [9][]const u8 = @splat("linear-gradient(red, blue)");
    for ([_]usize{ 8, 9 }, [_]f32{ 15, 6 }) |count, wanted| {
        const list = try std.mem.join(gpa, ", ", images[0..count]);
        defer gpa.free(list);
        const sheet = try gpa.print(
            \\.shown {{ width: 80px; height: 40px; background-image: {s}; background-position: 6px 0; animation: move 4s linear -2s paused }}
            \\@keyframes move {{ from {{ background-position: 0 0, 10px 0 }} to {{ background-position: min(50%, 20px) 0 }} }}
        , .{list});
        defer gpa.free(sheet);
        var window = try examples.open(&.{ .box = .{ .id = .named("shown"), .classes = classes(&.{"shown"}) } }, sheet);
        defer window.deinit();
        const tape = &window.core.views.items(.tape)[0];
        const layers = tape.decors.items[tape.decorOf(examples.find(&window, .named("shown"))).?].effect.backgrounds;
        try testing.expectEqual(count, layers.len);
        try testing.expectEqual(wanted, layers[7].place().x.resolve(100));
    }
}

const sliding_sheet =
    \\.card { width: 200px; height: 100px; background: linear-gradient(90deg, #eee, #fff, #eee) 0 0 / 200% 100%; transition: background 1s linear }
    \\.inner { width: 80px; height: 40px; background-image: linear-gradient(red, blue); transition: background-position-x 1s linear, background-size 1s linear }
    \\.on { background-position: 100% 0 }
    \\.on .inner { background-position: 40px 0 }
    \\
;

test "a picture's place, its corners and its border shape each move while the others do" {
    const picture = try image.encodePng(testing.allocator, 1, 1, &.{ 255, 0, 0, 255 });
    defer testing.allocator.free(picture);
    const parts = [_][2][]const u8{
        .{ "object-position: min(50%, 20px) 0", "object-position: 60px max(10%, 40px)" },
        .{ "border-radius: min(50%, 10px)", "border-radius: 30px" },
        .{ "border-shape: circle(10px)", "border-shape: circle(min(50%, 30px))" },
    };
    // Each set of the parts moves, and in the end the element has its own again.
    for (1..8) |moving| {
        errdefer std.debug.print("{b}\n", .{moving});
        var sheet: std.Io.Writer.Allocating = .init(testing.allocator);
        defer sheet.deinit();
        const out = &sheet.writer;
        for ([_][]const u8{ "shown", "on" }, 0..) |name, end| {
            try out.print(".{s} {{ width: 100px; height: 100px; ", .{name});
            for (parts, 0..) |part, i| if ((moving >> @intCast(i)) & 1 != 0) try out.print("{s}; ", .{part[end]});
            try out.writeAll("transition: all 1s linear }\n");
        }
        const off = examples.classes(&.{"shown"});
        var root: Element = .{ .picture = picture, .box = .{ .id = .named("shown"), .classes = off } };
        var window: TestWindow = try .init(testing.allocator, testing.io, examples.Page, .{ .root = &root }, .{ .sheet = sheet.written() });
        defer window.deinit();
        try window.frame();
        const tape = &window.core.views.items(.tape)[0];
        const node = examples.find(&window, .named("shown"));
        for (0..2) |turn| {
            const start: i96 = @as(i96, turn) * 4000;
            for ([_]bool{ true, false }, [_]i96{ start, start + 2000 }) |is_on, from| {
                try stepTo(&window, from);
                root.box.classes = if (is_on) examples.classes(&.{ "shown", "on" }) else off;
                window.invalidate();
                try window.frame();
                for ([_]i96{ 0, 250, 500, 1000 }) |ms| {
                    try stepTo(&window, from + ms);
                    const way = @as(f32, @floatFromInt(ms)) / 1000;
                    const t = if (is_on) way else 1 - way;
                    const decor = &tape.decors.items[tape.decorOf(node).?];
                    if (moving & 1 != 0) {
                        const at = shownOf(&window, node, .object_position);
                        try testing.expectApproxEqAbs(20 + 40 * t, at[0], 0.01);
                        try testing.expectApproxEqAbs(40 * t, at[1], 0.01);
                    }
                    if (moving & 4 != 0) {
                        const shape = decor.effect.images.?.contour.?.border_shape.?.outer.shape.?;
                        const radius = if (shape == .calculated) shape.calculated.circle.radius.length.resolve(100) else shape.circle.radius.length.resolve(100);
                        try testing.expectApproxEqAbs(10 + 20 * t, radius, 0.01);
                    } else if (moving & 2 != 0) {
                        const contour: style.paint.Contour = if (decor.effect.images) |images| images.contour orelse .{} else .{};
                        const radius = switch (contour.radii[0]) {
                            .box => tape.nodes.items(.paint)[node].radius.top_left,
                            .radius => |both| both.x.resolve(100),
                            .calculated => |both| both.x.resolve(100),
                        };
                        try testing.expectApproxEqAbs(10 + 20 * t, radius, 0.01);
                    }
                }
            }
        }
        try testing.expect(!animation.isRunning(&window.core.scene.animations));
    }
}

test "a transition of a layer's place runs no body, goes on across a restyle, and leaves the element its own" {
    var dial: Dial = .{};
    try dial.init(sliding_sheet);
    defer dial.window.deinit();
    const window = &dial.window;
    const tape = &window.core.views.items(.tape)[0];
    const card = examples.find(window, .named("card"));
    const inner = examples.find(window, .named("inner"));
    const first = tape.decors.items[tape.decorOf(inner).?];
    try testing.expect(first.gradient != null);
    for (0..3) |turn| {
        const start: i96 = @as(i96, turn) * 3000;
        try dial.step(start);
        try dial.turn(true);
        for ([_]i96{ 250, 500, 750 }) |ms| {
            try dial.step(start + ms);
            try testing.expectEqual(0, window.core.stats.views_rendered);
            const share = @as(f32, @floatFromInt(ms)) / 1000;
            try testing.expectApproxEqAbs(100 * share, shownOf(window, card, .background_position_x)[0], 0.01);
            try testing.expectApproxEqAbs(40 * share, shownOf(window, inner, .background_position_x)[0], 0.01);
            try testing.expectEqual([4]f32{ 200, 100, 200, 100 }, shownOf(window, card, .background_size));
            // The body's next run gives the element its layers again.
            window.invalidate();
            try window.frame();
            try testing.expectApproxEqAbs(40 * share, shownOf(window, inner, .background_position_x)[0], 0.01);
        }
        try dial.step(start + 1001);
        try testing.expectEqual(40, shownOf(window, inner, .background_position_x)[0]);
        try dial.turn(false);
        try dial.step(start + 2500);
        const decor = tape.decors.items[tape.decorOf(inner).?];
        try testing.expectEqual(first.gradient, decor.gradient);
        try testing.expectEqual(0, decor.effect.backgrounds.len);
    }
}

test "a motion that names a background keeps nothing of an element with no layer" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes glow { from { background: red } to { background: blue } }
        \\.card { width: 200px; height: 100px; background: red; transition: all 1s linear }
        \\.inner { width: 80px; height: 40px; animation: glow 1s linear infinite }
        \\.on { background: blue }
    );
    defer dial.window.deinit();
    const moves: style.Animatable.Set = .initMany(&.{ .background_position_x, .background_position_y, .background_size, .object_position });
    const table = &dial.window.core.scene.animations;
    for ([_]bool{ true, false }) |is_on| {
        try dial.turn(is_on);
        try dial.step(if (is_on) 500 else 1500);
        for (table.entries.keys()) |key| try testing.expect(!moves.contains(key.property));
        for (table.stored.keys()) |key| try testing.expect(!moves.contains(key.property));
    }
}

test "a frame that moves layers allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, font_size_examples.Card, .{ .is_on = &is_on }, .{ .sheet = sliding_sheet ++
        \\@keyframes slide { from { background-position: min(10%, 9px) 4px; background-size: 40px } to { background-position: 50% 2em; background-size: max(20%, 9px) } }
        \\.card { animation: slide 300ms linear infinite alternate, slide 170ms linear infinite; animation-composition: replace, add }
    });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    for (1..9) |tenth| {
        const before = failing;
        try stepTo(&window, @as(i96, tenth) * 100);
        if (tenth < 3) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
