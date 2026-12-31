//! The compile-time seams. A backend is a struct that declares `Platform` for
//! windows and input, `Renderer` to draw a scene, `Text`, a text stack, and
//! optionally `Accessibility`. zui is generic over it, so every call is
//! direct. An optional declaration is found with `@hasDecl`, as
//! std/json/Stringify.zig finds `jsonStringify`, and falls back to a default.

const std = @import("std");
const Allocator = std.mem.Allocator;
const accessibility = @import("accessibility.zig");
const geometry = @import("geometry.zig");
const input = @import("input.zig");
const style = @import("style.zig");
const text = @import("text.zig");
const windowing = @import("windowing.zig");

/// glibc's heap, which keeps what a thread freed. A backend is a module of
/// its own, so it asks for that memory back through here, and a program whose
/// own threads freed much may do so too.
pub const glibc = @import("ffi/glibc.zig");

/// A Wayland display connection, as a platform hands it to a renderer.
pub const WaylandDisplay = opaque {};

/// A Wayland surface, as a platform hands it to a renderer.
pub const WaylandSurface = opaque {};

/// What a renderer draws on.
pub const Surface = union(enum) {
    /// Nothing on screen. The renderer draws into an image of its own.
    headless,
    wayland: struct { display: *WaylandDisplay, surface: *WaylandSurface },
};

/// The shape of the pointer, which a platform's `setCursor` takes.
pub const Cursor = style.Cursor;

/// What a platform opens a window with. A platform ignores what its system
/// cannot do, as a compositor without xdg-decoration leaves decorations to
/// the client.
pub const WindowOptions = struct {
    title: []const u8 = "zui",
    /// The size to ask for, in logical pixels.
    size: geometry.Size = .{ .w = 800, .h = 600 },
    /// The name that groups the window with the app's desktop entry, or
    /// null for the platform's own.
    app_id: ?[]const u8 = null,
    /// The smallest and the largest size the user may give the window, in
    /// logical pixels. Null leaves it to the compositor.
    min_size: ?geometry.Size = null,
    max_size: ?geometry.Size = null,
    /// Whether the user may resize the window. One that may not keeps the
    /// size it opens with.
    is_resizable: bool = true,
    /// Who the app asks to draw the title bar and the edges. The compositor
    /// has the last word, and one that has no say leaves them to zui.
    decorations: windowing.Decorations = .server,
    maximized: bool = false,
    fullscreen: bool = false,
    /// The platform window this one belongs to, as a tool or a dialog does, or
    /// null. The compositor keeps this one above it.
    parent: ?input.WindowId = null,
    /// The icon the desktop shows where it lists the window, or null for
    /// the icon of the program's desktop file. The platform copies it.
    icon: ?windowing.Icon = null,
};

/// Fails to compile unless `Platform` is a platform. A platform declares:
///
///     Options, a struct whose fields all have defaults
///     init(gpa: Allocator, io: std.Io, options: Options) !Platform
///     deinit(platform: *Platform) void
///     openWindow(platform: *Platform, options: WindowOptions) !*Window
///     closeWindow(platform: *Platform, window: *Window) void
///     wait(platform: *Platform, timeout: std.Io.Timeout, out: []input.Envelope) !usize
///     Window, with:
///         id(window: *const Window) input.WindowId
///         size(window: *const Window) geometry.Size
///         scale(window: *const Window) f32
///         surface(window: *Window) Surface
///         requestFrame(window: *Window) void
///         wake(window: *Window) void
///         setCursor(window: *Window, shape: style.Cursor) void
///         copy(window: *Window, selection: input.Selection, text: []const u8) Allocator.Error!void
///         requestPaste(window: *Window, selection: input.Selection) void
///         setTextInput(window: *Window, text_input: ?input.TextInput) void
///
/// `wait` blocks until an event arrives, a window is woken, or the timeout
/// passes. It fills `out` and returns how many events it wrote. `size` is in
/// logical pixels. `requestFrame` asks the system to say when it will take
/// another frame, and a `frame_ready` event follows. `wake` may be called
/// from any thread and makes `wait` return. `setCursor` gives the pointer
/// that shape while it is over the window, and a platform that has no such
/// shape shows its default.
///
/// `copy` puts a copy of `text` on a selection. `requestPaste` asks for the
/// text on one, and a `paste` event for the window follows once the text
/// has arrived, which may take many calls to `wait` and must block none of
/// them. `setTextInput` turns the input method on for the window, or off
/// with null.
///
/// A window may also declare `isSuspended`, `requestFrameOnPresent`,
/// `control`, `keepsAwake` and `startDrag`, and a platform `displays`, which
/// the functions of the same names below read and call.
pub fn checkPlatform(comptime Platform: type) void {
    inline for (.{ "Options", "init", "deinit", "openWindow", "closeWindow", "wait", "Window" }) |name| {
        if (!@hasDecl(Platform, name)) @compileError(@typeName(Platform) ++ " is not a platform: it has no `" ++ name ++ "`");
    }
    inline for (.{ "id", "size", "scale", "surface", "requestFrame", "wake", "setCursor" }) |name| {
        if (!@hasDecl(Platform.Window, name)) @compileError(@typeName(Platform.Window) ++ " is not a platform window: it has no `" ++ name ++ "`");
    }
    inline for (.{ "copy", "requestPaste", "setTextInput" }) |name| {
        if (!@hasDecl(Platform.Window, name)) @compileError(@typeName(Platform.Window) ++ " is not a platform window: it has no `" ++ name ++ "`");
    }
}

