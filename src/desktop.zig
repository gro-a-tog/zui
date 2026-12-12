//! What the desktop does for an app beyond its windows: it says what the
//! user asked of every program, a light or dark color scheme, an accent
//! color, more contrast or less motion, it shows a dialog that asks for a
//! file or a folder, and it opens a link in the program the user picked for
//! it.
//!
//! It also says what a selection holds beside text: `Content` names the
//! kinds of data a body can ask a paste for and put on a selection, a
//! picture in one of four formats or files, which the clipboard of a
//! platform reads and offers by their MIME types.
//!
//! A backend may declare `Desktop`, which `App` makes once in `init`, as it
//! makes what the renderers of its windows share. A backend that declares
//! none gets `Null`, which says nothing and answers every dialog as failed,
//! as std/std.zig falls back to default options when the root file declares
//! no `std_options`. `check` tests the declarations with `@hasDecl`, as
//! std/start.zig tests the root file.
//!
//! A body asks with `Ui.chooseFile` and `Ui.openLink` in an event pass. Its
//! window keeps the request in its `Exchange` until the app's loop hands it
//! to the desktop, and the answer comes back to the body in an event pass of
//! its own, as a wake does, where `Ui.fileChosen` returns it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const input = @import("input.zig");
const query = @import("css/query.zig");
const Tape = @import("Tape.zig");

pub const Preferences = query.Preferences;

/// A kind of data a selection holds. Text is what `Ui.copy` puts there and
/// `Ui.requestPaste` asks for. The others reach a body that asks for them
/// with `Ui.requestPasteOf`, and a body puts a picture there with
/// `Ui.copyPicture`.
pub const Content = enum(u8) {
    /// UTF-8.
    text,
    /// A picture, as the bytes of a file of that format.
    png,
    jpeg,
    webp,
    gif,
    /// Files, as their paths, which `Paths` holds.
    files,

    /// The MIME type a platform's clipboard names the kind by. Text has
    /// several, and this is the one that says it is UTF-8.
    pub fn mime(content: Content) [:0]const u8 {
        return switch (content) {
            .text => "text/plain;charset=utf-8",
            .png => "image/png",
            .jpeg => "image/jpeg",
            .webp => "image/webp",
            .gif => "image/gif",
            .files => "text/uri-list",
        };
    }

    /// The kind beside text that the MIME type `name` names, or null for
    /// text and for a type zui does not read.
    pub fn ofMime(name: []const u8) ?Content {
        inline for (.{ Content.png, Content.jpeg, Content.webp, Content.gif, Content.files }) |content| {
            if (std.mem.eql(u8, name, comptime content.mime())) return content;
        }
        return null;
    }

    pub fn isPicture(content: Content) bool {
        return switch (content) {
            .png, .jpeg, .webp, .gif => true,
            .text, .files => false,
        };
    }
};

/// A set of kinds, as a paste may bring any of several.
pub const Contents = std.EnumSet(Content);

/// The kinds a paste brings, the best first: files before a picture of
/// them, since a file manager offers both for a copied picture file, a
/// picture before text, since a browser offers both for a copied picture,
/// and a format that loses nothing before one that does.
pub const paste_order = [_]Content{ .files, .png, .webp, .gif, .jpeg, .text };

/// The first kind of `paste_order` that is in both `accepted` and
/// `offered`, or null when they share none.
pub fn bestContent(accepted: Contents, offered: Contents) ?Content {
    for (paste_order) |content| {
        if (accepted.contains(content) and offered.contains(content)) return content;
    }
    return null;
}

/// Every picture format.
pub const pictures: Contents = .initMany(&.{ .png, .jpeg, .webp, .gif });

/// A picture as a selection holds it: the bytes of an image file.
pub const Picture = struct {
    /// Which format the bytes are in, one of `pictures`.
    format: Content,
    bytes: []const u8,
};

