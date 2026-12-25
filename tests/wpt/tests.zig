//! The tests of the loader and the comparison, which need neither the
//! checkout of web-platform-tests nor the XML reader. Each writes its pages
//! into a `std.testing.tmpDir` and runs them as `zig build wpt` does. The
//! pages draw boxes alone, so their pictures depend on no font.

const std = @import("std");
const testing = std.testing;
const zui = @import("zui");
const Document = @import("Document.zig");
const html = @import("html.zig");
const run = @import("run.zig");
const Page = @import("Page.zig");

test {
    _ = @import("Document.zig");
    _ = @import("encoding.zig");
    _ = @import("entities.zig");
    _ = @import("fuzzy.zig");
    _ = @import("hints.zig");
    _ = @import("html.zig");
    _ = @import("manifest.zig");
    _ = @import("rewrite.zig");
    _ = @import("shadow.zig");
    _ = @import("waiting.zig");
}

const Backend = struct {
    pub const Renderer = zui.software.Renderer;
    pub const Text = zui.testing.Backend.Text;
};

fn load(gpa: std.mem.Allocator, path: []const u8, bytes: []const u8, why: *[]const u8) run.LoadError!Document {
    _ = path;
    _ = why;
    return html.parse(gpa, bytes);
}

/// A page that draws a box of `width` by 100 pixels in `color`, under a
/// head that holds `head`.
fn box(comptime head: []const u8, comptime width: []const u8, comptime color: []const u8) []const u8 {
    return "<!DOCTYPE html><html><head>" ++ head ++ "<style>div { width: " ++ width ++ "px; height: 100px; background: " ++ color ++ " }</style></head><body><div></div></body></html>";
}