/// Whether the system has stopped showing `window`, a pointer to a platform's
/// window, as when another window covers it or the screen is locked, where
/// the window declares
///
///     isSuspended(window: *const Window) bool
///
/// and false where it does not. An app draws nothing in a suspended window,
/// since a present may wait for a frame that the system does not take. A
/// platform makes `wait` return when it shows a window again.
pub fn isSuspended(window: anytype) bool {
    const Window = @typeInfo(@TypeOf(window)).pointer.child;
    return if (std.meta.hasFn(Window, "isSuspended")) window.isSuspended() else false;
}

test isSuspended {
    const Shown = struct {};
    const Hidden = struct {
        pub fn isSuspended(_: *const @This()) bool {
            return true;
        }
    };
    var shown: Shown = .{};
    var hidden: Hidden = .{};
    try std.testing.expect(!isSuspended(&shown));
    try std.testing.expect(isSuspended(&hidden));
}

/// Asks the platform to say when it takes the frame that the renderer
/// presents next, with a request that waits for the present's commit, and
/// returns true, where `window`, a pointer to a platform's window, declares
///
///     requestFrameOnPresent(window: *Window) void
///
/// A window that does not has only `requestFrame`, which commits its
/// request at once, and this returns false.
pub fn requestFrameOnPresent(window: anytype) bool {
    const Window = @typeInfo(@TypeOf(window)).pointer.child;
    if (std.meta.hasFn(Window, "requestFrameOnPresent")) {
        window.requestFrameOnPresent();
        return true;
    }
    return false;
}

/// Hands `request` to `window`, a pointer to a platform's window, where it
/// declares
///
///     control(window: *Window, request: windowing.Request) Allocator.Error!void
///
/// and does nothing where it does not.
pub fn control(window: anytype, request: windowing.Request) Allocator.Error!void {
    const Window = @typeInfo(@TypeOf(window)).pointer.child;
    if (std.meta.hasFn(Window, "control")) try window.control(request);
}

/// Whether `window`, a pointer to a platform's window, keeps the screen
/// awake itself when `control` hands it `.awake`, where it declares
///
///     keepsAwake(window: *const Window) bool
///
/// A window that does not, or that answers false because its system lacks
/// the means, leaves it to the desktop, which the app then asks.
pub fn keepsAwake(window: anytype) bool {
    const Window = @typeInfo(@TypeOf(window)).pointer.child;
    return if (std.meta.hasFn(Window, "keepsAwake")) window.keepsAwake() else false;
}

test keepsAwake {
    const Plain = struct {};
    const Inhibiting = struct {
        pub fn keepsAwake(_: *const @This()) bool {
            return true;
        }
    };
    var plain: Plain = .{};
    var inhibiting: Inhibiting = .{};
    try std.testing.expect(!keepsAwake(&plain));
    try std.testing.expect(keepsAwake(&inhibiting));
}

