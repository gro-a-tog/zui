//! Looks: what an element paints differently while the pointer is on it or
//! presses it. When the pointer comes, presses or goes, `apply` rewrites the
//! element's one record in its view's segment, and the glyphs that take their
//! color from it, so no body runs and nothing is laid out.

const std = @import("std");
const animation = @import("animation.zig");
const geometry = @import("geometry.zig");
const Color = geometry.Color;
const css_table = @import("layout/table.zig");
const field = @import("field.zig");
const hit = @import("hit.zig");
const inline_layout = @import("layout/inline.zig");
const Pointer = @import("Pointer.zig");
const scene = @import("scene.zig");
const scene_fragments = @import("scene/fragments.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const text_color = @import("animation/text_color.zig");
const text_decoration = @import("scene/text_decoration.zig");
const text_shadow = @import("scene/text_shadow.zig");
const typographic = @import("text/typographic.zig");
const Core = @import("Window.zig");

/// What the pointer and the keyboard are doing to one element.
pub const State = struct {
    hovered: bool = false,
    pressed: bool = false,
    focused: bool = false,
};

/// What an element that declared `base` and the looks of `target` paints in
/// `state`. A later look wins where two set the same field: focus, then
/// hover, then active.
pub fn resolve(base: Tape.Paint, target: Tape.Target, state: State) Tape.Paint {
    var paint = base;
    if (state.focused) override(&paint, target.focus);
    if (state.hovered) override(&paint, target.hover);
    if (state.pressed) override(&paint, target.active);
    return paint;
}

/// Rewrites the record of the element `ref` names to what it paints now,
/// and counts the rewrite. Nothing happens to an element that is gone or
/// has no look. `near` is for `Pointer.locateNear`.
pub fn refresh(core: *Core, ref: Pointer.Ref, near: u32) void {
    // A sheet whose rules read hover, press or focus restyles what the
    // change reaches first, with no body, which may give the element
    // another rest or another look.
    if (core.styles) |styles| styles.noteInput(core);
    const at = Pointer.locateNear(core, ref, near) orelse return;
    const target = core.columns.items(.tape)[at.view].targets.items[at.target];
    // A text field's caret and selection show with its focus. This comes before
    // the test for looks, since a field's box under a sheet has none, and
    // `showFocus` does nothing for an element that is no field.
    if (target.key_context != .none) field.showFocus(core, ref.element);
    if (!target.flags.hasAny(.looks)) return;
    if (target.flags.tints) return refreshTinted(core, ref, at);
    // Inlined by force, as std/hash/cityhash.zig inlines its mixing: LLVM does
    // not inline it on its own, and each hover would pay for the call.
    if (@call(.always_inline, apply, .{ core, at, stateOf(core, ref.element) })) {
        core.pending.records_patched += 1;
        core.relit.add(ref, target.record);
    }
}

/// What the pointer and the keyboard are doing to the element with `key`.
pub fn stateOf(core: *const Core, key: Tape.Key) State {
    const pointer = &core.pointer;
    return .{
        .hovered = pointer.isOver(key),
        .pressed = pointer.isPressing(key),
        .focused = if (core.focused) |focused| focused.element == key else false,
    };
}

fn override(paint: *Tape.Paint, look: Tape.Target.Look) void {
    paint.background = look.get("background") orelse paint.background;
    paint.border_color = look.get("border_color") orelse paint.border_color;
}

/// What a look may change of the decor of an element.
pub const DecorLook = struct {
    shadow: ?style.Shadow = null,
    gradient: ?style.Gradient = null,

    /// What element `node` of `tape` declared.
    pub fn of(tape: *const Tape, node: u32) DecorLook {
        const decor = &tape.decors.items[tape.decorOf(node) orelse return .{}];
        return .{ .shadow = decor.shadow, .gradient = decor.gradient };
    }
};

/// The shadow and the gradient of an element that declared `base` and the
/// looks of `target`, in `state`, with the looks taken in the order
/// `resolve` takes them. A look colors a shadow the element declared and
/// gives none to an element that declared none, so that the element keeps
/// its number of records.
pub fn resolveDecor(base: DecorLook, target: Tape.Target, state: State) DecorLook {
    var decor = base;
    if (state.focused) overrideDecor(&decor, target.focus);
    if (state.hovered) overrideDecor(&decor, target.hover);
    if (state.pressed) overrideDecor(&decor, target.active);
    return decor;
}

fn overrideDecor(decor: *DecorLook, look: Tape.Target.Look) void {
    if (decor.shadow) |*shadow| shadow.color = look.get("shadow_color") orelse shadow.color;
    decor.gradient = look.get("gradient") orelse decor.gradient;
}

/// The color that the looks of `target` give the texts and icons inside its
/// element in `state`, or null when none that applies sets one. A later
/// look wins, as in `resolve`.
pub fn colorOf(target: Tape.Target, state: State) ?Color {
    var color: ?Color = null;
    if (state.focused) color = target.focus.get("color") orelse color;
    if (state.hovered) color = target.hover.get("color") orelse color;
    if (state.pressed) color = target.active.get("color") orelse color;
    return color;
}

/// The box that an element declared as `box` paints and takes input with,
/// given its `states`. A disabled element paints its `disabled` look over
/// what it declared, has no other look, and takes no click, no drag and not
/// the focus. Any other element keeps `box`. Resolving it again changes
/// nothing. A declared state changes only when a body runs, so the look
/// resolves here and paint draws it at rest, with no record patched.
pub inline fn resolveDeclared(box: style.Box) style.Box {
    var resolved = box;
    // One return, and fields set in place, so that a box known to be enabled
    // costs nothing where this is inlined.
    if (box.states.contains(.disabled)) {
        const look = box.disabled;
        resolved.background = look.background orelse box.background;
        resolved.border.color = look.border_color orelse box.border.color;
        if (resolved.shadow) |*shadow| shadow.color = look.shadow_color orelse shadow.color;
        resolved.gradient = look.gradient orelse box.gradient;
        resolved.hover = .{};
        resolved.active = .{};
        resolved.focus = .{};
        resolved.clickable = false;
        resolved.draggable = false;
        resolved.focusable = false;
    }
    return resolved;
}

/// `refresh` for the element at `at`, whose looks color what is inside it too,
/// which it colors first. The damage takes that here, each text and each view
/// where it shows, so that the segment's generation counts the element's own
/// record alone, as `Window.damageLooks` reads it. Out of line, as few looks set a
/// color.
noinline fn refreshTinted(core: *Core, ref: Pointer.Ref, at: hit.Hit) void {
    const views = core.views.slice();
    const index = views.items(.segment)[at.view];
    const target = views.items(.tape)[at.view].targets.items[at.target];
    const state = stateOf(core, ref.element);
    const was = core.scene.segments.items[index].generation;
    const is_tinted = tintInside(core, at.view, target.node, state);
    const moves = core.scene.segments.items[index].generation -% was;
    const is_changed = apply(core, at, state);
    if (!is_tinted and !is_changed) return;
    if (index < core.scene.drawn.items.len) {
        const drawn = &core.scene.drawn.items[index];
        // One change is counted here, though only what is inside changed.
        if (drawn.state != .held) drawn.generation +%= moves -% @intFromBool(!is_changed);
    }
    core.pending.records_patched += 1;
    core.relit.add(ref, target.record);
}

/// Rewrites the record of the element `at` names to what the element paints
/// in `state`, and returns whether that changed the record. An element that
/// paint has not reached since its view last rendered has no record yet, and
/// the paint to come leaves it at rest for the next `apply`.
pub fn apply(core: *Core, at: hit.Hit, state: State) bool {
    const views = core.columns;
    const tape = &views.items(.tape)[at.view];
    // Read where it lies: LLVM spills the fields of a copy, whose three looks
    // are more than the registers hold.
    const target = &tape.targets.items[at.target];
    const segment = &core.scene.segments.items[views.items(.segment)[at.view]];
    // This holds for `no_record`, which an element with no look keeps, as
    // does one whose record a plane or what its view hands holds, which
    // `applyHeld` finds, and for the record of a paint that failed before
    // it reached the element again.
    if (target.record >= segment.records.items.len) {
        @branchHint(.unlikely);
        return target.record == Tape.Target.no_record and applyHeld(core, at, state);
    }

    if (target.flags.animates or animation.movesLook(&core.scene.animations, tape.nodes.items(.key)[target.node])) return animation.restate(core, at, state);
    const nodes = tape.nodes.slice();
    const paint = resolve(nodes.items(.paint)[target.node], target.*, state);
    const decor = resolveDecor(.of(tape, target.node), target.*, state);
    if (repaintParts(tape, segment, target, target.record, paint, &decor)) |changed| {
        core.relit.has_parts = true;
        return changed;
    }
    return scene.repaint(segment, target.record, nodes.items(.rect)[target.node], paint, decor.shadow, decor.gradient, target.alpha);
}

/// `apply` for an element whose record a plane of CSS's 3D space holds, or
/// a segment its view hands to the view around it, where `scene.heldLook`
/// finds it. Damage covers where the 3D context that draws it shows, since
/// `compose` never places the plane segment, or where the handed segment
/// showed. An element that neither holds draws nothing, and its look only
/// colors the texts inside it. Out of line, and outside `refresh`, so that
/// LLVM still inlines what a sheet's restyle on hover calls.
noinline fn applyHeld(core: *Core, at: hit.Hit, state: State) bool {
    @branchHint(.cold);
    const views = core.views.slice();
    const index = views.items(.segment)[at.view];
    const tape = &views.items(.tape)[at.view];
    const target = tape.targets.items[at.target];
    const held, const record = scene.heldLook(&core.scene, index, at.target) orelse return false;
    const nodes = tape.nodes.slice();
    if (target.flags.animates or animation.movesLook(&core.scene.animations, nodes.items(.key)[target.node])) return animation.restate(core, at, state);
    const paint = resolve(nodes.items(.paint)[target.node], target, state);
    const decor = resolveDecor(.of(tape, target.node), target, state);
    const segment = &core.scene.segments.items[held];
    const parts = repaintParts(tape, segment, &tape.targets.items[at.target], record, paint, &decor);
    const is_changed = parts orelse scene.repaint(segment, record, nodes.items(.rect)[target.node], paint, decor.shadow, decor.gradient, target.alpha);
    if (is_changed) scene.damageHeld(&core.scene, index, held, if (parts == null) record else null);
    return is_changed;
}

/// Rewrites the records of the element of `target`, which start at `record`
/// in `segment`, where lines, cells or columns part it, and returns whether
/// that changed one. Null for an element that is whole.
pub inline fn repaintParts(tape: *const Tape, segment: *scene.Segment, target: *const Tape.Target, record: u32, paint: Tape.Paint, decor: *const DecorLook) ?bool {
    // A tape with a paragraph, a table or columns has a list of transforms,
    // so most tapes pay one test.
    if (tape.transforms == null) return null;
    const scratch = tape.layout_scratch orelse return null;
    if (scratch.paragraphs == null and scratch.tables == null and scratch.columns == null) return null;
    return rewriteParts(tape, segment, target, record, paint, decor);
}

noinline fn rewriteParts(tape: *const Tape, segment: *scene.Segment, target: *const Tape.Target, record: u32, paint: Tape.Paint, decor: *const DecorLook) ?bool {
    if (recolorInlineBox(tape, segment, target, record, paint)) |changed| return changed;
    if (scene.tablePieces(tape, target.node)) |count| {
        if (scene_fragments.substituteOf(tape, target.node)) |own| return repaintCollapsed(tape, segment, own, own.rect, record, paint, decor.*, target.alpha);
        return recolorTablePart(segment, record, paint, decor.shadow, count, target.alpha);
    }
    return scene_fragments.repaint(tape, segment, target.node, paint, decor.shadow, decor.gradient, target.alpha);
}

/// `recolorFragments` for the element of `target` when it is an inline box
/// of a paragraph with no decor, which paints a quad for each line it
/// reaches, and null for any other element.
fn recolorInlineBox(tape: *const Tape, segment: *scene.Segment, target: *const Tape.Target, record: u32, paint: Tape.Paint) ?bool {
    const paragraphs = tape.paragraphScratch() orelse return null;
    const fragments = paragraphs.fragmentsOf(tape, target.node) orelse return null;
    if (tape.decorOf(target.node) != null) return null;
    if (fragments.records.len != 0) return recolorLineFragments(segment, fragments, paint, target.alpha);
    return recolorFragments(segment, record, fragments.count(), paint, target.alpha);
}

/// `recolorFragments` for the fragments of a paragraph that paint drew line
/// by line, whose quads lie apart among the records of each line, where
/// `fragments.records` says.
fn recolorLineFragments(segment: *scene.Segment, fragments: inline_layout.Fragments, look: Tape.Paint, alpha: f32) bool {
    const records = segment.records.items;
    var changed = false;
    for (fragments.all, fragments.records) |fragment, index| {
        if (fragment.box != fragments.box or index >= records.len) continue;
        const record = &records[index];
        if (record.kind != .quad) continue;
        var painted = record.*;
        painted.color = look.background;
        painted.border_color = look.border_color;
        const faded = painted.faded(alpha);
        if (std.meta.eql(record.*, faded)) continue;
        record.* = faded;
        changed = true;
    }
    // The quads lie apart, so the generation moves on once more, which has
    // `Window.damageLooks` damage the segment whole.
    if (changed) segment.generation +%= if (fragments.count() > 1) 2 else 1;
    return changed;
}

/// `scene.repaint` for a table or a cell whose borders collapse, which paints
/// `substitute` at `rect` in place of its own box, with its border left to the table.
pub fn repaintCollapsed(tape: *const Tape, segment: *scene.Segment, substitute: *const css_table.Substitute, rect: geometry.Rect, record: u32, look: Tape.Paint, decor: DecorLook, alpha: f32) bool {
    var background = look;
    background.border_color = .transparent;
    background.border_widths = if (tape.decorOf(substitute.node) == null) .{} else substitute.halves;
    return scene.repaint(segment, record, rect, background, decor.shadow, decor.gradient, alpha);
}

/// `recolorFragments` for a part of a table, which paint drew from record
/// `record` on, whose shadow is `shadow` and whose background is in `count`
/// records after it, one under each cell it holds.
fn recolorTablePart(segment: *scene.Segment, record: u32, look: Tape.Paint, shadow: ?style.Shadow, count: u32, alpha: f32) bool {
    var left = count;
    const records = segment.records.items;
    var first = record + @intFromBool(record < records.len and records[record].kind == .shadow);
    // It paints no border of its own.
    var background = look;
    background.border_color = .transparent;
    var changed = false;
    if (first != record) if (shadow) |cast| {
        var painted = records[record];
        painted.color = cast.color;
        painted = painted.faded(alpha);
        if (!std.meta.eql(records[record], painted)) {
            records[record] = painted;
            segment.generation +%= 1;
            changed = true;
        }
    };
    while (left != 0 and first < records.len and records[first].kind == .quad) : (first += 1) {
        // The curve that cuts the background under one cell.
        if (records[first].isCurve()) continue;
        changed = recolorFragments(segment, first, 1, background, alpha) or changed;
        left -= 1;
    }
    return changed;
}

/// Gives the `count` quads from record `first` of `segment`, the fragments
/// of an inline box that paint drew one after another, the background and
/// the border's color of `look`, faded by `alpha`, and returns whether a
/// record changed. Each keeps its rectangle and the edges that
/// css-break-3 section 5.4 gave it, so a look shows on every line the box
/// reaches. A range that a failed paint left behind changes nothing.
fn recolorFragments(segment: *scene.Segment, first: u32, count: usize, look: Tape.Paint, alpha: f32) bool {
    const records = segment.records.items;
    if (first > records.len or records.len - first < count) return false;
    var changed = false;
    for (records[first..][0..count]) |*record| {
        if (record.kind != .quad) break;
        var painted = record.*;
        painted.color = look.background;
        painted.border_color = look.border_color;
        const faded = painted.faded(alpha);
        if (std.meta.eql(record.*, faded)) continue;
        record.* = faded;
        changed = true;
    }
    // `Window.damageLooks` damages two records for a look, so past those the
    // generation moves on once more, which has it damage the segment whole.
    if (changed) segment.generation +%= if (count > 2) 2 else 1;
    return changed;
}

/// Rewrites the glyph records of the texts and icons inside element `node`
/// of view `index` that take their color from the element or from one
/// around it, each to the color it shows now, those of the views mounted
/// inside it among them, and adds where they show to the damage. `state` is what
/// the pointer and the keyboard are doing to element `node`. Returns whether a
/// record changed.
fn tintInside(core: *Core, index: u32, node: u32, state: State) bool {
    const views = core.views.slice();
    const tape = &views.items(.tape)[index];
    const own = views.items(.segment)[index];
    const segment = &core.scene.segments.items[own];
    const nodes = tape.nodes.slice();
    var changed = false;
    // Whether a record outside the view's segment changed.
    var elsewhere = false;
    for (node + 1..nodes.items(.end)[node]) |n| {
        const payload = nodes.items(.payload)[n];
        switch (nodes.items(.kind)[n]) {
            .box => {},
            .slot => elsewhere = tintSlot(core, index, @intCast(n), node, state) or elsewhere,
            .text => {
                const run = tape.texts.items[payload];
                if (run.color_source > node) continue;
                const color = lookColor(core, tape, n, run.color_source, node, state) orelse run.color;
                if (run.end_record & Tape.Text.held_flag != 0) {
                    elsewhere = tintHeld(core, index, @intCast(n), color) or elsewhere;
                    continue;
                }
                changed = recolorText(tape, segment.records.items, n, color, alphaOf(tape, n)) or changed;
            },
            .icon => {
                const drawn = tape.icons.items[payload];
                if (drawn.color_source > node or drawn.record == Tape.Target.no_record) continue;
                const color = lookColor(core, tape, n, drawn.color_source, node, state) orelse drawn.color;
                if (drawn.record & Tape.Text.held_flag != 0) {
                    elsewhere = tintHeld(core, index, @intCast(n), color) or elsewhere;
                    continue;
                }
                changed = recolor(segment.records.items, drawn.record, drawn.record + 1, color, alphaOf(tape, n)) or changed;
            },
        }
    }
    if (tape.decorations != null) tintLines(core, index, node, node, state, null).addTo(&changed, &elsewhere);
    if (tape.text_shadows != null) changed = tintShadows(core, tape, segment, node, node, state, null, .tint) or changed;
    if (!changed) return elsewhere;
    segment.generation +%= 1;
    const drawn = core.scene.drawn.items;
    // `Window.damageLooks` damages the element, outside which a text may stand,
    // and `compose` compares a painted segment with what was drawn.
    if (core.scene.has_damage and own < drawn.len and drawn[own].state == .composed) animation.damageInside(core, index, node + 1, node, false);
    return true;
}

/// `recolorText` or `recolor` for text or icon `n` of view `index`, whose records
/// are in the segment of a plane or of what the view hands to the view around it.
/// Colors the shadows of the text with it, and adds where they show to the damage.
/// Out of line, as few texts stand there.
noinline fn tintHeld(core: *Core, index: u32, n: u32, color: Color) bool {
    const views = core.views.slice();
    const tape = &views.items(.tape)[index];
    const own = views.items(.segment)[index];
    const held = scene.heldSegment(&core.scene, tape, own, n) orelse return false;
    const segment = &core.scene.segments.items[held];
    const records = segment.records.items;
    const alpha = alphaOf(tape, n);
    const payload = tape.nodes.items(.payload)[n];
    var first: u32 = undefined;
    switch (tape.nodes.items(.kind)[n]) {
        .text => {
            // `recolorText` reads where the records are from the text.
            const run = &tape.texts.items[payload];
            const kept = .{ run.first_record, run.end_record };
            defer run.first_record, run.end_record = kept;
            run.first_record &= ~Tape.Text.held_flag;
            run.end_record &= ~Tape.Text.held_flag;
            first = run.first_record;
            const is_changed = recolorText(tape, records, n, color, alpha);
            if (!text_shadow.recolor(tape, records, n, color, alpha) and !is_changed) return false;
        },
        .icon => {
            first = tape.icons.items[payload].record & ~Tape.Text.held_flag;
            if (!recolor(records, first, first + 1, color, alpha)) return false;
        },
        .box, .slot => unreachable,
    }
    segment.generation +%= 1;
    scene.damageHeld(&core.scene, own, held, first);
    return true;
}

/// Rewrites the records of the lines in `currentcolor` that element `node`
/// of `tape` and the elements inside it drew, where the element takes its
/// color from `node` or from one around it, to the color it shows now, as
/// `tintInside` rewrites its texts: that of the innermost look from the
/// element out to where it takes its color from that sets one and
/// applies, or its color at rest. A look of an element between it and its
/// text colors the text and not the lines (css-text-decor-3 §2.3).
/// Element `looked` is in `state`, and `around` is the color that the slot of the
/// view hands it where a look sets one. The damage takes the lines that changed
/// outside the view's segment. Out of line, as few tapes decorate a text.
noinline fn tintLines(core: *Core, index: u32, node: u32, looked: u32, state: State, around: ?Color) Changed {
    const views = core.views.slice();
    const tape = &views.items(.tape)[index];
    const own = views.items(.segment)[index];
    const segment = &core.scene.segments.items[own];
    const end = tape.nodes.items(.end)[node];
    var changed: Changed = .{};
    for (text_decoration.drawnOf(tape)) |*drawn| {
        // `recolorText` recolors those of a first line and a first letter.
        const decor = switch (drawn.by) {
            .decor => |decor| decor,
            .first_line, .first_letter => continue,
        };
        const element = tape.decors.items[decor].node;
        if (element < node or element >= end) continue;
        const source = colorSource(tape, element);
        if (source > node) continue;
        // A step recolors the lines across the texts that take the color alone.
        const follows = tape.texts.items[tape.nodes.items(.payload)[drawn.text]].color_source <= node;
        const color = lookColorFrom(core, tape, element, source, looked, state, if (follows) .on_its_way else .at_its_end) orelse around orelse text_decoration.restColor(tape, decor, drawn.text);
        const alpha = alphaOf(tape, drawn.text);
        if (!scene.isHeld(tape, drawn.text)) {
            changed.own = drawn.recolor(segment.records.items, color, alpha) or changed.own;
            continue;
        }
        const held = scene.heldSegment(&core.scene, tape, own, drawn.text) orelse continue;
        if (!drawn.recolor(core.scene.segments.items[held].records.items, color, alpha)) continue;
        core.scene.segments.items[held].generation +%= 1;
        scene.damageHeld(&core.scene, own, held, drawn.first);
        changed.elsewhere = true;
    }
    return changed;
}

/// Where `tintLines` changed a record: in the view's own segment, or in one that
/// holds a text of the view elsewhere.
const Changed = struct {
    own: bool = false,
    elsewhere: bool = false,

    fn addTo(changed: Changed, own: *bool, elsewhere: *bool) void {
        own.* = own.* or changed.own;
        elsewhere.* = elsewhere.* or changed.elsewhere;
    }
};

/// What `tintShadows` rewrites the shadows for: a look's color, which
/// reaches the texts that take their color from the element whose look
/// changed, or an opacity, which reaches every text inside it.
const Reach = enum { tint, fade };

/// Rewrites the records of the shadows that the texts inside element `node`
/// of `tape` cast, as `tintInside`, `tintMounted` and `fadeInside` rewrite
/// those texts: each in its own color or, for `currentcolor`, in the color
/// its text shows now, faded by the opacity around its text. With `reach` at
/// `tint`, it passes over a text that takes its color from an element inside
/// `node`, and it leaves those of a text held elsewhere to `tintHeld`. Out of
/// line, so a tape whose texts cast no shadow pays one test.
/// Returns whether a record changed, after it moved the segment's generation.
noinline fn tintShadows(core: *const Core, tape: *const Tape, segment: *scene.Segment, node: u32, looked: u32, state: State, around: ?Color, comptime reach: Reach) bool {
    const nodes = tape.nodes.slice();
    const end = nodes.items(.end)[node];
    var changed = false;
    for (tape.text_shadows.?.drawn.items) |drawn| {
        if (drawn.text <= node or drawn.text >= end) continue;
        const run = tape.texts.items[nodes.items(.payload)[drawn.text]];
        if (reach == .tint and run.color_source > node) continue;
        if (run.end_record & Tape.Text.held_flag != 0) continue;
        const color = lookColor(core, tape, drawn.text, run.color_source, looked, state) orelse around orelse run.color;
        changed = text_shadow.recolorRange(segment.records.items, drawn.first, drawn.end, drawn.color orelse color, alphaOf(tape, drawn.text)) or changed;
    }
    // A shadow reaches past the record of the element whose look changed,
    // which is all that `Window.damageLooks` damages for a look. A second
    // move of the generation says that something else rewrote the segment
    // too, so that it damages the segment whole, the shadows among it.
    if (changed) segment.generation +%= 1;
    return changed;
}

/// Rewrites the glyph records of the texts and icons of the view that slot
/// `slot` of view `index` mounts, and of the views mounted in it, that take
/// their color from the slot, after the look of element `looked` around the
/// slot changed to `state`. A look inside the mounted view, nearer the
/// text, colors it first, and an element between `looked` and the slot
/// that set a text color keeps the look from it, as `color_source` keeps
/// it inside one view. Out of line, as few elements with a look mount a
/// view. Returns whether a record changed.
noinline fn tintSlot(core: *Core, index: u32, slot: u32, looked: u32, state: State) bool {
    const views = core.views.slice();
    const tape = &views.items(.tape)[index];
    if (slotSource(tape, slot) > looked) return false;
    const around = slotLookColor(core, tape, slot, looked, state);
    return tintMounted(core, tape.nodes.items(.payload)[slot], around);
}

/// The color the looks around slot `slot` of `tape` give the texts that
/// take their color from it, nearest first, or null where none sets one.
fn slotLookColor(core: *const Core, tape: *const Tape, slot: u32, looked: u32, state: State) ?Color {
    if (tape.targetOf(slot)) |found| {
        const target = &tape.targets.items[found];
        if (target.flags.tints) {
            if (colorOf(target.*, stateOf(core, tape.nodes.items(.key)[slot]))) |color| return color;
        }
    }
    return lookColor(core, tape, slot, slotSource(tape, slot), looked, state);
}

/// The innermost element around slot `slot` of `tape` that set a text
/// color with `Ui.styleText`, or the root, as `Tape.Text.color_source`
/// names it for a text.
fn slotSource(tape: *const Tape, slot: u32) u32 {
    return colorSource(tape, tape.nodes.items(.parent)[slot]);
}

/// Element `n` of `tape` when it set a text color with `Ui.styleText`, or
/// else the innermost element around it that did, or the root.
fn colorSource(tape: *const Tape, n: u32) u32 {
    const parents = tape.nodes.items(.parent);
    var at = n;
    while (true) : (at = parents[at]) {
        if (std.sort.binarySearch(Tape.Inherited, tape.inherited.items, at, orderRecord)) |i| {
            if (tape.inherited.items[i].declared.color != null) return at;
        }
        if (parents[at] == at) return at;
    }
}

fn orderRecord(node: u32, record: Tape.Inherited) std.math.Order {
    return std.math.order(node, record.node);
}

/// Rewrites the records of the texts and icons of view `row` that take
/// their color from its slot, to what a look inside the view gives them or
/// else to `around`, or to their own color where neither sets one, and
/// goes on into the views it mounts where no element sets a color between.
fn tintMounted(core: *Core, row: u32, around: ?Color) bool {
    const views = core.views.slice();
    const tape = &views.items(.tape)[row];
    // A root that set a text color itself keeps every look around the slot
    // from what is inside it.
    if (text_color.setsColor(core, row, 0)) return false;
    const own = views.items(.segment)[row];
    const segment = &core.scene.segments.items[own];
    const was = segment.generation;
    const nodes = tape.nodes.slice();
    const state = stateOf(core, nodes.items(.key)[0]);
    var changed = false;
    // Whether a record outside the view's segment changed.
    var elsewhere = false;
    for (0..nodes.len) |n| {
        const payload = nodes.items(.payload)[n];
        switch (nodes.items(.kind)[n]) {
            .box => {},
            .slot => {
                if (slotSource(tape, @intCast(n)) != 0) continue;
                const color = slotLookColor(core, tape, @intCast(n), 0, state) orelse around;
                elsewhere = tintMounted(core, payload, color) or elsewhere;
            },
            .text => {
                const run = tape.texts.items[payload];
                if (run.color_source != 0) continue;
                const color = lookColor(core, tape, n, 0, 0, state) orelse around orelse run.color;
                if (run.end_record & Tape.Text.held_flag != 0) {
                    elsewhere = tintHeld(core, row, @intCast(n), color) or elsewhere;
                    continue;
                }
                changed = recolorText(tape, segment.records.items, n, color, alphaOf(tape, n)) or changed;
            },
            .icon => {
                const drawn = tape.icons.items[payload];
                if (drawn.color_source != 0 or drawn.record == Tape.Target.no_record) continue;
                const color = lookColor(core, tape, n, 0, 0, state) orelse around orelse drawn.color;
                if (drawn.record & Tape.Text.held_flag != 0) {
                    elsewhere = tintHeld(core, row, @intCast(n), color) or elsewhere;
                    continue;
                }
                changed = recolor(segment.records.items, drawn.record, drawn.record + 1, color, alphaOf(tape, n)) or changed;
            },
        }
    }
    if (tape.decorations != null) tintLines(core, row, 0, 0, state, around).addTo(&changed, &elsewhere);
    if (tape.text_shadows != null) changed = tintShadows(core, tape, segment, 0, 0, state, around, .tint) or changed;
    if (!changed) return elsewhere;
    segment.generation +%= 1;
    if (!core.scene.has_damage or own >= core.scene.drawn.items.len) return true;
    const drawn = &core.scene.drawn.items[own];
    switch (drawn.state) {
        .composed => animation.damageInside(core, row, 0, 0, false),
        // `compose` compares it with what was drawn.
        .painted => {},
        .held => {
            core.scene.damageMounted(own);
            return true;
        },
    }
    // The damage has these, and the caller counts none of them.
    drawn.generation +%= segment.generation -% was;
    return true;
}

/// Rewrites the records of what is inside element `node` of view `index`
/// to the alpha that the opacity of the elements around it gives it now,
/// after the opacity of `node` changed and its decor took the alpha it
/// gives: each text and icon in the color it shows now, and each element
/// with a look as `apply` rewrites it, as paint fades them. Returns false,
/// and changes nothing, where paint left no note of where the records are:
/// a tape with planes, a mounted view, an element with a decor of its own,
/// one that draws and has no look whose target holds its record, or a first
/// line or first letter with a box or lines.
pub fn fadeInside(core: *Core, index: u32, node: u32) bool {
    const views = core.views.slice();
    const tape = &views.items(.tape)[index];
    // Paint writes what is inside a plane to another segment.
    for (tape.declaredTransforms()) |declared| {
        if (declared.role != .none) return false;
    }
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const end = nodes.items(.end)[node];
    if (tape.paragraphScratch()) |paragraphs| for (paragraphs.firsts.items) |firsts| {
        if (firsts.node >= node and firsts.node < end and (firsts.hasBox() or firsts.hasLines())) return false;
    };
    for (node + 1..end) |at| switch (kinds[at]) {
        .slot => return false,
        .text, .icon => {},
        .box => {
            const n: u32 = @intCast(at);
            if (tape.decorOf(n) != null) return false;
            if (tape.targetOf(n)) |found| {
                const target = tape.targets.items[found];
                if (target.flags.hasAny(.looks)) {
                    if (target.record == Tape.Target.no_record) return false;
                    continue;
                }
            }
            const look = nodes.items(.paint)[n];
            const widths = look.border_widths;
            const has_border = widths.top > 0 or widths.right > 0 or widths.bottom > 0 or widths.left > 0;
            if (look.background.a != 0 or (look.border_color.a != 0 and has_border)) return false;
        },
    };
    const segment = &core.scene.segments.items[views.items(.segment)[index]];
    const records = segment.records.items;
    const none = std.math.maxInt(u32);
    var changed = false;
    for (node + 1..end) |n| {
        const payload = nodes.items(.payload)[n];
        switch (kinds[n]) {
            .slot => unreachable,
            .text => {
                const run = tape.texts.items[payload];
                const color = lookColor(core, tape, n, run.color_source, none, .{}) orelse run.color;
                changed = recolorText(tape, records, n, color, alphaOf(tape, n)) or changed;
            },
            .icon => {
                const drawn = tape.icons.items[payload];
                if (drawn.record == Tape.Target.no_record) continue;
                const color = lookColor(core, tape, n, drawn.color_source, none, .{}) orelse drawn.color;
                changed = recolor(records, drawn.record, drawn.record + 1, color, alphaOf(tape, n)) or changed;
            },
            .box => {
                const found = tape.targetOf(@intCast(n)) orelse continue;
                const target = &tape.targets.items[found];
                if (!target.flags.hasAny(.looks)) continue;
                target.alpha = alphaOf(tape, n);
                changed = apply(core, .{ .view = index, .target = @intCast(found) }, stateOf(core, nodes.items(.key)[n])) or changed;
            },
        }
    }
    if (tape.decorations != null) changed = tintLines(core, index, node, none, .{}, null).own or changed;
    if (tape.text_shadows != null) changed = tintShadows(core, tape, segment, node, none, .{}, null, .fade) or changed;
    if (changed) segment.generation +%= 1;
    return true;
}

/// The color that the looks around element `n` of `tape` give it, from its
/// parent out to element `source`, which it takes its color from: that of
/// the innermost whose look sets a color and applies, as a motion of that
/// color shows it, or null when none does. Element `looked` is in `state`,
/// and every other element in what the pointer and the keyboard are doing to
/// it now.
fn lookColor(core: *const Core, tape: *const Tape, n: usize, source: u32, looked: u32, state: State) ?Color {
    return lookColorFrom(core, tape, tape.nodes.items(.parent)[n], source, looked, state, .on_its_way);
}

/// `lookColor` from element `from` out, its own look first, or with `at_its_end`
/// the color that a transition goes to.
fn lookColorFrom(core: *const Core, tape: *const Tape, from: u32, source: u32, looked: u32, state: State, shows: enum { on_its_way, at_its_end }) ?Color {
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    var at = from;
    while (at >= source) : (at = parents[at]) {
        if (tape.targetOf(at)) |found| {
            const target = &tape.targets.items[found];
            if (target.flags.tints) {
                const key = nodes.items(.key)[at];
                const around = if (at == looked) state else stateOf(core, key);
                if (colorOf(target.*, around)) |color| {
                    const table = &core.scene.animations;
                    if (table.entries.count() == 0) return color;
                    if (shows == .at_its_end) return if (animation.isHeld(table, key, .initOne(.color))) null else color;
                    return text_color.shownOf(table, tape, key) orelse color;
                }
            }
        }
        // The root is its own parent.
        if (parents[at] == at) break;
    }
    return null;
}

/// What multiplies the alpha of the records of element `n` of `tape`: the
/// alpha that paint gave the innermost element around it whose opacity is
/// not one, which holds the opacity of those around it too, or one.
pub fn alphaOf(tape: *const Tape, n: usize) f32 {
    const parents = tape.nodes.items(.parent);
    var at = parents[n];
    while (true) : (at = parents[at]) {
        if (tape.decorOf(at)) |found| {
            const decor = tape.decors.items[found];
            if (decor.opacity != 1) return decor.alpha;
        }
        if (parents[at] == at) return 1;
    }
}

/// Gives the glyph records from `first` up to `end` the color `color`, as
/// `text.System.emit` colors them, faded by `alpha` as `scene.Record.faded`
/// fades them: a glyph of coverage takes the color whole, and a glyph in
/// color takes its alpha. Returns whether a record changed. A range that a
/// failed paint left behind may pass the records, and changes nothing.
pub fn recolor(records: []scene.Record, first: u32, end: u32, color: Color, alpha: f32) bool {
    if (first > end or end > records.len) return false;
    const a: u8 = @round(@as(f32, @floatFromInt(color.a)) * alpha);
    var changed = false;
    for (records[first..end]) |*record| {
        const next: Color = switch (record.kind) {
            .glyph => .{ .r = color.r, .g = color.g, .b = color.b, .a = a },
            .image => .{ .r = 255, .g = 255, .b = 255, .a = a },
            .quad, .shadow, .gradient => continue,
        };
        if (std.meta.eql(record.color, next)) continue;
        record.color = next;
        changed = true;
    }
    return changed;
}

/// `recolor` for the glyphs of text `n` of `tape`, of which a styled first
/// line or first letter keeps a color of its own.
pub inline fn recolorText(tape: *const Tape, records: []scene.Record, n: usize, color: Color, alpha: f32) bool {
    if (tape.paragraphScratch()) |paragraphs| {
        if (paragraphs.firsts.items.len != 0) return typographic.recolorRun(tape, records, @intCast(n), color, alpha);
    }
    const run = &tape.texts.items[tape.nodes.items(.payload)[n]];
    return recolor(records, run.first_record, run.end_record, color, alpha);
}

const testing = std.testing;

test resolve {
    const base: Tape.Paint = .{ .background = .rgb(0x111111), .border_color = .rgb(0x222222), .border_widths = .all(1), .radius = .all(2) };
    const target: Tape.Target = .init(0, .{
        .hover = .{ .background = .rgb(0x333333), .border_color = .rgb(0x444444) },
        .active = .{ .background = .rgb(0x555555) },
        .focus = .{ .background = .rgb(0x666666), .border_color = .rgb(0x777777) },
    });

    try testing.expectEqual(base, resolve(base, target, .{}));

    const hovered = resolve(base, target, .{ .hovered = true });
    try testing.expectEqual(Color.rgb(0x333333), hovered.background);
    try testing.expectEqual(Color.rgb(0x444444), hovered.border_color);
    // A look changes colors and nothing layout or the shape reads.
    try testing.expectEqual(base.border_widths, hovered.border_widths);
    try testing.expectEqual(base.radius, hovered.radius);

    // The active look wins where both set a field, and hover keeps the rest.
    const pressed = resolve(base, target, .{ .hovered = true, .pressed = true });
    try testing.expectEqual(Color.rgb(0x555555), pressed.background);
    try testing.expectEqual(Color.rgb(0x444444), pressed.border_color);

    // Focus is under the pointer's looks.
    const focused = resolve(base, target, .{ .focused = true });
    try testing.expectEqual(Color.rgb(0x666666), focused.background);
    try testing.expectEqual(Color.rgb(0x777777), focused.border_color);
    const both = resolve(base, target, .{ .focused = true, .hovered = true });
    try testing.expectEqual(Color.rgb(0x333333), both.background);
}

test resolveDeclared {
    const button: style.Box = .{
        .background = .rgb(0x111111),
        .border = .{ .widths = .all(2), .color = .rgb(0x222222) },
        .shadow = .{ .blur = 4 },
        .hover = .{ .background = .rgb(0x333333) },
        .disabled = .{ .background = .rgb(0x444444), .shadow_color = .rgb(0x555555) },
        .clickable = true,
        .focusable = true,
        .draggable = true,
        .cursor = .pointer,
    };
    try testing.expectEqual(button, resolveDeclared(button));

    var declared = button;
    declared.states.insert(.disabled);
    const disabled = resolveDeclared(declared);
    try testing.expectEqual(Color.rgb(0x444444), disabled.background);
    // What the look leaves alone stays as declared, and so does every field
    // that layout reads.
    try testing.expectEqual(button.border, disabled.border);
    try testing.expectEqual(button.padding, disabled.padding);
    try testing.expectEqual(Color.rgb(0x555555), disabled.shadow.?.color);
    try testing.expectEqual(button.shadow.?.blur, disabled.shadow.?.blur);
    try testing.expect(!disabled.hover.isSet());
    try testing.expect(!disabled.clickable and !disabled.focusable and !disabled.draggable);
    try testing.expectEqual(style.Cursor.pointer, disabled.cursor);
    try testing.expectEqual(disabled, resolveDeclared(disabled));
}

test colorOf {
    const target: Tape.Target = .init(0, .{
        .hover = .{ .color = .rgb(0x333333) },
        .active = .{ .background = .rgb(0x555555) },
        .focus = .{ .color = .rgb(0x666666) },
    });
    try testing.expect(target.flags.tints);
    try testing.expectEqual(null, colorOf(target, .{}));
    try testing.expectEqual(Color.rgb(0x333333), colorOf(target, .{ .hovered = true }));
    // A look that sets no color leaves the one under it.
    try testing.expectEqual(Color.rgb(0x333333), colorOf(target, .{ .hovered = true, .pressed = true }));
    try testing.expectEqual(Color.rgb(0x666666), colorOf(target, .{ .focused = true }));
    try testing.expectEqual(Color.rgb(0x333333), colorOf(target, .{ .focused = true, .hovered = true }));
}

const Harness = @import("testing.zig").Harness;
const TestWindow = @import("testing.zig").Window;
const Ui = @import("Ui.zig");

/// The colors of a button that a render may disable.
const button_paint = struct {
    const rest: Color = .rgb(0x2563eb);
    const hover: Color = .rgb(0x1d4ed8);
    const ring: Color = .rgb(0xf59e0b);
    const grey: Color = .rgb(0x9ca3af);
};

/// A clickable card with two buttons in a row inside it: `save`, which the
/// props may disable and give a pointer shape, and `next`. Each counts its
/// clicks in `clicks`, in that order after the card's.
const Form = struct {
    pub const Props = struct { runs: *u32, clicks: *[3]u32, disabled: *const bool, cursor: style.Cursor = .auto };

    pub fn render(_: *Form, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const card = ui.open(.{ .id = .named("card"), .direction = .row, .width = .fill, .height = .fill, .padding = .all(10), .gap = 10, .clickable = true });
        defer ui.close(card);
        if (ui.wasClicked(card)) props.clicks[0] += 1;
        const looks: style.Box = .{
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 20 },
            .background = button_paint.rest,
            .border = .{ .widths = .all(1), .color = button_paint.rest },
            .hover = .{ .background = button_paint.hover },
            .focus = .{ .border_color = button_paint.ring },
            .disabled = .{ .background = button_paint.grey, .border_color = button_paint.grey },
            .clickable = true,
            .focusable = true,
        };
        const save = ui.open(looks.with(.{ .id = .named("save"), .cursor = props.cursor, .states = .init(.{ .disabled = props.disabled.* }) }));
        if (ui.wasClicked(save)) props.clicks[1] += 1;
        ui.close(save);
        const next = ui.open(looks.with(.{ .id = .named("next") }));
        if (ui.wasClicked(next)) props.clicks[2] += 1;
        ui.close(next);
    }
};

