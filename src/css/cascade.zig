//! The cascade of a sheet read at run time, by css-cascade-5: which
//! declaration of the rules that match an element sets each property.
//!
//! `Rules` parses a sheet, files its rules with `match.Index`, ranks them and
//! reads each declaration into `Style` values. `Styles` is what a window
//! keeps to restyle, after the bodies and before layout, the views whose
//! bodies ran. `Look` holds a component's user agent rules. `Resolver`
//! computes the values that need the element, such as `1.2em` or `var()`.
//!
//! A sheet compiled at build time keeps no rank: its classes merge into an
//! element's box in the compiler.

pub const Customs = @import("cascade/Customs.zig");
pub const Diagnostics = @import("Diagnostics.zig");
pub const Look = @import("cascade/Look.zig");
pub const Resolver = @import("cascade/Resolver.zig");
pub const Rules = @import("cascade/Rules.zig");
pub const Style = @import("cascade/Style.zig");
pub const Styles = @import("cascade/Styles.zig");

test {
    _ = Customs;
    _ = Look;
    _ = Resolver;
    _ = Rules;
    _ = Style;
    _ = Styles;
    _ = @import("cascade/attached.zig");
    _ = @import("cascade/color_examples.zig");
    _ = @import("cascade/counter_examples.zig");
    _ = @import("cascade/examples.zig");
    _ = @import("cascade/finish_examples.zig");
    _ = @import("cascade/font_metrics_examples.zig");
    _ = @import("cascade/if_examples.zig");
    _ = @import("cascade/generated_examples.zig");
    _ = @import("cascade/logical_examples.zig");
    _ = @import("cascade/scheme_examples.zig");
    _ = @import("cascade/selector_examples.zig");
    _ = @import("cascade/text_spacing_examples.zig");
    _ = @import("cascade/typographic_examples.zig");
    _ = @import("cascade/values_examples.zig");
    _ = @import("cascade/variables_examples.zig");
}