/// Hands the system a drag of text or files that left `window`, a pointer
/// to a platform's window, so that it carries the drag on to other
/// programs, where the window declares
///
///     startDrag(window: *Window, offer: input.Event.Offer, bytes: []const u8) Allocator.Error!void
///
/// `bytes` is the text, or for files each path followed by a NUL, and the
/// platform copies it. The system takes the pointer from the window, which
/// reports `pointer_leave` and so ends the window's own drag, and the drag
/// comes back as `drag_over` events where it crosses a window of the app. A
/// window that does not declare it keeps the drag to itself.
pub fn startDrag(window: anytype, offer: input.Event.Offer, bytes: []const u8) Allocator.Error!void {
    const Window = @typeInfo(@TypeOf(window)).pointer.child;
    if (std.meta.hasFn(Window, "startDrag")) try window.startDrag(offer, bytes);
}

/// Where a pop-up window goes: against `anchor`, a rectangle of its window
/// in the window's logical pixels, on `side` of it, lined up by `alignment`
/// and `gap` away. The platform asks the system to keep it on the display,
/// which may flip or slide it, and says where it went.
pub const PopupPlacement = struct {
    /// What the element stands against, with its insets and margins taken off
    /// each edge. It may reach outside the window.
    anchor: geometry.Rect,
    size: geometry.Size,
    side: style.Anchor.Side = .bottom,
    alignment: style.Anchor.Alignment = .start,
    gap: f32 = 0,
    /// How far the surface reaches past each side of `size`, in whole logical
    /// pixels, for a shadow, a ring or an arrow around the element. The system
    /// places the pop-up without it, and the pointer goes past it to what is
    /// under the pop-up.
    outset: geometry.Edges = .{},
};

/// Whether `Platform` opens pop-up windows, which it says by declaring
///
///     openPopup(platform: *Platform, parent: *Window, placement: PopupPlacement) Allocator.Error!*Popup
///     closePopup(platform: *Platform, popup: *Popup) void
///     Popup, with:
///         id(popup: *const Popup) input.WindowId
///         size(popup: *const Popup) geometry.Size
///         scale(popup: *const Popup) f32
///         position(popup: *const Popup) geometry.Point
///         surface(popup: *Popup) Surface
///         setOutset(popup: *Popup, outset: geometry.Edges) void
///         requestFrame(popup: *Popup) void
///
/// A pop-up is a surface of its own that the system shows beside its
/// window, past the window's edges where it must. Its events carry its own
/// id: `resize` once the system has placed it, while `position` says where
/// it went in the window's logical pixels, then `frame_ready`, and
/// `close_requested` when the system took it away. `size` is that of the
/// surface, with the outset, and `position` where the top-left corner of the
/// element is, which the outset lies around. `setOutset` gives it another one
/// from its next frame on, and sends no event. Its pointer events come
/// as the window's, in the window's coordinates. A platform that does not
/// declare these shows an anchored element inside its window.
pub fn hasPopups(comptime Platform: type) bool {
    return @hasDecl(Platform, "openPopup") and @hasDecl(Platform, "closePopup") and @hasDecl(Platform, "Popup");
}

/// The displays that `platform`, a pointer to a platform, knows, where it
/// declares
///
///     displays(platform: *const Platform) windowing.Displays
///
/// and none where it does not.
pub fn displays(platform: anytype) windowing.Displays {
    const Platform = @typeInfo(@TypeOf(platform)).pointer.child;
    return if (std.meta.hasFn(Platform, "displays")) platform.displays() else .{};
}

test control {
    const Kept = struct {
        last: ?windowing.Request = null,
        pub fn control(window: *@This(), request: windowing.Request) Allocator.Error!void {
            window.last = request;
        }
    };
    const Plain = struct {};
    var kept: Kept = .{};
    var plain: Plain = .{};
    try control(&kept, .{ .fullscreen = true });
    try control(&plain, .{ .fullscreen = true });
    try startDrag(&plain, .text, "kept to the window");
    try std.testing.expectEqual(true, kept.last.?.fullscreen);
    try std.testing.expectEqual(0, displays(&plain).list.len);
}

