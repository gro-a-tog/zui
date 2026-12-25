//! The grid templates that restyles composed, each once and at a place of its
//! own, so that a restyle that composes the same template keeps the layout of
//! its element. A sweep frees those that no element has any more.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Template = @import("../../layout/grid.zig").Template;
const Templates = @This();

held: std.ArrayList(Held) = .empty,
/// How many templates may be held before `isFull`.
limit: usize = least_limit,

const least_limit = 256;

const Held = struct {
    template: *const Template,
    /// Whether the sweep under way found an element that has it.
    is_named: bool = false,
};

pub fn deinit(templates: *Templates, gpa: Allocator) void {
    for (templates.held.items) |held| gpa.destroy(held.template);
    templates.held.deinit(gpa);
    templates.* = undefined;
}

/// The template equal to `template` that is held, a copy of it when none
/// was. Its lists are those of the sheet, of a class that the resolver keeps
/// or of an element's own template, which outlive it.
pub fn intern(templates: *Templates, gpa: Allocator, template: Template) Allocator.Error!*const Template {
    for (templates.held.items) |held| {
        if (std.meta.eql(held.template.*, template)) return held.template;
    }
    try templates.held.ensureUnusedCapacity(gpa, 1);
    const made = try gpa.create(Template);
    made.* = template;
    templates.held.appendAssumeCapacity(.{ .template = made });
    return made;
}

/// Whether so many templates are held that a sweep may find some that no
/// element has any more.
pub fn isFull(templates: *const Templates) bool {
    return templates.held.items.len >= templates.limit;
}

/// Starts a sweep. The caller then calls `name` for each template of the
/// window, and ends it with `forgetUnnamed`.
pub fn beginSweep(templates: *Templates) void {
    for (templates.held.items) |*held| held.is_named = false;
}

/// Says that an element has `template`.
pub fn name(templates: *Templates, template: *const Template) void {
    for (templates.held.items) |*held| {
        if (held.template != template) continue;
        held.is_named = true;
        return;
    }
}

/// Ends a sweep: frees each template that no element named, and lets twice
/// what is left come before the next sweep.
pub fn forgetUnnamed(templates: *Templates, gpa: Allocator) void {
    var i: usize = 0;
    while (i < templates.held.items.len) {
        if (templates.held.items[i].is_named) {
            i += 1;
        } else {
            gpa.destroy(templates.held.swapRemove(i).template);
        }
    }
    templates.limit = @max(least_limit, 2 * templates.held.items.len);
}
