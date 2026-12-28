//! Lines in the gaps of flex containers (css-gaps-1 §3.1): between the items of
//! a line and between lines, wrapped, reversed, spread out, in a column, inset at
//! their ends, and broken where gaps meet theirs.

const zui = @import("zui");

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = &.{ .named("item"), .named(name) } }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{.named("page")} });
    defer ui.close(page);
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("at0") } });
        defer ui.close(box);
        for (0..5) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("reverse"), .named("at1") } });
        defer ui.close(box);
        for (0..5) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("up"), .named("at2") } });
        defer ui.close(box);
        for (0..5) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("spread"), .named("at3") } });
        defer ui.close(box);
        for (0..5) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("down"), .named("at4") } });
        defer ui.close(box);
        for (0..5) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("inset"), .named("at5") } });
        defer ui.close(box);
        for (0..5) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("crossed"), .named("at6") } });
        defer ui.close(box);
        for (0..5) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("single"), .named("at7") } });
        defer ui.close(box);
        for (0..3) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("none"), .named("at8") } });
        defer ui.close(box);
        for (0..5) |_| leaf(ui, "piece");
    }
}
