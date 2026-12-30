//! Effect groups whose records share a segment with what changes beside them,
//! each frame drawn from its damage and compared with the whole redraw. A
//! change beside a group draws where it shows, and one inside it draws all
//! that its filter or its mask spreads it over.

const std = @import("std");
const testing = std.testing;
const Ui = @import("../Ui.zig");
const Class = @import("../Tape.zig").Class;
const Renderer = @import("Renderer.zig");
const Window = @import("../testing.zig").Window;

const State = struct {
    has_caret: bool = false,
    blurred: Color = .red,
    masked: Color = .red,
    shape: Shape = .flat,
    amount: Amount = .little,

    const Color = enum { red, green };
    const Shape = enum { flat, steep };
    const Amount = enum { little, much };
};

/// A blurred box around another, a masked one around another, a shaped box
/// with blurred shadows, and a caret, in one view.
const Page = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        const blurred = ui.open(.{ .classes = &.{ .named("blurred"), named(state.amount) } });
        ui.close(ui.open(.{ .classes = &.{ .named("inner"), named(state.blurred) } }));
        ui.close(blurred);
        const masked = ui.open(.{ .classes = &.{ .named("masked"), named(state.amount) } });
        ui.close(ui.open(.{ .classes = &.{ .named("inner"), named(state.masked) } }));
        ui.close(masked);
        ui.close(ui.open(.{ .classes = &.{ .named("shaped"), named(state.shape) } }));
        ui.close(ui.open(.{ .classes = &.{ .named("caret"), if (state.has_caret) .named("lit") else .named("dark") } }));
    }

    fn named(value: anytype) Class {
        return switch (value) {
            inline else => |tag| .named(@tagName(tag)),
        };
    }

    const sheet =
        \\.page { width: 100%; height: 100%; flex-direction: row; gap: 16px; padding: 16px; background-color: #f4f1ea }
        \\.blurred { width: 30px; height: 30px; filter: blur(2px) }
        \\.blurred.much { filter: blur(3px) }
        \\.masked { width: 30px; height: 30px; mask-image: linear-gradient(90deg, #000, #0000) }
        \\.masked.much { mask-image: linear-gradient(90deg, #000, #0008) }
        \\.inner { width: 20px; height: 20px }
        \\.red { background-color: #dc2626 }
        \\.green { background-color: #16a34a }
        \\.shaped { width: 40px; height: 30px; background-color: #fff; box-shadow: 0 2px 6px #11182780, 0 1px 3px #dc262680 }
        \\.flat { border-shape: polygon(0 10%, 50% 0, 100% 10%, 100% 100%, 0 100%) }
        \\.steep { border-shape: polygon(0 40%, 50% 0, 100% 40%, 100% 100%, 0 100%) }
        \\.caret { width: 2px; height: 17px }
        \\.lit { background-color: #111827 }
        \\.dark { background-color: #11182710 }
    ;
};

test "a change beside an effect group draws where it shows, and one inside draws what the group spreads it over" {
    const gpa = testing.allocator;
    const io = testing.io;
    for ([_]f32{ 1, 2 }) |scale| {
        var state: State = .{};
        var window: Window = try .init(gpa, io, Page, .{ .state = &state }, .{ .has_damage = true, .size = .{ .w = 190, .h = 62 }, .scale = scale, .sheet = Page.sheet });
        defer window.deinit();
        const drawn = &window.core.scene;
        try window.frame();
        const size = drawn.pixelSize();
        var partial: Renderer = try .init(gpa, io, .headless, size);
        defer partial.deinit();
        var whole: Renderer = try .init(gpa, io, .headless, size);
        defer whole.deinit();
        try partial.draw(drawn);
        drawn.damage.clear();
        const all = @as(u64, size[0]) * size[1];
        // The caret's box with the half pixel of its edge's smoothing.
        const caret: u64 = @trunc(@ceil(4 * scale) * @ceil(19 * scale));
        const steps = [_]struct { state: State, most: u64 }{
            .{ .state = .{ .has_caret = true }, .most = caret },
            .{ .state = .{}, .most = caret },
            .{ .state = .{ .blurred = .green }, .most = all / 3 },
            .{ .state = .{ .blurred = .green, .masked = .green }, .most = all / 3 },
            .{ .state = .{ .blurred = .green, .masked = .green, .shape = .steep }, .most = all / 2 },
            .{ .state = .{ .blurred = .green, .masked = .green, .shape = .steep, .amount = .much }, .most = all - 1 },
            .{ .state = .{ .has_caret = true, .blurred = .green, .masked = .green, .shape = .steep, .amount = .much }, .most = caret },
        };
        for (steps, 0..) |step, at| {
            state = step.state;
            window.invalidate();
            try window.frame();
            try partial.draw(drawn);
            whole.is_kept = false;
            try whole.draw(drawn);
            drawn.damage.clear();
            errdefer std.debug.print("step {d} at scale {d}: {d} of at most {d} pixels\n", .{ at, scale, partial.pixels_drawn, step.most });
            try testing.expectEqualSlices(u8, whole.pixels(), partial.pixels());
            try testing.expect(partial.pixels_drawn > 0 and partial.pixels_drawn <= step.most);
        }
    }
}
