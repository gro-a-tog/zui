//! The cascade of a sheet read at run time: which declaration of the rules
//! that match an element sets each of its properties, by css-cascade-5.
//!
//! `Rules` prepares a sheet: it parses it, files its rules with
//! `match.Index`, gives each a rank, and reads each declaration into the
//! values `Style` holds. `Styles` is what a window keeps to style itself
//! from one: `Window.Options.sheet` and `setSheet` give it a sheet, and
//! each frame restyles the views whose bodies ran, after the bodies and
//! before layout. A window with no sheet does no work for one.
//!
//! What it sets: `flex-direction`, `justify-content`, `align-items`,
//! `width`, `height`, `padding`, `gap`, `flex-grow`, `background`,
//! `background-color`, `background-image`, `border`, `border-width`,
//! `border-color`, `border-radius`, `box-shadow` and `opacity`, which are
//! the properties a class of a sheet compiled at build time maps, and
//! `color`, `font-size`, `font-weight` and `line-height`, whose reach
//! `Styles` describes. `cursor` sets what input reaches, which a restyle
//! leaves as the body declared it. Every CSS-wide keyword resolves.
//!
//! A sheet compiled at build time keeps no rank: its classes merge into an
//! element's box in the compiler, and its other rules wait for lane
//! css-comptime.

pub const Diagnostics = @import("Diagnostics.zig");
pub const Rules = @import("cascade/Rules.zig");
pub const Style = @import("cascade/Style.zig");
pub const Styles = @import("cascade/Styles.zig");

test {
    _ = Rules;
    _ = Style;
    _ = Styles;
    _ = @import("cascade/examples.zig");
}
