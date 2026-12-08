//! `:lang()` by an inherited `lang` attribute and by extended ranges, and
//! `:dir()` by an inherited `dir` attribute.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn attribute(comptime name: []const u8, comptime value: []const u8) []const zui.style.Attribute {
    return comptime list: {
        const final = [_]zui.style.Attribute{.{ .name = .named(name), .value = value }};
        break :list &final;
    };
}

fn box(ui: *zui.Ui, attributes: []const zui.style.Attribute) void {
    ui.close(ui.open(.{ .classes = classes(&.{"box"}), .attributes = attributes }));
}

fn plain(ui: *zui.Ui, attributes: []const zui.style.Attribute) void {
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "plain" }), .attributes = attributes }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}), .attributes = attribute("lang", "de-CH") });
        defer ui.close(row);
        box(ui, &.{});
        box(ui, attribute("lang", "fr"));
        const wrap = ui.open(.{});
        box(ui, &.{});
        ui.close(wrap);
        box(ui, attribute("lang", "de"));
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}), .attributes = attribute("dir", "rtl") });
        defer ui.close(row);
        box(ui, &.{});
        box(ui, attribute("dir", "ltr"));
        const wrap = ui.open(.{});
        box(ui, &.{});
        ui.close(wrap);
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        plain(ui, &.{});
        plain(ui, attribute("lang", "en-GB"));
    }
}
