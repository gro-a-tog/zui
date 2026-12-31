//! A sheet read at run time, made ready for the cascade: its style rules
//! filed by `match.Index`, each entry ranked by origin and importance, layer,
//! specificity and order (css-cascade-5 §cascade-sort), and each declaration
//! read once into values, so that applying the rules that match an element
//! sorts nothing and reads no token.

const std = @import("std");
const Allocator = std.mem.Allocator;
const classes = @import("../classes.zig");
const Diagnostics = @import("../Diagnostics.zig");
const imports = @import("../imports.zig");
const check = @import("../match/check.zig");
const Core = @import("../../Window.zig");
const Counters = @import("Counters.zig");
const Customs = @import("Customs.zig");
const Generated = @import("Generated.zig");
const Index = @import("../match/Index.zig");
const Input = @import("../match/Input.zig");
const Look = @import("Look.zig");
const Measured = @import("Measured.zig");
const MovingLayers = @import("MovingLayers.zig");
const scope = @import("../match/scope.zig");
const Motions = @import("../Motions.zig");
const parser = @import("../parser.zig");
const properties = @import("../properties.zig");
const namespaces = @import("../match/namespaces.zig");
const query = @import("../query.zig");
const css_selector = @import("../selector.zig");
const Sheet = @import("../Sheet.zig");
const Radii = @import("Radii.zig");
const Resolver = @import("Resolver.zig");
const Style = @import("Style.zig");
const Interned = @import("interned.zig").Interned;
const anchors = @import("anchors.zig");
const line_snap = @import("line_snap.zig");
const LinearPoints = @import("../LinearPoints.zig");
const attributes = @import("attributes.zig");
const grid = @import("../../layout/grid.zig");
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const Tape = @import("../../Tape.zig");
const tokenizer = @import("../tokenizer.zig");
const tree = @import("../tree.zig");
const color_scheme = @import("../color_scheme.zig");
const hyphenation = @import("../hyphenation.zig");
const css_color = @import("../color.zig");
const logical = @import("../logical.zig");
const timelines = @import("../timelines.zig");
const css_values = @import("../values.zig");
const user_select = @import("../../selection/user_select.zig");
const Token = tokenizer.Token;
const Rules = @This();

/// The sheet. Its `source` is the window's copy of the text, followed by
/// what closes it when its end cut something off. Its `errors` are those
/// of the parse and of each declaration whose property or value zui cannot
/// read, in the sheet's order, and allocate nothing when there are none.
sheet: Sheet,
/// How long the program's own text is at the start of `sheet.source`.
/// What closes it and the looks of the window's components follow it.
written_len: usize = 0,
/// The first rule of the sheet that a look of a component brought. The
/// rules from it on are of the user agent origin, and those before it of
/// the author's. As many as the sheet has rules where it holds no look.
agent_start: u32 = 0,
index: Index,
/// For each entry of `index`, the ranks its declarations take, with their
/// order still to add.
ranks: []Ranks,
/// For each rule of the sheet, its applications: those of its own
/// declarations and of the `nested_declarations` rules inside it. Empty for
/// every rule that is no style rule.
runs: []const Sheet.Range,
applications: []const Application,
values: []const Style.Value,
/// The values in container query units, which an application whose
/// `value` has `scaled_value` set names by the bits below it.
scaled: []const query.Units.Scaled = &.{},
/// The rules with an application in container query units.
scaled_rules: std.bit_set.Dynamic = .{},
/// The values that need the element they apply to, which an application
/// whose `value` has `contextual_value` set names by the bits below it.
contextual: []const Contextual = &.{},
/// The rules with a contextual application whose value may need the size
/// of the window, which a resize restyles, and whether there is one.
viewport_rules: std.bit_set.Dynamic = .{},
has_viewport: bool = false,
/// The rules with a contextual application whose value may need the
/// element's color scheme or the desktop's accent, which a change of the
/// preferences restyles.
scheme_rules: std.bit_set.Dynamic = .{},
/// Whether a custom property's value holds a system color or
/// `light-dark()`, so that a `var()` may need the scheme.
has_scheme_customs: bool = false,
/// Whether a declaration sets `caret-color` or `accent-color`, which a
/// control reads when it shows itself (`isControlColor`).
has_control_colors: bool = false,
/// Whether a rule sets `color-scheme`.
has_color_scheme: bool = false,
/// Whether a value has a container query unit, or may take one from a
/// custom property, so that a container's new size restyles its element.
has_container_units: bool = false,
/// Whether a value measures the element's own font with `ex`, `cap`, `ch`,
/// `ic` or `lh`, or the root's with `rex`, `rcap`, `rch`, `ric` or `rlh`, so
/// that the cascade computes the element's font family and weight before its
/// other values.
has_font_metrics: bool = false,
/// Whether one of those is `ic` or `ric`, which measures "水", a character
/// that may open a face only to be measured.
has_water_unit: bool = false,
/// Whether the cascade may give a width or a height a value written as
/// `calc-size()`, `Style.Value.calc_size`: a declaration holds one, or
/// takes the parent's or one that waits for the element, so that the
/// cascade marks the size (`Style.markCalcSize`).
has_calc_size: bool = false,
/// Whether a rule sets `zoom`, by which the cascade then multiplies the
/// lengths of each element inside one (`cascade/zoom.zig`).
has_zoom: bool = false,
/// Whether a rule sets `filter` or `backdrop-filter`, which places what is
/// positioned inside its element (filter-effects-1 §5).
has_filters: bool = false,
/// Whether a rule sets `border-spacing` or `border-collapse`, which a table
/// inherits.
hands_table: bool = false,
/// Whether a rule sets `image-rendering` or `image-orientation`, which an
/// element that shows a picture inherits.
hands_look: bool = false,
/// Whether a rule sets `justify-items` with `legacy`, or may once its value is
/// known, which the elements inside inherit.
hands_legacy: bool = false,
/// Whether an element that sets what `hands_look` and `hands_legacy` name
/// restyles those inside it.
hands_inside: bool = false,
/// The `media()` and `supports()` tests of the `if()` functions of the
/// contextual values and the custom properties (css-values-5 §if), sorted
/// by where each is written, with whether each holds, which a
/// `values.Substitution` reads and `evaluateTests` keeps for the window.
tests: []css_values.Test = &.{},
/// For each of `tests`, the media query list of a `media()` test in
/// `test_nodes`, or `query.Node.none` for a `supports()` test, which the
/// sheet decides once.
test_queries: []u32 = &.{},
test_nodes: []query.Node = &.{},
/// The rules of `viewport_rules` and of `scheme_rules`, whose values a
/// change of the window's environment may change, which one bit for each
/// element tests, and whether there is one.
environment_rules: std.bit_set.Dynamic = .{},
has_environment: bool = false,
/// What the values inside the sheet's `@keyframes` rules need of the element
/// that runs them.
keyframe_needs: Needs = .empty,
/// What the declarations inside `@starting-style` need of an element.
starting_needs: Needs = .empty,
/// What the values of `content`, the counters and the times of motions measure
/// of an element, a `var()` in them with all it may bring.
measured: Needs = .empty,
/// The rules with an application that a record of the element holds, such
/// as a margin, a flex field or a containment, which a restyle of one
/// element writes only through a restyle of its view, and whether there is
/// one.
record_rules: std.bit_set.Dynamic = .{},
has_records: bool = false,
/// The rules inside `@starting-style`, and a `@starting-style` rule nested
/// in a style rule, whose declarations apply only to the style an
/// element's transitions start from.
starting_rules: std.bit_set.Dynamic = .{},
/// Whether a layer's image that a declaration sets may be a picture named
/// by `url()`, which a restyle then asks the window's store to load: one
/// that a value names, or any that waits for its element. Also set for a
/// sheet that sets a contour, a filter, a blend mode, `isolation`,
/// `clip-path`, an outline or `background-attachment`, for which the restyle
/// marks the view's tape by `Tape.markStepped`.
has_pictures: bool = false,
/// Whether a declaration sets a side or a size that follows the flow of
/// some element, which `Application.flow` marks, so that the cascade tracks
/// each element's flow and turns the side to it.
has_flow_relative: bool = false,
/// Whether an element may have a vertical writing mode: a rule gives one, or
/// a body did (`followModes`).
has_modes: bool = false,
/// Whether a rule sets the style of a border's side and not its width,
/// which is then `medium` where no other rule sets it.
has_widthless_borders: bool = false,
/// Whether a rule inherits the color of a border.
hands_border_color: bool = false,
/// Whether a rule sets the style of a border's side.
sets_border_style: bool = false,
/// Whether a rule sets a part of an outline other than its style.
sets_outline_parts: bool = false,
/// Whether the cascade does more for each element than offer and resolve
/// its declarations: a rule inside `@scope`, a flow-relative property, a
/// value that measures the element's font, a size that `calc-size()` may
/// write, a border's side whose width is left out, an inherited color of a
/// border, a line whose width snaps to device pixels or a `-webkit-box`, so
/// that a sheet with none of them takes a cascade with no test for each
/// (`Styles.cascade`).
has_rare_cascade: bool = false,
/// Whether the cascade of an element ends with one of the steps of
/// `Styles.settleComputed`.
settles: bool = false,
/// Whether a declaration sets a property or a value of
/// css-anchor-position-1, which `anchors.settle` computes.
has_anchors: bool = false,
/// Whether a scroll may move or restyle an element past those that the scroll
/// container holds.
follows_scroll: bool = false,
/// What widths the rules give borders, outlines and column rules.
line_widths: line_snap.Kind = .none,
/// The device pixels of a logical one, which `followScale` sets, or null
/// before the first restyle.
scale: ?f32 = null,
/// Whether such a width may lie between two device pixels at `scale`.
snaps_lines: bool = false,
/// Whether a declaration sets a `display` of `-webkit-box` or a clamp that
/// asks for one, which `Style.settleBox` computes.
has_legacy_box: bool = false,
/// Whether a declaration sets `top`, `right`, `bottom` or `left` to
/// `inherit`, so that a static element keeps its own for its children.
inherits_inset: bool = false,
/// Whether a rule may give an element what the element around it holds of a
/// property that CSS does not inherit, as `takesFromParent` says, so that a
/// restyle of one element alone goes on to those inside that take from it.
hands_down: bool = false,
/// Whether the restyle of a whole view goes on to those mounted in it, as
/// `hands_down` or `has_zoom` ask for.
hands_to_views: bool = false,
/// Whether an element that is restyled alone may ask for a restyle of what is
/// inside it, as `hands_down` or `Feature.starting_styles` do.
reaches_inside: bool = false,
/// The properties that hold a color which a rule may inherit so.
handed_colors: std.EnumSet(Style.Property) = .empty,
/// Whether a keyframe or a starting style may take what the element or the one
/// around it has, by a CSS-wide keyword, a `var()` or its color.
motions_take: bool = false,
/// Whether one may take an inherited value that no group hands down.
hands_through: bool = false,
/// Whether `hands_down` holds in a sheet with a value that reads the
/// element's color, or a custom property that may.
hands_own_color: bool = false,
/// Whether a declaration may set a negative `margin-top` or `margin-bottom`,
/// which `Tape.LayoutScratch.may_overlap` tells paint of.
may_overlap: bool = false,
/// Whether a declaration sets a `margin-trim`, which
/// `Tape.LayoutScratch.trims_margins` tells layout of.
trims_margins: bool = false,
/// Whether a rule whose subject requires a user action state sets a property
/// of `container_applications`, so that the elements it matches are contained
/// only in that state.
has_stated_containment: bool = false,
/// Whether a rule may set in a user action state what no look stands for: a
/// custom property, a property of `container_applications`, a picture in place
/// of its element, or how its element moves, for which `Styles` sets it.
may_state_unlooked: bool = false,
/// Whether a rule may change `color` in a user action state in a sheet
/// where a box may draw in the color of an element around it, which no look
/// of that element reaches.
states_ink: bool = false,
/// What `inkOf` found.
ink: Ink = .unknown,
/// Whether a declaration sets how an element stands or shows in 3D space.
has_transforms: bool = false,
/// Every property a declaration of the sheet sets. The cascade reads an
/// element's own `cursor` only when one sets it, and hands `text-align`
/// and `direction` down only when one sets either.
sets: std.EnumSet(Style.Property) = .empty,
/// The features of the sheet that need work in the loop over a view's
/// elements, which `featuresOf` finds once when the sheet is read. A sheet
/// with none restyles every view with the plain copy of that loop, which
/// has none of their work compiled in (`Styles.restyleView`).
features: std.EnumSet(Feature) = .empty,
/// The declarations that apply nothing, in the sheet's order.
skipped: []const Skipped,
/// For each rule of the sheet, the place of its layer in the layer order:
/// the larger, the later. Declarations in no layer take the largest.
layers: []u32,
/// The keys that rank the entries of a sheet of more layers than
/// `Rank.layer` has places for, and nothing for any other sheet.
wide: Wide = .{},
/// The layers and every rule that names one, which `placeLayers` places
/// them again from.
layer_order: LayerOrder = .{},
/// The bits of the gates around the rules that style a pseudo-element of
/// `match.Typographic`, which no element has among its entries.
typographic_reach: u64 = 0,
/// The chains of the gates around the `@position-try` rules.
position_try_reach: u64 = 0,
/// The sheet of one class for each declaration, and its classes, which the
/// grid's lists and names in `values` point into.
one_class: ?OneClass = null,
/// Whether a motion gave an element a list, which ends with the restyle, so
/// that what restyles compose is copied.
has_moved_lists: bool = false,
/// The element whose decoration a motion gave a length last, by its place in
/// its tape, which keeps what each frame gives it apart from the decorations
/// that elements share.
moving_lines: u32 = Tape.Decor.none,
/// The grid templates that restyles composed.
templates: Interned(grid.Template) = .{},
/// The names of the lines of grids that a motion gave an item.
line_names: std.hash_map.String(void) = .empty,
/// The shapes of floats that restyles composed.
float_shapes: Interned(style.FloatShape) = .{},
/// The lines in the gaps of containers that restyles composed.
gap_rules: Interned(style.gap_rules.Rules) = .{},
/// The motion paths that restyles composed.
offsets: Interned(style.Offset) = .{},
/// The background layers and masks that styles composed from their
/// longhands, each once, kept until a sweep of `moving` finds that no
/// element paints them.
painted: std.ArrayList(MovingLayers.List) = .empty,
/// The groups of images that styles composed, each once, whose masks are
/// lists of `painted` and `moving`, and which are kept as long.
images: std.ArrayList(Images) = .empty,
/// The rooms of groups that a sweep freed, which the next ones take.
spare_images: std.ArrayList(std.heap.ArenaAllocator.State) = .empty,
/// The radii of the corners that are more than one length, which a corner
/// of `Style.radius` names by a number below zero (`internRadius`).
corner_radii: Radii = .{},
/// The layers of elements whose layers change after the first ones they
/// painted, each element's in a pair of lists of its own.
moving: MovingLayers = .{},
/// The `@media` and `@container` rules, and the innermost of them around
/// each rule.
gates: query.Gates = .{},
/// What the declarations of `container-type`, `container-name`,
/// `container`, `contain`, `content-visibility` and `margin-trim` in rules
/// that apply say, and for each rule of the sheet, its own, as `runs` holds
/// its applications.
container_applications: []const ContainerApplication = &.{},
container_runs: []const Sheet.Range = &.{},
/// The custom properties the rules that apply declare, which a `style()`
/// query reads, and for each rule of the sheet, its own.
custom_applications: []const CustomApplication = &.{},
custom_runs: []const Sheet.Range = &.{},
/// `runs` and `custom_runs` for the style that an element's transitions start
/// from, to which the rules inside `@starting-style` apply as well. Empty in a
/// sheet with no such rule.
starting_runs: []const Sheet.Range = &.{},
starting_custom_runs: []const Sheet.Range = &.{},

/// The runs that `enterStarting` took out.
pub const Outside = struct { runs: []const Sheet.Range, custom_runs: []const Sheet.Range };

/// Has the rules inside `@starting-style` apply as well, but to no element around
/// the one that starts (css-transitions-2 §defining-before-change-style), until
/// `leaveStarting`.
pub fn enterStarting(rules: *Rules) Outside {
    defer {
        rules.runs = rules.starting_runs;
        rules.custom_runs = rules.starting_custom_runs;
    }
    return .{ .runs = rules.runs, .custom_runs = rules.custom_runs };
}

pub fn leaveStarting(rules: *Rules, outside: Outside) void {
    rules.runs = outside.runs;
    rules.custom_runs = outside.custom_runs;
}

/// Whether the rule of entry `entry` applies to the style that an element starts
/// from alone, and that one is computed now.
pub fn isStartingAlone(rules: *const Rules, entry: u32) bool {
    return rules.runs.ptr == rules.starting_runs.ptr and rules.starting_rules.isSet(rules.index.entries[entry].rule);
}

/// What one declaration of a custom property says, in the sheet's tokens.
pub const CustomApplication = struct {
    /// The token of its name in the first of the applications that declare
    /// it, so that two of one name hold one number.
    name: u32,
    /// The tokens of its value.
    value: Sheet.Range,
    is_important: bool,
    /// Its declaration's index in the sheet.
    order: u22,
};

/// What one declaration of `container-type`, `container-name`,
/// `container`, `contain`, `content-visibility` or `margin-trim` says.
pub const ContainerApplication = struct {
    is_important: bool,
    /// Its declaration's index in the sheet.
    order: u22,
    /// Whether it sets the type, the names, or both, as the shorthand does,
    /// or what `contain`, `content-visibility` or `margin-trim` does.
    sets_kind: bool,
    sets_names: bool,
    sets_contain: bool = false,
    sets_visibility: bool = false,
    sets_trim: bool = false,
    value: query.Container,
    contain: Tape.RareLayout.Contain = .none,
};

/// The sheet that `css.compile` read the values from, whose `source` is
/// its text, which this owns, and what it compiled.
pub const OneClass = struct {
    sheet: Sheet,
    compiled: classes.Compiled,

    /// Frees the lists of the sheet one by one, as `std.zig.Ast.deinit` does.
    /// The strict parse lists no error, so `errors` holds nothing to free.
    /// A call of `Sheet.deinit` here changed how LLVM inlined the restyle and
    /// cost the benchmark's sheet scenes 0.1% more.
    pub fn deinit(one: *OneClass, gpa: Allocator) void {
        one.compiled.deinit(gpa);
        gpa.free(one.sheet.tokens);
        gpa.free(one.sheet.rules);
        gpa.free(one.sheet.declarations);
        gpa.free(one.sheet.selectors);
        gpa.free(one.sheet.source);
        one.* = undefined;
    }
};

/// Where a declaration enters the cascade. The larger wins.
pub const Rank = bitpack struct(u64) {
    /// Its declaration's index in the sheet.
    order: u22 = 0,
    /// For a declaration of a rule inside `@scope`, how near the scoping
    /// root stands, larger for nearer, which the cascade sorts by after
    /// specificity (css-cascade-6 §cascade-proximity). 0 for any other,
    /// whose proximity is infinite. A matched element gives it with `near`.
    proximity: u6 = 0,
    /// The specificity of the selector that matched, eight bits for each
    /// of its three parts, each held at 255 at most. In a sheet of more
    /// layers than `layer` has places for, the low bits of the place of
    /// its key among the sheet's, as `Wide` says.
    specificity: u24 = 0,
    /// For a normal declaration, its layer's place in the layer order. For
    /// an important one, the inverse of that place. In a sheet of more
    /// layers than it has places for, the high bits of the place of its
    /// key among the sheet's, as `Wide` says.
    layer: u10 = 0,
    band: Band = .agent,

    /// The origin and importance, and the element-attached declarations
    /// between them, as §cascade-sort orders them.
    pub const Band = enum(u2) {
        /// zui's defaults, and over them the declarations of the looks
        /// of the window's components (`Look`), normal and important.
        agent,
        /// Normal declarations of the sheet.
        author,
        /// The fields an element sets itself.
        attached,
        /// Important declarations of the sheet.
        important,
    };

    /// The rank of the fields an element sets itself.
    pub const attached: Rank = .{ .band = .attached };
    /// The rank that no declaration is above.
    pub const highest: Rank = @bitCast(@as(u64, std.math.maxInt(u64)));

    /// The lowest rank of a normal declaration in the layer at `layer`, in
    /// a sheet whose layers all have places in the field `layer`.
    /// `Rules.layerStart` gives it for any sheet.
    pub fn layerStart(layer: u32) Rank {
        return .{ .band = .author, .layer = placeOf(layer) };
    }

    /// The field `layer` that the layer at place `layer` takes.
    pub fn placeOf(layer: u32) u10 {
        return @intCast(@min(layer, std.math.maxInt(u10)));
    }

    /// The field `layer` of an important declaration of the layer at place
    /// `layer`.
    pub fn importantPlaceOf(layer: u32) u10 {
        return std.math.maxInt(u10) - placeOf(layer);
    }

    /// Where the key of a rank of a wide sheet stands among the sheet's
    /// keys, which its fields `layer` and `specificity` hold together.
    fn keyAt(rank: Rank) usize {
        return (@as(usize, rank.layer) << 24) | rank.specificity;
    }

    /// Writes `at`, where the rank's key stands among the keys of a wide
    /// sheet, into its fields `layer` and `specificity`.
    fn setKeyAt(rank: *Rank, at: usize) void {
        rank.layer = @intCast(at >> 24);
        rank.specificity = @truncate(at);
    }

    pub fn isBelow(rank: Rank, other: Rank) bool {
        return @backingInt(rank) < @backingInt(other);
    }

    /// The normal declaration's layer, for a rank of either importance, in
    /// a sheet whose layers all have places in the field `layer`.
    /// `Rules.layerOf` gives it for any sheet.
    pub fn normalLayer(rank: Rank) u32 {
        return switch (rank.band) {
            .important => std.math.maxInt(u10) - rank.layer,
            else => rank.layer,
        };
    }
};

/// The keys that rank the entries of a sheet of more layers than
/// `Rank.layer` has places for. A key is `place << 24 | specificity`, and
/// a rank's `layer` and `specificity` together hold where its key stands
/// among the sheet's sorted keys, so that ranks still compare as one
/// integer. Placing the layers again allocates nothing.
pub const Wide = struct {
    /// The specificity of each entry, as `packSpecificity` packs it.
    specificities: []u24 = &.{},
    /// Room for the key of each entry's normal declarations, which holds
    /// the distinct keys, sorted, in its first `normal_len`.
    normal: []u64 = &.{},
    normal_len: u32 = 0,
    /// The same for important declarations, whose places count down from
    /// `std.math.maxInt(u32)`, as the layers of important declarations
    /// rank inverted.
    important: []u64 = &.{},
    important_len: u32 = 0,

    /// How many layers a sheet has, the implicit outermost one among them,
    /// past which the field `layer` of a rank has no place for each.
    pub const narrow_limit = std.math.maxInt(u10) + 1;

    pub fn deinit(wide: *Wide, gpa: Allocator) void {
        gpa.free(wide.specificities);
        gpa.free(wide.normal);
        gpa.free(wide.important);
        wide.* = undefined;
    }

    fn isActive(wide: *const Wide) bool {
        return wide.specificities.len != 0;
    }

    fn keyOf(place: u32, specificity: u24) u64 {
        return (@as(u64, place) << 24) | specificity;
    }

    fn orderKey(key: u64, item: u64) std.math.Order {
        return std.math.order(key, item);
    }

    /// Sorts `keys` and keeps each key once at its start. Returns how many
    /// it keeps.
    fn sortKeys(keys: []u64) u32 {
        std.sort.pdq(u64, keys, {}, std.sort.asc(u64));
        var len: usize = 0;
        for (keys) |key| {
            if (len != 0 and keys[len - 1] == key) continue;
            keys[len] = key;
            len += 1;
        }
        return @intCast(len);
    }

    /// Where `key` stands among the first `len` of `keys`.
    fn find(keys: []const u64, len: u32, key: u64) usize {
        return std.sort.lowerBound(u64, keys[0..len], key, orderKey);
    }
};

/// Writes into the ranks of each entry the place of its rule's layer in
/// `layers`, into the field `layer` where every layer has a place there,
/// and as `Wide` says where not.
fn rankLayers(wide: *Wide, entries: []const Index.Entry, layers: []const u32, ranks: []Ranks) void {
    if (!wide.isActive()) {
        for (entries, ranks) |entry, *slot| {
            slot.normal.layer = Rank.placeOf(layers[entry.rule]);
            slot.important.layer = Rank.importantPlaceOf(layers[entry.rule]);
        }
        return;
    }
    for (entries, wide.specificities, wide.normal, wide.important) |entry, specificity, *normal, *important| {
        normal.* = Wide.keyOf(layers[entry.rule], specificity);
        important.* = Wide.keyOf(std.math.maxInt(u32) - layers[entry.rule], specificity);
    }
    wide.normal_len = Wide.sortKeys(wide.normal);
    wide.important_len = Wide.sortKeys(wide.important);
    for (entries, wide.specificities, ranks) |entry, specificity, *slot| {
        const place = layers[entry.rule];
        slot.normal.setKeyAt(Wide.find(wide.normal, wide.normal_len, Wide.keyOf(place, specificity)));
        slot.important.setKeyAt(Wide.find(wide.important, wide.important_len, Wide.keyOf(std.math.maxInt(u32) - place, specificity)));
    }
}

/// Puts the ranks of the entries from `agent_start` on, which the looks of
/// components brought, in the band of the user agent origin, after
/// `rankLayers` gave them their layers. An important declaration of a look
/// ranks with its normal ones, since no band stands over the important
/// ones of the program's sheet.
fn rankLooks(entries: []const Index.Entry, agent_start: u32, ranks: []Ranks) void {
    @branchHint(.cold);
    for (entries, ranks) |entry, *slot| {
        if (entry.rule < agent_start or entry.selector == Index.none) continue;
        slot.normal.band = .agent;
        slot.important = slot.normal;
    }
}