const pages = [_]struct { name: []const u8, bytes: []const u8 }{
    .{ .name = "match.html", .bytes = box("<link rel=match href=match-ref.html>", "100", "green") },
    .{ .name = "match-ref.html", .bytes = "<!DOCTYPE html><body><div style='width: 100px; height: 100px; background: green'></div>" },
    .{ .name = "mismatch.html", .bytes = box("<link rel=mismatch href=red-notref.html>", "100", "green") },
    .{ .name = "red-notref.html", .bytes = box("", "100", "red") },
    .{ .name = "fail.html", .bytes = box("<link rel=match href=red-notref.html>", "100", "green") },
    .{ .name = "chain.html", .bytes = box("<link rel=match href=chain-ref.html>", "100", "green") },
    .{ .name = "chain-ref.html", .bytes = box("<link rel=match href=chain-wide-ref.html>", "100", "green") },
    .{ .name = "chain-wide-ref.html", .bytes = box("", "101", "green") },
    .{ .name = "fuzzy.html", .bytes = box("<link rel=match href=match-ref.html><meta name=fuzzy content='0-255;0-100'>", "101", "green") },
    .{ .name = "fuzzy-strict.html", .bytes = box("<link rel=match href=match-ref.html><meta name=fuzzy content='0-255;0-99'>", "101", "green") },
    .{ .name = "script.html", .bytes = box("<link rel=match href=match-ref.html><script>document.body.remove()</script>", "100", "green") },
    .{ .name = "broken.html", .bytes = "<!DOCTYPE html><link rel=match href=broken-ref.html><body><span>" ++ two_squares ++ "</span>" },
    .{ .name = "broken-ref.html", .bytes = "<!DOCTYPE html><body>" ++ two_squares },
    .{ .name = "white.html", .bytes = "<!DOCTYPE html><link rel=match href=white-ref.html><style>p { width: 20px; height: 20px; margin: 0; background: green } .a:empty, .b { background: red } .b:empty { background: green }</style><body><p class=a> </p><p class=b></p>" },
    .{ .name = "white-ref.html", .bytes = "<!DOCTYPE html><style>p { width: 20px; height: 20px; margin: 0; background: green }</style><body><p></p><p></p>" },
    .{ .name = "joined.html", .bytes = "<!DOCTYPE html><link rel=match href=joined-ref.html><style>div { display: flex } b { display: contents; font-weight: normal }</style><body><div>a <b>b <b>c</b></b> d<b><i>e</i>f</b></div>" },
    .{ .name = "joined-ref.html", .bytes = "<!DOCTYPE html><style>div { display: flex }</style><body><div><span>a b c d</span><i>e</i><span>f</span></div>" },
    .{ .name = "unboxed.html", .bytes = "<!DOCTYPE html><link rel=match href=unboxed-ref.html><style>br { display: contents }</style><body><div>a<br>b</div>" },
    .{ .name = "unboxed-ref.html", .bytes = "<!DOCTYPE html><body><div>ab</div>" },
    .{ .name = "underlined.html", .bytes = "<!DOCTYPE html><link rel=match href=underlined-ref.html><body><span style='text-decoration: underline'>a<div>b</div></span>" },
    .{ .name = "underlined-ref.html", .bytes = "<!DOCTYPE html><body><div><u>a</u></div><div><u>b</u></div>" },
    .{ .name = "unknown.html", .bytes = "<!DOCTYPE html><link rel=match href=unknown-ref.html><style>x-row { display: flex }</style><body><x-row>" ++ two_squares ++ "</x-row>" },
    .{ .name = "unknown-ref.html", .bytes = "<!DOCTYPE html><body><div style='display: flex'>" ++ two_squares ++ "</div>" },
    .{ .name = "stacked.html", .bytes = "<!DOCTYPE html><link rel=match href=stacked-ref.html><body><div style='position: relative; z-index: 1; width: 50px; height: 50px; background: red'></div><span style='position: relative; z-index: 2; top: -50px'>" ++ square ++ "</span>" },
    .{ .name = "viewport.html", .bytes = "<!DOCTYPE html><link rel=match href=broken-ref.html><style>html { height: 0; overflow: hidden }</style><body>" ++ two_squares },
    .{ .name = "viewport-body.html", .bytes = "<!DOCTYPE html><link rel=match href=broken-ref.html><style>body { height: 0; overflow: hidden }</style><body>" ++ two_squares },
    .{ .name = "viewport-both.html", .bytes = "<!DOCTYPE html><link rel=mismatch href=broken-ref.html><style>html { overflow: hidden } body { height: 0; overflow: hidden }</style><body>" ++ two_squares },
    .{ .name = "viewport-contain.html", .bytes = "<!DOCTYPE html><link rel=mismatch href=broken-ref.html><style>html { contain: paint } body { height: 0; overflow: hidden }</style><body>" ++ two_squares },
    .{ .name = "stacked-ref.html", .bytes = "<!DOCTYPE html><body>" ++ square },
    .{ .name = "placed.html", .bytes = "<!DOCTYPE html><link rel=match href=placed-ref.html><style>html { position: absolute; right: 0; bottom: 0; width: 25%; height: 50% }" ++ filled },
    .{ .name = "placed-ref.html", .bytes = "<!DOCTYPE html><body><div style='position: fixed; right: 0; bottom: 0; width: 25%; height: 50%; background: green'></div>" },
    .{ .name = "wide.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html><style>:root { width: 50px; height: 2rem; font-size: 25px }" ++ filled },
    .{ .name = "wide-table.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html><style>html { display: table; height: 50px } div { padding-left: 50px }" ++ filled },
    .{ .name = "wide-ref.html", .bytes = "<!DOCTYPE html><body style='margin: 0'>" ++ square },
    .{ .name = "split.html", .bytes = "<!DOCTYPE html><link rel=match href=split-ref.html>" ++ edged ++ "<style>span { padding: 0 20px 0 50px }</style><body><span>" ++ square ++ "</span>" },
    .{ .name = "split-ref.html", .bytes = "<!DOCTYPE html>" ++ edged ++ "<body><div><span style='padding-left: 50px'></span></div>" ++ square ++ "<div><span style='padding-right: 20px'></span></div>" },
    .{ .name = "indented.html", .bytes = "<!DOCTYPE html><link rel=match href=indented-ref.html><style>body { text-indent: 50px } b::before { content: ''; display: block } b { display: block; font-weight: 400 }</style><body>a<div>b</div>c<b>d</b>" },
    .{ .name = "indented-ref.html", .bytes = "<!DOCTYPE html><body><div style='padding-left: 50px'>a<div>b</div></div><div>c</div><div>d</div>" },
    .{ .name = "each-line.html", .bytes = "<!DOCTYPE html><link rel=match href=each-line-ref.html><body><div style='text-indent: 50px each-line'>a<div style='text-indent: 0'>b</div>c</div>" },
    .{ .name = "each-line-ref.html", .bytes = "<!DOCTYPE html><body><div style='padding-left: 50px'>a</div><div>b</div><div style='padding-left: 50px'>c</div>" },
    .{ .name = "clear.html", .bytes = "<!DOCTYPE html><link rel=match href=clear-ref.html><style>body > b { float: left; width: 50px; height: 50px; background: green }</style><body><b></b><br clear=all><b></b>x<br clear=left>y" },
    .{ .name = "clear-ref.html", .bytes = "<!DOCTYPE html><style>div { height: 50px; margin-left: 50px } p { margin: 0 } b { position: absolute; left: 8px; top: 8px; width: 50px; height: 100px; background: green }</style><body><b></b><div></div><div>x</div><p>y</p>" },
    .{ .name = "clear-all.html", .bytes = "<!DOCTYPE html><link rel=match href=clear-all-ref.html><style>body > * { clear: both } b { float: right }</style><body><p>a</p><b>b</b> <i>c</i>" },
    .{ .name = "clear-all-ref.html", .bytes = "<!DOCTYPE html><style>b { float: right }</style><body><p>a</p><b>b</b> <i>c</i>" },
    .{ .name = "space.html", .bytes = "<!DOCTYPE html><link rel=match href=space-ref.html><style>div { font: 50px/50px serif; width: 50px; white-space: pre; background: green }</style><body><div> </div>" },
    .{ .name = "space-ref.html", .bytes = "<!DOCTYPE html><body>" ++ square },
    .{ .name = "auto.html", .bytes = "<!DOCTYPE html><link rel=match href=auto-ref.html>" ++ hebrew ++ "<body><div dir=auto>\u{5d0}<b></b></div>" },
    .{ .name = "auto-ref.html", .bytes = "<!DOCTYPE html>" ++ hebrew ++ "<body><div style='direction: rtl'>\u{5d0}<b></b></div>" },
};

