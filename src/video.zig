//! Video: a player that decodes a file apart from the window's loop, and
//! the element that shows its picture.
//!
//! An app makes a `Player` of a file with `Player.openPath`, shows it in a
//! body with `Ui.video`, and commands it: `play`, `pause`, `seek`,
//! `setRate`, `setLooping`. The element is sized and placed as `Ui.image`
//! sizes a picture, by the video's size and CSS's `object-fit` and
//! `object-position`, and it shows the first picture of the file until the
//! player plays.
//!
//! Nothing of a playing video runs a body. The window's clock chooses each
//! frame's picture (`Table.step`), a new picture damages the element's box
//! and nothing else, and a renderer draws the picture from where the
//! decoder left it. The one thing a view hears is the end of the file.
//!
//! A file opened with `Player.File.Options.sound` has its sound decoded
//! and resampled into the player's `Sound`, and the player plays it
//! through PipeWire (`src/backend/pipewire/`): an output reads the sound
//! on PipeWire's thread, and the player's clock follows what the output
//! says the speaker played, so that the pictures follow the sound. The
//! player has a volume and a mute, `setVolume` and `setMuted`. Where no
//! PipeWire answers, the video plays in silence by the window's clock and
//! `Player.soundFailed` says why. A build with `-Dvideo-sound=false`, or
//! for another system than Linux, links no PipeWire and plays no sound,
//! and an app may then read the `Sound` as an output does.
//!
//! Files are decoded by FFmpeg, through its Zig bindings, which only a
//! build with `-Dvideo` fetches and links (`build/video.zig`). In a build
//! without it `Player.has_files` is false, a player plays only made-up
//! pictures (`Made`), which is what the tests of this module play, and a
//! call of `Player.openPath` does not compile.
//!
//! The names are grouped as std/Io.zig groups its own: the types a caller
//! holds first, then what they are made of.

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