/// The record of the element `target` names, which paints a quad.
fn recordOf(driver: *const Harness.Driver, target: Harness.Target) !scene.Record {
    const rect = (try driver.find(target)).rect;
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.rect, rect)) return record;
    }
    return error.TestUnexpectedResult;
}

test "a disabled element paints its disabled look and lets clicks and the focus pass it by" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    var clicks: [3]u32 = @splat(0);
    var disabled = true;
    const driver = try harness.openWindow(Form, .{ .runs = &runs, .clicks = &clicks, .disabled = &disabled }, .{ .size = .{ .w = 120, .h = 40 } });

    const at_rest = try recordOf(driver, .{ .id = .named("save") });
    try testing.expectEqual(button_paint.grey, at_rest.color);
    try testing.expectEqual(button_paint.grey, at_rest.border_color);

    // The pointer passes through it to the card, which takes the click.
    try driver.click(.{ .id = .named("save") });
    try testing.expectEqual([3]u32{ 1, 0, 0 }, clicks);
    try testing.expectEqual(at_rest, try recordOf(driver, .{ .id = .named("save") }));

    const before = runs;
    try driver.hover(.{ .id = .named("save") });
    try testing.expectEqual(before, runs);
    try testing.expectEqual(0, driver.lastFrame().stats.records_patched);
    try testing.expectEqual(at_rest, try recordOf(driver, .{ .id = .named("save") }));

    // The focus goes from nothing to `next`, past it.
    try driver.leave();
    try driver.key("tab");
    try testing.expectEqual(button_paint.ring, (try recordOf(driver, .{ .id = .named("next") })).border_color);
    try testing.expectEqual(button_paint.grey, (try recordOf(driver, .{ .id = .named("save") })).border_color);
    try driver.key("tab");
    try testing.expectEqual(button_paint.ring, (try recordOf(driver, .{ .id = .named("next") })).border_color);
}

