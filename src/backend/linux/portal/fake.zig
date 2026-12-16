//! A fake XDG desktop portal and a fake Secret Service for a proof, on the
//! session bus that `DBUS_SESSION_BUS_ADDRESS` names, which must be a
//! private bus that no desktop uses. It takes
//! `org.freedesktop.portal.Desktop`, says the color scheme its argument
//! names, `light`, `dark` or `none`, and answers until the bus closes or
//! `dev.zui.FakePortal.Quit` is called. It takes `org.freedesktop.secrets`
//! too and keeps what it is given in memory, unless `without-secrets`
//! follows the color scheme, which leaves the bus with no secret service.
//! Each call the portal answers prints a line that starts with
//! `fake portal:`, and each the secret service answers one that starts
//! with `fake secrets:`, which never holds a secret's bytes.
//!
//! A person changes what it says with `dbus-send`, as
//! `src/backend/linux/portal/testing.zig` and `FakeSecrets.zig` list the
//! calls:
//!
//!     dbus-send --bus=$ADDRESS --print-reply --dest=org.freedesktop.portal.Desktop \
//!         /org/freedesktop/portal/desktop dev.zui.FakePortal.SetColorScheme uint32:2
//!     dbus-send --bus=$ADDRESS --print-reply --dest=org.freedesktop.portal.Desktop \
//!         /org/freedesktop/portal/desktop dev.zui.FakePortal.InvokeAction string:message string:open
//!     dbus-send --bus=$ADDRESS --print-reply --dest=org.freedesktop.portal.Desktop \
//!         /org/freedesktop/portal/desktop dev.zui.FakePortal.RefusePictures boolean:true
//!     dbus-send --bus=$ADDRESS --print-reply --dest=org.freedesktop.secrets \
//!         /org/freedesktop/secrets dev.zui.FakeSecrets.Lock

const std = @import("std");
const portal = @import("portal");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const usage = "usage: {s} light|dark|none [without-secrets]";
    const has_secrets = args.len != 3;
    if (args.len == 3 and !std.mem.eql(u8, args[2], "without-secrets")) std.process.fatal(usage, .{args[0]});
    const scheme: u32 = if (args.len != 2 and args.len != 3)
        std.process.fatal(usage, .{args[0]})
    else if (std.mem.eql(u8, args[1], "dark"))
        1
    else if (std.mem.eql(u8, args[1], "light"))
        2
    else if (std.mem.eql(u8, args[1], "none"))
        0
    else
        std.process.fatal(usage, .{args[0]});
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
    if (!has_secrets) return fake.serve();

    var keyring: portal.testing.Secrets = try .connect(init.gpa, init.io, address);
    defer keyring.deinit();
    var keyring_buffer: [512]u8 = undefined;
    var keyring_stdout = std.Io.File.stdout().writerStreaming(init.io, &keyring_buffer);
    keyring.out = &keyring_stdout.interface;
    keyring.prefix = "fake secrets: ";
    try keyring.note("serving on {s}", .{address});
    // The keyring answers from a task of its own, which ends with the
    // portal.
    var serving = try init.io.concurrent(portal.testing.Secrets.serve, .{&keyring});
    defer serving.cancel(init.io) catch {};
    try fake.serve();
}
