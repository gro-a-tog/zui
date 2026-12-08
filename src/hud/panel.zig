//! The view that draws the frame overlay's panel from the frames it
//! measured: a row for each stage with its time in the last frame, rows of
//! counts, the latency of the last input, and a graph of the last frames'
//! stages.
//!
//! Each number is written a character to a cell of fixed width, and each
//! character is a text of its own from a fixed set. So a frame whose
//! numbers changed declares as many elements as the frame before, shapes
//! no new line, and allocates nothing.

const std = @import("std");
const geometry = @import("../geometry.zig");
const Ui = @import("../Ui.zig");
const Overlay = @import("Overlay.zig");
const Stages = @import("Stages.zig");
const Color = geometry.Color;

/// The panel's view.
pub const Panel = struct {
    /// The panel's size in logical pixels.
    pub const size: geometry.Size = .{ .w = 236, .h = rows * line_height + graph_height + 2 * padding + (rows + 1) * gap };

    pub const Props = struct {
        overlay: *const Overlay,
    };

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        const overlay = props.overlay;
        const frame = if (overlay.last()) |last| last.* else Overlay.Frame{};
        const panel = ui.open(.{
            .width = .{ .fixed = size.w },
            .height = .{ .fixed = size.h },
            .padding = .all(padding),
            .gap = gap,
            .background = background,
            .radius = .all(6),
        });
        defer ui.close(panel);

        {
            const title = row(ui);
            defer ui.close(title);
            label(ui, "frame overlay", text_color);
            number(ui, overlay.count);
            ui.write(" frames", .{ .size = font_size, .color = dim });
        }
        for (std.enums.values(Stages.Stage), stage_colors) |stage, color| {
            timeRow(ui, @tagName(stage), color, frame.stages.get(stage));
        }
        timeRow(ui, "gpu", gpu_color, frame.gpu_ns);
        countRow(ui, "bodies", frame.bodies);
        countRow(ui, "event bodies", frame.event_bodies);
        countRow(ui, "laid out", frame.laid_out);
        countRow(ui, "allocations", frame.allocations);
        timeRow(ui, "input to screen", null, frame.latency_ns);
        graph(ui, overlay);
    }
};

const font_size = 11;
const line_height = 14;
const padding = 8;
const gap = 2;
/// The rows of text: a title, the four stages and the GPU, four counts,
/// and the latency.
const rows = 11;
/// The width of the cell a character of a number takes.
const cell_width = 7;
/// How many cells a number takes.
const cells = 8;
const label_width = 84;
const graph_height = 40;
const bar_width = 4;

const background: Color = .rgba(0x101216e6);
const text_color: Color = .rgb(0xe6e9ef);
const dim: Color = .rgb(0x8b93a5);
/// The color of each stage in the graph, and of the GPU last.
const stage_colors = [_]Color{ .rgb(0xe5484d), .rgb(0xf5a524), .rgb(0x30a46c), .rgb(0x3e63dd) };
const gpu_color: Color = .rgb(0x8e4ec6);

/// The characters a number is written in, each a text of its own.
const characters = "0123456789.- ";

fn row(ui: *Ui) Ui.Node {
    return ui.open(.{ .direction = .row, .height = .{ .fixed = line_height }, .align_cross = .center });
}

fn label(ui: *Ui, text: []const u8, color: Color) void {
    const box = ui.open(.{ .width = .{ .fixed = label_width }, .height = .{ .fixed = line_height } });
    defer ui.close(box);
    ui.write(text, .{ .size = font_size, .color = color });
}

/// A row of a time: a swatch of its color in the graph, its name, and the
/// milliseconds, or a dash when it is not known.
fn timeRow(ui: *Ui, name: []const u8, color: ?Color, ns: ?u32) void {
    const line = row(ui);
    defer ui.close(line);
    ui.close(ui.open(.{ .width = .{ .fixed = 8 }, .height = .{ .fixed = 8 }, .background = color orelse .transparent, .radius = .all(2) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 6 } }));
    label(ui, name, text_color);
    var buffer: [cells]u8 = undefined;
    const text = if (ns) |known|
        std.mem.print(&buffer, "{d:>8.3}", .{@as(f64, @floatFromInt(known)) / std.time.ns_per_ms}) catch "  ------"
    else
        "       -";
    characterCells(ui, text);
    ui.write(" ms", .{ .size = font_size, .color = dim });
}

/// A row of a count: its name and the number.
fn countRow(ui: *Ui, name: []const u8, count: u32) void {
    const line = row(ui);
    defer ui.close(line);
    ui.close(ui.open(.{ .width = .{ .fixed = 14 } }));
    label(ui, name, text_color);
    number(ui, count);
}

fn number(ui: *Ui, value: u64) void {
    var buffer: [cells]u8 = undefined;
    characterCells(ui, std.mem.print(&buffer, "{d:>8}", .{value}) catch "  ------");
}

/// Writes `text`, at most `cells` characters of `characters`, one to a
/// cell, right aligned. A character outside the set shows as a dash.
fn characterCells(ui: *Ui, text: []const u8) void {
    for (0..cells) |i| {
        const byte = if (i + text.len >= cells) text[i + text.len - cells] else ' ';
        const at = std.mem.findScalar(u8, characters, byte) orelse std.mem.findScalar(u8, characters, '-').?;
        const box = ui.open(.{ .width = .{ .fixed = cell_width }, .height = .{ .fixed = line_height } });
        defer ui.close(box);
        ui.write(characters[at..][0..1], .{ .size = font_size, .color = text_color });
    }
}

/// The stages of the last frames as stacked bars, the oldest on the left,
/// scaled so that the longest frame fills the height.
fn graph(ui: *Ui, overlay: *const Overlay) void {
    const box = ui.open(.{ .direction = .row, .height = .{ .fixed = graph_height }, .align_cross = .end });
    defer ui.close(box);
    var longest: u64 = 1;
    for (overlay.frames) |frame| longest = @max(longest, frame.total());
    const scale = @as(f32, graph_height) / @as(f32, @floatFromInt(longest));
    for (0..Overlay.history) |i| {
        // The slot of the frame `history - i` frames before the next.
        const age = Overlay.history - i;
        const frame: Overlay.Frame = if (overlay.count >= age) overlay.frames[@intCast((overlay.count - age) % Overlay.history)] else .{};
        const bar = ui.open(.{ .width = .{ .fixed = bar_width }, .height = .{ .fixed = graph_height }, .align_main = .end });
        defer ui.close(bar);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = @as(f32, @floatFromInt(frame.gpu_ns orelse 0)) * scale }, .background = gpu_color }));
        var stage = Stages.Stage.compose;
        while (true) {
            const ns = frame.stages.get(stage);
            ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = @as(f32, @floatFromInt(ns)) * scale }, .background = stage_colors[@backingInt(stage)] }));
            if (stage == .declare) break;
            stage = @fromBackingInt(@backingInt(stage) - 1);
        }
    }
}