test "an element a render enables again takes clicks and shows its looks, and one it disables loses the focus" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    var clicks: [3]u32 = @splat(0);
    var disabled = true;
    const driver = try harness.openWindow(Form, .{ .runs = &runs, .clicks = &clicks, .disabled = &disabled }, .{ .size = .{ .w = 120, .h = 40 } });

    disabled = false;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(button_paint.rest, (try recordOf(driver, .{ .id = .named("save") })).color);
    try driver.hover(.{ .id = .named("save") });
    try testing.expectEqual(button_paint.hover, (try recordOf(driver, .{ .id = .named("save") })).color);
    try driver.click(.{ .id = .named("save") });
    try testing.expectEqual([3]u32{ 0, 1, 0 }, clicks);
    try testing.expectEqual(button_paint.ring, (try recordOf(driver, .{ .id = .named("save") })).border_color);

    disabled = true;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(null, driver.window.core.focused);
    const record = try recordOf(driver, .{ .id = .named("save") });
    try testing.expectEqual(button_paint.grey, record.color);
    try testing.expectEqual(button_paint.grey, record.border_color);
}

test "a disabled element with a pointer shape shows the shape and still takes no click, look or focus" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    var clicks: [3]u32 = @splat(0);
    const disabled = true;
    const driver = try harness.openWindow(Form, .{ .runs = &runs, .clicks = &clicks, .disabled = &disabled, .cursor = .not_allowed }, .{ .size = .{ .w = 120, .h = 40 } });

    try driver.hover(.{ .id = .named("save") });
    try testing.expectEqual(style.Cursor.not_allowed, driver.cursor());
    try testing.expectEqual(0, driver.lastFrame().stats.records_patched);
    // A press on it lands on the clickable card around it, as on any
    // element that takes no click.
    try driver.click(.{ .id = .named("save") });
    try testing.expectEqual([3]u32{ 1, 0, 0 }, clicks);
    try testing.expectEqual(null, driver.window.core.focused);
    try testing.expectEqual(button_paint.grey, (try recordOf(driver, .{ .id = .named("save") })).color);
    try driver.key("tab");
    try testing.expectEqual(button_paint.ring, (try recordOf(driver, .{ .id = .named("next") })).border_color);
}