/// The place of the layer of a declaration of rank `rank`, of either
/// importance, in the layer order: the larger, the later.
pub fn layerOf(rules: *const Rules, rank: Rank) u32 {
    if (!rules.wide.isActive()) return rank.normalLayer();
    return switch (rank.band) {
        .agent, .author => @intCast(rules.wide.normal[rank.keyAt()] >> 24),
        .important => std.math.maxInt(u32) - @as(u32, @intCast(rules.wide.important[rank.keyAt()] >> 24)),
        .attached => 0,
    };
}

/// The lowest rank of a normal declaration in the layer at place `layer`.
/// `revert-layer` rolls back to what ranks below it.
pub fn layerStart(rules: *const Rules, layer: u32) Rank {
    if (!rules.wide.isActive()) return .layerStart(layer);
    var rank: Rank = .{ .band = .author };
    rank.setKeyAt(Wide.find(rules.wide.normal, rules.wide.normal_len, Wide.keyOf(layer, 0)));
    return rank;
}

/// The ranks of the declarations of one entry, by importance.
pub const Ranks = struct {
    normal: Rank,
    important: Rank,

    /// The ranks of a scoped entry whose scoping root stands `steps` steps
    /// up the tree from the element it matched. A root further than the
    /// field holds is as near as the furthest it holds, and nearer than no
    /// scope.
    pub fn near(ranks: Ranks, steps: u32) Ranks {
        const proximity: u6 = @intCast(std.math.maxInt(u6) - @min(steps, std.math.maxInt(u6) - 1));
        var result = ranks;
        result.normal.proximity = proximity;
        result.important.proximity = proximity;
        return result;
    }

    /// The rank of `application` when this entry matches.
    pub fn of(ranks: Ranks, application: Application) Rank {
        var rank = if (application.is_important) ranks.important else ranks.normal;
        rank.order = application.order;
        return rank;
    }
};

/// The bit of an application's `value` that says it names one of
/// `scaled`.
pub const scaled_value: u32 = 1 << 31;

/// The bit of an application's `value` that says it names one of
/// `contextual`.
pub const contextual_value: u32 = 1 << 30;

/// A declaration's value for one property that needs what only the element
/// knows at computed-value time: its font, the root's font, the window's
/// size, its color for `currentcolor`, or its custom properties for
/// `var()` (css-values-4 §font-relative-lengths, css-variables-1
/// §using-variables).
pub const Contextual = struct {
    /// Its declaration's index in the sheet.
    declaration: u32,
    /// The property of the declaration's that it sets.
    property: Style.Property,
    needs: Needs,
    /// Whether the declaration's property is a shorthand, which gives the
    /// property its initial value where its value names none of it.
    is_shorthand: bool = false,
    /// Whether it is read as in a flow in which each axis of the screen
    /// starts at its far side (`Application.Follows.axis`).
    is_far: bool = false,
};

/// What a contextual value needs to be computed.
pub const Need = enum {
    /// The element's used color scheme and the palette of the system
    /// colors, for a system color and `light-dark()`.
    scheme,
    /// The metrics of the element's font, or for `font-size`, its parent's.
    font,
    /// Those of its parent's font, for a length in another property that
    /// affects the font (css-values-4 §font-affecting-property), beside `font`.
    font_around,
    /// The metrics of the root's font.
    root,
    /// What a font's size and line height do not tell of it: its x-height,
    /// the height of its capitals and the advances of its "0" and its "水",
    /// for `ex`, `cap`, `ch` and `ic` and their kin of the root, which also
    /// need `font` or `root`.
    glyph_metrics,
    /// The size of the window.
    viewport,
    /// The element's color, or for `color`, its parent's.
    color,
    /// The element's custom properties.
    customs,
    /// The attributes the element declares, for `attr()`, which goes with
    /// `customs`.
    attributes,
    /// The sizes of the element's query containers, for `cqw` and its kin
    /// in a value that `query.Units.Scaled` cannot blend.
    container,
    /// The element's place among its siblings, for `sibling-index()` and
    /// `sibling-count()`.
    siblings,
    /// What the element and its parent computed, for a CSS-wide keyword in a
    /// keyframe.
    defaults,
};

pub const Needs = std.EnumSet(Need);

/// What tells apart two elements of the same rules and the same parent.
const needs_of_one: Needs = .initMany(&.{ .attributes, .siblings });

/// Whether `property`, which is not `font-size`, affects the font of its element
/// by a number.
fn affectsFont(property: Style.Property) bool {
    return switch (property) {
        .font_weight, .font_style, .font_stretch, .font_size_adjust, .font_feature_settings, .font_variation_settings => true,
        else => false,
    };
}

/// What the value `tokens` of `property` needs of the element: each unit
/// that resolves at restyle, `currentcolor`, a percentage that a font size
/// resolves, a system color, `light-dark()`, `var()`, `if()`, `env()` and
/// `attr()`, and the window that a `media()` test of `if()` reads. A shadow,
/// an outline or a line in a gap that names no color takes the element's.
pub fn needsOf(tokens: []const Token, source: []const u8, property: Style.Property) Needs {
    // `column-gap: normal` and `fit-tolerance: normal` are the font size of
    // the container.
    var needs: Needs = if (takesOwnColor(property)) .initOne(.color) else if (property == .column_em or property == .lanes_em) .initOne(.font) else .empty;
    for (tokens, 0..) |token, i| {
        const raw = token.loc.slice(source);
        switch (token.tag) {
            .dimension => {
                const unit = css_values.Unit.parse(tokenizer.unit(raw)) orelse continue;
                if (query.Units.Basis.of(unit) != null) needs.insert(.container);
                if (unit.stage() != .restyle) continue;
                needs.insert(switch (unit) {
                    .rem, .rex, .rcap, .rch, .ric, .rlh => .root,
                    .em, .ex, .cap, .ch, .ic, .lh => .font,
                    else => .viewport,
                });
                if (needs.contains(.font) and affectsFont(property)) needs.insert(.font_around);
                switch (unit) {
                    .ex, .cap, .ch, .ic, .rex, .rcap, .rch, .ric => needs.insert(.glyph_metrics),
                    else => {},
                }
            },
            .percentage => if (property == .font_size or property == .line_height or property == .vertical_align or property == .baseline_shift) needs.insert(.font),
            .ident => if (tokenizer.eqlKeyword(raw, "currentcolor")) {
                needs.insert(.color);
            } else if (property == .font_size and (tokenizer.eqlKeyword(raw, "smaller") or tokenizer.eqlKeyword(raw, "larger"))) {
                needs.insert(.font);
            } else if (property == .font_weight and (tokenizer.eqlKeyword(raw, "bolder") or tokenizer.eqlKeyword(raw, "lighter"))) {
                needs.insert(.font);
            } else if (property == .font_size_adjust and tokenizer.eqlKeyword(raw, "from-font")) {
                needs.setUnion(.initMany(&.{ .font, .glyph_metrics }));
            } else if (systemColorOf(property, raw) != null) {
                needs.insert(.scheme);
            },
            .function => switch (functionOf(raw) orelse continue) {
                .substitution => needs.insert(.customs),
                .attribute => needs.setUnion(.initMany(&.{ .customs, .attributes })),
                .scheme => needs.insert(.scheme),
                .siblings => needs.insert(.siblings),
                // A `media()` test of `if()` reads the window's size and
                // the user's preferences.
                .window => needs.setUnion(.initMany(&.{ .viewport, .scheme })),
                .shadow => if (isShadowUncolored(tokens[i + 1 ..], source)) needs.insert(.color),
            },
            else => {},
        }
    }
    return needs;
}

/// Whether each `var()`, `attr()` and `env()` of `tokens` has a first
/// argument, and a second one that reads, without which the value is invalid
/// when it is parsed.
/// What they name shows only once they are substituted (css-values-5
/// §arbitrary-substitution).
pub fn areSubstitutionsWhole(tokens: []const Token, source: []const u8) bool {
    for (tokens, 1..) |token, next| {
        if (token.tag != .function) continue;
        // Fast path. Most name a property and nothing else.
        if (tokens.len - next >= 2 and tokens[next].tag == .ident and tokens[next + 1].tag == .r_paren) continue;
        const raw = token.loc.slice(source);
        if (!css_values.takesFallback(raw)) continue;
        const arguments = argumentsOf(tokens[next..]);
        const comma = css_values.atTop(arguments, .comma) orelse arguments.len;
        const first = css_values.freeForm(arguments[0..comma]) orelse return false;
        if (first.len == 0 or css_values.freeForm(arguments[@min(comma + 1, arguments.len)..]) == null) return false;
    }
    return true;
}

/// The arguments of the function whose first one `tokens` starts with.
fn argumentsOf(tokens: []const Token) []const Token {
    var depth: u32 = 0;
    return for (tokens, 0..) |token, i| switch (token.tag) {
        .function, .l_paren => depth += 1,
        .r_paren => {
            if (depth == 0) break tokens[0..i];
            depth -= 1;
        },
        else => {},
    } else tokens;
}

/// Has `rules.handed_colors` hold `property` where it holds a color.
fn handColor(rules: *Rules, property: Style.Property) void {
    switch (property) {
        .color, .background, .backgrounds, .gradient, .shadow, .more_shadows, .outline_color, .border_color => rules.handed_colors.insert(property),
        // A look sets the color of the four sides at once.
        .border_top_color, .border_right_color, .border_bottom_color, .border_left_color => rules.handed_colors.setUnion(.initMany(&.{ property, .border_color })),
        else => {},
    }
}

/// What the values of the keyframe `rule` need of the element that runs it.
/// A keyframe holds a text shadow in `currentcolor` as it is, and
/// `CustomMotions` computes the custom properties.
pub fn needsOfKeyframe(sheet: *const Sheet, rule: Sheet.Rule) Needs {
    var all: Needs = .empty;
    for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| {
        if (!d.important) all.setUnion(needsOfMoved(sheet, d));
    }
    return all;
}

/// What the value of `d`, a declaration of a keyframe or of a starting style,
/// needs of the element.
pub fn needsOfMoved(sheet: *const Sheet, d: Sheet.Declaration) Needs {
    if (d.property == .custom) return .empty;
    const tokens = sheet.tokens[d.value.start..d.value.end];
    var needs = needsOf(tokens, sheet.source, .background);
    const name = sheet.propertyName(d);
    if (std.ascii.eqlIgnoreCase(name, "text-shadow")) needs.remove(.color);
    const is_shadow = std.ascii.eqlIgnoreCase(name, "box-shadow");
    const takes_ink = is_shadow or for ([_][]const u8{ "border", "outline", "outline-color" }) |inked| {
        if (std.ascii.eqlIgnoreCase(name, inked)) break true;
    } else false;
    if (takes_ink and isUncolored(tokens, sheet.source, is_shadow)) needs.insert(.color);
    for (tokens) |token| {
        if (token.tag == .ident and Style.Value.keyword(token.loc.slice(sheet.source)) != null) needs.insert(.defaults);
    }
    return needs;
}

/// Whether the `drop-shadow()` whose arguments `tokens` starts with names no
/// color. Out of line, since `needsOf` reads every value and few have one.
noinline fn isShadowUncolored(tokens: []const Token, source: []const u8) bool {
    return isUncolored(css_values.trimmed(argumentsOf(tokens)), source, false);
}

/// Whether an item of the list `tokens` names no color. `none` is no item of
/// a list of shadows, which `is_shadow` says it is.
fn isUncolored(tokens: []const Token, source: []const u8, is_shadow: bool) bool {
    var is_colored = true;
    var depth: u32 = 0;
    for (tokens, 0..) |token, i| {
        switch (token.tag) {
            .whitespace => continue,
            .r_paren => depth -|= 1,
            .comma => if (depth == 0) {
                if (!is_colored) return true;
                is_colored = false;
                continue;
            },
            else => {},
        }
        if (depth == 0) {
            if (i == 0) is_colored = false;
            var reader: css_values.Reader = .{ .tokens = tokens[i..], .source = source };
            if (css_color.parse(&reader, .{}) != null or (is_shadow and tokenizer.eqlKeyword(token.loc.slice(source), "none"))) is_colored = true;
        }
        if (token.tag == .function or token.tag == .l_paren) depth += 1;
    }
    return !is_colored;
}

/// Whether a value of `property` that names no color is drawn in the
/// element's own color.
pub fn takesOwnColor(property: Style.Property) bool {
    return switch (property) {
        .shadow, .more_shadows, .outline_color, .gap_ink => true,
        else => false,
    };
}

/// The system color that the keyword `raw` names in a value of
/// `property`, or null. A font's properties take no color, so that a
/// family such as `Menu` stays a family and `font: menu` a system font.
pub fn systemColorOf(property: Style.Property, raw: []const u8) ?css_color.SystemColor {
    @setEvalBranchQuota(10_000);
    const is_font = switch (property) {
        .line_height => true,
        inline else => |tag| comptime std.mem.startsWith(u8, @tagName(tag), "font_"),
    };
    return if (is_font) null else css_color.systemColor(raw);
}

/// What a function that `needsOf` knows needs of the element.
const Function = enum { substitution, attribute, scheme, window, siblings, shadow };

const functions = std.StaticStringMapWithEql(Function, std.static_string_map.eqlAsciiIgnoreCase).initComptime(.{
    .{ "var", .substitution },       .{ "if", .substitution },        .{ "attr", .attribute },     .{ "light-dark", .scheme }, .{ "media", .window },
    .{ "sibling-index", .siblings }, .{ "sibling-count", .siblings }, .{ "drop-shadow", .shadow }, .{ "env", .substitution },
});

/// Which count of the element's siblings the function token `raw` opens
/// (css-values-5 §tree-counting), or null for another function.
pub fn siblingCounter(raw: []const u8) ?enum { index, count } {
    if (functionOf(raw) != .siblings) return null;
    return if (tokenizer.eqlKeyword(raw[0 .. raw.len - 1], "sibling-index")) .index else .count;
}

/// What the function token `raw`, its name and `(`, needs, or null for a
/// function that needs nothing of its own. A name with an escape is
/// decoded, which few are, so most cost one lookup.
fn functionOf(raw: []const u8) ?Function {
    const name = raw[0 .. raw.len - 1];
    if (std.mem.findScalar(u8, name, '\\') == null) return functions.get(name);
    for (functions.keys(), functions.values()) |key, function| {
        if (tokenizer.eqlKeyword(name, key)) return function;
    }
    return null;
}

/// What one declaration says of one property.
pub const Application = struct {
    property: Style.Property,
    is_important: bool,
    /// Its declaration's index in the sheet, held below 2^22.
    order: u22,
    /// Its value in `values`.
    value: u32,
    /// How it follows the element's flow (`css.logical`).
    flow: Follows = .none,

    pub const Follows = enum(u3) {
        /// It names a property whatever the flow.
        none,
        /// It names the side or the corner that a flow-relative property
        /// names in the initial flow, and another (`Style.flowed`) where
        /// the element's direction or writing mode is another.
        direction,
        /// It names a block side or a size as `direction` does, which the
        /// writing mode alone says.
        mode,
        /// It is the `inline-start` or `inline-end` of `float` or `clear`,
        /// whose value names the side under `ltr`, and the value after it
        /// in `values` the side where the direction the element inherits
        /// is `rtl`. Both are sides of a line in every writing mode
        /// (css-writing-modes-4 §7.5).
        value,
        /// It is a contextual value that names where an axis of the screen
        /// starts or ends, read as in the initial flow, and the contextual
        /// value after it is the same read as `Contextual.is_far`.
        axis,
    };

    /// The property and the value it applies to an element whose flow is
    /// `own` and whose containing block's is `outer`.
    pub fn flowing(application: Application, own: logical.Flow, outer: logical.Flow) struct { Style.Property, u32 } {
        return switch (application.flow) {
            .none => .{ application.property, application.value },
            .direction, .mode => .{ Style.flowed(application.property, own), application.value },
            .value => .{ application.property, if (outer.is_rtl) application.value + 1 else application.value },
            .axis => .{ application.property, application.value + @intFromBool(if (application.property == .background_position_x) own.startsFar(.x) else own.startsFar(.y)) },
        };
    }
};

/// A declaration that applies nothing.
pub const Skipped = struct {
    /// Its index in `Sheet.declarations`.
    declaration: u32,
    reason: Reason,

    pub const Reason = enum {
        /// zui maps no field from the property.
        property,
        /// zui maps the property, but not this value of it.
        value,
        /// The value needs what only an element knows, such as its font
        /// size for `em`, or a custom property that another rule sets.
        context,
        /// A custom property, which only a `var()` of a `:root` rule's
        /// reads, and a `style()` query, from `custom_applications`, or
        /// `color-scheme`, which goes with them (`isColorScheme`).
        custom,
        /// Its rule is inside a false `@supports`, a `@scope` whose prelude does
        /// not parse, or a group rule zui applies nothing of, such as `@page`.
        condition,
        /// Its rule is inside `@starting-style`, whose declarations apply
        /// only to the style an element's transitions start from, which
        /// `Motions` reads.
        starting,
    };
};

/// Parses `source`, files its rules and reads its declarations into
/// `rules`, which must stay where it is until `deinit`. Keeps a copy of
/// `source`. Only memory fails it: what holds an error is dropped, as CSS
/// Syntax Level 3 recovers, and `diagnostics` is given the sheet's errors
/// and the source they point into, which live as long as `rules`.
pub fn init(rules: *Rules, gpa: Allocator, source: []const u8, diagnostics: ?*Diagnostics) Allocator.Error!void {
    return rules.initWith(gpa, source, &.{}, diagnostics);
}

/// `init` for a window whose components gave it `looks`: reads the text of
/// each look after `source` as one sheet, whose rules from the first look
/// on are of the user agent origin (css-cascade-5 §cascading-origins). No
/// token, rule or declaration of `source` moves.
pub fn initWith(rules: *Rules, gpa: Allocator, source: []const u8, looks: []const *const Look, diagnostics: ?*Diagnostics) Allocator.Error!void {
    var copy = try gpa.dupeSentinel(u8, source, 0);
    errdefer gpa.free(copy);
    var agent_offset: usize = std.math.maxInt(usize);
    var is_closed = false;
    if (looks.len != 0) agent_offset = try appendLooks(gpa, &copy, looks, &is_closed);
    var sheet = try Sheet.parseRecovering(gpa, copy);
    errdefer sheet.deinit(gpa);
    if (is_closed) {
        try keepWrittenErrors(gpa, source, &sheet);
    } else if (sheet.isCutOff()) try close(gpa, &copy, &sheet);
    rules.* = .{
        .sheet = sheet,
        .written_len = source.len,
        .agent_start = firstRuleFrom(&sheet, agent_offset),
        .index = undefined,
        .ranks = &.{},
        .runs = &.{},
        .applications = &.{},
        .values = &.{},
        .skipped = &.{},
        .layers = &.{},
    };
    const scopes = try scope.parse(gpa, &rules.sheet);
    rules.index = Index.initScoped(gpa, &rules.sheet, scopes) catch |err| {
        gpa.free(scopes);
        return err;
    };
    errdefer rules.index.deinit(gpa);

    var builder: Builder = .{ .gpa = gpa, .sheet = &rules.sheet, .index = &rules.index, .agent_start = rules.agent_start, .gates = .{ .gpa = gpa } };
    defer builder.deinitScratch();
    errdefer builder.deinitOutput();
    try builder.findContexts();
    try builder.rankEntries();
    try builder.readValues();
    rules.gates = try builder.gates.finish(builder.of_rule);
    builder.of_rule = &.{};
    errdefer rules.gates.deinit(gpa);
    for (rules.index.typographic.filings) |filing| rules.typographic_reach |= rules.gates.chainOf(rules.index.entries[filing.entry].rule);
    for (rules.index.positionTries()) |entry| rules.position_try_reach |= rules.gates.chainOf(entry.rule);
    rules.one_class = builder.one_class;
    rules.ranks = builder.ranks;
    rules.layers = builder.layers;
    rules.wide = builder.wide;
    rules.layer_order = builder.layer_order;
    rules.runs = builder.runs;
    rules.container_runs = builder.container_runs;
    rules.custom_runs = builder.custom_runs;
    rules.starting_runs = builder.starting_runs;
    rules.starting_custom_runs = builder.starting_custom_runs;
    rules.applications = try builder.applications.toOwnedSlice(gpa);
    errdefer gpa.free(rules.applications);
    const values = try builder.values.toOwnedSlice(gpa);
    rules.values = values;
    errdefer gpa.free(rules.values);
    const scaled = try builder.scaled.toOwnedSlice(gpa);
    errdefer gpa.free(scaled);
    // A `min()` or `max()` stands before its arguments.
    for (scaled, 0..) |*value, at| {
        if (value.choice) |*choice| choice.args = scaled[at + 1 ..][0..choice.count];
    }
    rules.scaled = scaled;
    rules.scaled_rules = builder.scaled_rules;
    builder.scaled_rules = .{};
    errdefer rules.scaled_rules.deinit(gpa);
    rules.contextual = try builder.contextual.toOwnedSlice(gpa);
    errdefer gpa.free(rules.contextual);
    rules.viewport_rules = builder.viewport_rules;
    rules.has_viewport = builder.viewport_rules.count() != 0;
    builder.viewport_rules = .{};
    errdefer rules.viewport_rules.deinit(gpa);
    rules.scheme_rules = builder.scheme_rules;
    rules.has_scheme_customs = builder.has_scheme_customs;
    rules.has_container_units = builder.has_container_units;
    rules.has_control_colors = builder.has_control_colors;
    rules.has_color_scheme = builder.has_color_scheme;
    rules.keyframe_needs = builder.keyframe_needs;
    rules.starting_needs = builder.starting_needs;
    rules.measured = builder.measured;
    builder.scheme_rules = .{};
    errdefer rules.scheme_rules.deinit(gpa);
    rules.environment_rules = try rules.viewport_rules.clone(gpa);
    errdefer rules.environment_rules.deinit(gpa);
    rules.environment_rules.setUnion(rules.scheme_rules);
    rules.has_environment = rules.environment_rules.count() != 0;
    rules.record_rules = builder.record_rules;
    builder.record_rules = .{};
    errdefer rules.record_rules.deinit(gpa);
    rules.has_records = rules.record_rules.count() != 0;
    rules.starting_rules = builder.starting;
    builder.starting = .{};
    errdefer rules.starting_rules.deinit(gpa);
    rules.container_applications = try builder.containers.toOwnedSlice(gpa);
    errdefer gpa.free(rules.container_applications);
    try shareNames(gpa, &rules.sheet, builder.customs.items);
    rules.custom_applications = try builder.customs.toOwnedSlice(gpa);
    errdefer gpa.free(rules.custom_applications);
    try listErrors(gpa, &rules.sheet, builder.skipped.items);
    // An error after this frees the sheet by this copy of it.
    sheet.errors = rules.sheet.errors;
    if (diagnostics) |d| d.* = rules.sheet.diagnose();
    rules.skipped = try builder.skipped.toOwnedSlice(gpa);
    rules.corner_radii = builder.corner_radii;
    builder.corner_radii = .{};
    rules.corner_radii.keepDeclared();
    for (rules.applications) |application| rules.sets.insert(application.property);
    rules.sets.setUnion(builder.framed_flips);
    rules.has_pictures = rules.setsContour() or rules.sets.contains(.blend) or rules.sets.contains(.isolation) or rules.sets.contains(.clip_path) or rules.sets.contains(.filter) or rules.sets.contains(.backdrop_filter) or rules.sets.contains(.background_attachment) or rules.sets.contains(.outline_style) or hasPictures(rules.values, rules.contextual);
    if (rules.sets.contains(.line_clamp)) markImportantClamps(rules.applications, values);
    rules.has_modes = setsVertical(rules);
    rules.has_flow_relative = noteFlow(rules);
    const font_units = fontUnitsOf(rules);
    rules.has_font_metrics = font_units.count() != 0;
    rules.has_water_unit = font_units.contains(.water);
    rules.has_calc_size = mayWriteCalcSize(rules);
    rules.has_widthless_borders = leavesBorderWidth(rules);
    rules.hands_border_color = handsBorderColor(rules);
    rules.sets_border_style = rules.sets.intersectWith(comptime .initMany(&.{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style })).count() != 0;
    rules.sets_outline_parts = rules.sets.contains(.outline_width) or rules.sets.contains(.outline_color) or rules.sets.contains(.outline_offset);
    rules.has_zoom = rules.sets.contains(.zoom);
    rules.has_filters = rules.sets.contains(.filter) or rules.sets.contains(.backdrop_filter);
    rules.has_transforms = rules.sets.intersectWith(comptime .initMany(&.{
        .transform,       .translate,   .rotate,             .scale,               .transform_origin,
        .transform_style, .perspective, .perspective_origin, .backface_visibility,
    })).count() != 0;
    rules.hands_table = rules.sets.contains(.border_spacing) or rules.sets.contains(.border_collapse);
    rules.hands_look = rules.sets.contains(.image_rendering) or rules.sets.contains(.image_orientation);
    rules.hands_legacy = setsLegacyItems(rules);
    rules.hands_inside = rules.hands_look or rules.hands_legacy;
    rules.has_legacy_box = hasLegacyBox(rules);
    rules.has_anchors = builder.is_anchoring;
    rules.follows_scroll = rules.has_anchors or rules.gates.has_scroll_state;
    rules.may_overlap = mayOverlap(rules);
    rules.trims_margins = for (rules.container_applications) |application| {
        if (application.contain.trims_start or application.contain.trims_end) break true;
    } else false;
    if (rules.container_applications.len != 0) rules.has_stated_containment = for (rules.index.entries, 0..) |entry, i| {
        if (entry.requires.count() != 0 and rules.containersOf(@intCast(i)).len != 0) break true;
    } else false;
    rules.states_ink = statesColor(rules) and drawsInColor(rules);
    rules.may_state_unlooked = rules.custom_applications.len != 0 or rules.has_stated_containment;
    rules.inherits_inset = inheritsInset(rules);
    for (rules.applications) |application| {
        if (!rules.takesFromParent(application)) continue;
        rules.hands_down = true;
        handColor(rules, application.property);
    }
    var taken = builder.taken.iterator();
    while (taken.next()) |property| {
        rules.motions_take = true;
        rules.hands_down = true;
        if (property == .visibility or property == .text_shadow or property == .pointer_events) rules.hands_through = true;
        handColor(rules, property);
    }
    rules.hands_to_views = rules.hands_down or rules.has_zoom;
    rules.reaches_inside = rules.hands_down;
    if (rules.hands_down) rules.hands_own_color = for (rules.contextual) |contextual| {
        if (contextual.needs.contains(.color) or contextual.needs.contains(.customs)) break true;
    } else for (rules.applications) |application| {
        if (takesOwnColor(application.property)) break true;
    } else false;
    rules.line_widths = .of(rules);
    rules.noteRareCascade();
    rules.features = featuresOf(rules);
    if (rules.features.contains(.replaced)) rules.may_state_unlooked = true;
    try rules.findTests(gpa);
}

