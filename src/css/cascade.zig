//! The cascade of a sheet read at run time, by css-cascade-5: which
//! declaration of the rules that match an element sets each property.
//! `Rules` parses, files and ranks a sheet's rules, `Styles` is what a window
//! keeps to restyle the views whose bodies ran, and `Resolver` computes the
//! values that need the element, such as `1.2em` or `var()`.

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
    _ = @import("cascade/Radii.zig");
    _ = Resolver;
    _ = Rules;
    _ = Style;
    _ = Styles;
    _ = @import("cascade/anchor_examples.zig");
    _ = @import("cascade/anchor_scroll_examples.zig");
    _ = @import("cascade/view_anchor_examples.zig");
    _ = @import("cascade/attached.zig");
    _ = @import("cascade/attribute_examples.zig");
    _ = @import("cascade/change_examples.zig");
    _ = @import("cascade/pointer_examples.zig");
    _ = @import("cascade/color_examples.zig");
    _ = @import("cascade/alignment_examples.zig");
    _ = @import("cascade/baseline_examples.zig");
    _ = @import("cascade/contour_examples.zig");
    _ = @import("cascade/float_shape_examples.zig");
    _ = @import("cascade/float_shape_motion_examples.zig");
    _ = @import("cascade/shape_motion_examples.zig");
    _ = @import("cascade/filter_motion_examples.zig");
    _ = @import("cascade/oklab_motion_examples.zig");
    _ = @import("cascade/resting_motion_examples.zig");
    _ = @import("cascade/full_table_examples.zig");
    _ = @import("cascade/size_motion_examples.zig");
    _ = @import("cascade/transform_motion_examples.zig");
    _ = @import("cascade/border_motion_examples.zig");
    _ = @import("cascade/kept_examples.zig");
    _ = @import("cascade/containment_examples.zig");
    _ = @import("cascade/overflow_examples.zig");
    _ = @import("cascade/percent_math_examples.zig");
    _ = @import("cascade/percent_math_motion_examples.zig");
    _ = @import("cascade/value_check_examples.zig");
    _ = @import("cascade/measured_examples.zig");
    _ = @import("cascade/flow_examples.zig");
    _ = @import("cascade/counter_examples.zig");
    _ = @import("cascade/examples.zig");
    _ = @import("cascade/finish_examples.zig");
    _ = @import("cascade/font_metrics_examples.zig");
    _ = @import("cascade/font_size_examples.zig");
    _ = @import("cascade/if_examples.zig");
    _ = @import("cascade/gap_rules_examples.zig");
    _ = @import("cascade/gap_rule_motion_examples.zig");
    _ = @import("cascade/flip_motion_examples.zig");
    _ = @import("cascade/value_motion_examples.zig");
    _ = @import("cascade/control_color_examples.zig");
    _ = @import("cascade/lane_examples.zig");
    _ = @import("cascade/lane_gaps_examples.zig");
    _ = @import("cascade/generated_examples.zig");
    _ = @import("cascade/grid_examples.zig");
    _ = @import("cascade/motion_examples.zig");
    _ = @import("cascade/keyframe_side_examples.zig");
    _ = @import("cascade/keyframe_word_examples.zig");
    _ = @import("cascade/origin_motion_examples.zig");
    _ = @import("cascade/keyframe_composition_examples.zig");
    _ = @import("cascade/gap_motion_examples.zig");
    _ = @import("cascade/layer_motion_examples.zig");
    _ = @import("cascade/replaced_examples.zig");
    _ = @import("cascade/inherited_motion_examples.zig");
    _ = @import("cascade/border_examples.zig");
    _ = @import("cascade/will_change_examples.zig");
    _ = @import("cascade/input_examples.zig");
    _ = @import("cascade/zoom_examples.zig");
    _ = @import("cascade/line_snap.zig");
    _ = @import("cascade/clip_examples.zig");
    _ = @import("cascade/logical_examples.zig");
    _ = @import("cascade/writing_mode_examples.zig");
    _ = @import("cascade/pointer_events_examples.zig");
    _ = @import("cascade/scheme_examples.zig");
    _ = @import("cascade/selector_examples.zig");
    _ = @import("cascade/shadow_motion_examples.zig");
    _ = @import("cascade/text_fit_examples.zig");
    _ = @import("cascade/baseline_align_examples.zig");
    _ = @import("cascade/text_spacing_examples.zig");
    _ = @import("cascade/typographic_examples.zig");
    _ = @import("cascade/side_examples.zig");
    _ = @import("cascade/size_examples.zig");
    _ = @import("cascade/table_examples.zig");
    _ = @import("cascade/values_examples.zig");
    _ = @import("cascade/substitution_examples.zig");
    _ = @import("cascade/variables_examples.zig");
}