test Content {
    try std.testing.expectEqual(.png, Content.ofMime("image/png"));
    try std.testing.expectEqual(.files, Content.ofMime("text/uri-list"));
    try std.testing.expectEqual(null, Content.ofMime("text/plain;charset=utf-8"));
    try std.testing.expectEqual(null, Content.ofMime("image/svg+xml"));
    for (std.enums.values(Content)) |content| {
        try std.testing.expectEqual(pictures.contains(content), content.isPicture());
        if (content != .text) try std.testing.expectEqual(content, Content.ofMime(content.mime()));
    }
}

test bestContent {
    const all: Contents = .full;
    try std.testing.expectEqual(.files, bestContent(all, all));
    try std.testing.expectEqual(.png, bestContent(all, .initMany(&.{ .text, .jpeg, .png })));
    try std.testing.expectEqual(.text, bestContent(.initOne(.text), all));
    try std.testing.expectEqual(null, bestContent(pictures, .initMany(&.{ .text, .files })));
}

/// A dialog that asks the user for a file to open, a place to save one, or
/// a folder. Its strings and lists are the caller's, as the slices of
/// `std.process.SpawnOptions` (std/process.zig) are, and the window copies
/// them when a body asks.
pub const FileDialog = struct {
    kind: Kind = .open,
    /// What the dialog's title bar says.
    title: []const u8 = "",
    /// The label of the button that accepts, or empty for the desktop's own.
    accept_label: []const u8 = "",
    /// Whether the user may choose more than one file to open.
    is_multiple: bool = false,
    /// The filters the dialog offers, the first of them chosen at first.
    /// The user may still choose a file that none of them matches.
    filters: []const Filter = &.{},
    /// The name a file to save takes at first.
    suggested_name: []const u8 = "",
    /// The folder the dialog shows at first, or empty for the desktop's
    /// choice.
    folder: []const u8 = "",

    pub const Kind = enum {
        /// Files that exist, to open.
        open,
        /// A path to save a file at, which may not exist yet.
        save,
        /// A folder.
        folder,
    };
};

/// A set of files a dialog offers to show alone.
pub const Filter = struct {
    /// What a person reads, such as "Images".
    name: []const u8,
    patterns: []const Pattern,

    pub const Pattern = union(enum) {
        /// A glob such as `*.png`, which compares case.
        glob: []const u8,
        /// A MIME type such as `image/png`.
        mime: []const u8,
    };
};

/// What a body asks of the desktop.
pub const Request = union(enum) {
    file: FileDialog,
    /// A link to open in the program the user picked for it, such as
    /// `https://ziglang.org/`.
    link: []const u8,

    /// A copy of `request` whose strings and lists `arena` holds.
    pub fn clone(request: Request, arena: Allocator) Allocator.Error!Request {
        switch (request) {
            .link => |uri| return .{ .link = try arena.dupe(u8, uri) },
            .file => |dialog| {
                var copy = dialog;
                copy.title = try arena.dupe(u8, dialog.title);
                copy.accept_label = try arena.dupe(u8, dialog.accept_label);
                copy.suggested_name = try arena.dupe(u8, dialog.suggested_name);
                copy.folder = try arena.dupe(u8, dialog.folder);
                const filters = try arena.alloc(Filter, dialog.filters.len);
                for (filters, dialog.filters) |*to, from| {
                    const patterns = try arena.alloc(Filter.Pattern, from.patterns.len);
                    for (patterns, from.patterns) |*pattern, given| pattern.* = switch (given) {
                        .glob => |glob| .{ .glob = try arena.dupe(u8, glob) },
                        .mime => |mime| .{ .mime = try arena.dupe(u8, mime) },
                    };
                    to.* = .{ .name = try arena.dupe(u8, from.name), .patterns = patterns };
                }
                copy.filters = filters;
                return .{ .file = copy };
            },
        }
    }
};

/// A request, with the body that asked it.
pub const Asked = struct {
    /// The key of the view whose body asked, which hears the answer.
    view: Tape.Key,
    /// What the body named the request, which `Ui.fileChosen` takes.
    id: Tape.Id,
    request: Request,
};