const icon_set = @import("icon.zig").set;

/// The colors of the glyph records a window draws, in order.
fn glyphColors(driver: *const Harness.Driver, out: []Color) ![]const Color {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var len: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        out[len] = record.color;
        len += 1;
    }
    return out[0..len];
}

/// Checks that every glyph `driver`'s window draws shows as far as
/// `opacity` says.
fn expectGlyphsShow(driver: *const Harness.Driver, opacity: f32) !void {
    const placed = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    for (placed) |drawn| {
        if (drawn.record.kind != .glyph) continue;
        try testing.expectApproxEqAbs(opacity, drawn.opacity * @as(f32, @floatFromInt(drawn.record.color.a)) / 255, 0.002);
    }
}

/// A button whose looks color its icon and its label, which take their
/// color from around it, and leave alone a text of its own color and a
/// badge inside it that sets a text color of its own.
const Labelled = struct {
    pub const Props = struct { runs: *u32, opacity: f32 = 1 };

    const ink: Color = .rgb(0x101010);
    const lit: Color = .rgb(0x2080f0);
    const pressed: Color = .rgb(0xf02020);
    const own: Color = .rgb(0x00ff00);
    const muted: Color = .rgb(0x808080);

    pub fn render(_: *Labelled, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .opacity = props.opacity });
        defer ui.close(root);
        ui.styleText(.{ .color = ink, .size = 10 });
        const button = ui.open(.{
            .id = .named("button"),
            .direction = .row,
            .gap = 4,
            .padding = .all(4),
            .hover = .{ .color = lit },
            .active = .{ .color = pressed },
            .clickable = true,
        });
        defer ui.close(button);
        ui.icon(icon_set.check, .{});
        ui.write("ok", .{});
        ui.write("!", .{ .color = own });
        const badge = ui.open(.{ .direction = .row });
        defer ui.close(badge);
        ui.styleText(.{ .color = muted });
        ui.write("3", .{});
        ui.icon(icon_set.plus, .{});
    }
};