/// Fails to compile unless `Renderer` is a renderer. A renderer declares:
///
///     init(gpa: Allocator, io: std.Io, surface: Surface, size: [2]u32) !Renderer
///     deinit(renderer: *Renderer) void
///     resize(renderer: *Renderer, size: [2]u32) !void
///     draw(renderer: *Renderer, scene: *const scene.Scene) !void
///
/// `size` is in device pixels. `draw` copies the scene's atlas uploads into
/// its textures, draws every item in order, and presents.
///
/// A renderer that keeps the last frame may draw only `scene.damage`, the
/// device pixels that changed since its last `draw`. It declares
/// `draws_damage = true`, and the core then works out each frame's damage,
/// all of it for a new window, size or scale, and empties it once `draw`
/// returns. On Wayland a renderer on a surface tells the compositor which
/// pixels changed with `wl_surface.damage_buffer`, which a Vulkan swapchain
/// sends from the rectangles a present names.
///
/// A renderer may also declare `takePresent` and `takeMissedPresent`,
/// which the functions of the same names below read.
///
/// A renderer may also declare `Context`, what the renderers of one app
/// share, such as a GPU device that is costly or unsafe to make again for
/// each window. An app makes one before its first window, and the renderer
/// takes it after `io`:
///
///     Context.init(gpa: Allocator, io: std.Io) !Context
///     Context.deinit(context: *Context) void
///     init(gpa: Allocator, io: std.Io, context: *Context, surface: Surface, size: [2]u32) !Renderer
pub fn checkRenderer(comptime Renderer: type) void {
    inline for (.{ "init", "deinit", "resize", "draw" }) |name| {
        if (!@hasDecl(Renderer, name)) @compileError(@typeName(Renderer) ++ " is not a renderer: it has no `" ++ name ++ "`");
    }
    if (@hasDecl(Renderer, "Context")) {
        inline for (.{ "init", "deinit" }) |name| {
            if (!@hasDecl(Renderer.Context, name)) @compileError(@typeName(Renderer.Context) ++ " is not a renderer context: it has no `" ++ name ++ "`");
        }
    }
}

/// Whether `Renderer` draws only the damage, which it says by declaring
/// `draws_damage = true`. The core works out the damage of a window's
/// frames only for such a renderer.
pub fn drawsDamage(comptime Renderer: type) bool {
    return @hasDecl(Renderer, "draws_damage") and Renderer.draws_damage;
}

/// Whether a draw since the last call handed `renderer` a frame that it
/// presents on the window's surface, where the renderer declares
///
///     takePresent(renderer: *Renderer) bool
///
/// A renderer that does not presents nothing there, and its frames carry
/// no request of the platform's.
pub fn takePresent(renderer: anytype) bool {
    const Renderer = @typeInfo(@TypeOf(renderer)).pointer.child;
    return if (std.meta.hasFn(Renderer, "takePresent")) renderer.takePresent() else false;
}

/// Whether a frame that `renderer` was to present has failed to reach the
/// window's surface since the last call, where the renderer declares
///
///     takeMissedPresent(renderer: *Renderer) bool
///
/// and false where it does not.
pub fn takeMissedPresent(renderer: anytype) bool {
    const Renderer = @typeInfo(@TypeOf(renderer)).pointer.child;
    return if (std.meta.hasFn(Renderer, "takeMissedPresent")) renderer.takeMissedPresent() else false;
}

/// Whether `renderer` can draw its last frame better now, or draw one that it
/// could not, with nothing in it changed, where the renderer declares
///
///     needsRedraw(renderer: *Renderer) bool
///
/// and false where it does not.
pub fn needsRedraw(renderer: anytype) bool {
    const Renderer = @typeInfo(@TypeOf(renderer)).pointer.child;
    return if (std.meta.hasFn(Renderer, "needsRedraw")) renderer.needsRedraw() else false;
}

/// Has `renderer` give back the pictures of videos that no frame of it draws any
/// more, as its next draw would, where it declares
///
///     releaseVideos(renderer: *Renderer) void
///
/// and holds some between draws. Call it where a video plays on and the renderer
/// has nothing to draw.
pub fn releaseVideos(renderer: anytype) void {
    const Renderer = @typeInfo(@TypeOf(renderer)).pointer.child;
    if (std.meta.hasFn(Renderer, "releaseVideos")) renderer.releaseVideos();
}

/// What the renderers of one app share: `Renderer.Context` when the renderer
/// declares one, and nothing otherwise.
pub fn RendererContext(comptime Renderer: type) type {
    return if (@hasDecl(Renderer, "Context")) Renderer.Context else void;
}