/// Notes whether the cascade of an element does what `settles` and
/// `has_rare_cascade` name.
fn noteRareCascade(rules: *Rules) void {
    rules.settles = rules.has_zoom or rules.snaps_lines or rules.has_flow_relative or rules.has_legacy_box or rules.has_anchors;
    rules.has_rare_cascade = rules.settles or rules.hands_table or rules.hands_inside or rules.index.scopes.len != 0 or rules.has_font_metrics or rules.has_calc_size or rules.has_widthless_borders or rules.hands_border_color;
}

/// Takes `scale` as the one that the widths of lines snap to. Returns whether
/// widths computed before it are to be computed again.
pub fn followScale(rules: *Rules, scale: f32) bool {
    const was = rules.scale;
    if (was == scale) return false;
    rules.scale = scale;
    rules.snaps_lines = switch (rules.line_widths) {
        .none => false,
        .whole => rules.has_zoom or scale != @floor(scale),
        .split => true,
    };
    rules.noteRareCascade();
    return was != null and rules.line_widths != .none;
}

/// Puts after `source` what closes it where its end cut something off, as
/// `close` does, and then the text of each of `looks`, each on lines of
/// its own. Returns where the first look starts, and sets `is_closed`
/// when the end of `source` cut something off.
fn appendLooks(gpa: Allocator, source: *[:0]u8, looks: []const *const Look, is_closed: *bool) Allocator.Error!usize {
    @branchHint(.cold);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try text.appendSlice(gpa, source.*);
    try imports.appendClosing(gpa, &text, source.*);
    is_closed.* = text.items.len != source.len;
    try text.append(gpa, '\n');
    const start = text.items.len;
    for (looks) |look| {
        try text.appendSlice(gpa, look.css);
        try text.append(gpa, '\n');
    }
    const whole = try gpa.dupeSentinel(u8, text.items, 0);
    gpa.free(source.*);
    source.* = whole;
    return start;
}

/// Gives `sheet`, read from `source` with what closes it and the looks
/// after it, the errors of `source` as it was written, as `close` keeps
/// them: the text after it moves none of their places.
fn keepWrittenErrors(gpa: Allocator, source: []const u8, sheet: *Sheet) Allocator.Error!void {
    @branchHint(.cold);
    const text = try gpa.dupeSentinel(u8, source, 0);
    defer gpa.free(text);
    var alone = try Sheet.parseRecovering(gpa, text);
    std.mem.swap([]const Diagnostics.Error, &alone.errors, &sheet.errors);
    alone.deinit(gpa);
}

/// The first rule of `sheet` written at byte `offset` of its text or
/// after it, or as many as it has rules when there is none. A rule comes
/// before every rule written after its start, so every rule from that one
/// on is written there too.
fn firstRuleFrom(sheet: *const Sheet, offset: usize) u32 {
    if (offset == std.math.maxInt(usize)) return @intCast(sheet.rules.len);
    for (sheet.rules, 0..) |rule, r| {
        const token = if (rule.kind == .at) rule.name else rule.prelude.start;
        if (token < sheet.tokens.len and sheet.tokens[token].loc.start >= offset) return @intCast(r);
    }
    return @intCast(sheet.rules.len);
}

/// Whether the sheet holds a rule of the user agent origin, which a look
/// of a component brought.
pub fn hasAgentRules(rules: *const Rules) bool {
    return rules.agent_start < rules.sheet.rules.len;
}

/// The program's own text, as it gave it.
pub fn written(rules: *const Rules) []const u8 {
    return rules.sheet.source[0..rules.written_len];
}

/// Reads `sheet`, whose end cut something off, again with the text that
/// closes it after `source`, as the end of a sheet closes what is open in
/// CSS Syntax Level 3. The errors keep their places in the text as written.
fn close(gpa: Allocator, source: *[:0]u8, sheet: *Sheet) Allocator.Error!void {
    @branchHint(.cold);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try text.appendSlice(gpa, source.*);
    try imports.appendClosing(gpa, &text, source.*);
    const closed_text = try gpa.dupeSentinel(u8, text.items, 0);
    errdefer gpa.free(closed_text);
    var closed = try Sheet.parseRecovering(gpa, closed_text);
    std.mem.swap([]const Diagnostics.Error, &closed.errors, &sheet.errors);
    sheet.deinit(gpa);
    gpa.free(source.*);
    source.* = closed_text;
    sheet.* = closed;
}

/// Adds to the errors of `sheet`, which are those of the parse, one for
/// each declaration of `skipped` that zui maps no field from or cannot
/// read the value of, and keeps them in the sheet's order. A declaration
/// that another part of zui reads from the sheet itself is no error.
fn listErrors(gpa: Allocator, sheet: *Sheet, skipped: []const Skipped) Allocator.Error!void {
    var count: usize = 0;
    for (skipped) |one| count += @intFromBool(errorOf(sheet, one) != null);
    if (count == 0) return;
    const errors = try gpa.alloc(Diagnostics.Error, sheet.errors.len + count);
    @memcpy(errors[0..sheet.errors.len], sheet.errors);
    var len = sheet.errors.len;
    for (skipped) |one| {
        const err = errorOf(sheet, one) orelse continue;
        errors[len] = err;
        len += 1;
    }
    std.mem.sort(Diagnostics.Error, errors, {}, Diagnostics.Error.isBefore);
    gpa.free(sheet.errors);
    sheet.errors = errors;
}

/// The error a skipped declaration is, or null for one skipped for
/// another reason than its property or its value.
fn errorOf(sheet: *const Sheet, skipped: Skipped) ?Diagnostics.Error {
    const declaration = sheet.declarations[skipped.declaration];
    const tag: Diagnostics.Tag = switch (skipped.reason) {
        .property => if (isReadElsewhere(declaration.property)) return null else .unmapped_property,
        .value => .unmapped_value,
        .context, .custom, .condition, .starting => return null,
    };
    const name = sheet.tokens[declaration.name].loc;
    const end = if (declaration.value.len() == 0) name.end else sheet.tokens[declaration.value.end - 1].loc.end;
    return .{ .tag = tag, .dropped = .declaration, .loc = name, .extent = .{ .start = name.start, .end = end } };
}

/// Whether another part of zui reads `property` from the sheet itself,
/// though the cascade maps no field from it: the transitions and
/// animations that `Motions` reads, the content and quotes that
/// `Generated` reads, the counters and markers that `Counters` reads, and
/// the timelines that `css/timelines.zig` reads.
fn isReadElsewhere(property: properties.Name) bool {
    const name = property.text() orelse return false;
    for ([_][]const u8{ "transition", "animation", "counter-", "list-style" }) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return true;
    }
    if (timelines.isRead(property)) return true;
    for ([_][]const u8{ "content", "quotes", "interpolate-size" }) |whole| {
        if (std.mem.eql(u8, name, whole)) return true;
    }
    return false;
}

/// Marks the clamp of each important declaration of `line-clamp` in
/// `values` as important, since it ranks over a text's own number of lines
/// where a normal one ranks under. Only a sheet that sets `line-clamp`
/// asks, so the others spend nothing on it.
fn markImportantClamps(applications: []const Application, values: []Style.Value) void {
    for (applications) |application| {
        if (application.property != .line_clamp or !application.is_important) continue;
        switch (values[application.value]) {
            .line_clamp => |*clamp| if (clamp.*) |*marked| {
                marked.is_important = true;
            },
            else => {},
        }
    }
}

/// A feature of a sheet whose work only the extended copy of the restyle
/// does (`Styles.restyleView`). Each tag has its test in `featuresOf`.
pub const Feature = enum {
    /// A rule sets `cursor`, so that each element's own cursor joins the
    /// cascade.
    cursor,
    /// A rule sets `pointer-events`, so that an element of `auto` takes the
    /// pointer for those of `none` around it.
    pointer_events,
    /// A rule sets `text-align`, which each element hands down.
    text_align,
    /// A rule sets `direction` or a vertical `writing-mode`, which each
    /// element hands down, or a side that follows them.
    flow,
    /// A rule makes boxes for `::before`, `::after` or `::marker`.
    generated,
    /// A rule for an element may set `content` to a picture, which then stands
    /// in place of the element.
    replaced,
    /// A rule sets `float`, or displays an element as a part of a table, which
    /// is a block where it floats.
    floats,
    /// A rule styles a first line or a first letter.
    firsts,
    /// A rule sets `text-fit`, by which a paragraph scales its lines.
    text_fit,
    /// A rule or a keyframe sets `text-shadow`, which the texts take from
    /// their elements.
    text_shadows,
    /// A rule sets an inherited property that a motion of an element inside
    /// may move, one of `animation.handed_down`. `Styles` adds it, as it adds
    /// `font_sizes`.
    moved_inherited,
    /// A `content`, a counter or a time of a motion holds a length that its
    /// element decides, as `Rules.measured` says.
    measures,
    /// A rule sets `-webkit-text-fill-color`, which the texts show in place of
    /// their elements' color.
    text_fill,
    /// A rule sets `scrollbar-color`, which inherits.
    scrollbar_colors,
    /// A rule sets a property of scrolling, which the window keeps for a
    /// scroll to read: `scroll-behavior`, `overscroll-behavior`, or one of
    /// css-scroll-snap-1.
    scrolling,
    /// A rule sets `text-overflow`, which no element hands down.
    text_overflow,
    /// A rule sets `white-space-trim`, `wrap-inside`, `box-decoration-break`
    /// or `line-clamp`, which layout reads from a `Tape.InlineAlign`.
    inline_align,
    /// A rule sets `line-clamp`, which counts the lines of one formatting
    /// context.
    line_clamp,
    /// A rule sets `text-wrap-mode` with `!important`, which ranks over the
    /// own `wrap` of the texts inside the element it applies to, as
    /// `style.text_wrap.Wrapping.isWrapping` ranks them, and which no
    /// element hands down.
    important_wrap_mode,
    /// A rule sets `hyphens` to `auto`, or declares `hyphenate-limit-chars`
    /// or `hyphenate-character`, which each element puts into the spacing of
    /// its texts with the language of its `lang`.
    hyphenation,
    /// A value holds an `attr()`, or counts siblings, which two elements of
    /// the same rules may read otherwise.
    attributes,
    /// A rule gives a corner a radius that takes a share of the box, or may
    /// once its value is known, which `Style.nextDecor` puts in a contour.
    corner_radii,
    /// A rule sets a property or a value of css-anchor-position-1, which
    /// layout reads from `layout/anchor.zig`.
    anchors,
    /// A transition or keyframes may move `font-size`, as `Motions.stepped`
    /// says. `Styles` adds it, since `Motions` reads the rules.
    font_sizes,
    /// A transition or keyframes may move the shape of a float, as the feature
    /// before says of a font size.
    float_shape_motions,
    /// A transition or keyframes may move another of `Motions.Stepped`.
    value_motions,
    /// A rule gives its elements' timelines names, which the window keeps for
    /// an animation to follow.
    timelines,
    /// A keyframe or a starting style holds a value that waits for its element,
    /// as `Motions.waits` says. `Styles` adds it, as it adds `font_sizes`.
    waiting_motions,
    /// A transition may move a custom property, or one that is kept as one, from
    /// what the element had. `Styles` adds it, as it adds `font_sizes`.
    moved_customs,
    /// A rule sets `scrollbar-gutter`, whose room a scroll container's layout
    /// keeps.
    gutters,
    /// A rule stands inside `@starting-style`. `Styles` adds it, as it adds
    /// `font_sizes`.
    starting_styles,
};

/// The features `rules` uses, each by its own test.
fn featuresOf(rules: *const Rules) std.EnumSet(Feature) {
    var features: std.EnumSet(Feature) = .empty;
    for (std.enums.values(Feature)) |feature| features.setPresent(feature, switch (feature) {
        .cursor => rules.sets.contains(.cursor),
        .pointer_events => rules.sets.contains(.pointer_events),
        .text_align => rules.sets.contains(.text_align),
        .flow => rules.sets.contains(.text_direction) or rules.has_modes or rules.has_flow_relative,
        .generated => !rules.index.generated.isEmpty(),
        .replaced => Generated.replacesElements(rules),
        .floats => rules.sets.contains(.float) or for (rules.values) |value| {
            if (value == .display and value.display.box().isTablePart()) break true;
        } else false,
        .firsts => !rules.index.typographic.isEmpty(),
        .text_fit => rules.sets.contains(.text_fit),
        // Keyframes give shadows to an element that no rule gives any.
        .text_shadows => rules.sets.contains(.text_shadow) or for (rules.sheet.declarations) |d| {
            if (d.property == comptime properties.lookup("text-shadow").?) break true;
        } else false,
        .text_fill => rules.sets.contains(.text_fill_color),
        .scrollbar_colors => rules.sets.contains(.scrollbar_color),
        .gutters => rules.sets.contains(.scrollbar_gutter),
        .scrolling => inline for (@typeInfo(Style.Scrolling).@"struct".field_names) |name| {
            if (rules.sets.contains(@field(Style.Property, name))) break true;
        } else false,
        .text_overflow => rules.sets.contains(.text_overflow),
        .inline_align => rules.sets.contains(.white_space_trim) or rules.sets.contains(.wrap_inside) or rules.sets.contains(.box_decoration_break) or rules.setsClamp(),
        .line_clamp => rules.setsClamp(),
        .important_wrap_mode => rules.sets.contains(.text_wrap_mode) and for (rules.applications) |application| {
            if (application.property == .text_wrap_mode and application.is_important) break true;
        } else false,
        .hyphenation => hyphenation.isUsedBy(rules),
        .attributes => for (rules.contextual) |contextual| {
            if (contextual.needs.intersectWith(needs_of_one).count() != 0) break true;
        } else for (rules.custom_applications) |custom| {
            if (attributes.holdsAttr(rules.sheet.tokens[custom.value.start..custom.value.end], rules.sheet.source)) break true;
        } else false,
        .corner_radii => rules.setsRadii(),
        .anchors => rules.has_anchors,
        .font_sizes, .float_shape_motions, .value_motions, .moved_inherited, .waiting_motions, .moved_customs, .starting_styles => false,
        .measures => rules.measured.intersectWith(Measured.sizes).count() != 0,
        .timelines => for (rules.sheet.declarations) |declaration| {
            if (timelines.isNaming(declaration.property)) break true;
        } else false,
    });
    return features;
}

/// Gives each of `customs` the name token of the first that declares the
/// same property.
fn shareNames(gpa: Allocator, sheet: *const Sheet, customs: []CustomApplication) Allocator.Error!void {
    var firsts: std.hash_map.Custom(u32, void, NameContext, std.hash_map.default_max_load_percentage) = .empty;
    defer firsts.deinit(gpa);
    for (customs) |*custom| {
        const entry = try firsts.getOrPutContext(gpa, custom.name, .{ .sheet = sheet });
        custom.name = entry.key_ptr.*;
    }
}

/// Compares the custom property names of two tokens with their escapes
/// decoded.
const NameContext = struct {
    sheet: *const Sheet,

    pub fn eql(ctx: @This(), a: u32, b: u32) bool {
        return css_values.eqlCustomName(ctx.sheet.tokenText(a), ctx.sheet.tokenText(b));
    }

    pub fn hash(ctx: @This(), name: u32) u64 {
        var hasher: std.hash.Wyhash = .init(0);
        var points: tokenizer.CodePoints = .{ .raw = ctx.sheet.tokenText(name) };
        while (points.next()) |point| hasher.update(std.mem.asBytes(&point));
        return hasher.final();
    }
};

/// Finds the `media()` and `supports()` tests of `if()` in every value that
/// waits for the element and in the custom properties, deciding each
/// `supports()` test once and reading each `media()` test for
/// `evaluateTests`. A rule that declares a custom property with a `media()`
/// test joins `environment_rules`, so that a change of the window recomputes
/// it.
fn findTests(rules: *Rules, gpa: Allocator) Allocator.Error!void {
    const sheet = &rules.sheet;
    var found: std.ArrayList(FoundTest) = .empty;
    defer found.deinit(gpa);
    var nodes: std.ArrayList(query.Node) = .empty;
    defer nodes.deinit(gpa);
    var decider: SupportsDecider = .{ .gpa = gpa };
    for (rules.contextual) |contextual| {
        const d = sheet.declarations[contextual.declaration];
        _ = try findTestsIn(gpa, sheet, d.value, &decider, &found, &nodes);
    }
    for (if (rules.starting_custom_runs.len != 0) rules.starting_custom_runs else rules.custom_runs, 0..) |run, r| {
        for (rules.custom_applications[run.start..run.end]) |custom| {
            if (!try findTestsIn(gpa, sheet, custom.value, &decider, &found, &nodes)) continue;
            for ([_]*std.bit_set.Dynamic{ &rules.viewport_rules, &rules.scheme_rules, &rules.environment_rules }) |set| set.set(r);
            rules.has_environment = true;
        }
    }
    // What maps to no field, such as `content`, is read for each element.
    for (sheet.declarations) |d| {
        if (d.property == .custom or properties.mapping(d.property) != null) continue;
        _ = try findTestsIn(gpa, sheet, d.value, &decider, &found, &nodes);
    }
    if (found.items.len == 0) return;
    std.mem.sort(FoundTest, found.items, {}, FoundTest.isBefore);
    rules.tests = try gpa.alloc(css_values.Test, found.items.len);
    errdefer gpa.free(rules.tests);
    rules.test_queries = try gpa.alloc(u32, found.items.len);
    errdefer gpa.free(rules.test_queries);
    var len: usize = 0;
    for (found.items) |one| {
        // A shorthand's longhands share their declaration's tests.
        if (len != 0 and rules.tests[len - 1].at == one.at) continue;
        rules.tests[len] = .{ .at = one.at, .is_true = one.is_true };
        rules.test_queries[len] = one.query;
        len += 1;
    }
    rules.tests = try gpa.realloc(rules.tests, len);
    rules.test_queries = try gpa.realloc(rules.test_queries, len);
    rules.test_nodes = try nodes.toOwnedSlice(gpa);
}

const FoundTest = struct {
    at: u32,
    is_true: bool,
    query: u32,

    fn isBefore(_: void, a: FoundTest, b: FoundTest) bool {
        return a.at < b.at;
    }
};

/// Appends to `found` each `media()` and `supports()` test in the tokens
/// of `value`, and returns whether one was a `media()` test.
fn findTestsIn(gpa: Allocator, sheet: *const Sheet, value: Sheet.Range, decider: *SupportsDecider, found: *std.ArrayList(FoundTest), nodes: *std.ArrayList(query.Node)) Allocator.Error!bool {
    var has_media = false;
    var i = value.start;
    while (i < value.end) : (i += 1) {
        const token = sheet.tokens[i];
        if (token.tag != .function) continue;
        const kind = css_values.windowTestOf(token.loc.slice(sheet.source)) orelse continue;
        const inside: Sheet.Range = .{ .start = i + 1, .end = closingOf(sheet.tokens, i, value.end) };
        try found.ensureUnusedCapacity(gpa, 1);
        found.appendAssumeCapacity(switch (kind) {
            .media => .{ .at = @intCast(token.loc.start), .is_true = false, .query = try parseMediaTest(gpa, sheet.rangeText(inside), nodes) },
            .supports => .{ .at = @intCast(token.loc.start), .is_true = decideSupportsTest(sheet, inside, decider), .query = query.Node.none },
        });
        has_media = has_media or kind == .media;
    }
    return has_media;
}

/// The first `media()` or `supports()` test of `if()` in `text`, which
/// starts at the test's function token: whether a `supports()` test holds,
/// or the media query list read into `nodes`. Null when `text` reads as no
/// such test.
pub fn readTest(gpa: Allocator, text: []const u8, nodes: *std.ArrayList(query.Node)) Allocator.Error!?struct { is_true: bool, query: u32 } {
    const source = try gpa.printSentinel("a{{--t:{s}}}", .{text}, 0);
    defer gpa.free(source);
    var sheet = Sheet.parse(gpa, source, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseCss => return null,
    };
    defer sheet.deinit(gpa);
    if (sheet.declarations.len == 0) return null;
    var found: std.ArrayList(FoundTest) = .empty;
    defer found.deinit(gpa);
    var decider: SupportsDecider = .{ .gpa = gpa };
    _ = try findTestsIn(gpa, &sheet, sheet.declarations[0].value, &decider, &found, nodes);
    if (found.items.len == 0) return null;
    return .{ .is_true = found.items[0].is_true, .query = found.items[0].query };
}

/// The index of the `)` that closes the function at `open`, or `end`.
fn closingOf(tokens: []const Token, open: u32, end: u32) u32 {
    var depth: u32 = 0;
    var i = open;
    while (i < end) : (i += 1) switch (tokens[i].tag) {
        .function, .l_paren, .l_bracket, .l_brace => depth += 1,
        .r_paren, .r_bracket, .r_brace => {
            depth -= 1;
            if (depth == 0) return i;
        },
        else => {},
    };
    return end;
}

/// Whether the `supports()` test with the tokens `inside` holds: a
/// declaration on its own, as `supports(display: grid)`, or a
/// `<supports-condition>` (css-values-5 §if).
fn decideSupportsTest(sheet: *const Sheet, inside: Sheet.Range, decider: *SupportsDecider) bool {
    var start = inside.start;
    var end = inside.end;
    while (start < end and sheet.tokens[start].tag == .whitespace) start += 1;
    while (end > start and sheet.tokens[end - 1].tag == .whitespace) end -= 1;
    var colon = start + 1;
    while (colon < end and sheet.tokens[colon].tag == .whitespace) colon += 1;
    if (start < end and sheet.tokens[start].tag == .ident and colon < end and sheet.tokens[colon].tag == .colon) {
        var value_start = colon + 1;
        while (value_start < end and sheet.tokens[value_start].tag == .whitespace) value_start += 1;
        return decider.declaration(sheet, start, .{ .start = value_start, .end = end });
    }
    return query.Gates.decideSupports(sheet, .{ .start = start, .end = end }, decider);
}

/// Reads the `media()` test whose text inside is `text` into `nodes`, and
/// returns its media query list. The test takes a `<media-condition>` or a
/// `<media-feature>` with no parentheses of its own, as `media(width >
/// 600px)`, and a media type, as `media(print)`, reads as a query.
fn parseMediaTest(gpa: Allocator, text: []const u8, nodes: *std.ArrayList(query.Node)) Allocator.Error!u32 {
    const trimmed = std.mem.trim(u8, text, " \t\r\n\x0c");
    const is_condition = std.mem.startsWith(u8, trimmed, "(") or std.ascii.startsWithIgnoreCase(trimmed, "not ");
    if (!is_condition) {
        const root = try parseMedia(gpa, "@media ({s}) {{}}", trimmed, nodes);
        const first = nodes.items[nodes.items[root].first];
        if (first.first == query.Node.none or nodes.items[first.first].tag != .unknown) return root;
        nodes.items.len = root;
    }
    return parseMedia(gpa, "@media {s} {{}}", trimmed, nodes);
}

/// Parses the media query list of a sheet that `format` writes with
/// `text` into `nodes`, as `query.Gates` reads a `@media` rule's, and
/// returns its index. A list whose sheet does not parse is `not all`.
fn parseMedia(gpa: Allocator, comptime format: []const u8, text: []const u8, nodes: *std.ArrayList(query.Node)) Allocator.Error!u32 {
    const source = try gpa.printSentinel(format, .{text}, 0);
    defer gpa.free(source);
    var sheet = Sheet.parse(gpa, source, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseCss => {
            try nodes.append(gpa, .{ .tag = .known, .data = .{ .known = false } });
            return @intCast(nodes.items.len - 1);
        },
    };
    defer sheet.deinit(gpa);
    const prelude = if (sheet.rules.len == 1) sheet.rules[0].prelude else Sheet.Range.empty;
    const start: u32 = @intCast(nodes.items.len);
    var counter: query.parse.Buffer = .{ .items = nodes.items, .len = start };
    _ = query.parse.media(&sheet, prelude, &counter);
    try nodes.ensureUnusedCapacity(gpa, counter.len - start);
    var writer: query.parse.Buffer = .{ .items = nodes.allocatedSlice()[0..counter.len], .len = start };
    const root = query.parse.media(&sheet, prelude, &writer);
    nodes.items.len = counter.len;
    return root;
}

/// Evaluates each `media()` test of `if()` for `environment`, and returns
/// whether one of them flipped.
pub fn evaluateTests(rules: *Rules, environment: query.Environment) bool {
    var is_flipped = false;
    for (rules.tests, rules.test_queries) |*one, root| {
        if (root == query.Node.none) continue;
        const now = query.evaluate.media(rules.test_nodes, root, environment);
        if (now != one.is_true) is_flipped = true;
        one.is_true = now;
    }
    return is_flipped;
}

/// What a unit measures of a font past its size: the advance of "水", or
/// what every face tells of itself.
const FontUnit = enum { water, other };

/// What the units of contextual values, and of the custom properties a
/// `var()` may take, measure of the element's own font or the root's.
fn fontUnitsOf(rules: *const Rules) std.EnumSet(FontUnit) {
    const sheet = &rules.sheet;
    var units: std.EnumSet(FontUnit) = .empty;
    for (rules.contextual) |contextual| {
        const d = sheet.declarations[contextual.declaration];
        noteFontUnits(&units, sheet.tokens[d.value.start..d.value.end], sheet.source);
        // `from-font`, which a `var()` may hold, takes any metric.
        if (contextual.property == .font_size_adjust) units.setUnion(.full);
    }
    if (rules.measured.contains(.glyph_metrics)) for (sheet.declarations) |d| {
        if (Measured.isReading(d.property)) noteFontUnits(&units, sheet.tokens[d.value.start..d.value.end], sheet.source);
    };
    for (rules.custom_applications) |custom| noteFontUnits(&units, sheet.tokens[custom.value.start..custom.value.end], sheet.source);
    for (sheet.rules, 0..) |rule, r| {
        if (rule.kind != .keyframe and !rules.starting_rules.isSet(r)) continue;
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| noteFontUnits(&units, sheet.tokens[d.value.start..d.value.end], sheet.source);
    }
    return units;
}

