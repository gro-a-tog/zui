//! A class compiled from a sheet that sets one side of a field goes over
//! another class on that side alone, as CSS cascades each longhand on its
//! own: `margin-top`, `padding-left` and `border-bottom-width` over a class
//! that sets the margin, the padding and the border whole.

const zui = @import("zui");

const sheet = zui.css.sheet(
    \\.page { padding: 10px; flex-direction: row; align-items: flex-start; background-color: #f3f4f6 }
    \\.tile { width: 50px; height: 50px; background-color: #3b82f6 }
    \\.spaced { margin: 12px; padding: 12px; border: 6px solid #1e3a8a }
    \\.lifted { margin-top: 40px; padding-left: 0; border-bottom-width: 0 }
    \\.inner { width: 20px; height: 20px; background-color: #f59e0b }
);

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open((zui.style.Box{}).with(comptime sheet.class("page").box));
    defer ui.close(page);
    const tile = comptime sheet.class("tile");
    const spaced = comptime tile.with(sheet.class("spaced"));
    const inner = comptime (zui.style.Box{}).with(sheet.class("inner").box);
    {
        const node = ui.open((zui.style.Box{}).with(spaced.box));
        defer ui.close(node);
        ui.close(ui.open(inner));
    }
    {
        const node = ui.open((zui.style.Box{}).with(comptime spaced.with(sheet.class("lifted")).box));
        defer ui.close(node);
        ui.close(ui.open(inner));
    }
}