/// The end of a sheet and a body that is as large as its root and green.
const filled = " body { margin: 0; height: 100% } div { height: 100%; background: green }</style><body><div></div>";

/// The style of a green inline box.
const edged = "<style>span { font: 50px/50px serif; background: green }</style>";

/// The style of a line of a letter no one sees and a green square after it.
const hebrew = "<style>div { font: 50px/50px serif; width: 200px; color: transparent } b { display: inline-block; width: 50px; height: 50px; background: green }</style>";

/// Two blocks of 50 by 50 pixels, one after the other.
const two_squares = square ++ square;
const square = "<div style='width: 50px; height: 50px; background: green'></div>";

fn runPage(name: []const u8) !run.Outcome {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (pages) |page| try tmp.dir.writeFile(testing.io, .{ .sub_path = page.name, .data = page.bytes });
    var renderer: run.Renderer(Backend) = try .init(testing.allocator, testing.io, tmp.dir, load, .{});
    defer renderer.deinit();
    return renderer.runTest(name, null);
}

test "a match whose pictures are equal passes" {
    const outcome = try runPage("match.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a mismatch whose pictures differ passes" {
    const outcome = try runPage("mismatch.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a match whose pictures differ fails and names the pair" {
    const outcome = try runPage("fail.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.fail, std.meta.activeTag(outcome));
    try testing.expectEqualStrings("fail.html", outcome.fail.left);
    try testing.expectEqualStrings("red-notref.html", outcome.fail.right);
    try testing.expectEqual(@as(u32, 100 * 100), outcome.fail.difference.total_pixels);
}

test "a reference's own reference must hold too" {
    // chain.html matches chain-ref.html, whose reference is a box a pixel
    // wider, so the chain fails at its second pair.
    const outcome = try runPage("chain.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.fail, std.meta.activeTag(outcome));
    try testing.expectEqualStrings("chain-ref.html", outcome.fail.left);
    try testing.expectEqualStrings("chain-wide-ref.html", outcome.fail.right);
    try testing.expectEqual(@as(u32, 100), outcome.fail.difference.total_pixels);
}

test "an inline box that holds blocks is broken around them, and they stack in the block around it (CSS 2.2 §9.2.1.1)" {
    const outcome = try runPage("broken.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "an inline box broken around a block has its start edge before the block and its end edge after it (CSS 2.2 §9.2.1.1)" {
    const outcome = try runPage("split.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "the lines of an inline box broken around a block cross the text of the block too (css-text-decor-4 §2)" {
    const outcome = try runPage("underlined.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "an indent moves the first line of a block, and no line after a block in it (css-text-3 §7.1)" {
    const outcome = try runPage("indented.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "an indent of each line moves the line after a block too (css-text-3 §7.1)" {
    const outcome = try runPage("each-line.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a rule for every child of a block gives the paragraph around its loose lines no clearance (CSS 2.2 §9.2.1.1)" {
    const outcome = try runPage("clear-all.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "the line after a br that clears goes below the floats before it, which stay children of the block (CSS 2.2 §9.5.2)" {
    const outcome = try runPage("clear.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "white space that a sheet preserves is content of its block" {
    const outcome = try runPage("space.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "dir=auto takes the direction of the first strong character (HTML §3.2.6.4)" {
    const outcome = try runPage("auto.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "an element of no known tag that holds blocks keeps the display its sheet gives it" {
    // The plan takes the element for an inline box until the cascade says
    // it is a flex container, and broken around its blocks on that guess
    // it would stay no box, with the squares one under the other.
    const outcome = try runPage("unknown.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a text in an element of display: contents joins the texts beside it in one flex item (css-flexbox-1 §4)" {
    const outcome = try runPage("joined.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "display: contents takes a br away whole (css-display-3 §unbox-html)" {
    const outcome = try runPage("unboxed.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "white space keeps an element from :empty, though no line shows it" {
    const outcome = try runPage("white.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "the overflow of the root, or else of the body, is the viewport's (css-overflow-3 §overflow-propagation)" {
    for ([_][]const u8{ "viewport.html", "viewport-body.html", "viewport-both.html", "viewport-contain.html" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const outcome = try runPage(name);
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(.pass, std.meta.activeTag(outcome));
    }
}

test "a root that has a width or a place of its own stands in the initial containing block (CSS 2.2 §10.1)" {
    for ([_][]const u8{ "placed.html", "wide.html", "wide-table.html" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const outcome = try runPage(name);
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(.pass, std.meta.activeTag(outcome));
    }
}

test "a positioned inline box that holds a block carries the block in its place of the stacking order (CSS 2.2 §9.2.1.1, §9.9.1)" {
    const outcome = try runPage("stacked.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a difference within what the page allows passes, and one beyond fails" {
    const allowed = try runPage("fuzzy.html");
    defer allowed.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(allowed));
    const strict = try runPage("fuzzy-strict.html");
    defer strict.deinit(testing.allocator);
    try testing.expectEqual(.fail, std.meta.activeTag(strict));
}

test "a page that runs a script is not run" {
    const outcome = try runPage("script.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.not_run, std.meta.activeTag(outcome));
    try testing.expectEqual(Page.Reason.script, outcome.not_run.reason);
}

test "a page's sheets, style attributes and references" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "a/support");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/support/linked.css", .data = "@import 'imported.css';\np { background: url(green.png) }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/support/imported.css", .data = "div { colour: red; color: green }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/support/green.png", .data = "" });
    const source =
        \\<!DOCTYPE html>
        \\<link rel="match" href="test-ref.html?x#y">
        \\<link rel="stylesheet" href="support/linked.css">
        \\<style>span:frobnicate { color: red } span { color: blue }</style>
        \\<p style="color: green">Text</p>
    ;
    const document = try html.parse(gpa, source);
    var page: Page = try .init(gpa, testing.io, tmp.dir, "a/test.html", document);
    defer page.deinit();
    try testing.expect(page.blocker == null);
    try testing.expectEqual(1, page.references.len);
    try testing.expectEqualStrings("a/test-ref.html", page.references[0].path);
    try testing.expect(std.mem.find(u8, page.sheet, "color: green }") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "colour") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "frobnicate") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "url(\"a/support/green.png\")") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "[zui-wpt-style=\"") != null);
    try testing.expectEqual(0, page.closed);
}

test "a sheet that its end cuts off inside a url or a string" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "green.png", .data = "" });
    const source =
        \\<!DOCTYPE html>
        \\<link rel="match" href="ref.html">
        \\<style>p { background: url(green.png</style>
        \\<style>p { color: var(--a, url("</style>
    ;
    const document = try html.parse(gpa, source);
    var page: Page = try .init(gpa, testing.io, tmp.dir, "test.html", document);
    defer page.deinit();
    try testing.expect(page.blocker == null);
    try testing.expect(std.mem.find(u8, page.sheet, "url(\"green.png\")") != null);
}

test "a sheet comes from a data url, and a style attribute drops a declaration with a stray brace (css-style-attr §syntax) and those revert-layer rolls back (css-cascade-5 §revert-layer)" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\<!DOCTYPE html>
        \\<link rel="match" href="ref.html">
        \\<link rel="stylesheet" href="data:text/css,p%7Bcolor:green%7D">
        \\<link rel="stylesheet" href="data:text/css;base64,ZGl2e2NvbG9yOmxpbWV9">
        \\<link rel="stylesheet" href="data:text/plain,b%7B%7D">
        \\<p style="color: red }; width: 1px; {height: 2px} height: 3px; content: '}'">Text</p>
        \\<p style="top: 1px !important; top: 2px; left: 3px; TOP : revert-layer; right: 4px">Text</p>
    ;
    const document = try html.parse(gpa, source);
    var page: Page = try .init(gpa, testing.io, tmp.dir, "test.html", document);
    defer page.deinit();
    try testing.expect(page.blocker == null);
    for ([_][]const u8{ "p{color:green}", "div{color:lime}", ") {  width: 1px; content: '}'}", ") { top: 1px !important; left: 3px; right: 4px}" }) |part| {
        errdefer std.debug.print("{s}\n", .{page.sheet});
        try testing.expect(std.mem.find(u8, page.sheet, part) != null);
    }
    try testing.expectEqual(null, std.mem.find(u8, page.sheet, "b{}"));
}

test "a page takes the language of its meta, or else of its header, and the charset of a link decodes its sheet" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "a");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/wide.css", .data = "p\x00{\x00}\x00" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/green.png", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/fr.html.headers", .data = "Content-Type: text/html\r\nContent-Language: fr\r\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a/both.html.headers", .data = "content-language: fr, en" });
    for ([_]struct { []const u8, []const u8, ?[]const u8 }{
        .{ "a/fr.html", "", "fr" },
        .{ "a/fr.html", "<meta http-equiv=Content-Language content=' ja '>", "ja" },
        .{ "a/fr.html", "<meta http-equiv=content-language content='ja, ko'>", "fr" },
        .{ "a/both.html", "", null },
        .{ "a/none.html", "", null },
    }) |case| {
        const path, const meta, const language = case;
        errdefer std.debug.print("{s} {s}\n", .{ path, meta });
        const source = try std.mem.concat(gpa, u8, &.{
            "<!DOCTYPE html>",                                      meta,
            "<link rel=stylesheet charset=utf-16le href=wide.css>", "<style>p { background: U\\r\\4c (\"green.png\") }</style><p>",
        });
        defer gpa.free(source);
        const document = try html.parse(gpa, source);
        var page: Page = try .init(gpa, testing.io, tmp.dir, path, document);
        defer page.deinit();
        try testing.expect(page.blocker == null);
        try testing.expectEqualDeep(language, page.language);
        try testing.expect(std.mem.find(u8, page.sheet, "p{}") != null);
        // The name of a function may hold escapes, and its url is read.
        try testing.expect(std.mem.find(u8, page.sheet, "\"a/green.png\"") != null);
    }
}
