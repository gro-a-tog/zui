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
//! It serves the app itself as well, with or without a window: it gives a
//! program one instance that later launches hand their links to, shows its
//! notifications and says what a person did with one, and keeps its
//! secrets. A body or the app asks with a `Request`, and what the desktop
//! answers reaches the app as an `Event`.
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
const image = @import("image.zig");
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

/// Which kind a paste takes of those that both it accepts and the
/// selection has.
pub const PasteOrder = enum {
    /// The first of `paste_order`, as Ctrl+V takes it.
    best,
    /// Text where the selection has text, and else the first of
    /// `paste_order`, as Ctrl+Shift+V takes it: the text alone of a
    /// selection that holds text beside a picture, and the picture of one
    /// that holds a picture alone.
    text_first,
};

/// The kind of both `accepted` and `offered` that `order` takes, or null
/// when they share none.
pub fn bestContent(accepted: Contents, offered: Contents, order: PasteOrder) ?Content {
    if (order == .text_first and accepted.contains(.text) and offered.contains(.text)) return .text;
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
    try std.testing.expectEqual(.files, bestContent(all, all, .best));
    try std.testing.expectEqual(.png, bestContent(all, .initMany(&.{ .text, .jpeg, .png }), .best));
    try std.testing.expectEqual(.text, bestContent(.initOne(.text), all, .best));
    try std.testing.expectEqual(null, bestContent(pictures, .initMany(&.{ .text, .files }), .best));
    // Text first takes text where both have it, and else what `best` takes.
    try std.testing.expectEqual(.text, bestContent(all, all, .text_first));
    try std.testing.expectEqual(.png, bestContent(all, .initMany(&.{ .jpeg, .png }), .text_first));
    try std.testing.expectEqual(.files, bestContent(pictures.unionWith(.initOne(.files)), all, .text_first));
    try std.testing.expectEqual(null, bestContent(.initOne(.text), pictures, .text_first));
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

/// Why a service of the desktop did not do what a program asked.
pub const ServiceError = error{
    /// No session bus is named, or none answers.
    NoSessionBus,
    /// Nothing on the session bus serves the request: no portal for a
    /// notification, no secret service for a secret.
    ServiceUnknown,
    /// The service answered with an error, or with what zui cannot read.
    Refused,
    /// The person closed the prompt that the service showed, as the one
    /// that unlocks a keyring.
    Dismissed,
};

/// How a program was started: what makes it one instance, and what it was
/// asked to open. Its strings are the caller's, as those of `FileDialog`.
pub const Launch = struct {
    /// The application id, a reversed domain name such as
    /// `dev.zui.Background`, which is also the name of the program's
    /// desktop file and the name it owns on the session bus.
    id: []const u8,
    /// The arguments after the program's name: links and paths of files.
    arguments: []const []const u8 = &.{},
};

/// A message the desktop shows a person outside the program's windows.
pub const Notification = struct {
    /// What names it to the program. A notification shown under the id of
    /// one that is still up replaces it.
    id: []const u8,
    title: []const u8,
    body: []const u8 = "",
    /// The name of an icon of the desktop's theme, or empty for none. With
    /// a picture, it is what a desktop that refuses the picture shows.
    icon: []const u8 = "",
    /// A picture the program holds, such as the avatar of the person who
    /// wrote, which the desktop shows in place of `icon`. It goes square
    /// and small, as `Image.encode` makes it.
    picture: ?Image = null,
    /// What kind of event it tells of, so that a desktop can show it as
    /// one, or null for none in particular.
    category: ?Category = null,
    display: Display = .{},
    priority: Priority = .normal,
    /// The action a click on the notification itself takes.
    default_action: []const u8 = "default",
    buttons: []const Button = &.{},

    pub const Priority = enum { low, normal, high, urgent };

    /// A picture as the program holds it.
    pub const Image = union(enum) {
        /// The bytes of an image file in a format `image.decode` reads,
        /// such as a PNG or a JPEG.
        encoded: []const u8,
        /// Pixels. An animated image gives its first frame.
        decoded: image.Image,

        /// The longest side, in pixels, that a picture is sent at: 64
        /// logical pixels at a scale of 2. The XDG desktop portal refuses
        /// a picture over 512 a side, and one that is not square.
        pub const max_side = 128;

        pub const EncodeError = image.DecodeError;

        /// The picture as the bytes of a PNG file that a desktop shows: the
        /// largest square at its center, as CSS's `object-fit: cover` cuts
        /// one, averaged down to `max_side` pixels a side when it is
        /// larger. Each pixel is the mean of the area it covers, weighted
        /// by alpha, so that a transparent pixel lends no color. Decoding
        /// a large picture takes time, so a desktop calls this off the
        /// frame.
        ///
        /// Caller owns returned memory.
        pub fn encode(picture: Image, gpa: Allocator) EncodeError![]u8 {
            var decoded: image.Image = switch (picture) {
                .encoded => |bytes| try image.decode(gpa, bytes),
                .decoded => |held| held,
            };
            defer if (picture == .encoded) decoded.deinit(gpa);
            const width = decoded.width;
            const height = decoded.height;
            if (width == 0 or height == 0 or decoded.pixels.len != @as(u64, width) * height * 4) return error.InvalidData;
            const side = @min(width, height);
            const out_side: u32 = @min(side, max_side);
            const square = try gpa.alloc(u8, out_side * out_side * 4);
            defer gpa.free(square);
            shrink(decoded, (width - side) / 2, (height - side) / 2, side, out_side, square);
            return image.encodePng(gpa, out_side, out_side, square);
        }

        /// Averages the square of `side` pixels at `left` and `top` of
        /// `source` into `out`, a square of `out_side`, no larger. Lengths
        /// count in units of one `out_side`th of a source pixel, so that
        /// an output pixel spans `side` of them, a source pixel `out_side`,
        /// and every weight is a whole number.
        fn shrink(source: image.Image, left: u32, top: u32, side: u32, out_side: u32, out: []u8) void {
            const total = @as(u64, side) * side;
            for (0..out_side) |oy| {
                // Premultiplied red, green and blue, and alpha, each times
                // its weight, for each pixel of the output's row.
                var sums: [max_side][4]u64 = @splat(@splat(0));
                const row_start = @as(u64, oy) * side;
                const row_end = row_start + side;
                var y = row_start / out_side;
                while (y * out_side < row_end) : (y += 1) {
                    const weight_y = @min((y + 1) * out_side, row_end) - @max(y * out_side, row_start);
                    const at = ((top + y) * source.width + left) * 4;
                    const row = source.pixels[@intCast(at)..][0 .. side * 4];
                    // Since `out_side` is at most `side`, a source pixel
                    // spans at most two of the output.
                    var ox: usize = 0;
                    var column_end: u64 = side;
                    var start: u64 = 0;
                    for (0..side) |x| {
                        if (start >= column_end) {
                            ox += 1;
                            column_end += side;
                        }
                        const pixel = row[x * 4 ..][0..4];
                        const first = @min(out_side, column_end - start);
                        add(&sums[ox], pixel, weight_y * first);
                        if (first < out_side) add(&sums[ox + 1], pixel, weight_y * (out_side - first));
                        start += out_side;
                    }
                }
                for (sums[0..out_side], 0..) |sum, ox| {
                    const pixel = out[(oy * out_side + ox) * 4 ..][0..4];
                    const alpha = sum[3];
                    for (pixel[0..3], sum[0..3]) |*channel, color| {
                        channel.* = if (alpha == 0) 0 else @intCast((color + alpha / 2) / alpha);
                    }
                    pixel[3] = @intCast((alpha + total / 2) / total);
                }
            }
        }

        fn add(sum: *[4]u64, pixel: *const [4]u8, weight: u64) void {
            const alpha = weight * pixel[3];
            for (sum[0..3], pixel[0..3]) |*channel, color| channel.* += alpha * color;
            sum[3] += alpha;
        }
    };

    /// The kinds of event that version 2 of the XDG desktop portal's
    /// notifications names, which a desktop may show in a way of their own.
    pub const Category = enum {
        /// A message a person sent in a chat.
        im_received,
        alarm_ringing,
        call_incoming,
        call_ongoing,
        call_unanswered,
        weather_warning_extreme,
        cellbroadcast_danger_extreme,
        cellbroadcast_danger_severe,
        cellbroadcast_amber_alert,
        cellbroadcast_test,
        os_battery_low,
        browser_web_notification,

        /// The name the portal gives the category.
        pub fn name(category: Category) []const u8 {
            return switch (category) {
                .im_received => "im.received",
                .alarm_ringing => "alarm.ringing",
                .call_incoming => "call.incoming",
                .call_ongoing => "call.ongoing",
                .call_unanswered => "call.unanswered",
                .weather_warning_extreme => "weather.warning.extreme",
                .cellbroadcast_danger_extreme => "cellbroadcast.danger.extreme",
                .cellbroadcast_danger_severe => "cellbroadcast.danger.severe",
                .cellbroadcast_amber_alert => "cellbroadcast.amber-alert",
                .cellbroadcast_test => "cellbroadcast.test",
                .os_battery_low => "os.battery.low",
                .browser_web_notification => "browser.web-notification",
            };
        }
    };

    /// How the desktop shows a notification, beside what it decides itself.
    pub const Display = struct {
        place: Place = .any,
        /// Whether a person cannot dismiss it while the program has a
        /// window.
        is_persistent: bool = false,
        /// Whether the lock screen shows none of it.
        is_hidden_when_locked: bool = false,
        /// Whether the lock screen shows that it came, and not what it
        /// says, as a chat's message is best kept.
        is_content_hidden_when_locked: bool = false,
        /// Whether one shown under the id of one that is up takes its
        /// place as a new notification, which alerts the person again, in
        /// place of changing what the one that is up says.
        is_shown_as_new: bool = false,

        pub const Place = enum {
            /// Where the desktop puts it.
            any,
            /// As a banner, and not kept in the tray.
            banner,
            /// In the tray, with no banner.
            tray,
        };

        /// Whether it asks for anything of the desktop.
        pub fn isSet(display: Display) bool {
            return !std.meta.eql(display, Display{});
        }
    };

    pub const Button = struct {
        /// What a person reads on it.
        label: []const u8,
        /// What `Acted.action` says when it is pressed. A name that starts
        /// with `app.` never comes back: a portal takes such a one for an
        /// action the program exports.
        action: []const u8,
    };
};

/// A secret the desktop keeps between runs, as libsecret's
/// `secret_password_store` takes one.
pub const Secret = struct {
    /// What a person reads beside it in the keyring's manager.
    label: []const u8,
    /// What finds it again. A secret stored with the attributes of one
    /// that is kept replaces it.
    attributes: []const Attribute,
    bytes: []const u8,

    pub const Attribute = struct {
        name: []const u8,
        value: []const u8,
    };
};

/// What a body or the app asks of the desktop.
pub const Request = union(enum) {
    file: FileDialog,
    /// A link to open in the program the user picked for it, such as
    /// `https://ziglang.org/`.
    link: []const u8,
    /// To end the app's `run`.
    quit,
    /// To be the one instance of the program, which `Event.activate` or
    /// `Event.handed_over` answers.
    claim: Launch,
    /// To show a notification. Only a failure answers.
    notify: Notification,
    /// To take down the notification with this id. Nothing answers.
    withdraw: []const u8,
    /// To keep a secret, to read back the one with these attributes, and
    /// to forget it. `Event.secret` answers each.
    store: Secret,
    lookup: []const Secret.Attribute,
    delete: []const Secret.Attribute,
    /// To keep the session from going idle, which blanks the screen, while
    /// the window that asks is open, true, or to let it go idle again,
    /// false. A window's owner asks it for `windowing.holdAwake` where the
    /// platform cannot keep the screen awake itself. Nothing answers.
    awake: bool,

    /// A copy of `request` whose strings and lists `arena` holds. `secret`
    /// is set to the copy of a secret's bytes, which the caller wipes
    /// before it frees the arena, and to an empty slice otherwise.
    pub fn clone(request: Request, arena: Allocator, secret: *[]u8) Allocator.Error!Request {
        secret.* = &.{};
        switch (request) {
            .quit => return .quit,
            .awake => |is_awake| return .{ .awake = is_awake },
            .link => |uri| return .{ .link = try arena.dupe(u8, uri) },
            .withdraw => |id| return .{ .withdraw = try arena.dupe(u8, id) },
            .claim => |launch| {
                const arguments = try arena.alloc([]const u8, launch.arguments.len);
                for (arguments, launch.arguments) |*to, from| to.* = try arena.dupe(u8, from);
                return .{ .claim = .{ .id = try arena.dupe(u8, launch.id), .arguments = arguments } };
            },
            .notify => |notification| {
                var copy = notification;
                copy.id = try arena.dupe(u8, notification.id);
                copy.title = try arena.dupe(u8, notification.title);
                copy.body = try arena.dupe(u8, notification.body);
                copy.icon = try arena.dupe(u8, notification.icon);
                if (notification.picture) |picture| copy.picture = switch (picture) {
                    .encoded => |bytes| .{ .encoded = try arena.dupe(u8, bytes) },
                    // The first frame alone, which is what shows.
                    .decoded => |held| .{ .decoded = .{
                        .width = held.width,
                        .height = held.height,
                        .pixels = try arena.dupe(u8, held.pixels),
                    } },
                };
                copy.default_action = try arena.dupe(u8, notification.default_action);
                const buttons = try arena.alloc(Notification.Button, notification.buttons.len);
                for (buttons, notification.buttons) |*to, from| {
                    to.* = .{ .label = try arena.dupe(u8, from.label), .action = try arena.dupe(u8, from.action) };
                }
                copy.buttons = buttons;
                return .{ .notify = copy };
            },
            .store => |kept| {
                const attributes = try cloneAttributes(arena, kept.attributes);
                const label = try arena.dupe(u8, kept.label);
                secret.* = try arena.dupe(u8, kept.bytes);
                return .{ .store = .{ .label = label, .attributes = attributes, .bytes = secret.* } };
            },
            .lookup => |attributes| return .{ .lookup = try cloneAttributes(arena, attributes) },
            .delete => |attributes| return .{ .delete = try cloneAttributes(arena, attributes) },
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

    fn cloneAttributes(arena: Allocator, attributes: []const Secret.Attribute) Allocator.Error![]const Secret.Attribute {
        const copy = try arena.alloc(Secret.Attribute, attributes.len);
        for (copy, attributes) |*to, from| {
            to.* = .{ .name = try arena.dupe(u8, from.name), .value = try arena.dupe(u8, from.value) };
        }
        return copy;
    }
};

/// A request, with the body that asked it.
pub const Asked = struct {
    /// The key of the view whose body asked, which hears the answer of a
    /// dialog. A request the app made names no view.
    view: Tape.Key,
    /// What the asker named the request, which `Ui.fileChosen` takes and
    /// which `SecretAnswered.id` gives back.
    id: Tape.Id,
    request: Request,
};

/// What reaches the app itself, with or without a window open: what the
/// desktop tells it, a timer of its own that came due, and a wake a
/// worker posted for it. It owns its strings, which `deinit` frees.
pub const Event = union(enum) {
    /// The timer that `App.runAfter` started under this id came due.
    timer: Tape.Id,
    /// A worker posted the invalidator that `App.invalidator` made for
    /// this id. The id is `.none` when more wakes were posted at once than
    /// the queue holds, and the program then looks at all its workers.
    woken: Tape.Id,
    /// The program was started, or started again while it ran. A program
    /// that claimed its name opens or raises its window here.
    activate: Activation,
    /// This launch found another instance of the program, which took its
    /// arguments. The app's `run` ends.
    handed_over,
    /// A person acted on a notification.
    notification: Acted,
    notification_failed: NotificationFailed,
    secret: SecretAnswered,

    /// Frees what the event holds, a secret's bytes wiped first.
    pub fn deinit(event: *Event, gpa: Allocator) void {
        switch (event.*) {
            .timer, .woken, .handed_over => {},
            .activate => |activation| gpa.free(activation.buffer),
            .notification => |acted| gpa.free(acted.buffer),
            .notification_failed => |failed| gpa.free(failed.id),
            .secret => |answered| switch (answered.result) {
                .found => |bytes| {
                    std.crypto.secureZero(u8, bytes);
                    gpa.free(bytes);
                },
                .stored, .missing, .deleted, .failed => {},
            },
        }
        event.* = undefined;
    }
};

/// What a launch asks the running program to show.
pub const Activation = struct {
    /// The links and files to open, as URIs, in `buffer`. A launch with
    /// no argument has none, and asks only to see the program.
    uris: Paths,
    /// The token that raises a window, as `xdg_activation_v1` takes one,
    /// or empty.
    token: []const u8,
    /// Why the program could not take its name, when it could not. It
    /// then runs as if alone, and hears of no later launch.
    err: ?ServiceError = null,
    buffer: []u8,

    /// The activation of `arguments` as a launch gives them: a link stays
    /// as it is, and a path becomes a `file` URI, made absolute against
    /// `working_directory` when it is relative.
    pub fn init(gpa: Allocator, arguments: []const []const u8, working_directory: []const u8, token: []const u8, err: ?ServiceError) Allocator.Error!Activation {
        var writer: std.Io.Writer.Allocating = .init(gpa);
        defer writer.deinit();
        const w = &writer.writer;
        (write: {
            for (arguments) |argument| {
                writeUri(w, working_directory, argument) catch |e| break :write e;
                w.writeByte(0) catch |e| break :write e;
            }
            w.writeAll(token) catch |e| break :write e;
        }) catch return error.OutOfMemory;
        const buffer = try writer.toOwnedSlice();
        const uris_len = buffer.len - token.len;
        return .{ .uris = .{ .bytes = buffer[0..uris_len] }, .token = buffer[uris_len..], .err = err, .buffer = buffer };
    }

    /// The activation of URIs that are already one buffer, each followed
    /// by a NUL.
    pub fn initUris(gpa: Allocator, uris: []const u8, token: []const u8) Allocator.Error!Activation {
        const buffer = try std.mem.concat(gpa, u8, &.{ uris, token });
        return .{ .uris = .{ .bytes = buffer[0..uris.len] }, .token = buffer[uris.len..], .buffer = buffer };
    }
};

/// Whether `text` starts with the scheme of a URI and a colon, as RFC
/// 3986 writes one.
fn hasScheme(text: []const u8) bool {
    if (text.len == 0 or !std.ascii.isAlphabetic(text[0])) return false;
    for (text[1..]) |byte| switch (byte) {
        ':' => return true,
        'a'...'z', 'A'...'Z', '0'...'9', '+', '-', '.' => {},
        else => return false,
    };
    return false;
}

/// Writes `argument` as a URI: itself when it has a scheme, and otherwise
/// the `file` URI of the path it is, under `working_directory` when the
/// path is relative.
pub fn writeUri(w: *std.Io.Writer, working_directory: []const u8, argument: []const u8) std.Io.Writer.Error!void {
    if (hasScheme(argument)) return w.writeAll(argument);
    try w.writeAll("file://");
    if (!std.mem.startsWith(u8, argument, "/")) {
        try (std.Uri.Component{ .raw = working_directory }).formatPath(w);
        if (!std.mem.endsWith(u8, working_directory, "/")) try w.writeByte('/');
    }
    try (std.Uri.Component{ .raw = argument }).formatPath(w);
}

/// What a person did with a notification.
pub const Acted = struct {
    /// The notification's id.
    id: []const u8,
    /// Its default action for a click on it, or the action of the button
    /// that was pressed.
    action: []const u8,
    /// The token that raises a window, or empty.
    token: []const u8,
    buffer: []u8,

    pub fn init(gpa: Allocator, id: []const u8, action: []const u8, token: []const u8) Allocator.Error!Acted {
        const buffer = try std.mem.concat(gpa, u8, &.{ id, action, token });
        return .{
            .id = buffer[0..id.len],
            .action = buffer[id.len..][0..action.len],
            .token = buffer[id.len + action.len ..],
            .buffer = buffer,
        };
    }
};

/// A notification the desktop did not show.
pub const NotificationFailed = struct {
    id: []u8,
    err: ServiceError,
};

/// The answer to a request about a secret.
pub const SecretAnswered = struct {
    /// What the asker named the request.
    id: Tape.Id,
    result: Result,

    pub const Result = union(enum) {
        stored,
        /// The secret's bytes, which `Event.deinit` wipes and frees.
        found: []u8,
        /// No secret has the attributes.
        missing,
        deleted,
        failed: ServiceError,
    };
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
    /// The copies of the secrets among `asked`, which `clear` wipes.
    secrets: std.ArrayList([]u8) = .empty,
    /// The answer that `Ui.fileChosen` reads, during its event pass.
    answer: ?*const Answered = null,

    pub const empty: Exchange = .{};

    pub fn deinit(exchange: *Exchange, gpa: Allocator) void {
        for (exchange.secrets.items) |secret| std.crypto.secureZero(u8, secret);
        exchange.secrets.deinit(gpa);
        exchange.arena.promote(gpa).deinit();
        exchange.asked.deinit(gpa);
        exchange.* = undefined;
    }

    /// Keeps a copy of `asked` until `clear`.
    pub fn ask(exchange: *Exchange, gpa: Allocator, asked: Asked) Allocator.Error!void {
        try exchange.asked.ensureUnusedCapacity(gpa, 1);
        var arena = exchange.arena.promote(gpa);
        defer exchange.arena = arena.state;
        if (asked.request == .store) try exchange.secrets.ensureUnusedCapacity(gpa, 1);
        var copy = asked;
        var secret: []u8 = undefined;
        copy.request = try asked.request.clone(arena.allocator(), &secret);
        if (asked.request == .store) exchange.secrets.appendAssumeCapacity(secret);
        exchange.asked.appendAssumeCapacity(copy);
    }

    /// Forgets the requests, and keeps the memory they took.
    pub fn clear(exchange: *Exchange, gpa: Allocator) void {
        if (exchange.asked.items.len == 0) return;
        for (exchange.secrets.items) |secret| std.crypto.secureZero(u8, secret);
        exchange.secrets.clearRetainingCapacity();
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
///     attach(desktop: *Desktop, wake: *input.Wake) void
///     request(desktop: *Desktop, asked: *const Asked) Allocator.Error!void
///     takeEvent(desktop: *Desktop) ?Event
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
/// `request` takes what concerns the app and no one window: a claim, a
/// notification, a withdrawal and the three requests about a secret. It
/// copies the request and returns at once, and the desktop keeps what
/// answers it, and what a person or a later launch does unasked, for
/// `takeEvent`, which hands the oldest over. An app calls `attach` once,
/// before its first `request`, with the wake that wakes its loop when no
/// window is open. An app that never does costs the desktop nothing.
///
/// A desktop that hears from a thread of its own posts `wake_token` to
/// `wake` when it has preferences or an answer for the window, or an event
/// for the app, which wakes the app's loop, and the loop takes them before
/// it runs the views that workers woke. A window keeps one address from
/// `open` to `close`.
pub fn check(comptime Desktop: type) void {
    inline for (.{ "init", "deinit", "open", "attach", "request", "takeEvent", "Window" }) |name| {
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

/// The event that answers `asked`, a request of the app, when no service
/// can be reached for the reason `err`, or null for a request that
/// nothing answers. A claim that fails still activates the program, which
/// then runs alone. `working_directory` is what a relative path among a
/// launch's arguments stands under.
pub fn fail(gpa: Allocator, asked: *const Asked, working_directory: []const u8, err: ServiceError) Allocator.Error!?Event {
    return switch (asked.request) {
        .file, .link, .quit, .withdraw, .awake => null,
        .claim => |launch| .{ .activate = try .init(gpa, launch.arguments, working_directory, "", err) },
        .notify => |notification| .{ .notification_failed = .{ .id = try gpa.dupe(u8, notification.id), .err = err } },
        .store, .lookup, .delete => .{ .secret = .{ .id = asked.id, .result = .{ .failed = err } } },
    };
}

/// The desktop of a backend that has none. It says no preferences, so a
/// window keeps zui's defaults and whatever the app chose, opens no link,
/// and answers every dialog as failed, once the loop wakes. It shows no
/// notification and keeps no secret, which it says in an event with
/// `error.NoSessionBus`, and a program that claims its name is activated
/// with that error and runs alone.
pub const Null = struct {
    gpa: Allocator,
    io: std.Io,
    /// The app's wake, once the app attached.
    wake: ?*input.Wake = null,
    /// The events the app has not taken, oldest first.
    events: std.ArrayList(Event) = .empty,

    pub fn init(gpa: Allocator, io: std.Io) error{}!Null {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(desktop: *Null) void {
        for (desktop.events.items) |*event| event.deinit(desktop.gpa);
        desktop.events.deinit(desktop.gpa);
        desktop.* = undefined;
    }

    pub fn open(desktop: *Null, wake: *input.Wake) Allocator.Error!Window {
        return .{ .gpa = desktop.gpa, .io = desktop.io, .wake = wake };
    }

    pub fn attach(desktop: *Null, wake: *input.Wake) void {
        desktop.wake = wake;
    }

    pub fn request(desktop: *Null, asked: *const Asked) Allocator.Error!void {
        try desktop.events.ensureUnusedCapacity(desktop.gpa, 1);
        var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const working_directory = if (asked.request == .claim)
            path_buffer[0 .. std.process.currentPath(desktop.io, &path_buffer) catch 0]
        else
            "";
        const event = try fail(desktop.gpa, asked, working_directory, error.NoSessionBus) orelse return;
        desktop.events.appendAssumeCapacity(event);
        desktop.wake.?.post(desktop.io, wake_token);
    }

    pub fn takeEvent(desktop: *Null) ?Event {
        if (desktop.events.items.len == 0) return null;
        return desktop.events.orderedRemove(0);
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
                .file => {
                    try window.answers.append(window.gpa, .init(asked, .failed));
                    window.wake.post(window.io, wake_token);
                },
                // Nothing answers a link, and the app takes the rest.
                else => {},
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

test "a desktop with no service answers each request of the app with an event that says so" {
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
    desktop.attach(&counted.wake);
    try testing.expectEqual(null, desktop.takeEvent());
    const none: Tape.Key = @fromBackingInt(0);

    try desktop.request(&.{ .view = none, .id = .none, .request = .{ .claim = .{ .id = "dev.zui.Test", .arguments = &.{ "matrix:r/room:example.org", "/tmp/a b.txt" } } } });
    var activated = desktop.takeEvent().?;
    defer activated.deinit(testing.allocator);
    try testing.expectEqual(error.NoSessionBus, activated.activate.err.?);
    try testing.expectEqualStrings("matrix:r/room:example.org\x00file:///tmp/a%20b.txt\x00", activated.activate.uris.bytes);
    try testing.expectEqualStrings("", activated.activate.token);

    try desktop.request(&.{ .view = none, .id = .none, .request = .{ .notify = .{ .id = "message", .title = "A message" } } });
    var unshown = desktop.takeEvent().?;
    defer unshown.deinit(testing.allocator);
    try testing.expectEqualStrings("message", unshown.notification_failed.id);
    try testing.expectEqual(error.NoSessionBus, unshown.notification_failed.err);

    try desktop.request(&.{ .view = none, .id = .none, .request = .{ .withdraw = "message" } });
    try testing.expectEqual(null, desktop.takeEvent());

    const attributes = [_]Secret.Attribute{.{ .name = "account", .value = "@me:example.org" }};
    try desktop.request(&.{ .view = none, .id = .named("token"), .request = .{ .lookup = &attributes } });
    var unread = desktop.takeEvent().?;
    defer unread.deinit(testing.allocator);
    try testing.expectEqual(Tape.Id.named("token"), unread.secret.id);
    try testing.expectEqual(error.NoSessionBus, unread.secret.result.failed);
    // The wake that the first event posted was still pending for the rest.
    try testing.expectEqual(1, counted.posts);
}

test writeUri {
    var buffer: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try writeUri(&w, "/home/me", "matrix:r/room:example.org");
    try w.writeByte(' ');
    try writeUri(&w, "/home/me", "notes/a b.txt");
    try w.writeByte(' ');
    try writeUri(&w, "/home/me", "/tmp/c");
    try w.writeByte(' ');
    try writeUri(&w, "/", "1:b");
    try testing.expectEqualStrings("matrix:r/room:example.org file:///home/me/notes/a%20b.txt file:///tmp/c file:///1:b", w.buffered());
}

test "a stored secret's copy is wiped when the exchange is cleared" {
    var exchange: Exchange = .empty;
    defer exchange.deinit(testing.allocator);
    const attributes = [_]Secret.Attribute{.{ .name = "account", .value = "@me:example.org" }};
    var bytes: [6]u8 = "made-up".*[0..6].*;
    try exchange.ask(testing.allocator, .{ .view = @fromBackingInt(1), .id = .named("token"), .request = .{ .store = .{ .label = "A token", .attributes = &attributes, .bytes = &bytes } } });
    bytes[0] = 'X';
    const kept = exchange.asked.items[0].request.store;
    try testing.expectEqualStrings("made-u", kept.bytes);
    try testing.expectEqualStrings("@me:example.org", kept.attributes[0].value);
    const copy = exchange.secrets.items[0];
    exchange.clear(testing.allocator);
    try testing.expectEqualSlices(u8, &@as([6]u8, @splat(0)), copy);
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

/// A picture of `width` by `height` whose pixels `paint` gives by place.
fn testPicture(gpa: Allocator, width: u32, height: u32, paint: fn (x: u32, y: u32) [4]u8) Allocator.Error!image.Image {
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    for (0..height) |y| for (0..width) |x| {
        pixels[(y * width + x) * 4 ..][0..4].* = paint(@intCast(x), @intCast(y));
    };
    return .{ .width = width, .height = height, .pixels = pixels };
}

/// Decodes `png`, and fails unless it is a square of `side` all of
/// `pixel`.
fn expectSquareOf(png: []const u8, side: u32, pixel: [4]u8) !void {
    var decoded = try image.decode(testing.allocator, png);
    defer decoded.deinit(testing.allocator);
    try testing.expectEqual(side, decoded.width);
    try testing.expectEqual(side, decoded.height);
    for (0..@as(usize, side) * side) |texel| try testing.expectEqualSlices(u8, &pixel, decoded.pixels[texel * 4 ..][0..4]);
}

test "a picture goes as the square at its center, averaged down to the side a notification shows" {
    const gpa = testing.allocator;
    // Red to the left of the center square, blue to its right, and a
    // checkerboard of black and white inside it.
    var wide = try testPicture(gpa, 4 * Notification.Image.max_side, 2 * Notification.Image.max_side, struct {
        fn paint(x: u32, y: u32) [4]u8 {
            const side = 2 * Notification.Image.max_side;
            if (x < side / 2) return .{ 0xff, 0, 0, 0xff };
            if (x >= side / 2 + side) return .{ 0, 0, 0xff, 0xff };
            return if ((x + y) % 2 == 0) .{ 0xff, 0xff, 0xff, 0xff } else .{ 0, 0, 0, 0xff };
        }
    }.paint);
    defer wide.deinit(gpa);
    const png = try Notification.Image.encode(.{ .decoded = wide }, gpa);
    defer gpa.free(png);
    // Each pixel is two white and two black: grey, with no red or blue.
    try expectSquareOf(png, Notification.Image.max_side, .{ 0x80, 0x80, 0x80, 0xff });
}

test "a transparent pixel lends a picture's average no color" {
    const gpa = testing.allocator;
    var striped = try testPicture(gpa, 2 * Notification.Image.max_side, 2 * Notification.Image.max_side, struct {
        fn paint(x: u32, _: u32) [4]u8 {
            return if (x % 2 == 0) .{ 0xff, 0, 0, 0xff } else .{ 0, 0xff, 0, 0 };
        }
    }.paint);
    defer striped.deinit(gpa);
    const png = try Notification.Image.encode(.{ .decoded = striped }, gpa);
    defer gpa.free(png);
    try expectSquareOf(png, Notification.Image.max_side, .{ 0xff, 0, 0, 0x80 });
}

test "a picture no larger than a notification shows keeps its pixels, and bytes it cannot decode are an error" {
    const gpa = testing.allocator;
    // A file of 9 by 5: its center square of 5 is kept as it is.
    var file_pixels = try testPicture(gpa, 9, 5, struct {
        fn paint(x: u32, y: u32) [4]u8 {
            return .{ @intCast(x * 20), @intCast(y * 40), 7, 0xff };
        }
    }.paint);
    defer file_pixels.deinit(gpa);
    const file = try image.encodePng(gpa, 9, 5, file_pixels.pixels);
    defer gpa.free(file);
    const png = try Notification.Image.encode(.{ .encoded = file }, gpa);
    defer gpa.free(png);
    var decoded = try image.decode(gpa, png);
    defer decoded.deinit(gpa);
    try testing.expectEqual(5, decoded.width);
    try testing.expectEqual(5, decoded.height);
    for (0..5) |y| for (0..5) |x| {
        const expected: [4]u8 = .{ @intCast((x + 2) * 20), @intCast(y * 40), 7, 0xff };
        try testing.expectEqualSlices(u8, &expected, decoded.pixels[(y * 5 + x) * 4 ..][0..4]);
    };

    if (Notification.Image.encode(.{ .encoded = "not a picture" }, gpa)) |unexpected| {
        gpa.free(unexpected);
        return error.TestUnexpectedResult;
    } else |err| try testing.expect(err == error.Unsupported or err == error.InvalidData);
}

test "a notification's picture is copied with the request" {
    const gpa = testing.allocator;
    var exchange: Exchange = .empty;
    defer exchange.deinit(gpa);
    var bytes: [4]u8 = "\x89PNG".*;
    var pixels: [4]u8 = .{ 1, 2, 3, 4 };
    try exchange.ask(gpa, .{ .view = @fromBackingInt(1), .id = .none, .request = .{ .notify = .{
        .id = "message",
        .title = "A message",
        .picture = .{ .encoded = &bytes },
        .category = .im_received,
        .display = .{ .is_shown_as_new = true },
    } } });
    try exchange.ask(gpa, .{ .view = @fromBackingInt(1), .id = .none, .request = .{ .notify = .{
        .id = "message",
        .title = "A message",
        .picture = .{ .decoded = .{ .width = 1, .height = 1, .pixels = &pixels } },
    } } });
    bytes[0] = 0;
    pixels[0] = 0;
    const encoded = exchange.asked.items[0].request.notify;
    try testing.expectEqualStrings("\x89PNG", encoded.picture.?.encoded);
    try testing.expectEqual(.im_received, encoded.category.?);
    try testing.expect(encoded.display.isSet());
    const decoded = exchange.asked.items[1].request.notify;
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, decoded.picture.?.decoded.pixels);
    try testing.expect(!decoded.display.isSet());
    try testing.expectEqualStrings("im.received", Notification.Category.im_received.name());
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