/// Whether a rule sets a part of `line-clamp`.
fn setsClamp(rules: *const Rules) bool {
    return rules.sets.contains(.line_clamp) or rules.sets.contains(.block_ellipsis) or rules.sets.contains(.continues);
}

/// Whether a `justify-items` of `rules` holds `legacy`, or waits for the
/// element.
fn setsLegacyItems(rules: *const Rules) bool {
    if (!rules.sets.contains(.justify_items)) return false;
    for (rules.applications) |application| {
        if (application.property != .justify_items) continue;
        if (application.value & contextual_value != 0) return true;
        switch (rules.values[application.value]) {
            .justify_items => |items| if (items.is_legacy) return true,
            else => {},
        }
    }
    return false;
}

/// Whether a value of `rules` is a `display` of `-webkit-box`, a `continue` or a
/// clamp that asks for one. One that waits for the element counts where the sheet
/// sets `-webkit-box-orient`.
fn hasLegacyBox(rules: *const Rules) bool {
    if (rules.sets.contains(.box_orient) or rules.sets.contains(.continues)) return true;
    if (!rules.sets.contains(.display) and !rules.sets.contains(.line_clamp)) return false;
    for (rules.values) |value| switch (value) {
        .display => |display| if (display == .webkit_box or display == .webkit_inline_box) return true,
        .line_clamp => |clamp| if (clamp) |found| if (found.is_legacy) return true,
        else => {},
    };
    return false;
}

/// Whether a `margin-top` or a `margin-bottom` of `rules` is negative, or
/// waits for the element.
fn mayOverlap(rules: *const Rules) bool {
    if (!rules.sets.contains(.margin_top) and !rules.sets.contains(.margin_bottom)) return false;
    for (rules.applications) |application| {
        if (application.property != .margin_top and application.property != .margin_bottom) continue;
        if (application.value & (contextual_value | scaled_value) != 0) return true;
        switch (rules.values[application.value]) {
            .mixed => |mixed| if (mixed.length.isNegative() or mixed.offset < 0 or mixed.calculation != null) return true,
            else => {},
        }
    }
    return false;
}

/// Whether an inset of `rules` is `inherit`.
fn inheritsInset(rules: *const Rules) bool {
    for (rules.applications) |application| switch (application.property) {
        .inset_top, .inset_right, .inset_bottom, .inset_left => {
            if (application.value & (contextual_value | scaled_value) != 0) continue;
            if (rules.values[application.value] == .inherit) return true;
        },
        else => {},
    };
    return false;
}

/// Whether a width or a height of `rules` may be written as `calc-size()`:
/// its value is one, `inherit`, or one that waits for the element. A value
/// in container units reads as a length.
fn mayWriteCalcSize(rules: *const Rules) bool {
    for (rules.applications) |application| {
        if (application.property != .width and application.property != .height) continue;
        if (application.value & contextual_value != 0) return true;
        if (application.value & scaled_value != 0) continue;
        switch (rules.values[application.value]) {
            .calc_size, .inherit => return true,
            else => {},
        }
    }
    return false;
}

/// Whether a rule of `rules` gives an element the color of its parent's
/// border.
fn handsBorderColor(rules: *const Rules) bool {
    for (rules.applications) |application| {
        switch (application.property) {
            .border_color, .border_top_color, .border_right_color, .border_bottom_color, .border_left_color => if (rules.isInherit(application.value)) return true,
            else => {},
        }
    }
    return false;
}

/// Whether `value` of an application is `inherit`.
pub fn isInherit(rules: *const Rules, value: u32) bool {
    return value & (contextual_value | scaled_value) == 0 and rules.values[value] == .inherit;
}

/// Whether `value`, of an application, is the same on every element.
pub fn isFixed(rules: *const Rules, value: u32) bool {
    return value & (contextual_value | scaled_value) == 0 and rules.values[value] != .inherit;
}

/// Whether `application` may give an element what the element around it
/// holds of a property that CSS does not inherit: its value is `inherit`, or
/// one that a substitution may make it. The style keeps `text-align` as one
/// that CSS does not inherit, and the cascade hands it down.
pub fn takesFromParent(rules: *const Rules, application: Application) bool {
    if (application.property.isInherited() or application.property == .text_align) return false;
    if (application.value & contextual_value == 0) return rules.isInherit(application.value);
    if (application.value & scaled_value != 0) return false;
    const contextual = rules.contextualOf(application.value);
    if (!contextual.needs.contains(.customs)) return false;
    const range = rules.sheet.declarations[contextual.declaration].value;
    for (rules.sheet.tokens[range.start..range.end]) |token| {
        if (token.tag == .ident and tokenizer.eqlKeyword(token.loc.slice(rules.sheet.source), "inherit")) return true;
    }
    return false;
}

/// Whether the application of a border's color of rank `rank` and value
/// `value` says `currentcolor`, or its initial value, which is.
pub fn isCurrent(rules: *const Rules, rank: Rank, value: u32) bool {
    // A shorthand that names no color gives the initial one.
    return rules.isInitial(value) or (rules.namesCurrent(rank, value) orelse true);
}

/// Whether the application of a background's color of rank `rank` and value
/// `value` says `currentcolor`.
pub fn isCurrentBackground(rules: *const Rules, rank: Rank, value: u32) bool {
    return !rules.isInitial(value) and (rules.namesCurrent(rank, value) orelse false);
}

/// Whether a shadow of the application of rank `rank` and value `value` is in
/// `currentcolor`.
pub fn holdsCurrent(rules: *const Rules, rank: Rank, value: u32) bool {
    if (rules.isInitial(value) or rank.band == .agent) return false;
    const sheet = &rules.sheet;
    if (rank.order >= sheet.declarations.len) return false;
    const range = sheet.declarations[rank.order].value;
    const tokens = sheet.tokens[range.start..range.end];
    for (tokens) |token| {
        if (token.tag == .ident and tokenizer.eqlKeyword(token.loc.slice(sheet.source), "currentcolor")) return true;
    }
    return isUncolored(tokens, sheet.source, true);
}

/// Whether the color that the application of rank `rank` and value `value`
/// names is `currentcolor`, or null where it names none. A rule that sets
/// `color` too holds the color itself, so its declaration tells.
fn namesCurrent(rules: *const Rules, rank: Rank, value: u32) ?bool {
    if (value & contextual_value != 0) return rules.contextual[value & ~contextual_value].needs.eql(.initOne(.color));
    const sheet = &rules.sheet;
    if (rank.band == .agent or rank.order >= sheet.declarations.len) return false;
    const range = sheet.declarations[rank.order].value;
    var reader: css_values.Reader = .{ .tokens = sheet.tokens[range.start..range.end], .source = sheet.source };
    while (reader.index < reader.tokens.len) {
        const start = reader.index;
        if (css_color.parse(&reader, .{})) |color| return color == .current;
        reader.index = start + 1;
    }
    return null;
}

/// Whether a rule of `rules` gives a border's side a style that may draw
/// and leaves its width out, or gives it one by a keyword.
fn leavesBorderWidth(rules: *const Rules) bool {
    for (rules.runs) |run| {
        var styled: std.EnumSet(Style.Property) = .empty;
        var sized: std.EnumSet(Style.Property) = .empty;
        for (rules.applications[run.start..run.end]) |application| {
            const property = application.property;
            if (Style.borderWidthOf(property)) |width| {
                if (application.value & (contextual_value | scaled_value) == 0) switch (rules.values[application.value]) {
                    .border_style => |named| if (named.isNone()) continue,
                    else => {},
                };
                styled.insert(width);
            } else switch (property) {
                .border_widths, .border_top_width, .border_right_width, .border_bottom_width, .border_left_width => {
                    if (rules.isInitial(application.value)) continue;
                    for (Style.border_parts) |part| {
                        if (property == .border_widths or property == part) sized.insert(part);
                    }
                },
                else => {},
            }
        }
        if (!styled.subsetOf(sized)) return true;
    }
    return false;
}

/// Whether a rule of `rules` sets `color` in a user action state.
fn statesColor(rules: *const Rules) bool {
    if (!rules.sets.contains(.color)) return false;
    for (rules.index.entries, 0..) |entry, i| {
        if (entry.requires.count() == 0) continue;
        for (rules.applicationsOf(@intCast(i))) |application| if (application.property == .color) return true;
    }
    return false;
}

/// Whether a rule of `rules` may draw an element in its `color`: one that
/// names `currentcolor` in another property or in a custom one, or that
/// gives a shadow, an outline, a column rule or a border no color.
pub fn drawsInColor(rules: *const Rules) bool {
    for (rules.contextual) |contextual| {
        if (contextual.property != .color and contextual.needs.contains(.color)) return true;
    }
    if (customsHoldCurrent(rules)) return true;
    for (rules.runs) |run| {
        const lines = rules.uncoloredIn(rules.applications[run.start..run.end]);
        if (lines.border or lines.outline) return true;
    }
    return false;
}

/// Whether the rules of a sheet draw an element in its `color`.
pub const Ink = enum {
    unknown,
    none,
    /// No custom property puts `currentcolor` into a value.
    direct,
    customs,
};

/// What `drawsInColor` says, found once a motion of `color` first asks.
pub fn inkOf(rules: *Rules) Ink {
    if (rules.ink == .unknown) rules.ink = if (customsHoldCurrent(rules)) .customs else if (drawsInColor(rules)) .direct else .none;
    return rules.ink;
}

/// Whether a rule of `rules` gives a custom property a value in `currentcolor`.
fn customsHoldCurrent(rules: *const Rules) bool {
    const sheet = &rules.sheet;
    return for (rules.custom_applications) |custom| {
        if (needsOf(sheet.tokens[custom.value.start..custom.value.end], sheet.source, .background).contains(.color)) break true;
    } else false;
}

/// The lines that a rule may draw and gives no color, which then have that of
/// the element.
pub const Uncolored = struct { border: bool = false, outline: bool = false };

/// Which lines the rule that sets `applications` leaves without a color.
pub fn uncoloredIn(rules: *const Rules, applications: []const Application) Uncolored {
    var is_drawn = false;
    var has_width = false;
    var has_none = false;
    var is_colored = false;
    var is_uncolored = false;
    var has_outline = true;
    var is_bare = false;
    for (applications) |application| {
        switch (application.property) {
            // `border: none` sets the width too, which is `medium`.
            .border_top_style, .border_right_style, .border_bottom_style, .border_left_style => if (rules.isNoLine(application.value)) {
                has_none = true;
            } else {
                is_drawn = true;
            },
            .border_widths, .border_top_width, .border_right_width, .border_bottom_width, .border_left_width => has_width = true,
            .border_color, .border_top_color, .border_right_color, .border_bottom_color, .border_left_color => if (rules.isInitial(application.value)) {
                is_uncolored = true;
            } else {
                is_colored = true;
            },
            .outline_style => has_outline = !rules.isNoLine(application.value),
            .outline_color => is_bare = application.value & (contextual_value | scaled_value) == 0 and rules.values[application.value] == .side_color and rules.values[application.value].side_color == null,
            else => {},
        }
    }
    return .{
        .border = (is_drawn or (has_width and !has_none)) and (is_uncolored or !is_colored),
        .outline = is_bare and has_outline,
    };
}

/// Whether `value` of a border's or an outline's style draws no line.
fn isNoLine(rules: *const Rules, value: u32) bool {
    if (value & (contextual_value | scaled_value) != 0) return false;
    return rules.values[value] == .border_style and rules.values[value].border_style.isNone();
}

/// Whether `value` of an application is `initial`, or `unset` of a
/// property that CSS does not inherit.
pub fn isInitial(rules: *const Rules, value: u32) bool {
    if (value & (contextual_value | scaled_value) != 0) return false;
    return switch (rules.values[value]) {
        .initial, .unset => true,
        else => false,
    };
}

/// Adds to `units` what each font-relative unit of `tokens` measures. `em`
/// and `rem` need only a size.
fn noteFontUnits(units: *std.EnumSet(FontUnit), tokens: []const Token, source: []const u8) void {
    for (tokens) |token| {
        if (token.tag != .dimension) continue;
        const unit = css_values.Unit.parse(tokenizer.unit(token.loc.slice(source))) orelse continue;
        switch (unit) {
            .ic, .ric => units.insert(.water),
            .ex, .rex, .cap, .rcap, .ch, .rch, .lh, .rlh => units.insert(.other),
            else => {},
        }
    }
}

/// Whether a rule gives an element a vertical writing mode, or one that only
/// the element knows.
fn setsVertical(rules: *const Rules) bool {
    if (!rules.sets.contains(.writing_mode)) return false;
    for (rules.applications) |application| {
        if (application.property != .writing_mode) continue;
        if (application.value >= rules.values.len) return true;
        switch (rules.values[application.value]) {
            .writing_mode => |mode| if (mode != null and mode.?.isVertical()) return true,
            else => {},
        }
    }
    return false;
}

/// Adds to `rules.sets` the properties each application that follows the
/// flow sets in the flows an element may have, and returns whether there is
/// any.
fn noteFlow(rules: *Rules) bool {
    var has_any = false;
    for (rules.applications) |application| switch (application.flow) {
        .none => {},
        .direction => {
            rules.sets.insert(Style.flowed(application.property, .{ .is_rtl = true }));
            if (rules.has_modes) rules.noteModes(application.property);
            has_any = true;
        },
        .mode => if (rules.has_modes) {
            rules.noteModes(application.property);
            has_any = true;
        },
        .value, .axis => has_any = true,
    };
    return has_any;
}

fn noteModes(rules: *Rules, property: Style.Property) void {
    for (std.enums.values(style.WritingMode)) |mode| {
        for ([_]bool{ false, true }) |is_rtl| rules.sets.insert(Style.flowed(property, .{ .mode = mode, .is_rtl = is_rtl }));
    }
}

/// Has the cascade turn what follows the writing mode, once a body gave an
/// element a vertical one that no rule gives.
pub fn followModes(rules: *Rules) void {
    if (rules.has_modes) return;
    rules.has_modes = true;
    rules.has_flow_relative = noteFlow(rules);
    rules.noteRareCascade();
    rules.features.insert(.flow);
}

/// Whether `values` name a picture by `url()` or hold an image whose filter
/// spreads, or one of `contextual` sets a layer's image, whose value only
/// its element can say.
fn hasPictures(values: []const Style.Value, contextual: []const Contextual) bool {
    for (values) |value| switch (value) {
        .images => |images| for (images) |image| {
            if (image.namesPicture() or image.spreads()) return true;
        },
        .image => |image| if (image.namesPicture() or image.spreads()) return true,
        else => {},
    };
    for (contextual) |value| switch (value.property) {
        .background_image, .mask_image, .border_image_source, .mask_border_source => return true,
        else => {},
    };
    return false;
}

pub fn deinit(rules: *Rules, gpa: Allocator) void {
    rules.freeBuilt(gpa);
    const source = rules.sheet.source;
    rules.sheet.deinit(gpa);
    gpa.free(source);
    rules.* = undefined;
}

/// Frees what `deinit` frees but the text of the sheet and its errors,
/// which it returns for a caller that keeps the diagnostics a program was
/// given of them, and frees them with `freeText`.
pub fn deinitKeepingText(rules: *Rules, gpa: Allocator) Diagnostics {
    @branchHint(.cold);
    rules.freeBuilt(gpa);
    const kept = rules.sheet.diagnose();
    rules.sheet.errors = &.{};
    rules.sheet.deinit(gpa);
    rules.* = undefined;
    return kept;
}

/// Frees what the rules built from the sheet, and leaves the sheet.
inline fn freeBuilt(rules: *Rules, gpa: Allocator) void {
    rules.templates.deinit(gpa);
    var names = rules.line_names.keyIterator();
    while (names.next()) |name| gpa.free(name.*);
    rules.line_names.deinit(gpa);
    rules.float_shapes.deinit(gpa);
    rules.gap_rules.deinit(gpa);
    rules.offsets.deinit(gpa);
    for (rules.painted.items) |*kept| gpa.free(kept.room);
    rules.painted.deinit(gpa);
    for (rules.images.items) |kept| kept.deinit(gpa);
    rules.images.deinit(gpa);
    for (rules.spare_images.items) |spare| spare.promote(gpa).deinit();
    rules.spare_images.deinit(gpa);
    rules.corner_radii.deinit(gpa);
    rules.moving.deinit(gpa);
    if (rules.one_class) |*one| one.deinit(gpa);
    gpa.free(rules.ranks);
    gpa.free(rules.runs);
    gpa.free(rules.applications);
    gpa.free(rules.values);
    gpa.free(rules.scaled);
    rules.scaled_rules.deinit(gpa);
    gpa.free(rules.contextual);
    rules.viewport_rules.deinit(gpa);
    rules.scheme_rules.deinit(gpa);
    rules.environment_rules.deinit(gpa);
    rules.record_rules.deinit(gpa);
    rules.starting_rules.deinit(gpa);
    gpa.free(rules.skipped);
    gpa.free(rules.layers);
    rules.wide.deinit(gpa);
    rules.layer_order.deinit(gpa);
    gpa.free(rules.container_applications);
    gpa.free(rules.container_runs);
    gpa.free(rules.custom_applications);
    gpa.free(rules.custom_runs);
    gpa.free(rules.starting_runs);
    gpa.free(rules.starting_custom_runs);
    gpa.free(rules.tests);
    gpa.free(rules.test_queries);
    gpa.free(rules.test_nodes);
    rules.gates.deinit(gpa);
    rules.index.deinit(gpa);
}

/// Frees the text and the errors that `deinitKeepingText` returned.
pub fn freeText(gpa: Allocator, kept: Diagnostics) void {
    gpa.free(kept.errors);
    gpa.free(kept.source);
}

/// A group of `images`, which `arena` holds with all that it points at but its
/// mask.
pub const Images = struct {
    group: *const style.Images,
    arena: std.heap.ArenaAllocator.State,
    /// Whether the sweep under way found an element that paints it.
    is_named: bool = false,

    pub fn deinit(kept: Images, gpa: Allocator) void {
        kept.arena.promote(gpa).deinit();
    }
};

/// `group` as one that lives while an element paints it, which the same
/// group asked for again shares: one whose mask is the same list, at the same
/// place, since a motion writes a mask's next layers in place.
pub fn internImages(rules: *Rules, gpa: Allocator, group: style.Images) Allocator.Error!*const style.Images {
    for (rules.images.items) |kept| {
        // A motion writes its next layers over the last in one list, so
        // equal lists apart are two.
        const held = kept.group;
        if (held.mask.ptr == group.mask.ptr and held.mask.len == group.mask.len and deep.eql(held.*, group)) return held;
    }
    try rules.images.ensureUnusedCapacity(gpa, 1);
    var arena: std.heap.ArenaAllocator = if (rules.spare_images.pop()) |spare| spare.promote(gpa) else .init(gpa);
    errdefer arena.deinit();
    const made = try arena.allocator().create(style.Images);
    made.* = group;
    made.mask = &.{};
    made.* = try deep.dupe(arena.allocator(), made.*);
    made.mask = group.mask;
    rules.images.appendAssumeCapacity(.{ .group = made, .arena = arena.state });
    return made;
}

/// `line`, whose name may end with the restyle, with one that lives as long as
/// the rules.
pub fn keepLine(rules: *Rules, gpa: Allocator, line: grid.Line) Allocator.Error!grid.Line {
    var kept = line;
    const name: *[]const u8 = switch (kept) {
        .auto => return line,
        .ident => |*ident| ident,
        inline .nth, .span => |*numbered| if (numbered.name) |*name| name else return line,
    };
    const entry = try rules.line_names.getOrPut(gpa, name.*);
    if (!entry.found_existing) entry.key_ptr.* = gpa.dupe(u8, name.*) catch |err| {
        _ = rules.line_names.remove(name.*);
        return err;
    };
    name.* = entry.key_ptr.*;
    return kept;
}

/// `value`, which `named` gives `property`, with each corner of a radius
/// that is more than one length as the number of its radii in `radii`.
pub fn internRadius(radii: *Radii, gpa: Allocator, property: Style.Property, named: *const classes.Compiled.Named, value: Style.Value) Allocator.Error!Style.Value {
    const given = named.longhands.corner_radii orelse return value;
    const corner: usize = switch (property) {
        .radius => {
            var corners = value.corners;
            inline for (.{ &corners.top_left, &corners.top_right, &corners.bottom_right, &corners.bottom_left }, given) |length, radius| {
                if (radius != .box) length.* = try radii.numberOf(gpa, radius);
            }
            return .{ .corners = corners };
        },
        .radius_top_left => 0,
        .radius_top_right => 1,
        .radius_bottom_right => 2,
        .radius_bottom_left => 3,
        else => return value,
    };
    return if (given[corner] == .box) value else .{ .length = try radii.numberOf(gpa, given[corner]) };
}

/// Whether a declaration gives an element a `style.paint.Contour`, or may
/// once its value is known.
fn setsContour(rules: *const Rules) bool {
    if (rules.setsRadii()) return true;
    for ([_]Style.Property{ .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_right_shape, .corner_bottom_left_shape, .border_shape }) |property| {
        if (rules.sets.contains(property)) return true;
    }
    return false;
}

/// Whether a declaration gives a corner more than one length for a radius,
/// or may once its value is known.
fn setsRadii(rules: *const Rules) bool {
    if (rules.corner_radii.count != 0) return true;
    for (rules.contextual) |contextual| switch (contextual.property) {
        .radius, .radius_top_left, .radius_top_right, .radius_bottom_right, .radius_bottom_left => return true,
        else => {},
    };
    return false;
}

/// The applications of the rule that entry `entry` of the index belongs to.
pub fn applicationsOf(rules: *const Rules, entry: u32) []const Application {
    const run = rules.runs[rules.index.entries[entry].rule];
    return rules.applications[run.start..run.end];
}

/// Whether entry `entry` has an application in container query units,
/// which resolves per element.
pub fn hasScaled(rules: *const Rules, entry: u32) bool {
    return rules.has_container_units and rules.scaled_rules.isSet(rules.index.entries[entry].rule);
}

/// The contextual value that an application's `value` names, which has
/// `contextual_value` set.
pub fn contextualOf(rules: *const Rules, value: u32) Contextual {
    return rules.contextual[value & ~contextual_value];
}

/// Whether one of `entries` has a value that reads an attribute of the
/// element, or its place among its siblings.
pub fn readsAttributes(rules: *const Rules, entries: []const u32) bool {
    for (entries) |entry| for (rules.applicationsOf(entry)) |application| {
        if (application.value & scaled_value != 0 or application.value & contextual_value == 0) continue;
        if (rules.contextualOf(application.value).needs.intersectWith(needs_of_one).count() != 0) return true;
    };
    return false;
}

/// Whether entry `entry` has a contextual application, or runs keyframes,
/// whose value may need the size of the window, which a resize changes.
pub fn needsViewport(rules: *const Rules, entry: u32) bool {
    return rules.has_environment and rules.viewport_rules.isSet(rules.index.entries[entry].rule);
}

/// Whether entry `entry` has a contextual application whose value may
/// need the element's color scheme or the desktop's accent, which a change
/// of the preferences changes.
pub fn needsScheme(rules: *const Rules, entry: u32) bool {
    return rules.has_environment and rules.scheme_rules.isSet(rules.index.entries[entry].rule);
}

/// Whether entry `entry` has a contextual application whose value may
/// need the size of the window, the element's color scheme or the
/// desktop's accent.
pub fn needsEnvironment(rules: *const Rules, entry: u32) bool {
    return rules.has_environment and rules.environment_rules.isSet(rules.index.entries[entry].rule);
}

/// Whether entry `entry` sets what a record of the element holds.
pub fn setsRecords(rules: *const Rules, entry: u32) bool {
    return rules.record_rules.isSet(rules.index.entries[entry].rule);
}

/// Whether `property` lives outside the element's columns and decor, in a
/// record: every property but those of the layout and paint columns and of
/// the decor that no record reads, the inherited ones, and the opacity, which
/// only the record of a transform reads. A property this list does not know
/// counts as one, which costs a restyle and errs on the safe side.
fn isRecordProperty(property: Style.Property) bool {
    return switch (property) {
        .align_main, .align_cross, .width, .height, .padding => false,
        .padding_top, .padding_right, .padding_bottom, .padding_left => false,
        .background, .gradient, .border_widths, .border_color, .radius, .shadow, .opacity => false,
        .border_top_width, .border_right_width, .border_bottom_width, .border_left_width => false,
        .radius_top_left, .radius_top_right, .radius_bottom_right, .radius_bottom_left => false,
        .color, .font_size, .font_weight, .line_height => false,
        else => true,
    };
}

/// The value in container query units that an application's `value`
/// names, which has `scaled_value` set.
pub fn scaledOf(rules: *const Rules, value: u32) query.Units.Scaled {
    return rules.scaled[value & ~scaled_value];
}

/// The custom properties the rule that entry `entry` belongs to declares.
pub fn customsOf(rules: *const Rules, entry: u32) []const CustomApplication {
    const run = rules.custom_runs[rules.index.entries[entry].rule];
    return rules.custom_applications[run.start..run.end];
}

/// Whether entry `entry` is of a rule inside `@scope`, whose ranks `ranksAt`
/// reads for an element.
pub fn isScoped(rules: *const Rules, entry: u32) bool {
    return rules.index.scopes.len != 0 and rules.index.scopeOf(rules.index.entries[entry].rule) != Index.none;
}

/// The container applications of the rule that entry `entry` belongs to.
pub fn containersOf(rules: *const Rules, entry: u32) []const ContainerApplication {
    const run = rules.container_runs[rules.index.entries[entry].rule];
    return rules.container_applications[run.start..run.end];
}