test "a look's color reaches the texts and icons that take their color from around it, and runs no body" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    const driver = try harness.openWindow(Labelled, .{ .runs = &runs }, .{ .size = .{ .w = 200, .h = 60 } });
    const L = Labelled;
    var buffer: [8]Color = undefined;
    // The icon, the two glyphs of "ok", "!", "3" and the icon in the badge.
    try testing.expectEqualSlices(Color, &.{ L.ink, L.ink, L.ink, L.own, L.muted, L.muted }, try glyphColors(driver, &buffer));

    try driver.hover(.{ .id = .named("button") });
    try testing.expectEqualSlices(Color, &.{ L.lit, L.lit, L.lit, L.own, L.muted, L.muted }, try glyphColors(driver, &buffer));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    try testing.expectEqual(1, driver.lastFrame().stats.records_patched);

    try driver.press(.{ .id = .named("button") });
    try testing.expectEqualSlices(Color, &.{ L.pressed, L.pressed, L.pressed, L.own, L.muted, L.muted }, try glyphColors(driver, &buffer));
    try driver.release();
    try testing.expectEqualSlices(Color, &.{ L.lit, L.lit, L.lit, L.own, L.muted, L.muted }, try glyphColors(driver, &buffer));

    try driver.leave();
    try testing.expectEqualSlices(Color, &.{ L.ink, L.ink, L.ink, L.own, L.muted, L.muted }, try glyphColors(driver, &buffer));
    // The body ran for the first frame, and for the click in an event pass
    // and then to render. The hover and the press ran nothing.
    try testing.expectEqual(3, runs);
}

