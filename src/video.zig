//! Video: a player that decodes a file apart from the window's loop, and the
//! element that shows its picture.
//!
//! An app opens a `Player` with `Player.openPath`, shows it with `Ui.video`,
//! and commands it with `play`, `pause`, `seek`, `setRate` and `setLooping`.
//! The element is sized as `Ui.image` sizes a picture. A playing video runs
//! no body: the window's clock picks each frame's picture (`Table.step`), and
//! a new picture damages only the element's box.
//!
//! A file opened with `Player.File.Options.sound` plays its sound through
//! PipeWire, and the player's clock follows what the speaker played. Without
//! PipeWire or with `-Dvideo-sound=false` it plays silent by the window's
//! clock, and `Player.soundFailed` says why.
//!
//! Only a build with `-Dvideo` links FFmpeg and decodes files
//! (`Player.has_files`). Without it a player plays only made-up pictures (`Made`).

const image = @import("image.zig");

pub const Clock = @import("video/Clock.zig");
pub const Made = @import("video/Made.zig");
pub const Player = @import("video/Player.zig");
pub const Sound = @import("video/Sound.zig");
pub const Table = @import("video/Table.zig");

pub const controls = @import("video/controls.zig");
pub const element = @import("video/element.zig");

pub const Color = Player.Color;
pub const Format = Player.Format;
pub const Picture = Player.Picture;
pub const State = Player.State;
pub const Target = Player.Target;

/// The colour of a picture under a point of the box it shows in, as the
/// software renderer draws it, for a program that draws a picture itself.
pub const Sampler = @import("software/video.zig").Sampler;

/// Whether zui was built with `-Dvideo`, and a player can decode a file.
pub const has_files = Player.has_files;

/// How `Ui.video` draws a video in its box.
pub const Look = struct {
    /// How the video's size follows its box. A video keeps its
    /// proportions and shows whole unless a look or a sheet says
    /// otherwise, as HTML's `video` does.
    fit: image.Fit = .contain,
    position: image.Position = .center,
};

test {
    _ = Clock;
    _ = Made;
    _ = Player;
    _ = Sampler;
    _ = Sound;
    _ = Table;
    _ = controls;
    _ = element;
    _ = @import("video/test.zig");
    if (has_files) _ = @import("video/file_test.zig");
    if (has_files) _ = @import("video/Stretch.zig");
}
