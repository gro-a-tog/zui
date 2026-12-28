//! Lines in the gaps of a grid and of a flex container in each writing mode and
//! direction, whose lists of colors go along the flow (css-gaps-1 §2).

const zui = @import("zui");

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = &.{ .named("item"), .named(name) } }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{.named("page")} });
    defer ui.close(page);
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("rtl"), .named("at0") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("vrl"), .named("at1") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("vlr"), .named("at2") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("srl"), .named("at3") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("grid"), .named("slr"), .named("at4") } });
        defer ui.close(box);
        inline for (.{ "wide", "cell", "cell", "cell", "cell" }) |name| leaf(ui, name);
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("rtl"), .named("at5") } });
        defer ui.close(box);
        for (0..4) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("vrl"), .named("at6") } });
        defer ui.close(box);
        for (0..4) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("vlr"), .named("at7") } });
        defer ui.close(box);
        for (0..4) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("srl"), .named("at8") } });
        defer ui.close(box);
        for (0..4) |_| leaf(ui, "piece");
    }
    {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named("flex"), .named("slr"), .named("at9") } });
        defer ui.close(box);
        for (0..4) |_| leaf(ui, "piece");
    }
}