/// A view that hands the view around it a bar of three tools, which holds
/// an open menu with an item that looks different under the pointer.
const Barred = struct {
    pub const Props = struct {};

    const tool: Color = .rgb(0x00ff00);
    const item: Color = .rgb(0x0000ff);
    const lit: Color = .rgb(0xff0000);
    const ink: Color = .rgb(0x101010);

    pub fn render(_: *Barred, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Message, .{}, .{ .width = .fill });
    }

    const Message = struct {
        pub const Props = struct {};

        pub fn render(_: *Message, ui: *Ui, _: Message.Props) !void {
            const row = ui.open(.{ .width = .fill, .height = .{ .fixed = 40 }, .background = .rgb(0x808080) });
            defer ui.close(row);
            ui.styleText(.{ .color = ink, .size = 10 });
            const bar = ui.open(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 0 } }, .direction = .row });
            defer ui.close(bar);
            var last: Ui.Node = undefined;
            for (0..3) |index| {
                last = ui.open(.{ .id = .index(index), .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = tool });
                ui.close(last);
            }
            const menu = ui.open(.{ .position = .{ .anchored = .{ .to = last } }, .background = .rgb(0xffffff) });
            defer ui.close(menu);
            const reply = ui.open(.{ .id = .named("item"), .background = item, .hover = .{ .background = lit, .color = item }, .clickable = true });
            defer ui.close(reply);
            ui.write("ok", .{});
        }
    };

    fn count(records: []const scene.Record, color: Color) usize {
        var found: usize = 0;
        for (records) |record| found += @intFromBool(record.kind == .quad and record.rect.w > 0 and std.meta.eql(record.color, color));
        return found;
    }
};