/// How a dialog ended, as `std.process.Child.Term` (std/process/Child.zig)
/// says how a child ended.
pub const Answer = union(enum) {
    /// The paths the user chose, at least one.
    chosen: Paths,
    /// The user closed the dialog and chose nothing.
    cancelled,
    /// No dialog showed: no desktop answers, or it failed.
    failed,
};

/// Paths in one buffer, each followed by a NUL, which no path holds.
pub const Paths = struct {
    bytes: []const u8,

    /// The paths in the order the desktop gave them, as
    /// `std.mem.tokenizeScalar` cuts them.
    pub fn iterator(paths: Paths) std.mem.TokenIterator(u8, .scalar) {
        return std.mem.tokenizeScalar(u8, paths.bytes, 0);
    }

    /// The first path, which is the only one unless the dialog let the
    /// user choose more.
    pub fn first(paths: Paths) []const u8 {
        var each = paths.iterator();
        return each.next().?;
    }

    pub fn count(paths: Paths) usize {
        return std.mem.countScalar(u8, paths.bytes, 0);
    }
};

/// The answer to a body's request, which the desktop allocated with the
/// app's allocator.
pub const Answered = struct {
    view: Tape.Key,
    id: Tape.Id,
    answer: Answer,

    /// An answer with no paths.
    pub fn init(asked: *const Asked, answer: Answer) Answered {
        return .{ .view = asked.view, .id = asked.id, .answer = answer };
    }

    /// Frees the paths.
    pub fn deinit(answered: *Answered, gpa: Allocator) void {
        switch (answered.answer) {
            .chosen => |paths| gpa.free(paths.bytes),
            .cancelled, .failed => {},
        }
        answered.* = undefined;
    }
};

/// What a desktop posts to a window's wake queue. It names no view: it
/// wakes the app's loop, which then takes the preferences and the answers
/// that the desktop holds for the window.
pub const wake_token: input.Wake.Token = @fromBackingInt(0x6465736b746f70);

/// What a window keeps between its bodies and the desktop: the requests
/// asked since the app last handed them over, whose strings an arena holds
/// and which keeps its memory for the next ones, and the answer whose event
/// pass is under way.
pub const Exchange = struct {
    arena: std.heap.ArenaAllocator.State = .init,
    asked: std.ArrayList(Asked) = .empty,
    /// The answer that `Ui.fileChosen` reads, during its event pass.
    answer: ?*const Answered = null,

    pub const empty: Exchange = .{};

    pub fn deinit(exchange: *Exchange, gpa: Allocator) void {
        exchange.arena.promote(gpa).deinit();
        exchange.asked.deinit(gpa);
        exchange.* = undefined;
    }

    /// Keeps a copy of `asked` until `clear`.
    pub fn ask(exchange: *Exchange, gpa: Allocator, asked: Asked) Allocator.Error!void {
        try exchange.asked.ensureUnusedCapacity(gpa, 1);
        var arena = exchange.arena.promote(gpa);
        defer exchange.arena = arena.state;
        var copy = asked;
        copy.request = try asked.request.clone(arena.allocator());
        exchange.asked.appendAssumeCapacity(copy);
    }

    /// Forgets the requests, and keeps the memory they took.
    pub fn clear(exchange: *Exchange, gpa: Allocator) void {
        if (exchange.asked.items.len == 0) return;
        exchange.asked.clearRetainingCapacity();
        var arena = exchange.arena.promote(gpa);
        _ = arena.reset(.retain_capacity);
        exchange.arena = arena.state;
    }
};