/// The user action states that those of `entries` require whose rules set a
/// property of `container_applications`, which no look stands for.
pub fn containmentStatesOf(rules: *const Rules, entries: []const u32) Input.States {
    var states: Input.States = .empty;
    for (entries) |entry| {
        if (rules.containersOf(entry).len != 0) states = states.unionWith(rules.index.entries[entry].requires);
    }
    return states;
}

/// Places the layers again for the media gates that `media_open` says are
/// open, and ranks each entry by its layer's new place. Returns whether a
/// place changed, after which every element is to be restyled. A change
/// of no gate in `layer_order.reach` changes no place.
pub fn placeLayers(rules: *Rules, media_open: []const bool) bool {
    const open: MediaOpen = .{ .gates = rules.gates.gates, .media_open = media_open };
    if (!rules.layer_order.place(open)) return false;
    rules.layer_order.writePlaces(rules.layers);
    rankLayers(&rules.wide, rules.index.entries, rules.layers, rules.ranks);
    if (rules.hasAgentRules()) rankLooks(rules.index.entries, rules.agent_start, rules.ranks);
    return true;
}

/// The layers of a sheet and each rule that names one, in the sheet's
/// order. A layer takes its place from the first rule that names it among
/// those that apply, its sublayers before it (css-cascade-5
/// §layer-ordering). Placing the layers again allocates nothing.
pub const LayerOrder = struct {
    /// For each layer, the layer it is inside. The implicit outermost
    /// layer, which holds the declarations in no layer, is first and is
    /// its own.
    parents: []const u32 = &.{},
    /// Each naming of a layer by a `@layer` rule that applies, in the
    /// sheet's order.
    namings: []const Naming = &.{},
    /// For each rule of the sheet, its layer.
    of_rule: []const u32 = &.{},
    /// For each layer, its place in the order.
    places: []u32 = &.{},
    /// The bits of the gates around a naming that sits behind a media
    /// gate, which a change of the layer order needs one of to flip.
    reach: u64 = 0,
    /// Room for `place`: the first naming of each layer that applies, and
    /// the layers in the order of it.
    first: []u32 = &.{},
    sorted: []u32 = &.{},

    pub const Naming = struct {
        layer: u32,
        /// The innermost gate around the `@layer` rule, or `Gates.none`.
        gate: u32,
    };

    const unnamed = std.math.maxInt(u32);

    pub fn deinit(order: *LayerOrder, gpa: Allocator) void {
        gpa.free(order.parents);
        gpa.free(order.namings);
        gpa.free(order.of_rule);
        gpa.free(order.places);
        gpa.free(order.first);
        gpa.free(order.sorted);
        order.* = undefined;
    }

    /// Places each layer that a naming `open.isOpen(gate)` lets apply
    /// names. A layer that none names keeps its place. Returns whether a
    /// place changed.
    fn place(order: *LayerOrder, open: anytype) bool {
        @memset(order.first, unnamed);
        for (order.namings, 0..) |naming, i| {
            if (order.first[naming.layer] != unnamed) continue;
            if (naming.gate != query.Gates.none and !open.isOpen(naming.gate)) continue;
            order.first[naming.layer] = @intCast(i);
        }
        for (order.sorted, 0..) |*slot, i| slot.* = @intCast(i);
        std.sort.insertion(u32, order.sorted, @as([]const u32, order.first), isNamedBefore);
        var next: u32 = 0;
        var is_changed = false;
        order.placeLayer(0, &next, &is_changed);
        return is_changed;
    }

    fn isNamedBefore(first: []const u32, a: u32, b: u32) bool {
        return first[a] < first[b];
    }

    /// Gives each named layer under `layer`, and then `layer`, its place:
    /// sublayers first, in the order they were first named.
    fn placeLayer(order: *LayerOrder, layer: u32, next: *u32, is_changed: *bool) void {
        for (order.sorted) |child| {
            if (child == 0 or order.parents[child] != layer or order.first[child] == unnamed) continue;
            order.placeLayer(child, next, is_changed);
        }
        if (order.places[layer] != next.*) is_changed.* = true;
        order.places[layer] = next.*;
        next.* += 1;
    }

    /// Writes into `layers` the place of each rule's layer.
    fn writePlaces(order: *const LayerOrder, layers: []u32) void {
        for (layers, order.of_rule) |*slot, layer| slot.* = order.places[layer];
    }
};

/// Whether a gate's media gates, and those around it, are open, as the
/// window found them. A container gate leaves the layer order alone.
/// Whether every media gate from `gate` outward is open, as `media_open`
/// says by gate, a shut one where it says nothing.
pub fn isMediaOpen(gates: *const query.Gates, media_open: []const bool, gate: u32) bool {
    return (MediaOpen{ .gates = gates.gates, .media_open = media_open }).isOpen(gate);
}

const MediaOpen = struct {
    gates: []const query.Gates.Gate,
    media_open: []const bool,

    pub fn isOpen(open: MediaOpen, gate: u32) bool {
        var at = gate;
        while (at != query.Gates.none) : (at = open.gates[at].parent) {
            if (open.gates[at].kind == .media and (at >= open.media_open.len or !open.media_open[at])) return false;
        }
        return true;
    }
};

/// The element whose style ranks are read for, and the window it is in.
/// An entry of a rule inside `@scope` ranks by how near its scoping root
/// stands to the element.
pub const Subject = struct {
    core: *const Core,
    element: tree.Element,
    /// Its writing mode and its direction, in a sheet that follows them.
    flow: logical.Flow = .initial,
};

/// The ranks of entry `entry` where it matches `subject`, with the
/// proximity of the scoping root for an entry inside `@scope`
/// (css-cascade-6 §cascade-proximity). With no subject, those `ranks`
/// keeps. Inline for a sheet with no `@scope`; `scopedRanksAt` stays out
/// of line so that its callers stay small enough to inline.
pub inline fn ranksAt(rules: *const Rules, entry: u32, subject: ?*const Subject) Ranks {
    if (rules.index.scopes.len == 0) return rules.ranks[entry];
    return rules.scopedRanksAt(entry, subject);
}

noinline fn scopedRanksAt(rules: *const Rules, entry: u32, subject: ?*const Subject) Ranks {
    const ranks = rules.ranks[entry];
    if (rules.index.scopeOf(rules.index.entries[entry].rule) == Index.none) return ranks;
    const at = subject orelse return ranks;
    var context: check.Context = .init(at.core, &rules.index);
    const steps = context.proximityOf(entry, at.element) orelse return ranks;
    return ranks.near(steps);
}

/// The innermost gate around the rule of entry `entry`, or `Gates.none`.
pub fn gateOf(rules: *const Rules, entry: u32) u32 {
    if (rules.gates.of_rule.len == 0) return query.Gates.none;
    return rules.gates.of_rule[rules.index.entries[entry].rule];
}

/// The chains of the gates that what entry `entry` applies depends on: its own,
/// and where it names a `@position-try` rule, those of all such rules.
pub fn reachOf(rules: *const Rules, entry: u32) u64 {
    const own = rules.gates.chainOf(rules.index.entries[entry].rule);
    if (rules.position_try_reach == 0) return own;
    for (rules.applicationsOf(entry)) |application| {
        if (application.property == .position_try_fallbacks) return own | rules.position_try_reach;
    }
    return own;
}

/// The specificity of a selector as `Rank` holds it.
pub fn packSpecificity(specificity: css_selector.Specificity) u24 {
    const a: u24 = @min(specificity.a, 255);
    const b: u24 = @min(specificity.b, 255);
    const c: u24 = @min(specificity.c, 255);
    return (a << 16) | (b << 8) | c;
}

