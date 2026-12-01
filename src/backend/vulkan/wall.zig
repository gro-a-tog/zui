//! A wall of 1,000 tiles in one 3D rendering context, each turning about
//! its own vertical middle in a wave, as the wall of the probe of
//! `docs/research/css-3d.md` turns, declared as an app declares it, with a
//! card of five records on each tile. `vulkan-bench wall` times its frames.
//!
//! The probe lays its wall out in a viewport of 1280 by 800 with a
//! perspective of 1,000 pixels, and so does this view: 40 by 25 tiles 40
//! pixels wide, which touch at rest, 500 pixels behind the plane z = 0 and
//! tipped back by 0.35 of a radian.

const std = @import("std");
const zui = @import("zui");
const Color = zui.geometry.Color;
const Mat4 = zui.space.Mat4;

pub const size: zui.geometry.Size = .{ .w = 1280, .h = 800 };
pub const background: Color = .rgb(0x1b1f27);

const columns = 40;
const rows = 25;
const tile = 40;

const faces = [_]Color{ .rgb(0xd9534f), .rgb(0x5cb85c), .rgb(0x428bca), .rgb(0xf0ad4e), .rgb(0x9b59b6), .rgb(0x1abc9c) };

/// The wall a share `turn` of the way through its wave, from 0 to 1.
pub const Wall = struct {
    pub const Props = struct { turn: *const f32 };

    pub fn render(_: *Wall, ui: *zui.Ui, props: Props) !void {
        // The window's background shows behind the wall, so the frame draws
        // no quad over all of it, as the probe drew none.
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 1000 });
        defer ui.close(page);
        const stage = ui.open(.{
            .width = .{ .fixed = columns * tile },
            .height = .{ .fixed = rows * tile },
            .transform_style = .preserve_3d,
            .transform = Mat4.translation(.{ .x = 0, .y = 0, .z = -500 }).times(.rotationX(0.35)),
        });
        defer ui.close(stage);
        const turn = std.math.tau * props.turn.*;
        for (0..rows) |row| {
            for (0..columns) |column| {
                const index = row * columns + column;
                const x: f32 = @floatFromInt(column);
                const y: f32 = @floatFromInt(row);
                const swing = 0.9 * @sin(turn + 0.35 * x + 0.25 * y);
                // Each tile is laid out under the one before, and its
                // transform brings it to its place in the wall.
                const up: f32 = @floatFromInt(index * tile);
                const card = ui.open(.{
                    .id = .index(index),
                    .width = .{ .fixed = tile },
                    .height = .{ .fixed = tile },
                    .padding = .all(5),
                    .gap = 3,
                    .background = faces[index % faces.len],
                    .radius = .all(6),
                    .border = .{ .widths = .all(1), .color = .rgba(0xffffffb0) },
                    .transform = Mat4.translation(.{ .x = x * tile, .y = y * tile - up, .z = 0 }).times(.rotationY(swing)),
                });
                defer ui.close(card);
                ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 8 }, .background = .rgba(0xffffffd8), .radius = .all(3) }));
                for ([_]f32{ 1, 0.8, 0.6 }) |share| {
                    ui.close(ui.open(.{ .width = .{ .fixed = 28 * share }, .height = .{ .fixed = 3 }, .background = .rgba(0x101318e0), .radius = .all(1.5) }));
                }
            }
        }
    }
};