/// The identifier of `window`, a pointer to a platform's window, by which a
/// desktop puts a dialog above it, where the window declares
///
///     windowIdentifier(window: *Window) []const u8
///
/// in the form the XDG desktop portal's "Window Identifiers" give, such as
/// `wayland:` and a handle that `xdg_foreign` exported. A window that does
/// not, or that has no handle yet, gives an empty one, and the dialog
/// stands alone. The call is made only where a type declares it, as
/// std/json/Stringify.zig calls `jsonStringify`.
pub fn windowIdentifier(window: anytype) []const u8 {
    const Window = @typeInfo(@TypeOf(window)).pointer.child;
    return if (std.meta.hasFn(Window, "windowIdentifier")) window.windowIdentifier() else "";
}

/// Fails to compile unless `Desktop` is a desktop. A desktop declares:
///
///     init(gpa: Allocator, io: std.Io) !Desktop
///     deinit(desktop: *Desktop) void
///     open(desktop: *Desktop, wake: *input.Wake) Allocator.Error!Window
///     Window, with:
///         close(window: *Window) void
///         takePreferences(window: *Window) ?Preferences
///         ask(window: *Window, asked: *const Asked, parent: []const u8) Allocator.Error!void
///         takeAnswer(window: *Window) ?Answered
///
/// `init` must not wait on the desktop, so that an app with none starts as
/// fast as one on a backend with no desktop. `open` starts keeping a window
/// whose loop `wake` wakes, and `close` stops. `takePreferences` returns
/// the preferences the desktop said since the last call, or null when it
/// said none. `ask` copies a request and returns at once: the desktop
/// works on it, with the dialog above the window `parent` identifies, and
/// keeps the answer of a dialog for `takeAnswer`, which hands the oldest
/// over. A link has no answer.
///
/// A desktop that hears from a thread of its own posts `wake_token` to
/// `wake` when it has preferences or an answer for the window, which wakes
/// the app's loop, and the loop takes them before it runs the views that
/// workers woke. A window keeps one address from `open` to `close`.
pub fn check(comptime Desktop: type) void {
    inline for (.{ "init", "deinit", "open", "Window" }) |name| {
        if (!@hasDecl(Desktop, name)) @compileError(@typeName(Desktop) ++ " is not a desktop: it has no `" ++ name ++ "`");
    }
    inline for (.{ "close", "takePreferences", "ask", "takeAnswer" }) |name| {
        if (!@hasDecl(Desktop.Window, name)) @compileError(@typeName(Desktop.Window) ++ " is not a desktop's window: it has no `" ++ name ++ "`");
    }
}

/// The desktop of `Backend`: `Backend.Desktop` when the backend declares
/// one, which must pass `check`, and `Null` when it does not.
pub fn Of(comptime Backend: type) type {
    if (!@hasDecl(Backend, "Desktop")) return Null;
    check(Backend.Desktop);
    return Backend.Desktop;
}