const Builder = struct {
    gpa: Allocator,
    sheet: *const Sheet,
    index: *const Index,
    /// The first rule of the user agent origin, as `Rules.agent_start`.
    agent_start: u32,
    /// For each rule, whether it applies, the layer it is in, and its
    /// layer's place.
    is_live: []bool = &.{},
    /// For each rule, whether it is inside `@starting-style`.
    starting: std.bit_set.Dynamic = .{},
    /// The properties that a keyframe or a starting style may take from the
    /// element or from the one around it.
    taken: std.EnumSet(Style.Property) = .empty,
    layer_nodes: []u32 = &.{},
    layers: []u32 = &.{},
    wide: Wide = .{},
    /// The name of each layer within its parent, empty for an anonymous
    /// one, and its parent, the implicit outermost one first.
    layer_names: std.ArrayList([]const u8) = .empty,
    layer_parents: std.ArrayList(u32) = .empty,
    namings: std.ArrayList(LayerOrder.Naming) = .empty,
    layer_order: LayerOrder = .{},
    ranks: []Ranks = &.{},
    /// For each rule, the largest specificity among its selectors, as `&`
    /// in the rules inside it counts it.
    rule_specificity: []css_selector.Specificity = &.{},
    runs: []Sheet.Range = &.{},
    applications: std.ArrayList(Application) = .empty,
    values: std.ArrayList(Style.Value) = .empty,
    corner_radii: Radii = .{},
    scaled: std.ArrayList(query.Units.Scaled) = .empty,
    scaled_rules: std.bit_set.Dynamic = .{},
    /// The plan of each argument of each `min()` and `max()` of container
    /// query units, which a `ChoicePlan` names a run of.
    choice_args: std.ArrayList(ScaledPlan) = .empty,
    contextual: std.ArrayList(Contextual) = .empty,
    viewport_rules: std.bit_set.Dynamic = .{},
    /// Whether a custom property's value holds a viewport length, which a
    /// `var()` may take.
    has_viewport_customs: bool = false,
    scheme_rules: std.bit_set.Dynamic = .{},
    /// Whether a custom property's value holds a system color or
    /// `light-dark()`, which a `var()` may take.
    has_scheme_customs: bool = false,
    /// Whether a custom property's value holds a container query unit.
    has_container_customs: bool = false,
    /// Whether one counts the element's siblings.
    has_sibling_customs: bool = false,
    has_container_units: bool = false,
    /// What `Rules.measured` is, and what finds it.
    measured: Needs = .empty,
    measuring: Measured.Finder = .{},
    /// Whether a declaration names a trim of `white-space-trim`. Where none
    /// does, the `none` that `white-space` resets it to applies nothing.
    is_trimming: bool = false,
    /// Whether the sheet names an anchor, without which no element's own
    /// alignment reads word for word.
    is_anchoring: bool = false,
    /// Whether a declaration aligns the last line of a block by itself. Where
    /// none does, the `auto` that `text-align` resets it to applies nothing.
    aligns_last: bool = false,
    /// Whether a declaration sets a part of the border image, which `border`
    /// then resets.
    has_border_image: bool = false,
    /// Whether a declaration sets a part of the mask's border, which `mask`
    /// then resets.
    has_mask_border: bool = false,
    /// Whether the sheet names `grid-lanes`, without which no container
    /// reads its font size for `fit-tolerance`.
    names_lanes: bool = false,
    has_control_colors: bool = false,
    has_color_scheme: bool = false,
    keyframe_needs: Needs = .empty,
    /// Those of `Motions.Stepped.flips` that a keyframe declares.
    framed_flips: Motions.Stepped.Set = .empty,
    starting_needs: Needs = .empty,
    record_rules: std.bit_set.Dynamic = .{},
    skipped: std.ArrayList(Skipped) = .empty,
    one_class: ?OneClass = null,
    gates: query.Gates.Builder,
    /// For each rule, the innermost gate around it.
    of_rule: []u32 = &.{},
    containers: std.ArrayList(ContainerApplication) = .empty,
    container_runs: []Sheet.Range = &.{},
    customs: std.ArrayList(CustomApplication) = .empty,
    custom_runs: []Sheet.Range = &.{},
    starting_runs: []Sheet.Range = &.{},
    starting_custom_runs: []Sheet.Range = &.{},

    fn deinitScratch(b: *Builder) void {
        b.choice_args.deinit(b.gpa);
        b.gpa.free(b.is_live);
        b.gpa.free(b.layer_nodes);
        b.gpa.free(b.rule_specificity);
        b.layer_names.deinit(b.gpa);
        b.layer_parents.deinit(b.gpa);
        b.namings.deinit(b.gpa);
        b.gates.deinit();
        b.measuring.deinit(b.gpa);
    }

    fn deinitOutput(b: *Builder) void {
        b.corner_radii.deinit(b.gpa);
        b.gpa.free(b.layers);
        b.wide.deinit(b.gpa);
        b.gpa.free(b.ranks);
        b.layer_order.deinit(b.gpa);
        b.gpa.free(b.runs);
        b.gpa.free(b.of_rule);
        b.gpa.free(b.container_runs);
        b.gpa.free(b.custom_runs);
        b.gpa.free(b.starting_runs);
        b.gpa.free(b.starting_custom_runs);
        b.customs.deinit(b.gpa);
        b.applications.deinit(b.gpa);
        b.values.deinit(b.gpa);
        b.scaled.deinit(b.gpa);
        b.scaled_rules.deinit(b.gpa);
        b.contextual.deinit(b.gpa);
        b.viewport_rules.deinit(b.gpa);
        b.scheme_rules.deinit(b.gpa);
        b.record_rules.deinit(b.gpa);
        b.starting.deinit(b.gpa);
        b.skipped.deinit(b.gpa);
        b.containers.deinit(b.gpa);
        if (b.one_class) |*one| one.deinit(b.gpa);
    }

    /// An at-rule or style rule whose block is open, and what held outside
    /// it.
    const Open = struct { end: u32, layer: u32, is_live: bool, is_starting: bool, gate: u32 };

    /// Finds the layer of each rule, whether it can apply, and the gate
    /// around it.
    fn findContexts(b: *Builder) Allocator.Error!void {
        const rules = b.sheet.rules;
        b.is_live = try b.gpa.alloc(bool, rules.len);
        b.starting = try .initEmpty(b.gpa, rules.len);
        b.layer_nodes = try b.gpa.alloc(u32, rules.len);
        b.layers = try b.gpa.alloc(u32, rules.len);
        b.of_rule = try b.gpa.alloc(u32, rules.len);
        try b.layer_names.append(b.gpa, "");
        try b.layer_parents.append(b.gpa, 0);
        var open: std.ArrayList(Open) = .empty;
        defer open.deinit(b.gpa);
        var decider: SupportsDecider = .{ .gpa = b.gpa };
        var layer: u32 = 0;
        var is_live = true;
        var is_starting = false;
        var gate: u32 = query.Gates.none;
        for (rules, 0..) |rule, i| {
            while (open.items.len > 0 and open.items[open.items.len - 1].end <= i) {
                const closed = open.pop().?;
                layer = closed.layer;
                is_live = closed.is_live;
                is_starting = closed.is_starting;
                gate = closed.gate;
            }
            b.layer_nodes[i] = layer;
            b.is_live[i] = is_live;
            b.starting.setValue(i, is_starting);
            b.of_rule[i] = gate;
            var inner_layer = layer;
            var inner_live = is_live;
            var inner_starting = is_starting;
            var inner_gate = gate;
            if (rule.kind == .at) switch (rule.at) {
                // A layer inside a group rule whose condition is false takes
                // no place in the layer order (§layer-ordering).
                .layer => if (!is_live) {} else if (rule.block == null) {
                    try b.declareLayers(layer, rule.prelude, gate);
                } else {
                    inner_layer = try b.enterLayer(layer, rule.prelude, gate);
                },
                .media => if (is_live) {
                    inner_gate = try b.gates.addMedia(b.sheet, rule.prelude, gate);
                },
                .container => if (is_live) {
                    inner_gate = try b.gates.addContainer(b.sheet, rule.prelude, gate);
                },
                .supports => if (is_live) {
                    inner_live = query.Gates.decideSupports(b.sheet, rule.prelude, &decider);
                    if (decider.failure) |failure| return failure;
                },
                // What is inside applies, to the style an element's
                // transitions start from alone.
                .starting_style => inner_starting = true,
                // What is inside applies in its scope, which matching
                // decides, unless the prelude does not parse.
                .scope => inner_live = is_live and isValidScope(b.index, @intCast(i)),
                else => inner_live = false,
            };
            // A group rule nested in a style rule applies the declarations
            // directly inside it in its own context (CSS Nesting
            // §nested-group-rules).
            if (b.index.nested_groups.isSet(i)) {
                b.layer_nodes[i] = inner_layer;
                b.is_live[i] = inner_live;
                b.starting.setValue(i, inner_starting);
                b.of_rule[i] = inner_gate;
            }
            if (rule.end > i + 1) {
                try open.append(b.gpa, .{ .end = rule.end, .layer = layer, .is_live = is_live, .is_starting = is_starting, .gate = gate });
                layer = inner_layer;
                is_live = inner_live;
                is_starting = inner_starting;
                gate = inner_gate;
            }
        }
        try b.orderLayers();
    }

    /// Whether `@scope` rule `rule` has a prelude that parsed.
    fn isValidScope(index: *const Index, rule: u32) bool {
        for (index.scopes) |known| {
            if (known.rule == rule) return !known.is_invalid;
        }
        return false;
    }

    /// Takes the layers and their namings as a `LayerOrder`, and places them
    /// with every media gate shut, as before the window is first seen, so that
    /// each gate the window finds open places them again.
    fn orderLayers(b: *Builder) Allocator.Error!void {
        const count = b.layer_parents.items.len;
        const order = &b.layer_order;
        order.places = try b.gpa.alloc(u32, count);
        @memset(order.places, 0);
        order.first = try b.gpa.alloc(u32, count);
        order.sorted = try b.gpa.alloc(u32, count);
        const shut: MediaOpen = .{ .gates = b.gates.gates.items, .media_open = &.{} };
        for (b.namings.items) |naming| {
            if (naming.gate != query.Gates.none and !shut.isOpen(naming.gate)) order.reach |= b.gates.gates.items[naming.gate].chain;
        }
        order.parents = try b.layer_parents.toOwnedSlice(b.gpa);
        order.namings = try b.namings.toOwnedSlice(b.gpa);
        order.of_rule = b.layer_nodes;
        b.layer_nodes = &.{};
        _ = order.place(shut);
        order.writePlaces(b.layers);
    }

    /// The layer named `name` inside `parent`, added when it is new, and
    /// a naming of it behind `gate`. An empty name is an anonymous layer,
    /// always new.
    fn layerIn(b: *Builder, parent: u32, name: []const u8, gate: u32) Allocator.Error!u32 {
        try b.namings.ensureUnusedCapacity(b.gpa, 1);
        const found: ?u32 = if (name.len == 0) null else for (b.layer_parents.items, b.layer_names.items, 0..) |up, known, i| {
            if (i != 0 and up == parent and std.mem.eql(u8, known, name)) break @as(u32, @intCast(i));
        } else null;
        const layer: u32 = found orelse added: {
            try b.layer_names.ensureUnusedCapacity(b.gpa, 1);
            try b.layer_parents.append(b.gpa, parent);
            b.layer_names.appendAssumeCapacity(name);
            break :added @intCast(b.layer_parents.items.len - 1);
        };
        b.namings.appendAssumeCapacity(.{ .layer = layer, .gate = gate });
        return layer;
    }

    /// The layer a `@layer` block's prelude names inside `parent`: a name
    /// of segments joined by `.`, or none for an anonymous layer.
    fn enterLayer(b: *Builder, parent: u32, prelude: Sheet.Range, gate: u32) Allocator.Error!u32 {
        var names: LayerNames = .{ .sheet = b.sheet, .at = prelude.start, .end = prelude.end };
        var layer = parent;
        var segments: u32 = 0;
        while (names.next()) |segment| : (segments += 1) {
            if (segment.starts_name and segments > 0) break;
            layer = try b.layerIn(layer, segment.text, gate);
        }
        if (segments == 0) layer = try b.layerIn(parent, "", gate);
        return layer;
    }

    /// Adds the layers a `@layer` statement names, `@layer a, b.c;`,
    /// inside `parent`, in order, so that they take their places before any
    /// block names them.
    fn declareLayers(b: *Builder, parent: u32, prelude: Sheet.Range, gate: u32) Allocator.Error!void {
        var names: LayerNames = .{ .sheet = b.sheet, .at = prelude.start, .end = prelude.end };
        var layer = parent;
        while (names.next()) |segment| {
            if (segment.starts_name) layer = parent;
            layer = try b.layerIn(layer, segment.text, gate);
        }
    }

    /// Gives each entry of the index its ranks.
    fn rankEntries(b: *Builder) Allocator.Error!void {
        const rules = b.sheet.rules;
        b.rule_specificity = try b.gpa.alloc(css_selector.Specificity, rules.len);
        @memset(b.rule_specificity, .{});
        // A rule comes after the rule it is nested in, so its `&` finds the
        // specificity of that rule worked out.
        const parts = b.sheet.selectors;
        for (rules, 0..) |rule, r| {
            if (rule.kind != .style) continue;
            var at = rule.selectors.start;
            while (at < rule.selectors.end) : (at = parts[at].complex.end) {
                // `&` stands for `:is()` of the rule's selectors, which
                // drops one of a pseudo-element (CSS Nesting §nest-selector).
                if (namesPseudoElement(parts, at)) continue;
                b.rule_specificity[r] = b.rule_specificity[r].max(b.specificityOf(@intCast(r), at));
            }
        }
        b.ranks = try b.gpa.alloc(Ranks, b.index.entries.len);
        for (b.index.entries, b.ranks) |entry, *ranks| {
            // The position fallback origin is between the author's and that of
            // animations (css-anchor-position-1 §6.4). It is over the fields an
            // element sets itself, whose specificity is 0.
            if (entry.selector == Index.none) {
                ranks.* = .{
                    .normal = .{ .band = .attached, .specificity = 1 },
                    .important = .{ .band = .attached, .specificity = 1 },
                };
                continue;
            }
            // The declarations straight inside `@scope` are of
            // `:where(:scope)`, whose specificity is zero.
            const is_scope = rules[entry.rule].kind == .at and rules[entry.rule].at == .scope;
            const specificity = if (is_scope) 0 else packSpecificity(b.specificityOf(entry.rule, entry.selector));
            ranks.* = .{
                .normal = .{ .band = .author, .specificity = specificity },
                .important = .{ .band = .important, .specificity = specificity },
            };
        }
        if (b.layer_order.places.len > Wide.narrow_limit) {
            const count = b.index.entries.len;
            b.wide.specificities = try b.gpa.alloc(u24, count);
            b.wide.normal = try b.gpa.alloc(u64, count);
            b.wide.important = try b.gpa.alloc(u64, count);
            for (b.ranks, b.wide.specificities) |ranks, *slot| slot.* = ranks.normal.specificity;
        }
        rankLayers(&b.wide, b.index.entries, b.layers, b.ranks);
        // The rules of a look are of the user agent origin.
        if (b.agent_start < rules.len) rankLooks(b.index.entries, b.agent_start, b.ranks);
    }

    /// Whether the complex selector at `at` of `parts` names a
    /// pseudo-element of its subject.
    fn namesPseudoElement(parts: []const css_selector.Part, at: u32) bool {
        var i = at + 1;
        while (i < parts[at].complex.end) : (i = Index.partEnd(parts, i)) {
            if (parts[i] == .pseudo_element) return true;
        }
        return false;
    }

    /// The specificity of the complex selector at `part` of rule `rule`,
    /// with each `&` at its top, and the one a relative selector implies,
    /// counted as the rule around it.
    fn specificityOf(b: *const Builder, rule: u32, part: u32) css_selector.Specificity {
        const parts = b.sheet.selectors;
        const own = parts[part].complex.specificity;
        const parent = b.index.parents[rule];
        if (parent == Index.none) return own;
        var nests: u32 = @intFromBool(b.index.isRelative(part));
        var i = part + 1;
        while (i < parts[part].complex.end) : (i = Index.partEnd(parts, i)) {
            if (parts[i] == .nesting) nests += 1;
        }
        const nest = b.rule_specificity[parent];
        var total = withNested(parts, part, nest);
        for (0..nests) |_| total = total.add(nest);
        return total;
    }

    /// The specificity of the complex selector at `at` of `parts`, with
    /// each `&` inside the argument of one of its pseudo-classes counted as
    /// `nest`: such a pseudo-class counts its most specific argument, as
    /// `:is()` does, and `&` there stands for the rule around it (CSS
    /// Nesting §nest-selector, Selectors 4 §specificity-rules). `:where()`
    /// counts nothing whatever it holds.
    fn withNested(parts: []const css_selector.Part, at: u32, nest: css_selector.Specificity) css_selector.Specificity {
        var total = parts[at].complex.specificity;
        var i = at + 1;
        while (i < parts[at].complex.end) : (i = Index.partEnd(parts, i)) {
            const pseudo = switch (parts[i]) {
                .pseudo_class => |pseudo| pseudo,
                else => continue,
            };
            if (pseudo.kind == .where or pseudo.end == i + 1) continue;
            var parsed: css_selector.Specificity = .{};
            var nested: css_selector.Specificity = .{};
            var argument = i + 1;
            while (argument < pseudo.end) : (argument = parts[argument].complex.end) {
                parsed = parsed.max(parts[argument].complex.specificity);
                nested = nested.max(withNested(parts, argument, nest).add(nestsAt(parts, argument, nest)));
            }
            total = .{ .a = total.a - parsed.a, .b = total.b - parsed.b, .c = total.c - parsed.c };
            total = total.add(nested);
        }
        return total;
    }

    /// What the `&` at the top of the complex selector at `at` add, each
    /// counted as `nest`.
    fn nestsAt(parts: []const css_selector.Part, at: u32, nest: css_selector.Specificity) css_selector.Specificity {
        var total: css_selector.Specificity = .{};
        var i = at + 1;
        while (i < parts[at].complex.end) : (i = Index.partEnd(parts, i)) {
            if (parts[i] == .nesting) total = total.add(nest);
        }
        return total;
    }

    /// What each declaration of a rule that applies does, in the order of
    /// each style rule's applications.
    const Plan = union(enum) {
        skip: Skipped.Reason,
        keyword: Style.Value,
        /// Read by the class at this index of the sheet of one class for
        /// each declaration.
        class: u32,
        /// A declaration that makes an element a query container.
        container: ContainerApplication,
        /// A value in container query units, read by these classes.
        scaled: ScaledPlan,
        /// A value of `min()` or `max()` of values in container query
        /// units, each argument read by the classes at its place in
        /// `choice_args`.
        choice: ChoicePlan,
        /// A value with a `var()`, which only the element can substitute.
        contextual,
        /// `all` with a CSS-wide keyword, which every property takes.
        all: Style.Value,
    };

    /// The class of a value in container query units with each unit at
    /// nothing, and by `query.Units.Basis`, the class with that size at
    /// 100 pixels, or null for a size it has no unit of.
    const ScaledPlan = struct {
        base: u32,
        probes: [4]?u32,
    };

    const ChoicePlan = struct {
        op: @FieldType(query.Units.Scaled.Choice, "op"),
        args: Sheet.Range,
    };

    /// Reads every declaration of a rule that applies into applications,
    /// rule by rule.
    fn readValues(b: *Builder) Allocator.Error!void {
        const sheet = b.sheet;
        const plans = try b.gpa.alloc(Plan, sheet.declarations.len);
        defer b.gpa.free(plans);
        var text: std.Io.Writer.Allocating = .init(b.gpa);
        defer text.deinit();
        var classes_len: u32 = 0;
        for (sheet.rules, 0..) |rule, r| {
            if (rule.kind != .nested_declarations and !b.index.hasDeclarations(@intCast(r))) continue;
            for (rule.declarations.start..rule.declarations.end) |d| {
                plans[d] = try b.plan(@intCast(r), sheet.declarations[d], &text.writer, &classes_len);
            }
        }
        const one_class_source = text.toOwnedSliceSentinel(0) catch return error.OutOfMemory;
        var one_class_kept = false;
        defer if (!one_class_kept) b.gpa.free(one_class_source);

        var one_class: ?Sheet = Sheet.parse(b.gpa, one_class_source, null) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Values copied whole from a sheet that parsed parse again, so
            // this would be a fault of the copy. Every value it holds then
            // reads as unmapped.
            error.ParseCss => null,
        };
        errdefer if (one_class) |*parsed| parsed.deinit(b.gpa);
        var compiled: ?classes.Compiled = if (one_class) |*parsed| try classes.compile(b.gpa, parsed) else null;
        if (one_class) |parsed| {
            b.one_class = .{ .sheet = parsed, .compiled = compiled.? };
            one_class_kept = true;
            compiled = b.one_class.?.compiled;
        }
        const reasons = try b.gpa.alloc(?Skipped.Reason, classes_len);
        defer b.gpa.free(reasons);
        @memset(reasons, if (compiled == null) .value else null);
        if (compiled) |c| {
            for (c.unmapped) |unmapped| {
                if (unmapped.declaration >= classes_len) continue;
                reasons[unmapped.declaration] = switch (unmapped.reason) {
                    .property, .look => .property,
                    .value => .value,
                    .context => .context,
                };
            }
        }

        b.runs = try b.gpa.alloc(Sheet.Range, sheet.rules.len);
        @memset(b.runs, .empty);
        b.container_runs = try b.gpa.alloc(Sheet.Range, sheet.rules.len);
        @memset(b.container_runs, .empty);
        b.custom_runs = try b.gpa.alloc(Sheet.Range, sheet.rules.len);
        @memset(b.custom_runs, .empty);
        b.scaled_rules = try .initEmpty(b.gpa, sheet.rules.len);
        b.viewport_rules = try .initEmpty(b.gpa, sheet.rules.len);
        b.scheme_rules = try .initEmpty(b.gpa, sheet.rules.len);
        b.record_rules = try .initEmpty(b.gpa, sheet.rules.len);
        for (sheet.declarations) |d| {
            if (isTrimming(sheet, d)) b.is_trimming = true;
            if (!b.is_anchoring and anchors.isAnchoring(sheet, d)) b.is_anchoring = true;
            if (isAligningLast(sheet, d)) b.aligns_last = true;
            if (d.property.startsWith("border-image")) b.has_border_image = true;
            if (d.property.startsWith("mask-border")) b.has_mask_border = true;
            if (!b.names_lanes and isNamingLanes(sheet, d)) b.names_lanes = true;
            if (d.property != .custom) continue;
            const needs = needsOf(sheet.tokens[d.value.start..d.value.end], sheet.source, .color);
            if (needs.contains(.viewport)) b.has_viewport_customs = true;
            if (needs.contains(.scheme)) b.has_scheme_customs = true;
            if (needs.contains(.container)) b.has_container_customs = true;
            if (needs.contains(.siblings)) b.has_sibling_customs = true;
        }
        var names_layer = false;
        for (sheet.rules, 0..) |rule, r| {
            if (rule.kind == .at and rule.at == .keyframes) names_layer = namesLayer(sheet, @intCast(r));
            if (rule.kind != .keyframe) continue;
            b.keyframe_needs.setUnion(b.widened(needsOfKeyframe(sheet, rule)));
            for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| b.noteTaken(d);
            try b.addKeyframeSteps(rule, names_layer);
        }
        for (sheet.rules, 0..) |rule, r| {
            if (b.index.hasDeclarations(@intCast(r))) {
                const start: u32 = @intCast(b.applications.items.len);
                const containers_start: u32 = @intCast(b.containers.items.len);
                const customs_start: u32 = @intCast(b.customs.items.len);
                const scaled_start = b.scaled.items.len;
                const skipped_start = b.skipped.items.len;
                try b.apply(plans, reasons, compiled, rule.declarations);
                var inside = sheet.children(@intCast(r));
                while (inside.next()) |child| {
                    if (sheet.rules[child].kind == .nested_declarations) try b.apply(plans, reasons, compiled, sheet.rules[child].declarations);
                }
                if (b.scaled.items.len != scaled_start) b.scaled_rules.set(r);
                for (b.applications.items[start..]) |application| {
                    if (isRecordProperty(application.property) or b.needsRecord(application)) b.record_rules.set(r);
                    if (application.value & scaled_value != 0 or application.value & contextual_value == 0) continue;
                    const needs = b.contextual.items[application.value & ~contextual_value].needs;
                    if (needs.contains(.viewport) or (needs.contains(.customs) and b.has_viewport_customs)) b.viewport_rules.set(r);
                    if (needs.contains(.scheme) or (needs.contains(.customs) and b.has_scheme_customs)) b.scheme_rules.set(r);
                    if (needs.contains(.container)) b.scaled_rules.set(r);
                }
                if (!b.index.generated.isEmpty()) {
                    const needs = b.needsOfUnmapped(@intCast(r));
                    if (needs.contains(.viewport)) b.viewport_rules.set(r);
                    if (needs.contains(.scheme)) b.scheme_rules.set(r);
                }
                const measured = try b.measuredBy(@intCast(r));
                if (measured.contains(.viewport)) b.viewport_rules.set(r);
                if (measured.contains(.container)) b.scaled_rules.set(r);
                b.measured.setUnion(measured);
                if (b.keyframe_needs.count() != 0 and b.runsKeyframes(@intCast(r))) {
                    if (b.keyframe_needs.contains(.viewport)) b.viewport_rules.set(r);
                    if (b.keyframe_needs.contains(.scheme)) b.scheme_rules.set(r);
                    if (b.keyframe_needs.contains(.container)) b.scaled_rules.set(r);
                }
                if (b.scaled_rules.isSet(r)) b.has_container_units = true;
                for (b.containers.items[containers_start..]) |application| {
                    if (application.sets_kind or application.sets_contain or application.sets_visibility or application.sets_trim) b.record_rules.set(r);
                }
                b.runs[r] = .{ .start = start, .end = @intCast(b.applications.items.len) };
                b.container_runs[r] = .{ .start = containers_start, .end = @intCast(b.containers.items.len) };
                b.custom_runs[r] = .{ .start = customs_start, .end = @intCast(b.customs.items.len) };
                if (b.starting.isSet(r) and b.is_live[r]) try b.skipStarting(@intCast(r), skipped_start);
            } else if (rule.kind == .at and rule.at == .page) {
                // `@page` holds declarations of the page, which zui has not.
                for (rule.declarations.start..rule.declarations.end) |d| try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = .condition });
            }
        }
        if (b.starting.count() != 0) try b.partStarting();
        b.markPositionTries();
        std.mem.sort(Skipped, b.skipped.items, {}, skippedBefore);
    }

    /// Skips every declaration of rule `r`, which is inside `@starting-style`, in
    /// the place of those skipped from `start` on, for `Motions` to read.
    fn skipStarting(b: *Builder, r: u32, start: usize) Allocator.Error!void {
        b.skipped.shrinkRetainingCapacity(start);
        const rule = b.sheet.rules[r];
        for (rule.declarations.start..rule.declarations.end) |d| try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = .starting });
        var inside = b.sheet.children(r);
        while (inside.next()) |child| {
            const nested = b.sheet.rules[child];
            if (nested.kind != .nested_declarations) continue;
            for (nested.declarations.start..nested.declarations.end) |d| try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = .starting });
        }
    }

    /// Takes what the rules inside `@starting-style` apply out of the style of an
    /// element, and keeps it in the runs of a starting style.
    fn partStarting(b: *Builder) Allocator.Error!void {
        b.starting_runs = try b.gpa.dupe(Sheet.Range, b.runs);
        b.starting_custom_runs = try b.gpa.dupe(Sheet.Range, b.custom_runs);
        var starts = b.starting.iterator(.{});
        while (starts.next()) |r| {
            b.runs[r] = .empty;
            b.custom_runs[r] = .empty;
            b.container_runs[r] = .empty;
            b.record_rules.unset(r);
        }
    }

    /// Marks each rule that names `@position-try` rules as one that needs the
    /// size of the window or of a container where one of those does, since a
    /// change of that restyles only the elements whose own rules need it.
    fn markPositionTries(b: *Builder) void {
        var needs_viewport = false;
        var needs_container = false;
        for (b.index.positionTries()) |entry| {
            needs_viewport = needs_viewport or b.viewport_rules.isSet(entry.rule);
            needs_container = needs_container or b.scaled_rules.isSet(entry.rule);
        }
        if (!needs_viewport and !needs_container) return;
        for (b.runs, 0..) |run, r| for (b.applications.items[run.start..run.end]) |application| {
            if (application.property != .position_try_fallbacks) continue;
            if (needs_viewport) b.viewport_rules.set(r);
            if (needs_container) b.scaled_rules.set(r);
        };
    }

    /// Why the cascade applies no `hyphenate-limit-chars` and no
    /// `hyphenate-character`, which a restyle reads from the sheet: `custom`
    /// for a valid value and `value` for any other, or null where `d` declares
    /// neither. Out of line, as few declarations map to no field.
    noinline fn skipOfHyphenation(b: *const Builder, d: Sheet.Declaration, value: []const Token) ?Skipped.Reason {
        const which = properties.Hyphenation.of(d.property) orelse return null;
        return if (hyphenation.isValid(which, value, b.sheet.source)) .custom else .value;
    }

    /// Notes what the value of `d`, a declaration of a keyframe or of a starting
    /// style, may take from the element or from what it inherits.
    fn noteTaken(b: *Builder, d: Sheet.Declaration) void {
        const name = d.property.text() orelse return;
        const tokens = b.sheet.tokens[d.value.start..d.value.end];
        if (needsOfMoved(b.sheet, d).contains(.color)) b.taken.insert(.color);
        // A `var()` may make the value `unset`. A change of the color that an
        // element inherits restyles it without a note.
        if (css_values.hasVar(tokens, b.sheet.source)) for (Style.propertiesOf(name)) |property| {
            if (property.isInherited() and property != .color) b.taken.insert(property);
        };
        for (tokens) |token| {
            if (token.tag != .ident or Style.Value.keyword(token.loc.slice(b.sheet.source)) == null) continue;
            b.taken.setUnion(if (std.mem.eql(u8, name, "all")) .full else .initMany(Style.propertiesOf(name)));
        }
    }

    /// What the declaration `d` of rule `r` does, writing it to `text` as
    /// a class of its own when `css.compile` reads its value.
    fn plan(b: *Builder, r: u32, d: Sheet.Declaration, text: *std.Io.Writer, classes_len: *u32) Allocator.Error!Plan {
        // A nested_declarations rule applies where the style rule around it
        // does.
        if (!b.is_live[r]) return .{ .skip = .condition };
        if (b.starting.isSet(r)) {
            b.noteTaken(d);
            b.starting_needs.setUnion(b.widened(needsOfMoved(b.sheet, d)));
        }
        if (b.sheet.rules[r].at == .position_try) if (anchors.skipOfPositionTry(d)) |reason| return .{ .skip = reason };
        if (d.property == .custom) return .{ .skip = if (areSubstitutionsWhole(b.sheet.tokens[d.value.start..d.value.end], b.sheet.source)) .custom else .value };
        if (isColorScheme(d)) {
            const value = b.sheet.tokens[d.value.start..d.value.end];
            const is_keyword = value.len == 1 and value[0].tag == .ident and Style.Value.keyword(value[0].loc.slice(b.sheet.source)) != null;
            const is_valid = is_keyword or css_values.hasVar(value, b.sheet.source) or color_scheme.isValid(value, b.sheet.source);
            if (is_valid) b.has_color_scheme = true;
            return .{ .skip = if (is_valid) .custom else .value };
        }
        if (isControlColor(d)) {
            const is_valid = isValidControlColor(b.sheet.tokens[d.value.start..d.value.end], b.sheet.source);
            if (is_valid) b.has_control_colors = true;
            return .{ .skip = if (is_valid) .custom else .value };
        }
        if (containerOf(b.sheet, d)) |found| return found;
        if (d.property.text()) |name| if (std.mem.eql(u8, name, "all")) {
            // `all` takes only the CSS-wide keywords, and resets every
            // property but `direction`, `unicode-bidi` and custom ones
            // (css-cascade-5 §all-shorthand).
            const value = b.sheet.tokens[d.value.start..d.value.end];
            if (value.len == 1 and value[0].tag == .ident) {
                if (Style.Value.keyword(value[0].loc.slice(b.sheet.source))) |keyword| return .{ .all = keyword };
            }
            return .{ .skip = if (css_values.hasVar(value, b.sheet.source)) .context else .value };
        };
        const value = b.sheet.tokens[d.value.start..d.value.end];
        // A view transition reads these from the sheet when it starts, so
        // the cascade applies none but the name, which makes its element a
        // stacking context.
        if (properties.Transition.of(d.property)) |which| if (which != .name) {
            return .{ .skip = if (which.isValid(value, b.sheet.source)) .custom else .value };
        };
        const mapping = properties.mapping(d.property) orelse {
            // `user-select` maps to no field, so it is looked for here,
            // where a declaration that maps to one never comes, and so
            // are the properties of hyphenation.
            if (!isUserSelect(d)) return .{ .skip = b.skipOfHyphenation(d, value) orelse .property };
            const is_valid = user_select.valueOf(value, b.sheet.source) != null;
            return .{ .skip = if (is_valid) .custom else .value };
        };
        if (value.len == 1 and value[0].tag == .ident) {
            const word = value[0].loc.slice(b.sheet.source);
            if (Style.Value.keyword(word)) |keyword| return .{ .keyword = keyword };
            if (std.mem.startsWith(u8, mapping.property, "text-align") and tokenizer.eqlKeyword(word, "match-parent")) return .{ .keyword = .match_parent };
            // `bolder` and `lighter` step from the inherited weight, and
            // `smaller` and `larger` are of the parent's font size.
            if (std.mem.eql(u8, mapping.property, "font-weight") and needsOf(value, b.sheet.source, .font_weight).count() != 0) return .contextual;
            if (std.mem.eql(u8, mapping.property, "font-size") and needsOf(value, b.sheet.source, .font_size).count() != 0) return .contextual;
            // `from-font` is what the element's font measures.
            if (std.mem.eql(u8, mapping.property, "font-size-adjust") and needsOf(value, b.sheet.source, .font_size_adjust).count() != 0) return .contextual;
        }
        if (css_values.hasVar(value, b.sheet.source)) return if (areSubstitutionsWhole(value, b.sheet.source)) .contextual else .{ .skip = .value };
        if (query.Units.find(b.sheet, d.value)) |found| {
            // `min()` and `max()` of a container's size are no blend of
            // its sizes, but each of their arguments may be one.
            // Any other value waits for the element.
            if (!found.is_affine) return if (try b.planChoice(d, text, classes_len)) |choice| .{ .choice = choice } else .contextual;
            var scaled: ScaledPlan = .{ .base = try b.writeClass(d, null, text, classes_len), .probes = @splat(null) };
            var bases = found.bases.iterator();
            while (bases.next()) |basis| scaled.probes[@backingInt(basis)] = try b.writeClass(d, basis, text, classes_len);
            return .{ .scaled = scaled };
        }
        return .{ .class = try b.writeClass(d, null, text, classes_len) };
    }

    /// Writes declaration `d` to `text` as a class of its own, with its
    /// container query units in pixels as `query.Units.writeValue` writes
    /// them for `probe`, and returns the class's index.
    fn writeClass(b: *Builder, d: Sheet.Declaration, probe: ?query.Units.Basis, text: *std.Io.Writer, classes_len: *u32) Allocator.Error!u32 {
        return b.writeClassOf(d, d.value, probe, text, classes_len);
    }

    /// Plans declaration `d` whose value is one `min()` or `max()` whose
    /// arguments are each a blend of container query units: a class of
    /// each argument for each of its sizes, as `ScaledPlan` has for a
    /// whole value. Null for a value of another shape.
    fn planChoice(b: *Builder, d: Sheet.Declaration, text: *std.Io.Writer, classes_len: *u32) Allocator.Error!?ChoicePlan {
        const tokens = b.sheet.tokens;
        var at = d.value.start;
        var end = d.value.end;
        while (at < end and tokens[at].tag == .whitespace) at += 1;
        while (end > at and tokens[end - 1].tag == .whitespace) end -= 1;
        if (at >= end or tokens[at].tag != .function or tokens[end - 1].tag != .r_paren) return null;
        const name = b.sheet.tokenText(at);
        const op: @FieldType(query.Units.Scaled.Choice, "op") = if (std.ascii.eqlIgnoreCase(name, "min(")) .min else if (std.ascii.eqlIgnoreCase(name, "max(")) .max else return null;
        const first: u32 = @intCast(b.choice_args.items.len);
        var depth: u32 = 0;
        var start = at + 1;
        var i = at + 1;
        while (i < end) : (i += 1) {
            switch (tokens[i].tag) {
                .function, .l_paren => depth += 1,
                .r_paren => if (depth == 0) {
                    // The function closes before the end of the value.
                    if (i != end - 1) return null;
                    if (!try b.planArgument(d, .{ .start = start, .end = i }, text, classes_len)) return null;
                } else {
                    depth -= 1;
                },
                .comma => if (depth == 0) {
                    if (!try b.planArgument(d, .{ .start = start, .end = i }, text, classes_len)) return null;
                    start = i + 1;
                },
                else => {},
            }
        }
        const count: u32 = @intCast(b.choice_args.items.len - first);
        if (count == 0 or count > std.math.maxInt(u8)) return null;
        return .{ .op = op, .args = .{ .start = first, .end = first + count } };
    }

    /// Plans one argument of a `min()` or `max()`, at `value`, into
    /// `choice_args`, and returns whether it is a blend.
    fn planArgument(b: *Builder, d: Sheet.Declaration, value: Sheet.Range, text: *std.Io.Writer, classes_len: *u32) Allocator.Error!bool {
        const found = query.Units.find(b.sheet, value) orelse query.Units.Found{};
        if (!found.is_affine) return false;
        var scaled: ScaledPlan = .{ .base = try b.writeClassOf(d, value, null, text, classes_len), .probes = @splat(null) };
        var bases = found.bases.iterator();
        while (bases.next()) |basis| scaled.probes[@backingInt(basis)] = try b.writeClassOf(d, value, basis, text, classes_len);
        try b.choice_args.append(b.gpa, scaled);
        return true;
    }

    /// Whether `property`, a part of a shorthand of `parts` longhands whose
    /// class waits for what only the element knows, for `reason`, needs
    /// nothing of the element in its own value `tokens`, so that it takes
    /// what the class read, as the weight of `font: bold larger serif`
    /// does while the size waits.
    fn isOwnPart(b: *const Builder, reason: ?Skipped.Reason, parts: usize, tokens: []const Token, property: Style.Property) bool {
        return reason == .context and parts > 1 and needsOf(tokens, b.sheet.source, property).count() == 0;
    }

    /// `writeClass` with the tokens `value` for the declaration's value.
    fn writeClassOf(b: *Builder, d: Sheet.Declaration, value: Sheet.Range, probe: ?query.Units.Basis, text: *std.Io.Writer, classes_len: *u32) Allocator.Error!u32 {
        const class = classes_len.*;
        classes_len.* += 1;
        text.print(".d{d} {{ {s}: ", .{ class, b.sheet.propertyName(d) }) catch return error.OutOfMemory;
        query.Units.writeValue(text, b.sheet, value, probe) catch return error.OutOfMemory;
        text.writeAll(" }\n") catch return error.OutOfMemory;
        return class;
    }

    /// Appends the applications of the declarations in `range`, as their
    /// plans say.
    fn apply(b: *Builder, plans: []const Plan, reasons: []const ?Skipped.Reason, compiled: ?classes.Compiled, range: Sheet.Range) Allocator.Error!void {
        for (range.start..range.end) |d| {
            const declaration = b.sheet.declarations[d];
            const order: u22 = @intCast(@min(d, std.math.maxInt(u22)));
            const first = b.applications.items.len;
            switch (plans[d]) {
                .skip => |reason| {
                    try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = reason });
                    if (reason == .custom) try b.customs.append(b.gpa, .{ .name = declaration.name, .value = declaration.value, .is_important = declaration.important, .order = order });
                },
                .container => |container| {
                    var application = container;
                    application.order = order;
                    try b.containers.append(b.gpa, application);
                },
                .keyword => |keyword| {
                    const name = properties.mapping(declaration.property).?.property;
                    for (Style.propertiesOf(name)) |property| switch (property) {
                        // No declaration but this makes the columns or the lanes
                        // that the element inherits.
                        .column_em, .lanes_em => if (keyword == .inherit) try b.addContextual(property, declaration.important, order, @intCast(d), .initOne(.font), true),
                        else => try b.add(property, declaration.important, order, keyword),
                    };
                },
                .class => |class| {
                    // A class lists a longhand it cannot compose, which
                    // the cascade composes, and reads its value all the
                    // same. A value that waits for what only the element
                    // knows applies as a contextual value.
                    const name = properties.mapping(declaration.property).?.property;
                    const read = if (compiled) |*c| &c.classes[class] else null;
                    const tokens = b.sheet.tokens[declaration.value.start..declaration.value.end];
                    var applied = false;
                    const longhands = Style.propertiesOf(name);
                    // The class reads no count of siblings, which then
                    // waits as well.
                    const waits = reasons[class] == .context or (reasons[class] == .value and needsOf(tokens, b.sheet.source, .color).contains(.siblings));
                    for (longhands) |property| {
                        if (read) |named| if (valueOf(property, named)) |value| if (reasons[class] == null or isLonghand(property) or value == .sized_transform or b.isOwnPart(reasons[class], longhands.len, tokens, property)) {
                            try b.add(property, declaration.important, order, try internRadius(&b.corner_radii, b.gpa, property, named, value));
                            applied = true;
                            continue;
                        };
                        // A shorthand sets each longhand its value names
                        // none of to its initial value (css-cascade-5
                        // §shorthand).
                        if (read != null and reasons[class] == null and longhands.len > 1) {
                            try b.add(property, declaration.important, order, .initial);
                            continue;
                        }
                        if (!waits) continue;
                        const needs = needsOf(tokens, b.sheet.source, property);
                        if (needs.count() == 0) continue;
                        try b.addContextual(property, declaration.important, order, @intCast(d), needs, longhands.len > 1);
                        applied = true;
                    }
                    // What waits and needs nothing of the element is a value
                    // that zui cannot hold.
                    const reason = reasons[class] orelse .value;
                    if (!applied) try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = if (reason == .context) .value else reason });
                },
                .all => |keyword| for (std.enums.values(Style.Property)) |property| switch (property) {
                    .text_direction, .unicode_bidi => {},
                    else => try b.add(property, declaration.important, order, keyword),
                },
                .contextual => {
                    const name = properties.mapping(declaration.property).?.property;
                    const tokens = b.sheet.tokens[declaration.value.start..declaration.value.end];
                    const longhands = Style.propertiesOf(name);
                    for (longhands) |property| try b.addContextual(property, declaration.important, order, @intCast(d), needsOf(tokens, b.sheet.source, property), longhands.len > 1);
                },
                .choice => |choice| {
                    const name = properties.mapping(declaration.property).?.property;
                    var applied = false;
                    const longhands = Style.propertiesOf(name);
                    if (compiled) |c| for (longhands) |property| {
                        if (!try b.addChoice(c, reasons, choice, property, declaration.important, order)) {
                            const tokens = b.sheet.tokens[declaration.value.start..declaration.value.end];
                            try b.addContextual(property, declaration.important, order, @intCast(d), needsOf(tokens, b.sheet.source, property), longhands.len > 1);
                        }
                        applied = true;
                    };
                    if (!applied) try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = .context });
                },
                .scaled => |scaled| {
                    const name = properties.mapping(declaration.property).?.property;
                    var applied = false;
                    const longhands = Style.propertiesOf(name);
                    if (compiled) |c| for (longhands) |property| {
                        const value = readScaled(c, reasons, scaled, property) orelse {
                            // A gradient, or a length beside an `em`, is no
                            // blend, and waits for the element.
                            if (reasons[scaled.base] == .value or reasons[scaled.base] == .property) continue;
                            const tokens = b.sheet.tokens[declaration.value.start..declaration.value.end];
                            try b.addContextual(property, declaration.important, order, @intCast(d), needsOf(tokens, b.sheet.source, property), longhands.len > 1);
                            applied = true;
                            continue;
                        };
                        try b.scaled.append(b.gpa, value);
                        try b.applications.append(b.gpa, .{
                            .property = property,
                            .is_important = declaration.important,
                            .order = order,
                            .value = scaled_value | @as(u32, @intCast(b.scaled.items.len - 1)),
                        });
                        applied = true;
                    };
                    if (!applied) try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = .context });
                },
            }
            // `border` and `mask` reset what they cannot set
            // (css-backgrounds-3 §border-shorthands, css-masking-1 §the-mask).
            if ((b.has_border_image or b.has_mask_border) and b.applications.items.len != first) if (declaration.property.text()) |name| {
                const reset: ?[]const u8 = if (b.has_border_image and std.mem.eql(u8, name, "border"))
                    "border-image"
                else if (b.has_mask_border and std.mem.eql(u8, name, "mask"))
                    "mask-border"
                else
                    null;
                if (reset) |shorthand| {
                    const value: Style.Value = if (plans[d] == .keyword) plans[d].keyword else .initial;
                    for (Style.propertiesOf(shorthand)) |property| try b.add(property, declaration.important, order, value);
                }
            };
            try b.markFlow(@intCast(d), first);
        }
    }

    /// Marks how the applications from `first` on, all of declaration `d`,
    /// follow the element's flow (`Application.flow`): those of a
    /// flow-relative property, the one of a `float` or a `clear` whose value
    /// names an inline side, after whose value goes the side it names under
    /// `rtl`, and the one of a side of a background's place whose value names
    /// an end of its axis.
    fn markFlow(b: *Builder, declaration: u32, first: usize) Allocator.Error!void {
        const added = b.applications.items[first..];
        if (added.len == 0) return;
        const d = b.sheet.declarations[declaration];
        const name = d.property.text() orelse return;
        if (logical.followsOf(name)) |follows| {
            for (added) |*application| application.flow = switch (follows) {
                .direction => .direction,
                .mode => .mode,
            };
            return;
        }
        if (added[0].property == .background_position_x or added[0].property == .background_position_y) return b.markAxis(declaration, first);
        if (!logical.isFloatSide(name)) return;
        const value = b.sheet.tokens[d.value.start..d.value.end];
        if (value.len != 1 or value[0].tag != .ident or !logical.isInlineSide(value[0].loc.slice(b.sheet.source))) return;
        const application = &added[0];
        if (added.len != 1 or application.value != b.values.items.len - 1) return;
        try b.values.append(b.gpa, switch (b.values.items[application.value]) {
            .float => |side| .{ .float = if (side == .left) .right else .left },
            .clear => |side| .{ .clear = if (side == .left) .right else .left },
            else => return,
        });
        application.flow = .value;
    }

    /// Makes the application at `first`, all that `declaration` has, one that
    /// follows its axis (`Application.Follows.axis`), where the value names an
    /// end of one or a custom property that it reads may.
    noinline fn markAxis(b: *Builder, declaration: u32, first: usize) Allocator.Error!void {
        const sheet = b.sheet;
        const value = sheet.declarations[declaration].value;
        const tokens = sheet.tokens[value.start..value.end];
        if (!namesAxisEnd(tokens, sheet.source)) {
            if (!css_values.hasVar(tokens, sheet.source)) return;
            for (sheet.declarations) |custom| {
                if (custom.property == .custom and namesAxisEnd(sheet.tokens[custom.value.start..custom.value.end], sheet.source)) break;
            } else return;
        }
        const application = b.applications.items[first];
        b.applications.items.len = first;
        try b.addContextual(application.property, application.is_important, application.order, declaration, needsOf(tokens, sheet.source, application.property), false);
        var far = b.contextual.items[b.contextual.items.len - 1];
        far.is_far = true;
        try b.contextual.append(b.gpa, far);
        b.applications.items[first].flow = .axis;
    }

    fn namesAxisEnd(tokens: []const Token, source: []const u8) bool {
        for (tokens) |token| {
            if (token.tag != .ident) continue;
            for ([_][]const u8{ "x-start", "x-end", "y-start", "y-end" }) |word| if (tokenizer.eqlKeyword(token.loc.slice(source), word)) return true;
        }
        return false;
    }

    /// Appends the application of `property` that `choice` plans, with a
    /// head in `scaled` and the blend of each argument after it, and
    /// returns whether every argument's classes read it as a length that
    /// `query.Units.Scaled.choose` compares.
    fn addChoice(b: *Builder, compiled: classes.Compiled, reasons: []const ?Skipped.Reason, choice: ChoicePlan, property: Style.Property, is_important: bool, order: u22) Allocator.Error!bool {
        const head: u32 = @intCast(b.scaled.items.len);
        const args = b.choice_args.items[choice.args.start..choice.args.end];
        try b.scaled.ensureUnusedCapacity(b.gpa, args.len + 1);
        b.scaled.appendAssumeCapacity(undefined);
        for (args) |arg| {
            const value = readScaled(compiled, reasons, arg, property) orelse {
                b.scaled.items.len = head;
                return false;
            };
            b.scaled.appendAssumeCapacity(value);
        }
        if (!query.Units.Scaled.canChoose(b.scaled.items[head + 1 ..])) {
            b.scaled.items.len = head;
            return false;
        }
        // The arguments follow the head, which `init` points at them once
        // the list is final.
        b.scaled.items[head] = b.scaled.items[head + 1];
        b.scaled.items[head].choice = .{ .op = choice.op, .count = @intCast(args.len) };
        try b.applications.append(b.gpa, .{ .property = property, .is_important = is_important, .order = order, .value = scaled_value | head });
        return true;
    }

    /// What the classes of `plan` say of `property`, as a value in
    /// container query units, or null when one of them reads it not, or
    /// as a value no blend can scale.
    fn readScaled(compiled: classes.Compiled, reasons: []const ?Skipped.Reason, plan_of: ScaledPlan, property: Style.Property) ?query.Units.Scaled {
        if (reasons[plan_of.base] != null) return null;
        const base = valueOf(property, &compiled.classes[plan_of.base]) orelse return null;
        if (compiled.classes[plan_of.base].longhands.corner_radii != null) return null;
        var probes: [4]?Style.Value = @splat(null);
        for (plan_of.probes, &probes) |probe, *slot| {
            const class = probe orelse continue;
            if (reasons[class] != null) return null;
            slot.* = valueOf(property, &compiled.classes[class]) orelse return null;
        }
        return .init(base, probes);
    }

    /// Whether the value of `application`, of a property that no record holds,
    /// may still need one, for a size of content or for what a percentage or a
    /// function of a size or of the padding adds.
    fn needsRecord(b: *const Builder, application: Application) bool {
        const may_measure = switch (application.property) {
            .width, .height, .padding, .padding_top, .padding_right, .padding_bottom, .padding_left => true,
            else => false,
        };
        if (application.value & scaled_value != 0) return may_measure;
        if (application.value & contextual_value == 0) return b.values.items[application.value].needsRecord();
        if (!may_measure) return false;
        const range = b.sheet.declarations[b.contextual.items[application.value & ~contextual_value].declaration].value;
        return for (b.sheet.tokens[range.start..range.end]) |token| {
            if (token.tag == .function or token.tag == .percentage) break true;
        } else false;
    }

    fn add(b: *Builder, property: Style.Property, is_important: bool, order: u22, value: Style.Value) Allocator.Error!void {
        if (b.isIdle(property)) return;
        try b.values.append(b.gpa, value);
        try b.applications.append(b.gpa, .{
            .property = property,
            .is_important = is_important,
            .order = order,
            .value = @intCast(b.values.items.len - 1),
        });
    }

    /// Whether `property` holds its initial value in every element, though a
    /// shorthand of it is declared.
    fn isIdle(b: *const Builder, property: Style.Property) bool {
        return switch (property) {
            .white_space_trim => !b.is_trimming,
            .text_align_last => !b.aligns_last,
            .align_anchored, .justify_anchored => !b.is_anchoring,
            .lanes_em => !b.names_lanes,
            else => false,
        };
    }

    /// `needs` with what a `var()` may bring from the sheet's custom
    /// properties, such as a system color, which needs the scheme.
    fn widened(b: *const Builder, needs: Needs) Needs {
        if (!needs.contains(.customs)) return needs;
        var all = needs;
        if (b.has_scheme_customs) all.insert(.scheme);
        if (b.has_container_customs) all.insert(.container);
        if (b.has_sibling_customs) all.insert(.siblings);
        return all;
    }

    /// What the values with a `var()`, an `if()` or an `attr()` of the
    /// declarations of rule `r` that map to no field need, such as `content`
    /// and the counters, which are read for each element.
    fn needsOfUnmapped(b: *const Builder, r: u32) Needs {
        const sheet = b.sheet;
        var needs = unmappedIn(sheet, sheet.rules[r]);
        var inside = sheet.children(r);
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations) needs.setUnion(unmappedIn(sheet, sheet.rules[child]));
        }
        if (needs.contains(.customs) and b.has_viewport_customs) needs.insert(.viewport);
        if (needs.contains(.customs) and b.has_scheme_customs) needs.insert(.scheme);
        return needs;
    }

    fn unmappedIn(sheet: *const Sheet, rule: Sheet.Rule) Needs {
        var needs: Needs = .empty;
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| {
            if (d.property == .custom or properties.mapping(d.property) != null) continue;
            const value = sheet.tokens[d.value.start..d.value.end];
            if (css_values.hasVar(value, sheet.source)) needs.setUnion(needsOf(value, sheet.source, .color));
        }
        return needs;
    }

    /// What the values of rule `r` that the cascade does not compute measure of
    /// its elements.
    fn measuredBy(b: *Builder, r: u32) Allocator.Error!Needs {
        const sheet = b.sheet;
        var needs = try b.measuring.find(b.gpa, sheet, sheet.rules[r].declarations);
        var inside = sheet.children(r);
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations) needs.setUnion(try b.measuring.find(b.gpa, sheet, sheet.rules[child].declarations));
        }
        return needs;
    }

    /// Whether rule `r` declares which keyframes an element runs, itself or
    /// in the declarations nested after a rule inside it.
    fn runsKeyframes(b: *const Builder, r: u32) bool {
        const sheet = b.sheet;
        if (declaresAnimation(sheet, sheet.rules[r])) return true;
        var inside = sheet.children(r);
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations and declaresAnimation(sheet, sheet.rules[child])) return true;
        }
        return false;
    }

    fn declaresAnimation(sheet: *const Sheet, rule: Sheet.Rule) bool {
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| {
            const name = sheet.propertyName(d);
            if (std.ascii.eqlIgnoreCase(name, "animation") or std.ascii.eqlIgnoreCase(name, "animation-name")) return true;
        }
        return false;
    }

    /// Whether a `background` or a `mask` of a keyframe inside the rule `r` may
    /// name an image or the box it paints in.
    fn namesLayer(sheet: *const Sheet, r: u32) bool {
        var inside = sheet.children(r);
        while (inside.next()) |child| {
            const rule = sheet.rules[child];
            for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| {
                if (!isLayers(sheet.propertyName(d))) continue;
                for (sheet.tokens[d.value.start..d.value.end]) |token| switch (token.tag) {
                    .url => return true,
                    .ident => if (tokenizer.eqlKeyword(token.loc.slice(sheet.source), "text") or std.ascii.endsWithIgnoreCase(token.loc.slice(sheet.source), "-box")) return true,
                    .function => {
                        const name = token.loc.slice(sheet.source);
                        for ([_][]const u8{ "gradient(", "image-set(", "url(", "src(", "cross-fade(", "image(", "var(", "if(", "attr(" }) |end| {
                            if (std.ascii.endsWithIgnoreCase(name, end)) return true;
                        }
                    },
                    else => {},
                };
            }
        }
        return false;
    }

    /// Whether the property `name` is a shorthand of layers of images.
    fn isLayers(name: []const u8) bool {
        return for ([_][]const u8{ "background", "mask", "-webkit-mask" }) |shorthand| {
            if (std.ascii.eqlIgnoreCase(name, shorthand)) break true;
        } else false;
    }

    /// Adds the contextual value of each declaration of the keyframe `rule`
    /// that gives a property of `Motions.Stepped`, which no entry applies:
    /// `Motions` finds it by its declaration, for each element that the
    /// keyframes move. A `background` or a `mask` gives those that flip only
    /// where the keyframes say of a layer more than its color, as `names_layer`
    /// has it.
    fn addKeyframeSteps(b: *Builder, rule: Sheet.Rule, names_layer: bool) Allocator.Error!void {
        const sheet = b.sheet;
        for (sheet.declarations[rule.declarations.start..rule.declarations.end], rule.declarations.start..) |declaration, d| {
            if (declaration.important) continue;
            const name = sheet.propertyName(declaration);
            var stepping = Motions.Stepped.setBy(name);
            if (!names_layer and isLayers(name)) stepping = stepping.differenceWith(Motions.Stepped.flips);
            b.framed_flips.setUnion(stepping.intersectWith(Motions.Stepped.flips));
            const value = sheet.tokens[declaration.value.start..declaration.value.end];
            var each = stepping.iterator();
            while (each.next()) |property| {
                var needs = b.widened(needsOf(value, sheet.source, property));
                // `Resolver` reads a CSS-wide keyword where a `var()` may make
                // one.
                if (Customs.keywordOf(value, sheet.source) != null) needs.insert(.customs);
                try b.contextual.append(b.gpa, .{ .declaration = @intCast(d), .property = property, .needs = needs, .is_shorthand = stepping.count() > 1 or std.ascii.eqlIgnoreCase(name, "font") });
            }
        }
    }

    fn addContextual(b: *Builder, property: Style.Property, is_important: bool, order: u22, declaration: u32, needs: Needs, is_shorthand: bool) Allocator.Error!void {
        if (b.isIdle(property)) return;
        try b.contextual.append(b.gpa, .{ .declaration = declaration, .property = property, .needs = b.widened(needs), .is_shorthand = is_shorthand });
        try b.applications.append(b.gpa, .{
            .property = property,
            .is_important = is_important,
            .order = order,
            .value = contextual_value | @as(u32, @intCast(b.contextual.items.len - 1)),
        });
    }

    fn skippedBefore(_: void, x: Skipped, y: Skipped) bool {
        return x.declaration < y.declaration;
    }
};

