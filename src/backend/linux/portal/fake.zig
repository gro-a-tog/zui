//! A fake XDG desktop portal for a proof, on the session bus that
//! `DBUS_SESSION_BUS_ADDRESS` names, which must be a private bus that no
//! desktop uses. It takes `org.freedesktop.portal.Desktop`, says the color
//! scheme its argument names, `light`, `dark` or `none`, and answers until
//! the bus closes or `dev.zui.FakePortal.Quit` is called. Each call it
//! answers prints a line that starts with `fake portal:`.
//!
//! A person changes what it says with `dbus-send`, as
//! `src/backend/linux/portal/testing.zig` lists the calls:
//!
//!     dbus-send --bus=$ADDRESS --print-reply --dest=org.freedesktop.portal.Desktop \
//!         /org/freedesktop/portal/desktop dev.zui.FakePortal.SetColorScheme uint32:2

const std = @import("std");
const portal = @import("portal");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const scheme: u32 = if (args.len != 2)
        std.process.fatal("usage: {s} light|dark|none", .{args[0]})
    else if (std.mem.eql(u8, args[1], "dark"))
        1
    else if (std.mem.eql(u8, args[1], "light"))
        2
    else if (std.mem.eql(u8, args[1], "none"))
        0
    else
        std.process.fatal("usage: {s} light|dark|none", .{args[0]});
    const address = init.environ_map.get("DBUS_SESSION_BUS_ADDRESS") orelse
        std.process.fatal("DBUS_SESSION_BUS_ADDRESS names no bus", .{});

    var fake: portal.testing.Portal = try .connect(init.gpa, init.io, address);
    defer fake.deinit();
    fake.color_scheme = scheme;
    try fake.setAnswer(0, &.{"file:///tmp/zui%20portal/chosen%20note.txt"});
    var buffer: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    fake.out = &stdout.interface;
    fake.prefix = "fake portal: ";
    try fake.note("serving on {s}, color scheme {s}", .{ address, args[1] });
    try fake.serve();
}