/// The desktop of a backend that has none. It says no preferences, so a
/// window keeps zui's defaults and whatever the app chose, opens no link,
/// and answers every dialog as failed, once the loop wakes.
pub const Null = struct {
    gpa: Allocator,
    io: std.Io,

    pub fn init(gpa: Allocator, io: std.Io) error{}!Null {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(desktop: *Null) void {
        desktop.* = undefined;
    }

    pub fn open(desktop: *Null, wake: *input.Wake) Allocator.Error!Window {
        return .{ .gpa = desktop.gpa, .io = desktop.io, .wake = wake };
    }

    pub const Window = struct {
        gpa: Allocator,
        io: std.Io,
        wake: *input.Wake,
        /// The answers the loop has not taken, oldest first.
        answers: std.ArrayList(Answered) = .empty,

        pub fn close(window: *Window) void {
            for (window.answers.items) |*answered| answered.deinit(window.gpa);
            window.answers.deinit(window.gpa);
            window.* = undefined;
        }

        pub fn takePreferences(window: *Window) ?Preferences {
            _ = window;
            return null;
        }

        pub fn ask(window: *Window, asked: *const Asked, parent: []const u8) Allocator.Error!void {
            _ = parent;
            switch (asked.request) {
                .link => {},
                .file => {
                    try window.answers.append(window.gpa, .init(asked, .failed));
                    window.wake.post(window.io, wake_token);
                },
            }
        }

        pub fn takeAnswer(window: *Window) ?Answered {
            if (window.answers.items.len == 0) return null;
            return window.answers.orderedRemove(0);
        }
    };
};

const testing = std.testing;

test Null {
    comptime check(Null);
    const Counted = struct {
        wake: input.Wake = .init(notify),
        posts: u32 = 0,

        fn notify(wake: *input.Wake, _: std.Io) void {
            const counted: *@This() = @fieldParentPtr("wake", wake);
            counted.posts += 1;
        }
    };
    var counted: Counted = .{};
    var desktop: Null = try .init(testing.allocator, testing.io);
    defer desktop.deinit();
    var window = try desktop.open(&counted.wake);
    defer window.close();
    try testing.expectEqual(null, window.takePreferences());

    const view: Tape.Key = @fromBackingInt(7);
    try window.ask(&.{ .view = view, .id = .named("link"), .request = .{ .link = "https://ziglang.org/" } }, "");
    try testing.expectEqual(null, window.takeAnswer());
    try testing.expectEqual(0, counted.posts);

    try window.ask(&.{ .view = view, .id = .named("open"), .request = .{ .file = .{ .title = "Open" } } }, "");
    try testing.expectEqual(1, counted.posts);
    var answered = window.takeAnswer().?;
    defer answered.deinit(testing.allocator);
    try testing.expectEqual(.failed, std.meta.activeTag(answered.answer));
    try testing.expectEqual(Tape.Id.named("open"), answered.id);
    try testing.expectEqual(view, answered.view);
    try testing.expectEqual(null, window.takeAnswer());
}

test "a request keeps its strings once the body's are gone, and a cleared exchange keeps its memory" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var exchange: Exchange = .empty;
    defer exchange.deinit(gpa);

    var title: [4]u8 = "Open".*;
    var glob: [5]u8 = "*.txt".*;
    const patterns = [_]Filter.Pattern{ .{ .glob = &glob }, .{ .mime = "text/plain" } };
    const filters = [_]Filter{.{ .name = "Text", .patterns = &patterns }};
    const asked: Asked = .{ .view = @fromBackingInt(3), .id = .named("open"), .request = .{ .file = .{ .title = &title, .filters = &filters, .suggested_name = "notes.txt" } } };
    try exchange.ask(gpa, asked);
    title[0] = 'X';
    glob[0] = 'X';
    const kept = exchange.asked.items[0].request.file;
    try testing.expectEqualStrings("Open", kept.title);
    try testing.expectEqualStrings("*.txt", kept.filters[0].patterns[0].glob);
    try testing.expectEqualStrings("text/plain", kept.filters[0].patterns[1].mime);
    try testing.expectEqualStrings("notes.txt", kept.suggested_name);

    exchange.clear(gpa);
    try testing.expectEqual(0, exchange.asked.items.len);
    const before = failing.allocations;
    try exchange.ask(gpa, asked);
    exchange.clear(gpa);
    try testing.expectEqual(before, failing.allocations);
}

test Paths {
    const paths: Paths = .{ .bytes = "/home/a b.txt\x00/tmp/c\x00" };
    try testing.expectEqual(2, paths.count());
    try testing.expectEqualStrings("/home/a b.txt", paths.first());
    var each = paths.iterator();
    _ = each.next();
    try testing.expectEqualStrings("/tmp/c", each.next().?);
    try testing.expectEqual(null, each.next());
}

test windowIdentifier {
    const Plain = struct {};
    const Exported = struct {
        pub fn windowIdentifier(_: *@This()) []const u8 {
            return "wayland:abc";
        }
    };
    var plain: Plain = .{};
    var exported: Exported = .{};
    try testing.expectEqualStrings("", windowIdentifier(&plain));
    try testing.expectEqualStrings("wayland:abc", windowIdentifier(&exported));
}