/// Whether declaration `d` sets `color-scheme` (css-color-adjust-1
/// §color-scheme-prop). zui keeps no field for it, so it goes with the
/// custom properties, which inherit through views and slots, and
/// `Styles.schemeOf` reads it.
pub fn isColorScheme(d: Sheet.Declaration) bool {
    const name = d.property.text() orelse return false;
    return std.mem.eql(u8, name, "color-scheme");
}

/// Whether declaration `d` sets `caret-color` or `accent-color` (css-ui-4
/// §caret-color, §widget-accent). zui keeps no field for either, so each
/// goes with the custom properties, as `color-scheme` does, and only a
/// control reads it (`Styles.controlColorsOf`).
pub fn isControlColor(d: Sheet.Declaration) bool {
    return controlColorOf(d.property.text() orelse return false) != null;
}

/// The two properties that `isControlColor` tells.
pub const control_colors = [_][]const u8{ "caret-color", "accent-color" };

/// The one of `control_colors` that `name` names in any case, or null.
pub fn controlColorOf(name: []const u8) ?[]const u8 {
    return for (control_colors) |color| {
        if (tokenizer.eqlKeyword(name, color)) break color;
    } else null;
}

/// Whether declaration `d` sets `user-select` (css-ui-4 §6.2). zui keeps no
/// field for it, so it goes with the custom properties, as `caret-color`
/// does, and only a selection reads it.
pub fn isUserSelect(d: Sheet.Declaration) bool {
    const name = d.property.text() orelse return false;
    return std.mem.eql(u8, name, user_select.name);
}

/// Whether `d` may give an element a `white-space-trim` other than `none`:
/// whether it is that property, `white-space` or a custom property, and its
/// value names a trim.
fn isTrimming(sheet: *const Sheet, d: Sheet.Declaration) bool {
    if (d.property != .custom) {
        const name = d.property.text() orelse return false;
        if (!std.mem.startsWith(u8, name, "white-space")) return false;
    }
    for (sheet.tokens[d.value.start..d.value.end]) |token| {
        if (token.tag == .ident and std.ascii.startsWithIgnoreCase(token.loc.slice(sheet.source), "discard-")) return true;
    }
    return false;
}

/// Whether `d`, which is `display` or a custom property, names `grid-lanes`.
fn isNamingLanes(sheet: *const Sheet, d: Sheet.Declaration) bool {
    if (d.property != .custom) {
        const name = d.property.text() orelse return false;
        if (!std.mem.eql(u8, name, "display")) return false;
    }
    for (sheet.tokens[d.value.start..d.value.end]) |token| {
        if (token.tag != .ident) continue;
        const word = token.loc.slice(sheet.source);
        if (tokenizer.eqlKeyword(word, "grid-lanes") or tokenizer.eqlKeyword(word, "inline-grid-lanes")) return true;
    }
    return false;
}

/// Whether `d` may give an element a `text-align-last` other than `auto`:
/// whether it is that property, or `text-align` or a custom property whose
/// value names one of the two keywords that set both.
fn isAligningLast(sheet: *const Sheet, d: Sheet.Declaration) bool {
    if (d.property != .custom) {
        const name = d.property.text() orelse return false;
        if (std.mem.eql(u8, name, "text-align-last")) return true;
        if (!std.mem.eql(u8, name, "text-align")) return false;
    }
    for (sheet.tokens[d.value.start..d.value.end]) |token| {
        if (token.tag != .ident) continue;
        const word = token.loc.slice(sheet.source);
        if (tokenizer.eqlKeyword(word, "match-parent") or tokenizer.eqlKeyword(word, "justify-all")) return true;
    }
    return false;
}

/// Whether `tokens` are a value `caret-color` or `accent-color` takes:
/// `auto`, a CSS-wide keyword, a color, or a value with a `var()`, which
/// its element decides.
pub fn isValidControlColor(tokens: []const tokenizer.Token, source: []const u8) bool {
    var start: usize = 0;
    var end = tokens.len;
    while (start < end and tokens[start].tag == .whitespace) start += 1;
    while (end > start and tokens[end - 1].tag == .whitespace) end -= 1;
    const value = tokens[start..end];
    if (value.len == 1 and value[0].tag == .ident) {
        const word = value[0].loc.slice(source);
        if (Style.Value.keyword(word) != null or tokenizer.eqlKeyword(word, "auto")) return true;
    }
    if (css_values.hasVar(value, source)) return true;
    var reader: css_values.Reader = .{ .tokens = value, .source = source };
    _ = css_color.parse(&reader, .{}) orelse return false;
    return reader.isEnd();
}

/// What a declaration of `container-type`, `container-name`, `container`,
/// `contain`, `content-visibility` or `margin-trim` says, or null for one of
/// another property. A value that is not valid, or a CSS-wide keyword other
/// than one that gives the initial value, applies nothing.
fn containerOf(sheet: *const Sheet, d: Sheet.Declaration) ?Builder.Plan {
    const name = d.property.text() orelse return null;
    const Which = enum { @"container-type", @"container-name", container, contain, @"content-visibility", @"margin-trim" };
    const which = std.meta.stringToEnum(Which, name) orelse return null;
    var application: ContainerApplication = .{
        .is_important = d.important,
        .order = 0,
        .sets_kind = which == .@"container-type" or which == .container,
        .sets_names = which == .@"container-name" or which == .container,
        .sets_contain = which == .contain,
        .sets_visibility = which == .@"content-visibility",
        .sets_trim = which == .@"margin-trim",
        .value = .{},
    };
    const value = sheet.tokens[d.value.start..d.value.end];
    if (value.len == 1 and value[0].tag == .ident) {
        const word = value[0].loc.slice(sheet.source);
        for ([_][]const u8{ "initial", "unset", "revert", "revert-layer" }) |keyword| {
            if (std.ascii.eqlIgnoreCase(word, keyword)) return .{ .container = application };
        }
        if (std.ascii.eqlIgnoreCase(word, "inherit")) return .{ .skip = .context };
    }
    switch (which) {
        .@"container-type" => {
            const found = query.Container.parseType(sheet, d.value) orelse return .{ .skip = .value };
            application.value.kind = found.kind;
            application.value.is_scroll_state = found.is_scroll_state;
        },
        .@"container-name" => application.value = query.Container.parseNames(sheet, d.value) orelse return .{ .skip = .value },
        .container => application.value = query.Container.parseShorthand(sheet, d.value) orelse return .{ .skip = .value },
        .contain => application.contain = query.Container.parseContain(sheet, d.value) orelse return .{ .skip = .value },
        .@"content-visibility" => application.contain = query.Container.parseVisibility(sheet, d.value) orelse return .{ .skip = .value },
        .@"margin-trim" => application.contain = query.Container.parseTrim(sheet, d.value) orelse return .{ .skip = .value },
    }
    return .{ .container = application };
}

/// Which `@supports` rules of one sheet hold, each decided once, since a
/// decision compiles what the rule tests.
pub const Supports = struct {
    decided: std.hash_map.Auto(u32, bool) = .empty,

    pub fn deinit(supports: *Supports, gpa: Allocator) void {
        supports.decided.deinit(gpa);
        supports.* = undefined;
    }

    /// Whether `@supports` rule `rule` of `sheet` holds, whatever is around
    /// it.
    pub fn decide(gpa: Allocator, sheet: *const Sheet, rule: u32) Allocator.Error!bool {
        var decider: SupportsDecider = .{ .gpa = gpa };
        const holds = query.Gates.decideSupports(sheet, sheet.rules[rule].prelude, &decider);
        if (decider.failure) |failure| return failure;
        return holds;
    }

    /// Whether every `@supports` around rule `at` of `sheet` holds, for a
    /// rule with no entry to ask, such as `@font-face` (css-conditional-3
    /// §2). A `@media` or `@container` around it is a gate, which
    /// `Rules.gates` answers.
    pub fn holdAround(supports: *Supports, gpa: Allocator, sheet: *const Sheet, at: u32) Allocator.Error!bool {
        var i: u32 = 0;
        while (i < at) {
            const rule = sheet.rules[i];
            // A rule that ends before `at` is not around it, and neither is
            // anything inside it.
            if (rule.end <= at) {
                i = rule.end;
                continue;
            }
            if (rule.kind == .at) switch (rule.at) {
                .supports => {
                    if (supports.decided.get(i) == null) try supports.decided.put(gpa, i, try decide(gpa, sheet, i));
                    if (!supports.decided.get(i).?) return false;
                },
                .media, .container, .layer, .scope, .starting_style => {},
                else => return false,
            };
            i += 1;
        }
        return true;
    }
};

