//! What a window keeps to style itself from a sheet read at run time: the
//! sheet's `Rules`, the rules that match each element, and what each element
//! declared, which ranks as a style attribute, so that a field equal to its
//! default cannot override a rule. `restyle` runs after a frame's bodies and
//! restyles only the views whose bodies ran and the elements a change names.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const animation = @import("../../animation.zig");
const attached_layers = @import("../../scene/attached_layers.zig");
const layers = @import("../../scene/layers.zig");
const Diagnostics = @import("../Diagnostics.zig");
const Index = @import("../match/Index.zig");
const Input = @import("../match/Input.zig");
const Matched = @import("../match/Matched.zig");
const Declared = @import("../invalidate/Declared.zig");
const Outside = @import("../invalidate/Outside.zig");
const Seen = @import("../invalidate/Seen.zig");
const Sets = @import("../invalidate/Sets.zig");
const state_looks = @import("../invalidate/looks.zig");
const starting_styles = @import("starting.zig");
const Motions = @import("../Motions.zig");
const LinearPoints = @import("../LinearPoints.zig");
const OwnKeyframes = @import("OwnKeyframes.zig");
const OwnMotions = @import("OwnMotions.zig");
const query = @import("../query.zig");
const tree = @import("../tree.zig");
const Measured = @import("Measured.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const trace = @import("../../trace.zig");
const css_values = @import("../values.zig");
const attached_fields = @import("attached.zig");
const CustomMotions = @import("CustomMotions.zig");
const Counters = @import("Counters.zig");
const Customs = @import("Customs.zig");
const Generated = @import("Generated.zig");
const content_pictures = @import("content_pictures.zig");
const LiveReaders = @import("LiveReaders.zig");
const Resolver = @import("Resolver.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const value_motions = @import("value_motions.zig");
const zooming = @import("zoom.zig");
const line_snap = @import("line_snap.zig");
const logical = @import("../logical.zig");
const float_shape_motions = @import("float_shape_motions.zig");
const keyframe_words = @import("keyframe_words.zig");
const font_sizes = @import("font_sizes.zig");
const firsts_cascade = @import("typographic.zig");
const text_shadows = @import("text_shadows.zig");
const anchors = @import("anchors.zig");
const boxless_cascade = @import("boxless.zig");
const text_field = @import("../../field.zig");
const timelines = @import("../../animation/timelines.zig");
const view_transition = @import("../../view_transition.zig");
const visibilities = @import("../../visibility.zig");
const scrollbar = @import("../../scrollbar.zig");
const scroll = @import("../../scroll.zig");
const scene = @import("../../scene.zig");
const scrollable_overflow = @import("../../scene/scrollable_overflow.zig");
const classes = @import("../classes.zig");
const attributes = @import("attributes.zig");
const color_scheme = @import("../color_scheme.zig");
const hyphenation = @import("../hyphenation.zig");
const system_colors = @import("../system_colors.zig");
const css_color = @import("../color.zig");
const geometry = @import("../../geometry.zig");
const hit = @import("../../hit.zig");
const images = @import("../../image.zig");
const inherit = @import("../../inherit.zig");
const position = @import("../../layout/position.zig");
const text_element = @import("../../text/element.zig");
const inline_layout = @import("../../layout/inline.zig");
const bidi = @import("../../text/bidi.zig");
const Font = @import("../../text.zig").Font;
const Variant = @import("../../text.zig").Variant;
const text_wrap = @import("../../text/wrapping.zig");
const vertical = @import("../../text/vertical.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
/// The views of a window.
const Rows = std.MultiArrayList(@import("../../view.zig").Record);
const Color = geometry.Color;
const Token = tokenizer.Token;
const Styles = @This();

rules: Rules,
/// What the sheet's `content` gives the boxes of `::before` and `::after`.
generated: Generated = .empty,
/// What the sheet says of counters and list items, and the steps of each
/// view that the walk over counters reads.
counters: Counters = .empty,
/// The elements of the running bodies whose `::after` box waits until
/// they have closed, innermost last, which `Ui` keeps here, where a steady
/// frame finds the capacity it had.
afters: std.ArrayList(After) = .empty,
/// What the sheet says of transitions and animations.
motions: Motions,
/// The keyframes read for the elements whose values they need.
own_keyframes: OwnKeyframes = .{},
/// The declarations of motion that need the element.
own_motions: OwnMotions = .{},
/// The element that a restyle is at, for the values that measure one.
measured: Measured = .{},
/// The points of the `linear()` easings of every sheet so far.
linear_points: LinearPoints = .{},
matched: Matched = .{},
/// By view, as an index into the window's views.
views: std.ArrayList(View) = .empty,
/// How many times `restyle` ran, which tells a view restyled in this one.
pass: u32 = 0,
/// What restyling did since `stats` was last set to zero.
stats: Stats = .{},
/// Where a change of each thing a selector reads reaches.
sets: Sets,
/// What the pointer and the keyboard did when the sheet last followed them.
seen: Seen = .{},
/// Whether a change of what the pointer and the keyboard do waits for the
/// next restyle, which a follow that ran out of memory leaves.
has_input_change: bool = false,
/// Whether some element's columns follow a user action state.
has_followers: bool = false,
/// Whether every view restyles with the plain copy, whatever it needs, so
/// that a test sees what that copy does with a feature. Only a test sets it.
is_plain_forced: if (builtin.is_test) bool else void = if (builtin.is_test) false else {},
/// The elements a change reaches, to match again, and those whose rules
/// read a state that changed on them, to restyle again.
pending: std.ArrayList(tree.Element) = .empty,
stated: std.ArrayList(tree.Element) = .empty,
/// Those of `pending` that lost their last rule that sets what a record of
/// the element holds, in the order of the elements.
unrecorded: std.ArrayList(tree.Element) = .empty,
/// The elements whose user action states changed, which `followInput`
/// finds, and the features that the bodies that ran changed, which
/// `followBodies` finds, with room to find them by key.
changes: std.ArrayList(Seen.Change) = .empty,
declared_changes: std.ArrayList(Declared.Change) = .empty,
outside: Outside = .{},
keys: std.hash_map.Auto(Tape.Key, u32) = .empty,
/// The entries of the element being restyled that apply in its states, and
/// the room `invalidate.looks` cascades each state's entries in.
applicable: std.ArrayList(u32) = .empty,
scratch: std.ArrayList(u32) = .empty,
/// The `text-align` that the element being restyled inherits, which
/// `restyleView` sets for `shareOrCascade` only while it tracks one, so as
/// not to pass it to every element.
outer_align: inline_layout.TextAlign = .start,
/// The flow that the element being restyled inherits, which
/// `restyleView` sets for `shareOrCascade` only while it tracks one, as it
/// sets `outer_align`.
outer_flow: logical.Flow = .initial,
/// What the picture boxes inside the generated box that `styleGenerated`
/// styled last show, which `restyleView` styles after it.
shown_pictures: content_pictures.Shown = .none,
/// What the last run of each body read with `Ui.inherited` inside its own
/// elements, which each restyle of its view compares with what it computes.
reads: std.ArrayList(Read) = .empty,
/// What the targets the sheet changed in a view held before a restyle
/// with no body put them back.
targets_before: std.ArrayList(TargetLooks) = .empty,
/// For each gate of the sheet, whether it is open. Only the media gates
/// use it: a container gate is open for one element and shut for another.
media_open: []bool = &.{},
/// What the window was when the media gates were last evaluated, or null
/// before the first time.
environment: ?query.Environment = null,
/// The bits of the media gates that opened or shut since the elements
/// behind them were restyled, which a restyle that ran out of memory
/// leaves for the next.
flipped: u64 = 0,
/// Whether a query container changed its size, its type or its names
/// since the elements that query one were last checked.
has_container_change: bool = false,
/// Whether a media gate that opened or shut moved a layer, which ranks
/// every entry again, since the views were last restyled.
is_reordered: bool = false,
/// The entries of the element being restyled whose gates are open.
open: std.ArrayList(u32) = .empty,
/// The custom properties the elements compute, and their contextual
/// values computed for them.
customs: Customs = .empty,
resolver: Resolver = .{},
/// The root's font size and line height, which `rem` and `rlh` measure,
/// from its last restyle.
root_font: style.Inherited.Resolved = .{},
/// The proportions of the fonts other than the window's own that `cap`,
/// `ch` and `lh` measured.
fonts: Fonts = .{},
/// Room for the custom properties the element being restyled declares,
/// and the rank of each.
own_customs: std.ArrayList(Customs.Own) = .empty,
own_ranks: std.ArrayList(CustomDeclaration) = .empty,
/// Room for the names of those its rules declare, as `Rules.CustomApplication`
/// numbers them.
own_names: std.ArrayList(u32) = .empty,
/// Whether `own_customs` is of the element being restyled, which one whose
/// map was found among those kept gathered nothing of.
has_own_customs: bool = false,
/// Room for what the element being restyled declares custom properties in:
/// `custom_entries` entries that apply to it, then a word no entry is and
/// what `keyDeclaredCustoms` adds.
custom_key: std.ArrayList(u32) = .empty,
custom_entries: usize = 0,
/// Whether the elements being restyled may declare custom properties: the
/// sheet declares some, or the view's body gave its elements some with
/// `Ui.setCustom`. Set for each view, so that an element of a view with
/// neither pays one test.
steps_customs: bool = false,
/// Whether a rule or a keyframe of the sheet declares a custom property.
declares_customs: bool = false,
/// The transitions of custom properties, and whether the sheet's
/// transitions may move any: an item names one or allows discrete motion,
/// or the sheet registers properties, which `all` moves.
custom_motions: CustomMotions = .{},
moves_customs: bool = false,
/// The elements whose moving custom properties a frame follows by writing
/// only what their live values reach.
live_readers: LiveReaders = .{},
/// What the cascade gave the last elements of the view being restyled,
/// which a sibling that would compute the same takes instead.
sharing: Sharing = .{},
/// Where the rare groups of the styles being restyled live, as `Style`
/// says. Each restyle resets it and keeps its capacity, so that no style
/// outlives the restyle that computed it.
rare: std.heap.ArenaAllocator,
/// What restyling keeps for the first lines and the first letters of the
/// view being restyled.
firsts: firsts_cascade.Scratch = .{},
/// What restyling keeps for the elements that a rule inside `@starting-style`
/// matches.
starting: starting_styles.Kept = .{},
/// What restyling keeps for the elements that make no box.
boxless: boxless_cascade.Kept = .{},

/// An element whose `::after` box `Ui` declares once the element has
/// closed, at the next append of its body or at the end of the body.
pub const After = struct {
    /// The view whose body declared it, and its index in that view's tape.
    view: u32,
    node: u32,
    /// Where the element stands in `Core.open` while it is open.
    depth: u32,
    /// What `Generated.Plan` gives the box.
    box: Generated.Plan.Box,
};

pub const View = struct {
    /// The view's `renders` when its elements were last restyled, or null
    /// for a row never restyled or whose view was destroyed since.
    renders: ?u32 = null,
    /// The `pass` that last restyled it.
    pass: u32 = 0,
    /// What the elements the sheet restyled declared, in declaration order,
    /// and the decors and records of those that declared any.
    saved: std.ArrayList(Kept) = .empty,
    extras: std.ArrayList(Extra) = .empty,
    /// The lists of the restyle before, which a restyle with no body reads
    /// what the elements declared from, as a tape keeps `last_texts`.
    last_saved: std.ArrayList(Kept) = .empty,
    last_extras: std.ArrayList(Extra) = .empty,
    /// The transitions and animations the sheet gives the view's elements,
    /// which `animation` reads beside what their bodies declare.
    motions: std.ArrayList(animation.Declared) = .empty,
    /// The group each element hands down, from the last restyle of the
    /// view, which a restyle of one element reads its parent's from.
    groups: std.ArrayList(inherit.Group) = .empty,
    /// The targets the sheet changed or added, in declaration order, each
    /// with what it held before.
    targets: std.ArrayList(SavedTarget) = .empty,
    /// The elements whose columns follow user action states, in
    /// declaration order.
    followers: std.ArrayList(Follower) = .empty,
    /// What the elements declared for selectors when its body last ran.
    declared: Declared = .{},
    /// The bits of the gates its elements' entries sit behind, which a
    /// change of a media gate reaches it through.
    reach: u64 = 0,
    /// Its elements that are query containers, in declaration order, and
    /// those of the restyle before, which a container's size is carried
    /// over from while its view waits for layout.
    containers: std.ArrayList(QueryContainer) = .empty,
    last_containers: std.ArrayList(QueryContainer) = .empty,
    /// Its elements with entries behind a container gate, in declaration
    /// order.
    queried: std.ArrayList(Queried) = .empty,
    /// The custom properties of each element, from the last restyle of the
    /// view, which a restyle of one element reads its parent's from, and
    /// those its slot handed it then.
    customs: std.ArrayList(Customs.Map) = .empty,
    handed_customs: Customs.Map = .empty,
    /// For each element, the `text-align` and the `direction` it hands
    /// down, which inherit (css-text-3 §text-align-property,
    /// css-writing-modes-4 §2.1), and those its slot handed the view. The
    /// lists are empty while no rule of the sheet sets either and the slot
    /// hands the initial ones, which most views are.
    aligns: std.ArrayList(inline_layout.TextAlign) = .empty,
    flows: std.ArrayList(logical.Flow) = .empty,
    handed_align: inline_layout.TextAlign = .start,
    handed_flow: logical.Flow = .initial,
    /// The effective zoom of each element (css-viewport-1 §zoom-property), and
    /// of the element that its slot is, where a rule of the sheet sets one.
    zooms: std.ArrayList(f32) = .empty,
    handed_zoom: f32 = 1,
    /// The visibility and the `pointer-events` its slot handed it when a
    /// restyle last looked, where a transition may move one.
    handed_visibility: visibilities.Visibility = .visible,
    handed_pointer_events: hit.PointerEvents = .auto,
    /// The elements whose rules set `interpolate-size`, in the order of the
    /// elements, with what they set, from which an element finds what it
    /// inherits (css-values-5 §interpolate-size). Only an element with a
    /// transition asks, so an element pays nothing for it.
    sizes: std.ArrayList(SizesSet) = .empty,
    /// Whether its last restyle weighed each box's own `cursor` against the
    /// sheet's rules, as it does where a rule of the sheet sets one.
    weighs_cursor: bool = false,
    /// The room of the text of each box that `::before` and `::after`
    /// generate, from the restyle after its body last ran.
    rooms: Generated.Rooms = .{},

    fn deinit(view: *View, gpa: Allocator) void {
        view.rooms.deinit(gpa);
        view.customs.deinit(gpa);
        view.aligns.deinit(gpa);
        view.flows.deinit(gpa);
        view.zooms.deinit(gpa);
        view.sizes.deinit(gpa);
        view.containers.deinit(gpa);
        view.last_containers.deinit(gpa);
        view.queried.deinit(gpa);
        view.motions.deinit(gpa);
        view.saved.deinit(gpa);
        view.last_saved.deinit(gpa);
        view.extras.deinit(gpa);
        view.last_extras.deinit(gpa);
        view.groups.deinit(gpa);
        view.targets.deinit(gpa);
        view.followers.deinit(gpa);
        view.declared.deinit(gpa);
    }

    /// The `text-align` of the element around element `node` of `tape`, the
    /// view's tape, as far as `aligns` follows any.
    pub fn alignAround(view: *const View, tape: *const Tape, node: u32) inline_layout.TextAlign {
        if (view.aligns.items.len <= node) return .start;
        const parent = tape.nodes.items(.parent)[node];
        return if (parent == node) view.handed_align else view.aligns.items[parent];
    }

    /// The flow of the element around element `node` of `tape`, the view's
    /// tape, or null while no element's is kept. Out of line, as few views
    /// keep any.
    pub noinline fn flowAround(view: *const View, tape: *const Tape, node: u32) ?logical.Flow {
        if (view.flows.items.len <= node) return null;
        const parent = tape.nodes.items(.parent)[node];
        return if (parent == node) view.handed_flow else view.flows.items[parent];
    }

    /// The flow of element `node` of `tape`, whose computed style is `computed`,
    /// while the view keeps any.
    noinline fn flowOf(view: *const View, tape: *const Tape, node: u32, computed: *const Style) logical.Flow {
        const outer = view.flowAround(tape, node).?;
        return .{
            .mode = modeOf(computed) orelse outer.mode,
            .is_rtl = if (computed.text_direction) |direction| direction == .right_to_left else outer.is_rtl,
        };
    }

    /// Whether element `node` of `tape` lies in another flow than the initial
    /// one, or has a mode that its body declared, which the rules around it may
    /// take back.
    noinline fn isFlowed(view: *const View, tape: *const Tape, node: u32) bool {
        return view.flowAround(tape, node).? != logical.Flow.initial or tape.modeOf(node).isVertical();
    }

    /// Makes the list of this restyle that of the restyle before, and
    /// empties it. Empties both when the view's body ran, since its tape
    /// holds what it declared.
    fn turn(view: *View, has_run: bool) void {
        std.mem.swap(std.ArrayList(Kept), &view.saved, &view.last_saved);
        std.mem.swap(std.ArrayList(Extra), &view.extras, &view.last_extras);
        view.saved.clearRetainingCapacity();
        view.extras.clearRetainingCapacity();
        if (has_run) {
            view.last_saved.clearRetainingCapacity();
            view.last_extras.clearRetainingCapacity();
        }
    }

    /// Makes room to keep one more element in `saved`.
    pub fn ensureUnusedSaved(view: *View, gpa: Allocator, saved: *const Saved) Allocator.Error!void {
        try view.saved.ensureUnusedCapacity(gpa, 1);
        if (!saved.isBare()) try view.extras.ensureUnusedCapacity(gpa, 1);
    }

    /// Keeps `saved` at `at` in `saved`, after `ensureUnusedSaved` made room.
    pub fn insertSavedAssumeCapacity(view: *View, at: usize, saved: *const Saved) void {
        var kept: Kept = .{ .node = saved.node, .layout = saved.layout, .paint = saved.paint, .extra = Kept.none };
        if (!saved.isBare()) {
            kept.extra = @intCast(view.extras.items.len);
            view.extras.appendAssumeCapacity(.{ .decor = saved.decor, .records = saved.records.toValues() });
        }
        view.saved.insertAssumeCapacity(at, kept);
    }
};

/// What a view keeps of a `Saved`: the columns in line, and the decor and
/// the records, which few elements declare, in a list beside, so that the
/// lists of a view of many elements stay small and a new sheet's first
/// restyle faults in few pages.
pub const Kept = struct {
    node: u32,
    layout: Tape.Layout,
    paint: Tape.Paint,
    /// Its decor and records in the list beside, or `none` when it
    /// declared neither.
    extra: u32,

    const none = std.math.maxInt(u32);

    /// Gives `result` what the element declared, with its decor and records
    /// from `extras`, whose rare records it points at, good while `extras`
    /// stands.
    pub fn read(kept: *const Kept, extras: []const Extra, result: *Saved) void {
        result.node = kept.node;
        result.layout = kept.layout;
        result.paint = kept.paint;
        if (kept.extra == none) {
            result.decor = null;
            result.records = .{};
            return;
        }
        const extra = &extras[kept.extra];
        result.decor = extra.decor;
        result.records = extra.records.borrow();
    }
};

/// The decor and the records that one element of a view declared.
pub const Extra = struct {
    decor: ?Tape.Decor,
    records: Style.Records.Values,
};

/// What an element's columns and decor held before a sheet restyled it,
/// which is what its body declared.
pub const Saved = struct {
    node: u32,
    layout: Tape.Layout,
    paint: Tape.Paint,
    /// Its decor, or null when it declared none.
    decor: ?Tape.Decor,
    /// Its flexbox, grid, 3D record and clip.
    records: Style.Records = .{},

    /// Its style, with its rare groups written into `arena`.
    pub fn style(saved: *const Saved, arena: Allocator) Allocator.Error!Style {
        var result = try Style.fromColumns(arena, saved.layout, saved.paint, saved.decor);
        try result.putRecords(arena, &saved.records);
        return result;
    }

    /// Whether it declared no decor and no record, which hold the node
    /// they belong to, so that two elements that declared the same columns
    /// declared the same.
    fn isBare(saved: *const Saved) bool {
        return saved.decor == null and saved.records.isEmpty();
    }
};

/// The styles the cascade computed for the last elements of one view, for a
/// sibling with the same rules, declarations and parent to take, as Servo's
/// style sharing cache does. A style sits in a slot its key's hash picks,
/// and the slots keep their capacity, so that a steady frame allocates
/// nothing here.
const Sharing = struct {
    slots: [capacity]Shared = @splat(.{}),
    /// The slot of an element that shares with no sibling.
    lone: Shared = .{},
    /// How many times the slots were cleared. A slot written before the
    /// last clear holds nothing a sibling may take.
    generation: u64 = 0,

    /// Enough for each kind of cell of a row to keep its slot: the rows of
    /// the benchmark's sheet scene hold 28 kinds, seven classes, each with
    /// and without a second, in odd and even places.
    const capacity = 64;

    /// What one element computed, and what a sibling must share with it to
    /// take that.
    const Shared = struct {
        /// The hash of its key, and the clear it was written after, or
        /// `never` for a slot that holds nothing a sibling may take.
        hash: u64 = 0,
        generation: u64 = never,
        /// The element's parent, in the view.
        parent: u32 = 0,
        /// Its open entries, its custom properties, what it declared, and
        /// its user action states and whether a look falls short of what is
        /// inside it, which count only when one of its entries requires a state.
        entries: std.ArrayList(u32) = .empty,
        customs: Customs.Map = .empty,
        layout: Tape.Layout = undefined,
        paint: Tape.Paint = undefined,
        attached: style.Inherited = .{},
        now: Input.States = .empty,
        is_look_short: bool = false,
        /// What it declared as a style, what the cascade gave it, and the
        /// entries that apply in its states now.
        declared: Style = .{},
        styled: state_looks.Styled = .{ .computed = .{} },
        applicable: std.ArrayList(u32) = .empty,
        /// The records its style wrote to an element that declared none and
        /// held none, which a sibling's style then writes too, with its own
        /// node in the rare layout record, or null when they name the
        /// element in another record, or no such element was restyled.
        bare_records: ?Style.Records = null,
        /// What its style asks of its target past the looks, or null for
        /// what it declared.
        pointer: ?Pointer = null,
        /// The color that the lines of its decoration take, as `currentOf` gives
        /// it. Siblings that share the style share their parent and so the color,
        /// so `put` reads it here.
        current_color: Color = .transparent,
        /// Whether the picture of its `content` stands in place of the element,
        /// in a sheet of `Rules.Feature.replaced`.
        is_replaced: bool = false,
        /// What a transition may do to a value of it, in a sheet of
        /// `Rules.Feature.value_motions`.
        values: value_motions.Changes = .none,

        const never = std.math.maxInt(u64);

        fn deinit(shared: *Shared, gpa: Allocator) void {
            shared.entries.deinit(gpa);
            shared.applicable.deinit(gpa);
        }

        fn isFor(shared: *const Shared, comptime extended: bool, parent: u32, entries: []const u32, customs: Customs.Map, declared: *const Saved, attached: style.Inherited, now: Input.States, is_look_short: bool) bool {
            // Which copy of the restyle calls it, as `restyleView` says.
            _ = extended;
            return shared.parent == parent and shared.customs == customs and shared.is_look_short == is_look_short and
                std.mem.eql(u32, shared.entries.items, entries) and std.meta.eql(shared.now, now) and
                std.meta.eql(shared.attached, attached) and std.meta.eql(shared.layout, declared.layout) and
                std.meta.eql(shared.paint, declared.paint);
        }
    };

    fn deinit(sharing: *Sharing, gpa: Allocator) void {
        for (&sharing.slots) |*slot| slot.deinit(gpa);
        sharing.lone.deinit(gpa);
    }

    /// Forgets every style, for another view.
    fn clear(sharing: *Sharing) void {
        sharing.generation += 1;
    }

    /// The hash of what picks the slot of an element under `parent` with
    /// the open entries `entries`, the custom properties `customs` and the
    /// user action states `now`, so that a hovered sibling takes no slot
    /// from the others. The rest of its key is compared and not hashed.
    fn hashOf(comptime extended: bool, parent: u32, entries: []const u32, customs: Customs.Map, now: Input.States) u64 {
        // Which copy of the restyle calls it, as `restyleView` says.
        _ = extended;
        var states: u64 = 0;
        var each = now.iterator();
        while (each.next()) |state| states |= @as(u64, 1) << @intCast(@backingInt(state));
        // One call of the one-shot hash with the rest of the key in its seed:
        // three updates of the streaming hasher cost about 250 instructions an
        // element in the benchmark's sheet scenes.
        const seed = std.hash.int((@as(u64, parent) << 32) | @backingInt(customs)) ^ states;
        return std.hash.Wyhash.hash(seed, std.mem.sliceAsBytes(entries));
    }

    /// The slot of the key hashed `hash`, which holds a sibling's style when it
    /// was written since the last clear and `Shared.isFor` the element, and is
    /// written over otherwise. A key has two places, one for each half of its
    /// hash: with one place, the styles of a row of the benchmark's sheet threw
    /// each other out of the 64 slots often enough to cost 3%.
    fn slotOf(sharing: *Sharing, hash: u64) *Shared {
        const first = &sharing.slots[hash % capacity];
        if (first.hash == hash or first.generation != sharing.generation) return first;
        const second = &sharing.slots[(hash >> 32) % capacity];
        if (second.hash == hash or second.generation != sharing.generation) return second;
        return first;
    }

    /// Whether `slot` holds a style written since the last clear for the
    /// key hashed `hash`.
    fn isLive(sharing: *const Sharing, slot: *const Shared, hash: u64) bool {
        return slot.generation == sharing.generation and slot.hash == hash;
    }

    /// The slot of an element that shares with no sibling.
    fn alone(sharing: *Sharing) *Shared {
        const slot = &sharing.lone;
        slot.bare_records = null;
        slot.current_color = .transparent;
        slot.is_replaced = false;
        return slot;
    }
};

/// An element that is a query container, and the size of its content box
/// at its last layout, or null before one.
pub const QueryContainer = struct {
    node: u32,
    container: query.Container,
    size: ?geometry.Size,

    fn isSame(a: QueryContainer, b: QueryContainer) bool {
        return a.node == b.node and std.meta.eql(a.container, b.container);
    }
};

/// An element with entries behind a container gate, and a hash of those of
/// its entries that were open when it was last restyled.
pub const Queried = struct {
    node: u32,
    open: u64,
};

/// A target the sheet changed, or added where `original` is null, and the
/// payload of its element, which holds a box's shape of the pointer, where
/// the sheet changed that too.
pub const SavedTarget = struct {
    node: u32,
    original: ?Tape.Target,
    payload: ?u32 = null,
};

/// What the sheet gives an element's target past its looks: whether the
/// element is a scroll container, which the wheel then finds, and the
/// shape of the pointer over it, which its payload holds.
pub const Pointer = struct {
    scrolls: bool,
    cursor: style.Cursor,

    /// What `computed` asks of the target of an element that declared
    /// `declared`, or null when that is what it declared.
    fn of(declared: *const Style, computed: *const Style) ?Pointer {
        const scrolls = scrollsOf(computed);
        if (computed.cursor == declared.cursor and scrolls == scrollsOf(declared)) return null;
        return .{ .scrolls = scrolls, .cursor = computed.cursor };
    }

    fn scrollsOf(s: *const Style) bool {
        return classes.overflowOf(s.overflow_x, s.overflow_y).scroll != .none and s.display != .contents;
    }
};

/// An element whose columns follow the user action states `states`.
pub const Follower = struct {
    node: u32,
    states: Input.States,
};

/// What a target holds that the sheet sets, its flags and its looks, and what
/// paint wrote in it.
const TargetLooks = struct {
    node: u32,
    record: u32,
    alpha: f32,
    flags: Tape.Target.Flags,
    hover: Tape.Target.Look,
    active: Tape.Target.Look,
    focus: Tape.Target.Look,

    fn of(target: *const Tape.Target) TargetLooks {
        return .{ .node = target.node, .record = target.record, .alpha = target.alpha, .flags = target.flags, .hover = target.hover, .active = target.active, .focus = target.focus };
    }

    /// Gives `target`, which the sheet may have added anew, what paint had
    /// written in it, and returns true when it holds the same looks. One with
    /// others stays as it is.
    fn settle(looks: *const TargetLooks, target: *Tape.Target) bool {
        if (!areSame(looks, target)) return false;
        target.record = looks.record;
        target.alpha = looks.alpha;
        return true;
    }

    /// Whether the sheet set the same in `a`, a target or its looks, and in `b`.
    fn areSame(a: anytype, b: *const Tape.Target) bool {
        return a.node == b.node and a.flags == b.flags and eqlLook(a.hover, b.hover) and eqlLook(a.active, b.active) and eqlLook(a.focus, b.focus);
    }

    /// Whether two looks set the same fields to the same values. The
    /// fields a look does not set are undefined.
    fn eqlLook(a: Tape.Target.Look, b: Tape.Target.Look) bool {
        inline for (@typeInfo(style.Look).@"struct".field_names) |name| {
            if (!std.meta.eql(a.get(name), b.get(name))) return false;
        }
        return true;
    }
};

/// A group that a body read with `Ui.inherited` inside its own element
/// `node` of view `view`.
pub const Read = struct {
    view: u32,
    node: u32,
    group: inherit.Group,
    /// The view's `renders` in the run that read it.
    renders: u32,
};

/// Forgets the group of every element, as `inherit.forget` does those of the
/// window. An element that something reaches before `restyleAll` waits for it.
pub fn forgetGroups(styles: *Styles) void {
    for (styles.views.items) |*view| view.groups.clearRetainingCapacity();
}

/// The group that the last restyle computed for element `node` of view
/// `row`, the sheet's values in it, or null when no restyle reached it.
/// The body that asks may have declared other elements before it since,
/// so `noteRead` keeps what it read for the restyle to check.
pub fn groupAt(styles: *const Styles, row: u32, node: u32) ?inherit.Group {
    if (row >= styles.views.items.len) return null;
    const groups = styles.views.items[row].groups.items;
    return if (node < groups.len) groups[node] else null;
}

/// Keeps that the running body of view `row` read `group` inside its own
/// element `node`, so that the restyle runs it again in the same frame when
/// it computes another group there (css-cascade-5 §inheriting).
pub fn noteRead(styles: *Styles, core: *const Core, row: u32, node: u32, group: inherit.Group) Allocator.Error!void {
    const renders = core.views.items(.renders)[row];
    // What an earlier run of the body read is not what it shows now.
    var i: usize = 0;
    while (i < styles.reads.items.len) {
        const read = styles.reads.items[i];
        if (read.view == row and read.renders != renders) {
            _ = styles.reads.swapRemove(i);
        } else i += 1;
    }
    try styles.reads.append(core.gpa, .{ .view = row, .node = node, .group = group, .renders = renders });
}

/// Marks to run again each body that read inside its own elements a group
/// other than the restyle of view `row` computed there.
fn checkReads(styles: *const Styles, core: *Core, row: u32, groups: []const inherit.Group) void {
    const renders = core.views.items(.renders)[row];
    for (styles.reads.items) |read| {
        if (read.view != row or read.renders != renders) continue;
        if (read.node >= groups.len or groups[read.node] != read.group) return core.invalidate(row);
    }
}

/// What giving a window a sheet fails with: memory alone, since a sheet
/// is read with the error recovery of CSS Syntax Level 3.
pub const Error = Allocator.Error;

/// What restyling did.
pub const Stats = struct {
    /// Views whose elements were restyled.
    views: u32 = 0,
    /// Views among those restyled with the extended copy of the loop over
    /// their elements, as `restyleView` says.
    extended: u32 = 0,
    /// Elements whose rules were applied.
    elements: u64 = 0,
    /// Elements among those that took what the cascade gave a sibling that
    /// declared the same, with the same rules and parent, and cascaded
    /// nothing.
    shared: u64 = 0,
    /// Elements whose columns a sheet changed.
    changed: u64 = 0,
    /// Elements that a change of a state or of what a body declared reached
    /// through the invalidation sets, which were matched again alone.
    rematched: u64 = 0,
    /// Elements restyled alone, with no restyle of their view.
    alone: u64 = 0,
    /// Elements restyled alone because a media gate around one of their
    /// entries opened or shut.
    conditioned: u64 = 0,
    /// Elements restyled alone after a layout gave a query container they
    /// query another size.
    requeried: u64 = 0,
    /// Elements whose declarations of custom properties were gathered and
    /// substituted, which those with rules and a parent met before spare.
    gathered: u64 = 0,
    /// Elements whose transitions and animations were worked out for the custom
    /// properties that may move, which those whose map stays spare.
    looked: u64 = 0,
    /// Elements whose moving custom properties a frame followed with no
    /// restyle, by writing only what their live values reach.
    followed: u64 = 0,
};

/// Creates the styles of a window from `source`, which is read with error
/// recovery as `Rules.init` reads it, and `diagnostics` says what was
/// dropped.
pub fn create(gpa: Allocator, source: []const u8, diagnostics: ?*Diagnostics) Error!*Styles {
    const styles = try gpa.create(Styles);
    errdefer gpa.destroy(styles);
    styles.* = .{ .rules = undefined, .motions = undefined, .sets = undefined, .rare = .init(gpa) };
    try styles.rules.init(gpa, source, diagnostics);
    errdefer styles.rules.deinit(gpa);
    errdefer styles.customs.deinit(gpa);
    try styles.customs.register(gpa, &styles.rules.sheet);
    styles.customs.tests = styles.rules.tests;
    styles.generated = try .init(gpa, &styles.rules);
    errdefer styles.generated.deinit(gpa);
    styles.rules.index.generated.holds_pictures = styles.generated.mayHoldPictures();
    styles.counters = try .init(gpa, &styles.rules, &styles.generated);
    errdefer styles.counters.deinit(gpa);
    errdefer styles.linear_points.deinit(gpa);
    styles.motions = try .init(gpa, &styles.rules, &styles.linear_points);
    errdefer styles.motions.deinit(gpa);
    if (styles.rules.has_control_colors) try styles.registerControls(gpa);
    styles.noteMotions();
    styles.sets = try .init(gpa, &styles.rules.index);
    errdefer styles.sets.deinit(gpa);
    styles.media_open = try gpa.alloc(bool, styles.rules.gates.gates.len);
    @memset(styles.media_open, false);
    return styles;
}

pub fn destroy(styles: *Styles, gpa: Allocator) void {
    for (styles.views.items) |*view| view.deinit(gpa);
    styles.views.deinit(gpa);
    styles.matched.deinit(gpa);
    styles.motions.deinit(gpa);
    styles.own_keyframes.deinit(gpa);
    styles.own_motions.deinit(gpa);
    styles.measured.deinit(gpa);
    styles.linear_points.deinit(gpa);
    styles.sets.deinit(gpa);
    styles.seen.deinit(gpa);
    styles.pending.deinit(gpa);
    styles.stated.deinit(gpa);
    styles.unrecorded.deinit(gpa);
    styles.changes.deinit(gpa);
    styles.declared_changes.deinit(gpa);
    styles.outside.deinit(gpa);
    styles.keys.deinit(gpa);
    styles.applicable.deinit(gpa);
    styles.reads.deinit(gpa);
    styles.scratch.deinit(gpa);
    styles.targets_before.deinit(gpa);
    styles.open.deinit(gpa);
    styles.customs.deinit(gpa);
    styles.custom_motions.deinit(gpa);
    styles.live_readers.deinit(gpa);
    styles.resolver.deinit(gpa);
    styles.fonts.list.deinit(gpa);
    styles.own_customs.deinit(gpa);
    styles.own_ranks.deinit(gpa);
    styles.own_names.deinit(gpa);
    styles.custom_key.deinit(gpa);
    styles.sharing.deinit(gpa);
    styles.rare.deinit();
    gpa.free(styles.media_open);
    styles.generated.deinit(gpa);
    styles.counters.deinit(gpa);
    styles.afters.deinit(gpa);
    styles.firsts.deinit(gpa);
    styles.starting.deinit(gpa);
    styles.boxless.deinit(gpa);
    styles.rules.deinit(gpa);
    gpa.destroy(styles);
}

/// Styles `core` from `source`, or from no sheet when it is null, and marks
/// what changed for the next frame to lay out. A sheet that holds an error
/// loses what CSS drops for it, and `diagnostics` says what was dropped.
/// Only memory fails. A new sheet restyles every view, runs no body, and
/// starts the transitions of the values it changes.
pub fn setSheet(core: *Core, source: ?[]const u8, diagnostics: ?*Diagnostics) Error!void {
    const had_sheet = core.styles != null;
    try replaceSheet(core, source, diagnostics, false);
    // A component declares the fields of its plain look where the window
    // has no sheet and none of them where it has one, so its body runs.
    if (core.component_looks.is_offered and had_sheet != (core.styles != null)) runAll(core, Core.root);
}

/// Reads the sheet again with the looks that bodies offered since it was
/// read, and restyles every view from it, as a new sheet does. Out of
/// line, since a window meets a look once. The text and the errors of the
/// sheet as it was stay for the diagnostics a program holds of them.
noinline fn takeLooks(styles: *Styles, core: *Core) Allocator.Error!void {
    try core.component_looks.retired.ensureUnusedCapacity(core.gpa, 1);
    return replaceSheet(core, styles.rules.written(), null, true);
}

/// Puts back what the transitions and animations of element `alone` of the
/// view at row `row`, or of the whole view when it is null, show to what was
/// declared, before a restyle of it with no body, so that the take-in after
/// it tells the values the restyle changed from those a motion wrote.
/// `takeInMotions` takes them in again.
pub fn restoreMotions(styles: *Styles, core: *Core, row: u32, alone: ?u32) Allocator.Error!void {
    if (core.scene.animations.entries.count() == 0) return;
    // `inherit` reads the columns of an element that is not restyled.
    if (styles.rules.hands_down) try animation.restoreMoving(core);
    if (alone) |node| try animation.restoreElement(core, row, node) else try animation.restoreView(core, row);
}

/// Takes in the transitions and animations of what a restyle with no body
/// restyled: starts those whose values it changed, as a body's change does
/// (css-transitions-1 §3), and writes what moves back into the columns.
fn takeInMotions(styles: *Styles, core: *Core) Allocator.Error!void {
    if (styles.motions.has_widened) try styles.followWidened(core);
    if (core.scene.animations.isNoted()) try animation.takeDeclared(core, false);
}

/// Restyles every view once a `var()` in a transition gave the first that
/// moves a custom property or a property of `Motions.Stepped`, whose values the
/// cascade kept for no element.
noinline fn followWidened(styles: *Styles, core: *Core) Allocator.Error!void {
    styles.motions.has_widened = false;
    styles.moves_customs = styles.movesCustoms();
    if (styles.motions.stepping.len != 0) styles.noteStepping();
    boxless_cascade.noteSheet(styles);
    try boxless_cascade.begin(styles, core);
    styles.pass +%= 1;
    try styles.restyleAll(core);
}

/// Styles `core` from `source` as `setSheet` says. With `keeps_text` the
/// text is the one the window has, read again with its looks, and the
/// sheet read before stays in `Look.Taken.retired`, which has room for it.
///
/// What the window drew from the sheet before points into it, and what moves
/// starts from what it gave, so it is freed once every view is restyled and
/// `animation` took in what they declare.
fn replaceSheet(core: *Core, source: ?[]const u8, diagnostics: ?*Diagnostics, keeps_text: bool) Error!void {
    const gpa = core.gpa;
    const text = source orelse {
        const styles = core.styles orelse return;
        if (styles.makesBoxes()) runAll(core, Core.root);
        animation.restoreDeclared(core);
        styles.restoreAll(core);
        boxless_cascade.forget(styles, core);
        core.keeping.is_for_motions = false;
        text_shadows.forgetAll(core);
        core.scene.animations.keepLists(core);
        anchors.forgetAll(core);
        timelines.forgetNamed(core);
        styles.counters.forgetBullets(core);
        core.styles = null;
        defer {
            core.forgetKept();
            styles.destroy(gpa);
            core.component_looks.clear(gpa);
        }
        // The texts and icons took what the sheet handed down.
        try inherit.restyleAll(core);
        try animation.takeDeclared(core, true);
        return view_transition.restyle(core);
    };
    const styles = core.styles orelse {
        const made = try create(gpa, text, diagnostics);
        animation.restoreDeclared(core);
        core.styles = made;
        if (made.makesBoxes()) runAll(core, Core.root);
        // Even a sheet that matches nothing takes a frame, so that the
        // caller sees one.
        inherit.markLayout(core, Core.root);
        try made.restyleWhole(core);
        return view_transition.restyle(core);
    };
    var next: Rules = undefined;
    try next.initWith(gpa, text, core.component_looks.list.items, diagnostics);
    var next_motions = Motions.init(gpa, &next, &styles.linear_points) catch |err| {
        next.deinit(gpa);
        return err;
    };
    const next_sets = Sets.init(gpa, &next.index) catch |err| {
        next_motions.deinit(gpa);
        next.deinit(gpa);
        return err;
    };
    const next_open = gpa.alloc(bool, next.gates.gates.len) catch |err| {
        var sets = next_sets;
        sets.deinit(gpa);
        next_motions.deinit(gpa);
        next.deinit(gpa);
        return err;
    };
    const next_generated = Generated.init(gpa, &next) catch |err| {
        gpa.free(next_open);
        var sets = next_sets;
        sets.deinit(gpa);
        next_motions.deinit(gpa);
        next.deinit(gpa);
        return err;
    };
    const next_counters = Counters.init(gpa, &next, &next_generated) catch |err| {
        var generated = next_generated;
        generated.deinit(gpa);
        gpa.free(next_open);
        var sets = next_sets;
        sets.deinit(gpa);
        next_motions.deinit(gpa);
        next.deinit(gpa);
        return err;
    };
    // The boxes of `::before` and `::after` are declared by the bodies,
    // for the elements the sheet may give one.
    if (styles.makesBoxes() or !next.index.generated.isEmpty()) runAll(core, Core.root);
    var last_generated = styles.generated;
    styles.generated = next_generated;
    next.index.generated.holds_pictures = next_generated.mayHoldPictures();
    styles.counters.forgetBullets(core);
    styles.counters.deinit(gpa);
    styles.counters = next_counters;
    @memset(next_open, false);
    gpa.free(styles.media_open);
    styles.media_open = next_open;
    styles.environment = null;
    styles.flipped = 0;
    animation.restoreDeclared(core);
    core.scene.animations.keepLists(core);
    var last_motions = styles.motions;
    styles.motions = next_motions;
    var last_rules = styles.rules;
    last_rules.index.sheet = &last_rules.sheet;
    styles.rules = next;
    defer {
        core.forgetKept();
        styles.resolver.freeForgotten(gpa);
        styles.own_keyframes.freeForgotten(gpa);
        last_motions.deinit(gpa);
        last_generated.deinit(gpa);
        if (keeps_text) {
            core.component_looks.retired.appendAssumeCapacity(last_rules.deinitKeepingText(gpa));
        } else {
            last_rules.deinit(gpa);
            core.component_looks.freeRetired(gpa);
        }
    }
    styles.sets.deinit(gpa);
    styles.sets = next_sets;
    anchors.forgetAll(core);
    timelines.forgetNamed(core);
    try styles.resolver.forget(gpa);
    styles.resolver.reset(gpa);
    styles.own_keyframes.forget(gpa);
    styles.own_motions.reset();
    // The custom properties point into the sheet.
    styles.customs.reset(gpa);
    for (styles.views.items) |*view| {
        view.customs.clearRetainingCapacity();
        view.handed_customs = .empty;
    }
    // A restyle writes the shadows of texts only where the sheet sets some.
    if (!text_shadows.isWriting(&styles.rules)) text_shadows.forgetAll(core);
    core.component_looks.is_wanting = false;
    // The index points at the sheet, which moved with the rest.
    styles.rules.index.sheet = &styles.rules.sheet;
    try styles.customs.register(gpa, &styles.rules.sheet);
    if (styles.rules.has_control_colors) try styles.registerControls(gpa);
    styles.customs.tests = styles.rules.tests;
    styles.custom_motions.reset(gpa);
    styles.live_readers.clear();
    styles.noteMotions();
    styles.matched.reset();
    styles.seen.reset();
    styles.has_followers = false;
    inherit.markLayout(core, Core.root);
    try styles.restyleWhole(core);
    try view_transition.restyle(core);
}

/// Restyles every view from a sheet that none was styled from, and keeps
/// what the pointer and the focus were doing, so that an element that loses
/// a state before the sheet follows them is still found.
fn restyleWhole(styles: *Styles, core: *Core) Allocator.Error!void {
    core.keeping.is_for_motions = styles.motions.has_transitions;
    try boxless_cascade.begin(styles, core);
    try styles.restyleNow(core);
    try styles.seen.keepInput(core.gpa, core, &styles.matched.input);
}

/// Whether the sheet makes boxes for `::before` and `::after`, which the
/// bodies then declare.
pub fn makesBoxes(styles: *const Styles) bool {
    return styles.rules.features.contains(.generated);
}

/// Marks view `row` and every view under it to run its body.
fn runAll(core: *Core, row: u32) void {
    core.invalidate(row);
    for (core.views.items(.children)[row].items) |child| runAll(core, child);
}

/// What the sheet gives the elements of view `row` that a transition or an
/// animation names, in the order of their elements.
pub fn motionsOf(styles: *const Styles, row: u32) []const animation.Declared {
    if (row >= styles.views.items.len) return &.{};
    return styles.views.items[row].motions.items;
}

/// The group that element `node` of view `row` hands down, or null where no
/// restyle of the view kept it.
pub fn groupOf(styles: *const Styles, row: u32, node: u32) ?inherit.Group {
    if (row >= styles.views.items.len) return null;
    const groups = styles.views.items[row].groups.items;
    return if (node < groups.len) groups[node] else null;
}

/// Whether `element` takes its text color from a rule that applies to it and
/// not from around it. Holds too for one whose body ran since its rules were
/// last found, which the next restyle colors.
pub noinline fn setsColor(styles: *const Styles, core: *const Core, element: tree.Element) bool {
    if (element.view >= styles.views.items.len or styles.views.items[element.view].renders != core.views.items(.renders)[element.view]) return true;
    const rules = &styles.rules;
    var highest: Rules.Rank = .{};
    var winner: ?u32 = null;
    for (styles.matched.rulesOf(element)) |entry| {
        for (rules.applicationsOf(entry)) |application| {
            if (application.property != .color or !styles.isApplying(core, element, entry)) continue;
            const rank = rules.ranksAt(entry, &.{ .core = core, .element = element }).of(application);
            if (winner != null and rank.isBelow(highest)) continue;
            highest = rank;
            winner = application.value;
        }
    }
    return !rules.isInherit(winner orelse return false);
}

/// Forgets what was kept of view `row`, whose view was destroyed. Its tape
/// is empty, and the next view in its row starts from its own body. Out of
/// line, so that destroying a view with no sheet saves no registers for it.
pub noinline fn forget(styles: *Styles, core: *const Core, row: u32) void {
    styles.matched.forget(row);
    if (styles.counters.is_active) styles.counters.forget(core, row);
    // Without a sheet, a mount writes the group of its slot only where what
    // Zig declared around it changed.
    core.handed.items[row] = .{};
    if (row >= styles.views.items.len) return;
    const view = &styles.views.items[row];
    view.renders = null;
    view.turn(true);
    view.motions.clearRetainingCapacity();
    view.groups.clearRetainingCapacity();
    view.targets.clearRetainingCapacity();
    view.followers.clearRetainingCapacity();
    view.declared.forget();
    view.reach = 0;
    view.containers.clearRetainingCapacity();
    view.last_containers.clearRetainingCapacity();
    view.queried.clearRetainingCapacity();
    view.customs.clearRetainingCapacity();
    view.handed_customs = .empty;
    view.aligns.clearRetainingCapacity();
    view.flows.clearRetainingCapacity();
    view.handed_align = .start;
    view.handed_flow = .initial;
    // The tape keeps its memory for the next view, and this with it.
    if (core.views.items(.tape)[row].layout_scratch) |scratch| scratch.is_right_to_left = false;
    view.handed_visibility = .visible;
    view.handed_pointer_events = .auto;
    boxless_cascade.forgetView(styles, core, row);
    if (styles.custom_motions.hasPlaces() or styles.custom_motions.sizes.count() != 0) {
        const key = core.views.items(.key)[row];
        styles.custom_motions.dropView(core.gpa, &styles.customs, key);
        styles.live_readers.dropView(key);
    }
}

/// Finds the rules of the views whose bodies ran, or of every view after a
/// new sheet, and restyles their elements, and then the views whose slot
/// handed them another group. Marks for layout each view a sheet restyled
/// differently than before, and the views around it, and for paint each
/// view whose texts took another color alone.
pub fn restyle(styles: *Styles, core: *Core) Allocator.Error!void {
    if (core.component_looks.is_wanting) return styles.takeLooks(core);
    return styles.restyleNow(core);
}

/// `restyle` from the sheet as the window holds it. A function of its own,
/// so that the question `restyle` asks first does not change how the
/// compiler builds the loops here, which cost a frame that applies a sheet
/// about nineteen thousand instructions.
fn restyleNow(styles: *Styles, core: *Core) Allocator.Error!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "restyle" });
    defer zone.end();
    styles.pass +%= 1;
    styles.customs.flushLive();
    styles.resolver.trim();
    styles.flipped |= styles.followEnvironment(core);
    try styles.matched.input.refresh(core.gpa, core);
    try styles.matched.refresh(core.gpa, core, &styles.rules.index);
    const is_forgetting = styles.isFull();
    if (is_forgetting) try styles.forgetCustoms(core);
    for (styles.matched.rematched.items) |row| try styles.restyleView(core, row);
    if (is_forgetting) {
        try styles.restyleAll(core);
        styles.resolver.freeForgotten(core.gpa);
        styles.sweep(core);
    }
    try styles.followBodies(core);
    if (styles.has_input_change) try styles.followInput(core);
    if (styles.flipped != 0) try styles.restyleReached(core);
    try styles.takeInMotions(core);
    // Counters cross views, so they take their values once every view of
    // the frame has restyled.
    try styles.walkCounters(core);
}

/// Gives the counters their values where a restyle changed what numbers.
fn walkCounters(styles: *Styles, core: *Core) Allocator.Error!void {
    if (styles.counters.is_active) try styles.counters.walk(styles, core);
}

/// Whether the values kept of custom properties, or of the substitutions they
/// went into, are more than one of their holders allows.
fn isFull(styles: *const Styles) bool {
    return styles.customs.isFull() or styles.resolver.isFull() or styles.own_keyframes.isFull() or styles.own_motions.isFull() or styles.generated.isFull() or styles.counters.isFull();
}

/// Forgets the custom properties of every element and the contextual
/// values computed from them, once values that changed from frame to frame
/// have filled the customs or the resolver, as `Window.render` forgets the
/// groups. Every view is then restyled, which runs no body, and the
/// resolver frees what it forgot.
fn forgetCustoms(styles: *Styles, core: *Core) Allocator.Error!void {
    try styles.customs.forget(core.gpa, &styles.rules.sheet);
    try styles.resolver.forget(core.gpa);
    styles.own_keyframes.forget(core.gpa);
    styles.own_motions.reset();
    core.scene.animations.keepLists(core);
    styles.motions.forgetOwn(core.gpa);
    styles.generated.forget();
    styles.counters.forgetSubstituted();
    styles.custom_motions.forgetMaps();
    styles.live_readers.clear();
    for (styles.views.items) |*view| {
        view.customs.clearRetainingCapacity();
        view.handed_customs = .empty;
    }
}

/// Has the customs hold a caret and an accent color as a motion moves them,
/// where something may move one.
fn registerControls(styles: *Styles, gpa: Allocator) Allocator.Error!void {
    if (!styles.motions.moves_customs and !styles.motions.mayTransitionAll()) return;
    try styles.customs.registerControls(gpa, styles.rules.sheet.source, &Rules.control_colors);
}

/// Notes what the rules and the motions of a sheet that was just read ask of a
/// restyle.
fn noteMotions(styles: *Styles) void {
    styles.moves_customs = styles.movesCustoms();
    styles.declares_customs = styles.rules.custom_applications.len != 0 or styles.motions.custom_frames.len != 0;
    if (styles.moves_customs and styles.motions.has_transitions) styles.rules.features.insert(.moved_customs);
    if (styles.motions.stepping.len != 0) styles.noteStepping();
    if (styles.motions.mayMove(styles.handedDown())) styles.rules.features.insert(.moved_inherited);
    if (styles.motions.follows_flow) styles.rules.features.insert(.flow);
    if (styles.motions.waits) styles.rules.features.insert(.waiting_motions);
    if (styles.rules.starting_runs.len != 0) styles.noteStarting();
    boxless_cascade.noteSheet(styles);
    if (styles.motions.has_stated or styles.motions.has_stated_oklab) styles.rules.may_state_unlooked = true;
    styles.matched.marked = if (styles.rules.has_records) &styles.rules.record_rules else null;
}

/// Notes what the rules that may move a property of `Motions.Stepped` ask of a
/// restyle. Out of line, as few sheets have one.
noinline fn noteStepping(styles: *Styles) void {
    const rules = &styles.rules;
    if (styles.movesLook()) {
        rules.hands_look = true;
        rules.hands_inside = true;
        rules.hands_to_views = true;
        rules.has_rare_cascade = true;
    }
    for (styles.motions.stepping, 0..) |stepping, r| {
        const moves_value = stepping.values or stepping.value_frames;
        if (stepping.font_size) rules.features.insert(.font_sizes);
        if (stepping.float_shape) rules.features.insert(.float_shape_motions);
        if (moves_value) rules.features.insert(.value_motions);
        if (!stepping.float_shape and !moves_value) continue;
        // What it moves is in a record of the element.
        rules.record_rules.set(r);
        rules.has_records = true;
    }
}

/// Notes what the rules inside `@starting-style` ask of a restyle. `animation` reads
/// what they give the properties that it moves itself. Out of line, as few sheets
/// have one.
noinline fn noteStarting(styles: *Styles) void {
    styles.rules.features.insert(.starting_styles);
    // `readMoves` leaves out a start with no `display`.
    if (!starting_styles.declaresDisplay(&styles.rules)) return;
    styles.motions.waits = true;
    styles.rules.features.insert(.waiting_motions);
}

/// Whether something may move how a picture looks, which the pictures inside its
/// element inherit.
fn movesLook(styles: *const Styles) bool {
    return styles.motions.value_steps.intersectWith(Motions.Stepped.looks).count() != 0;
}

/// Whether a sheet of `features` may move a property of `Motions.Stepped`, one
/// test for them all.
fn stepsProperties(features: std.EnumSet(Rules.Feature)) bool {
    return features.intersectWith(comptime .initMany(&.{ .font_sizes, .float_shape_motions, .value_motions })).count() != 0;
}

/// `stepsProperties`, or whether a value of the sheet measures an element that
/// `endCascade` then notes.
fn endsGenerated(features: std.EnumSet(Rules.Feature)) bool {
    return features.intersectWith(comptime .initMany(&.{ .font_sizes, .float_shape_motions, .value_motions, .measures })).count() != 0;
}

/// Whether a sheet that uses `features` has work left for `endCascade`, which
/// one test keeps out of every other.
pub fn endsCascade(features: std.EnumSet(Rules.Feature)) bool {
    return features.intersectWith(comptime .initMany(&.{ .font_sizes, .float_shape_motions, .value_motions, .floats, .replaced, .measures })).count() != 0;
}

/// Does to `styled`, which the cascade just made of the entries `entries` over
/// `declared` for the element of `up`, what few sheets ask: it makes a block of
/// a part of a table that floats (css-display-3 §2.7), notes the element for the
/// values that measure it, and steps what moves the properties of
/// `Motions.Stepped`. Out of line, as few sheets ask for any.
pub noinline fn endCascade(styles: *Styles, core: *Core, entries: []const u32, declared: *const Style, up: *Parent, styled: *state_looks.Styled, extent: Measured.Extent) Allocator.Error!void {
    if (up.failure != null) return;
    const computed = &styled.computed;
    const measures = styles.rules.features.contains(.measures);
    if (measures) styles.measureAt(up, computed, extent);
    settleFloat(computed);
    if (!stepsProperties(styles.rules.features)) return;
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    // `CustomMotions.follow` steps the animations in a sheet whose custom
    // properties move.
    const steps_animations = !styles.steps_customs or !styles.moves_customs;
    const now = core.scene.animations.now;
    // Only a sheet of `Rules.Feature.value_motions` writes and reads it.
    var need: value_motions.Need = undefined;
    const comes = styles.rules.features.contains(.starting_styles) and try starting_styles.comes(styles, core, up.element, entries, computed);
    const is_moved = if (styles.rules.features.contains(.value_motions))
        try value_motions.isMoved(styles, entries, declared, up, computed, comes, &need)
    else
        styles.motions.asks_element or styles.motions.movesStepped(&styles.rules, entries);
    // An element that moves none ends what moved it before.
    if (!is_moved) {
        const has_animated = steps_animations and motions.animated.items.len != 0;
        const drops_values = motions.values.count() != 0 and !(styles.rules.features.contains(.value_motions) and need.stepping.values);
        if (!has_animated and motions.sizes.count() == 0 and motions.shapes.count() == 0 and motions.looks.count() == 0 and !drops_values) return;
        const place = styles.placeOf(core, up.element);
        if (motions.looks.count() != 0) styles.dropLook(place.element, extent);
        if (has_animated) try motions.stepAnimations(gpa, &styles.customs, place, &.{}, now);
        if (motions.sizes.count() != 0) motions.dropSize(place.element);
        if (motions.shapes.count() != 0) motions.dropShape(gpa, place.element);
        if (drops_values) motions.dropValues(gpa, place.element);
        return;
    }
    const place = styles.placeOf(core, up.element);
    const built = try styles.motions.resolve(gpa, &styles.rules, entries, &.{ .core = core, .element = up.element });
    if (boxless_cascade.isInside(core, up.element) or (computed.display == .none and !boxless_cascade.isLeaving(styles, core, up.element, &built))) {
        if (motions.looks.count() != 0) styles.dropLook(place.element, extent);
        if (computed.display == .none) try boxless_cascade.noteGone(styles, core, up.element);
        return motions.dropElement(gpa, &styles.customs, place.element);
    }
    const animations = if (built.custom_animations.len == 0) built.custom_animations else try motions.placed(gpa, place, built.custom_animations);
    if (steps_animations) try motions.stepAnimations(gpa, &styles.customs, place, animations, now);
    var step: CustomMotions.Step = .{
        .place = place,
        .now = now,
        .animations = animations,
        .transitions = styles.motions.stepTransitionsOf(&built),
        .transition = built.transition,
        .comes = comes,
    };
    var start: starting_styles.Start = undefined;
    if (comes and step.transitions.moves.count() != 0) {
        if (try starting_styles.startOf(styles, core, entries, declared, up, &start)) step.start = &start;
    }
    if (styles.rules.features.contains(.font_sizes)) {
        try font_sizes.apply(styles, core, entries, declared, up, styled, &step);
        // What `content` measures is the size as it moves.
        if (measures) styles.measureAt(up, computed, extent);
    }
    // A shape and a value may be in `em` of the size that moves.
    if (styles.rules.features.contains(.float_shape_motions)) try float_shape_motions.apply(styles, core, entries, up, styled, &step);
    if (!styles.rules.features.contains(.value_motions)) return;
    if (styles.movesLook()) return styles.stepLook(core, entries, up, styled, &step, &need, extent);
    try value_motions.apply(styles, core, entries, up, styled, &step, &need);
}

/// `value_motions.apply` in a sheet that moves how a picture looks: keeps what the
/// element of `up` shows of that otherwise than its rules say, for `inheritedFrom`.
/// Out of line, as few sheets move it.
noinline fn stepLook(styles: *Styles, core: *Core, entries: []const u32, up: *Parent, styled: *state_looks.Styled, step: *CustomMotions.Step, need: *const value_motions.Need, extent: Measured.Extent) Allocator.Error!void {
    const resting = styled.computed.rare(.more_layers).*;
    try value_motions.apply(styles, core, entries, up, styled, step, need);
    const shown = styled.computed.rare(.more_layers);
    const look: CustomMotions.Look = .{
        .view = step.place.view,
        .stamp = step.place.stamp,
        .image_rendering = if (shown.image_rendering != resting.image_rendering) shown.image_rendering else null,
        .image_orientation = if (shown.image_orientation != resting.image_orientation) shown.image_orientation else null,
    };
    if (look.image_rendering == null and look.image_orientation == null) return styles.dropLook(step.place.element, extent);
    const found = try styles.custom_motions.looks.getOrPut(core.gpa, step.place.element);
    const is_new = !found.found_existing or found.value_ptr.image_rendering != look.image_rendering or found.value_ptr.image_orientation != look.image_orientation;
    found.value_ptr.* = look;
    if (is_new) styles.handLook(extent);
}

/// Forgets what a motion showed of how a picture looks on the element of `key`,
/// which nothing moves any more.
fn dropLook(styles: *Styles, key: Tape.Key, extent: Measured.Extent) void {
    if (styles.custom_motions.looks.swapRemove(key)) styles.handLook(extent);
}

/// Has the pictures inside the element that the restyle of `extent` under way
/// computes take a look that changed.
fn handLook(styles: *Styles, extent: Measured.Extent) void {
    styles.custom_motions.has_new_look = true;
    if (extent == .element) styles.rules.reaches_inside = true;
}

/// What a motion of `element` shows of `property`, one of how a picture looks, or
/// null where its rules say.
noinline fn lookShown(styles: *const Styles, core: *const Core, element: tree.Element, property: Style.Property) ?Style.Value {
    const look = styles.custom_motions.looks.getPtr(core.views.items(.tape)[element.view].nodes.items(.key)[element.node]) orelse return null;
    // A restyle of the view that found no motion of the element forgets it last.
    if (look.stamp < styles.views.items[element.view].pass) return null;
    return switch (property) {
        .image_rendering => .{ .rendering = look.image_rendering orelse return null },
        .image_orientation => .{ .turn = look.image_orientation orelse return null },
        else => null,
    };
}

/// Makes a block of a part of a table that floats (css-display-3 §2.7).
pub inline fn settleFloat(computed: *Style) void {
    if (computed.float != .none and computed.display.box().isTablePart()) computed.display = .block;
}

/// Whether the sheet's transitions may move custom properties.
fn movesCustoms(styles: *const Styles) bool {
    return styles.motions.moves_customs or (styles.customs.registrations.len != 0 and styles.motions.mayTransitionAll());
}

/// Whether a transition of a custom property or of a property of
/// `Motions.Stepped` is under way or an animation moves one, which the window
/// moves at each frame with `stepCustomMotions`.
pub fn isMovingCustoms(styles: *const Styles) bool {
    return styles.custom_motions.isMoving();
}

/// Restyles each element whose custom properties or properties of
/// `Motions.Stepped` move, with no body, so that they show where they are on
/// the window's clock, as `followInput` restyles the elements whose states
/// changed, and marks their views for what that changed. An element that went
/// ends its motions.
pub fn stepCustomMotions(styles: *Styles, core: *Core) Allocator.Error!void {
    const motions = &styles.custom_motions;
    if (motions.animated.items.len != 0) _ = motions.readTimelines(&core.scene.animations);
    if (!motions.isMoving()) return;
    const gpa = core.gpa;
    styles.pass +%= 1;
    styles.resolver.trim();
    // A frame that only steps runs no `Window.render`, which forgets the
    // groups in any other.
    const has_many_groups = core.groups.count() > core.groups.limit;
    if (has_many_groups or styles.isFull()) {
        if (has_many_groups) inherit.forget(core);
        try styles.forgetCustoms(core);
        try styles.restyleAll(core);
        if (has_many_groups) try inherit.endForgetting(core);
        styles.resolver.freeForgotten(gpa);
        styles.sweep(core);
        try styles.takeInMotions(core);
        try styles.walkCounters(core);
        return if (styles.rules.has_control_colors) text_field.blinkCaret(core);
    }
    if (styles.isCrowded()) styles.sweep(core);
    // Not in these two, whose loops the compiler then makes longer.
    styles.customs.beginStep();
    if (motions.running.items.len != 0) try styles.followRunning(core);
    if (motions.animated.items.len != 0) try styles.followAnimated(core);
    if (motions.sizes.count() != 0) try font_sizes.reach(styles, core);
    if (motions.shapes.count() != 0) try float_shape_motions.reach(styles, core);
    if (motions.values.count() != 0) try value_motions.reach(styles, core);
    // The live values that `followLive` moved wrote no text, which a
    // restyle may read.
    if (styles.stated.items.len != 0 or styles.pending.items.len != 0) styles.customs.flushLive();
    try styles.settle(core);
    try styles.takeInMotions(core);
    try styles.walkCounters(core);
    if (styles.rules.has_control_colors) text_field.blinkCaret(core);
}

/// Whether values that moved left so many lists of layers, of filters or of
/// shadows, grid templates, shapes of floats, motion paths, clips or radii that a
/// sweep may find some that no element has.
pub fn isCrowded(styles: *const Styles) bool {
    const rules = &styles.rules;
    return rules.moving.isFull(rules) or rules.templates.isFull() or rules.float_shapes.isFull() or rules.gap_rules.isFull() or rules.offsets.isFull() or rules.corner_radii.isFull() or styles.custom_motions.clips.isFull() or styles.resolver.lists.is_full;
}

/// Lets go of the lists of layers, of filters and of shadows, the grid templates,
/// the shapes of floats, the motion paths, the clips and the radii that no element
/// of the window has: those that an element had before its values moved on, before
/// its body ran, or before it went.
pub noinline fn sweep(styles: *Styles, core: *const Core) void {
    const rules = &styles.rules;
    const clips = &styles.custom_motions.clips;
    rules.moving.beginSweep(rules);
    rules.templates.beginSweep();
    rules.float_shapes.beginSweep();
    rules.gap_rules.beginSweep();
    rules.offsets.beginSweep();
    clips.beginSweep();
    styles.resolver.forgetPassing();
    styles.resolver.lists.beginSweep();
    const has_radii = rules.corner_radii.hasComputed();
    if (has_radii) {
        styles.resolver.forgetNumbers();
        rules.corner_radii.beginSweep();
    }
    for (core.views.items(.tape)) |*tape| styles.nameHeld(tape, has_radii);
    for (core.spares.items) |spare| {
        if (spare.tape) |tape| styles.nameHeld(tape, has_radii);
    }
    core.scene.animations.nameHeld(rules, &styles.resolver.lists);
    if (core.transition) |transition| for (transition.marks.items) |*mark| styles.resolver.lists.filters.nameList(mark.original);
    rules.moving.forgetUnnamed(core.gpa, rules);
    rules.templates.forgetUnnamed(core.gpa);
    rules.float_shapes.forgetUnnamed(core.gpa);
    rules.gap_rules.forgetUnnamed(core.gpa);
    rules.offsets.forgetUnnamed(core.gpa);
    clips.forgetUnnamed(core.gpa);
    styles.resolver.lists.forgetUnnamed(core.gpa);
    if (has_radii) rules.corner_radii.forgetUnnamed(core.gpa);
}

/// Names for the sweep under way what the elements of `tape` have.
fn nameHeld(styles: *Styles, tape: *const Tape, has_radii: bool) void {
    const rules = &styles.rules;
    styles.resolver.lists.name(tape);
    for (tape.decors.items) |*decor| {
        rules.moving.name(rules, &decor.effect);
        if (decor.effect.clip_path) |clip| if (clip.is_clip) styles.custom_motions.clips.name(clip);
    }
    if (tape.paragraphScratch()) |paragraphs| for (paragraphs.firsts.items) |*firsts| {
        if (firsts.line) |*line| rules.moving.name(rules, &.{ .backgrounds = line.backgrounds });
        if (firsts.letter) |*letter| rules.moving.name(rules, &.{ .backgrounds = letter.backgrounds });
    };
    for (tape.grids.items) |*record| {
        if (record.template) |template| rules.templates.name(template);
    }
    for (tape.rare_layouts.items) |*record| {
        const lengths = tape.lengthsOf(record) orelse continue;
        if (lengths.float_shape) |shape| rules.float_shapes.name(shape);
        if (lengths.gap_rules) |lines| rules.gap_rules.name(lines);
    }
    for (tape.declaredTransforms()) |*record| {
        if (record.individual.offset) |offset| rules.offsets.name(offset);
    }
    if (!has_radii) return;
    for (tape.nodes.items(.paint)) |*paint| rules.corner_radii.name(paint.radius);
    for (tape.decors.items) |*decor| {
        const group = decor.effect.images orelse continue;
        if (group.contour) |*contour| rules.corner_radii.nameContour(contour);
    }
}

/// Steps the custom properties and font sizes that follow a timeline which
/// the last layout moved. Returns whether one did, so that the window lays
/// out again what that changed.
pub fn followTimelines(styles: *Styles, core: *Core) Allocator.Error!bool {
    if (!styles.custom_motions.readTimelines(&core.scene.animations)) return false;
    try styles.stepCustomMotions(core);
    return true;
}

/// Follows each transition of a custom property that `followLive` can, and
/// gathers the elements of the others in `stated`. Out of line, as a frame
/// calls it once, so that the registers of its loop do not depend on what
/// else the frame does.
noinline fn followRunning(styles: *Styles, core: *Core) Allocator.Error!void {
    const motions = &styles.custom_motions;
    const readers = &styles.live_readers;
    const gpa = core.gpa;
    const views = core.views.slice();
    var i: usize = 0;
    // The elements of a view follow one another, so its row is found once.
    var view: Tape.Key = undefined;
    var row: ?u32 = null;
    while (i < motions.running.items.len) {
        const running = &motions.running.items[i];
        const key = running.element;
        if (row == null or view != running.view) {
            view = running.view;
            row = core.by_key.get(view);
        }
        const reader = readers.find(key);
        const hint = if (reader) |at| readers.readers.items[at].node else if (motions.showed.get(key)) |showed| showed.node else null;
        const element = movedIn(&views, row, key, hint) orelse {
            motions.dropElement(gpa, &styles.customs, key);
            i = 0;
            continue;
        };
        if (reader) |at| if (try styles.followLive(core, &views, element, at, i, null)) |end| {
            i = end;
            continue;
        };
        i += 1;
        const last = styles.stated.items.len;
        if (last != 0 and std.meta.eql(styles.stated.items[last - 1], element)) continue;
        try styles.stated.append(gpa, element);
    }
}

/// `followRunning` for the elements whose custom properties an animation
/// moves.
noinline fn followAnimated(styles: *Styles, core: *Core) Allocator.Error!void {
    const motions = &styles.custom_motions;
    const gpa = core.gpa;
    var i: u32 = 0;
    while (i < motions.animated.items.len) {
        const animated = &motions.animated.items[i];
        // `followRunning` may have moved it with the element's transitions.
        if (!animated.isMoving() or animated.stamp == styles.pass) {
            i += 1;
            continue;
        }
        const element = movingElement(core, animated.element, animated.view, animated.node) orelse {
            motions.dropElement(gpa, &styles.customs, animated.element);
            i = 0;
            continue;
        };
        defer i += 1;
        const key = animated.element;
        if (styles.live_readers.find(key)) |at| {
            if (try styles.followLive(core, &core.views.slice(), element, at, motions.firstOf(key), i) != null) continue;
        }
        if (animated.isStill(core.scene.animations.now)) continue;
        const chain = motions.chains.getPtr(key).?;
        if (chain.noted == styles.pass) continue;
        chain.noted = styles.pass;
        // `followRunning` noted those that a transition moves.
        const is_noted = motions.running.items.len != 0 and for (styles.stated.items) |stated| {
            if (std.meta.eql(stated, element)) break true;
        } else false;
        if (!is_noted) try styles.stated.append(gpa, element);
    }
}

/// Steps the custom properties of `element`, whose reader is at `reader`, whose
/// transitions begin at `first` and of whose animations one is at `animated`
/// where it is known, with no restyle, and returns where the next element's
/// begin, or null, having forgotten a reader that is stale.
inline fn followLive(styles: *Styles, core: *Core, views: *const Rows.Slice, element: tree.Element, reader: usize, first: usize, animated: ?u32) Allocator.Error!?usize {
    const readers = &styles.live_readers;
    const end = end: {
        if (element.view >= styles.views.items.len) break :end null;
        const view = &styles.views.items[element.view];
        const renders = views.items(.renders)[element.view];
        if (view.renders != renders or !readers.holds(reader, views.items(.key)[element.view], element.node, renders, view.pass)) break :end null;
        break :end styles.custom_motions.stepLive(&styles.customs, readers.readers.items[reader].element, first, animated, core.scene.animations.now, styles.pass);
    } orelse {
        readers.remove(reader);
        return null;
    };
    const change = try readers.write(core.gpa, reader, &views.items(.tape)[element.view], &styles.customs, &styles.resolver, &styles.rules.moving) orelse {
        readers.remove(reader);
        return null;
    };
    styles.stats.followed += 1;
    try inherit.mark(core, element.view, change);
    return end;
}

/// Where the element `key` of the view `view` is now, or null when it is
/// gone. `hint` is where it was last, which a body that ran since may have
/// moved.
pub fn movingElement(core: *const Core, key: Tape.Key, view: Tape.Key, hint: ?u32) ?tree.Element {
    return movedIn(&core.views.slice(), core.by_key.get(view), key, hint);
}

/// `movingElement` in the view at row `found` of `views`.
inline fn movedIn(views: *const Rows.Slice, found: ?u32, key: Tape.Key, hint: ?u32) ?tree.Element {
    const row = found orelse return null;
    const keys = views.items(.tape)[row].nodes.items(.key);
    if (hint) |node| {
        if (node < keys.len and keys[node] == key) return .{ .view = row, .node = node };
    }
    const node = std.mem.findScalar(Tape.Key, keys, key) orelse return null;
    return .{ .view = row, .node = @intCast(node) };
}

/// Evaluates the media gates and the `media()` tests of `if()` again when
/// the window changed since they were last evaluated, and returns the bits
/// of the gates that opened or shut, or another when every view is to be
/// restyled.
fn followEnvironment(styles: *Styles, core: *const Core) u64 {
    const scaled: u64 = if (styles.rules.followScale(core.scene.scale)) 1 else 0;
    if (scaled != 0) {
        styles.resolver.forgetValues();
        styles.is_reordered = true;
    }
    return scaled | styles.followMedia(core);
}

/// The part of `followEnvironment` that a sheet's queries ask for.
fn followMedia(styles: *Styles, core: *const Core) u64 {
    if (!styles.rules.gates.has_media and styles.rules.test_nodes.len == 0 and !styles.customs.hasMediaTests()) return 0;
    const environment = core.environment();
    if (styles.environment) |was| {
        if (was.eql(environment)) return 0;
    }
    styles.environment = environment;
    if (styles.rules.evaluateTests(environment)) {
        styles.resolver.forgetSubstitutions();
        styles.own_motions.by_customs.clearRetainingCapacity();
        styles.customs.forgetKept();
    }
    // A test that flipped in a value an app declared changes what every
    // element that reads it computes, which a restyle of every view finds.
    const declared: u64 = if (styles.customs.evaluateTests(environment)) 1 else 0;
    if (declared != 0) {
        styles.is_reordered = true;
        styles.own_motions.by_customs.clearRetainingCapacity();
        styles.customs.forgetKept();
    }
    if (!styles.rules.gates.has_media) return declared;
    const flipped = styles.rules.gates.evaluateMedia(environment, styles.media_open);
    if (flipped & styles.rules.layer_order.reach != 0 and styles.rules.placeLayers(styles.media_open)) {
        styles.is_reordered = true;
        styles.customs.forgetKept();
    }
    // No element has the rules of its first line among its own.
    if (flipped & styles.rules.typographic_reach != 0) styles.is_reordered = true;
    if (styles.motions.gated.len != 0 and flipped != 0 and styles.motions.followMedia(core.gpa, &styles.rules, styles.media_open)) styles.is_reordered = true;
    return flipped | declared;
}

/// Follows a change of the window's size, scale or preferences: restyles
/// alone, with no body, each element with an entry behind a media gate that
/// opened or shut, and marks its view. Running out of memory leaves the
/// change to a restyle after a run of the root.
pub fn noteEnvironment(styles: *Styles, core: *Core) void {
    styles.flipped |= styles.followEnvironment(core);
    if (styles.flipped != 0) {
        styles.pass +%= 1;
        styles.customs.flushLive();
        styles.restyleReached(core) catch core.invalidate(Core.root);
        // A field reads the rules of its placeholder and its selection as
        // it paints.
        if (styles.rules.typographic_reach != 0) {
            for (core.text_fields.states.values()) |*state| inherit.markPaint(core, state.view) catch core.invalidate(state.view);
        }
    }
    // A container query unit with no container measures the window, which
    // needs no layout to know, and so does a viewport length, and a color
    // that the preferred scheme or the accent picks.
    if (styles.rules.has_container_units or styles.rules.has_environment) _ = styles.requeryElements(core) catch core.invalidate(Core.root);
    styles.takeInMotions(core) catch core.invalidate(Core.root);
    styles.walkCounters(core) catch core.invalidate(Core.root);
}

/// Restyles alone each element with an entry behind a gate of `flipped`,
/// in the views that this pass has not restyled whole and whose bodies did
/// not run since their last restyle, which restyles them all next. When
/// the gates moved a layer, every entry ranks anew, and each such view is
/// restyled whole.
fn restyleReached(styles: *Styles, core: *Core) Allocator.Error!void {
    if (styles.isCrowded()) styles.sweep(core);
    if (styles.is_reordered) {
        styles.is_reordered = false;
        styles.flipped = 0;
        try styles.restyleStale(core, Core.root);
        return styles.restyleQueued(core);
    }
    const flipped = styles.flipped;
    const renders = core.views.items(.renders);
    for (0..styles.views.items.len) |i| {
        const row: u32 = @intCast(i);
        const view = &styles.views.items[row];
        if (view.reach & flipped == 0 or view.pass == styles.pass) continue;
        if (view.renders == null or row >= renders.len or view.renders != renders[row]) continue;
        if (row >= styles.matched.views.items.len or styles.matched.views.items[row].stamp == null) continue;
        const kinds = core.views.items(.tape)[row].nodes.items(.kind);
        for (0..kinds.len) |n| {
            const node: u32 = @intCast(n);
            switch (kinds[node]) {
                .text, .icon => continue,
                .box, .slot => {},
            }
            const element: tree.Element = .{ .view = row, .node = node };
            for (styles.matched.rulesOf(element)) |entry| {
                if (styles.rules.reachOf(entry) & flipped == 0) continue;
                styles.stats.conditioned += 1;
                try styles.restyleElement(core, element);
                break;
            }
            // A change of what it hands down restyled its view whole. Those
            // inside go next, before the loop comes to their elements.
            if (styles.isRestyled(row)) {
                try styles.restyleQueued(core);
                break;
            }
        }
    }
    styles.flipped = 0;
    try styles.restyleQueued(core);
}

/// After a layout, takes the size of each query container's content box,
/// and when a container changed, restyles alone each element behind a
/// container gate whose open entries changed with it. Returns whether it
/// restyled any, or moved what stands against an anchor, which the window
/// lays out again. A sheet with no `@container` rule and no anchor does
/// nothing here.
pub fn requery(styles: *Styles, core: *Core) Allocator.Error!bool {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "requery" });
    defer zone.end();
    const has_moved = styles.rules.has_anchors and anchors.follow(core);
    if (!styles.rules.gates.has_container and !styles.rules.has_container_units) return has_moved;
    const views = core.views.slice();
    for (styles.views.items, 0..) |*view, row| {
        if (view.renders == null or view.containers.items.len == 0) continue;
        const tape = &views.items(.tape)[row];
        for (view.containers.items) |*record| {
            const size = contentSize(tape, record.node);
            if (record.size) |was| {
                if (was.w == size.w and was.h == size.h) continue;
            }
            record.size = size;
            styles.has_container_change = true;
        }
    }
    // A layout may move what a scroll container holds, which no
    // container's size tells.
    if (!styles.has_container_change and !styles.rules.gates.has_scroll_state) return has_moved;
    styles.has_container_change = false;
    const has_restyled = try styles.requeryElements(core);
    try styles.takeInMotions(core);
    try styles.walkCounters(core);
    return has_restyled or has_moved;
}

/// Follows a scroll, which the window tells of: moves what stands against an
/// anchor, and restyles alone, with no body, each element behind a
/// `scroll-state()` query whose truth the scroll changed. A sheet with neither
/// does nothing here.
pub fn noteScroll(styles: *Styles, core: *Core) void {
    if (!styles.rules.follows_scroll) return;
    if (styles.rules.has_anchors) {
        scroll.noteMoved(core);
        _ = anchors.follow(core);
    }
    if (!styles.rules.gates.has_scroll_state) return;
    _ = styles.requeryElements(core) catch core.invalidate(Core.root);
    styles.takeInMotions(core) catch core.invalidate(Core.root);
    styles.walkCounters(core) catch core.invalidate(Core.root);
}

/// Follows the end of a scroll, which `scroll.zig` tells of: has what stands
/// against an anchor that it moved lay out where that is now. A sheet with no
/// anchor does nothing here.
pub fn noteScrollEnd(styles: *Styles, core: *Core) void {
    if (styles.rules.has_anchors) _ = anchors.follow(core);
}

/// Restyles alone each element behind a container gate, or with a value
/// in container query units, whose open entries or units changed since it
/// was last restyled. Returns whether it restyled any.
fn requeryElements(styles: *Styles, core: *Core) Allocator.Error!bool {
    if (styles.isCrowded()) styles.sweep(core);
    const views = core.views.slice();
    styles.pass +%= 1;
    styles.customs.flushLive();
    var has_restyled = false;
    for (0..styles.views.items.len) |i| {
        const row: u32 = @intCast(i);
        var k: usize = 0;
        while (k < styles.views.items[row].queried.items.len) : (k += 1) {
            const view = &styles.views.items[row];
            if (view.renders != views.items(.renders)[row]) break;
            const record = view.queried.items[k];
            const element: tree.Element = .{ .view = row, .node = record.node };
            const opened = try styles.openOf(core, element, styles.matched.rulesOf(element));
            if (queryHash(core, element, opened) == record.open) continue;
            styles.stats.requeried += 1;
            has_restyled = true;
            if (styles.starting.came.count() != 0) try starting_styles.comeAgain(styles, core, element);
            try styles.restyleElement(core, element);
            if (styles.isRestyled(row)) {
                try styles.restyleQueued(core);
                break;
            }
        }
    }
    try styles.restyleQueued(core);
    return has_restyled;
}

/// `hash` with what the contextual values of `entries` read of the
/// window's environment: its size, where one may need it, and the user's
/// preferences and the accent, where one may need them, which a system
/// color, `light-dark()` and a `media()` test of `if()` read, so that a
/// change of one alone restyles none of the others.
fn environmentHash(hash: u64, core: *const Core, entries: []const u32) u64 {
    const rules = &core.styles.?.rules;
    var result = hash;
    for (entries) |entry| {
        if (rules.needsViewport(entry)) {
            result = std.hash.Wyhash.hash(result, std.mem.asBytes(&core.scene.viewport));
            break;
        }
    }
    for (entries) |entry| {
        if (rules.needsScheme(entry)) {
            const preferences = core.preferences;
            const accent = preferences.accent_color orelse Color.transparent;
            const read = [_]u8{ @backingInt(preferences.color_scheme), @intFromBool(preferences.accent_color != null), accent.r, accent.g, accent.b, accent.a };
            const flags = [_]u8{ @intFromBool(preferences.is_motion_reduced), @intFromBool(preferences.is_transparency_reduced), @backingInt(preferences.contrast) };
            result = std.hash.Wyhash.hash(result, &(read ++ flags));
            break;
        }
    }
    return result;
}

/// The size of the content box of element `node` of `tape` at its last
/// layout: its box less its border and padding.
fn contentSize(tape: *const Tape, node: u32) geometry.Size {
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[node];
    const inset = nodes.items(.layout)[node].padding;
    return .{ .w = @max(rect.w - inset.left - inset.right, 0), .h = @max(rect.h - inset.top - inset.bottom, 0) };
}

fn hashOf(entries: []const u32) u64 {
    return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(entries));
}

/// The entries of one element whose gates are open, the bits of the gates
/// any of its entries sit behind, whether one sat behind a container gate
/// that asked for a container, and whether an open one has a value in
/// container query units.
const Opened = struct {
    entries: []const u32,
    reach: u64 = 0,
    is_queried: bool = false,
    has_units: bool = false,
    /// Whether an open one has a contextual value that may need the size
    /// of the window, the color scheme the user prefers or the accent.
    needs_environment: bool = false,

    /// Whether a change of a container's size, of the window's, or of the
    /// preferences may change what they give the element.
    fn isQueried(opened: Opened) bool {
        return opened.is_queried or opened.has_units or opened.needs_environment;
    }
};

/// What `requery` compares to tell that the open entries of `element`, or
/// what their container query units resolve to, changed. `opened` is what
/// `openOf` just gave, as this also reads the entries of the first line and
/// the first letter that it left.
fn queryHash(core: *const Core, element: tree.Element, opened: Opened) u64 {
    const styles = core.styles.?;
    var hash = hashOf(opened.entries);
    if (styles.rules.typographic_reach != 0) hash ^= hashOf(styles.firsts.entries.items);
    if (opened.needs_environment) hash = environmentHash(hash, core, opened.entries);
    if (!opened.has_units) return hash;
    return std.hash.Wyhash.hash(hash, std.mem.asBytes(&unitsOf(core, element).sizes));
}

/// What container query units measure for `element`: the content box of
/// the nearest ancestor that is a container along each axis, whatever its
/// name, or the window where none is (css-contain-3 §container-lengths).
fn unitsOf(core: *const Core, element: tree.Element) query.Units {
    const styles = core.styles.?;
    const window = core.scene.viewport;
    var width: ?f32 = null;
    var height: ?f32 = null;
    var ancestors: tree.Ancestors = .init(core, element);
    while (ancestors.next()) |up| {
        if (up.view >= styles.views.items.len) continue;
        const list = styles.views.items[up.view].containers.items;
        const at = std.sort.binarySearch(QueryContainer, list, up.node, orderContainer) orelse continue;
        const record = list[at];
        // A container not laid out yet is queried again after its layout.
        var size = record.size orelse geometry.Size{};
        if (styles.rules.has_zoom) size = zooming.unzoomed(core, up, size);
        const kind = record.container.kind;
        const is_vertical = kind == .inline_size and isVertical(styles, core, up);
        if (width == null and kind != .normal and !is_vertical) width = size.w;
        if (height == null and (kind == .size or is_vertical)) height = size.h;
        if (width != null and height != null) break;
    }
    return .init(width orelse window.w, height orelse window.h);
}

/// Whether the lines of query container `element` run down.
fn isVertical(styles: *const Styles, core: *const Core, element: tree.Element) bool {
    return styles.rules.has_modes and core.views.items(.tape)[element.view].modeOf(element.node).isVertical();
}

/// What the relative lengths of `element` measure in its own pixels, which
/// its effective zoom `zoom` multiplies, as the last restyle left its font
/// (css-values-4 §relative-lengths).
pub noinline fn unitsAt(styles: *Styles, core: *const Core, element: tree.Element, zoom: f32) css_values.Context {
    const window = core.scene.viewport;
    const group = styles.groupAt(element.view, element.node) orelse return .{ .viewport = .init(.{ .width = window.w, .height = window.h }) };
    const own = core.groups.get(group);
    var parent: Parent = .init(styles, core, element, own, .empty);
    parent.font_size = own.size / zoom;
    // Below 0 it is a number.
    parent.line_height = if (own.line_height > 0) own.line_height / zoom else own.line_height;
    parent.font = own.font;
    const spacing = core.groups.spacingOf(own.spacing);
    parent.variant = spacing.variant.faceOnly();
    parent.upright = vertical.Upright.of(spacing.writing);
    const context = parent.contextOf(styles, .{ .declaration = 0, .property = .width, .needs = .empty });
    const container = unitsOf(core, element).sizes;
    return .{ .font = context.font, .root = context.root, .viewport = context.viewport, .container = .{ .width = container[0], .height = container[1] } };
}

/// The entries among `entries` of `element` whose gates are open, which
/// hold until the next call. A sheet with no gate opens them all.
pub fn openOf(styles: *Styles, core: *const Core, element: tree.Element, entries: []const u32) Allocator.Error!Opened {
    const gates = &styles.rules.gates;
    if (gates.gates.len == 0) return .{ .entries = entries, .has_units = styles.hasUnits(entries), .needs_environment = styles.needsEnvironment(entries) };
    styles.open.clearRetainingCapacity();
    try styles.open.ensureTotalCapacity(core.gpa, entries.len);
    var finder: Finder(.element) = .{ .styles = styles, .core = core, .element = element };
    var reach: u64 = 0;
    var has_units = false;
    var needs_environment = false;
    for (entries) |entry| {
        const gate = styles.rules.gateOf(entry);
        if (gate != query.Gates.none) {
            reach |= gates.gates[gate].chain;
            if (!gates.isOpen(gate, styles.media_open, &finder)) continue;
        }
        has_units = has_units or styles.rules.hasScaled(entry);
        needs_environment = needs_environment or styles.rules.needsEnvironment(entry);
        styles.open.appendAssumeCapacity(entry);
    }
    const is_queried = styles.rules.typographic_reach != 0 and try firsts_cascade.openFirsts(styles, core, element);
    return .{ .entries = styles.open.items, .reach = reach, .is_queried = is_queried or finder.has_asked, .has_units = has_units, .needs_environment = needs_environment };
}

/// Takes out of `entries`, which style a pseudo-element of `element`, those
/// behind a gate that is shut for it. Returns whether one asked for a query
/// container.
pub fn keepOpen(styles: *const Styles, core: *const Core, element: tree.Element, entries: *std.ArrayList(u32)) bool {
    if (styles.rules.typographic_reach == 0) return false;
    var finder: Finder(.pseudo_element) = .{ .styles = styles, .core = core, .element = element };
    var kept: usize = 0;
    for (entries.items) |entry| {
        const gate = styles.rules.gateOf(entry);
        if (gate != query.Gates.none and !styles.rules.gates.isOpen(gate, styles.media_open, &finder)) continue;
        entries.items[kept] = entry;
        kept += 1;
    }
    entries.shrinkRetainingCapacity(kept);
    return finder.has_asked;
}

/// Whether the gates around entry `entry` are open for `element`, whose view a
/// change of one then restyles.
pub fn isOpenFor(styles: *Styles, core: *const Core, element: tree.Element, entry: u32) bool {
    const gate = styles.rules.gateOf(entry);
    if (gate == query.Gates.none) return true;
    styles.views.items[element.view].reach |= styles.rules.gates.gates[gate].chain;
    var finder: Finder(.element) = .{ .styles = styles, .core = core, .element = element };
    return styles.rules.gates.isOpen(gate, styles.media_open, &finder);
}

/// Whether one of `entries` has a contextual value that may need the size
/// of the window, the color scheme the user prefers or the accent.
fn needsEnvironment(styles: *const Styles, entries: []const u32) bool {
    if (!styles.rules.has_environment) return false;
    for (entries) |entry| {
        if (styles.rules.needsEnvironment(entry)) return true;
    }
    return false;
}

/// Whether one of `entries` has a value in container query units.
fn hasUnits(styles: *const Styles, entries: []const u32) bool {
    if (!styles.rules.has_container_units) return false;
    for (entries) |entry| {
        if (styles.rules.hasScaled(entry)) return true;
    }
    return false;
}

/// Finds the query container a container condition of `element` asks for:
/// the nearest ancestor that is one of that name, with containment along
/// the axes it reads, and of the scroll-state type for a `scroll-state()`
/// query, or for a `style()` query alone with no name, the nearest
/// ancestor of all (css-conditional-5 §query-container). For a pseudo-element
/// `of` it, `element` is the nearest of its ancestors.
fn Finder(comptime of: enum { element, pseudo_element }) type {
    return struct {
        const Self = @This();

        styles: *const Styles,
        core: *const Core,
        element: tree.Element,
        has_asked: bool = false,

        pub fn find(finder: *Self, wanted: query.Node.Container) ?query.evaluate.Found {
            finder.has_asked = true;
            const views = finder.styles.views.items;
            var ancestors: tree.Ancestors = .init(finder.core, finder.element);
            var next: ?tree.Element = if (of == .pseudo_element) finder.element else ancestors.next();
            while (next) |up| : (next = ancestors.next()) {
                if (wanted.isStyleOnly()) return .{ .element = pack(up) };
                if (up.view >= views.len) continue;
                const list = views[up.view].containers.items;
                const at = std.sort.binarySearch(QueryContainer, list, up.node, orderContainer) orelse continue;
                const is_vertical = isVertical(finder.styles, finder.core, up);
                if (!list[at].container.answers(wanted, is_vertical)) continue;
                const size = list[at].size;
                return .{
                    .is_vertical = is_vertical,
                    .size = if (size != null and finder.styles.rules.has_zoom) zooming.unzoomed(finder.core, up, size.?) else size,
                    .element = pack(up),
                    .scrollable = if (wanted.reads_scroll_state) scrollableOf(finder.core, up) else .{},
                    .stuck = if (wanted.reads_scroll_state) position.stickyOffset(&finder.core.views.items(.tape)[up.view], up.node, finder.core.scene.scale) else .{},
                };
            }
            return null;
        }

        /// Whether the custom property `feature` names has a value other than
        /// its initial one on the container `found`, or that value is the one
        /// `feature` names (css-conditional-5 §style-container).
        pub fn matchesStyle(finder: *Self, found: query.evaluate.Found, feature: query.Node.StyleFeature) bool {
            const sheet = &finder.styles.rules.sheet;
            const name = sheet.tokenText(feature.name);
            const element = unpack(found.element);
            const customs = &finder.styles.customs;
            // The container's computed value, with each `var()` in it
            // substituted, once a restyle has reached it.
            const held = computedCustom(finder.styles, element, name) orelse
                if (customValueOf(finder.styles, finder.core, element, name)) |value| sheet.tokens[value.start..value.end] else null;
            const wanted = if (feature.has_value) sheet.tokens[feature.value.start..feature.value.end] else null;
            return customs.answersStyle(customs.sourceOf(sheet.source), name, held, wanted);
        }
    };
}

fn pack(element: tree.Element) u64 {
    return (@as(u64, element.view) << 32) | element.node;
}

fn unpack(element: u64) tree.Element {
    return .{ .view = @intCast(element >> 32), .node = @truncate(element) };
}

/// Where the scroll container `element` can scroll from its offset, with
/// its content measured from the last layout, so that a query reads the layout
/// that follows a restyle before any paint.
fn scrollableOf(core: *const Core, element: tree.Element) query.evaluate.Scrollable {
    const tape = &core.views.items(.tape)[element.view];
    const index = tape.clipOf(element.node) orelse return .{};
    const clip = &tape.clips.items[index];
    if (clip.scroll == .none) return .{};
    const nodes = tape.nodes.slice();
    const n = element.node;
    const rect = nodes.items(.rect)[n];
    const widths = nodes.items(.paint)[n].border_widths;
    const inner: geometry.Rect = .{
        .x = rect.x + widths.left,
        .y = rect.y + widths.top,
        .w = @max(rect.w - widths.left - widths.right, 0),
        .h = @max(rect.h - widths.top - widths.bottom, 0),
    };
    const content = scrollable_overflow.contentOf(tape, index, inner, core.scene.scale);
    const most_x = if (clip.scroll.isHorizontal()) @max(content.w - inner.w, 0) else 0;
    const most_y = if (clip.scroll.isVertical()) @max(content.h - inner.h, 0) else 0;
    const offset: geometry.Point = .{ .x = std.math.clamp(clip.offset.x, 0, most_x), .y = std.math.clamp(clip.offset.y, 0, most_y) };
    return .{ .top = offset.y > 0, .left = offset.x > 0, .bottom = offset.y < most_y, .right = offset.x < most_x };
}

/// The computed value of the custom property `name` of `element`, with
/// each `var()` substituted: null in it for the initial value, which a
/// guaranteed-invalid one is too, or null when no restyle has computed the
/// element's custom properties yet.
fn computedCustom(styles: *const Styles, element: tree.Element, name: []const u8) ??[]const Token {
    if (element.view >= styles.views.items.len) return null;
    const maps = styles.views.items[element.view].customs.items;
    if (element.node >= maps.len) return null;
    for (styles.customs.get(maps[element.node])) |custom| {
        if (std.mem.eql(u8, custom.name, name)) return custom.value;
    }
    return @as(?[]const Token, null);
}

/// The computed value of the custom property `name` on `element`: the
/// value of the declaration of the largest rank among its rules that
/// apply, or what its parent has where none declares it, since a custom
/// property inherits (css-variables-1 §defining-variables). Null for the
/// initial value, which is no value. `var()` in it is not substituted.
fn customValueOf(styles: *const Styles, core: *const Core, element: tree.Element, name: []const u8) ?Sheet.Range {
    const rules = &styles.rules;
    if (rules.custom_applications.len == 0) return null;
    var at: ?tree.Element = element;
    while (at) |current| : (at = tree.parent(core, current)) {
        var best: ?struct { Rules.Rank, Sheet.Range } = null;
        var finder: Finder(.element) = .{ .styles = styles, .core = core, .element = current };
        for (styles.matched.rulesOf(current)) |entry| {
            const customs = rules.customsOf(entry);
            if (customs.len == 0) continue;
            const gate = rules.gateOf(entry);
            if (gate != query.Gates.none and !rules.gates.isOpen(gate, styles.media_open, &finder)) continue;
            const ranks = rules.ranksAt(entry, &.{ .core = core, .element = current });
            for (customs) |custom| {
                if (!std.mem.eql(u8, rules.sheet.tokenText(custom.name), name)) continue;
                var rank = if (custom.is_important) ranks.important else ranks.normal;
                rank.order = custom.order;
                if (best == null or best.?[0].isBelow(rank)) best = .{ rank, custom.value };
            }
        }
        const value = (best orelse continue)[1];
        const tokens = rules.sheet.tokens[value.start..value.end];
        if (tokens.len == 1 and tokens[0].tag == .ident) {
            const word = rules.sheet.tokenText(value.start);
            if (std.ascii.eqlIgnoreCase(word, "initial")) return null;
            // The rest of the CSS-wide keywords leave it to the parent.
            if (Style.Value.keyword(word) != null) continue;
        }
        return value;
    }
    return null;
}

fn orderContainer(node: u32, record: QueryContainer) std.math.Order {
    return std.math.order(node, record.node);
}

fn orderQueried(node: u32, record: Queried) std.math.Order {
    return std.math.order(node, record.node);
}

/// What the rules of an element make of it as a query container, or null
/// when it is none, and what they contain of it.
const Contained = struct {
    container: ?query.Container = null,
    contain: Tape.RareLayout.Contain = .none,
};

/// What those of `entries` that apply to `subject` in its user action states
/// make of it. Out of line, and asked only for a sheet that has
/// `Rules.container_applications`, since most contain nothing.
noinline fn containedAmong(styles: *Styles, entries: []const u32, subject: *const Rules.Subject) Allocator.Error!Contained {
    const rules = &styles.rules;
    const applying = if (rules.has_stated_containment) try styles.statedAmong(entries, subject) else entries;
    const container = containerAmong(rules, applying, subject);
    return .{ .container = container, .contain = containmentAmong(rules, applying, container, subject) };
}

/// Those of `entries` that apply to `subject` in its user action states,
/// which for a generated box are its element's (css-pseudo-4 §3). They hold
/// until `scratch` is written again.
fn statedAmong(styles: *Styles, entries: []const u32, subject: *const Rules.Subject) Allocator.Error![]const u32 {
    const index = &styles.rules.index;
    if (conditionalOf(index, entries).count() == 0) return entries;
    const element = subject.element;
    const nodes = subject.core.views.items(.tape)[element.view].nodes.slice();
    const owner = if (Tape.generatedOf(nodes, element.node) != null) nodes.items(.parent)[element.node] else element.node;
    const now = styles.matched.input.of(.{ .view = element.view, .node = owner });
    styles.scratch.clearRetainingCapacity();
    for (entries) |entry| {
        if (index.entries[entry].requires.subsetOf(now)) try styles.scratch.append(subject.core.gpa, entry);
    }
    return styles.scratch.items;
}

/// What the declarations of `container-type`, `container-name` and
/// `container` among `entries` make of an element, each longhand taken by
/// rank, or null when it is no query container.
fn containerAmong(rules: *const Rules, entries: []const u32, subject: *const Rules.Subject) ?query.Container {
    var kind: ?struct { Rules.Rank, query.Container } = null;
    var names: ?struct { Rules.Rank, query.Container } = null;
    for (entries) |entry| {
        const ranks = rules.ranksAt(entry, subject);
        for (rules.containersOf(entry)) |application| {
            var rank = if (application.is_important) ranks.important else ranks.normal;
            rank.order = application.order;
            if (application.sets_kind and (kind == null or kind.?[0].isBelow(rank))) kind = .{ rank, application.value };
            if (application.sets_names and (names == null or names.?[0].isBelow(rank))) names = .{ rank, application.value };
        }
    }
    var container: query.Container = if (names) |found| found[1] else .{};
    container.kind = if (kind) |found| found[1].kind else .normal;
    container.is_scroll_state = if (kind) |found| found[1].is_scroll_state else false;
    if (container.kind == .normal and container.names_len == 0 and !container.is_scroll_state) return null;
    return container;
}

/// What `contain`, `content-visibility` and `margin-trim` among `entries` do to
/// an element, each declaration taken by its rank, with what the kind of
/// `container` implies (css-contain-3 §contain-property, css-conditional-5
/// §container-type).
fn containmentAmong(rules: *const Rules, entries: []const u32, container: ?query.Container, subject: *const Rules.Subject) Tape.RareLayout.Contain {
    const kind: query.Container.Kind = if (container) |found| found.kind else .normal;
    const Won = struct { rank: Rules.Rank, contain: Tape.RareLayout.Contain };
    var contain: ?Won = null;
    var visibility: ?Won = null;
    var trim: ?Won = null;
    for (entries) |entry| {
        const ranks = rules.ranksAt(entry, subject);
        for (rules.containersOf(entry)) |application| {
            if (!application.sets_contain and !application.sets_visibility and !application.sets_trim) continue;
            var rank = if (application.is_important) ranks.important else ranks.normal;
            rank.order = application.order;
            const won = if (application.sets_contain) &contain else if (application.sets_visibility) &visibility else &trim;
            if (won.* == null or won.*.?.rank.isBelow(rank)) won.* = .{ .rank = rank, .contain = application.contain };
        }
    }
    var all = kind.containment();
    if (contain) |won| all = query.Container.both(all, won.contain);
    if (visibility) |won| all = query.Container.both(all, won.contain);
    if (trim) |won| all = query.Container.both(all, won.contain);
    return all;
}

/// Whether a rule may change which lines count against a clamp on `element` or
/// around it, by making the element a formatting context of its own or none
/// (css-overflow-4 §max-lines).
fn mayMoveClamp(styles: *const Styles, core: *const Core, element: tree.Element) bool {
    const groups = styles.views.items[element.view].groups.items;
    const parent = core.views.items(.tape)[element.view].nodes.items(.parent)[element.node];
    const outer = if (parent == element.node) core.handed.items[element.view].group else groups[parent];
    for ([_]inherit.Group{ groups[element.node], outer }) |group| {
        if (core.groups.spacingOf(core.groups.get(group).spacing).wrapping.isClamped()) return styles.setsRecords(element);
    }
    return false;
}

/// Whether a rule that matches `element`, its gates open or shut, sets
/// what a record holds.
fn setsRecords(styles: *const Styles, element: tree.Element) bool {
    if (!styles.rules.has_records) return false;
    for (styles.matched.rulesOf(element)) |entry| {
        if (styles.rules.setsRecords(entry)) return true;
    }
    return false;
}

/// Whether `records` name their element only in the rare layout record,
/// so that the same records with another node there are another element's.
fn isNodeFree(records: *const Style.Records) bool {
    return records.grid == null and records.transform == null and records.clip == null and records.position == null and records.inline_align == null;
}

/// Notes in `records` of element `node` of `view`, whose computed style is
/// `computed` and lays it out as `layout`, its flow: its own direction and
/// writing mode, or those it inherits. Gives one whose flow is not the initial
/// one a rare layout record. Out of line, as few views keep a flow.
noinline fn noteFlow(records: *Style.Records, tape: *const Tape, view: *const View, node: u32, layout: *const Tape.Layout, computed: *const Style) void {
    const outer = view.flowAround(tape, node).?;
    const is_rtl = if (records.handed.direction.unwrap()) |direction| direction == .right_to_left else outer.is_rtl;
    const flow: logical.Flow = .{ .mode = modeOf(computed) orelse outer.mode, .is_rtl = is_rtl };
    if (flow != logical.Flow.initial and records.flexbox == null) records.flexbox = .bare(tape.nodes.slice(), node, layout.along(outer.mode));
    if (records.flexbox) |*record| {
        record.is_rtl = is_rtl;
        record.setMode(flow.mode, outer.mode);
        if (flow.mode.isVertical()) record.marks.lines = .of(flow.mode, isSideways(tape, node, computed));
    }
}

/// Whether the text in element `node`, whose computed style is `computed`,
/// stands on its side: as it declares, or as the element around it has it.
fn isSideways(tape: *const Tape, node: u32, computed: *const Style) bool {
    if (computed.text_spacing) |group| if (group.text_orientation) |orientation| return orientation == .sideways;
    return tape.linesOf(tape.nodes.items(.parent)[node]).isSideways();
}

/// The writing mode that `computed` sets, or null for one that inherits its
/// parent's.
fn modeOf(computed: *const Style) ?style.WritingMode {
    const group = computed.text_spacing orelse return null;
    return group.writing_mode;
}

/// The size a container at `node` of view `row` is queried at: its content
/// box when its view is laid out, and else what its record held at the
/// restyle before.
fn sizeOf(core: *const Core, row: u32, view: *const View, node: u32) ?geometry.Size {
    if (!core.views.items(.dirty)[row].layout) return contentSize(&core.views.items(.tape)[row], node);
    const last = view.last_containers.items;
    const at = std.sort.binarySearch(QueryContainer, last, node, orderContainer) orelse return null;
    return last[at].size;
}

/// Sends the sets of what each body that ran changed in what its elements
/// declare into the views below it whose bodies did not run, and restyles
/// alone the elements there whose rules changed.
fn followBodies(styles: *Styles, core: *Core) Allocator.Error!void {
    const gpa = core.gpa;
    styles.declared_changes.clearRetainingCapacity();
    for (styles.matched.rematched.items) |row| {
        try styles.views.items[row].declared.take(gpa, core, row, &styles.sets, &styles.keys, &styles.declared_changes);
    }
    if (styles.declared_changes.items.len != 0) try Outside.collect(styles, core);
    try styles.settle(core);
}

/// Queues view `child`, which its slot handed something new. A restyle of it
/// earlier in this pass read what the slot handed before, and counts no more.
pub noinline fn queueHanded(styles: *Styles, core: *Core, child: u32) Allocator.Error!void {
    try inherit.queue(core, child);
    if (child < styles.views.items.len) styles.views.items[child].pass = styles.pass -% 1;
}

/// Restyles each view on the window's queue that this pass has not since its
/// slot last handed it something new, and empties the queue.
fn restyleQueued(styles: *Styles, core: *Core) Allocator.Error!void {
    var i: usize = 0;
    while (i < core.restyles.queue.items.len) : (i += 1) {
        const queued = core.restyles.queue.items[i];
        if (!inherit.isLive(core, queued)) continue;
        if (queued.row < styles.views.items.len and styles.views.items[queued.row].pass == styles.pass) continue;
        try styles.restyleView(core, queued.row);
    }
    core.restyles.queue.clearRetainingCapacity();
}

/// Whether a restyle read a name that the text stack was not told, or met a font
/// to measure, which the window sees to before the next layout.
pub inline fn hasNewFonts(styles: *const Styles) bool {
    return styles.resolver.has_new_names or styles.fonts.is_wanting;
}

/// Restyles every view with the fonts that were measured since the last restyle,
/// and takes in what moves, which the layout that follows shows.
pub fn restyleMeasured(styles: *Styles, core: *Core) Allocator.Error!void {
    try styles.restyleAll(core);
    try styles.takeInMotions(core);
    try styles.walkCounters(core);
}

/// Forgets the fonts that were measured, and restyles every view, which notes
/// those that its elements have.
pub fn forgetFonts(styles: *Styles, core: *Core) Allocator.Error!void {
    styles.fonts.list.clearRetainingCapacity();
    try styles.restyleAll(core);
    styles.fonts.limit = @intCast(@max(Fonts.least_limit, 2 * styles.fonts.list.items.len));
}

/// Restyles every view from the root with the rules `matched` keeps, after
/// the window forgot its groups. It runs no body.
pub fn restyleAll(styles: *Styles, core: *Core) Allocator.Error!void {
    styles.customs.flushLive();
    core.handed.items[Core.root].group = .defaults;
    try styles.restyleTree(core, Core.root);
    core.restyles.queue.clearRetainingCapacity();
}

/// Restyles view `row` and the views under it that this pass has not, each
/// before the views under it, with no body. A view whose body ran since its
/// last restyle is restyled whole by the restyle that follows its body.
fn restyleStale(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    if (row < styles.views.items.len and !styles.hasRun(core, row) and !styles.isRestyled(row) and
        row < styles.matched.views.items.len and styles.matched.views.items[row].stamp != null)
    {
        try styles.restyleView(core, row);
    }
    for (core.views.items(.children)[row].items) |child| try styles.restyleStale(core, child);
}

fn restyleTree(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    try styles.restyleView(core, row);
    for (core.views.items(.children)[row].items) |child| try styles.restyleTree(core, child);
}

/// Restyles every element of view `row` from the rules `matched` keeps,
/// and its texts and icons from the groups its elements hand down. A view
/// that needs none of what `isExtended` names takes a copy of the loop with
/// none of that work compiled in. Each helper takes the copy that calls it
/// as `extended`, so that the compiler inlines each instance; shared, they
/// cost the benchmark's sheet scenes half a percent.
pub fn restyleView(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    if (styles.views.items.len <= row) try styles.views.appendNTimes(core.gpa, .{}, row + 1 - styles.views.items.len);
    const is_plain_forced = if (builtin.is_test) styles.is_plain_forced else false;
    if (!is_plain_forced and styles.isExtended(core, row))
        try styles.restyleExtended(core, row)
    else
        try @call(.always_inline, restyleViewIn, .{ styles, core, row, false });
    if (styles.rules.hands_to_views) try styles.handToViews(core, row);
}

/// `restyleViewIn` for a view that `isExtended` names. Out of line, so that what a
/// sheet needs around the restyle moves no value of either copy to the stack.
noinline fn restyleExtended(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const features = styles.rules.features.intersectWith(comptime .initMany(&.{ .moved_customs, .starting_styles }));
    if (features.count() == 0) return @call(.never_inline, restyleViewIn, .{ styles, core, row, true });
    if (features.contains(.moved_customs)) try styles.keepMaps(core, row);
    defer styles.custom_motions.forgetKept();
    if (features.contains(.starting_styles)) starting_styles.beginView(styles, core, row);
    try @call(.never_inline, restyleViewIn, .{ styles, core, row, true });
    if (features.contains(.starting_styles)) try starting_styles.endView(styles, core, row);
}

/// Whether view `row` needs the work that few views need in the loop over
/// its elements: a feature in `Rules.features`, a slot that hands or handed
/// the view another alignment or direction than the initial ones,
/// paragraphs that hold an earlier sheet's first-line or first-letter
/// looks, an element that used `style.Box.with`, a picture whose size the
/// sheet sets, or a `lang` attribute.
fn isExtended(styles: *const Styles, core: *const Core, row: u32) bool {
    if (styles.rules.features.count() != 0) return true;
    const tape = &core.views.items(.tape)[row];
    if (tape.paragraphScratch()) |paragraphs| {
        if (paragraphs.firsts.items.len != 0) return true;
    }
    const view = &styles.views.items[row];
    if (view.handed_align != .start or view.handed_flow != logical.Flow.initial) return true;
    const aligned, const flow = styles.handedLine(core, row);
    if (aligned != .start or flow != logical.Flow.initial) return true;
    for (tape.inherited.items) |record| {
        if (!record.attached.eql(.empty)) return true;
    }
    // Most tapes hold no attributes, and that one test keeps the rest out.
    if (tape.attributes.items.len != 0 and tape.hasLanguage()) return true;
    // A tape names a picture only by a slot of the window's store.
    return core.scene.images.pictures.items.len != 0 and tape.hasImages();
}

fn restyleViewIn(styles: *Styles, core: *Core, row: u32, comptime extended: bool) Allocator.Error!void {
    const gpa = core.gpa;
    const view = &styles.views.items[row];
    const views = core.views.slice();
    const tape = &views.items(.tape)[row];
    const renders = views.items(.renders)[row];
    // A body that ran declared the tape anew. Otherwise the tape holds what
    // the last sheet computed, and the last list holds what was declared
    // under it.
    const has_run = view.renders != renders;
    if (!has_run) try styles.restoreMotions(core, row, null) else if (extended and stepsProperties(styles.rules.features)) font_sizes.forgetUnkept(styles, core, row);
    view.turn(has_run);
    view.motions.clearRetainingCapacity();
    view.followers.clearRetainingCapacity();
    styles.targets_before.clearRetainingCapacity();
    if (has_run) {
        view.targets.clearRetainingCapacity();
    } else {
        try styles.restoreTargets(extended, gpa, tape, view);
    }
    view.renders = renders;
    view.pass = styles.pass;
    styles.stats.views += 1;
    if (extended) styles.stats.extended += 1;
    styles.sharing.clear();
    _ = styles.rare.reset(.retain_capacity);
    std.mem.swap(std.ArrayList(QueryContainer), &view.containers, &view.last_containers);
    view.containers.clearRetainingCapacity();
    view.queried.clearRetainingCapacity();
    view.reach = 0;

    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const parents = nodes.items(.parent);
    const payloads = nodes.items(.payload);
    styles.steps_customs = styles.stepsCustoms(tape);
    try core.restyles.reserve(gpa, nodes.len);
    try view.customs.resize(gpa, nodes.len);
    view.handed_customs = styles.handedCustoms(core, row);
    const was_flow = view.handed_flow;
    if (extended) view.handed_align, view.handed_flow = styles.handedLine(core, row);
    // The plain copy knows at compile time that it does no feature's work.
    const features: std.EnumSet(Rules.Feature) = if (extended) styles.rules.features else .empty;
    view.weighs_cursor = features.contains(.cursor);
    // `text-align`, `direction` and `writing-mode` inherit: each element's go
    // down to the elements inside it and through a slot to the view it mounts.
    const tracks_align = features.contains(.text_align) or (extended and view.handed_align != .start);
    // A side that follows the flow reads each element's, which may be one
    // declared in Zig.
    const tracks_flow = features.contains(.flow) or (extended and view.handed_flow != logical.Flow.initial);
    if (tracks_align) try view.aligns.resize(gpa, nodes.len) else view.aligns.clearRetainingCapacity();
    if (tracks_flow) try view.flows.resize(gpa, nodes.len) else view.flows.clearRetainingCapacity();
    view.sizes.clearRetainingCapacity();
    const tracks_line = tracks_align or tracks_flow;
    // Only a sheet that makes boxes for `::before` and `::after` has any
    // in the tape, and the room of their texts is that of the last run.
    const generates = features.contains(.generated);
    if (generates and has_run) view.rooms.list.clearRetainingCapacity();
    // A sheet that numbers anything makes boxes too, so only the extended
    // copy writes down the steps of the walk over counters.
    const counts = extended and styles.counters.is_active;
    if (counts) try styles.counters.beginView(gpa, row);
    // The first lines and the first letters of the paragraphs, which the
    // extended copy alone writes, and empties for a sheet that styles none.
    if (extended) try firsts_cascade.begin(styles, gpa, tape);
    const styles_firsts = features.contains(.firsts) or features.contains(.text_fit);
    // The shadows the elements give the texts.
    const writes_shadows = features.contains(.text_shadows);
    if (writes_shadows) try text_shadows.begin(gpa, core, row);
    const writes_anchors = features.contains(.anchors);
    if (writes_anchors) try anchors.begin(gpa, core, row);
    const fills_texts = features.contains(.text_fill);
    const writes_scrollbars = features.contains(.scrollbar_colors);
    const writes_scrolling = features.contains(.scrolling);
    // `text-overflow` acts on the lines of the element that sets it, and
    // CSS hands it to no element inside.
    const scopes_overflow = features.contains(.text_overflow);
    const scopes_clamp = features.contains(.line_clamp);
    // An important `text-wrap-mode` ranks over the own `wrap` of the texts
    // inside the element it applies to, and no element inside inherits
    // that rank, as no element inherits a declaration's importance.
    const marks_mode = features.contains(.important_wrap_mode);
    const hyphenates = features.contains(.hyphenation);
    const restores = features.contains(.pointer_events);
    const names_timelines = features.contains(.timelines);
    // The language of the texts, from the `lang` of their elements.
    const reads_languages = extended and tape.hasLanguage();
    const groups = core.restyles.groups.items;
    const sources = core.restyles.sources.items;
    const base = core.handed.items[row].group;
    var next_record: usize = 0;
    var last: usize = 0;
    var change: inherit.Change = .none;
    // Whether a sheet gave an element a direction other than it held, which
    // the texts of the view then take.
    var has_new_direction = false;
    for (0..nodes.len) |i| {
        const node: u32 = @intCast(i);
        const parent = parents[node];
        const outer = if (parent == node) base else groups[parent];
        const outer_source = if (parent == node) 0 else sources[parent];
        const outer_customs = if (parent == node) view.handed_customs else view.customs.items[parent];
        view.customs.items[node] = outer_customs;
        switch (kinds[node]) {
            .text => {
                var filled: inherit.Group, const color_source = if (fills_texts) try filledFrom(core, outer, outer_source) else .{ outer, outer_source };
                if (extended and tracks_align) filled = try alignedIn(core, tape, node, filled, if (parent == node) view.handed_align else view.aligns.items[parent]);
                change = change.max(try inherit.restyleText(core, &tape.texts.items[payloads[node]], filled, color_source));
                continue;
            },
            .icon => {
                change = change.max(try inherit.restyleIcon(core, tape, node, &tape.icons.items[payloads[node]], outer, outer_source));
                continue;
            },
            .box, .slot => {},
        }
        // Read each time, since a direction from the sheet may add a record.
        const records = tape.inherited.items;
        var attached: style.Inherited = .{};
        var fields: style.Box.Attached = .empty;
        // Whether `own` may set a field besides the spacing. Most elements
        // of the views the extended copy takes set none. In the plain copy
        // keeping this costs more than the comparison it saves.
        var has_own = !extended;
        if (next_record < records.len and records[next_record].node == node) {
            attached = records[next_record].declared;
            if (extended) fields = records[next_record].attached;
            has_own = true;
            next_record += 1;
        }
        var own = attached;
        // The entries that apply to the element, for a sheet that asks
        // for hyphenation.
        var hyphenated: []const u32 = &.{};
        var fresh: Saved = undefined;
        var declared: *const Saved = &fresh;
        const was_saved = last < view.last_saved.items.len and view.last_saved.items[last].node == node;
        if (was_saved) {
            view.last_saved.items[last].read(view.last_extras.items, &fresh);
            declared = &fresh;
            last += 1;
        }
        const element: tree.Element = .{ .view = row, .node = node };
        const opened = try styles.openOf(core, element, styles.matched.rulesOf(element));
        const entries = opened.entries;
        view.reach |= opened.reach;
        if (opened.isQueried()) try view.queried.append(gpa, .{ .node = node, .open = queryHash(core, element, opened) });
        const outer_align: inline_layout.TextAlign = if (!tracks_align) .start else if (parent == node) view.handed_align else view.aligns.items[parent];
        // A paragraph that no rule names takes the alignment around it
        // where it declared none.
        const takes_align = tracks_align and entries.len == 0 and outer_align != .start and isParagraph(tape, node);
        // Asked here, so that an element of a sheet with none calls nothing.
        const own_customs = if (styles.steps_customs) try styles.stepCustoms(core, element, entries, outer_customs) else outer_customs;
        view.customs.items[node] = own_customs;
        var subject: Rules.Subject = .{ .core = core, .element = element };
        const contained: Contained = if (styles.rules.container_applications.len == 0) .{} else try styles.containedAmong(entries, &subject);
        if (contained.container) |found| {
            try view.containers.append(gpa, .{ .node = node, .container = found, .size = sizeOf(core, row, view, node) });
        }
        var contain = contained.contain;
        var looks: ?state_looks.Looks = null;
        var pointer: ?Pointer = null;
        // What the cascade aligned the element to, when a rule names it.
        var own_align: ?inline_layout.TextAlign = null;
        const made: Made = if (generates) styles.madeOf(nodes, node) else .element;
        const is_flowed = tracks_flow and view.isFlowed(tape, node);
        if (entries.len != 0 or was_saved or takes_align or made != .element or is_flowed) {
            // The decor the element has now: what the last sheet gave it, or
            // what it declared.
            const found = tape.decorOf(node);
            if (!was_saved) fresh = .{
                .node = node,
                .layout = nodes.items(.layout)[node],
                .paint = nodes.items(.paint)[node],
                .decor = if (found) |index| tape.decors.items[index] else null,
                .records = try Style.Records.of(tape, node).kept(styles.rare.allocator()),
            };
            var content: Generated.Content = .none;
            var use: Counters.Use = .none;
            const shared = if (made != .element) switch (made) {
                .element => unreachable,
                .picture => try styles.stylePicture(core, element, declared, outer_align),
                .box => |which| shared: {
                    const box = try styles.styleGenerated(core, element, which, parent, outer, entries, own_customs, declared, attached, .view);
                    content = box.content;
                    use = box.use;
                    break :shared box.shared;
                },
            } else if (entries.len == 0) shared: {
                const slot = styles.sharing.alone();
                slot.declared = try declared.style(styles.rare.allocator());
                slot.pointer = null;
                try attach(&slot.declared, styles.rare.allocator(), attached);
                if (takes_align and slot.declared.text_align == .start) slot.declared.text_align = outer_align;
                break :shared slot;
            } else shared: {
                if (tracks_align) styles.outer_align = outer_align;
                if (tracks_flow) styles.outer_flow = view.flowAround(tape, node).?;
                const slot = try styles.shareOrCascade(extended, core, element, parent, outer, entries, own_customs, declared, attached, fields);
                if (features.contains(.replaced) and slot.is_replaced) {
                    @branchHint(.unlikely);
                    contain.layout = true;
                    contain.paint = true;
                    contain.skips_contents = true;
                }
                break :shared slot;
            };
            const is_styled = entries.len != 0 or made != .element;
            const computed = if (!is_styled) &shared.declared else &shared.styled.computed;
            if (tracks_align and is_styled) own_align = computed.text_align;
            if (counts) try styles.counters.noteElement(gpa, styles, row, if (is_styled) shared.applicable.items else &.{}, .{
                .node = node,
                .end = nodes.items(.end)[node],
                .is_item = computed.display.isListItem(),
                .has_box = computed.display != .none,
                .is_contents = computed.display == .contents,
                .is_scope = contain.style and computed.display != .contents,
                .use = use,
                .customs = own_customs,
            }, &subject);
            pointer = shared.pointer;
            if (is_styled) {
                looks = shared.styled.looks;
                if (shared.styled.follows.count() != 0) {
                    try view.followers.append(gpa, .{ .node = node, .states = shared.styled.follows });
                    styles.has_followers = true;
                }
                own = try ownOf(styles.rare.allocator(), core, element, outer, attached, computed);
                has_own = true;
                if (marks_mode) own.spacing = try styles.markImportantMode(shared.applicable.items, own.spacing);
                if (hyphenates) hyphenated = shared.applicable.items;
                if (tracks_flow) subject.flow = view.flowOf(tape, node, computed);
                const moves = try styles.motions.resolve(gpa, &styles.rules, shared.applicable.items, &subject);
                if (moves.sizes) |own_sizes| try view.sizes.append(gpa, .{ .node = node, .sizes = own_sizes });
                if (moves.transition != null or moves.animation != null or moves.transform != null) {
                    if (moves.transition) |list| if (!has_run) try animation.keepBefore(core, row, node, list, .whole);
                    const animated, const starting = if (features.contains(.waiting_motions))
                        try styles.readMoves(core, element, outer, own, own_customs, subject.flow, computed, shared.applicable.items, moves.animation, moves.starting)
                    else
                        .{ moves.animation, moves.starting };
                    try view.motions.append(gpa, .{
                        .node = node,
                        .transition = moves.transition,
                        .animation = animated,
                        .transform = moves.transform,
                        .starting = starting,
                        .sizes = if (styles.motions.sets_sizes) styles.sizesOf(core, row, node) else .numeric_only,
                    });
                }
            }
            const directions = tape.inherited.items.len;
            if (try put(extended, gpa, styles.rare.allocator(), &styles.rules, tape, view, declared, !was_saved, shared, computed, found, contain, has_run, &change, &has_new_direction)) {
                styles.stats.changed += 1;
                if (styles.rules.has_pictures) try loadPictures(core, row, node);
            }
            if (made == .box and try styles.writeGenerated(gpa, tape, view, node, content, has_run)) change = .layout;
            if (writes_shadows) try text_shadows.note(gpa, tape, node, computed);
            if (writes_anchors) {
                var fields_own: Own = .init(fields, outer_align);
                if (tracks_flow) fields_own.flow = view.flowAround(tape, node).?;
                try anchors.note(&.{
                    .styles = styles,
                    .core = core,
                    .element = element,
                    .applicable = if (is_styled) shared.applicable.items else &.{},
                    .declared = &shared.declared,
                    .outer = outer,
                    .customs = own_customs,
                    .own = fields_own,
                }, tape, computed);
            }
            if (writes_scrollbars) try scrollbar.noteStyled(core, row, node, computed.rare(.scrollbars).scrollbar_color);
            if (writes_scrolling) try scroll.noteStyled(core, row, node, if (computed.hasRare(.scrolling)) computed.rare(.scrolling) else null);
            if (names_timelines) try timelines.noteNamed(core, row, node, try styles.motions.timelines.namesOf(gpa, &styles.rules, if (is_styled) shared.applicable.items else &.{}, &subject));
            // A record the sheet's direction added for this element goes
            // where the next one was to be read.
            next_record += tape.inherited.items.len - directions;
        }
        if (tracks_line) noteLine(view, tape, node, own_align orelse declaredAlign(tape, node) orelse outer_align);
        var needed = styles.neededFlags(core, element);
        if (restores) needed.restores = tape.pointerEventsOf(node) == .auto;
        if (looks != null or @backingInt(needed) != 0 or pointer != null) try applyTarget(gpa, tape, view, node, looks, needed, pointer);
        // The lines of an anonymous block are those of the block container it
        // stands in, whose `text-overflow` they take.
        const is_outer = tree.isAnonymous(tape, node) and position.isBlockContainer(tape, parent);
        if ((scopes_overflow or marks_mode) and own.spacing == null and !is_outer) own.spacing = try styles.withoutScoped(core, outer, scopes_overflow, marks_mode);
        if (scopes_clamp) own.spacing = try styles.withoutClamp(gpa, core, tape, node, outer, own.spacing);
        if (hyphenates or reads_languages) own.spacing = try hyphenation.over(styles, core, element, outer, hyphenated, own.spacing, hyphenates);
        groups[node] = outer;
        sources[node] = outer_source;
        if ((has_own or own.spacing != null) and !std.meta.eql(own, style.Inherited{})) {
            groups[node] = try core.groups.step(gpa, outer, own);
            if (own.color != null) sources[node] = node;
        }
        if (row == Core.root and node == 0) zooming.keepRootFont(styles, core, element, groups[node]);
        if (styles_firsts and kinds[node] == .box) try followFirsts(styles, core, tape, view, element, groups, own_customs);
        if (kinds[node] == .slot) {
            const child = payloads[node];
            const is_handed = switch (inherit.handDown(core, child, groups[node])) {
                .same, .marked => false,
                .changed => true,
            };
            // A view whose body ran comes later in this restyle.
            const has_new_customs = child < styles.views.items.len and styles.views.items[child].handed_customs != own_customs;
            // A view that this one handed other values before has them to
            // put back.
            const has_new_line = child < styles.views.items.len and if (extended) hasNewLine(&styles.views.items[child], view, node) else styles.views.items[child].handed_align != .start or styles.views.items[child].handed_flow != logical.Flow.initial;
            const has_new_shadows = writes_shadows and text_shadows.isHandedNew(core, tape, node, child);
            if ((is_handed or has_new_customs or has_new_line or has_new_shadows) and !styles.hasRun(core, child)) try styles.queueHanded(core, child);
        }
    }
    if (extended and (tracks_flow or view.handed_flow != was_flow)) if (tape.layout_scratch) |scratch| {
        scratch.mode = view.handed_flow.mode;
        scratch.apart.has_modes = scratch.mode.isVertical() or tape.hasModes();
    };
    if (has_new_direction or (extended and (view.handed_flow != was_flow or view.handed_flow != logical.Flow.initial))) {
        text_element.assignDirectionsFrom(tape, if (view.handed_flow.is_rtl) .right_to_left else .left_to_right);
        if (view.handed_flow != was_flow) change = .layout;
    }
    if (extended) change = change.max(firsts_cascade.finish(styles, tape));
    if (styles.rules.may_overlap or styles.rules.trims_margins) if (tape.layout_scratch) |scratch| {
        scratch.may_overlap = scratch.may_overlap or styles.rules.may_overlap;
        scratch.trims_margins = styles.rules.trims_margins;
    };
    if (writes_shadows) change = change.max(text_shadows.finish(tape));
    if (writes_anchors) change = change.max(anchors.finish(tape));
    tape.spacings = core.groups.spacings;
    try view.groups.resize(gpa, nodes.len);
    @memcpy(view.groups.items, groups[0..nodes.len]);
    if (styles.reads.items.len != 0) styles.checkReads(core, row, view.groups.items);
    // A container that changed is queried again after the next layout.
    if (!haveSameContainers(view.containers.items, view.last_containers.items)) {
        styles.has_container_change = true;
        change = .layout;
    }
    // A target the sheet changed has a record only once paint reaches it.
    if (change == .none and !has_run and styles.settleTargets(extended, tape, view)) change = .paint;
    if (change != .none and styles.rules.sets.contains(.shadow)) forgetRecords(tape.targets.items);
    if (counts) try styles.counters.endView(styles, core, &view.rooms, row, has_run);
    try inherit.mark(core, row, change);
    if (view.motions.items.len != 0 or animation.holds(core, row)) try animation.noteStyled(core, row, view.motions.items);
    // Each element whose transition moves custom properties noted what it
    // showed in this pass, and those that did not went.
    if (styles.custom_motions.hasPlaces()) {
        const key = core.views.items(.key)[row];
        styles.custom_motions.sweep(core.gpa, &styles.customs, key, styles.pass);
        // A frame records them again for the elements that move.
        styles.live_readers.dropView(key);
    }
    if (extended and stepsProperties(features)) styles.custom_motions.sweepStepped(gpa, core.views.items(.key)[row], styles.pass);
    if (extended and features.intersectWith(comptime .initMany(&.{ .moved_inherited, .measures, .waiting_motions })).count() != 0) try styles.endWhole(core, row);
}

/// Does what few sheets ask once the view at row `row` was restyled whole: no
/// value measures an element of it any more, the transforms of its elements take
/// the functions that need these, and what moves inside its elements takes what
/// they hand down. Out of line, as few sheets ask for any.
noinline fn endWhole(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    styles.measured.at = null;
    if (styles.motions.waiting_transforms.count() != 0 and styles.motions.waits) try styles.readTransforms(core, row);
    if (styles.rules.features.contains(.moved_inherited)) try styles.handInherited(core, row);
}

/// The properties of `animation.handed_down` that some rule sets.
fn handedDown(styles: *const Styles) style.Animatable.Set {
    const sets = &styles.rules.sets;
    return .init(.{ .visibility = sets.contains(.visibility), .text_shadow = sets.contains(.text_shadow), .pointer_events = sets.contains(.pointer_events) });
}

/// Whether an element may move what the elements around it hand down.
fn hasMotions(styles: *const Styles, core: *const Core) bool {
    return core.scene.animations.entries.count() != 0 or styles.rules.features.contains(.moved_inherited);
}

/// Starts the transitions of what is inside `element`, restyled alone, once
/// what it hands down of `animation.handed_down` changed.
noinline fn noteHanded(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!void {
    const is_moved = styles.rules.features.contains(.moved_inherited);
    const end = core.views.items(.tape)[element.view].nodes.items(.end)[element.node];
    try animation.noteInheritors(core, element.view, element.node + 1, end, animation.handed_down, is_moved);
    if (is_moved) try styles.handInherited(core, element.view);
}

/// Keeps the visibility and the `pointer-events` that the slot of the view at
/// row `row` hands it, and starts the transitions of what is inside the views
/// that it hands others than before.
noinline fn handInherited(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const views = core.views.slice();
    if (row != Core.root) {
        const view = &styles.views.items[row];
        const around = views.items(.parent)[row];
        view.handed_visibility = visibilities.declaredIn(core, around, views.items(.slot)[row]);
        view.handed_pointer_events = hit.declaredIn(core, around, views.items(.slot)[row]);
    }
    for (views.items(.children)[row].items) |child| {
        // A view that was not restyled yet finds its own.
        if (styles.hasRun(core, child)) continue;
        const view = &styles.views.items[child];
        const slot = views.items(.slot)[child];
        if (view.handed_visibility == visibilities.declaredIn(core, row, slot) and view.handed_pointer_events == hit.declaredIn(core, row, slot)) continue;
        try animation.noteInheritors(core, child, 0, std.math.maxInt(u32), .initMany(&.{ .visibility, .pointer_events }), true);
        try styles.handInherited(core, child);
    }
}

/// Styles the first line and the first letter of `element`, as
/// `firsts_cascade.styleElement` does, readies them for paint, and has the
/// element follow the user action states their rules read. Out of line, as few
/// sheets style either.
noinline fn followFirsts(
    styles: *Styles,
    core: *Core,
    tape: *Tape,
    view: *View,
    element: tree.Element,
    groups: []const inherit.Group,
    customs: Customs.Map,
) Allocator.Error!void {
    const follows = try firsts_cascade.styleElement(styles, core, tape, element, groups, customs);
    try firsts_cascade.readyPaint(core, element.view, element.node);
    if (follows.count() == 0) return;
    const followers = &view.followers;
    if (followers.items.len != 0 and followers.items[followers.items.len - 1].node == element.node) {
        const last = &followers.items[followers.items.len - 1];
        last.states = last.states.unionWith(follows);
    } else {
        try followers.append(core.gpa, .{ .node = element.node, .states = follows });
    }
    styles.has_followers = true;
}

/// The picture that the element that declared `saved` shows, or null.
fn pictureOf(saved: *const Saved) ?*const Tape.Image {
    const decor = if (saved.decor) |*found| found else return null;
    return if (decor.image) |*shown| shown else null;
}

/// Takes from `declared` the size that the body gave its picture, a hint
/// which any declaration of the sheet wins over, as css-cascade-5 §preshint
/// ranks the presentational hints of HTML below the author's declarations.
/// `sizePicture` gives it back.
fn hintSize(declared: *Style) void {
    declared.width = Style.agent.width;
    declared.height = Style.agent.height;
}

/// Readies `computed`, the style that the rules `applicable` give the element
/// of picture `shown`, for layout to size it and for paint to cut it. Out of
/// line, as few elements are pictures.
noinline fn readyPicture(
    styles: *Styles,
    core: *const Core,
    up: *const Parent,
    applicable: []const u32,
    computed: *Style,
    declared: *const Saved,
    shown: *const Tape.Image,
    contained: Tape.RareLayout.Contain.Size,
) Allocator.Error!void {
    try sizePicture(up, computed, declared.layout, shown.left, naturalOf(core, shown), contained);
    try styles.openPicture(core.gpa, up, applicable, computed);
}

/// Lets the picture of an element show past its box where one of the rules
/// `applicable` gives `computed` its `overflow: visible`. A picture that no
/// rule gives an `overflow` has `clip` (css-overflow-3 §overflow-properties),
/// which paint cuts it by.
fn openPicture(styles: *Styles, gpa: Allocator, up: *const Parent, applicable: []const u32, computed: *Style) Allocator.Error!void {
    if (!styles.rules.sets.contains(.overflow_x) or computed.overflow_x != .visible or computed.overflow_y != .visible) return;
    if (winnerBelow(&styles.rules, applicable, .overflow_x, .highest, null, up) == null) return;
    var group = computed.rare(.layers).*;
    var look: style.Images = if (group.images) |declared| declared.* else .{};
    look.is_open = true;
    group.images = try styles.rules.internImages(gpa, look);
    try computed.setRare(up.arena, .layers, group);
}

/// Readies `computed`, the style of a picture's element, for layout to size it
/// (CSS 2.2 §10.3.2): a side the sheet left unset is the body's, and one that is
/// `contained` has neither a size nor a ratio of the picture's own, which
/// `natural` is. `up` is what the element's parent computed.
noinline fn sizePicture(up: *const Parent, computed: *Style, declared: Tape.Layout, left: Tape.Image.Sides, natural: geometry.Size, contained: Tape.RareLayout.Contain.Size) Allocator.Error!void {
    const zoom = if (up.zoom) |around| around * computed.rare(.transforms).zoom else 1;
    var layout = declared;
    if (zoom != 1) try zooming.scaleHint(up.arena, &layout, zoom);
    // A line holds a picture whole (css-display-3 §inner-model).
    if (computed.display == .@"inline") computed.display = .inline_block;
    var box: style.Box = .{};
    // Compared here, not with `Style.hasAgentValue`, whose one caller
    // `isLeft` keeps it in line on the path every element takes.
    const is_width_set = !std.meta.eql(computed.width, Style.agent.width);
    const is_height_set = !std.meta.eql(computed.height, Style.agent.height);
    if (contained != .none) {
        // Not `auto`, which a block container would stretch.
        if (!is_width_set) computed.width = if (left.width) .max_content else layout.width;
        if (!is_height_set) computed.height = if (left.height) .max_content else layout.height;
        return;
    }
    // A picture with no size gives no ratio. The store's state says nothing
    // here, since a video's slot has a size and never counts as ready.
    var size = natural;
    if (size.w == 0 or size.h == 0) {
        if (!is_width_set) computed.width = layout.width;
        if (!is_height_set) computed.height = layout.height;
        return;
    }
    box.width = if (is_width_set) computed.width else if (left.width) .auto else layout.width;
    box.height = if (is_height_set) computed.height else if (left.height) .auto else layout.height;
    box.padding = computed.padding;
    box.border.widths = computed.border_widths;
    box.box_sizing = computed.box_sizing;
    box.aspect_ratio = computed.aspect_ratio;
    box.min_width = computed.min_width;
    box.max_width = computed.max_width;
    box.min_height = computed.min_height;
    box.max_height = computed.max_height;
    box.lengths = computed.lengths;
    if (computed.rare(.more_layers).object_view_box) |shape| {
        const view = shape.viewOf(size);
        size = .{ .w = view.w, .h = view.h };
    } else if (computed.rare(.layers).images) |images_declared| size = images_declared.viewSize(size);
    const sized = Ui.replacedBox(box, size.w * zoom, size.h * zoom, try up.arena.create(style.Lengths));
    computed.width = sized.width;
    computed.height = sized.height;
    computed.min_width = sized.min_width;
    computed.max_width = sized.max_width;
    computed.min_height = sized.min_height;
    computed.max_height = sized.max_height;
    computed.aspect_ratio = sized.aspect_ratio;
    computed.lengths = sized.lengths;
}

/// The size that `sizePicture` takes of picture `shown`.
fn naturalOf(core: *const Core, shown: *const Tape.Image) geometry.Size {
    const picture = &core.scene.images.pictures.items[shown.picture];
    return .{ .w = @floatFromInt(picture.width), .h = @floatFromInt(picture.height) };
}

/// Ends the cascade of `slot` as `endCascade` does, and makes its style, of the
/// element whose parent is `up`, that of the picture its `content` names
/// (css-content-3 §content-property), which paints over its backgrounds.
/// Returns whether there is one that is ready. The rules `applicable` of the
/// element's rules `entries` apply to it. Out of line, as few sheets replace an
/// element.
noinline fn replaceContent(styles: *Styles, core: *Core, up: *Parent, entries: []const u32, applicable: []const u32, declared: *const Saved, slot: *Sharing.Shared) Allocator.Error!bool {
    try styles.endCascade(core, applicable, &slot.declared, up, &slot.styled, .view);
    if (up.failure) |err| return err;
    const computed = &slot.styled.computed;
    const arena = up.arena;
    const element = up.element;
    var content = styles.generated.winnerOf(&styles.rules, applicable, null, &.{ .core = core, .element = element }) orelse return false;
    if (content == .substituted) content = try styles.computeContent(core, element, up.customs, content.substituted);
    const picture = styles.generated.pictureAlone(content) orelse return false;
    var more = computed.rare(.more_layers).*;
    styles.lookAround(core, element, &more);
    switch (try content_pictures.extentOf(core, element.view, picture.image, more.image_orientation) orelse return false) {
        .natural => |size| {
            const left: Tape.Image.Sides = if (pictureOf(declared)) |shown| shown.left else .{ .width = true, .height = true };
            const contained: Contained = if (styles.rules.container_applications.len == 0) .{} else try styles.containedAmong(entries, &.{ .core = core, .element = element });
            try sizePicture(up, computed, declared.layout, left, size, contained.contain.size);
        },
        // The default size of an image with none (css-images-3 §4.3).
        .open => {
            const zoom = if (up.zoom) |around| around * computed.rare(.transforms).zoom else 1;
            if (computed.display == .@"inline") computed.display = .inline_block;
            if (std.meta.eql(computed.width, Style.agent.width)) computed.width = .{ .fixed = 300 * zoom };
            if (std.meta.eql(computed.height, Style.agent.height)) computed.height = .{ .fixed = 150 * zoom };
        },
    }
    const painted = core.views.items(.tape)[element.view].decorOf(element.node);
    const current = if (painted) |index| core.views.items(.tape)[element.view].decors.items[index].effect.backgrounds else &.{};
    var painted_layers: [17]style.Background = undefined;
    var placed: [painted_layers.len]style.paint.ComposedImage = undefined;
    painted_layers[0] = content_pictures.fitted(picture, computed.rare(.more_layers), &placed[0]);
    var under = computed.backgroundLayers(painted_layers[1..], placed[1..]);
    if (under.len == 0) {
        // The lowest layer clips the color (css-backgrounds-3 §3.10).
        painted_layers[1] = .{ .image = .none };
        under = painted_layers[1..2];
    }
    var drawn = computed.rare(.layers).*;
    drawn.backgrounds = try styles.rules.moving.intern(core.gpa, &styles.rules, current, painted_layers[0 .. under.len + 1]);
    drawn.background_image = &.{};
    drawn.background_clip = &.{};
    more.background_attachment = &.{};
    drawn.more_layers = null;
    try computed.setRare(arena, .layers, drawn);
    try computed.setRare(arena, .more_layers, more);
    return true;
}

/// Fills in what `look` leaves unset of the two properties that say how a
/// picture draws, both inherited (css-images-3 §5.6 and §6.1), from the rules
/// around `element`.
noinline fn lookAround(styles: *Styles, core: *const Core, element: tree.Element, look: *Style.MoreLayers) void {
    if (!styles.rules.hands_look) return;
    var up: Parent = .init(styles, core, element, .{}, .empty);
    inline for (.{ .image_orientation, .image_rendering }) |property| {
        const field = &@field(look, @tagName(property));
        if (field.* == null) if (inheritedFrom(&styles.rules, property, &up)) |value| {
            field.* = value.as(@TypeOf(field.*));
        };
    }
}

/// What the body of view `tape` declared for the element at `node`, with
/// its rare groups in the arena of the restyles, which the next restyle
/// takes back.
pub fn declaredOf(styles: *Styles, tape: *const Tape, node: u32) Allocator.Error!Style {
    return Style.declared(styles.rare.allocator(), tape, node);
}

/// Whether an element that `entries` match takes its style from no sibling: one
/// of them reads an attribute, or a value measures the element that
/// `endCascade` notes.
fn isAlone(styles: *const Styles, entries: []const u32) bool {
    if (styles.rules.features.intersectWith(comptime .initMany(&.{ .attributes, .measures })).count() == 0) return false;
    return styles.rules.features.contains(.measures) or styles.rules.readsAttributes(entries);
}

/// Whether all that the rules `entries` may move of `Motions.Stepped` are values
/// that a transition names, which an element that takes the style of a sibling
/// asks `value_motions.isStillBeside` of. Out of line, as few sheets move one.
noinline fn movesValuesAlone(styles: *const Styles, entries: []const u32) bool {
    return styles.motions.steppingBy(&styles.rules, entries).movesValuesAlone();
}

/// The slot of `styles.sharing` that holds what the sheet gives
/// `element`, whose parent in its view is `parent` and whose rules are
/// `entries`: a sibling's, when one declared the same, with the same
/// rules, custom properties and states, or else a slot the cascade writes
/// to. It holds until the next call.
fn shareOrCascade(
    styles: *Styles,
    comptime extended: bool,
    core: *Core,
    element: tree.Element,
    parent: u32,
    outer: inherit.Group,
    entries: []const u32,
    customs: Customs.Map,
    declared: *const Saved,
    attached: style.Inherited,
    fields: style.Box.Attached,
) Allocator.Error!*Sharing.Shared {
    styles.stats.elements += 1;
    const conditional = conditionalOf(&styles.rules.index, entries);
    const now: Input.States = if (conditional.count() == 0) .empty else styles.matched.input.of(element);
    const is_look_short = conditional.count() != 0 and styles.outreachesLook(core, element);
    // The first element of a view has its parent in another view, and a decor
    // or a record holds the node it belongs to, so neither shares. Few sheets
    // set a cursor, and few elements put fields over their boxes.
    const cursor: style.Cursor = if (extended and styles.rules.features.contains(.cursor)) hit.handleOf(&core.views.items(.tape)[element.view], element.node).cursor else .auto;
    const is_shareable = parent != element.node and declared.isBare() and (!extended or (fields.eql(.empty) and cursor == .auto and !styles.isAlone(entries) and
        (!styles.motions.movesStepped(&styles.rules, entries) or (styles.rules.features.contains(.value_motions) and styles.movesValuesAlone(entries)))));
    const sharing = &styles.sharing;
    const hash = if (is_shareable) Sharing.hashOf(extended, parent, entries, customs, now) else 0;
    const slot = if (is_shareable) sharing.slotOf(hash) else sharing.alone();
    if (is_shareable and sharing.isLive(slot, hash) and slot.isFor(extended, parent, entries, customs, declared, attached, now, is_look_short) and
        (!extended or slot.values == .none or try value_motions.isStillBeside(styles, core, element, &core.groups.get(outer), &slot.styled.computed, slot.values)))
    {
        styles.stats.shared += 1;
        return slot;
    }
    const gpa = core.gpa;
    slot.generation = Sharing.Shared.never;
    slot.bare_records = null;
    slot.declared = try declared.style(styles.rare.allocator());
    if (extended) slot.declared.cursor = cursor;
    try attach(&slot.declared, styles.rare.allocator(), attached);
    // Only the extended copy, which a view of a picture takes, asks.
    const picture = if (extended) pictureOf(declared) else null;
    if (picture != null) hintSize(&slot.declared);
    var up: Parent = .init(styles, core, element, core.groups.get(outer), customs);
    var own: Own = undefined;
    if (extended) {
        own = .init(fields, styles.outer_align);
        own.flow = styles.outer_flow;
        up.own = &own;
    }
    // Before `styleOne`, whose result may be in the scratch that this writes.
    const contained: Contained = if (picture == null or styles.rules.container_applications.len == 0) .{} else try styles.containedAmong(entries, &.{ .core = core, .element = element });
    const applicable = try styles.styleOne(core, entries, conditional, now, is_look_short, &slot.declared, &up, &slot.styled);
    if (extended and endsCascade(styles.rules.features)) {
        @branchHint(.unlikely);
        if (styles.rules.features.contains(.replaced)) {
            slot.is_replaced = try styles.replaceContent(core, &up, entries, applicable, declared, slot);
        } else try styles.endCascade(core, applicable, &slot.declared, &up, &slot.styled, .view);
    }
    if (up.failure) |err| return err;
    if (picture) |shown| if (!styles.rules.features.contains(.replaced) or !slot.is_replaced) {
        try styles.readyPicture(core, &up, applicable, &slot.styled.computed, declared, shown, contained.contain.size);
    };
    slot.pointer = .of(&slot.declared, &slot.styled.computed);
    slot.current_color = currentOf(&styles.rules, &slot.styled.computed, &up);
    slot.applicable.clearRetainingCapacity();
    try slot.applicable.appendSlice(gpa, applicable);
    if (is_shareable) {
        slot.entries.clearRetainingCapacity();
        try slot.entries.appendSlice(gpa, entries);
        slot.customs = customs;
        slot.layout = declared.layout;
        slot.paint = declared.paint;
        slot.attached = attached;
        slot.now = now;
        slot.is_look_short = is_look_short;
        slot.parent = parent;
        slot.hash = hash;
        slot.generation = sharing.generation;
        if (extended and styles.rules.features.contains(.value_motions)) styles.shareValues(core, entries, element, slot);
    }
    return slot;
}

/// Notes in `slot`, which holds the style of `element`, matched by `entries`,
/// whether a transition may move a value of a sibling that takes it, and keeps it
/// from them where one moves the element's. Out of line, as few sheets move one.
noinline fn shareValues(styles: *const Styles, core: *const Core, entries: []const u32, element: tree.Element, slot: *Sharing.Shared) void {
    slot.values = .none;
    const stepping = styles.motions.steppingBy(&styles.rules, entries);
    if (!stepping.values) return;
    const kept = styles.custom_motions.values.getPtr(core.views.items(.tape)[element.view].nodes.items(.key)[element.node]);
    slot.values = if (kept != null) .changing else .resting;
    if (stepping.starts) slot.values = slot.values.starting();
    if (kept) |moving| if (moving.isMoving()) {
        slot.generation = Sharing.Shared.never;
    };
}

/// What an element of a tape is made of: an element that a body declares, a
/// generated box, or a box that shows a picture inside one.
const Made = union(enum) { element, box: Tape.Generated, picture };

/// What the element at `node` of `nodes` is, in a sheet that generates boxes.
fn madeOf(styles: *const Styles, nodes: std.MultiArrayList(Tape.Element).Slice, node: u32) Made {
    if (Tape.generatedOf(nodes, node)) |which| return .{ .box = which };
    return if (styles.rules.index.generated.holds_pictures and tree.isInGenerated(nodes, node)) .picture else .element;
}

/// What the sheet gives a box that `::before`, `::after` or `::marker`
/// generates.
const GeneratedStyle = struct {
    /// The slot of `styles.sharing` that holds its style, until the next
    /// call.
    shared: *Sharing.Shared,
    /// What its `content` computes to.
    content: Generated.Content,
    /// What it shows that the walk over counters writes.
    use: Counters.Use = .none,
};

/// Writes to the lone slot of `styles.sharing` what the sheet gives the box
/// `element`, which `::before` or `::after` generates for `parent`, whose
/// rules are `entries`. The rules whose states hold on `parent` apply
/// (css-pseudo-4 §3), and where `content` makes no box its `display` is
/// `none` (css-content-3 §2). The box follows every state its rules read.
fn styleGenerated(
    styles: *Styles,
    core: *Core,
    element: tree.Element,
    which: Tape.Generated,
    parent: u32,
    outer: inherit.Group,
    entries: []const u32,
    customs: Customs.Map,
    declared: *const Saved,
    attached: style.Inherited,
    extent: Measured.Extent,
) Allocator.Error!GeneratedStyle {
    styles.stats.elements += 1;
    const gpa = core.gpa;
    const index = &styles.rules.index;
    const slot = styles.sharing.alone();
    slot.generation = Sharing.Shared.never;
    slot.declared = try declared.style(styles.rare.allocator());
    try attach(&slot.declared, styles.rare.allocator(), attached);
    const conditional = conditionalOf(index, entries);
    const origin = if (which == .marker) Tape.originOf(core.views.items(.tape)[element.view].nodes.slice(), element.node) else parent;
    const now: Input.States = if (conditional.count() == 0) .empty else styles.matched.input.of(.{ .view = element.view, .node = origin });
    slot.applicable.clearRetainingCapacity();
    for (entries) |entry| {
        if (index.entries[entry].requires.subsetOf(now)) try slot.applicable.append(gpa, entry);
    }
    var up: Parent = .init(styles, core, element, core.groups.get(outer), customs);
    try cascade(&styles.rules, slot.applicable.items, &slot.declared, &up, &slot.styled.computed);
    slot.styled.looks = null;
    slot.styled.follows = conditional;
    if (endsGenerated(styles.rules.features)) try styles.endCascade(core, slot.applicable.items, &slot.declared, &up, &slot.styled, extent);
    if (up.failure) |err| return err;
    const owner: Rules.Subject = .{ .core = core, .element = .{ .view = element.view, .node = origin } };
    var made: GeneratedStyle = .{ .shared = slot, .content = .none };
    if (index.generated.holds_pictures) styles.shown_pictures = .none;
    if (which == .marker) {
        made = try styles.styleMarker(core, element, parent, slot, customs, &owner, up.around.spacing);
    } else {
        made.content = styles.generated.contentOf(&styles.rules, slot.applicable.items, &owner);
        if (made.content == .substituted) made.content = try styles.computeContent(core, element, customs, made.content.substituted);
        if (made.content == .inherited) made.content = try styles.inheritContent(core, owner.element);
    }
    switch (made.content) {
        .none, .normal => if (made.use == .none) {
            slot.styled.computed.display = .none;
        },
        .text => {},
        .parts => |range| {
            if (styles.generated.hasCounters(range)) made.use = .{ .parts = range };
            if (index.generated.holds_pictures) styles.shown_pictures = .{ .parts = range };
        },
        .inherited, .substituted => unreachable,
    }
    slot.pointer = .of(&slot.declared, &slot.styled.computed);
    slot.current_color = currentOf(&styles.rules, &slot.styled.computed, &up);
    return made;
}

/// Writes to the lone slot of `styles.sharing` the style of the box `element`
/// inside a generated box that shows `styles.shown_pictures`: that of the line
/// of its pictures, or one of them. It declared `declared`, and `outer_align`
/// is the alignment around it. Out of line, as few sheets put a picture into
/// content.
noinline fn stylePicture(styles: *Styles, core: *Core, element: tree.Element, declared: *const Saved, outer_align: inline_layout.TextAlign) Allocator.Error!*Sharing.Shared {
    const slot = styles.sharing.alone();
    slot.generation = Sharing.Shared.never;
    slot.declared = try declared.style(styles.rare.allocator());
    var look: Style.MoreLayers = .{};
    styles.lookAround(core, element, &look);
    slot.styled = .{ .computed = try content_pictures.styleOf(styles, core, element, styles.shown_pictures, &slot.declared, &look) };
    if (slot.styled.computed.text_align == .start) slot.styled.computed.text_align = outer_align;
    slot.applicable.clearRetainingCapacity();
    slot.pointer = null;
    slot.current_color = .transparent;
    return slot;
}

/// What the sheet gives the marker `element` of its list item `parent`,
/// whose style `slot` holds: the `content` of its rules, or where that is
/// `normal`, what `list-style-type` gives (css-lists-3 §3.3). It inherits
/// `spacing`. An element that is no list item, or whose type is `none`, has no
/// marker. Out of line, as few sheets make a list item.
noinline fn styleMarker(styles: *Styles, core: *Core, element: tree.Element, parent: u32, slot: *Sharing.Shared, customs: Customs.Map, owner: *const Rules.Subject, spacing: style.text_spacing.Id) Allocator.Error!GeneratedStyle {
    var made: GeneratedStyle = .{ .shared = slot, .content = .none };
    if (!styles.counters.isItem(element.view, parent)) return made;
    const indents = !core.groups.spacingOf(spacing).text_indent.isZero();
    slot.styled.computed = try slot.styled.computed.ofMarker(styles.rare.allocator(), &slot.declared, styles.rules.sets.contains(.white_space_collapse), indents);
    made.content = styles.generated.winnerOf(&styles.rules, slot.applicable.items, null, owner) orelse .normal;
    if (made.content == .substituted) made.content = try styles.computeContent(core, element, customs, made.content.substituted);
    const item: tree.Element = .{ .view = element.view, .node = parent };
    if (made.content == .inherited) made.content = try styles.inheritContent(core, item);
    if (styles.generated.picturesOf(made.content) != 0) try styles.keepSpaces(&slot.styled.computed);
    const marker = try styles.counters.markerOf(styles, core, item);
    const tape = &core.views.items(.tape)[element.view];
    // The marker of an inline box is inside it (css-lists-3 §3.4).
    const is_outside = marker.position == .outside and !isInlineBox(tape, parent);
    // The text of a generated box is no paragraph, which could hold a marker.
    const is_nested = tree.isGenerated(tape.nodes.slice(), parent);
    if (is_nested and !is_outside) return .{ .shared = slot, .content = .none };
    if (made.content == .normal) {
        const drawn = if (is_nested) null else try styles.markerPicture(core, element, marker.image);
        if (drawn) |picture| {
            made.content = .{ .text = .empty };
            styles.shown_pictures = .{ .marker = picture };
        } else {
            if (marker.marker == .style and marker.marker.style == .none) return .{ .shared = slot, .content = .none };
            made.use = .{ .marker = marker.marker };
        }
    }
    slot.styled.computed.display = if (is_outside) .inline_block else .@"inline";
    // The marker of an item that is no paragraph, which follows no anchor,
    // has no line to hang from: it leaves the flow, and layout stands it
    // before the item's content box where its static position would be.
    if (is_outside and (is_nested or element.node != parent + 2)) {
        const computed = &slot.styled.computed;
        // A box out of flow is a block (css-display-3 §2.7).
        computed.display = .block;
        var placement = computed.rare(.placement).*;
        placement.position = .absolute;
        try computed.setRare(styles.rare.allocator(), .placement, placement);
    }
    return made;
}

/// Has the marker of `computed`, which holds pictures and so is a paragraph,
/// keep its spaces on one line, unless it says otherwise
/// (css-lists-3 §ua-stylesheet).
noinline fn keepSpaces(styles: *Styles, computed: *Style) Allocator.Error!void {
    const arena = styles.rare.allocator();
    const own = computed.rare(.text_wrap).*;
    if (own.white_space_collapse == null) try computed.set(arena, .white_space_collapse, .{ .white_space_collapse = .preserve });
    if (own.text_wrap_mode == null) try computed.set(arena, .text_wrap_mode, .{ .text_wrap_mode = .nowrap });
}

/// Whether the element at `node` of `tape` is an inline box, which one that
/// floats or leaves the flow is not (css-display-3 §2.7).
fn isInlineBox(tape: *const Tape, node: u32) bool {
    const record = position.rareLayoutOf(tape, node);
    return record.display == .@"inline" and record.float == .none and !inline_layout.isOutOfFlow(tape, node);
}

/// The picture that `image` gives the marker `element`, or null where it
/// gives none or is not ready, whose marker `list-style-type` gives
/// (css-lists-3 §3.2).
fn markerPicture(styles: *Styles, core: *Core, element: tree.Element, image: @import("../lists.zig").Image) Allocator.Error!?*const style.Background {
    const range = switch (image) {
        .none => return null,
        .tokens => |range| range,
    };
    const picture = styles.generated.listPicture(range) orelse return null;
    var look: Style.MoreLayers = .{};
    styles.lookAround(core, element, &look);
    return if (try content_pictures.extentOf(core, element.view, picture.image, look.image_orientation) != null) picture else null;
}

/// What `value`, the tokens of a `content` in the sheet, computes to for the
/// generated box `element`, whose custom properties are `customs`. Out of
/// line, as few sheets have a `content` that waits for them.
noinline fn computeContent(styles: *Styles, core: *const Core, element: tree.Element, customs: Customs.Map, value: Sheet.Range) Allocator.Error!Generated.Content {
    const sheet = &styles.rules.sheet;
    const tokens = try styles.computeFor(core, element, customs, sheet.tokens[value.start..value.end]);
    return styles.generated.compute(core.gpa, sheet, styles.customs.sourceOf(sheet.source), tokens);
}

/// What the `content` of `element` computes to, or where that is `inherit`,
/// that of the nearest element around it of another value. Out of line, as few
/// boxes inherit their content.
noinline fn inheritContent(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!Generated.Content {
    var at: ?tree.Element = element;
    while (at) |around| : (at = tree.parent(core, around)) {
        const now = styles.matched.input.of(around);
        var content = styles.generated.winnerOf(&styles.rules, styles.matched.rulesOf(around), now, &.{ .core = core, .element = around }) orelse return .normal;
        if (content == .substituted) content = try styles.computeContent(core, around, styles.customsOf(around), content.substituted);
        if (content != .inherited) return content;
    }
    return .normal;
}

/// The value `tokens` of a declaration that applies to `element`, with what
/// its custom properties `customs` hold in the place of each `var()` and what
/// its attributes give each `attr()`, or null when that makes it invalid at
/// computed-value time. It holds until the next substitution.
pub fn substituteFor(styles: *Styles, core: *const Core, element: tree.Element, customs: Customs.Map, tokens: []const Token) Allocator.Error!?[]const Token {
    const sheet = &styles.rules.sheet;
    var needs: Rules.Needs = .initOne(.customs);
    if (attributes.holdsAttr(tokens, sheet.source)) {
        needs.insert(.attributes);
        styles.resolver.declared = tree.declaredBy(core, tree.originating(core, element));
    }
    return styles.resolver.substitute(core.gpa, sheet, &styles.customs, customs, needs, tokens);
}

/// `substituteFor` for a value that the cascade does not compute, with what it
/// measures of `element` too.
pub fn computeFor(styles: *Styles, core: *const Core, element: tree.Element, customs: Customs.Map, tokens: []const Token) Allocator.Error!?[]const Token {
    return Measured.compute(styles, core, element, try styles.substituteFor(core, element, customs, tokens) orelse return null);
}

/// Has the element of `up`, for which the cascade `computed` its style, be the
/// one that a value measures, in a restyle of `extent`. Out of line, as few
/// sheets have such a value.
noinline fn measureAt(styles: *Styles, up: *const Parent, computed: *const Style, extent: Measured.Extent) void {
    var shown: Measured.Shown = .init(up.core, up.around, .{ .font = up.font, .size = computed.font_size, .line_height = computed.line_height });
    if (up.font != null) shown.variant = up.variant;
    styles.measured.at = .{ .element = up.element, .shown = shown, .extent = extent };
}

/// The custom properties of `element`, as its last restyle found them.
pub fn customsOf(styles: *const Styles, element: tree.Element) Customs.Map {
    return styles.views.items[element.view].customs.items[element.node];
}

/// Writes the text `content` gives into the text child of the box at
/// `node`, which `::before`, `::after` or `::marker` generates, in the room
/// that `view.rooms` keeps of it. A text that shows a
/// counter is for the walk over counters to write. Returns whether the
/// text changed.
fn writeGenerated(styles: *const Styles, gpa: Allocator, tape: *Tape, view: *View, node: u32, content: Generated.Content, has_run: bool) Allocator.Error!bool {
    const nodes = tape.nodes.slice();
    const child = node + 1;
    if (nodes.items(.end)[node] <= child or nodes.items(.kind)[child] != .text) return false;
    if (has_run) {
        for (child..nodes.items(.end)[node]) |text| {
            if (nodes.items(.kind)[text] == .text) try view.rooms.list.append(gpa, .{ .node = @intCast(text), .len = tape.texts.items[nodes.items(.payload)[text]].len });
        }
    }
    const has_pictures = styles.generated.picturesOf(content) != 0;
    const is_changed = !has_pictures and content_pictures.hasBoxes(nodes, node) and try styles.generated.writeRuns(gpa, tape, &view.rooms, node, .empty, .{}, NoCounters{}, .initial);
    var buffer: [Generated.max_room]u8 = undefined;
    const text = switch (content) {
        .none => "",
        .normal => return is_changed,
        .text => styles.generated.textOf(content).?,
        .parts => |range| text: {
            if (styles.generated.hasCounters(range)) return is_changed;
            if (has_pictures) return styles.generated.writeRuns(gpa, tape, &view.rooms, node, range, tape.declaredBy(Tape.originOf(nodes, node)), NoCounters{}, .initial);
            var w: std.Io.Writer = .fixed(&buffer);
            // A text longer than its room is cut, so a full buffer is no
            // failure.
            styles.generated.writeParts(range, tape.declaredBy(Tape.originOf(nodes, node)), NoCounters{}, .initial, &w) catch {};
            break :text w.buffered();
        },
        .inherited, .substituted => unreachable,
    };
    return try Generated.writeText(gpa, tape, &view.rooms, node, text) or is_changed;
}

/// The counters of a text that shows none, for `Generated.writeParts`.
const NoCounters = struct {
    pub fn counter(_: NoCounters, _: @import("../lists.zig").Name) i32 {
        unreachable;
    }

    pub fn counters(_: NoCounters, _: @import("../lists.zig").Name) []const i32 {
        unreachable;
    }

    pub fn quote(_: NoCounters, _: Generated.Part.Quote) []const u8 {
        unreachable;
    }
};

/// Every user action state that one of `entries` requires.
fn conditionalOf(index: *const Index, entries: []const u32) Input.States {
    var conditional: Input.States = .empty;
    for (entries) |entry| conditional = conditional.unionWith(index.entries[entry].requires);
    return conditional;
}

/// Writes to `styled` what the sheet gives an element whose rules are
/// `entries`, which require the states `conditional`, in its user action
/// states `now`: the cascade of those that apply in its states, with the
/// looks or the states that `invalidate.looks` finds for the rest. Returns
/// the entries that apply now, which hold until the next call.
fn styleOne(
    styles: *Styles,
    core: *const Core,
    entries: []const u32,
    conditional: Input.States,
    now: Input.States,
    is_look_short: bool,
    declared: *const Style,
    up: *Parent,
    styled: *state_looks.Styled,
) Allocator.Error![]const u32 {
    const index = &styles.rules.index;
    if (conditional.count() == 0) {
        styled.looks = null;
        styled.follows = .empty;
        try cascade(&styles.rules, entries, declared, up, &styled.computed);
        return entries;
    }
    const gpa = core.gpa;
    styles.applicable.clearRetainingCapacity();
    for (entries) |entry| {
        if (index.entries[entry].requires.subsetOf(now)) try styles.applicable.append(gpa, entry);
    }
    try state_looks.resolve(gpa, &styles.rules, entries, conditional, now, declared, up, is_look_short, &styles.scratch, styled);
    // A custom property that a state's rule sets reaches what no look
    // rewrites, the `var()` of the element and of what is inside it, and so
    // does a containment, a motion or a picture in place of the element, so
    // the element follows that state and a change of it restyles it.
    if (styles.rules.may_state_unlooked) {
        // A look tells a transition nothing of the syntax of its color.
        if (styles.motions.has_stated_oklab and styled.looks != null and try styles.motions.statesOklab(&styles.rules, entries, up.customs, &.{ .core = core, .element = up.element }))
            try state_looks.follow(gpa, &styles.rules, entries, conditional, now, declared, up, &styles.scratch, styled);
        for (entries) |entry| {
            const requires = index.entries[entry].requires;
            if (requires.count() != 0 and styles.rules.customsOf(entry).len != 0) styled.follows = styled.follows.unionWith(requires);
        }
        if (styles.rules.has_stated_containment) styled.follows = styled.follows.unionWith(styles.rules.containmentStatesOf(entries));
        if (styles.motions.has_stated) styled.follows = styled.follows.unionWith(styles.motions.statesOf(&styles.rules, entries));
        if (styles.rules.features.contains(.replaced)) styled.follows = styled.follows.unionWith(styles.generated.statesOf(entries, &styles.rules));
    }
    // So does a counter or a list style that a state's rule sets, which
    // changes the numbers and the markers that no look rewrites.
    if (styles.counters.is_active) styled.follows = styled.follows.unionWith(styles.counters.statesOf(&styles.rules, entries));
    return styles.applicable.items;
}

/// Whether something inside `element` takes its color from it and not from
/// its looks: a view, or a box in a sheet whose boxes may draw in it.
fn outreachesLook(styles: *const Styles, core: *const Core, element: tree.Element) bool {
    if (!styles.rules.states_ink) return hasViewInside(core, element);
    const nodes = core.views.items(.tape)[element.view].nodes.slice();
    const kinds = nodes.items(.kind)[element.node..nodes.items(.end)[element.node]];
    if (kinds[0] == .slot) return true;
    return for (kinds[1..]) |kind| switch (kind) {
        .box, .slot => break true,
        .text, .icon => {},
    } else false;
}

/// Whether a view is mounted inside `element`.
fn hasViewInside(core: *const Core, element: tree.Element) bool {
    const nodes = core.views.items(.tape)[element.view].nodes.slice();
    const kinds = nodes.items(.kind);
    for (element.node..nodes.items(.end)[element.node]) |node| {
        if (kinds[node] == .slot) return true;
    }
    return false;
}

/// The flags the target of `element` in `tape` needs so that the pointer
/// finds it and `zui.looks` hears when the states the sheet's rules read
/// change on it: `hover` for an element whose hover a rule reads, and
/// `active` for one whose `:active` a rule reads. The focus tells `zui.looks`
/// of every element it leaves or takes.
fn neededFlags(styles: *const Styles, core: *const Core, element: tree.Element) Tape.Target.Flags {
    var flags: Tape.Target.Flags = .{};
    const hover = styles.sets.anchors.get(.hover);
    if (!hover.isEmpty() and styles.sets.passes(core, hover, element)) flags.hover = true;
    const active = styles.sets.anchors.get(.active);
    if (!active.isEmpty() and styles.sets.passes(core, active, element)) flags.active = true;
    return flags;
}

/// Whether a rule of the sheet reads `:active`.
pub fn readsPress(styles: *const Styles) bool {
    return !styles.sets.anchors.get(.active).isEmpty();
}

/// Gives the target of element `node`, or a new one, the looks `looks`
/// where its body set none, the flags `needed`, and what `pointer` asks,
/// and keeps what it held before. The cascade put the box's own shape of
/// the pointer between the sheet's normal and important rules, as its other
/// fields, and a slot neither scrolls nor has a shape of its own.
fn applyTarget(gpa: Allocator, tape: *Tape, view: *View, node: u32, looks: ?state_looks.Looks, needed: Tape.Target.Flags, pointer: ?Pointer) Allocator.Error!void {
    // A restyle reaches the elements in declaration order, so a target it
    // adds most often goes after every other.
    const targets = tape.targets.items;
    const found = if (targets.len == 0 or targets[targets.len - 1].node < node) null else tape.targetOf(node);
    const original: ?Tape.Target = if (found) |i| tape.targets.items[i] else null;
    var target: Tape.Target = original orelse .{ .node = node, .flags = .{}, .hover = .{}, .active = .{}, .focus = .{}, .key_context = .none };
    if (looks) |sheet| {
        target.hover = state_looks.merge(target.hover, sheet.hover);
        target.focus = state_looks.merge(target.focus, sheet.focus);
        target.flags.hover = target.flags.hover or sheet.hover.isSet();
        target.flags.focus = target.flags.focus or sheet.focus.isSet();
        target.flags.tints = target.flags.tints or sheet.tints();
    }
    target.flags = @fromBackingInt(@backingInt(target.flags) | @backingInt(needed));
    // Few elements take a pointer from the sheet, so the rest leave their
    // payload alone and read none of the tape's columns here.
    var payload: ?struct { slot: *u32, was: u32, next: u32 } = null;
    if (pointer) |asked| {
        const nodes = tape.nodes.slice();
        if (nodes.items(.kind)[node] == .box) {
            const slot = &nodes.items(.payload)[node];
            var handle: hit.Handle = @fromBackingInt(slot.*);
            target.flags.scrolls = asked.scrolls;
            // The cascade weighed the box's own shape against the sheet's
            // rules where one sets `cursor`. Where none does, it computed
            // the default, and the box keeps its own.
            if (view.weighs_cursor or handle.cursor == .auto) handle.cursor = asked.cursor;
            target.flags.handle = handle.cursor != .auto or handle.draggable;
            payload = .{ .slot = slot, .was = slot.*, .next = @backingInt(handle) };
        }
    }
    const is_same_payload = if (payload) |changed| changed.was == changed.next else true;
    if (original) |was| {
        if (TargetLooks.areSame(&was, &target) and is_same_payload) return;
    }
    try view.targets.ensureUnusedCapacity(gpa, 1);
    if (found == null) try tape.targets.ensureUnusedCapacity(gpa, 1);
    insertInOrder(SavedTarget, &view.targets, .{ .node = node, .original = original, .payload = if (payload) |changed| changed.was else null });
    if (payload) |changed| changed.slot.* = changed.next;
    if (found) |i| {
        tape.targets.items[i] = target;
    } else {
        insertInOrder(Tape.Target, &tape.targets, target);
    }
}

/// Puts `item` into `list`, which is in the order of its nodes and has
/// room for it, where its node goes: at the end without a search when it
/// comes after every other, as it does while a restyle walks the elements
/// in declaration order.
fn insertInOrder(comptime T: type, list: *std.ArrayList(T), item: T) void {
    const items = list.items;
    if (items.len == 0 or items[items.len - 1].node < item.node) return list.appendAssumeCapacity(item);
    list.insertAssumeCapacity(std.sort.lowerBound(T, items, item.node, struct {
        fn order(node: u32, each: T) std.math.Order {
            return std.math.order(node, each.node);
        }
    }.order), item);
}

/// Puts back what the targets the sheet changed in `view` held, and keeps
/// in `targets_before` what they held under the sheet.
fn restoreTargets(styles: *Styles, comptime extended: bool, gpa: Allocator, tape: *Tape, view: *View) Allocator.Error!void {
    // Which copy of the restyle calls it, as `restyleView` says.
    _ = extended;
    try styles.targets_before.ensureTotalCapacity(gpa, view.targets.items.len);
    for (view.targets.items) |saved| {
        const i = tape.targetOf(saved.node) orelse continue;
        styles.targets_before.appendAssumeCapacity(.of(&tape.targets.items[i]));
    }
    putBackTargets(tape, view);
}

/// Puts back what the targets the sheet changed in `view` held, and the
/// payloads of their elements, and takes away those it added, in one pass
/// over the tape's targets: one at a time, a view of many elements whose
/// targets a sheet added moved the rest of the list for each.
fn putBackTargets(tape: *Tape, view: *View) void {
    if (view.targets.items.len == 0) return;
    const payloads = tape.nodes.items(.payload);
    const targets = tape.targets.items;
    var kept: usize = 0;
    var next: usize = 0;
    for (targets) |target| {
        while (next < view.targets.items.len and view.targets.items[next].node < target.node) next += 1;
        if (next < view.targets.items.len and view.targets.items[next].node == target.node) {
            const saved = view.targets.items[next];
            if (saved.payload) |payload| payloads[saved.node] = payload;
            const original = saved.original orelse continue;
            var back = original;
            // Paint wrote these since.
            back.record = target.record;
            back.alpha = target.alpha;
            targets[kept] = back;
        } else {
            targets[kept] = target;
        }
        kept += 1;
    }
    tape.targets.shrinkRetainingCapacity(kept);
    view.targets.clearRetainingCapacity();
}

/// Puts back what the target `saved` names held before the sheet changed
/// it, and the payload of its element.
fn putBackTarget(tape: *Tape, saved: SavedTarget) void {
    if (saved.payload) |payload| tape.nodes.items(.payload)[saved.node] = payload;
    const i = tape.targetOf(saved.node) orelse return;
    const now = tape.targets.items[i];
    if (saved.original) |original| {
        var back = original;
        // Paint wrote these since.
        back.record = now.record;
        back.alpha = now.alpha;
        tape.targets.items[i] = back;
    } else {
        _ = tape.targets.orderedRemove(i);
    }
}

/// Gives the targets the sheet changed in `view`, some of which it added anew,
/// what paint had written in them, and returns whether one holds other looks
/// than `targets_before` says it held, which paint then writes again.
fn settleTargets(styles: *const Styles, comptime extended: bool, tape: *Tape, view: *const View) bool {
    // Which copy of the restyle calls it, as `restyleView` says.
    _ = extended;
    const before = styles.targets_before.items;
    if (before.len != view.targets.items.len) return true;
    for (before, view.targets.items) |*was, saved| {
        if (!was.settle(&tape.targets.items[tape.targetOf(saved.node) orelse return true])) return true;
    }
    return false;
}

/// Takes the record of each of `targets`, which a restyle changed and a paint
/// draws again, until that paint: a look would rewrite the record from the
/// restyled columns, and the damage of the paint would miss where a shadow was.
fn forgetRecords(targets: []Tape.Target) void {
    for (targets) |*target| target.record = Tape.Target.no_record;
}

fn orderSavedTarget(node: u32, saved: SavedTarget) std.math.Order {
    return std.math.order(node, saved.node);
}

pub fn orderSaved(node: u32, saved: Kept) std.math.Order {
    return std.math.order(node, saved.node);
}

pub fn orderInherited(node: u32, record: Tape.Inherited) std.math.Order {
    return std.math.order(node, record.node);
}

fn orderFollower(node: u32, follower: Follower) std.math.Order {
    return std.math.order(node, follower.node);
}

fn orderElement(_: void, a: tree.Element, b: tree.Element) bool {
    if (a.view != b.view) return a.view < b.view;
    return a.node < b.node;
}

fn compareElement(element: tree.Element, other: tree.Element) std.math.Order {
    return std.math.order(element.view, other.view).differ() orelse std.math.order(element.node, other.node);
}

/// Follows a change of hover, press or focus, which `zui.looks.refresh`
/// hears of for each element with a look, so that a frame that changes no
/// state pays nothing here. Running out of memory leaves the change to a
/// restyle after a run of the root.
pub fn noteInput(styles: *Styles, core: *Core) void {
    if (styles.sets.read_states.count() == 0 and !styles.has_followers) return;
    styles.followInput(core) catch {
        styles.has_input_change = true;
        core.invalidate(Core.root);
    };
    styles.takeInMotions(core) catch core.invalidate(Core.root);
    styles.walkCounters(core) catch core.invalidate(Core.root);
}

/// Follows what the pointer and the keyboard did since it last did: matches
/// again the elements that the sets of the user action states that changed
/// reach, and restyles alone those whose rules changed and those whose
/// columns follow a state that changed, with no body, and marks their views
/// to lay out or paint. Whether the focus is visible follows how the user
/// last acted, as `Input.noteFocus` says, and not what moved it.
pub fn followInput(styles: *Styles, core: *Core) Allocator.Error!void {
    const input = &styles.matched.input;
    input.noteFocus(core);
    if (!styles.has_input_change and styles.seen.isSame(core, input)) return;
    styles.has_input_change = false;
    const gpa = core.gpa;
    try input.refresh(gpa, core);
    styles.changes.clearRetainingCapacity();
    try styles.seen.take(gpa, core, input, &styles.changes);
    if (styles.changes.items.len == 0) return;
    styles.pass +%= 1;
    styles.customs.flushLive();
    const generates = styles.makesBoxes();
    for (styles.changes.items) |change| {
        var states = change.states.iterator();
        while (states.next()) |state| {
            // A state of an element no compound that reads it can match
            // changes no match.
            if (styles.sets.readsState(state) and styles.sets.passes(core, styles.sets.anchors.get(state), change.element)) {
                try styles.sets.collect(gpa, core, .userState(state), change.element, &styles.pending);
            }
            if (styles.followsState(core, change.element, state)) try styles.stated.append(gpa, change.element);
            // A box that `::before` or `::after` generates takes the states
            // of its element.
            if (generates) for (styles.generatedBoxes(core, change.element)) |found| if (found) |box| {
                if (styles.followsState(core, box, state)) try styles.stated.append(gpa, box);
            };
        }
    }
    try styles.settle(core);
}

/// The boxes that `::before`, `::after` and `::marker` generate for
/// `element`, and the markers of the first two, where its view's tape holds
/// the body's last run.
fn generatedBoxes(styles: *const Styles, core: *const Core, element: tree.Element) [5]?tree.Element {
    var boxes: [5]?tree.Element = @splat(null);
    if (element.view >= styles.views.items.len) return boxes;
    const tape = &core.views.items(.tape)[element.view];
    if (element.node >= tape.nodes.len) return boxes;
    const nodes = tape.nodes.slice();
    const own = Tape.generatedBoxes(nodes, element.node);
    for (own, boxes[0..own.len]) |found, *box| {
        if (found) |node| box.* = .{ .view = element.view, .node = node };
    }
    for (own[0..2], boxes[own.len..]) |found, *box| {
        const node = found orelse continue;
        // Its text comes before its marker.
        if (nodes.items(.end)[node] == node + 2) continue;
        if (Tape.generatedBoxes(nodes, node)[@backingInt(Tape.Generated.marker)]) |marker| box.* = .{ .view = element.view, .node = marker };
    }
    return boxes;
}

/// Whether the columns of `element` follow `state`.
fn followsState(styles: *const Styles, core: *const Core, element: tree.Element, state: Input.State) bool {
    if (element.view >= styles.views.items.len) return false;
    const view = &styles.views.items[element.view];
    if (view.renders != core.views.items(.renders)[element.view]) return false;
    const i = std.sort.binarySearch(Follower, view.followers.items, element.node, orderFollower) orelse return false;
    return view.followers.items[i].states.contains(state);
}

/// Matches again the elements on `pending`, then restyles alone those whose
/// rules changed and those on `stated`, then the queued views, and empties
/// both lists. All match before any restyles, so that a view restyled whole
/// reads every element's new rules and its elements need no restyle alone.
fn settle(styles: *Styles, core: *Core) Allocator.Error!void {
    if (styles.pending.items.len + styles.stated.items.len != 0) try styles.settleElements(core);
    try styles.restyleQueued(core);
}

/// `settle` for `pending` and `stated`. Out of line, so that settling neither
/// saves no registers for it.
noinline fn settleElements(styles: *Styles, core: *Core) Allocator.Error!void {
    const gpa = core.gpa;
    std.mem.sort(tree.Element, styles.pending.items, {}, orderElement);
    const generates = styles.makesBoxes();
    var changed: usize = 0;
    var last: ?tree.Element = null;
    for (styles.pending.items) |element| {
        if (last != null and std.meta.eql(last.?, element)) continue;
        last = element;
        if (styles.isRestyled(element.view)) continue;
        styles.stats.rematched += 1;
        const rematched = try styles.matched.rematch(gpa, core, &styles.rules.index, element);
        if (rematched != .same) {
            styles.pending.items[changed] = element;
            changed += 1;
            if (rematched == .unmarked) try styles.unrecorded.append(gpa, element);
        }
        // The rules of the boxes generated for the element match from it.
        if (generates) for (styles.generatedBoxes(core, element)) |found| if (found) |box| {
            if (try styles.matched.rematch(gpa, core, &styles.rules.index, box) != .same) try styles.stated.append(gpa, box);
        };
    }
    for (styles.pending.items[0..changed]) |element| {
        if (!styles.isRestyled(element.view)) try styles.restyleElement(core, element);
    }
    for (styles.stated.items) |element| {
        if (!styles.isRestyled(element.view)) try styles.restyleElement(core, element);
    }
    styles.pending.clearRetainingCapacity();
    styles.stated.clearRetainingCapacity();
    styles.unrecorded.clearRetainingCapacity();
}

/// Whether this pass restyled view `row` whole.
pub fn isRestyled(styles: *const Styles, row: u32) bool {
    return row < styles.views.items.len and styles.views.items[row].pass == styles.pass;
}

/// Restyles `element` alone, as `restyleAlone` does, and then the elements
/// inside it that take from it what CSS does not inherit. One whose rules set
/// what `Rules.hands_inside` names restyles its view and those under it.
pub fn restyleElement(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!void {
    if (styles.rules.hands_inside and styles.setsInside(element)) return styles.restyleStale(core, element.view);
    try styles.restyleAlone(core, element);
    if (styles.rules.reaches_inside) try styles.reachInside(core, element);
}

/// Restyles what is inside `element`, which was restyled alone, where
/// `Rules.reaches_inside` says that it may ask for it. Out of line, as few sheets
/// do.
noinline fn reachInside(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!void {
    const turned = styles.boxless.turned;
    styles.boxless.turned = null;
    styles.rules.reaches_inside = styles.rules.hands_down;
    if (styles.custom_motions.has_new_look) {
        styles.custom_motions.has_new_look = false;
        try styles.restyleStale(core, element.view);
    }
    if (styles.rules.hands_down) try styles.handDown(core, element);
    if (turned) |one| try boxless_cascade.follow(styles, core, one);
}

/// Whether a rule of `element` sets what `Rules.hands_inside` names, in
/// whatever state the rule asks for.
noinline fn setsInside(styles: *const Styles, element: tree.Element) bool {
    for (styles.matched.rulesOf(element)) |entry| for (styles.rules.applicationsOf(entry)) |application| switch (application.property) {
        .image_rendering, .image_orientation => return true,
        .justify_items => if (styles.rules.hands_legacy) return true,
        else => {},
    };
    return false;
}

/// Restyles alone each child of `element` that takes another value from it
/// than it holds, which hands down in turn. Out of line, as few sheets name
/// `inherit` in a property that CSS does not inherit.
noinline fn handDown(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!void {
    const nodes = core.views.items(.tape)[element.view].nodes.slice();
    if (element.node >= nodes.len) return;
    if (nodes.items(.kind)[element.node] == .slot) return styles.follow(core, .{ .view = nodes.items(.payload)[element.node], .node = 0 });
    const ends = nodes.items(.end);
    var child = element.node + 1;
    while (child < ends[element.node]) : (child = ends[child]) try styles.follow(core, .{ .view = element.view, .node = child });
}

/// `handDown` for the slots of view `row`, which was restyled whole, and what
/// they hand of `zoom`, of how a picture looks and of a `display` of `none`.
noinline fn handToViews(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    if (styles.rules.has_zoom) try zooming.noteView(styles, core, row);
    if (styles.rules.hands_down) for (core.views.items(.children)[row].items) |child| try styles.follow(core, .{ .view = child, .node = 0 });
    if (styles.boxless.is_active and styles.boxless.mayTurn(&core.views.items(.tape)[row])) try boxless_cascade.endView(styles, core, row);
    if (styles.custom_motions.has_new_look) {
        styles.custom_motions.has_new_look = false;
        for (core.views.items(.children)[row].items) |child| try styles.restyleStale(core, child);
    }
}

fn follow(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!void {
    switch (try styles.takenBy(core, element)) {
        // An inherited value goes through it to a keyframe inside.
        .nothing => if (styles.rules.hands_through) try styles.handDown(core, element),
        // A value that reads `currentcolor` may look the same here and
        // another in an element inside.
        .same => if (styles.rules.hands_own_color) try styles.handDown(core, element),
        .other => try styles.restyleElement(core, element),
    }
}

/// What the rules of an element take from the element around it of the
/// properties that CSS does not inherit: no value, the values it holds, or
/// one that may be another.
const Taken = enum { nothing, same, other };

/// What the rules of `element` take from the element around it
/// (css-cascade-5 §inherit). It is nothing in a view whose body ran since
/// its restyle, since that is restyled whole next.
fn takenBy(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!Taken {
    const row = element.view;
    const node = element.node;
    if (row >= styles.views.items.len) return .nothing;
    const view = &styles.views.items[row];
    const views = core.views.slice();
    if (view.renders != views.items(.renders)[row]) return .nothing;
    const tape = &views.items(.tape)[row];
    if (node >= tape.nodes.len or view.groups.items.len != tape.nodes.len or view.customs.items.len != tape.nodes.len) return .nothing;
    switch (tape.nodes.items(.kind)[node]) {
        .text, .icon => return .nothing,
        .box, .slot => {},
    }
    _ = styles.rare.reset(.retain_capacity);
    const rules = &styles.rules;
    const parent = tape.nodes.items(.parent)[node];
    const around = if (parent == node) core.handed.items[row].group else view.groups.items[parent];
    var up: Parent = .init(styles, core, element, core.groups.get(around), view.customs.items[node]);
    up.own_color = core.groups.get(view.groups.items[node]).color;
    var held: ?Style = null;
    for (styles.matched.rulesOf(element)) |entry| for (rules.applicationsOf(entry)) |application| {
        if (!rules.takesFromParent(application)) continue;
        // What these take is known only once the element is restyled.
        if (rules.has_zoom or application.flow != .none or !rules.isInherit(application.value)) return .other;
        if (held == null) held = try .declared(up.arena, tape, node);
        const handed = inheritedByName(rules, application.property, &up);
        if (up.failure) |err| return err;
        if (!Style.eqlDeep(held.?.inheritedOf(application.property), handed)) return .other;
    };
    // So may its keyframes and its starting style.
    if (rules.motions_take) if (std.sort.binarySearch(animation.Declared, view.motions.items, node, orderMotion)) |at| if (view.motions.items[at].animation != null or view.motions.items[at].starting != null) return .other;
    return if (held == null) .nothing else .same;
}

/// Restyles `element` alone with the rules `matched` keeps, after a change
/// of its rules or of the states they read, and marks its view for what
/// that changed. An element whose group changes restyles its whole view,
/// which hands the group to what is inside it.
fn restyleAlone(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!void {
    const gpa = core.gpa;
    const row = element.view;
    const node = element.node;
    if (row >= styles.views.items.len) return;
    const view = &styles.views.items[row];
    const views = core.views.slice();
    // A view whose body ran since its restyle is restyled whole next.
    if (view.renders != views.items(.renders)[row]) return;
    const tape = &views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    if (node >= nodes.len or view.groups.items.len != nodes.len or view.customs.items.len != nodes.len) return;
    switch (nodes.items(.kind)[node]) {
        .text, .icon => return,
        .box, .slot => {},
    }
    // A picture's box takes its style from the generated box around it.
    if (styles.rules.index.generated.holds_pictures and tree.isInGenerated(nodes, node)) return;
    if (styles.rules.features.intersectWith(comptime .initMany(&.{ .firsts, .text_fit, .line_clamp })).count() != 0) {
        // The first line and the first letter of a paragraph take what the
        // blocks around it hand down, which the walk of the view finds.
        if (firsts_cascade.isStyling(styles) and try firsts_cascade.isReached(styles, core, tape, element)) return styles.restyleView(core, row);
        if (styles.mayMoveClamp(core, element)) return styles.restyleView(core, row);
    }
    styles.stats.alone += 1;
    if (styles.custom_motions.hasElements()) styles.noteLive(core, element);
    defer styles.live_readers.is_noting = false;
    try styles.restoreMotions(core, row, node);
    _ = styles.rare.reset(.retain_capacity);

    const saved_at = std.sort.binarySearch(Kept, view.saved.items, node, orderSaved);
    const found = tape.decorOf(node);
    var declared: Saved = undefined;
    if (saved_at) |i| view.saved.items[i].read(view.extras.items, &declared) else declared = .{
        .node = node,
        .layout = nodes.items(.layout)[node],
        .paint = nodes.items(.paint)[node],
        .decor = if (found) |i| tape.decors.items[i] else null,
        .records = try Style.Records.of(tape, node).kept(styles.rare.allocator()),
    };
    const record: ?Tape.Inherited = if (std.sort.binarySearch(Tape.Inherited, tape.inherited.items, node, orderInherited)) |i| tape.inherited.items[i] else null;
    const attached: style.Inherited = if (record) |own| own.declared else .{};
    const fields: style.Box.Attached = if (record) |own| own.attached else .empty;
    var declared_style = try declared.style(styles.rare.allocator());
    if (styles.rules.sets.contains(.cursor)) declared_style.cursor = hit.handleOf(tape, node).cursor;
    try attach(&declared_style, styles.rare.allocator(), attached);
    const parent = nodes.items(.parent)[node];
    const outer = if (parent == node) core.handed.items[row].group else view.groups.items[parent];
    const tracks_align = view.aligns.items.len > node;
    const outer_align = view.alignAround(tape, node);

    const opened = try styles.openOf(core, element, styles.matched.rulesOf(element));
    const entries = opened.entries;
    view.reach |= opened.reach;
    try setQueried(gpa, view, node, if (opened.isQueried()) queryHash(core, element, opened) else null);
    const outer_customs = if (parent == node) view.handed_customs else view.customs.items[parent];
    styles.steps_customs = styles.stepsCustoms(tape);
    const own_customs = if (styles.steps_customs) try styles.stepCustoms(core, element, entries, outer_customs) else outer_customs;
    // A custom property inherits, so a change of the element's reaches
    // every element inside it.
    if (own_customs != view.customs.items[node]) return styles.restyleView(core, row);
    var subject: Rules.Subject = .{ .core = core, .element = element };
    const contained: Contained = if (styles.rules.container_applications.len == 0) .{} else try styles.containedAmong(entries, &subject);
    const has_new_container = try setContainer(gpa, core, row, view, node, contained.container);
    if (has_new_container) styles.has_container_change = true;
    const contain = contained.contain;
    var styled: state_looks.Styled = undefined;
    var own = attached;
    var applicable: []const u32 = &.{};
    const generated: ?Tape.Generated = if (styles.makesBoxes()) Tape.generatedOf(nodes, node) else null;
    var content: Generated.Content = .none;
    var use: Counters.Use = .none;
    // What the body declared paints as it did, and needs no color.
    var current_color: Color = .transparent;
    if (generated) |which| {
        // The boxes inside it show the pictures of the content it has now.
        if (content_pictures.hasBoxes(nodes, node)) return styles.restyleView(core, row);
        const made = try styles.styleGenerated(core, element, which, parent, outer, entries, own_customs, &declared, attached, .element);
        styled = made.shared.styled;
        current_color = made.shared.current_color;
        applicable = made.shared.applicable.items;
        content = made.content;
        use = made.use;
        own = try ownOf(styles.rare.allocator(), core, element, outer, attached, &styled.computed);
    } else if (entries.len != 0) {
        // A picture in place of the element is laid out and painted anew.
        if (styles.rules.features.contains(.replaced) and styles.generated.mayReplace(entries, &styles.rules)) return styles.restyleView(core, row);
        const conditional = conditionalOf(&styles.rules.index, entries);
        const now: Input.States = if (conditional.count() == 0) .empty else styles.matched.input.of(element);
        var up: Parent = .init(styles, core, element, core.groups.get(outer), own_customs);
        const tracks_flow = view.flows.items.len > node;
        var asked: Own = undefined;
        if (tracks_align or tracks_flow or !fields.eql(.empty)) {
            asked = .init(fields, outer_align);
            if (tracks_flow) asked.flow = view.flowAround(tape, node).?;
            up.own = &asked;
        }
        const picture = pictureOf(&declared);
        if (picture != null) hintSize(&declared_style);
        applicable = try styles.styleOne(core, entries, conditional, now, conditional.count() != 0 and styles.outreachesLook(core, element), &declared_style, &up, &styled);
        if (endsCascade(styles.rules.features)) try styles.endCascade(core, applicable, &declared_style, &up, &styled, .element);
        if (up.failure) |err| return err;
        if (picture) |shown| try styles.readyPicture(core, &up, applicable, &styled.computed, &declared, shown, contain.size);
        current_color = currentOf(&styles.rules, &styled.computed, &up);
        own = try ownOf(styles.rare.allocator(), core, element, outer, attached, &styled.computed);
        // An alignment that changed reaches what is inside the element.
        if (tracks_align and styled.computed.text_align != view.aligns.items[node]) return styles.restyleView(core, row);
    } else {
        styled = .{ .computed = declared_style };
    }
    const has_new_markers = styles.counters.is_active and try styles.counters.noteAlone(gpa, styles, row, applicable, .{
        .node = node,
        .end = nodes.items(.end)[node],
        .is_item = styled.computed.display.isListItem(),
        .has_box = styled.computed.display != .none,
        .is_contents = styled.computed.display == .contents,
        .is_scope = contain.style and styled.computed.display != .contents,
        .use = use,
        .customs = own_customs,
    }, &subject);
    if (has_new_markers) return styles.restyleView(core, row);
    // The transitions the element's new values call for start as a body's
    // change starts them.
    if (view.flows.items.len > node) subject.flow = view.flowOf(tape, node, &styled.computed);
    var moves = try styles.motions.resolve(gpa, &styles.rules, applicable, &subject);
    if (styles.motions.waits) {
        moves.animation, moves.starting = try styles.readMoves(core, element, outer, own, own_customs, subject.flow, &styled.computed, applicable, moves.animation, moves.starting);
        if (moves.transform) |list| moves.transform = try styles.readTransform(core, element, &.init(core, core.groups.get(outer), own), own_customs, moves.transition, list);
    }
    try styles.setMotions(core, row, node, moves);
    const group = if (std.meta.eql(own, style.Inherited{})) outer else try core.groups.step(gpa, outer, own);
    if (group != view.groups.items[node]) return styles.restyleView(core, row);
    if (styles.rules.has_zoom and zooming.isNew(styles, core, element)) return styles.restyleView(core, row);
    // A text shadow inherits, so a change of the element's reaches the
    // views inside it.
    const has_new_shadows = text_shadows.isWriting(&styles.rules) and try text_shadows.noteAlone(gpa, tape, node, &styled.computed);
    if (has_new_shadows and hasViewInside(core, element)) {
        // The whole restyle finds them as it left them, so the view is marked
        // here.
        try inherit.mark(core, row, .paint);
        return styles.restyleView(core, row);
    }
    // Only a rule that sets a margin, a flex field, a containment or
    // another field of a record can change the element's records, or the
    // loss of the last such rule, and a generated box's `content`, which
    // gives it its `display`. An opacity flattens what a transform holds.
    var is_records_restyled = false;
    var has_new_records = false;
    // Whether a new visibility or transform shows as a paint alone puts it.
    var is_shown_anew = false;
    const is_unrecorded = styles.unrecorded.items.len != 0 and std.sort.binarySearch(tree.Element, styles.unrecorded.items, element, compareElement) != null;
    const is_flattened = styles.rules.sets.contains(.opacity) and tape.transformOf(node) != null;
    if (generated != null or is_unrecorded or is_flattened or styles.setsRecords(element)) {
        const current: Style.Records = .of(tape, node);
        var next_records: Style.Records = undefined;
        try styled.computed.nextRecords(&next_records, gpa, styles.rare.allocator(), &styles.rules, tape, node, &declared_style, &declared.records, &current, outer_align);
        if (contain != Tape.RareLayout.Contain.none) try Style.containRecords(&next_records, styles.rare.allocator(), tape, node, contain, &current);
        if (styles.rules.features.contains(.inline_align)) try styled.computed.alignRecords(&next_records, styles.rare.allocator(), node);
        if (view.flows.items.len > node) noteFlow(&next_records, tape, view, node, &styled.computed.layoutColumn(.gutter, declared.layout), &styled.computed);
        is_records_restyled = !next_records.eql(&declared.records);
        if (!next_records.eql(&current)) {
            // A hidden element keeps its place, so a paint alone shows it. One
            // that collapses may be a row or hold one, which gives its place up.
            const has_new_visibility = next_records.handed.visibility != current.handed.visibility;
            is_shown_anew = has_new_visibility;
            var shown = current;
            if (has_new_visibility) {
                const collapsed: @FieldType(@TypeOf(current.handed), "visibility") = .fromOptional(.collapse);
                const is_collapsing = next_records.handed.visibility == collapsed or current.handed.visibility == collapsed;
                if (!is_collapsing) shown.handed.visibility = next_records.handed.visibility;
            }
            // `pointer-events` changes nothing that a paint shows, and the
            // frame finds again what the pointer is over.
            const has_new_pointer_events = next_records.handed.pointer_events != current.handed.pointer_events;
            if (has_new_pointer_events) core.is_stale = true;
            shown.handed.pointer_events = next_records.handed.pointer_events;
            if (styles.rules.features.contains(.value_motions)) try notePath(core, row, &next_records, &current, &shown);
            has_new_records = !next_records.eql(&shown);
            if (has_new_records and styles.rules.has_transforms and styles.isMovedAlone(tape, &next_records, &shown)) {
                has_new_records = false;
                is_shown_anew = true;
            }
            // A new direction reaches what is inside the element, views
            // mounted there among them. The whole restyle takes the records
            // for what the element declared, so they are not written here.
            if (next_records.handed.direction != current.handed.direction) return styles.restyleView(core, row);
            // What is inside an element that comes or goes has a new
            // before-change style (css-transitions-2
            // §defining-before-change-style).
            if (current.isHidden() != next_records.isHidden()) {
                if (view.motions.items.len != 0) try animation.noteStyled(core, row, view.motions.items);
                if (tape.declaredTransforms().len != 0) try animation.note(&core.scene.animations, gpa, row);
                try styles.restoreMotions(core, row, null);
                if (styles.boxless.is_active) boxless_cascade.turn(styles, element);
            }
            try Style.writeRecords(tape, gpa, node, &next_records, &current);
            if ((has_new_visibility or has_new_pointer_events) and styles.hasMotions(core)) try styles.noteHanded(core, element);
        }
    }

    if (styles.rules.sets.contains(.scrollbar_color)) try scrollbar.noteStyled(core, row, node, styled.computed.rare(.scrollbars).scrollbar_color);
    if (styles.rules.features.intersectWith(comptime .initMany(&.{ .scrolling, .timelines })).count() != 0) try styles.noteScrolling(core, element, applicable, &subject, &styled.computed);
    if (has_new_shadows) try styles.noteHanded(core, element);

    var change = try putAlone(gpa, &styles.rules, tape, view, &declared, saved_at, &declared_style, found, &styled.computed, current_color, is_records_restyled);
    if (has_new_shadows or is_shown_anew) change = change.max(.paint);
    if (change != .none and styles.rules.has_pictures) try loadPictures(core, row, node);
    if (has_new_container or has_new_records) change = .layout;
    if (styles.rules.has_anchors and try styles.noteAnchors(core, element, applicable, &declared_style, outer, own_customs, fields, &styled.computed)) change = .layout;
    if (generated != null and try styles.writeGenerated(gpa, tape, view, node, content, false)) change = .layout;
    change = try styles.retarget(gpa, core, tape, view, element, styled.looks, .of(&declared_style, &styled.computed), change);
    try setFollower(gpa, view, node, styled.follows);
    if (styled.follows.count() != 0) styles.has_followers = true;
    if (styles.live_readers.is_noting and generated == null) try styles.recordLive(core, element, outer_customs, applicable);
    try inherit.mark(core, row, change);
}

/// Has a paint alone show an element of view `row` whose records differ in its
/// motion path and in nothing else, which no layout reads, and has `shown` say
/// so. Out of line, as few sheets move a path.
noinline fn notePath(core: *Core, row: u32, next: *const Style.Records, current: *const Style.Records, shown: *Style.Records) Allocator.Error!void {
    const after = next.transform orelse return;
    var moved = (current.transform orelse return).*;
    if (after.individual.offset == null or moved.individual.offset == null) return;
    moved.individual.offset = after.individual.offset;
    var besides = current.*;
    besides.transform = &moved;
    if (!next.eql(&besides)) return;
    shown.transform = after;
    try inherit.mark(core, row, .paint);
}

/// Notes how `element`, restyled alone to `computed`, scrolls and which
/// timelines it names. Out of line, as few sheets set either.
noinline fn noteScrolling(styles: *Styles, core: *Core, element: tree.Element, applicable: []const u32, subject: *const Rules.Subject, computed: *const Style) Allocator.Error!void {
    const features = styles.rules.features;
    if (features.contains(.scrolling)) try scroll.noteStyled(core, element.view, element.node, if (computed.hasRare(.scrolling)) computed.rare(.scrolling) else null);
    if (features.contains(.timelines)) try timelines.noteNamed(core, element.view, element.node, try styles.motions.timelines.namesOf(core.gpa, &styles.rules, applicable, subject));
}

/// Notes what the restyle of `element` alone, which computed `computed`, gives
/// its anchors, and returns whether that is new. Out of line, as few sheets
/// name an anchor.
noinline fn noteAnchors(styles: *Styles, core: *Core, element: tree.Element, applicable: []const u32, declared: *const Style, outer: inherit.Group, customs: Customs.Map, fields: style.Box.Attached, computed: *const Style) Allocator.Error!bool {
    const view = &styles.views.items[element.view];
    const node = element.node;
    const tape = &core.views.items(.tape)[element.view];
    var own: Own = .init(fields, view.alignAround(tape, node));
    if (view.flowAround(tape, node)) |flow| own.flow = flow;
    return anchors.noteAlone(&.{
        .styles = styles,
        .core = core,
        .element = element,
        .applicable = applicable,
        .declared = declared,
        .outer = outer,
        .customs = customs,
        .own = own,
    }, tape, computed);
}

/// Prepares the restyle of `element` alone for `LiveReaders`: forgets the
/// element's reader, which the restyle makes stale, and has the restyle of
/// an element whose custom properties move note its contextual values for
/// `recordLive`.
noinline fn noteLive(styles: *Styles, core: *const Core, element: tree.Element) void {
    const key = core.views.items(.tape)[element.view].nodes.items(.key)[element.node];
    styles.live_readers.drop(key);
    if (styles.custom_motions.hasElement(key)) styles.live_readers.startNoting(key);
}

/// Keeps a reader of `element`, whose restyle alone `noteLive` prepared
/// and found the entries `applicable` apply to it, when
/// `LiveReaders.record` finds that what reads its live values lands where
/// a frame can write it alone.
fn recordLive(styles: *Styles, core: *const Core, element: tree.Element, outer: Customs.Map, applicable: []const u32) Allocator.Error!void {
    if (styles.counters.is_active and styles.counters.readsCustoms(&styles.rules, applicable)) {
        styles.live_readers.is_noting = false;
        return;
    }
    const views = core.views.slice();
    const view = &styles.views.items[element.view];
    const tape = &views.items(.tape)[element.view];
    if (styles.steps_customs and !styles.has_own_customs) _ = try styles.gatherCustoms(core, element, outer);
    const source = styles.customs.sourceOf(styles.rules.sheet.source);
    const key = tape.nodes.items(.key)[element.node];
    // One that reads a moving property only through another of these is found
    // at that one.
    const reads_own = !styles.steps_customs or for (styles.own_customs.items) |own| {
        const tokens = own.value orelse continue;
        if (css_values.hasVar(tokens, source) and LiveReaders.namesMoving(tokens, source, &styles.custom_motions, key)) break true;
    } else false;
    try styles.live_readers.record(core.gpa, .{
        .key = key,
        .view = views.items(.key)[element.view],
        .node = element.node,
        .renders = views.items(.renders)[element.view],
        .pass = view.pass,
        .map = view.customs.items[element.node],
        .reads_own = reads_own,
    }, tape, .{ .customs = &styles.customs, .resolver = &styles.resolver, .rules = &styles.rules, .motions = &styles.custom_motions });
}

/// `animated` and `starting`, which the sheet gives `element`, read where their
/// values need what the element knows: its custom properties `customs`, the
/// font and the color that its `own` over those of the group `outer` give it,
/// its `flow`, and what the rules `entries` `computed` for it.
noinline fn readMoves(styles: *Styles, core: *Core, element: tree.Element, outer: inherit.Group, own: style.Inherited, customs: Customs.Map, flow: logical.Flow, computed: *const Style, entries: []const u32, animated: ?*const style.Animation, starting: ?*const animation.Starting) Allocator.Error!struct { ?*const style.Animation, ?*const animation.Starting } {
    if (animated == null and starting == null) return .{ null, null };
    const zoom = if (styles.rules.has_zoom) zooming.insideOf(styles, core, element) else 1;
    var up = styles.parentWith(core, element, &.init(core, core.groups.get(outer), own), customs, zoom);
    var inside = up;
    if (styles.rules.has_zoom) zooming.enter(&inside);
    const running: keyframe_words.Element = .{ .styles = styles, .up = &inside, .entries = entries, .own = computed, .zoom = zoom };
    const own_animated = if (animated) |list| try styles.own_keyframes.resolve(core.gpa, styles, &up, list, zoom, flow, &running) else null;
    const own_starting = if (starting) |values| (if (try starting_styles.isHiding(&styles.rules, entries, &inside)) null else try styles.own_keyframes.resolveStarting(core, &up, &running, values)) else null;
    if (up.failure) |err| return err;
    return .{ own_animated, own_starting };
}

/// `readTransform` for each element of view `row`, which was restyled whole.
fn readTransforms(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    for (styles.views.items[row].motions.items) |*declared| if (declared.transform) |list| {
        const element: tree.Element = .{ .view = row, .node = declared.node };
        declared.transform = try styles.readTransform(core, element, &.init(core, core.groups.get(styles.groupAt(row, declared.node).?), .{}), styles.customsOf(element), declared.transition, list);
    };
}

/// `list`, the functions of the transform that the sheet gives `element`, read
/// where they need what the element knows, which `shows` and has the custom
/// properties `customs`, or null where a motion moves what they need. `transition`
/// is that of the element.
fn readTransform(styles: *Styles, core: *Core, element: tree.Element, shows: *const Measured.Shown, customs: Customs.Map, transition: ?*const style.Transition, list: *const style.TransformList) Allocator.Error!?*const style.TransformList {
    if (!styles.motions.waiting_transforms.contains(list)) return list;
    const zoom = if (styles.rules.has_zoom) zooming.insideOf(styles, core, element) else 1;
    var up = styles.parentWith(core, element, shows, customs, zoom);
    if (!settleSize(styles, core, element, transition, &up)) return null;
    const read = try styles.own_keyframes.resolveTransform(core.gpa, styles, &up, list, zoom);
    if (up.failure) |err| return err;
    return read;
}

/// Gives `up`, the parent of `element`, the font size that its transition goes to,
/// where its `transition` moves its transform too, which goes to what that size
/// makes of it. Returns false where the size moves the transform itself, or
/// what is around the element does.
fn settleSize(styles: *const Styles, core: *const Core, element: tree.Element, transition: ?*const style.Transition, up: *Parent) bool {
    const motions = &styles.custom_motions;
    if (!motions.hasElements() and motions.sizes.count() == 0 and motions.values.count() == 0) return true;
    if (font_sizes.isCarried(core, motions, element, true, core.scene.animations.now)) return false;
    const size = motions.sizes.getPtr(core.views.items(.tape)[element.view].nodes.items(.key)[element.node]) orelse return true;
    if (size.transition == null) return true;
    up.font_size = size.end;
    return if (transition) |moves| moves.moves(.transform) else false;
}

/// The parent of `element`, whose zoom is `zoom`, as the cascade leaves it once
/// it computed what the element `shows`.
pub fn parentWith(styles: *Styles, core: *const Core, element: tree.Element, shows: *const Measured.Shown, customs: Customs.Map, zoom: f32) Parent {
    const shown = shows.around.with(shows.own);
    var up: Parent = .init(styles, core, element, shows.around, customs);
    up.font_size = shown.size;
    up.line_height = shown.line_height;
    up.own_color = shown.color;
    up.font = shown.font;
    up.variant = shows.variant;
    if (zoom != 1) {
        up.font_size.? /= zoom;
        // Below 0 it is a number.
        if (shown.line_height > 0) up.line_height.? /= zoom;
    }
    return up;
}

/// Gives element `node` of view `row` the transition and the animation
/// `moves`, or none, in the view's list of what the sheet gives, and notes
/// the element for the take-in of the motions.
fn setMotions(styles: *Styles, core: *Core, row: u32, node: u32, moves: Motions.Built) Allocator.Error!void {
    const gpa = core.gpa;
    const view = &styles.views.items[row];
    const list = &view.motions;
    const at = std.sort.lowerBound(animation.Declared, list.items, node, orderMotion);
    const was = at < list.items.len and list.items[at].node == node;
    if (styles.motions.sets_sizes) try setSizes(gpa, view, node, moves.sizes);
    if (moves.transition) |transition| try animation.keepBefore(core, row, node, transition, .alone);
    const has_new_motion = !was or list.items[at].transition != moves.transition or list.items[at].animation != moves.animation;
    if (moves.transition == null and moves.animation == null and moves.transform == null) {
        if (!was) return;
        _ = list.orderedRemove(at);
        return animation.noteElement(core, row, node, true);
    }
    const sizes: style.InterpolateSize = if (styles.motions.sets_sizes) styles.sizesOf(core, row, node) else .numeric_only;
    const declared: animation.Declared = .{ .node = node, .transition = moves.transition, .animation = moves.animation, .transform = moves.transform, .starting = moves.starting, .sizes = sizes };
    if (was) {
        list.items[at] = declared;
    } else {
        try list.insert(gpa, at, declared);
    }
    if (has_new_motion or list.items[at].isTakenIn()) try animation.noteElement(core, row, node, has_new_motion);
}

/// Notes in `view` that element `node` sets `interpolate-size` to `sizes`,
/// or sets none.
fn setSizes(gpa: Allocator, view: *View, node: u32, sizes: ?style.InterpolateSize) Allocator.Error!void {
    const set = &view.sizes;
    const at = std.sort.lowerBound(SizesSet, set.items, node, orderSizes);
    const was = at < set.items.len and set.items[at].node == node;
    if (sizes) |own| {
        if (was) set.items[at].sizes = own else try set.insert(gpa, at, .{ .node = node, .sizes = own });
    } else if (was) _ = set.orderedRemove(at);
}

fn orderMotion(node: u32, declared: animation.Declared) std.math.Order {
    return std.math.order(node, declared.node);
}

/// Puts back what the sheet gave the target of `element` and gives it `looks`
/// again. Returns `change`, what the restyle of the element changed, or a paint
/// where it changed nothing and the target holds other looks now.
fn retarget(styles: *Styles, gpa: Allocator, core: *const Core, tape: *Tape, view: *View, element: tree.Element, looks: ?state_looks.Looks, pointer: ?Pointer, change: inherit.Change) Allocator.Error!inherit.Change {
    const node = element.node;
    const held = tape.targetOf(node);
    // A paint to come writes in the target anew.
    const before: ?TargetLooks = if (change == .none) if (held) |i| .of(&tape.targets.items[i]) else null else null;
    if (std.sort.binarySearch(SavedTarget, view.targets.items, node, orderSavedTarget)) |k| {
        const saved = view.targets.orderedRemove(k);
        if (held != null) putBackTarget(tape, saved);
    }
    var needed = styles.neededFlags(core, element);
    if (styles.rules.features.contains(.pointer_events)) needed.restores = tape.pointerEventsOf(node) == .auto;
    if (looks != null or @backingInt(needed) != 0 or pointer != null) try applyTarget(gpa, tape, view, node, looks, needed, pointer);
    if (change != .none) {
        if (held != null and styles.rules.sets.contains(.shadow)) if (tape.targetOf(node)) |i| forgetRecords(tape.targets.items[i..][0..1]);
        return change;
    }
    const found = tape.targetOf(node) orelse return if (held == null) .none else .paint;
    if (before) |*was| if (was.settle(&tape.targets.items[found])) return .none;
    return .paint;
}

/// Keeps in `view` the hash of the open entries of element `node`, or
/// that it has none behind a container gate.
fn setQueried(gpa: Allocator, view: *View, node: u32, open: ?u64) Allocator.Error!void {
    const list = &view.queried;
    const at = std.sort.lowerBound(Queried, list.items, node, orderQueried);
    const is_kept = at < list.items.len and list.items[at].node == node;
    if (open) |hash| {
        if (is_kept) {
            list.items[at].open = hash;
        } else {
            try list.insert(gpa, at, .{ .node = node, .open = hash });
        }
    } else if (is_kept) {
        _ = list.orderedRemove(at);
    }
}

/// Keeps in `view` that element `node` is the query container `container`,
/// or none, and returns whether that changed.
fn setContainer(gpa: Allocator, core: *const Core, row: u32, view: *View, node: u32, container: ?query.Container) Allocator.Error!bool {
    const list = &view.containers;
    const at = std.sort.lowerBound(QueryContainer, list.items, node, orderContainer);
    const is_kept = at < list.items.len and list.items[at].node == node;
    const found = container orelse {
        if (!is_kept) return false;
        _ = list.orderedRemove(at);
        return true;
    };
    if (is_kept) {
        if (std.meta.eql(list.items[at].container, found)) return false;
        list.items[at].container = found;
        return true;
    }
    const size: ?geometry.Size = if (core.views.items(.dirty)[row].layout) null else contentSize(&core.views.items(.tape)[row], node);
    try list.insert(gpa, at, .{ .node = node, .container = found, .size = size });
    return true;
}

fn haveSameContainers(a: []const QueryContainer, b: []const QueryContainer) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!x.isSame(y)) return false;
    }
    return true;
}

/// Keeps in `view` that the columns of element `node` follow `states`, or
/// none.
fn setFollower(gpa: Allocator, view: *View, node: u32, states: Input.States) Allocator.Error!void {
    const followers = &view.followers;
    const at = std.sort.lowerBound(Follower, followers.items, node, orderFollower);
    const is_kept = at < followers.items.len and followers.items[at].node == node;
    if (states.count() == 0) {
        if (is_kept) _ = followers.orderedRemove(at);
    } else if (is_kept) {
        followers.items[at].states = states;
    } else {
        try followers.insert(gpa, at, .{ .node = node, .states = states });
    }
}

/// Whether the body of view `row` ran since a sheet last restyled it.
pub fn hasRun(styles: *const Styles, core: *const Core, row: u32) bool {
    if (row >= styles.views.items.len) return true;
    const renders = styles.views.items[row].renders orelse return true;
    return renders != core.views.items(.renders)[row];
}

/// Puts over `declared` the inherited properties an element declared
/// itself, with `Ui.styleText`, which rank as its own fields do. A font's
/// weight is the weight it declares when it declares no weight of its own.
/// A spacing goes to its rare group, written into `arena`.
pub fn attach(declared: *Style, arena: Allocator, attached: style.Inherited) Allocator.Error!void {
    declared.color = attached.color;
    declared.font_size = attached.size;
    declared.font_weight = attached.weight orelse if (attached.font) |font| font.weight else null;
    declared.line_height = attached.line_height;
    if (attached.spacing) |spacing| try attachSpacing(declared, arena, spacing);
}

/// Puts the spacing an element declared over `declared`, as its rare
/// group, written into `arena`. Out of line, as few elements declare a
/// spacing, so that `attach` stays small enough to be inlined where every
/// element runs it.
pub noinline fn attachSpacing(declared: *Style, arena: Allocator, spacing: *const style.TextSpacing) Allocator.Error!void {
    try declared.setRare(arena, .text_spacing, .of(spacing.*));
    try declared.setRare(arena, .text_wrap, .of(spacing.wrapping));
    if (spacing.emphasis) |emphasis| try declared.setRare(arena, .emphasis, .of(emphasis));
}

/// What the element `element` hands down over its parent's group `outer`:
/// the inherited properties the cascade computed for it, null where it
/// inherits, and the font it declared itself, in the family a sheet gives
/// it. A spacing it computed is written into `arena`, which outlives the
/// step of the groups that takes it.
pub fn ownOf(arena: Allocator, core: *const Core, element: tree.Element, outer: inherit.Group, attached: style.Inherited, computed: *const Style) Allocator.Error!style.Inherited {
    if (computed.text_spacing) |group| return ownWithText(arena, core, element, outer, attached, computed, group);
    return .{
        .font = attached.font,
        .weight = computed.font_weight,
        .size = computed.font_size,
        .line_height = computed.line_height,
        .color = computed.color,
    };
}

/// `ownOf` for an element whose text group is `group`: the font it declared
/// or inherits, in the family and slant a sheet gives it, and the spacing
/// it computed, written into `arena`, whose transform follows the case
/// rules of its language. Out of line, as few elements have a text group.
noinline fn ownWithText(arena: Allocator, core: *const Core, element: tree.Element, outer: inherit.Group, attached: style.Inherited, computed: *const Style, group: *const Style.Spacing) Allocator.Error!style.Inherited {
    var font = attached.font;
    if (group.font_family != null or group.font_style != null) {
        var chosen = font orelse core.groups.get(outer).font;
        if (group.font_family) |family| chosen.family = family;
        if (group.font_style) |slant| chosen.italic = slant.italic;
        font = chosen;
    }
    return .{
        .font = font,
        .weight = computed.font_weight,
        .size = computed.font_size,
        .line_height = computed.line_height,
        .color = computed.color,
        .spacing = if (group.isSpacing()) try spacingOf(arena, core, element, outer, group, computed.overflow_x, attached.spacing) else null,
    };
}

/// The spacing of the group `outer` without its `text-overflow` where
/// `clears_overflow` says, and without the importance of its mode where
/// `clears_importance` says, since CSS inherits neither, or null where
/// `outer` holds neither. Written into the arena of the rare groups. Out of
/// line, as only the extended copy of the restyle asks.
noinline fn withoutScoped(styles: *Styles, core: *const Core, outer: inherit.Group, clears_overflow: bool, clears_importance: bool) Allocator.Error!?*const style.TextSpacing {
    const spacing = core.groups.spacingOf(core.groups.get(outer).spacing);
    const has_overflow = clears_overflow and spacing.wrapping.overflow != .unset;
    const has_importance = clears_importance and spacing.wrapping.is_mode_important;
    if (!has_overflow and !has_importance) return null;
    const made = try styles.rare.allocator().create(style.TextSpacing);
    made.* = spacing;
    if (has_overflow) made.wrapping.overflow = .unset;
    if (has_importance) made.wrapping.is_mode_important = false;
    return made;
}

/// `own`, the spacing element `node` hands down over the group `outer`, or
/// null for the group's, without a clamp from outside its formatting context
/// or on a box with no lines (css-overflow-4 §max-lines). Notes in `tape` a
/// clamp that stays.
noinline fn withoutClamp(styles: *Styles, gpa: Allocator, core: *const Core, tape: *Tape, node: u32, outer: inherit.Group, own: ?*const style.TextSpacing) Allocator.Error!?*const style.TextSpacing {
    const spacing = if (own) |found| found.* else core.groups.spacingOf(core.groups.get(outer).spacing);
    if (!spacing.wrapping.isClamped()) return own;
    const is_own = own != null and spacing.wrapping.clamp_owner == text_wrap.Wrapping.ownerOf(node);
    if (if (is_own) position.holdsLines(tape, node) else !position.hasOwnLines(tape, node)) {
        try tape.noteClamp(gpa);
        return own;
    }
    const made = try styles.rare.allocator().create(style.TextSpacing);
    made.* = spacing;
    made.wrapping.clamp = .unset;
    made.wrapping.clamp_owner = 0;
    return made;
}

/// `spacing` with the mode of its wrapping marked important where an
/// important declaration among `applicable` sets `text-wrap-mode`, so that
/// the mode ranks over the own `wrap` of the texts inside it. Out of line,
/// as only a sheet with such a declaration asks.
noinline fn markImportantMode(styles: *Styles, applicable: []const u32, spacing: ?*const style.TextSpacing) Allocator.Error!?*const style.TextSpacing {
    const own = spacing orelse return null;
    if (own.wrapping.mode == .auto) return spacing;
    for (applicable) |entry| {
        for (styles.rules.applicationsOf(entry)) |application| {
            if (application.property != .text_wrap_mode or !application.is_important) continue;
            const made = try styles.rare.allocator().create(style.TextSpacing);
            made.* = own.*;
            made.wrapping.is_mode_important = true;
            return made;
        }
    }
    return spacing;
}

/// The spacing that `element`, of text group `group` and inline overflow
/// `overflow_x`, hands down over its parent's group `outer`, written into
/// `arena`, with the `text-overflow` and `line-clamp` that
/// `Style.Wrapping.scope` gives its texts, and with the hyphenation and
/// language of `declared`, its own spacing, each whole over the inherited.
fn spacingOf(arena: Allocator, core: *const Core, element: tree.Element, outer: inherit.Group, group: *const Style.Spacing, overflow_x: classes.Overflow, declared: ?*const style.TextSpacing) Allocator.Error!*const style.TextSpacing {
    const made = try arena.create(style.TextSpacing);
    made.* = group.over(core.groups.spacingOf(core.groups.get(outer).spacing));
    if (declared) |own| {
        made.hyphenation = own.hyphenation;
        made.variant.language = own.variant.language;
    }
    made.wrapping = Style.Wrapping.scope(group.text_wrap, made.wrapping, element.node, overflow_x);
    if (group.text_wrap) |own| made.overflow_strings = try own.stringsOver(arena, made.overflow_strings);
    made.text_box = group.scope(made.text_box, element.node);
    if (group.emphasis) |own| {
        const emphasis = own.over(if (made.emphasis) |inherited| inherited.* else .{});
        made.emphasis = if (std.meta.eql(emphasis, .{})) null else kept: {
            const kept = try arena.create(style.Emphasis);
            kept.* = emphasis;
            break :kept kept;
        };
    }
    if ((group.text_transform != null or declared != null) and made.text_transform.case != .none) made.text_transform.language = Style.Spacing.languageOf(core, element);
    return made;
}

/// The group that a text in `group` takes and the element its color comes from,
/// which is `source` unless `-webkit-text-fill-color` sets the color. That color
/// is the text's own, since no `color` moves it.
noinline fn filledFrom(core: *Core, group: inherit.Group, source: u32) Allocator.Error!struct { inherit.Group, u32 } {
    const emphasis = core.groups.spacingOf(core.groups.get(group).spacing).emphasis orelse return .{ group, source };
    const fill = emphasis.fill orelse return .{ group, source };
    return .{ try core.groups.step(core.gpa, group, .{ .color = fill }), Tape.own_color };
}

/// The group that text element `node` of `tape` takes in `group`, with
/// `text_align`, the alignment around it, where it stands in no paragraph,
/// whose lines hold the alignment. A text field keeps its text at the start,
/// where it puts its caret.
noinline fn alignedIn(core: *Core, tape: *const Tape, node: u32, group: inherit.Group, text_align: inline_layout.TextAlign) Allocator.Error!inherit.Group {
    if (text_align == .start) return group;
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    var around = parents[node];
    while (true) : (around = parents[around]) {
        if (isParagraph(tape, around)) return group;
        if (around == parents[around] or position.hasOwnLines(tape, around)) break;
    }
    if (core.text_fields.states.contains(nodes.items(.key)[parents[parents[node]]])) return group;
    var spacing = core.groups.spacingOf(core.groups.get(group).spacing);
    spacing.text_align = text_align;
    return core.groups.step(core.gpa, group, .{ .spacing = &spacing });
}

/// The proportions of each font other than the window's own that an
/// element's `cap`, `ch` or `lh` measured. `Window.update` measures a font
/// a restyle added before layout and restyles again, with no body.
pub const Fonts = struct {
    list: std.ArrayList(Entry) = .empty,
    /// Whether an entry waits to be measured.
    is_wanting: bool = false,
    /// How many `list` holds before `forgetFonts` drops those no element has any
    /// more.
    limit: u32 = least_limit,

    const least_limit = 256;

    /// Whether so many are measured that a font that moves may have left some.
    pub fn isFull(fonts_met: *const Fonts) bool {
        return fonts_met.list.items.len > fonts_met.limit;
    }

    pub const Entry = struct {
        font: Font,
        /// What of its variant chooses its face (`text.Variant.faceOnly`).
        variant: Variant = .none,
        /// What of its text stands upright, which its "0" and "水" measure.
        upright: vertical.Upright = .none,
        /// Null for a font the text stack could not measure.
        proportions: ?css_values.Proportions = null,
        is_measured: bool = false,
    };
};

/// The colors a sheet gives the controls inside element `node` of view
/// `row` through `caret-color` and `accent-color`, which inherit with the
/// custom properties (`Rules.isControlColor`), each null where none or
/// `auto` reaches the element.
pub const ControlColors = struct {
    caret: ?Color = null,
    accent: ?Color = null,
};

/// The `ControlColors` of element `node` of view `row`, with `current` as
/// `currentcolor`, and the system colors and `light-dark()` of the color
/// scheme the element is shown in. A control reads them when it shows
/// itself, so that neither a sheet's value nor the desktop's scheme or
/// accent runs a body.
pub fn controlColorsOf(styles: *const Styles, core: *const Core, row: u32, node: u32, current: Color) ControlColors {
    if (!styles.rules.has_control_colors or row >= styles.views.items.len) return .{};
    const maps = styles.views.items[row].customs.items;
    if (node >= maps.len) return .{};
    const properties = styles.customs.carried(maps[node]);
    const source = styles.customs.sourceOf(styles.rules.sheet.source);
    const scheme = styles.schemeIn(core, maps[node]);
    const system = system_colors.palette(scheme, core.preferences.accent_color);
    const context: css_color.Context = .{ .current = .fromColor(current), .system = &system, .scheme = scheme };
    var colors: ControlColors = .{};
    for (properties) |property| {
        const field: *?Color = if (tokenizer.eqlKeyword(property.name, "caret-color")) &colors.caret else if (tokenizer.eqlKeyword(property.name, "accent-color")) &colors.accent else continue;
        const tokens = trimmed(property.value orelse &.{});
        if (styles.customs.typedOf(tokens)) |moved| {
            field.* = switch (moved) {
                .tinted => |tint| tint.over(current),
                else => moved.color,
            };
            continue;
        }
        var reader: css_values.Reader = .{ .tokens = tokens, .source = source };
        field.* = css_color.parseColor(&reader, context);
    }
    return colors;
}

/// The used color scheme of element `node` of view `row`: light where no
/// rule gives the element or one around it a `color-scheme`.
pub fn schemeOf(styles: *const Styles, core: *const Core, row: u32, node: u32) css_color.Scheme {
    if (!styles.rules.has_color_scheme or row >= styles.views.items.len) return .light;
    const maps = styles.views.items[row].customs.items;
    return if (node < maps.len) styles.schemeIn(core, maps[node]) else .light;
}

/// The used color scheme of an element whose custom properties are `map`:
/// what its `color-scheme`, which goes with them (`Rules.isColorScheme`),
/// offers of the scheme the user prefers. Inline, since a call shows in the
/// restyle of a sheet that reads the scheme in many values.
inline fn schemeIn(styles: *const Styles, core: *const Core, map: Customs.Map) css_color.Scheme {
    const preferred: css_color.Scheme = switch (core.preferences.color_scheme) {
        .light => .light,
        .dark => .dark,
    };
    const source = styles.customs.sourceOf(styles.rules.sheet.source);
    return for (styles.customs.carried(map)) |property| {
        if (tokenizer.eqlKeyword(property.name, "color-scheme")) break color_scheme.used(property.value orelse &.{}, source, preferred);
    } else .light;
}

/// `tokens` without the whitespace at either end.
fn trimmed(tokens: []const tokenizer.Token) []const tokenizer.Token {
    var start: usize = 0;
    var end = tokens.len;
    while (start < end and tokens[start].tag == .whitespace) start += 1;
    while (end > start and tokens[end - 1].tag == .whitespace) end -= 1;
    return tokens[start..end];
}

/// What an element asks of the cascade past its rules and what it
/// declared: the properties it put over its box through `style.Box.with`,
/// which hold over a normal rule even at zui's default, and the
/// `text-align` it inherits.
pub const Own = struct {
    attached: attached_fields.Properties = .empty,
    /// Whether the element put its gap along its direction, or across it,
    /// over its box, which the cascade places once it knows the direction.
    keeps_gap: bool = false,
    keeps_line_gap: bool = false,
    text_align: inline_layout.TextAlign = .start,
    /// The flow the element inherits, which the inline sides of `float` and
    /// `clear` follow, as do the sides of the flow-relative properties where
    /// the element sets none of its own.
    flow: logical.Flow = .initial,
    /// Whether the size that `attached` holds is the one that
    /// `font_sizes.apply` found under way, over any declaration.
    shows_size: bool = false,
    /// The element's own flow, for the second pass of the cascade, which
    /// turns to it what follows the flow (`turnFlow`), or null for the first.
    flowing: ?logical.Flow = null,

    pub fn init(fields: style.Box.Attached, text_align: inline_layout.TextAlign) Own {
        if (fields.eql(.empty)) return .{ .text_align = text_align };
        return .{
            .attached = attached_fields.propertiesOf(fields),
            .keeps_gap = attached_fields.keepsGap(fields),
            .keeps_line_gap = attached_fields.keepsLineGap(fields),
            .text_align = text_align,
        };
    }

    /// Whether `finishOwn` has something to do, which most elements have not.
    fn isFinishing(own: *const Own) bool {
        return own.keeps_gap or own.keeps_line_gap or own.text_align != .start;
    }
};

/// What the parent of an element computed, which `inherit` takes: the
/// element it is declared inside, or the slot that mounts its view. The
/// root of the window has none and inherits the initial values.
pub const Parent = struct {
    core: *const Core,
    element: tree.Element,
    /// The color the element inherits, which `currentcolor` reads where it
    /// sets none.
    color: Color = Style.initial.color.?,
    style: ?Style = null,
    /// What container query units measure for the element, found once.
    found_units: ?query.Units = null,
    /// What computes the element's contextual values, or null for none.
    styles: ?*Styles = null,
    /// Where the rare groups of the styles the cascade computes for the
    /// element, and of the parent's style, go.
    arena: Allocator,
    /// What the element inherits, which `em` in `font-size` measures.
    around: style.Inherited.Resolved = .{},
    /// What the element asks of the cascade past its rules and what it
    /// declared, or null for none, as most elements ask none.
    own: ?*const Own = null,
    /// The element's custom properties.
    customs: Customs.Map = .empty,
    /// The element's font size, line height and color, once the cascade
    /// computed them, which `em`, `lh` and `currentcolor` measure.
    font_size: ?f32 = null,
    line_height: ?f32 = null,
    own_color: ?Color = null,
    /// The element's font, once the cascade computed it, where the sheet's
    /// values measure fonts (`Rules.has_font_metrics`).
    font: ?Font = null,
    /// What of its font's variant chooses its face. Undefined until `font` is
    /// known.
    variant: Variant = undefined,
    /// What of the element's text stands upright. `.none` until `font` is
    /// known.
    upright: vertical.Upright = .none,
    /// The effective zoom of the element's parent, once `zooming.enter` found
    /// it, by which what the element takes from it is divided.
    zoom: ?f32 = null,
    /// The line height it hands down, before `zooming.enter` divided it.
    /// Undefined until `zoom` is known.
    outer_line_height: f32 = undefined,
    /// The element's used color scheme, once a contextual value asked for
    /// it.
    scheme: ?css_color.Scheme = null,
    /// The first allocation that failed while a contextual value was
    /// computed, after which each one applies nothing. The caller returns
    /// it.
    failure: ?Allocator.Error = null,

    /// The parent of `element`, which inherits `around` and has the custom
    /// properties `customs`, and whose contextual values `styles` computes.
    pub fn init(styles: *Styles, core: *const Core, element: tree.Element, around: style.Inherited.Resolved, customs: Customs.Map) Parent {
        return .{ .core = core, .element = element, .color = around.color, .styles = styles, .arena = styles.rare.allocator(), .around = around, .customs = customs };
    }

    /// Notes what the cascade computed of `property` that later contextual
    /// values measure.
    fn note(parent: *Parent, property: Style.Property, computed: *const Style) void {
        switch (property) {
            .font_size => {
                parent.font_size = computed.font_size orelse parent.around.size;
                if (parent.isRoot()) if (parent.styles) |styles| {
                    styles.root_font.size = parent.font_size.?;
                };
            },
            .line_height => {
                parent.line_height = computed.line_height orelse parent.around.line_height;
                if (parent.isRoot()) if (parent.styles) |styles| {
                    styles.root_font.line_height = parent.line_height.?;
                };
            },
            .color => parent.own_color = computed.color orelse parent.around.color,
            else => {},
        }
    }

    pub fn isRoot(parent: *const Parent) bool {
        return parent.element.view == Core.root and parent.element.node == 0;
    }

    /// What the contextual value of `rules` that `value` names computes
    /// to for the element, or null when zui cannot compute it. Out of
    /// line, as few values are contextual, and the font it measures would
    /// otherwise load its constants on every value `resolve` reads.
    noinline fn contextual(parent: *Parent, rules: *const Rules, value: u32) ?Style.Value {
        const styles = parent.styles orelse return null;
        if (parent.failure != null) return null;
        const index = value & ~Rules.contextual_value;
        const context = parent.contextOf(styles, rules.contextual[index]);
        const filled = styles.resolver.filled;
        const outcome = styles.resolver.resolve(parent.core.gpa, rules, &styles.rules.corner_radii, &styles.customs, index, context, parent.around.font.weight) catch |err| {
            parent.failure = err;
            return null;
        };
        if (styles.live_readers.is_noting) {
            const built: ?Style.Value = if (styles.resolver.filled != filled) outcome.value else null;
            styles.live_readers.note(parent.core.gpa, rules, index, built) catch |err| {
                parent.failure = err;
                return null;
            };
        }
        return switch (outcome) {
            .value => |computed| computed,
            .unset => .unset,
            .skip => null,
        };
    }

    /// What the contextual value `value` measures. `em` in `font-size`
    /// is the parent's font size, and in `line-height` the element's,
    /// whose `lh` is the parent's, as css-values-4 §font-relative-lengths
    /// has it. `rem` in the root's `font-size` is the initial font size.
    /// `currentcolor` in `color` is the parent's color.
    pub fn contextOf(parent: *Parent, styles: *Styles, value: Rules.Contextual) Resolver.Context {
        if (styles.rules.has_font_metrics or value.needs.intersectWith(rare_needs).count() != 0) return parent.rareContextOf(styles, value);
        const proportions = parent.core.font_proportions;
        return parent.contextWith(styles, value.property, proportions, proportions, .light, null);
    }

    /// What `rareContextOf` finds.
    const rare_needs: Rules.Needs = .initMany(&.{ .scheme, .attributes, .container, .siblings, .font_around });

    /// `contextOf` for a value that needs the element's color scheme and
    /// the accent, its attributes, its containers or its siblings, or in a
    /// sheet that measures fonts (`Rules.has_font_metrics`), whose metrics
    /// are then of the element's own font and of the root's.
    noinline fn rareContextOf(parent: *Parent, styles: *Styles, value: Rules.Contextual) Resolver.Context {
        if (value.needs.intersectWith(placed_needs).count() != 0) return parent.placedContextOf(styles, value);
        const property = value.property;
        const window = parent.core.font_proportions;
        const own, const root = if (styles.rules.has_font_metrics) parent.measuredFonts(styles, property) else .{ window, window };
        if (!value.needs.contains(.scheme)) return parent.contextWith(styles, property, own, root, .light, null);
        return parent.contextWith(styles, property, own, root, parent.schemeOf(styles), parent.core.preferences.accent_color);
    }

    /// What `placedContextOf` finds.
    const placed_needs: Rules.Needs = .initMany(&.{ .attributes, .container, .siblings, .font_around });

    /// `rareContextOf` for a value that needs something of `placed_needs`. Out
    /// of line, so that a color which only names a scheme asks for none of it.
    noinline fn placedContextOf(parent: *Parent, styles: *Styles, value: Rules.Contextual) Resolver.Context {
        if (value.needs.contains(.attributes)) styles.resolver.declared = parent.attributed();
        if (value.needs.contains(.container)) styles.resolver.place.container = parent.units();
        if (value.needs.contains(.siblings)) styles.resolver.place.siblings = tree.positionOf(parent.core, parent.element);
        var rest = value;
        rest.needs = value.needs.differenceWith(placed_needs);
        var context = parent.rareContextOf(styles, rest);
        if (!value.needs.contains(.font_around)) return context;
        const around = parent.around;
        const proportions = if (styles.rules.has_font_metrics)
            parent.proportionsIn(styles, around.font, parent.core.groups.spacingOf(around.spacing))
        else
            parent.core.font_proportions;
        context.font = fontOf(around.size, around.line_height, proportions);
        return context;
    }

    /// The proportions of the font that `em` and its kin measure in
    /// `property`, and those of the root's font. Out of line, as few sheets
    /// measure a font.
    noinline fn measuredFonts(parent: *Parent, styles: *Styles, property: Style.Property) struct { ?css_values.Proportions, ?css_values.Proportions } {
        // `em` and `cap` in `font-size` measure the parent's font, and
        // elsewhere the element's.
        const around = parent.around;
        const groups = &parent.core.groups;
        const own = if (property == .font_size or parent.font == null)
            parent.proportionsIn(styles, around.font, groups.spacingOf(around.spacing))
        else
            parent.proportionsOf(styles, parent.font.?, parent.variant, parent.upright);
        return .{ own, parent.proportionsIn(styles, styles.root_font.font, groups.spacingOf(styles.root_font.spacing)) };
    }

    /// `contextOf` with `proportions`, those of the font that `em` and its
    /// kin measure, `root`, those of the root's font, and the scheme and the
    /// accent that a system color and `light-dark()` read.
    inline fn contextWith(parent: *const Parent, styles: *const Styles, property: Style.Property, proportions: ?css_values.Proportions, root: ?css_values.Proportions, scheme: css_color.Scheme, accent: ?Color) Resolver.Context {
        const around = parent.around;
        const size = parent.font_size orelse around.size;
        const line_height = parent.line_height orelse around.line_height;
        const font: css_values.Font = switch (property) {
            .font_size => fontOf(around.size, around.line_height, proportions),
            .line_height => font: {
                var own = fontOf(size, 0, proportions);
                own.line_height = fontOf(around.size, around.line_height, proportions).line_height;
                break :font own;
            },
            else => fontOf(size, line_height, proportions),
        };
        const root_font: css_values.Font = if (!parent.isRoot())
            fontOf(styles.root_font.size, styles.root_font.line_height, root)
        else if (property == .font_size)
            fontOf(Style.initial.font_size.?, 0, root)
        else
            font;
        const window = parent.core.scene.viewport;
        return .{
            .font = font,
            .root = root_font,
            .viewport = .init(.{ .width = window.w, .height = window.h }),
            .color = if (property == .color) around.color else parent.own_color orelse around.color,
            .customs = parent.customs,
            .scheme = scheme,
            .accent = accent,
        };
    }

    /// What the element declares, or for a generated box, the element that
    /// it is generated for (css-values-5 §attr-notation).
    fn attributed(parent: *const Parent) Tape.Declared {
        return tree.declaredBy(parent.core, tree.originating(parent.core, parent.element));
    }

    /// The element's used color scheme.
    fn schemeOf(parent: *Parent, styles: *const Styles) css_color.Scheme {
        if (parent.scheme) |known| return known;
        const scheme = styles.schemeIn(parent.core, parent.customs);
        parent.scheme = scheme;
        return scheme;
    }

    /// The proportions of `font` in a text of `spacing`.
    fn proportionsIn(parent: *Parent, styles: *Styles, font: Font, spacing: style.TextSpacing) ?css_values.Proportions {
        return parent.proportionsOf(styles, font, spacing.variant.faceOnly(), vertical.Upright.of(spacing.writing));
    }

    /// The proportions of `font` in the face `variant` chooses: the window's
    /// own for the window's font in a text with nothing upright, and for
    /// another what `styles.fonts` measured of it. A font it holds none of yet
    /// it adds for `Window.update` to measure, and measures the window's font
    /// meanwhile.
    fn proportionsOf(parent: *Parent, styles: *Styles, font: Font, variant: Variant, upright: vertical.Upright) ?css_values.Proportions {
        const window = parent.core.font_proportions;
        if (std.meta.eql(font, Font{}) and variant.isNone() and upright == .none) return window;
        for (styles.fonts.list.items) |entry| {
            if (entry.upright == upright and std.meta.eql(entry.font, font) and std.meta.eql(entry.variant, variant)) return if (entry.is_measured) entry.proportions else window;
        }
        styles.fonts.list.append(parent.core.gpa, .{ .font = font, .variant = variant, .upright = upright }) catch |err| {
            parent.failure = err;
            return window;
        };
        styles.fonts.is_wanting = true;
        return window;
    }

    fn units(parent: *Parent) query.Units {
        if (parent.found_units == null) parent.found_units = unitsOf(parent.core, parent.element);
        return parent.found_units.?;
    }

    /// What the parent computed, or the initial values for the root. A
    /// failure to allocate is kept as `failure`, and reads the initial
    /// values.
    fn get(parent: *Parent) *const Style {
        if (parent.style == null) {
            const up = tree.parent(parent.core, parent.element);
            parent.style = if (up) |at| Style.declared(parent.arena, &parent.core.views.items(.tape)[at.view], at.node) catch |err| failed: {
                parent.failure = err;
                break :failed Style.initial;
            } else Style.initial;
            if (parent.zoom) |zoom| if (zoom != 1) {
                zooming.scaleStyle(parent, &parent.style.?, 1 / zoom) catch |err| {
                    parent.failure = err;
                };
            };
        }
        return &parent.style.?;
    }
};

/// The metrics of a font of `size` and `line_height`, 0 for what its
/// metrics give, with the fallbacks of css-values-4 §font-relative-lengths
/// for what the cascade cannot know of a font. `proportions` gives what
/// the text stack measured; without them `cap` and a `normal` `lh` wait, an
/// x-height and a "0" are half an em, and a "水" is an em wide.
fn fontOf(size: f32, line_height: f32, proportions: ?css_values.Proportions) css_values.Font {
    const distance = style.line_height.of(line_height, size);
    const font = proportions orelse return .{
        .size = size,
        .x_height = size / 2,
        .zero_advance = size / 2,
        .water_advance = size,
        .line_height = if (distance > 0) distance else null,
    };
    return .{
        .size = size,
        .x_height = font.x_height * size,
        .cap_height = font.cap_height * size,
        .zero_advance = font.zero_advance * size,
        .water_advance = if (font.water_advance) |advance| advance * size else size,
        .line_height = if (distance > 0) distance else font.normalLineHeight(size),
    };
}

/// The `text-align` and the flow the slot of view `row` hands it: what the
/// element it sits in hands down, as the restyle of the view around it found
/// them.
fn handedLine(styles: *const Styles, core: *const Core, row: u32) struct { inline_layout.TextAlign, logical.Flow } {
    if (row == Core.root) return .{ .start, .initial };
    const views = core.views.slice();
    const up = views.items(.parent)[row];
    if (up >= styles.views.items.len) return .{ .start, .initial };
    const around = &styles.views.items[up];
    const slot = views.items(.slot)[row];
    return .{
        if (slot < around.aligns.items.len) around.aligns.items[slot] else .start,
        if (slot < around.flows.items.len) around.flows.items[slot] else .initial,
    };
}

/// An element whose rules set `interpolate-size`, and what they set.
const SizesSet = struct { node: u32, sizes: style.InterpolateSize };

/// The `interpolate-size` of element `node` of view `row`: what its rules
/// set, or else what the nearest element around it that sets one sets,
/// through the slots of the views around, or the initial value.
fn sizesOf(styles: *const Styles, core: *const Core, row: u32, node: u32) style.InterpolateSize {
    const views = core.views.slice();
    var view = row;
    var at = node;
    while (view < styles.views.items.len) {
        const set = styles.views.items[view].sizes.items;
        const parents = views.items(.tape)[view].nodes.items(.parent);
        while (true) {
            if (std.sort.binarySearch(SizesSet, set, at, orderSizes)) |found| return set[found].sizes;
            if (parents[at] == at) break;
            at = parents[at];
        }
        if (view == Core.root) break;
        at = views.items(.slot)[view];
        view = views.items(.parent)[view];
    }
    return .numeric_only;
}

fn orderSizes(node: u32, set: SizesSet) std.math.Order {
    return std.math.order(node, set.node);
}

/// Keeps what element `node` of `view`, whose parent is `parent`, hands
/// down of the lines: `aligned`, the alignment the cascade gave it or it
/// inherits, since only a paragraph keeps one in its tape, and its flow: the
/// direction it or a sheet declared, or else the one it inherits, and the
/// writing mode of its record. Out of line, as most views track neither.
noinline fn noteLine(view: *View, tape: *const Tape, node: u32, aligned: inline_layout.TextAlign) void {
    if (view.aligns.items.len != 0) view.aligns.items[node] = aligned;
    if (view.flows.items.len != 0) {
        const outer = view.flowAround(tape, node).?;
        view.flows.items[node] = .{
            .mode = tape.modeOf(node),
            .is_rtl = if (directionOf(tape, node)) |direction| direction == .right_to_left else outer.is_rtl,
        };
    }
}

/// Whether `slot` of `view` hands the view `child` other line values than
/// it handed it before.
fn hasNewLine(child: *const View, view: *const View, slot: u32) bool {
    const aligned: inline_layout.TextAlign = if (view.aligns.items.len != 0) view.aligns.items[slot] else .start;
    const flow: logical.Flow = if (view.flows.items.len != 0) view.flows.items[slot] else .initial;
    return child.handed_align != aligned or child.handed_flow != flow;
}

/// The alignment paragraph `node` of `tape` holds, or null for an element
/// that is no paragraph or whose lines sit at the start, which is how a
/// paragraph that sets none reads.
fn declaredAlign(tape: *const Tape, node: u32) ?inline_layout.TextAlign {
    const paragraphs = tape.declaredParagraphs();
    const at = std.sort.binarySearch(Tape.Paragraph, paragraphs, node, orderParagraph) orelse return null;
    return if (paragraphs[at].text_align == .start) null else paragraphs[at].text_align;
}

/// Whether element `node` of `tape` is a paragraph, whose lines take a
/// `text-align`.
fn isParagraph(tape: *const Tape, node: u32) bool {
    return std.sort.binarySearch(Tape.Paragraph, tape.declaredParagraphs(), node, orderParagraph) != null;
}

fn orderParagraph(node: u32, paragraph: Tape.Paragraph) std.math.Order {
    return std.math.order(node, paragraph.node);
}

/// The direction element `node` of `tape` declared or a sheet gave it, or
/// null for none.
fn directionOf(tape: *const Tape, node: u32) ?bidi.Direction {
    const at = std.sort.binarySearch(Tape.Inherited, tape.inherited.items, node, orderInherited) orelse return null;
    return tape.inherited.items[at].direction;
}

/// The custom properties the slot that mounts view `row` had at its last
/// restyle, which the view's first element inherits.
fn handedCustoms(styles: *const Styles, core: *const Core, row: u32) Customs.Map {
    if (row == Core.root) return .empty;
    const views = core.views.slice();
    const up = views.items(.parent)[row];
    if (up >= styles.views.items.len) return .empty;
    const list = styles.views.items[up].customs.items;
    const slot = views.items(.slot)[row];
    return if (slot < list.len) list[slot] else .empty;
}

/// The custom properties of `element`, where `steps_customs` says that it
/// may declare some, whose parent has `outer` and whose open entries are
/// `entries`: the declaration of the largest rank for each name among the
/// entries that apply in the element's states, over its parent's
/// (css-variables-1 §defining-variables), and in motion what
/// `followCustomMotions` shows in the place of those.
fn stepCustoms(styles: *Styles, core: *Core, element: tree.Element, entries: []const u32, outer: Customs.Map) Allocator.Error!Customs.Map {
    const target = try styles.computeCustoms(core, element, entries, outer);
    return if (styles.moves_customs) styles.stepMovingCustoms(core, element, entries, outer, target) else target;
}

/// `stepCustoms` on a sheet that moves custom properties, whose declarations
/// make `target`. Out of line, as few sheets move one.
noinline fn stepMovingCustoms(styles: *Styles, core: *Core, element: tree.Element, entries: []const u32, outer: Customs.Map, target: Customs.Map) Allocator.Error!Customs.Map {
    const comes = styles.rules.features.contains(.starting_styles) and try starting_styles.comesWithCustoms(styles, core, element, entries, target);
    if (!comes and (styles.isStill(element, target) or styles.keepsCustoms(core, element, target))) return target;
    styles.stats.looked += 1;
    // A state's rule says how the element moves only while it matches.
    const applying = if (styles.motions.has_stated) try styles.statedAmong(entries, &.{ .core = core, .element = element }) else entries;
    const map = try styles.followCustomMotions(core, element, applying, outer, target, comes);
    if (styles.rules.features.contains(.starting_styles)) try starting_styles.noteShown(styles, core, element, entries);
    return map;
}

/// `keepsCustoms` by the place of `element`, where its view has not run since its
/// last restyle and nothing moves a custom property.
fn isStill(styles: *const Styles, element: tree.Element, target: Customs.Map) bool {
    const motions = &styles.custom_motions;
    if (motions.maps_before) |maps| return motions.is_still and maps[element.node] == target;
    // `restyleAlone` reaches no element of a view that ran.
    return styles.views.items[element.view].customs.items[element.node] == target and styles.motions.custom_frames.len == 0 and !motions.hasElements();
}

/// Whether `element`, whose declarations make `target`, has the custom properties
/// that it had, moves none and declares no keyframes of one. Its transitions then
/// start nothing, and need no look.
fn keepsCustoms(styles: *Styles, core: *const Core, element: tree.Element, target: Customs.Map) bool {
    if (styles.motions.custom_frames.len != 0) return false;
    const motions = &styles.custom_motions;
    const place = styles.placeOf(core, element);
    if (motions.hasElement(place.element)) return false;
    const showed = motions.showed.getPtr(place.element) orelse {
        // Finding an element in the tape of an earlier render walks that tape,
        // which what it showed then saves the next render.
        return core.keptTape(element.view) == null and styles.mapBefore(core, element, place.element) == target;
    };
    if (showed.map != target) return false;
    showed.node = place.node;
    showed.stamp = place.stamp;
    return true;
}

/// The custom properties that the declarations of `element` make over its
/// parent's `outer`. An element whose declarations and whose parent's map
/// were met before takes the map they made, and leaves `own_customs` as it
/// was.
pub fn computeCustoms(styles: *Styles, core: *const Core, element: tree.Element, entries: []const u32, outer: Customs.Map) Allocator.Error!Customs.Map {
    const gpa = core.gpa;
    const rules = &styles.rules;
    const now = styles.matched.input.of(element);
    // What the map depends on beside the declarations keeps it from being
    // found.
    var is_findable = !styles.customs.isLive(outer);
    const key = &styles.custom_key;
    key.clearRetainingCapacity();
    for (entries) |entry| {
        if (rules.customsOf(entry).len == 0 or !rules.index.entries[entry].requires.subsetOf(now)) continue;
        if (rules.isScoped(entry)) is_findable = false;
        try key.append(gpa, entry);
    }
    styles.custom_entries = key.items.len;
    if (core.views.items(.tape)[element.view].customsOf(element.node).len != 0) {
        if (!try styles.keyDeclaredCustoms(core, element)) is_findable = false;
    }
    if (key.items.len == 0) {
        styles.own_customs.clearRetainingCapacity();
        styles.own_ranks.clearRetainingCapacity();
        styles.has_own_customs = true;
        return styles.customs.step(gpa, rules.sheet.source, outer, &.{});
    }
    if (is_findable) {
        if (styles.customs.find(outer, key.items)) |map| {
            styles.has_own_customs = false;
            return map;
        }
    }
    const reads_attributes = try styles.gatherCustoms(core, element, outer);
    const before = styles.customs.tokens.items;
    const map = try styles.customs.step(gpa, rules.sheet.source, outer, styles.own_customs.items);
    styles.customs.rebase(styles.own_customs.items, before);
    if (is_findable and !reads_attributes) try styles.customs.keep(gpa, outer, key.items, map);
    return map;
}

/// Appends to `custom_key` the custom properties that `element` declared
/// with `Ui.setCustom`, each name and value by where the customs keep it.
/// Returns whether that names all that `offerDeclaredCustoms` reads.
noinline fn keyDeclaredCustoms(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!bool {
    const gpa = core.gpa;
    const held = core.views.items(.tape)[element.view].customs.?;
    const declared = held.ofNode(element.node);
    const source = styles.rules.sheet.source;
    try styles.custom_key.append(gpa, std.math.maxInt(u32));
    if (declared.len > max_declared_customs) return false;
    styles.customs.environment = core.environment();
    for (declared) |entry| {
        const value = try styles.customs.declare(gpa, source, held.valueOf(entry)) orelse continue;
        const name = try styles.customs.declare(gpa, source, held.nameOf(entry)) orelse return false;
        try styles.custom_key.appendSlice(gpa, &.{ name.start, value.start, value.end });
    }
    return true;
}

/// Gathers in `own_customs` what `element` declares of each custom property,
/// in the rules of `custom_key` and with `Ui.setCustom`. `initial` gives
/// the guaranteed-invalid value, `inherit`, `unset` and `revert` leave the
/// parent's of `outer`, and `revert-layer` and `revert-rule` roll back to
/// the declarations below their own layer or rule. Returns whether a value
/// took an attribute of the element.
pub fn gatherCustoms(styles: *Styles, core: *const Core, element: tree.Element, outer: Customs.Map) Allocator.Error!bool {
    const rules = &styles.rules;
    const gpa = core.gpa;
    const sheet = &rules.sheet;
    const now = styles.matched.input.of(element);
    const entries = styles.custom_key.items[0..styles.custom_entries];
    styles.stats.gathered += 1;
    styles.has_own_customs = true;
    styles.own_customs.clearRetainingCapacity();
    styles.own_ranks.clearRetainingCapacity();
    styles.own_names.clearRetainingCapacity();
    for (entries) |entry| {
        const ranks = rules.ranksAt(entry, &.{ .core = core, .element = element });
        for (rules.customsOf(entry)) |custom| {
            var rank = if (custom.is_important) ranks.important else ranks.normal;
            rank.order = custom.order;
            const declaration: CustomDeclaration = .{ .value = sheet.tokens[custom.value.start..custom.value.end], .rank = rank, .rule = rules.index.entries[entry].rule };
            if (std.mem.findScalar(u32, styles.own_names.items, custom.name)) |i| {
                if (rank.isBelow(styles.own_ranks.items[i].rank)) continue;
                styles.own_customs.items[i].value = declaration.value;
                styles.own_ranks.items[i] = declaration;
            } else {
                try styles.own_names.append(gpa, custom.name);
                try styles.own_customs.append(gpa, .{ .name = sheet.tokenText(custom.name), .value = declaration.value });
                try styles.own_ranks.append(gpa, declaration);
            }
        }
    }
    try styles.offerDeclaredCustoms(core, element);
    const source = styles.customs.sourceOf(sheet.source);
    var i: usize = 0;
    while (i < styles.own_customs.items.len) {
        const own = &styles.own_customs.items[i];
        const winner = &styles.own_ranks.items[i];
        // What an element declared itself rolls back to the sheet's
        // declarations below it.
        const is_attached = winner.rank.band == .attached;
        const keyword = Customs.keywordOf(own.value.?, source) orelse {
            i += 1;
            continue;
        };
        const below: ?CustomDeclaration = switch (keyword) {
            .initial => {
                own.value = null;
                i += 1;
                continue;
            },
            // One that its `@property` keeps from inheriting takes its
            // parent's value by name.
            .inherit => {
                const held = for (styles.customs.get(outer)) |property| {
                    if (css_values.eqlCustomName(property.name, own.name)) break property.value;
                } else null;
                if (held) |value| {
                    own.value = value;
                    i += 1;
                    continue;
                }
                _ = styles.own_customs.swapRemove(i);
                _ = styles.own_ranks.swapRemove(i);
                continue;
            },
            .revert_layer => customBelow(styles, &.{ .core = core, .element = element }, entries, now, own.name, if (is_attached) Rules.Rank.attached else rules.layerStart(rules.layerOf(winner.rank)), null),
            .revert_rule => customBelow(styles, &.{ .core = core, .element = element }, entries, now, own.name, winner.rank, if (is_attached) null else winner.rule),
            else => null,
        };
        if (below) |found| {
            own.value = found.value;
            winner.* = found;
        } else {
            _ = styles.own_customs.swapRemove(i);
            _ = styles.own_ranks.swapRemove(i);
        }
    }
    if (!rules.features.contains(.attributes)) return false;
    return styles.readAttributes(core, element);
}

/// Puts what the attributes of `element` give each `attr()` in the place of
/// it in the custom properties the element declares (css-values-5
/// §attr-notation). Returns whether one holds an `attr()`.
noinline fn readAttributes(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!bool {
    const sheet = &styles.rules.sheet;
    const declared = tree.declaredBy(core, tree.originating(core, element));
    var has_attribute = false;
    for (styles.own_customs.items) |*own| {
        const value = own.value orelse continue;
        if (!attributes.holdsAttr(value, styles.customs.sourceOf(sheet.source))) continue;
        has_attribute = true;
        const before = styles.customs.tokens.items;
        const run = try attributes.substitute(core.gpa, styles.rare.allocator(), &styles.customs, sheet, declared, value);
        styles.customs.rebase(styles.own_customs.items, before);
        own.value = if (run) |found| styles.customs.tokensOf(found) else null;
    }
    return has_attribute;
}

/// Where `CustomMotions` keeps the motions of `element`, which this pass
/// reaches.
pub fn placeOf(styles: *const Styles, core: *const Core, element: tree.Element) CustomMotions.Place {
    return .{
        .element = core.views.items(.tape)[element.view].nodes.items(.key)[element.node],
        .view = core.views.items(.key)[element.view],
        .node = element.node,
        .stamp = styles.pass,
        .table = &core.scene.animations,
    };
}

/// The custom properties `element` shows, whose declarations make
/// `target` over its parent's `outer`: those its transitions and its
/// animations move at the window's clock in the place of its own
/// declarations, which then make the rest, so that a `var()` of one reads
/// the value under way. `comes` says that its transitions go from its starting
/// style.
fn followCustomMotions(styles: *Styles, core: *Core, element: tree.Element, entries: []const u32, outer: Customs.Map, target: Customs.Map, comes: bool) Allocator.Error!Customs.Map {
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    var tokens_before = styles.customs.tokens.items;
    const built = built: {
        // A declaration of motion reads the properties as declared, as no
        // animation of one may time itself (css-variables-1
        // §animation-tainted).
        const shown = &styles.views.items[element.view].customs.items[element.node];
        const before = shown.*;
        if (styles.motions.asks_element) shown.* = target;
        defer shown.* = before;
        break :built try styles.motions.resolve(gpa, &styles.rules, entries, &.{ .core = core, .element = element });
    };
    const place = styles.placeOf(core, element);
    if (built.customs.len == 0 and built.custom_animations.len == 0 and !motions.hasElement(place.element)) {
        // `CustomMotions.sweep` leaves it there.
        if (motions.is_still) _ = motions.showed.swapRemove(place.element);
        return target;
    }
    if (try boxless_cascade.isHiding(styles, core, element, entries, target, &built)) {
        motions.dropElement(gpa, &styles.customs, place.element);
        motions.shown.clearRetainingCapacity();
        return target;
    }
    const was_moving = motions.transitionsOf(place.element).len != 0;
    // The rule that changes a value may bring the first transition of it.
    if (built.customs.len != 0 and !motions.showed.contains(place.element)) {
        if (comes) {
            try motions.noteShowed(gpa, place, try starting_styles.customsBefore(styles, core, element, entries, outer, target), null);
            // Those of its own declarations again.
            _ = try styles.computeCustoms(core, element, entries, outer);
            tokens_before = styles.customs.tokens.items;
        } else if (styles.mapBefore(core, element, place.element)) |map| try motions.noteShowed(gpa, place, map, null);
    }
    const sheet_source = styles.rules.sheet.source;
    const shown = try motions.follow(gpa, &styles.customs, sheet_source, place, built.customs, built.custom_animations, outer, target, core.scene.animations.now);
    var map = target;
    if (shown.len != 0) {
        // Those that `Resolver` reads from a value that moves last for a pass.
        styles.rules.has_moved_lists = true;
        if (styles.has_own_customs) {
            // Keeping the values shown may have moved the tokens of the
            // values the body declared.
            styles.customs.rebase(styles.own_customs.items, tokens_before);
        } else _ = try styles.gatherCustoms(core, element, outer);
        for (shown) |*one| try styles.showCustom(gpa, one);
        const before = styles.customs.tokens.items;
        map = try styles.customs.step(gpa, sheet_source, outer, styles.own_customs.items);
        styles.customs.rebase(styles.own_customs.items, before);
    }
    if (built.customs.len != 0) try motions.noteShowed(gpa, place, map, if (was_moving) core.scene.animations.now else null);
    return map;
}

/// Puts the value that `shown` gives a custom property in the place of the
/// element's own of `own_customs`.
pub fn showCustom(styles: *Styles, gpa: Allocator, shown: *const CustomMotions.Shown) Allocator.Error!void {
    const value = if (shown.run) |run| styles.customs.tokensOf(run) else null;
    const at = for (styles.own_customs.items, 0..) |own, i| {
        if (css_values.eqlCustomName(own.name, shown.name)) break i;
    } else {
        try styles.own_customs.append(gpa, .{ .name = shown.name, .value = value });
        return styles.own_ranks.append(gpa, .{ .value = value orelse &.{}, .rank = Rules.Rank.attached, .rule = std.math.maxInt(u32) });
    };
    // An animation loses to an important declaration (css-cascade-5
    // §cascade-origin).
    if (shown.is_animated and styles.own_ranks.items[at].rank.band == .important) return;
    styles.own_customs.items[at].value = value;
}

/// Whether the elements of `tape` may declare custom properties.
pub fn stepsCustoms(styles: *const Styles, tape: *const Tape) bool {
    return styles.declares_customs or Tape.CustomValues.entriesOf(tape.customs).len != 0;
}

/// Keeps the maps of the elements of view `row`, which a restyle of the whole view
/// writes over, for the transitions that it starts.
fn keepMaps(styles: *Styles, core: *const Core, row: u32) Allocator.Error!void {
    const motions = &styles.custom_motions;
    const view = &styles.views.items[row];
    motions.kept_maps.clearRetainingCapacity();
    try motions.kept_maps.appendSlice(core.gpa, view.customs.items);
    motions.maps_before = motions.kept_maps.items;
    motions.is_still = view.renders == core.views.items(.renders)[row] and view.customs.items.len == core.views.items(.tape)[row].nodes.len and
        styles.motions.custom_frames.len == 0 and !motions.hasElements();
}

/// The map that `element`, whose key is `key`, had before the restyle under
/// way, or null where it made no box (css-transitions-1 §3).
fn mapBefore(styles: *const Styles, core: *const Core, element: tree.Element, key: Tape.Key) ?Customs.Map {
    // A restyle of the element alone has yet to write over its map.
    const maps = styles.custom_motions.maps_before orelse styles.views.items[element.view].customs.items;
    const kept = core.keptTape(element.view);
    const tape = kept orelse &core.views.items(.tape)[element.view];
    if (maps.len != tape.nodes.len) return null;
    const node = if (kept != null) animation.nodeOf(tape, key) orelse return null else element.node;
    return if (animation.isHidden(tape, node) or boxless_cascade.wasIn(styles, core, element)) null else maps[node];
}

/// Offers the custom properties that `element` declared with
/// `Ui.setCustom` among its own, as element-attached declarations, which
/// win over the sheet's normal declarations and lose to its important ones
/// (css-cascade-5 §style-attr). A value that is no `<declaration-value>`
/// is no declaration, as one an inline style cannot parse.
fn offerDeclaredCustoms(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!void {
    const tape = &core.views.items(.tape)[element.view];
    const declared = tape.customsOf(element.node);
    if (declared.len == 0) return;
    const gpa = core.gpa;
    const held = tape.customs.?;
    // A `media()` test in a value that is new is evaluated as it is kept.
    styles.customs.environment = core.environment();
    // Each value is read once all are kept, since keeping one may move the
    // tokens of those before it.
    var runs: [max_declared_customs]Sheet.Range = undefined;
    var names: [max_declared_customs][]const u8 = undefined;
    var count: usize = 0;
    for (declared) |entry| {
        if (count == max_declared_customs) break;
        const run = try styles.customs.declare(gpa, styles.rules.sheet.source, held.valueOf(entry)) orelse continue;
        runs[count] = run;
        names[count] = held.nameOf(entry);
        count += 1;
    }
    for (runs[0..count], names[0..count]) |run, name| {
        const declaration: CustomDeclaration = .{ .value = styles.customs.tokensOf(run), .rank = Rules.Rank.attached, .rule = std.math.maxInt(u32) };
        const at = for (styles.own_customs.items, 0..) |own, i| {
            if (css_values.eqlCustomName(own.name, name)) break i;
        } else null;
        if (at) |i| {
            if (declaration.rank.isBelow(styles.own_ranks.items[i].rank)) continue;
            styles.own_customs.items[i].value = declaration.value;
            styles.own_ranks.items[i] = declaration;
        } else {
            try styles.own_customs.append(gpa, .{ .name = name, .value = declaration.value });
            try styles.own_ranks.append(gpa, declaration);
        }
    }
}

/// The most custom properties one element declares with `Ui.setCustom`
/// that the cascade reads, past which it reads none.
const max_declared_customs = 64;

/// A declaration of a custom property, its rank, and its style rule.
const CustomDeclaration = struct { value: []const Token, rank: Rules.Rank, rule: u32 };

/// The declaration of the custom property `name` of the largest rank below
/// `ceiling` among `entries` that apply to `subject` in the states `now`,
/// leaving out those of the style rule `outside`.
fn customBelow(styles: *const Styles, subject: *const Rules.Subject, entries: []const u32, now: Input.States, name: []const u8, ceiling: Rules.Rank, outside: ?u32) ?CustomDeclaration {
    const rules = &styles.rules;
    var best: ?CustomDeclaration = null;
    for (entries) |entry| {
        const rule = rules.index.entries[entry].rule;
        if (!rules.index.entries[entry].requires.subsetOf(now) or rule == outside) continue;
        const ranks = rules.ranksAt(entry, subject);
        for (rules.customsOf(entry)) |custom| {
            if (!css_values.eqlCustomName(rules.sheet.tokenText(custom.name), name)) continue;
            var rank = if (custom.is_important) ranks.important else ranks.normal;
            rank.order = custom.order;
            if (!rank.isBelow(ceiling)) continue;
            if (best) |found| if (rank.isBelow(found.rank)) continue;
            best = .{ .value = rules.sheet.tokens[custom.value.start..custom.value.end], .rank = rank, .rule = rule };
        }
    }
    return best;
}

/// Writes `computed` into the columns and decor of the element that
/// declared `declared`, and keeps what it declared when the two differ.
/// `is_fresh` says that `declared` was read from the tape in this restyle,
/// so that the tape holds it still. `shared` holds the element's declared
/// style and its color. Returns whether the columns, the decor or the records
/// changed, and has `change` hold it: as `.layout` where layout reads what
/// changed, and in a view whose body `has_run`, which lays out in any case.
fn put(
    comptime extended: bool,
    gpa: Allocator,
    arena: Allocator,
    rules: *Rules,
    tape: *Tape,
    view: *View,
    declared: *const Saved,
    is_fresh: bool,
    shared: *Sharing.Shared,
    computed: *const Style,
    found: ?u32,
    contain: Tape.RareLayout.Contain,
    has_run: bool,
    change: *inherit.Change,
    has_new_direction: *bool,
) Allocator.Error!bool {
    const declared_style = &shared.declared;
    const node = declared.node;
    const nodes = tape.nodes.slice();
    const layout = &nodes.items(.layout)[node];
    const paint = &nodes.items(.paint)[node];
    const next_layout = computed.layoutColumn(if (extended) .gutter else .no_gutter, declared.layout);
    const next_paint = computed.paintColumn();
    // Most elements paint as the body declared, whose decor then stays where
    // it is: a copy of it costs more than the rest of the comparison.
    const own_decor: ?*const Tape.Decor = if (declared.decor) |*own| own else null;
    const has_radii = extended and computed.hasRadii(rules);
    var made: Tape.Decor = undefined;
    const next_decor = if (!has_radii and declared_style.paintsAs(computed)) own_decor else next: {
        made = try computed.nextDecor(has_radii, gpa, rules, tape, declared_style, node, declared.decor, shared.current_color) orelse break :next own_decor;
        // The body's picture goes where another stands in place of the element.
        if (extended and rules.features.contains(.replaced) and shared.is_replaced) {
            made.image = null;
            made.path = Tape.Decor.none;
        }
        break :next &made;
    };

    const decor: ?*const Tape.Decor = if (found) |index| &tape.decors.items[index] else null;
    // A fresh `declared` was read from the tape just now, so the tape holds
    // what the element declared, and what changes it restyles it.
    const held: Style.Records = if (is_fresh) undefined else .of(tape, node);
    const current: *const Style.Records = if (is_fresh) &declared.records else &held;
    // An element that declared no record and holds none gets one only from
    // what the style says, which is the same for each element that shares
    // it.
    const is_bare = declared.isBare() and (is_fresh or current.isEmpty());
    // Building and comparing the records cost each cell of the benchmark's
    // sheet about 450 instructions, the same for every cell of one style.
    // They are read where they stand, since a copy costs every element.
    var made_records: Style.Records = undefined;
    var next_records = &made_records;
    if (is_bare and shared.bare_records != null) {
        next_records = &shared.bare_records.?;
        if (next_records.flexbox) |*record| record.node = node;
    } else {
        try computed.nextRecords(next_records, gpa, arena, rules, tape, node, declared_style, &declared.records, current, view.alignAround(tape, node));
        if (is_bare) shared.bare_records = if (isNodeFree(next_records)) next_records.* else null;
    }
    const is_aligned = extended and rules.features.contains(.inline_align);
    const is_flowed = extended and view.flows.items.len != 0;
    if (contain != Tape.RareLayout.Contain.none or is_aligned or is_flowed) {
        // What is this element's own stays out of the records it shares.
        if (next_records != &made_records) {
            made_records = next_records.*;
            next_records = &made_records;
        }
        if (contain != Tape.RareLayout.Contain.none) try Style.containRecords(next_records, arena, tape, node, contain, current);
        if (is_aligned) try computed.alignRecords(next_records, arena, node);
        if (is_flowed) noteFlow(next_records, tape, view, node, &next_layout, computed);
    }
    const is_changed = !std.meta.eql(next_layout, layout.*) or !std.meta.eql(next_paint, paint.*) or !Style.eqlDecor(decor, next_decor) or !next_records.eql(current);
    const is_restyled = if (is_fresh) is_changed else !std.meta.eql(next_layout, declared.layout) or !std.meta.eql(next_paint, declared.paint) or !Style.eqlDecor(own_decor, next_decor) or !next_records.eql(&declared.records);
    if (is_restyled) try view.ensureUnusedSaved(gpa, declared);
    if (found == null and next_decor != null) try tape.decors.ensureUnusedCapacity(gpa, 1);
    if (is_restyled) view.insertSavedAssumeCapacity(view.saved.items.len, declared);
    if (!is_changed) return false;
    if (change.* != .layout) {
        const is_moved = has_run or !std.meta.eql(next_layout, layout.*) or !next_records.eql(current) or isPlacedAnew(rules, tape, paint, &next_paint, decor, next_decor);
        change.* = if (is_moved) .layout else .paint;
    }
    layout.* = next_layout;
    paint.* = next_paint;
    if (next_decor) |record| {
        if (found) |index| {
            tape.decors.items[index] = record.*;
        } else {
            // The decors stay in declaration order, which paint walks them in.
            const at = std.sort.lowerBound(Tape.Decor, tape.decors.items, node, orderDecor);
            tape.decors.insertAssumeCapacity(at, record.*);
        }
    } else if (found) |index| {
        _ = tape.decors.orderedRemove(index);
    }
    if (next_records.handed.direction != current.handed.direction) has_new_direction.* = true;
    try Style.writeRecords(tape, gpa, node, next_records, current);
    return true;
}

/// Writes `computed` into the columns and decor of one element restyled
/// alone, whose declared values `declared` holds, kept in `view.saved` at
/// `saved_at` or not kept, and keeps them there when the two differ or
/// `is_records_restyled` says its records differ from what it declared.
/// `current_color` is its color, as `currentOf` gives it. Returns what
/// changed of the columns and decor.
fn putAlone(
    gpa: Allocator,
    rules: *Rules,
    tape: *Tape,
    view: *View,
    declared: *const Saved,
    saved_at: ?usize,
    declared_style: *const Style,
    found: ?u32,
    computed: *const Style,
    current_color: Color,
    is_records_restyled: bool,
) Allocator.Error!inherit.Change {
    const node = declared.node;
    const nodes = tape.nodes.slice();
    const layout = &nodes.items(.layout)[node];
    const paint = &nodes.items(.paint)[node];
    const next_layout = computed.layoutColumn(.gutter, declared.layout);
    const next_paint = computed.paintColumn();
    const own_decor: ?*const Tape.Decor = if (declared.decor) |*own| own else null;
    const has_radii = computed.hasRadii(rules);
    var made: Tape.Decor = undefined;
    const next_decor = if (!has_radii and declared_style.paintsAs(computed)) own_decor else next: {
        made = try computed.nextDecor(has_radii, gpa, rules, tape, declared_style, node, declared.decor, current_color) orelse break :next own_decor;
        break :next &made;
    };

    const decor: ?*const Tape.Decor = if (found) |index| &tape.decors.items[index] else null;
    const is_restyled = is_records_restyled or !std.meta.eql(next_layout, declared.layout) or !std.meta.eql(next_paint, declared.paint) or !Style.eqlDecor(own_decor, next_decor);
    if (is_restyled and saved_at == null) {
        try view.ensureUnusedSaved(gpa, declared);
        view.insertSavedAssumeCapacity(std.sort.lowerBound(Kept, view.saved.items, node, orderSaved), declared);
    } else if (!is_restyled) {
        if (saved_at) |at| _ = view.saved.orderedRemove(at);
    }
    if (found == null and next_decor != null) try tape.decors.ensureUnusedCapacity(gpa, 1);
    var is_moved = !std.meta.eql(next_layout, layout.*);
    if (!is_moved and std.meta.eql(next_paint, paint.*) and Style.eqlDecor(decor, next_decor)) return .none;
    if (!is_moved) is_moved = isPlacedAnew(rules, tape, paint, &next_paint, decor, next_decor);
    layout.* = next_layout;
    paint.* = next_paint;
    if (next_decor) |record| {
        if (found) |index| {
            tape.decors.items[index] = record.*;
        } else {
            const at = std.sort.lowerBound(Tape.Decor, tape.decors.items, node, orderDecor);
            tape.decors.insertAssumeCapacity(at, record.*);
        }
    } else if (found) |index| {
        _ = tape.decors.orderedRemove(index);
    }
    return if (is_moved) .layout else .paint;
}

/// Whether an element that keeps its layout column has new values among those
/// that layout reads of the others: the width of a border, for which a padding
/// may make up in the layout column, and a filter that comes or goes.
fn isPlacedAnew(rules: *const Rules, tape: *const Tape, paint: *const Tape.Paint, next_paint: *const Tape.Paint, decor: ?*const Tape.Decor, next_decor: ?*const Tape.Decor) bool {
    if (!std.meta.eql(paint.border_widths, next_paint.border_widths)) return true;
    return rules.has_filters and isFilter(decor) != isFilter(next_decor) and tape.isPlacedByFilters();
}

/// Whether the records `next` of an element of `tape` differ from `shown`, those
/// it shows, in its transform or in how it draws one alone, which a paint puts
/// where it stands. Out of line, as few changes are of a transform.
noinline fn isMovedAlone(styles: *const Styles, tape: *const Tape, next: *const Style.Records, shown: *const Style.Records) bool {
    if (styles.isPlacedByTransforms(tape)) return false;
    var moved = shown.*;
    moved.transform = next.transform;
    return next.eql(&moved);
}

/// Whether layout may read the transforms of `tape`, or what follows it does: an
/// anchor in another view, or a timeline of what a container scrolls.
fn isPlacedByTransforms(styles: *const Styles, tape: *const Tape) bool {
    return styles.rules.has_anchors or styles.rules.features.contains(.timelines) or tape.isPlacedByTransforms();
}

/// Whether `decor` filters its element or what is behind it.
fn isFilter(decor: ?*const Tape.Decor) bool {
    return if (decor) |found| found.effect.isFilter() else false;
}

/// Asks the window's store for each picture that the layers and the mask
/// the sheet gave element `node` of view `row` name by `url()`, which
/// starts to load one the store has not, and to run the view again when one
/// arrives, as a body's own layers ask. Out of line, as few sheets name one.
noinline fn loadPictures(core: *Core, row: u32, node: u32) Allocator.Error!void {
    const tape = &core.views.items(.tape)[row];
    const found = tape.decorOf(node) orelse return;
    const effect = tape.decors.items[found].effect;
    if (effect.isFilter()) try tape.markFilter(core.gpa, effect);
    const has_outline = if (effect.outline) |outline| !outline.style.isNone() else false;
    if (has_outline) try tape.markOutline(core.gpa);
    if (effect.backgrounds.len == 0 and effect.images == null and effect.blend == .normal and effect.clip_path == null and !has_outline) return;
    const has_contour = (effect.images != null or has_outline) and Tape.paintedContourOf(tape.nodes.items(.paint), &tape.decors.items[found]) != null;
    if (has_contour or effect.blend != .normal or effect.clip_path != null or attached_layers.isAttached(effect.backgrounds)) try tape.markStepped(core.gpa);
    try layers.waitForPictures(&core.scene, core.gpa, core.io, core.wake, tape, effect, core.views.items(.key)[row]);
}

fn orderDecor(node: u32, decor: Tape.Decor) std.math.Order {
    return std.math.order(node, decor.node);
}

/// Puts back what the elements of `view` declared and takes away the
/// direction its slot handed it, and returns whether there was any.
fn restore(tape: *Tape, view: *View) bool {
    const nodes = tape.nodes.slice();
    var has_direction = view.handed_flow.is_rtl;
    view.handed_flow = .initial;
    for (view.saved.items) |*kept| {
        var saved: Saved = undefined;
        kept.read(view.extras.items, &saved);
        nodes.items(.layout)[saved.node] = saved.layout;
        nodes.items(.paint)[saved.node] = saved.paint;
        const found = tape.decorOf(saved.node);
        if (saved.decor) |decor| {
            // The sheet never removes a decor the element declared.
            tape.decors.items[found.?] = decor;
        } else if (found) |index| {
            _ = tape.decors.orderedRemove(index);
        }
        // Pointed at, not copied: a copy cleared or moved the whole of
        // `Values` for each element, and each record that grows grew it.
        const values: *const Style.Records.Values = if (kept.extra == Kept.none) &.{} else &view.extras.items[kept.extra].records;
        if (Style.Records.of(tape, saved.node).handed.direction != values.handed.direction) has_direction = true;
        Style.restoreRecords(tape, saved.node, values);
    }
    if (has_direction) text_element.assignDirections(tape);
    const had_any = has_direction or view.saved.items.len != 0;
    view.saved.clearRetainingCapacity();
    view.extras.clearRetainingCapacity();
    return had_any;
}

/// Whether entry `entry` of the index, one of the rules that match
/// `element`, applies to it now: the element is in every user action state
/// its subject requires, and the conditions of the `@media` and
/// `@container` rules around it hold, as a restyle decides. An inspector
/// asks this, and an element that inherits by name asks it of the rules of
/// those around it.
pub fn isApplying(styles: *const Styles, core: *const Core, element: tree.Element, entry: u32) bool {
    const rules = &styles.rules;
    if (rules.isStartingAlone(entry) or !rules.index.entries[entry].requires.subsetOf(styles.matched.input.of(element))) return false;
    const gate = rules.gateOf(entry);
    if (gate == query.Gates.none) return true;
    var finder: Finder(.element) = .{ .styles = styles, .core = core, .element = element };
    return rules.gates.isOpen(gate, styles.media_open, &finder);
}

/// What `element` declared itself, before the sheet restyled it, with its
/// rare groups written into `arena`. Its view's tape holds what the sheet
/// computed for an element the sheet restyled, and what it declared for
/// any other.
pub fn bodyDeclared(styles: *const Styles, core: *const Core, arena: Allocator, element: tree.Element) Allocator.Error!Style {
    const tape = &core.views.items(.tape)[element.view];
    if (element.view < styles.views.items.len) {
        const view = &styles.views.items[element.view];
        if (view.renders == core.views.items(.renders)[element.view]) {
            for (view.saved.items) |*kept| {
                if (kept.node != element.node) continue;
                var saved: Saved = undefined;
                kept.read(view.extras.items, &saved);
                var result = try saved.style(arena);
                result.cursor = hit.handleOf(tape, element.node).cursor;
                return result;
            }
        }
    }
    return Style.declared(arena, tape, element.node);
}

/// Whether the body gave `element` a `display` of `none`, which the tape does not say
/// once a rule gave it another.
pub fn declaresNoDisplay(styles: *const Styles, core: *const Core, element: tree.Element) bool {
    if (element.view < styles.views.items.len) {
        const view = &styles.views.items[element.view];
        var saved: Saved = undefined;
        if (std.sort.binarySearch(Kept, view.saved.items, element.node, orderSaved)) |at| {
            view.saved.items[at].read(view.extras.items, &saved);
            return saved.records.isHidden();
        }
        // A restyle of the whole view has yet to reach it.
        if (styles.isRestyled(element.view)) if (std.sort.binarySearch(Kept, view.last_saved.items, element.node, orderSaved)) |at| {
            view.last_saved.items[at].read(view.last_extras.items, &saved);
            return saved.records.isHidden();
        };
    }
    return core.views.items(.tape)[element.view].hasNoDisplay(element.node);
}

/// Puts back what every view the sheet restyled declared, for a window that
/// drops its sheet, and marks them for layout.
fn restoreAll(styles: *Styles, core: *Core) void {
    const views = core.views.slice();
    for (styles.views.items, 0..) |*view, row| {
        if (view.renders == null or row >= views.len) continue;
        // A view whose body ran since was declared anew and holds no style.
        if (view.renders != views.items(.renders)[row]) continue;
        const tape = &views.items(.tape)[row];
        const had_targets = view.targets.items.len != 0;
        putBackTargets(tape, view);
        if (restore(tape, view) or had_targets) inherit.markLayout(core, @intCast(row));
    }
}

/// Writes to `computed` the declarations of `rules` that match one
/// element, applied over `declared`, what it declared itself, with
/// `parent` as what its parent computed. `entries` are the entries of
/// `rules.index` that match it, in any order. `computed` and `declared`
/// are apart, so that the declared values stay readable while the
/// computed ones are written.
pub fn cascade(rules: *const Rules, entries: []const u32, declared: *const Style, parent: *Parent, computed: *Style) Allocator.Error!void {
    if (rules.has_rare_cascade) return cascadeRare(rules, entries, declared, parent, computed);
    return cascadeIn(false, rules, entries, declared, parent, computed);
}

/// `cascade` for a sheet whose cascade does more for each element
/// (`Rules.has_rare_cascade`). Out of line, as few sheets need it, so that
/// the plain cascade keeps the instructions and the registers it has.
noinline fn cascadeRare(rules: *const Rules, entries: []const u32, declared: *const Style, parent: *Parent, computed: *Style) Allocator.Error!void {
    if (rules.has_zoom) zooming.enter(parent);
    return cascadeIn(true, rules, entries, declared, parent, computed);
}

/// The body of `cascade`, compiled once for a plain sheet and once, with
/// `is_rare`, for one that holds a rule inside `@scope`, a flow-relative
/// property, a value that measures the element's font, a size that
/// `calc-size()` may write, a `zoom` or a `-webkit-box`.
inline fn cascadeIn(comptime is_rare: bool, rules: *const Rules, entries: []const u32, declared: *const Style, parent: *Parent, computed: *Style) Allocator.Error!void {
    // A rank and a value are read only where `set` holds their property, so
    // they stay undefined: a table of defaults would be filled for each
    // element, at a cost that grows with each property.
    var winners: Winners = undefined;
    winners.set = .empty;
    if (is_rare) offerScoped(rules, entries, parent, &winners) else for (entries) |entry| {
        const ranks = rules.ranks[entry];
        for (rules.applicationsOf(entry)) |application| winners.offer(application.property, ranks.of(application), application.value);
    }
    // What the element put over its box holds over every normal rule, so
    // such a rule wins nothing there.
    if (parent.own) |own| winners.dropBelowAttached(own);
    computed.* = declared.*;
    // The font size first, then the line height and `color`, since `em`,
    // `lh` and `currentcolor` in the rest read them, as the initial
    // `currentcolor` of `border-color` does.
    var order = winners.set;
    if (is_rare and rules.has_font_metrics) try resolveFont(rules, entries, &winners, &order, declared, parent, computed);
    for ([_]Style.Property{ .font_size, .line_height, .color }) |property| {
        if (order.contains(property)) {
            order.remove(property);
            if (resolve(rules, entries, &winners, property, declared, parent, parent.color)) |value| try computed.set(parent.arena, property, value);
        }
        parent.note(property, computed);
    }
    // Word by word, since std's iterator keeps a slice of the words left, at a
    // cost to each element that grows with each word.
    for (order.bits.masks, 0..) |mask, word| {
        var left = mask;
        while (left != 0) : (left &= left - 1) {
            const property: Style.Property = @fromBackingInt(@intCast(word * @bitSizeOf(@TypeOf(mask)) + @ctz(left)));
            // A part goes over its field only where it ranks above the
            // declaration that set the field whole, which came before it.
            if (property.whole()) |whole| {
                if (winners.has(whole) and !winners.ranks[@backingInt(whole)].isBelow(winners.ranks[@backingInt(property)])) continue;
            }
            const value = resolve(rules, entries, &winners, property, declared, parent, computed.color orelse parent.color) orelse continue;
            try computed.set(parent.arena, property, value);
            if (is_rare and value == .calc_size) try computed.markCalcSize(parent.arena, property);
        }
    }
    if (parent.own) |own| if (own.isFinishing()) try finishOwn(&winners, declared, parent, own, computed);
    if (is_rare and rules.has_widthless_borders) widenBorders(rules, &winners, declared, parent, computed);
    // No origin sets `border-color` in CSS, so a border that no rule and
    // not the element colors takes the initial `currentcolor`, where zui's
    // default is transparent.
    if (!winners.has(.border_color) and isLeft(declared, .border_color) and !isAttached(parent, .border_color) and !std.meta.eql(computed.border_widths, geometry.Edges{})) {
        computed.border_color = computed.color orelse parent.color;
    }
    if (is_rare and rules.hands_border_color) inheritCurrent(rules, &winners, parent, computed);
    if (is_rare and rules.hands_table) try inheritTable(rules, &winners, parent, computed);
    if (is_rare and rules.hands_inside) try inheritInside(rules, &winners, parent, computed);
    if (is_rare and rules.settles) try settleComputed(rules, entries, declared, parent, computed);
}

/// The steps of the cascade that read what the element computed, which
/// `Rules.settles` names. Out of line, as few sheets have one.
noinline fn settleComputed(rules: *const Rules, entries: []const u32, declared: *const Style, parent: *Parent, computed: *Style) Allocator.Error!void {
    if (rules.has_zoom) try zooming.apply(rules, parent, computed);
    if (rules.snaps_lines) try line_snap.snap(parent.arena, computed, rules.scale.?);
    // The cascade that turned it settled it too, and some steps read what they
    // change.
    if (rules.has_flow_relative and try turnFlow(rules, entries, declared, parent, computed)) return;
    if (rules.has_legacy_box) try computed.settleBox(parent.arena);
    if (rules.has_anchors) try anchors.settle(computed, parent.arena);
}

/// Gives an element that inherits a border whose color is `currentcolor`,
/// which computes to itself, its own color (css-color-4
/// §resolving-other-colors). Out of line, as few sheets inherit a border's
/// color.
noinline fn inheritCurrent(rules: *const Rules, winners: *const Winners, parent: *Parent, computed: *Style) void {
    const own = computed.color orelse parent.color;
    inline for (.{ "border_color", "border_top_color", "border_right_color", "border_bottom_color", "border_left_color" }) |name| {
        const property = @field(Style.Property, name);
        if (winners.has(property) and rules.isInherit(winners.values[@backingInt(property)]) and isCurrentAbove(rules, property, parent)) @field(computed, name) = own;
    }
}

/// Whether the color of a border that an element inherits from `parent` for
/// `property` is `currentcolor`.
fn isCurrentAbove(rules: *const Rules, property: Style.Property, parent: *Parent) bool {
    const styles = parent.styles orelse return false;
    // A border no rule colors is transparent until it has a width.
    const above_style = parent.get();
    const inherited = switch (above_style.inheritedOf(property)) {
        .color => |color| color,
        .side_color => |color| color orelse above_style.border_color,
        else => return false,
    };
    if (inherited.a != 0 and !std.meta.eql(inherited, parent.color)) return false;
    var above = parent.*;
    while (tree.parent(parent.core, above.element)) |up| {
        above.element = up;
        const found = winnerNow(styles, property, &above) orelse winnerNow(styles, .border_color, &above) orelse return true;
        if (!rules.isInherit(found.value)) return rules.isCurrent(found.rank, found.value);
    }
    return true;
}

/// Gives each side of the border that a rule gives a style that draws, and
/// that no rule and not the element gives a width, the initial `medium`
/// (css-backgrounds-3 §border-width), where zui's default is 0. Out of
/// line, as few sheets leave a width out.
noinline fn widenBorders(rules: *const Rules, winners: *const Winners, declared: *const Style, parent: *const Parent, computed: *Style) void {
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        const named: Style.Property = @field(Style.Property, "border_" ++ side ++ "_style");
        const part = comptime Style.borderWidthOf(named).?;
        const width = &@field(computed.border_widths, side);
        if (width.* == 0 and winners.has(named) and !@field(computed, @tagName(named)).isNone()) {
            const value = winners.largestOf(part);
            const is_initial = if (value) |at| rules.isInitial(at) else isLeftWith(declared, parent, .border_widths);
            if (is_initial) width.* = 3;
        }
    }
}

/// Resolves the properties that choose the element's face and stand its text
/// upright first, and notes its font in `parent`, for a sheet whose `cap` or `lh` measure the element's
/// font (`Rules.has_font_metrics`), which `order` then leaves out. Out of
/// line, as few sheets measure a font.
noinline fn resolveFont(rules: *const Rules, entries: []const u32, winners: *const Winners, order: *std.EnumSet(Style.Property), declared: *const Style, parent: *Parent, computed: *Style) Allocator.Error!void {
    const chooses_face = [_]Style.Property{ .font_family, .font_weight, .font_style, .font_stretch, .font_variation_settings, .font_synthesis_weight, .font_synthesis_style, .writing_mode, .text_orientation };
    for (chooses_face) |property| try resolveFirst(rules, entries, winners, order, declared, parent, computed, property);
    var font = parent.around.font;
    if (computed.font_weight) |weight| font.weight = weight;
    switch (computed.get(.font_family)) {
        .font_family => |family| if (family) |named| {
            font.family = named;
        },
        else => {},
    }
    const around = parent.core.groups.spacingOf(parent.around.spacing);
    const inherited = around.variant;
    const group: *const Style.Spacing = computed.text_spacing orelse &.{};
    parent.upright = vertical.Upright.of(.{
        .mode = group.writing_mode orelse around.writing.mode,
        .orientation = group.text_orientation orelse around.writing.orientation,
    });
    if (group.font_style) |slant| font.italic = slant.italic;
    parent.font = font;
    // `from-font` measures the face at its own size.
    parent.variant = group.variantOver(inherited).faceOnly();
    const inherited_adjust = parent.variant.size_adjust;
    parent.variant.size_adjust = .none;
    try resolveFirst(rules, entries, winners, order, declared, parent, computed, .font_size_adjust);
    const own: *const Style.Spacing = computed.text_spacing orelse &.{};
    parent.variant.size_adjust = own.font_size_adjust orelse inherited_adjust;
}

/// Resolves `property` into `computed` ahead of the rest of `order`, which
/// then leaves it out.
fn resolveFirst(rules: *const Rules, entries: []const u32, winners: *const Winners, order: *std.EnumSet(Style.Property), declared: *const Style, parent: *Parent, computed: *Style, property: Style.Property) Allocator.Error!void {
    if (!order.contains(property)) return;
    order.remove(property);
    if (resolve(rules, entries, winners, property, declared, parent, parent.color)) |value| try computed.set(parent.arena, property, value);
}

/// Cascades again an element whose flow, or whose containing block's, is not
/// the initial one, where one of `entries` follows it, with each such
/// application offered to the side it names there
/// (`Rules.Application.flowing`). The first pass computed the flow, which no
/// flow-relative property sets. Returns whether it did. Out of line, as few
/// sheets hold a flow-relative property.
noinline fn turnFlow(rules: *const Rules, entries: []const u32, declared: *const Style, parent: *Parent, computed: *Style) Allocator.Error!bool {
    const own = parent.own orelse return false;
    if (own.flowing != null) return false;
    const flow: logical.Flow = .{
        .mode = modeOf(computed) orelse own.flow.mode,
        .is_rtl = if (computed.text_direction) |direction| direction == .right_to_left else own.flow.is_rtl,
    };
    for (entries) |entry| {
        for (rules.applicationsOf(entry)) |application| {
            const is_turned = switch (application.flow) {
                .none => false,
                .direction, .axis => flow != logical.Flow.initial,
                .mode => flow.mode.isVertical(),
                .value => own.flow.is_rtl,
            };
            if (is_turned) break;
        } else continue;
        break;
    } else return false;
    var turned = own.*;
    turned.flowing = flow;
    parent.own = &turned;
    defer parent.own = own;
    try cascade(rules, entries, declared, parent, computed);
    return true;
}

/// The property and the value that `application` gives the element of
/// `parent`, turned to its flow where its pass of the cascade turns what
/// follows it.
fn flowingOf(application: Rules.Application, parent: *const Parent) struct { Style.Property, u32 } {
    const own = parent.own orelse return .{ application.property, application.value };
    const flow = own.flowing orelse return .{ application.property, application.value };
    return application.flowing(flow, own.flow);
}

/// The color of an element whose style is `computed` and whose parent is
/// `parent`, which the lines of its decoration take where their color is
/// `currentcolor`, its initial value, and a text inside that sets its own
/// does not change (css-text-decor-3 §2.3). The decoration keeps
/// `currentcolor`, so that its lines follow the color of the text they
/// cross as a transition moves it. An outline that names no color takes it
/// too (css-ui-4 §outline-color). Transparent for an element that draws
/// neither, which reads nothing more.
/// Inlined, as the restyle asks it of every element.
pub inline fn currentOf(rules: *const Rules, computed: *const Style, parent: *const Parent) Color {
    const l = computed.layers orelse return .transparent;
    const is_read = (!l.text_decoration_line.isNone() and l.text_decoration_color == null) or (l.outline_color == null and (!l.outline_style.isNone() or (rules.sets_outline_parts and !l.isOutlineInitial())));
    if (!is_read) return .transparent;
    return computed.color orelse parent.color;
}

/// Offers the declarations of `entries` to `winners`, those of a rule
/// inside `@scope` with the proximity of the scoping root that the element
/// of `parent` matched it under, and each that follows the direction to the
/// side it names for the element. Out of line, as few sheets hold `@scope`
/// or a flow-relative property.
noinline fn offerScoped(rules: *const Rules, entries: []const u32, parent: *const Parent, winners: *Winners) void {
    for (entries) |entry| {
        const ranks = rules.ranksAt(entry, &.{ .core = parent.core, .element = parent.element });
        for (rules.applicationsOf(entry)) |application| {
            const property, const value = flowingOf(application, parent);
            winners.offer(property, ranks.of(application), value);
        }
    }
}

/// Finishes the cascade of an element that asked `own` of it: puts back
/// the gaps it put over its box where no important rule sets them, and
/// gives it the `text-align` it inherits where neither a rule nor its own
/// look aligns it (css-text-3 §text-align-property). Out of line, as few
/// elements ask anything.
noinline fn finishOwn(winners: *const Winners, declared: *const Style, parent: *const Parent, own: *const Own, computed: *Style) Allocator.Error!void {
    if (own.keeps_gap or own.keeps_line_gap) try keepGaps(winners, declared, own, parent.arena, computed);
    if (own.text_align != .start and computed.text_align != own.text_align and !winners.has(.text_align) and isLeftWith(declared, parent, .text_align)) computed.text_align = own.text_align;
}

/// Puts back the gaps the element put over its box where no important rule
/// sets them: the gap along the direction the cascade computed, and the
/// one across it (css-align-3 §gaps). Its declared style holds them along
/// the direction it declared.
fn keepGaps(winners: *const Winners, declared: *const Style, own: *const Own, arena: Allocator, computed: *Style) Allocator.Error!void {
    const gap: Style.Property, const line_gap: Style.Property = if (declared.direction == .row) .{ .column_gap, .row_gap } else .{ .row_gap, .column_gap };
    const along: Style.Property, const across: Style.Property = if (computed.direction == .row) .{ .column_gap, .row_gap } else .{ .row_gap, .column_gap };
    for ([_]struct { bool, Style.Property, Style.Property }{ .{ own.keeps_gap, along, gap }, .{ own.keeps_line_gap, across, line_gap } }) |kept| {
        const keeps, const property, const from = kept;
        if (!keeps) continue;
        if (winners.has(property) and !winners.ranks[@backingInt(property)].isBelow(Rules.Rank.attached)) continue;
        if (declared.lengths != null or computed.lengths != null) {
            try computed.set(arena, property, declared.get(from));
        } else {
            const value = if (from == .row_gap) declared.row_gap else declared.column_gap;
            if (property == .row_gap) computed.row_gap = value else computed.column_gap = value;
        }
    }
}

/// Whether the element left `property` at zui's default, which is how a
/// field it did not set reads. `cascade` takes out beforehand every normal
/// declaration of what the element put over its box.
fn isLeft(declared: *const Style, property: Style.Property) bool {
    return declared.hasAgentValue(property);
}

/// Whether the element left `property` to the sheet: it holds zui's
/// default, and the element did not put it over its box with
/// `style.Box.with`, for a declaration that a fallback reaches below the
/// one `cascade` saw. Out of line, as fallbacks are rare.
noinline fn isLeftWith(declared: *const Style, parent: *const Parent, property: Style.Property) bool {
    return isLeft(declared, property) and !isAttached(parent, property);
}

/// Whether the element put `property` over its box with `style.Box.with`.
fn isAttached(parent: *const Parent, property: Style.Property) bool {
    const own = parent.own orelse return false;
    return own.attached.contains(property);
}

/// The `text-align` that the element `parent` describes inherits.
fn inheritedAlign(parent: *const Parent) Style.Value {
    return .of(inline_layout.TextAlign, if (parent.own) |own| own.text_align else .start);
}

/// What the element of `parent` takes for `inherit` in `property`, which CSS
/// does not inherit by itself. A tape keeps no value that does nothing on its
/// element, such as an inset of a static one, so where the parent's reads as
/// the initial value the rules around say what it is.
pub noinline fn inheritedByName(rules: *const Rules, property: Style.Property, parent: *Parent) Style.Value {
    const held = parent.get().inheritedOf(property);
    switch (property) {
        .border_widths => return .{ .edges = inheritedWidths(rules, parent) },
        .border_top_width => return .{ .length = inheritedWidths(rules, parent).top },
        .border_right_width => return .{ .length = inheritedWidths(rules, parent).right },
        .border_bottom_width => return .{ .length = inheritedWidths(rules, parent).bottom },
        .border_left_width => return .{ .length = inheritedWidths(rules, parent).left },
        else => {},
    }
    if (rules.hands_own_color) if (recoloredFrom(rules, property, parent)) |value| return value;
    // A tape keeps nothing of a property that only texts read.
    if (held == .inherit) return inheritedFrom(rules, property, parent) orelse Style.initial.get(property);
    if (!parent.get().eqlProperty(&Style.initial, property)) return held;
    return inheritedFrom(rules, property, parent) orelse held;
}

/// The border widths that the element of `parent` inherits. A side with no
/// style is 0 wide only as it is used, and hands down the width that a rule
/// gives it (css-borders-4 §border-width).
noinline fn inheritedWidths(rules: *const Rules, parent: *Parent) geometry.Edges {
    var widths = parent.get().border_widths;
    inline for (Style.border_parts, .{ "top", "right", "bottom", "left" }) |part, side| {
        if (@field(widths, side) == 0) if (widthAbove(rules, part, parent)) |width| {
            @field(widths, side) = switch (width) {
                .length => |length| length,
                .edges => |edges| @field(edges, side),
                else => 3,
            };
        };
    }
    return widths;
}

/// What the rules of the elements around the one of `parent` give `part`, a
/// side of a border's width, or null where the nearest gives none.
fn widthAbove(rules: *const Rules, part: Style.Property, parent: *Parent) ?Style.Value {
    const styles = parent.styles orelse return null;
    var above = parent.*;
    // An `em` of the element above measures the font that the element inherits.
    above.font_size = null;
    above.font = null;
    while (tree.parent(parent.core, above.element)) |up| {
        above.element = up;
        var found: Winners = .{};
        for (styles.matched.rulesOf(up)) |entry| {
            if (!styles.isApplying(parent.core, up, entry)) continue;
            for ([_]Style.Property{ .border_widths, part }) |property| offerBelow(rules, entry, property, .highest, &above, &found);
        }
        const value = found.largestOf(part) orelse return null;
        if (!rules.isInherit(value)) return valueAt(rules, value, &above);
    }
    return null;
}

/// What the rules of the elements around the one of `parent` hand down to it
/// of `property` where the value reads `currentcolor`, which computes to
/// itself: the value in the color of the element that inherits it
/// (css-color-4 §resolving-other-colors). Null where it reads none, or where
/// it holds an `em` of an element further out than the parent.
noinline fn recoloredFrom(rules: *const Rules, property: Style.Property, parent: *Parent) ?Style.Value {
    const styles = parent.styles orelse return null;
    var above = parent.*;
    // What the element inherits is what its parent's font measures.
    above.font_size = null;
    above.line_height = null;
    above.font = null;
    var is_parent = true;
    while (tree.parent(parent.core, above.element)) |up| : (is_parent = false) {
        above.element = up;
        const found = winnerNow(styles, property, &above) orelse return null;
        if (rules.isInherit(found.value)) continue;
        const own_color = parent.own_color orelse parent.color;
        if (found.value & Rules.scaled_value != 0) return null;
        if (found.value & Rules.contextual_value == 0) {
            // A value that names no color holds none.
            if (!Rules.takesOwnColor(property)) return null;
            const value = rules.values[found.value];
            return if (value == .initial) initialOf(property, own_color) else if (value.isKeyword()) null else value;
        }
        const needs = rules.contextualOf(found.value).needs;
        if (!needs.contains(.color) and !needs.contains(.customs)) return null;
        if (!is_parent and needs.contains(.font)) return null;
        above.customs = styles.views.items[up.view].customs.items[up.node];
        // The parent follows the custom properties that move, and hands what
        // they give to the element.
        const is_noting = styles.live_readers.is_noting;
        styles.live_readers.is_noting = false;
        defer styles.live_readers.is_noting = is_noting;
        const value = valueAt(rules, found.value, &above);
        parent.failure = above.failure;
        // A shorthand that names no color gives the initial one.
        if (value != null and value.? == .initial) return initialOf(property, own_color);
        return if (value == null or value.?.isKeyword()) null else value;
    }
    return null;
}

/// The value of `property` that the rules of the elements around the one of
/// `parent` hand down to it: the parent's, and for a property that CSS
/// inherits the nearest one's that a rule gives a value. Null where it is the
/// initial value.
pub noinline fn inheritedFrom(rules: *const Rules, property: Style.Property, parent: *Parent) ?Style.Value {
    const styles = parent.styles orelse return null;
    const passes = property.isInherited();
    var above = parent.*;
    // An `em` of the element above measures the font that the element inherits.
    above.font_size = null;
    above.font = null;
    while (tree.parent(parent.core, above.element)) |up| {
        above.element = up;
        if (styles.custom_motions.looks.count() != 0) if (styles.lookShown(parent.core, up, property)) |shown| return shown;
        const found = winnerNow(styles, property, &above) orelse if (passes) continue else return null;
        if (rules.isInherit(found.value)) continue;
        const value = valueAt(rules, found.value, &above) orelse return null;
        if (passes and value == .unset) continue;
        return if (value.isKeyword()) null else value;
    }
    return null;
}

/// Gives a table the `border-spacing` and the `border-collapse` that no rule
/// gives it itself, which CSS inherits (CSS 2.2 §17.6.1), and which only a
/// table reads. Out of line, as few sheets set either.
noinline fn inheritTable(rules: *const Rules, winners: *const Winners, parent: *Parent, computed: *Style) Allocator.Error!void {
    if (computed.display != .table and computed.display != .inline_table) return;
    for ([_]Style.Property{ .border_spacing, .border_collapse }) |property| {
        if (winners.has(property)) continue;
        if (inheritedFrom(rules, property, parent)) |value| try computed.set(parent.arena, property, value);
    }
}

/// Gives an element that a rule names what `Rules.hands_inside` names. Out of
/// line, as few sheets set any of it.
noinline fn inheritInside(rules: *const Rules, winners: *const Winners, parent: *Parent, computed: *Style) Allocator.Error!void {
    if (rules.hands_look) try inheritLook(rules, parent, computed);
    if (rules.hands_legacy) inheritLegacy(rules, winners, parent, computed);
}

/// Gives an element that a rule names and that may show a picture the
/// `image-rendering` and the `image-orientation` that neither a rule nor its
/// body gives it, which CSS inherits (css-images-3 §the-image-rendering).
fn inheritLook(rules: *const Rules, parent: *Parent, computed: *Style) Allocator.Error!void {
    const tape = &parent.core.views.items(.tape)[parent.element.view];
    const is_picture = if (tape.decorOf(parent.element.node)) |found| tape.decors.items[found].image != null else false;
    if (!is_picture and !computed.hasRare(.layers) and !computed.hasRare(.more_layers)) return;
    const own = computed.rare(.more_layers).*;
    const body: style.Images = if (computed.rare(.layers).images) |group| group.* else .{};
    const are_own = [_]bool{ own.image_rendering != null or body.rendering != .auto, own.image_orientation != null or body.turn != .from_image };
    for ([_]Style.Property{ .image_rendering, .image_orientation }, are_own) |property, is_own| {
        if (is_own) continue;
        if (inheritedFrom(rules, property, parent)) |value| try computed.set(parent.arena, property, value);
    }
}

/// Gives an element that a rule names the `justify-items` that one around it
/// sets with `legacy`, where the element has the initial value, which is
/// `legacy` alone, and `normal` where none does (css-align-3
/// §justify-items-property).
fn inheritLegacy(rules: *const Rules, winners: *const Winners, parent: *Parent, computed: *Style) void {
    const own = computed.justify_items;
    if (own.alignment != .normal) return;
    if (!own.is_legacy and winners.has(.justify_items)) {
        const value = valueAt(rules, winners.values[@backingInt(Style.Property.justify_items)], parent) orelse return;
        if (!value.isKeyword()) return;
    }
    computed.justify_items = legacyAround(rules, parent) orelse .{};
}

/// The `justify-items` with `legacy` that the nearest element around the one
/// of `parent` with a value of its own sets, or null when it sets another.
fn legacyAround(rules: *const Rules, parent: *Parent) ?classes.JustifyItems {
    const styles = parent.styles orelse return null;
    var above = parent.*;
    while (tree.parent(parent.core, above.element)) |up| {
        above.element = up;
        const found = winnerNow(styles, .justify_items, &above) orelse continue;
        const value = valueAt(rules, found.value, &above) orelse return null;
        if (value.isKeyword()) continue;
        const items = value.as(classes.JustifyItems);
        if (!items.is_legacy) return null;
        if (items.alignment != .normal) return items;
    }
    return null;
}

/// The value the cascade gives `property`, with its keywords resolved, or
/// null when the element's own field wins. `color` is the element's
/// computed color, which `currentcolor` reads. An inherited property that
/// the element inherits resolves to `inherit`. A contextual value that zui
/// cannot compute for the element leaves the property to the declarations
/// below it.
fn resolve(
    rules: *const Rules,
    entries: []const u32,
    winners: *const Winners,
    property: Style.Property,
    declared: *const Style,
    parent: *Parent,
    color: Color,
) ?Style.Value {
    const index = @backingInt(property);
    const rank = winners.ranks[index];
    const at = winners.values[index];
    // The element's own fields rank between the normal and the important
    // declarations of the sheet.
    if (rank.isBelow(Rules.Rank.attached) and !isLeft(declared, property)) return null;
    // Most winners are a value of their own, which is the answer. A keyword
    // or a value computed for the element goes out of line, so that the
    // registers of this path do not change with each property.
    if (at & (Rules.scaled_value | Rules.contextual_value) == 0) {
        const value = rules.values[at];
        if (!value.isKeyword()) return value;
    }
    return resolveFrom(rules, entries, property, rank, at, declared, parent, color);
}

/// The rest of `resolve`, from the winner of rank `start_rank` whose value
/// `start_at` names.
pub noinline fn resolveFrom(
    rules: *const Rules,
    entries: []const u32,
    property: Style.Property,
    start_rank: Rules.Rank,
    start_at: u32,
    declared: *const Style,
    parent: *Parent,
    color: Color,
) ?Style.Value {
    var rank = start_rank;
    var at = start_at;
    while (true) {
        const value = valueAt(rules, at, parent) orelse {
            const below = winnerBelow(rules, entries, property, rank, null, parent) orelse return null;
            rank = below.rank;
            at = below.value;
            if (rank.isBelow(Rules.Rank.attached) and !isLeftWith(declared, parent, property)) return null;
            continue;
        };
        switch (value) {
            .initial => return initialOf(property, color),
            // The root has no parent, and inherits the initial values
            // (css-cascade-5 §inheriting). `text-align` inherits, though
            // the style holds it whole.
            .inherit => return if (property == .text_align) inheritedAlign(parent) else if (!property.isInherited()) inheritedByName(rules, property, parent) else if (parent.isRoot()) initialOf(property, color) else .inherit,
            .unset => return if (property == .text_align) inheritedAlign(parent) else if (!property.isInherited() or parent.isRoot()) initialOf(property, color) else .inherit,
            .revert => {
                // What the user agent origin says: the look of a component
                // that names the element, or else zui's default
                // (css-cascade-5 §default). A look's own `revert` has no
                // origin below it but the default.
                if (rules.hasAgentRules() and rank.band != .agent) {
                    if (winnerBelow(rules, entries, property, lowest_author, null, parent)) |below| {
                        rank = below.rank;
                        at = below.value;
                        continue;
                    }
                }
                return if (property == .text_align) inheritedAlign(parent) else Style.agent.get(property);
            },
            .revert_layer => {
                // What the layers below the declaration's own say, or else
                // the user agent origin (css-cascade-5 §revert-layer). A
                // layer of a look has only the look's layers below it.
                var ceiling = rules.layerStart(rules.layerOf(rank));
                if (rank.band == .agent) ceiling.band = .agent;
                const below = winnerBelow(rules, entries, property, ceiling, null, parent) orelse return Style.agent.get(property);
                rank = below.rank;
                at = below.value;
            },
            .revert_rule => {
                // What the declarations would give with the declaration's
                // style rule not there (css-cascade-5 §revert-rule-keyword).
                const rule = ruleOf(rules, entries, property, rank, parent);
                const below = winnerBelow(rules, entries, property, rank, rule, parent) orelse return null;
                rank = below.rank;
                at = below.value;
                if (rank.isBelow(Rules.Rank.attached) and !isLeftWith(declared, parent, property)) return null;
            },
            .match_parent => return if (parent.isRoot()) initialOf(property, color) else matchParent(property, parent),
            else => return value,
        }
    }
}

/// The alignment that `match-parent` gives `property`: the parent's, with
/// `start` and `end` as the sides the parent's direction puts them on
/// (css-text-3 §6.1). An `auto` of `text-align-last` is where the parent's
/// last lines go.
pub noinline fn matchParent(property: Style.Property, parent: *const Parent) Style.Value {
    const own: *const Own = parent.own orelse &.{};
    const is_rtl = own.flow.is_rtl;
    const all = own.text_align.physical(is_rtl);
    if (property == .text_align) return .of(inline_layout.TextAlign, all);
    const last = if (parent.core.groups.spacings) |table| table.get(parent.around.spacing).wrapping.align_last else .auto;
    const start: text_wrap.AlignLast = if (is_rtl) .right else .left;
    const end: text_wrap.AlignLast = if (is_rtl) .left else .right;
    return .of(?text_wrap.AlignLast, switch (last) {
        .auto => switch (all) {
            .center => .center,
            .right => .right,
            .left => .left,
            .justify, .start, .end => start,
        },
        .start => start,
        .end => end,
        .left, .right, .center, .justify => last,
    });
}

/// The rank that every declaration of the user agent origin is below and
/// no declaration of the program's sheet is.
pub const lowest_author: Rules.Rank = .{ .band = .author };

/// An application of a property that won, and its rank.
const Winner = struct { rank: Rules.Rank, value: u32 };

/// The application of `property` of the largest rank below `ceiling`
/// among `entries`, leaving out those of the style rule `outside`.
pub fn winnerBelow(rules: *const Rules, entries: []const u32, property: Style.Property, ceiling: Rules.Rank, outside: ?u32, parent: *const Parent) ?Winner {
    var below: Winners = .{};
    for (entries) |entry| {
        if (outside) |rule| if (rules.index.entries[entry].rule == rule) continue;
        offerBelow(rules, entry, property, ceiling, parent, &below);
    }
    return below.winnerOf(property);
}

/// The application of `property` of the largest rank among the rules that
/// apply now to the element of `parent`, which the cascade of an element
/// inside it asks for: in its user action states, and behind open gates.
fn winnerNow(styles: *const Styles, property: Style.Property, parent: *const Parent) ?Winner {
    var found: Winners = .{};
    for (styles.matched.rulesOf(parent.element)) |entry| {
        if (styles.isApplying(parent.core, parent.element, entry)) offerBelow(&styles.rules, entry, property, .highest, parent, &found);
    }
    return found.winnerOf(property);
}

/// Offers to `winners` the applications of `property` in entry `entry` whose
/// rank is below `ceiling`.
fn offerBelow(rules: *const Rules, entry: u32, property: Style.Property, ceiling: Rules.Rank, parent: *const Parent, winners: *Winners) void {
    const ranks = rules.ranksAt(entry, &.{ .core = parent.core, .element = parent.element });
    for (rules.applicationsOf(entry)) |application| {
        const named, const value = flowingOf(application, parent);
        if (named != property) continue;
        const candidate = ranks.of(application);
        if (candidate.isBelow(ceiling)) winners.offer(property, candidate, value);
    }
}

/// The style rule of the application of `property` of rank `rank` among
/// `entries`.
pub fn ruleOf(rules: *const Rules, entries: []const u32, property: Style.Property, rank: Rules.Rank, parent: *const Parent) ?u32 {
    for (entries) |entry| {
        const ranks = rules.ranksAt(entry, &.{ .core = parent.core, .element = parent.element });
        for (rules.applicationsOf(entry)) |application| {
            const named, _ = flowingOf(application, parent);
            if (named == property and @backingInt(ranks.of(application)) == @backingInt(rank)) return rules.index.entries[entry].rule;
        }
    }
    return null;
}

/// The value an application's `value` names, with a value in container
/// query units or a contextual value computed for the element `parent` is
/// the parent of, or null when zui cannot compute it.
pub fn valueAt(rules: *const Rules, value: u32, parent: *Parent) ?Style.Value {
    if (value & Rules.scaled_value != 0) return rules.scaledOf(value).resolve(parent.units());
    if (value & Rules.contextual_value != 0) return parent.contextual(rules, value);
    return rules.values[value];
}

/// The initial value of `property`, with `currentcolor` as `color`.
pub fn initialOf(property: Style.Property, color: Color) Style.Value {
    return switch (property) {
        .border_color => .{ .color = color },
        // A side's color that is null is the whole border's.
        .border_top_color, .border_right_color, .border_bottom_color, .border_left_color => .{ .side_color = color },
        else => Style.initial.get(property),
    };
}

/// The declaration of the largest rank for each property.
const Winners = struct {
    ranks: [Style.Property.count]Rules.Rank = undefined,
    values: [Style.Property.count]u32 = undefined,
    set: std.EnumSet(Style.Property) = .empty,

    /// Takes out each property of `own.attached` whose winner ranks below
    /// the element's own fields, and a font size that moves whatever its
    /// rank. Out of line, since few elements put fields over their boxes.
    noinline fn dropBelowAttached(winners: *Winners, own: *const Own) void {
        var attached = own.attached.iterator();
        while (attached.next()) |property| {
            if (!winners.has(property)) continue;
            if (winners.ranks[@backingInt(property)].isBelow(Rules.Rank.attached) or (own.shows_size and property == .font_size)) winners.set.remove(property);
        }
    }

    /// The value that wins for `part`: its own, or that of the property
    /// that sets it whole where that ranks higher, or null for neither.
    fn largestOf(winners: *const Winners, part: Style.Property) ?u32 {
        const whole = part.whole().?;
        const own = @backingInt(part);
        const all = @backingInt(whole);
        if (!winners.has(whole)) return if (winners.has(part)) winners.values[own] else null;
        if (!winners.has(part) or !winners.ranks[all].isBelow(winners.ranks[own])) return winners.values[all];
        return winners.values[own];
    }

    /// What wins for `property` alone, or null where nothing was offered.
    fn winnerOf(winners: *const Winners, property: Style.Property) ?Winner {
        if (!winners.has(property)) return null;
        const index = @backingInt(property);
        return .{ .rank = winners.ranks[index], .value = winners.values[index] };
    }

    /// Whether `property` has a winner. Reads one word of the set through the
    /// pointer, where `std.EnumSet.contains` takes a copy of every word.
    fn has(winners: *const Winners, property: Style.Property) bool {
        const Bits = @TypeOf(winners.set.bits);
        const index: usize = @backingInt(property);
        const mask = winners.set.bits.masks[index / @bitSizeOf(Bits.MaskInt)];
        return mask & (@as(Bits.MaskInt, 1) << @intCast(index % @bitSizeOf(Bits.MaskInt))) != 0;
    }

    fn offer(winners: *Winners, property: Style.Property, rank: Rules.Rank, value: u32) void {
        const index = @backingInt(property);
        if (winners.has(property) and !winners.ranks[index].isBelow(rank)) return;
        winners.set.insert(property);
        winners.ranks[index] = rank;
        winners.values[index] = value;
    }
};

const testing = std.testing;
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A row of cards, each a view of its own, whose body counts its runs.
const Board = struct {
    pub const Props = struct { cards: u32, runs: *u32 };

    pub fn render(_: *Board, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .classes = &.{.named("board")} });
        defer ui.close(row);
        for (0..props.cards) |i| _ = ui.mount(Card, .{ .runs = props.runs }, .{ .id = .index(i) });
    }

    const Card = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Card, ui: *Ui, props: Card.Props) !void {
            props.runs.* += 1;
            const card = ui.open(.{ .classes = &.{.named("card")} });
            defer ui.close(card);
            ui.write("card", .{});
        }
    };
};

/// The style the cascade computed for the first element of view `row`.
/// A window with no sheet gives an allocator that fails, which only an
/// element with a rare group would ask, and the tests that read one have
/// a sheet.
fn firstStyle(window: *const TestWindow, row: u32) Style {
    const arena = if (window.core.styles) |styles| styles.rare.allocator() else testing.failing_allocator;
    return Style.declared(arena, &window.core.views.items(.tape)[row], 0) catch @panic("out of memory");
}

test "a new sheet restyles every view and runs no body" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 3, .runs = &runs }, .{ .sheet = ".card { padding: 2px }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(3, runs);
    try testing.expectEqual(geometry.Edges.all(2), firstStyle(&window, 1).padding);
    const width = window.core.views.items(.size)[1].w;

    try window.setSheet(".card { padding: 10px; background-color: #ff0000 } .board { gap: 4px }", null);
    try window.frame();
    const stats = window.core.stats;
    try testing.expectEqual(0, stats.views_rendered);
    try testing.expectEqual(3, runs);
    try testing.expect(stats.layouts >= 4);
    try testing.expectEqual(geometry.Edges.all(10), firstStyle(&window, 1).padding);
    try testing.expectEqual(Color.rgb(0xff0000), firstStyle(&window, 3).background);
    try testing.expectEqual(4, firstStyle(&window, 0).column_gap.px);
    // The card's layout took its new padding.
    try testing.expectEqual(width + 16, window.core.views.items(.size)[1].w);

    // A sheet that styles each view as the last did lays nothing out again.
    try window.setSheet(".card { padding: 10px; background-color: #ff0000 } .board { gap: 4px }", null);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(1, window.core.stats.layouts);

    // No sheet puts back what each element declared.
    try window.setSheet(null, null);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(geometry.Edges.all(0), firstStyle(&window, 1).padding);
    try testing.expectEqual(Color.transparent, firstStyle(&window, 3).background);
    // The first sheet's padding of 2 is gone too.
    try testing.expectEqual(width - 4, window.core.views.items(.size)[1].w);
    try testing.expectEqual(null, window.core.styles);
}

test "a sheet put in the place of another leaves no decor a list of the one it replaced" {
    var runs: u32 = 0;
    const first = ".card { filter: blur(2px) drop-shadow(0 0 1px red); backdrop-filter: blur(1px) }";
    // An arena frees nothing before its end, so the lists of a replaced
    // sheet still read as they were, and a decor that kept one shows by the
    // list's address. Under an allocator that frees, reading one is a fault.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var window: TestWindow = try .init(arena.allocator(), testing.io, Board, .{ .cards = 2, .runs = &runs }, .{ .sheet = first });
    defer window.deinit();
    try window.frame();
    const before = cardEffect(&window).?;
    try testing.expectEqual(2, before.filter.len);

    // The same lists from another sheet: the decor holds the new sheet's,
    // which was read while the old one stood and so lies elsewhere.
    try window.setSheet(first, null);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    const again = cardEffect(&window).?;
    try testing.expectEqual(2, again.filter.len);
    try testing.expectEqual(1, again.backdrop_filter.len);
    try testing.expect(again.filter.ptr != before.filter.ptr);
    try testing.expect(again.backdrop_filter.ptr != before.backdrop_filter.ptr);

    // Other lists, with layers of a background among them, and then none,
    // which a sheet that names the class for something else gives.
    try window.setSheet(".card { filter: blur(3px); background-image: linear-gradient(red, blue), linear-gradient(lime, navy) }", null);
    try window.frame();
    try testing.expectEqual(1, cardEffect(&window).?.filter.len);
    try testing.expectEqual(0, cardEffect(&window).?.backdrop_filter.len);
    try testing.expectEqual(2, cardEffect(&window).?.backgrounds.len);
    try window.setSheet(".card { padding: 1px }", null);
    try window.frame();
    try testing.expectEqual(null, cardEffect(&window));
    try testing.expectEqual(2, runs);
}

test "a sheet put in the place of another reads no list of the one it freed" {
    // The allocator of the tests frees the old sheet, and its lists with
    // it: comparing a decor with one of them read freed memory.
    var runs: u32 = 0;
    const sheet = ".card { filter: blur(2px) drop-shadow(0 0 1px red); backdrop-filter: blur(1px) }";
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 2, .runs = &runs }, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    try window.setSheet(sheet, null);
    try window.frame();
    try testing.expectEqual(2, cardEffect(&window).?.filter.len);
    try testing.expectEqual(2, runs);
}

/// What the first card of a board paints beside its box, if anything.
fn cardEffect(window: *const TestWindow) ?Tape.Effect {
    const tape = &window.core.views.items(.tape)[1];
    const found = tape.decorOf(0) orelse return null;
    return tape.decors.items[found].effect;
}

test "a sheet with errors styles the window with what CSS keeps of it, and says what it dropped" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 1, .runs = &runs }, .{ .sheet = ".card { padding: 2px }" });
    defer window.deinit();
    try window.frame();
    var diagnostics: Diagnostics = .{};
    // An unknown property, a selector no one defines, a value zui cannot
    // read, and a block the end of the sheet cuts off.
    try window.setSheet(".card { paddding: 9px; padding: 5px; padding: 1 2 3 4 5 }\n.card:frob { padding: 9px }\n.card { opacity: 0.5", &diagnostics);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(geometry.Edges.all(5), firstStyle(&window, 1).padding);
    try testing.expectEqual(0.5, firstStyle(&window, 1).opacity);
    const expected = [_]Diagnostics.Tag{ .unknown_property, .unmapped_value, .unknown_pseudo_class, .eof_in_block };
    try testing.expectEqual(expected.len, diagnostics.errors.len);
    for (expected, diagnostics.errors) |tag, err| try testing.expectEqual(tag, err.tag);
    try testing.expectEqual(3, diagnostics.drops());
    try testing.expectEqual(2, diagnostics.locationOf(diagnostics.errors[2].loc).line);

    // So does a math function that only layout resolves, where zui keeps none.
    try window.setSheet(".card { width: calc-size(fit-content(min(50%, 2px)), size) }", &diagnostics);
    try testing.expectEqual(1, diagnostics.errors.len);
    try testing.expectEqual(Diagnostics.Tag.unmapped_value, diagnostics.errors[0].tag);

    // A sheet with no error leaves nothing to say.
    try window.setSheet(".card { padding: 3px }", &diagnostics);
    try testing.expectEqual(0, diagnostics.errors.len);
}

test "a media query that holds a stray token matches nothing, and the others of its list still decide" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 1, .runs = &runs }, .{});
    defer window.deinit();
    var diagnostics: Diagnostics = .{};
    // Media Queries Level 4, section 3.2: a query that is not one is
    // `not all`, and the list holds when another of its queries does.
    try window.setSheet("@media ), all { .card { padding: 5px } }\n@media ] { .card { opacity: 0.5 } }", &diagnostics);
    try window.frame();
    try testing.expectEqual(geometry.Edges.all(5), firstStyle(&window, 1).padding);
    try testing.expectEqual(1, firstStyle(&window, 1).opacity);
    try testing.expectEqual(0, diagnostics.drops());
}

test "a window takes every prefix of a sheet, draws a frame with it, and leaks nothing" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 2, .runs = &runs }, .{});
    defer window.deinit();
    try window.frame();
    for (@import("../parser_test.zig").corpus) |whole| {
        for (0..whole.len + 1) |len| {
            var diagnostics: Diagnostics = .{};
            // Each prefix takes the place of the one before it.
            try window.setSheet(whole[0..len], &diagnostics);
            try window.frame();
            // The text the errors are in is the sheet with what its end
            // cut off closed after it.
            try testing.expect(diagnostics.source.len >= len);
            for (diagnostics.errors) |err| try testing.expect(err.extent.end <= diagnostics.source.len);
        }
    }
}

test "a warm frame allocates nothing while a sheet styles the window" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var runs: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Board, .{ .cards = 4, .runs = &runs }, .{
        .sheet = ".card { padding: 3px; opacity: 0.5; color: #ff0000 } .board > :nth-child(2n) .card { box-shadow: 0 1px 2px #000000 } .board { gap: 1px }",
    });
    defer window.deinit();
    try window.frame();
    // Every body runs, and every element is matched and restyled again. A
    // tape keeps the texts of its render before, so a view's second render
    // still grows a list.
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        for (window.core.views.items(.dirty)[1..]) |*marks| marks.render = true;
        try window.frame();
        try testing.expectEqual(5, window.core.stats.views_rendered);
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expect(window.core.styles.?.stats.changed > 0);
    try testing.expectEqual(0.5, firstStyle(&window, 2).opacity);
    try testing.expect(firstStyle(&window, 2).shadow != null);
    try testing.expectEqual(null, firstStyle(&window, 1).shadow);
}

/// A view that mounts a view of one type or another under one id, so that
/// the second takes the row and the key of the first.
const Swap = struct {
    pub const Props = struct { is_second: *const bool };

    pub fn render(_: *Swap, ui: *Ui, props: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        if (props.is_second.*) {
            _ = ui.mount(Second, .{}, .{ .id = .named("place") });
        } else {
            _ = ui.mount(First, .{}, .{ .id = .named("place") });
        }
    }

    const First = struct {
        pub const Props = struct {};

        pub fn render(_: *First, ui: *Ui, _: First.Props) !void {
            ui.close(ui.open(.{ .classes = &.{.named("first")} }));
        }
    };

    const Second = struct {
        pub const Props = struct {};

        pub fn render(_: *Second, ui: *Ui, _: Second.Props) !void {
            ui.close(ui.open(.{ .classes = &.{.named("second")} }));
        }
    };
};

test "a view mounted in the row and under the key of one destroyed in the same frame is styled for itself" {
    var is_second = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Swap, .{ .is_second = &is_second }, .{ .sheet = ".first { padding: 1px } .second { padding: 2px }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(geometry.Edges.all(1), firstStyle(&window, 1).padding);
    is_second = true;
    window.invalidate();
    try window.frame();
    // The new view took the old one's row, key and count of runs.
    try testing.expectEqual(1, window.core.views.items(.renders)[1]);
    try testing.expectEqual(geometry.Edges.all(2), firstStyle(&window, 1).padding);
}

test "a window with no sheet keeps no styles" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 2, .runs = &runs }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(null, window.core.styles);
    try testing.expectEqual(geometry.Edges.all(0), firstStyle(&window, 1).padding);
}

const Harness = @import("../../testing/Harness.zig");

/// A page of one swatch, and the times its body ran.
const Swatched = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *Swatched, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("swatch"), .classes = &.{.named("swatch")} }));
    }
};

/// The color and the rectangle the swatch of `driver`'s window shows,
/// found by its rectangle among its view's records.
fn shownSwatch(driver: *const Harness.Driver) !struct { Color, geometry.Rect } {
    const core = &driver.window.core;
    const found = try driver.find(.{ .id = .named("swatch") });
    const segment = core.scene.segments.items[core.views.items(.segment)[0]];
    for (segment.records.items) |record| {
        if (std.meta.eql(record.rect, found.rect)) return .{ record.color, found.rect };
    }
    return error.TestUnexpectedResult;
}

test "a restyle with no body starts the transitions its new values call for, as a body's change does" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatched, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: background-color 1s linear, width 1s linear }
        \\@media (width < 300px) { .swatch { background-color: #0000ff; width: 200px } }
    });
    try testing.expectEqual(Color.rgb(0xff0000), (try shownSwatch(driver))[0]);
    // A resize crosses the media query, which restyles the swatch alone.
    try driver.window.resize(.{ .w = 280, .h = 240 }, 1);
    try harness.advance(.zero);
    try testing.expect(driver.window.core.styles.?.stats.conditioned >= 1);
    try testing.expectEqual(Color.rgb(0xff0000), (try shownSwatch(driver))[0]);
    try testing.expectEqual(100, (try shownSwatch(driver))[1].w);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(Color.rgb(0xbf0040), (try shownSwatch(driver))[0]);
    try testing.expectEqual(125, (try shownSwatch(driver))[1].w);
    // Crossing back halfway reverses it in the time it ran.
    try driver.window.resize(.{ .w = 320, .h = 240 }, 1);
    try harness.advance(.zero);
    try testing.expectEqual(Color.rgb(0xbf0040), (try shownSwatch(driver))[0]);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(Color.rgb(0xff0000), (try shownSwatch(driver))[0]);
    try testing.expectEqual(100, (try shownSwatch(driver))[1].w);
    try testing.expectEqual(1, renders);
}

test "a hover rule that sets what no look can starts its transitions with no body" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatched, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: width 1s linear }
        \\.swatch:hover { width: 200px }
    });
    try testing.expectEqual(100, (try shownSwatch(driver))[1].w);
    try driver.moveTo(.{ .x = 10, .y = 10 });
    try harness.advance(.zero);
    try testing.expectEqual(100, (try shownSwatch(driver))[1].w);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(150, (try shownSwatch(driver))[1].w);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(200, (try shownSwatch(driver))[1].w);
    try testing.expectEqual(1, renders);
}

test "a restyle with no body whose new values take the transition away shows them at once" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatched, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: width 1s linear }
        \\@media (width < 300px) { .swatch { width: 200px; transition: none } }
    });
    try testing.expectEqual(100, (try shownSwatch(driver))[1].w);
    // The style after the change says no transition, so none starts
    // (css-transitions-1 §3).
    try driver.window.resize(.{ .w = 280, .h = 240 }, 1);
    try harness.advance(.zero);
    try testing.expectEqual(200, (try shownSwatch(driver))[1].w);
    try testing.expectEqual(1, renders);
}

test "a hover rule that sets only a custom property restyles what reads it, with no body" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatched, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; --c: #ff0000; background-color: var(--c) }
        \\.swatch:hover { --c: #0000ff }
    });
    try testing.expectEqual(Color.rgb(0xff0000), (try shownSwatch(driver))[0]);
    try driver.moveTo(.{ .x = 10, .y = 10 });
    try harness.advance(.zero);
    try testing.expectEqual(Color.rgb(0x0000ff), (try shownSwatch(driver))[0]);
    try driver.moveTo(.{ .x = 300, .y = 200 });
    try harness.advance(.zero);
    try testing.expectEqual(Color.rgb(0xff0000), (try shownSwatch(driver))[0]);
    try testing.expectEqual(1, renders);
}

/// A row of alike cells, of which one declares its own background, one its
/// own padding, and one the color of its texts, which no sibling may take
/// what another computed for.
const Cells = struct {
    pub const Props = struct {};

    pub fn render(_: *Cells, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .classes = &.{.named("row")} });
        defer ui.close(row);
        for (0..8) |i| {
            const cell = ui.open(.{
                .classes = &.{.named("cell")},
                .background = if (i == 1) Color.rgb(0x112233) else .transparent,
                .padding = if (i == 3) geometry.Edges.all(5) else .{},
            });
            defer ui.close(cell);
            if (i == 2) ui.styleText(.{ .color = Color.rgb(0x445566) });
        }
    }
};

test "a cell takes what a sibling that declared the same computed, and one that declared otherwise or is hovered computes its own" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Cells, .{}, .{ .size = .{ .w = 400, .h = 100 } });
    defer window.deinit();
    const sheet =
        \\.cell { width: 10px; height: 10px; padding: 1px; background-color: #00ff00; color: #ff00ff }
        \\.cell:hover { padding: 3px }
        \\.cell:first-child { background-color: #0000ff }
        \\.cell + .cell { border: 1px solid #ff0000 }
    ;
    try window.setSheet(sheet, null);
    try window.frame();
    const styles = window.core.styles.?;
    const tape = &window.core.views.items(.tape)[0];
    // The last four cells declared alike, and the last three take what the
    // first of them computed.
    try testing.expectEqual(3, styles.stats.shared);
    try testing.expectEqual(Color.rgb(0x0000ff), (try styles.declaredOf(tape, 1)).background);
    try testing.expectEqual(geometry.Edges{}, (try styles.declaredOf(tape, 1)).border_widths);
    try testing.expectEqual(Color.rgb(0x112233), (try styles.declaredOf(tape, 2)).background);
    try testing.expectEqual(geometry.Edges.all(5), (try styles.declaredOf(tape, 4)).padding);
    for ([_]u32{ 3, 5, 6, 7, 8 }) |node| {
        const cell = (try styles.declaredOf(tape, node));
        try testing.expectEqual(Color.rgb(0x00ff00), cell.background);
        try testing.expectEqual(geometry.Edges.all(1), cell.padding);
        try testing.expectEqual(geometry.Edges.all(1), cell.border_widths);
    }
    const view = &styles.views.items[0];
    try testing.expectEqual(Color.rgb(0x445566), window.core.groups.get(view.groups.items[3]).color);
    try testing.expectEqual(Color.rgb(0xff00ff), window.core.groups.get(view.groups.items[6]).color);

    // A sheet that restyles the row with the pointer over the sixth cell,
    // and moves nothing under the pointer, gives that cell the padding of
    // its hover, and its siblings their own.
    const rect = tape.nodes.items(.rect)[6];
    try window.dispatch(.{ .pointer_move = .{ .x = rect.x + rect.w / 2, .y = rect.y + rect.h / 2 } });
    try window.frame();
    const shared = styles.stats.shared;
    try window.setSheet(sheet ++ "\n.row { background-color: #010101 }", null);
    try window.frame();
    try testing.expectEqual(shared + 2, window.core.styles.?.stats.shared);
    for ([_]u32{ 5, 6, 7, 8 }) |node| {
        try testing.expectEqual(geometry.Edges.all(if (node == 6) 3 else 1), (try styles.declaredOf(tape, node)).padding);
    }
}

test "cells that declare no cursor take what a sibling computed in a sheet that sets one" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Cells, .{}, .{ .size = .{ .w = 400, .h = 100 } });
    defer window.deinit();
    try window.setSheet(".cell { width: 10px; height: 10px } .row { cursor: pointer }", null);
    try window.frame();
    try testing.expectEqual(3, window.core.styles.?.stats.shared);
}

test {
    _ = @import("plain_examples.zig");
    _ = OwnKeyframes;
    _ = OwnMotions;
    _ = LinearPoints;
}
