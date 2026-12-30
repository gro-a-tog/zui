//! A popover of glass over a window's own glass, for `bench.zig`: a box with
//! a tip and four shadows, so each shadow is an effect group with a blur, that
//! holds a search field over a grid of cells. Only the caret in the field
//! blinks.

const zui = @import("zui");
const Ui = zui.Ui;

pub const size: zui.geometry.Size = .{ .w = 1280, .h = 720 };

const cells = 48;

pub const sheet =
    \\.page { width: 1280px; height: 720px; background-image: repeating-linear-gradient(60deg, #1d4ed8 0px 40px, #f59e0b 40px 80px) }
    \\.shell { width: 1280px; height: 720px; background-color: #ffffff40; backdrop-filter: blur(23px) saturate(1.25) }
    \\.popover {
    \\  position: absolute; left: 825px; top: 260px; width: 344px; height: 404px; padding: 16px; gap: 12px;
    \\  background-color: #ffffffa0; backdrop-filter: blur(23px) saturate(1.25);
    \\  box-shadow: 0 12px 32px #0f172a30, 0 4px 20px #0f172a20, 0 2px 8px #0f172a20, 0 0 6px #0f172a10;
    \\  border-shape: shape(from 16px 0, hline to 161px, curve by 11px -9px with 6px 0 / 7.8px -9px, curve by 11px 9px with 3.2px 0 / 5px 9px,
    \\    hline to calc(100% - 16px), arc by 16px 16px of 16px cw, vline to calc(100% - 16px), arc by -16px 16px of 16px cw,
    \\    hline to 16px, arc by -16px -16px of 16px cw, vline to 16px, arc by 16px -16px of 16px cw, close) border-box
    \\}
    \\.field { width: 312px; height: 36px; flex-direction: row; padding: 9px; border-radius: 18px; background-color: #ffffff80; box-shadow: 0 1px 3px #0f172a30 }
    \\.caret { width: 1px; height: 17px }
    \\.cells { width: 312px; flex-direction: row; flex-wrap: wrap; gap: 8px }
    \\.cell { width: 32px; height: 32px; border-radius: 8px; background-color: #0f172a30 }
;

pub const Page = struct {
    pub const Props = struct { has_caret: *const bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("shell"), .classes = &.{.named("shell")} }));
        const popover = ui.open(.{ .id = .named("popover"), .classes = &.{.named("popover")} });
        defer ui.close(popover);
        {
            const field = ui.open(.{ .classes = &.{.named("field")} });
            defer ui.close(field);
            ui.close(ui.open(.{ .classes = &.{.named("caret")}, .background = if (props.has_caret.*) .rgb(0x0f172a) else .rgba(0) }));
        }
        const grid = ui.open(.{ .classes = &.{.named("cells")} });
        defer ui.close(grid);
        for (0..cells) |cell| ui.close(ui.open(.{ .id = .index(cell), .classes = &.{.named("cell")} }));
    }
};