/// Fails to compile unless `Accessibility` is an accessibility provider:
/// what speaks for one window to tools such as a screen reader. A provider
/// declares:
///
///     init(gpa: Allocator, io: std.Io, wake: ?*input.Wake) !Accessibility
///     deinit(provider: *Accessibility) void
///     isActive(provider: *const Accessibility) bool
///     hasRequest(provider: *const Accessibility) bool
///     takeRequest(provider: *Accessibility) ?accessibility.Request
///     update(provider: *Accessibility, update: *const accessibility.Update) !void
///
/// A provider may also declare `Context`, what the providers of one app
/// share, such as the one connection through which a screen reader finds
/// the app. An app makes one before its first window, and the provider takes
/// it after `io`:
///
///     Context.init(gpa: Allocator, io: std.Io) !Context
///     Context.deinit(context: *Context) void
///     init(gpa: Allocator, io: std.Io, context: *Context, wake: ?*input.Wake) !Accessibility
///
/// `isActive` says whether a tool listens. The window asks before each
/// frame, and while the answer is false it does no accessibility work. When
/// it turns true, every view renders once and the next `update` holds every
/// node. `update` hands over what changed after a frame, by the rule that
/// `accessibility.Update` states. `takeRequest` hands the window the oldest
/// action a tool asked for, and `hasRequest` says whether there is one. The
/// window takes them before each frame and runs each as a click or a move of
/// the focus.
///
/// A provider that hears a tool on a thread of its own posts
/// `accessibility.wake_token` to `wake` after either answer changes. The
/// window moves its provider, so a provider keeps what such a thread shares
/// on the heap.
pub fn checkAccessibility(comptime Accessibility: type) void {
    inline for (.{ "init", "deinit", "isActive", "hasRequest", "takeRequest", "update" }) |name| {
        if (!@hasDecl(Accessibility, name)) @compileError(@typeName(Accessibility) ++ " is not an accessibility provider: it has no `" ++ name ++ "`");
    }
    if (@hasDecl(Accessibility, "Context")) {
        inline for (.{ "init", "deinit" }) |name| {
            if (!@hasDecl(Accessibility.Context, name)) @compileError(@typeName(Accessibility.Context) ++ " is not an accessibility context: it has no `" ++ name ++ "`");
        }
    }
}

/// What the accessibility providers of one app share: `Accessibility.Context`
/// when the provider declares one, and nothing otherwise.
pub fn AccessibilityContext(comptime Accessibility: type) type {
    return if (@hasDecl(Accessibility, "Context")) Accessibility.Context else void;
}

/// The accessibility provider of `Backend`: `Backend.Accessibility` when the
/// backend declares one, which must pass `checkAccessibility`, and
/// `NullAccessibility` when it does not.
pub fn AccessibilityProvider(comptime Backend: type) type {
    if (!@hasDecl(Backend, "Accessibility")) return NullAccessibility;
    checkAccessibility(Backend.Accessibility);
    return Backend.Accessibility;
}

/// The provider of a backend that speaks to no tool. A window whose provider
/// this is compiles every accessibility step out.
pub const NullAccessibility = struct {
    pub fn init(gpa: Allocator, io: std.Io, wake: ?*input.Wake) error{}!NullAccessibility {
        _ = gpa;
        _ = io;
        _ = wake;
        return .{};
    }

    pub fn deinit(provider: *NullAccessibility) void {
        _ = provider;
    }

    pub fn isActive(provider: *const NullAccessibility) bool {
        _ = provider;
        return false;
    }

    pub fn hasRequest(provider: *const NullAccessibility) bool {
        _ = provider;
        return false;
    }

    pub fn takeRequest(provider: *NullAccessibility) ?accessibility.Request {
        _ = provider;
        return null;
    }

    pub fn update(provider: *NullAccessibility, changes: *const accessibility.Update) error{}!void {
        _ = provider;
        _ = changes;
    }
};

/// Fails to compile unless `Backend` has a platform, a renderer and a text
/// stack, and an accessibility provider when it declares one.
pub fn check(comptime Backend: type) void {
    inline for (.{ "Platform", "Renderer", "Text" }) |name| {
        if (!@hasDecl(Backend, name)) @compileError(@typeName(Backend) ++ " is not a backend: it has no `" ++ name ++ "`");
    }
    checkPlatform(Backend.Platform);
    checkRenderer(Backend.Renderer);
    text.check(Backend.Text);
    _ = AccessibilityProvider(Backend);
}

test NullAccessibility {
    comptime checkAccessibility(NullAccessibility);
    var provider: NullAccessibility = try .init(std.testing.allocator, std.testing.io, null);
    defer provider.deinit();
    try std.testing.expect(!provider.isActive());
    try std.testing.expectEqual(null, provider.takeRequest());
    try provider.update(&.{ .nodes = &.{}, .focus = null });
    try std.testing.expectEqual(0, @sizeOf(NullAccessibility));
}