test "a look of an item in a menu that a positioned bar holds changes the item and nothing of the bar" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Barred, .{}, .{ .size = .{ .w = 200, .h = 120 } });
    var buffer: [8]Color = undefined;
    try testing.expectEqualSlices(Color, &.{ Barred.ink, Barred.ink }, try glyphColors(driver, &buffer));
    try driver.hover(.{ .id = .named("item") });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(3, Barred.count(records, Barred.tool));
    try testing.expectEqual(1, Barred.count(records, Barred.lit));
    try testing.expectEqual(0, Barred.count(records, Barred.item));
    try testing.expectEqualSlices(Color, &.{ Barred.item, Barred.item }, try glyphColors(driver, &buffer));
}

/// A button whose look colors a label in a view it mounts, beside a view
/// that sets a text color of its own.
const Mounting = struct {
    pub const Props = struct { fade: ?*const style.Transition = null };

    const ink: Color = .rgb(0x101010);
    const lit: Color = .rgb(0x2080f0);
    const own: Color = .rgb(0x00ff00);

    pub fn render(_: *Mounting, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(root);
        ui.styleText(.{ .color = ink, .size = 10 });
        const button = ui.open(.{ .id = .named("button"), .direction = .row, .gap = 4, .padding = .all(4), .hover = .{ .color = lit }, .clickable = true, .transition = props.fade });
        defer ui.close(button);
        _ = ui.mount(Label, .{ .color = null }, .{ .id = .named("plain") });
        _ = ui.mount(Label, .{ .color = own }, .{ .id = .named("own") });
    }

    const Label = struct {
        pub const Props = struct { color: ?Color };

        pub fn render(_: *Label, ui: *Ui, props: Label.Props) !void {
            const root = ui.open(.{});
            defer ui.close(root);
            if (props.color) |color| ui.styleText(.{ .color = color });
            ui.write("a", .{});
        }
    };
};

test "a look's color reaches the texts of a view mounted inside the element, and not one that sets its own" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Mounting, .{}, .{ .size = .{ .w = 200, .h = 60 } });
    const M = Mounting;
    var buffer: [4]Color = undefined;
    try testing.expectEqualSlices(Color, &.{ M.ink, M.own }, try glyphColors(driver, &buffer));
    try driver.hover(.{ .id = .named("button") });
    try testing.expectEqualSlices(Color, &.{ M.lit, M.own }, try glyphColors(driver, &buffer));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try driver.leave();
    try testing.expectEqualSlices(Color, &.{ M.ink, M.own }, try glyphColors(driver, &buffer));
}

test "a transition of the color of a look reaches the texts of a view mounted inside the element" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const fade: style.Transition = .{ .properties = .initOne(.color), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };
    const driver = try harness.openWindow(Mounting, .{ .fade = &fade }, .{ .size = .{ .w = 200, .h = 60 } });
    const M = Mounting;
    const half: Color = .rgb(0x184880);
    var buffer: [4]Color = undefined;
    try driver.hover(.{ .id = .named("button") });
    try testing.expectEqualSlices(Color, &.{ M.ink, M.own }, try glyphColors(driver, &buffer));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqualSlices(Color, &.{ half, M.own }, try glyphColors(driver, &buffer));
    try harness.advance(.fromMilliseconds(600));
    try testing.expectEqualSlices(Color, &.{ M.lit, M.own }, try glyphColors(driver, &buffer));
    try driver.leave();
    try testing.expectEqualSlices(Color, &.{ M.lit, M.own }, try glyphColors(driver, &buffer));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqualSlices(Color, &.{ half, M.own }, try glyphColors(driver, &buffer));
    try harness.advance(.fromMilliseconds(600));
    try testing.expectEqualSlices(Color, &.{ M.ink, M.own }, try glyphColors(driver, &buffer));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
}

test "a look's color fades with the opacity around the text" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    const driver = try harness.openWindow(Labelled, .{ .runs = &runs, .opacity = 0.5 }, .{ .size = .{ .w = 200, .h = 60 } });
    try expectGlyphsShow(driver, 0.5);

    try driver.hover(.{ .id = .named("button") });
    var buffer: [8]Color = undefined;
    const colors = try glyphColors(driver, &buffer);
    try testing.expectEqual(Labelled.lit.r, colors[0].r);
    try expectGlyphsShow(driver, 0.5);
}

/// A card whose hover look colors what is inside it, around a button with a
/// hover look of another color.
const Card = struct {
    pub const Props = struct {};

    const ink: Color = .rgb(0x101010);
    const card: Color = .rgb(0x0000aa);
    const button: Color = .rgb(0xaa0000);

    pub fn render(_: *Card, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .id = .named("card"), .width = .fill, .height = .fill, .padding = .all(20), .hover = .{ .color = card } });
        defer ui.close(root);
        ui.styleText(.{ .color = ink, .size = 10 });
        {
            const inner = ui.open(.{ .id = .named("button"), .padding = .all(4), .hover = .{ .color = button }, .focus = .{ .color = button }, .focusable = true });
            defer ui.close(inner);
            ui.write("b", .{});
        }
        ui.write("c", .{});
    }
};

test "the innermost look that sets a color wins, and the one around it takes over when it ends" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    var buffer: [4]Color = undefined;
    try testing.expectEqualSlices(Color, &.{ Card.ink, Card.ink }, try glyphColors(driver, &buffer));

    try driver.hover(.{ .id = .named("button") });
    try testing.expectEqualSlices(Color, &.{ Card.button, Card.card }, try glyphColors(driver, &buffer));
    // Off the button and still on the card: the button's text takes the
    // card's color through it.
    try driver.moveTo(.{ .x = 150, .y = 80 });
    try testing.expectEqualSlices(Color, &.{ Card.card, Card.card }, try glyphColors(driver, &buffer));
    try driver.leave();
    try testing.expectEqualSlices(Color, &.{ Card.ink, Card.ink }, try glyphColors(driver, &buffer));

    try driver.key("tab");
    try testing.expectEqualSlices(Color, &.{ Card.button, Card.ink }, try glyphColors(driver, &buffer));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
}

test "a warm frame after a look colors texts and icons allocates nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    const driver = try harness.openWindow(Labelled, .{ .runs = &runs }, .{ .size = .{ .w = 200, .h = 60 } });
    try driver.hover(.{ .id = .named("button") });
    try driver.leave();
    driver.window.invalidate();
    try driver.settle();

    try driver.hover(.{ .id = .named("button") });
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
    try driver.leave();
    try testing.expectEqual(0, driver.lastFrame().allocated_bytes);
}

/// A button that the props may disable, with a label that takes the
/// button's text color and a badge inside it that sets its own.
const Muted = struct {
    pub const Props = struct { disabled: *const bool };

    pub fn render(_: *Muted, ui: *Ui, props: Props) !void {
        const button = ui.open(.{ .padding = .all(4), .disabled = .{ .color = button_paint.grey }, .states = .init(.{ .disabled = props.disabled.* }) });
        defer ui.close(button);
        ui.styleText(.{ .color = .rgb(0xffffff) });
        ui.write("ok", .{});
        const badge = ui.open(.{});
        defer ui.close(badge);
        ui.styleText(.{ .color = .rgb(0xff0000) });
        ui.write("!", .{});
    }
};

test "a disabled look's color reaches the texts inside the element, over its own text color" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var disabled = true;
    const driver = try harness.openWindow(Muted, .{ .disabled = &disabled }, .{});
    var buffer: [8]Color = undefined;
    const white: Color = .rgb(0xffffff);
    const red: Color = .rgb(0xff0000);
    try testing.expectEqualSlices(Color, &.{ button_paint.grey, button_paint.grey, red }, try glyphColors(driver, &buffer));

    disabled = false;
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqualSlices(Color, &.{ white, white, red }, try glyphColors(driver, &buffer));
}

/// A panel 100 by 40 turned a quarter about its middle, (50, 20), with a
/// box 20 by 20 sixty along it, which a turned panel shows from (50, 30) to
/// (70, 50), and whose hover look turns it from red to green.
const TurnedButton = struct {
    pub const Props = struct { runs: *u32 };

    const rest: Color = .rgb(0xff0000);
    const hover: Color = .rgb(0x00ff00);

    pub fn render(_: *TurnedButton, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const panel = ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 }, .direction = .row, .transform = .rotationZ(std.math.pi / 2.0), .background = .rgb(0x808080) });
        defer ui.close(panel);
        ui.close(ui.open(.{
            .id = .named("button"),
            .width = .{ .fixed = 20 },
            .height = .{ .fixed = 20 },
            .margin = .{ .left = .{ .fixed = 60 } },
            .background = rest,
            .hover = .{ .background = hover },
            .clickable = true,
        }));
    }
};

