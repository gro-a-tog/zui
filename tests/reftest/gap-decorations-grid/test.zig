//! Lines in the gaps of grids (css-gaps-1 §3): around an item that spans a gap
//! by each value of `column-rule-break`, joined and inset at their ends, beside
//! the items that `rule-visibility-items` names, in a list of values, and where
//! tracks collapse.

const zui = @import("zui");

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = &.{ .named("item"), .named(name) } }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{.named("page")} });
    defer ui.close(page);
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("at0") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("none"), .named("at1") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("crossed"), .named("at2") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("joined"), .named("at3") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("between"), .named("at4") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("inset"), .named("at5") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("fit"), .named("at6") } });
        defer ui.close(box);
        for (0..2) |_| leaf(ui, "cell");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("list"), .named("at7") } });
        defer ui.close(box);
        for (0..9) |_| leaf(ui, "cell");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("around"), .named("at8") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
}
