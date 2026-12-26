//! A chat window with panels of glass, for `bench.zig`: a header whose tools
//! turn in a perspective, a list of rooms and a list of messages, each a view,
//! over stripes. One tool fades under the pointer for the whole run.

const zui = @import("zui");
const Ui = zui.Ui;

pub const size: zui.geometry.Size = .{ .w = 1280, .h = 720 };
/// The middle of the third tool of the header.
pub const pointer: zui.geometry.Point = .{ .x = 312 + 8 + 2 * 36 + 16, .y = 12 + 8 + 16 };

const rooms = 14;
const messages = 9;
const tools = 6;

pub const sheet =
    \\.page { width: 1280px; height: 720px; flex-direction: row; gap: 12px; padding: 12px; background-image: repeating-linear-gradient(60deg, #1d4ed8 0px 40px, #f59e0b 40px 80px) }
    \\.panel { border-radius: 12px; background-color: #ffffff40; backdrop-filter: blur(23px) saturate(1.25); padding: 8px; gap: 4px }
    \\.rooms { width: 288px; height: 696px }
    \\.room { width: 272px; height: 40px; border-radius: 8px; background-color: #ffffff1a; transition: background-color 150ms linear }
    \\.talk { width: 956px; height: 696px; gap: 12px }
    \\.header { width: 956px; height: 48px; flex-direction: row }
    \\.tool { width: 32px; height: 32px; border-radius: 6px; background-color: #0f172a20; transform: perspective(180px) translateZ(1px); transition: background-color 300s linear }
    \\.tool:hover { background-color: #0f172aff }
    \\.list { width: 956px; height: 636px }
    \\.message { width: 940px; height: 64px; padding: 6px; border-radius: 8px; background-color: #ffffff1a; filter: brightness(1.05) }
    \\.line { width: 600px; height: 10px; border-radius: 5px; background-color: #0f172ab0 }
    \\.bar { flex-direction: row; gap: 2px }
;

pub const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        {
            const panel = ui.open(.{ .classes = &.{ .named("panel"), .named("rooms") } });
            defer ui.close(panel);
            for (0..rooms) |room| ui.close(ui.open(.{ .id = .index(room), .classes = &.{.named("room")} }));
        }
        const talk = ui.open(.{ .classes = &.{.named("talk")} });
        defer ui.close(talk);
        {
            const header = ui.open(.{ .classes = &.{ .named("panel"), .named("header") } });
            defer ui.close(header);
            for (0..tools) |tool| ui.close(ui.open(.{ .id = .index(tool), .classes = &.{.named("tool")} }));
        }
        const list = ui.open(.{ .classes = &.{ .named("panel"), .named("list") } });
        defer ui.close(list);
        for (0..messages) |message| _ = ui.mount(Message, .{}, .{ .id = .index(message) });
    }
};

const Message = struct {
    pub const Props = struct {};

    pub fn render(_: *Message, ui: *Ui, _: Props) !void {
        const message = ui.open(.{ .classes = &.{.named("message")} });
        defer ui.close(message);
        for (0..2) |line| ui.close(ui.open(.{ .id = .index(line), .classes = &.{.named("line")} }));
        const bar = ui.open(.{ .classes = &.{.named("bar")} });
        defer ui.close(bar);
        for (0..tools) |tool| ui.close(ui.open(.{ .id = .index(10 + tool), .classes = &.{.named("tool")} }));
    }
};