/// The color of the record that a plane of `driver`'s root view holds for
/// the hover look's box.
fn heldColor(driver: *const Harness.Driver) !Color {
    const core = &driver.window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const target: u32 = @intCast(tape.targetOf(1) orelse return error.TestUnexpectedResult);
    const held, const record = scene.heldLook(&core.scene, core.views.items(.segment)[Core.root], target) orelse return error.TestUnexpectedResult;
    return core.scene.segments.items[held].records.items[record].color;
}

test "a hover look on an element inside a turned plane rewrites the plane's record, and runs no body" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    const driver = try harness.openWindow(TurnedButton, .{ .runs = &runs }, .{ .has_damage = true, .size = .{ .w = 200, .h = 200 } });
    try testing.expectEqual(TurnedButton.rest, try heldColor(driver));
    const drawn = &driver.window.core.scene;
    drawn.damage.clear();
    // Where the turned panel shows the box, and where its own coordinates
    // would put it is the panel's gray.
    try driver.moveTo(.{ .x = 60, .y = 40 });
    try testing.expectEqual(TurnedButton.hover, try heldColor(driver));
    try testing.expectEqual(1, runs);
    try testing.expectEqual(1, driver.lastFrame().stats.records_patched);
    try testing.expect(drawn.damage.holds(.of(.{ .x = 50, .y = 30, .w = 20, .h = 20 }, drawn.scale, drawn.pixelSize())));
    try driver.moveTo(.{ .x = 150, .y = 150 });
    try testing.expectEqual(TurnedButton.rest, try heldColor(driver));
    try testing.expectEqual(1, runs);
}

/// Two tiles turned a little, each in a 3D context of its own, 10 by 10 at
/// (10, 10) and at (40, 10), in a group. A hover makes a tile green.
const TurnedTiles = struct {
    pub const Props = struct {};

    pub fn render(_: *TurnedTiles, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 30 }, .padding = .all(10), .gap = 20, .direction = .row, .filter = &.{.{ .brightness = 1 }} });
        defer ui.close(row);
        for (0..2) |i| ui.close(ui.open(.{
            .id = .index(i),
            .width = .{ .fixed = 10 },
            .height = .{ .fixed = 10 },
            .background = .rgb(0xff0000),
            .transform = .rotationX(0.2),
            .hover = .{ .background = .rgb(0x00ff00) },
        }));
    }
};

test "a look in a 3D context gives that context alone a new stamp and damages where it shows" {
    var window: TestWindow = try .init(testing.allocator, testing.io, TurnedTiles, .{}, .{ .has_damage = true, .size = .{ .w = 100, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const index = window.core.views.items(.segment)[Core.root];
    const contexts = drawn.spatial.items[index].contexts.items;
    try testing.expectEqual(2, contexts.len);
    const before = [2]u32{ contexts[0].stamp, contexts[1].stamp };
    drawn.damage.clear();
    try window.dispatch(.{ .pointer_move = .{ .x = 45, .y = 15 } });
    try testing.expectEqual(before[0], contexts[0].stamp);
    try testing.expectEqual(before[1] +% 1, contexts[1].stamp);
    // Its record in the view's segment, which a renderer hashes, says so too.
    const record = drawn.segments.items[index].records.items[contexts[1].record];
    try testing.expectEqual(scene.Record.context(1, contexts[1].box, contexts[1].stamp), record);
    const size = drawn.pixelSize();
    try testing.expect(drawn.damage.holds(.of(.{ .x = 40, .y = 11, .w = 10, .h = 8 }, drawn.scale, size)));
    for (drawn.damage.rects()) |rect| try testing.expect(!rect.overlaps(.of(.{ .x = 10, .y = 10, .w = 10, .h = 10 }, drawn.scale, size)));
}

/// A box turned a little that fades with a tile inside it as one picture,
/// where a view holds the tile or none does. A hover makes the tile green.
const FadedTile = struct {
    pub const Props = struct { is_view: bool };

    pub fn render(_: *FadedTile, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 30 }, .background = .rgb(0x0000ff), .transform = .rotationX(0.2), .opacity = 0.5 });
        defer ui.close(box);
        if (props.is_view) _ = ui.mount(Tile, .{}, .{ .id = .named("tile") }) else declareTile(ui);
    }

    const Tile = struct {
        pub const Props = struct {};

        pub fn render(_: *Tile, ui: *Ui, _: Tile.Props) !void {
            declareTile(ui);
        }
    };

    fn declareTile(ui: *Ui) void {
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = .rgb(0xff0000), .hover = .{ .background = .rgb(0x00ff00) } }));
    }
};

test "a look in a group that a plane holds gives what a renderer draws the group from a new stamp" {
    for ([_]bool{ false, true }) |is_view| {
        errdefer std.debug.print("{}\n", .{is_view});
        var window: TestWindow = try .init(testing.allocator, testing.io, FadedTile, .{ .is_view = is_view }, .{ .has_damage = true, .size = .{ .w = 100, .h = 60 } });
        defer window.deinit();
        try window.frame();
        const drawn = &window.core.scene;
        const copies = &drawn.spatial.items[drawn.inserted.plane_groups.segment].contexts;
        try testing.expectEqual(1, copies.items.len);
        const before = copies.items[0].stamp;
        try window.dispatch(.{ .pointer_move = .{ .x = 10, .y = 10 } });
        try window.frame();
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expect(copies.items[0].stamp != before);
    }
}

/// Words that a look colors, or colors the box of, some of them past the
/// first two lines or past the edge of their box.
const Colored = struct {
    pub const Props = struct { shape: Shape };

    const Shape = enum { box_on_lines, words_on_lines, words_past_edge, words_in_no_box, words_of_view };

    pub fn render(_: *Colored, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const look: style.Look = .{ .color = .rgb(0xff0000) };
        switch (props.shape) {
            .box_on_lines, .words_on_lines, .words_in_no_box => |shape| {
                const paragraph = ui.openParagraph(.{ .width = .fill }, .{});
                defer ui.closeParagraph(paragraph);
                const box = ui.open(.{ .display = if (shape == .words_in_no_box) .contents else .@"inline", .hover = if (shape == .box_on_lines) .{ .background = .rgb(0x00ffff) } else look });
                defer ui.close(box);
                const inside = ui.open(.{ .display = .@"inline", .clickable = true });
                defer ui.close(inside);
                ui.write("some words that go on for more lines than two", .{});
            },
            .words_past_edge, .words_of_view => |shape| {
                const box = ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .hover = look });
                defer ui.close(box);
                ui.write("unbroken", .{});
                if (shape == .words_of_view) _ = ui.mount(Words, .{}, .{ .id = .named("words") });
            },
        }
    }

    const Words = struct {
        pub const Props = struct {};

        pub fn render(_: *Words, ui: *Ui, _: Words.Props) !void {
            const root = ui.open(.{ .display = .block, .width = .fill });
            defer ui.close(root);
            ui.write("unbroken", .{});
        }
    };
};

/// A window that the software renderer draws, which draws only the damage.
const DrawnWindow = Core.Window(struct {
    pub const Platform = @import("testing/Platform.zig");
    pub const Renderer = @import("software/Renderer.zig");
    pub const Text = @import("testing/Text.zig");
});

test "a frame after a look draws every line and each word that the look colors, wherever they stand" {
    for (std.enums.values(Colored.Shape)) |shape| {
        errdefer std.debug.print("{t}\n", .{shape});
        var window: DrawnWindow = try .init(testing.allocator, testing.io, Colored, .{ .shape = shape }, .{ .size = .{ .w = 100, .h = 160 } });
        defer window.deinit();
        try window.frame();
        const rest = try testing.allocator.dupe(u8, window.renderer.pixels());
        defer testing.allocator.free(rest);
        for ([_]bool{ true, false }) |is_over| {
            try window.dispatch(if (is_over) .{ .pointer_move = .{ .x = 5, .y = 5 } } else .pointer_leave);
            try window.frame();
            try testing.expectEqual(1, window.core.stats.records_patched);
            const drawn = try testing.allocator.dupe(u8, window.renderer.pixels());
            defer testing.allocator.free(drawn);
            try testing.expectEqual(!is_over, std.mem.eql(u8, rest, drawn));
            window.core.scene.damageAll();
            window.core.is_stale = true;
            try window.frame();
            try testing.expectEqualSlices(u8, window.renderer.pixels(), drawn);
        }
    }
}