/// Decides for `@supports` whether zui supports a declaration, by reading
/// it as a class of a sheet of its own, as the values of the rules are
/// read, and a selector, by parsing it as a rule's.
const SupportsDecider = struct {
    gpa: Allocator,
    /// The first allocation that failed, after which every test is false.
    failure: ?Allocator.Error = null,

    pub fn declaration(decider: *SupportsDecider, sheet: *const Sheet, name: u32, value: Sheet.Range) bool {
        const raw = sheet.tokenText(name);
        const property = properties.lookup(raw) orelse return false;
        // A `;` or a `}` ends a declaration, and the value holds what is
        // left of the parentheses.
        var depth: usize = 0;
        for (sheet.tokens[value.start..value.end]) |token| switch (token.tag) {
            .function, .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_paren, .r_bracket, .r_brace => depth = std.math.sub(usize, depth, 1) catch return false,
            .semicolon => if (depth == 0) return false,
            else => {},
        };
        switch (property) {
            .custom => return decider.parses(raw, if (value.len() == 0) "" else sheet.rangeText(value)),
            .vendor, .descriptor => return false,
            _ => {},
        }
        const declared: Sheet.Declaration = .{ .property = property, .name = name, .value = value, .important = false };
        if (containerOf(sheet, declared)) |plan| return plan == .container;
        const tokens = sheet.tokens[value.start..value.end];
        const mapping = properties.mapping(property) orelse return timelines.isSupported(property, .{ .tokens = tokens, .source = sheet.source }) or decider.isTaken(raw, sheet.rangeText(value));
        if (tokens.len == 1 and tokens[0].tag == .ident and Style.Value.keyword(tokens[0].loc.slice(sheet.source)) != null) return true;
        // Only an element decides what a `var()` stands for.
        if (css_values.hasVar(tokens, sheet.source)) return areSubstitutionsWhole(tokens, sheet.source) and decider.parses(raw, sheet.rangeText(value));
        const first = Style.propertiesOf(mapping.property)[0];
        if (needsOf(tokens, sheet.source, first).count() != 0) return decider.compilesSample(raw, sheet.source, first, tokens);
        return decider.compiles(raw, sheet.rangeText(value));
    }

    pub fn selector(_: *SupportsDecider, sheet: *const Sheet, tokens: Sheet.Range) bool {
        if (tokens.len() == 0) return false;
        const loc: Token.Loc = .{ .start = sheet.tokens[tokens.start].loc.start, .end = sheet.tokens[tokens.end - 1].loc.end };
        return css_selector.isSupported(sheet.source, namespaces.startAt(sheet, tokens.start), loc);
    }

    /// Whether zui applies the at-rule that `tokens` name: one at-keyword
    /// (css-conditional-5 §at-supports-ext).
    pub fn atRule(_: *SupportsDecider, sheet: *const Sheet, tokens: Sheet.Range) bool {
        const token = onlyToken(sheet, tokens, .at_keyword) orelse return false;
        return switch (parser.lookupAtRule(token) orelse return false) {
            .import, .namespace, .custom_media, .layer, .media, .supports, .container, .scope, .starting_style => true,
            .font_face, .font_feature_values, .counter_style, .property, .keyframes => true,
            else => false,
        };
    }

    /// Whether zui reads fonts of the format that `tokens` name
    /// (css-fonts-4 §font-format-definitions).
    pub fn fontFormat(_: *SupportsDecider, sheet: *const Sheet, tokens: Sheet.Range) bool {
        const Format = enum { collection, opentype, truetype, woff, woff2 };
        return isOneOf(Format, onlyToken(sheet, tokens, .ident) orelse return false);
    }

    /// Whether zui draws with the font technology that `tokens` name
    /// (css-fonts-4 §font-tech-definitions).
    pub fn fontTech(_: *SupportsDecider, sheet: *const Sheet, tokens: Sheet.Range) bool {
        const Technology = enum { @"features-opentype", variations, @"color-colrv0", @"color-sbix", @"color-cbdt" };
        return isOneOf(Technology, onlyToken(sheet, tokens, .ident) orelse return false);
    }

    /// The text of the one token of `tokens` beside whitespace, which has
    /// `tag`, or null.
    fn onlyToken(sheet: *const Sheet, tokens: Sheet.Range, tag: Token.Tag) ?[]const u8 {
        const found = css_values.trimmed(sheet.tokens[tokens.start..tokens.end]);
        return if (found.len == 1 and found[0].tag == tag) found[0].loc.slice(sheet.source) else null;
    }

    fn isOneOf(comptime Known: type, word: []const u8) bool {
        for (std.enums.values(Known)) |known| if (tokenizer.eqlKeyword(word, @tagName(known))) return true;
        return false;
    }

    /// Whether `name: value` is a declaration, whatever its value means.
    fn parses(decider: *SupportsDecider, name: []const u8, value: []const u8) bool {
        if (decider.failure != null) return false;
        const source = std.mem.concatWithSentinel(decider.gpa, u8, &.{ ".s { ", name, ": ", value, " }" }, 0) catch return decider.fail();
        defer decider.gpa.free(source);
        var parsed = Sheet.parse(decider.gpa, source, null) catch |err| return switch (err) {
            error.OutOfMemory => decider.fail(),
            error.ParseCss => false,
        };
        defer parsed.deinit(decider.gpa);
        return parsed.declarations.len == 1;
    }

    /// Whether the part of zui that reads the property `name` from the sheet
    /// itself takes `value`, asked of a sheet with that declaration alone.
    noinline fn isTaken(decider: *SupportsDecider, name: []const u8, value: []const u8) bool {
        if (decider.failure != null) return false;
        return decider.isTakenIn(name, value) catch decider.fail();
    }

    fn isTakenIn(decider: *SupportsDecider, name: []const u8, value: []const u8) Allocator.Error!bool {
        const gpa = decider.gpa;
        const source = try std.mem.concat(gpa, u8, &.{ "s::before { ", name, ": ", value, " }" });
        defer gpa.free(source);
        var rules: Rules = undefined;
        try rules.init(gpa, source, null);
        defer rules.deinit(gpa);
        if (rules.sheet.declarations.len != 1 or rules.skipped.len != 1) return false;
        switch (rules.skipped[0].reason) {
            .property => if (!isReadElsewhere(rules.sheet.declarations[0].property)) return false,
            .custom => return true,
            else => return false,
        }
        var points: LinearPoints = .{};
        defer points.deinit(gpa);
        var motions: Motions = try .init(gpa, &rules, &points);
        defer motions.deinit(gpa);
        if (motions.reads.items.len != 0) return true;
        var generated: Generated = try .init(gpa, &rules);
        defer generated.deinit(gpa);
        if (generated.declarations.len != 0) return true;
        var counters: Counters = try .init(gpa, &rules, &generated);
        defer counters.deinit(gpa);
        return counters.declarations.len != 0;
    }

    /// `compiles` of `tokens`, a value of `property`, with what an element
    /// would give in the place of what they need of it.
    noinline fn compilesSample(decider: *SupportsDecider, name: []const u8, source: []const u8, property: Style.Property, tokens: []const Token) bool {
        var value: std.Io.Writer.Allocating = .init(decider.gpa);
        defer value.deinit();
        const is_written = Resolver.writeSampleOf(&value.writer, source, property, tokens) catch return decider.fail();
        return is_written and decider.compiles(name, value.written());
    }

    /// Whether `name: value` reads as a class's declaration that zui maps.
    fn compiles(decider: *SupportsDecider, name: []const u8, value: []const u8) bool {
        if (decider.failure != null) return false;
        var source: std.Io.Writer.Allocating = .init(decider.gpa);
        defer source.deinit();
        source.writer.print(".s {{ {s}: {s} }}", .{ name, value }) catch return decider.fail();
        const owned = source.toOwnedSliceSentinel(0) catch return decider.fail();
        defer decider.gpa.free(owned);
        var parsed = Sheet.parse(decider.gpa, owned, null) catch |err| return switch (err) {
            error.OutOfMemory => decider.fail(),
            error.ParseCss => false,
        };
        defer parsed.deinit(decider.gpa);
        var compiled = classes.compile(decider.gpa, &parsed) catch return decider.fail();
        defer compiled.deinit(decider.gpa);
        if (compiled.classes.len != 1) return false;
        for (compiled.unmapped) |unmapped| switch (unmapped.reason) {
            .property, .value, .look => return false,
            .context => {},
        };
        return true;
    }

    fn fail(decider: *SupportsDecider) bool {
        decider.failure = error.OutOfMemory;
        return false;
    }
};

/// The value of `property` that a class of one declaration sets, or null
/// when it sets none, as `background-color` sets no gradient. A property
/// that is a longhand of `css.Longhands` takes the class's longhand, and
/// one that is a field of the box the class's field.
pub fn valueOf(property: Style.Property, named: *const classes.Compiled.Named) ?Style.Value {
    const box = named.class.box;
    const text = named.class.text;
    return switch (property) {
        .background => .{ .color = box.background orelse return null },
        .gradient => .{ .gradient = box.gradient orelse return null },
        // A box holds its further shadows behind a pointer, and a style as a list.
        .more_shadows => .of([]const style.Shadow, if (box.more_shadows orelse return null) |shadows| shadows.list else &.{}),
        .transform => if (named.longhands.sized_transform) |sized| .{ .sized_transform = sized } else .{ .matrix = box.transform orelse return null },
        inline .transform_origin, .perspective_origin => |tag| .{ .pivot = .init(@field(box, @tagName(tag)) orelse return null, @field(classes.lengthsOf(box), @tagName(tag))) },
        .border_widths => .{ .edges = named.border_widths orelse return null },
        .border_color => .{ .color = box.border.color orelse return null },
        // `currentcolor` in `color` is the inherited color, which a class
        // leaves unset.
        .color => if (text.color) |color| .{ .color = color } else .inherit,
        .font_size => .{ .length = text.size orelse return null },
        .font_weight => .{ .weight = text.weight orelse return null },
        .line_height => .{ .length = text.line_height orelse return null },
        .width => .ofSize(.{ .sizing = box.width orelse return null, .offset = classes.lengthsOf(box).width, .calculation = classes.lengthsOf(box).calculations.width }, classes.lengthsOf(box).is_width_calc_size),
        .height => .ofSize(.{ .sizing = box.height orelse return null, .offset = classes.lengthsOf(box).height, .calculation = classes.lengthsOf(box).calculations.height }, classes.lengthsOf(box).is_height_calc_size),
        .padding => .{ .padding = .init(box.padding orelse return null, box.lengths orelse null) },
        .aspect_ratio => .{ .ratio = .{ .ratio = box.aspect_ratio orelse return null, .is_auto = classes.lengthsOf(box).is_ratio_auto } },
        .text_align => .{ .text_align = named.class.line.text_align orelse return null },
        .vertical_align => .{ .vertical_align = named.class.line.vertical_align orelse return null },
        inline .alignment_baseline, .baseline_shift, .baseline_source => |tag| .ofAlign(tag, named.class.line.vertical_align orelse return null),
        .text_direction => .{ .text_direction = named.class.line.direction orelse return null },
        // A class that sets one sets it to a side, and null is inherit.
        .border_collapse => if (box.border_collapse orelse return null) |model| .{ .border_collapse = model } else .inherit,
        .border_spacing => if (box.border_spacing orelse return null) |spacing| .{ .spacing = spacing } else .inherit,
        .caption_side => if (box.caption_side orelse return null) |side| .{ .caption_side = side } else .inherit,
        .empty_cells => if (box.empty_cells orelse return null) |cells| .{ .empty_cells = cells } else .inherit,
        .unicode_bidi => .{ .unicode_bidi = named.class.line.unicode_bidi orelse return null },
        .padding_top => .ofPadding(.top, box.padding orelse return null, box.lengths orelse null),
        .padding_right => .ofPadding(.right, box.padding orelse return null, box.lengths orelse null),
        .padding_bottom => .ofPadding(.bottom, box.padding orelse return null, box.lengths orelse null),
        .padding_left => .ofPadding(.left, box.padding orelse return null, box.lengths orelse null),
        inline .row_gap, .column_gap => |tag| .ofGap(@field(named.longhands, @tagName(tag)) orelse return null),
        .border_top_width => .{ .length = (named.border_widths orelse return null).top },
        .border_right_width => .{ .length = (named.border_widths orelse return null).right },
        .border_bottom_width => .{ .length = (named.border_widths orelse return null).bottom },
        .border_left_width => .{ .length = (named.border_widths orelse return null).left },
        inline .radius_top_left, .radius_top_right, .radius_bottom_right, .radius_bottom_left => |tag| .{ .length = @field(box.radius orelse return null, @tagName(tag)["radius_".len..]) },
        inline else => |tag| {
            const name = @tagName(tag);
            const T = Style.FieldOf(tag);
            if (comptime @hasField(classes.Longhands, name)) return .of(T, @field(named.longhands, name) orelse return null);
            if (comptime @hasField(classes.GapLonghands, name)) return .of(T, @field((named.longhands.gap_rules orelse return null).longhands, name) orelse return null);
            return .of(T, @field(box, name) orelse return null);
        },
    };
}

/// Whether `property` is a longhand of `css.Longhands`, which the cascade
/// composes where a class alone cannot, or a side of a field, which a
/// class reads whatever another side of the declaration waits for.
pub fn isLonghand(property: Style.Property) bool {
    return switch (property) {
        inline else => |tag| comptime @hasField(classes.Longhands, @tagName(tag)) or @hasField(classes.GapLonghands, @tagName(tag)) or tag.whole() != null,
    };
}

/// The segments of the layer names in a `@layer` prelude, `a.b, c`, each
/// with whether it starts a name.
const LayerNames = struct {
    sheet: *const Sheet,
    at: u32,
    end: u32,
    starts_name: bool = true,

    const Segment = struct { text: []const u8, starts_name: bool };

    fn next(names: *LayerNames) ?Segment {
        const tokens = names.sheet.tokens;
        while (names.at < names.end) {
            const token = tokens[names.at];
            names.at += 1;
            switch (token.tag) {
                .ident => {
                    const segment: Segment = .{ .text = token.loc.slice(names.sheet.source), .starts_name = names.starts_name };
                    names.starts_name = false;
                    return segment;
                },
                .comma => names.starts_name = true,
                else => {},
            }
        }
        return null;
    }
};

const testing = std.testing;

fn expectLayers(source: [:0]const u8, expected: []const u32) !void {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    var found: std.ArrayList(u32) = .empty;
    defer found.deinit(testing.allocator);
    for (rules.sheet.rules, rules.layers) |rule, layer| {
        if (rule.kind == .style) try found.append(testing.allocator, layer);
    }
    try testing.expectEqualSlices(u32, expected, found.items);
}

test "the layer order of the example in css-cascade-5 §layer-ordering" {
    const source =
        \\h1 { color: darkslateblue; }
        \\@layer reset.type { strong { font-weight: bold; } }
        \\@layer framework {
        \\  .title { font-weight: 100; }
        \\  @layer theme { h1, h2 { color: maroon; } }
        \\}
        \\@layer reset { [hidden] { display: none; } }
    ;
    // reset.type, reset, framework.theme, framework, then the outer layer.
    try expectLayers(source, &.{ 4, 0, 3, 2, 1 });
    // A layer inside a condition that is not true takes no place.
    try expectLayers("@supports (initial-letter: 3) { @layer late { .a {} } } @layer first { .b {} } .c {}", &.{ 1, 0, 1 });
}

test "a layer first named inside @media takes its place only while the condition holds, css-cascade-5 §layer-ordering" {
    var rules: Rules = undefined;
    const source =
        \\@media (width > 600px) { @layer late { .a { color: red } } }
        \\@layer first { .b { color: blue } }
        \\@layer late { .c { color: green } }
        \\@container (width > 1px) { @layer boxed { .d { color: gray } } }
        \\.e { color: black }
    ;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    // Before the window is seen, every media gate is shut: `first`, then
    // `late` where the sheet names it later, then `boxed`, which a
    // container's condition leaves in the order, and no layer last.
    const a, const b, const c, const d, const e = .{ 2, 4, 6, 9, 10 };
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, &.{ rules.layers[b], rules.layers[c], rules.layers[d], rules.layers[e] });
    try testing.expectEqual(rules.layers[c], rules.layers[a]);
    // The window opens the gate: `late` comes first now.
    try testing.expect(rules.placeLayers(&.{ true, false }));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 0, 2, 3 }, &.{ rules.layers[a], rules.layers[b], rules.layers[c], rules.layers[d], rules.layers[e] });
    for (rules.index.entries, rules.ranks) |entry, ranks| {
        try testing.expectEqual(rules.layers[entry.rule], ranks.normal.layer);
        try testing.expectEqual(rules.layers[entry.rule], ranks.important.normalLayer());
    }
    // The container's gate changes nothing, and shutting the media gate
    // puts the first order back.
    try testing.expect(!rules.placeLayers(&.{ true, true }));
    try testing.expect(rules.placeLayers(&.{ false, true }));
    try testing.expectEqualSlices(u32, &.{ 1, 0, 1, 2, 3 }, &.{ rules.layers[a], rules.layers[b], rules.layers[c], rules.layers[d], rules.layers[e] });
    try testing.expect(rules.layer_order.reach & query.Gates.bit(0) != 0);
    try testing.expect(rules.layer_order.reach & query.Gates.bit(1) == 0);
}

test "layers take their places by first appearance, sublayers before their layer's own rules" {
    // Unlayered rules come last whatever their place in the sheet.
    try expectLayers(".a {} @layer one { .b {} } @layer two { .c {} } .d {}", &.{ 2, 0, 1, 2 });
    // A statement fixes the order before any block.
    try expectLayers("@layer two, one; @layer one { .a {} } @layer two { .b {} }", &.{ 1, 0 });
    // Sublayers sort inside their layer, before its own rules.
    try expectLayers("@layer outer { .a {} @layer inner { .b {} } } @layer outer.inner { .c {} } @layer last { .d {} }", &.{ 1, 0, 0, 2 });
    // Anonymous layers are each their own.
    try expectLayers("@layer { .a {} } @layer { .b {} } .c {}", &.{ 0, 1, 2 });
}

test "a nested rule's & counts as the specificity of the rule around it" {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, "#a, .b { .c {} & .d {} &.e & {} }", null);
    defer rules.deinit(testing.allocator);
    // `#a`, `.b`, then `.c` read as `& .c`, `& .d`, `&.e &`.
    const id = packSpecificity(.{ .a = 1 });
    const class = packSpecificity(.{ .b = 1 });
    try testing.expectEqual(id, rules.ranks[0].normal.specificity);
    try testing.expectEqual(class, rules.ranks[1].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .a = 1, .b = 1 }), rules.ranks[2].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .a = 1, .b = 1 }), rules.ranks[3].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .a = 2, .b = 1 }), rules.ranks[4].normal.specificity);
}

test "a rule nested in rules past the depth at which the index keeps answers counts the specificity of each" {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, "#a { .b { .c { .d { & .e { > .f { .g {} } } } } } }", null);
    defer rules.deinit(testing.allocator);
    try testing.expect(rules.index.recall != null);
    for (rules.ranks[0..7], 0..) |ranks, depth| {
        try testing.expectEqual(packSpecificity(.{ .a = 1, .b = @intCast(depth) }), ranks.normal.specificity);
    }
}

test "an & inside a pseudo-class's argument counts as the specificity of the rule around it (css-nesting-1 §nest-selector)" {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, "#a { :is(&) {} .c:not(&, .d) {} :where(&) .e {} :is(.f :is(&)) {} }", null);
    defer rules.deinit(testing.allocator);
    // `#a`, then `:is(&)` as `:is(#a)`, `.c:not(#a, .d)`, `:where(#a) .e`
    // and `:is(.f :is(#a))`.
    try testing.expectEqual(packSpecificity(.{ .a = 1 }), rules.ranks[1].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .a = 1, .b = 1 }), rules.ranks[2].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .b = 1 }), rules.ranks[3].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .a = 1, .b = 1 }), rules.ranks[4].normal.specificity);
}

test "important declarations reverse the layers and rank over the element's own fields" {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, "@layer one { .a { gap: 1px !important; padding: 1px } } .a { gap: 2px !important; padding: 2px }", null);
    defer rules.deinit(testing.allocator);
    const layered = rules.ranks[0];
    const unlayered = rules.ranks[1];
    const apps = rules.applicationsOf(0);
    const later = rules.applicationsOf(1);
    // `gap` applies its two longhands, then `padding` applies.
    try testing.expectEqual(Style.Property.padding, apps[2].property);
    // Normal: the unlayered rule wins. Important: the layered one does.
    try testing.expect(layered.of(apps[2]).isBelow(unlayered.of(later[2])));
    try testing.expect(unlayered.of(later[0]).isBelow(layered.of(apps[0])));
    // Every normal declaration ranks below the element's own fields, every
    // important one above them.
    try testing.expect(unlayered.of(later[2]).isBelow(Rank.attached));
    try testing.expect(Rank.attached.isBelow(unlayered.of(later[0])));
    try testing.expectEqual(layered.normal.layer, layered.important.normalLayer());
}

test "declarations read into values, keywords stay keywords, values that need the element wait for it, and what applies nothing is listed" {
    var rules: Rules = undefined;
    const source =
        \\:root { --gap: 6px }
        \\.a { padding: 2px 4px; gap: var(--gap); background: #102030; color: revert-layer; cursor: pointer; display: grid; margin: 1em }
        \\@media (width > 1px) { .b { padding: 1px } }
        \\.c { width: 2em; font-size: unset; height: 10vw; border-color: currentcolor; padding: 10% }
    ;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    const apps = rules.applicationsOf(1);
    var found: [21]Style.Property = undefined;
    for (apps, &found) |app, *property| property.* = app.property;
    // `background` names a color alone, and sets the lists of its layers
    // to their initial values.
    try testing.expectEqualSlices(Style.Property, &.{
        .padding,               .row_gap,               .column_gap,        .background,      .gradient,          .background_image,
        .background_size,       .background_position,   .background_repeat, .background_clip, .background_origin, .background_attachment,
        .background_position_x, .background_position_y, .color,             .cursor,          .display,           .margin_top,
        .margin_right,          .margin_bottom,         .margin_left,
    }, &found);
    try testing.expectEqual(Style.Value{ .padding = .{ .px = .symmetric(4, 2) } }, rules.values[apps[0].value]);
    try testing.expectEqual(Style.Value{ .gradient = null }, rules.values[apps[4].value]);
    try testing.expectEqual(Style.Value.initial, rules.values[apps[5].value]);
    try testing.expectEqual(Style.Value.revert_layer, rules.values[apps[14].value]);
    try testing.expectEqual(Style.Value{ .cursor = .pointer }, rules.values[apps[15].value]);
    try testing.expectEqual(Style.Value{ .display = .grid }, rules.values[apps[16].value]);
    // Any element may declare `--gap` itself, so `var()` waits for it, and
    // `1em` for its font size.
    try testing.expect(rules.contextualOf(apps[1].value).needs.contains(.customs));
    try testing.expectEqual(Style.Property.column_gap, rules.contextualOf(apps[2].value).property);
    try testing.expect(rules.contextualOf(apps[17].value).needs.contains(.font));
    const c = rules.applicationsOf(3);
    // `border-color` sets the color of each side too.
    try testing.expectEqual(9, c.len);
    try testing.expect(rules.contextualOf(c[0].value).needs.contains(.font));
    try testing.expectEqual(Style.Value.unset, rules.values[c[1].value]);
    try testing.expect(rules.contextualOf(c[2].value).needs.contains(.viewport));
    try testing.expect(rules.contextualOf(c[3].value).needs.contains(.color));
    try testing.expect(rules.needsViewport(3) and !rules.needsViewport(0));
    var reasons: std.ArrayList(Skipped.Reason) = .empty;
    defer reasons.deinit(testing.allocator);
    for (rules.skipped) |skipped| try reasons.append(testing.allocator, skipped.reason);
    // A percentage of padding is a share of the containing block's width,
    // which the padding keeps for layout.
    try testing.expectEqual(Style.Value{ .padding = .{ .share = .all(0.1) } }, rules.values[c[8].value]);
    try testing.expectEqualSlices(Skipped.Reason, &.{.custom}, reasons.items);
}

test "rules inside @media and @container apply behind gates, and @supports is decided as the sheet is read" {
    var rules: Rules = undefined;
    const source =
        \\.a { padding: 1px }
        \\@media (width > 600px) {
        \\  .b { padding: 2px }
        \\  @container card (width > 300px) { .c { padding: 3px } }
        \\}
        \\@supports (display: grid) and (not (initial-letter: 3)) { .d { padding: 4px } }
        \\@supports (initial-letter: 3) { .e { padding: 5px } }
        \\@supports selector(.x > .y) { .f { padding: 6px } }
        \\@scope (.x) { .g { padding: 7px } }
    ;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    const gates = &rules.gates;
    try testing.expect(gates.has_media and gates.has_container);
    try testing.expectEqual(2, gates.gates.len);
    try testing.expectEqual(query.Gates.none, rules.gateOf(0));
    try testing.expectEqual(0, rules.gateOf(1));
    try testing.expectEqual(1, rules.gateOf(2));
    try testing.expectEqual(0, gates.gates[1].parent);
    try testing.expectEqual(query.Gates.bit(0) | query.Gates.bit(1), gates.gates[1].chain);
    // Every rule but the one inside the false `@supports` applies its
    // padding, the one inside `@scope` in its scope.
    for (0..rules.index.entries.len) |entry| {
        const apps = rules.applicationsOf(@intCast(entry));
        const letter = rules.sheet.rangeText(rules.sheet.rules[rules.index.entries[entry].rule].prelude)[1];
        try testing.expectEqual(letter != 'e', apps.len == 1);
    }
    var conditions: u32 = 0;
    for (rules.skipped) |skipped| conditions += @intFromBool(skipped.reason == .condition);
    // `.e`.
    try testing.expectEqual(1, conditions);
}

test "declarations directly inside a group rule nested in a style rule apply behind its gate and in its layer, CSS Nesting §nested-group-rules" {
    var rules: Rules = undefined;
    // The example of CSS Nesting §conditionals, and its kin.
    const source =
        \\@layer base, top;
        \\.foo {
        \\  display: grid;
        \\  @media (orientation: landscape) {
        \\    grid-auto-flow: column;
        \\    .x { } padding: 2px;
        \\  }
        \\  @supports (initial-letter: 3) { padding: 3px }
        \\  @layer top { gap: 4px }
        \\}
    ;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    // `.foo`, the `@media` rule as `.foo`, `.x`, the `@supports` rule and
    // the `@layer` rule as `.foo`.
    try testing.expectEqual(5, rules.index.entries.len);
    try testing.expectEqual(query.Gates.none, rules.gateOf(0));
    try testing.expectEqual(0, rules.gateOf(1));
    // Its own declarations and those after `.x`.
    var found: [2]Style.Property = undefined;
    for (rules.applicationsOf(1), &found) |app, *property| property.* = app.property;
    try testing.expectEqualSlices(Style.Property, &.{ .grid_auto_flow, .padding }, &found);
    try testing.expectEqual(Style.Value{ .padding = .{ .px = .all(2) } }, rules.values[rules.applicationsOf(1)[1].value]);
    // zui does not read `initial-letter`, so the `@supports` rule applies nothing.
    try testing.expectEqual(0, rules.applicationsOf(3).len);
    // The same selector, and so the same specificity, in the layer `top`.
    try testing.expectEqual(rules.ranks[0].normal.specificity, rules.ranks[4].normal.specificity);
    try testing.expect(rules.ranks[4].normal.layer < rules.ranks[0].normal.layer);
    try testing.expect(rules.ranks[1].normal.layer == rules.ranks[0].normal.layer);
    try testing.expectEqual(Style.Value{ .gap = .pixels(4) }, rules.values[rules.applicationsOf(4)[0].value]);
}

test "container-type, container-name and container are kept as container applications" {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, ".a { container: card / inline-size; padding: 1px } .b { container-type: size !important; container-name: bogus 1 }", null);
    defer rules.deinit(testing.allocator);
    const a = rules.containersOf(0);
    try testing.expectEqual(1, a.len);
    try testing.expect(a[0].sets_kind and a[0].sets_names);
    try testing.expectEqual(query.Container.Kind.inline_size, a[0].value.kind);
    try testing.expect(a[0].value.hasName(query.parse.atom("card")));
    const b = rules.containersOf(1);
    try testing.expectEqual(1, b.len);
    try testing.expect(b[0].is_important and b[0].sets_kind and !b[0].sets_names);
    try testing.expectEqual(Skipped.Reason.value, rules.skipped[0].reason);
}

test "a rule inside @starting-style, at the top or nested, applies nothing and is kept for the starting style, css-transitions-2 §defining-before-change-style" {
    var rules: Rules = undefined;
    const source =
        \\@starting-style { .a { opacity: 0 } }
        \\.b { opacity: 1; @starting-style { opacity: 0.5 } }
        \\@starting-style { @supports (initial-letter: 3) { .c { opacity: 0 } } }
    ;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    // `.a`, `.b` and the nested `@starting-style` rule as `.b`, and `.c`.
    try testing.expectEqual(4, rules.index.entries.len);
    var reasons: [3]u32 = @splat(0);
    for (rules.skipped) |skipped| switch (skipped.reason) {
        .starting => reasons[0] += 1,
        .condition => reasons[1] += 1,
        else => reasons[2] += 1,
    };
    // The declarations of `.a` and of the nested rule, and `.c`'s, inside
    // a false `@supports`, which applies nowhere.
    try testing.expectEqualSlices(u32, &.{ 2, 1, 0 }, &reasons);
    for (0..rules.index.entries.len) |entry| {
        const rule = rules.index.entries[entry].rule;
        // Rule 2 is `.b`, the one outside `@starting-style`.
        try testing.expectEqual(rule != 2, rules.starting_rules.isSet(rule));
        try testing.expectEqual(rule == 2, rules.applicationsOf(@intCast(entry)).len == 1);
    }
}
