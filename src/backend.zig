//! The compile-time seams. A backend is a struct with three declarations:
//! `Platform` for windows and input, `Renderer` to draw a scene, and `Text`,
//! a text stack. zui is generic over it, so every call into a backend is
//! direct and zui has no runtime interface of its own.
//!
//! The checks test declarations with `@hasDecl` and fail with
//! `@compileError`, as std/start.zig does for the root file.

const geometry = @import("geometry.zig");
const style = @import("style.zig");
const text = @import("text.zig");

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

pub const WindowOptions = struct {
    title: []const u8 = "zui",
    /// The size to ask for, in logical pixels.
    size: geometry.Size = .{ .w = 800, .h = 600 },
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
/// that shape while it is over the window, from now on and each time it
/// comes back, and a platform that has no such shape shows its default.
///
/// `copy` puts a copy of `text` on a selection. `requestPaste` asks for the
/// text on one, and a `paste` event for the window follows once the text
/// has arrived, which may take many calls to `wait` and must block none of
/// them. `setTextInput` turns the input method on for the window, or off
/// with null.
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
/// A renderer may draw only `scene.damage`, the device pixels that changed
/// since its last `draw`, when it keeps the rest of the last frame. Such a
/// renderer declares `draws_damage = true`, and the core then works out
/// the damage of each frame. It damages every pixel of a new window and of
/// a new size or scale, and empties the damage once `draw` returns. A
/// renderer that keeps nothing draws all of the scene, and the core does
/// no damage work for it. A renderer on a surface tells the
/// compositor which pixels changed: on Wayland that is
/// `wl_surface.damage_buffer` in device pixels, which a Vulkan swapchain
/// sends from the rectangles a present names, since it attaches, damages
/// and commits the surface itself.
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

/// What the renderers of one app share: `Renderer.Context` when the renderer
/// declares one, and nothing otherwise.
pub fn RendererContext(comptime Renderer: type) type {
    return if (@hasDecl(Renderer, "Context")) Renderer.Context else void;
}

/// Fails to compile unless `Backend` has a platform, a renderer and a text
/// stack.
pub fn check(comptime Backend: type) void {
    inline for (.{ "Platform", "Renderer", "Text" }) |name| {
        if (!@hasDecl(Backend, name)) @compileError(@typeName(Backend) ++ " is not a backend: it has no `" ++ name ++ "`");
    }
    checkPlatform(Backend.Platform);
    checkRenderer(Backend.Renderer);
    text.check(Backend.Text);
}
