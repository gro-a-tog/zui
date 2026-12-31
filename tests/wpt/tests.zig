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
    _ = @import("Dom.zig");
    _ = @import("live.zig");
    _ = @import("Script.zig");
    _ = @import("Syntax.zig");
    _ = @import("cuts.zig");
    _ = @import("encoding.zig");
    _ = @import("entities.zig");
    _ = @import("fonts.zig");
    _ = @import("fuzzy.zig");
    _ = @import("hints.zig");
    _ = @import("html.zig");
    _ = @import("inline_style.zig");
    _ = @import("script_examples.zig");
    _ = @import("manifest.zig");
    _ = @import("builtins.zig");
    _ = @import("query.zig");
    _ = @import("rewrite.zig");
    _ = @import("shadow.zig");
    _ = @import("values/Checks.zig");
    _ = @import("values/judge.zig");
    _ = @import("values/Record.zig");
    _ = @import("values/examples.zig");
    _ = @import("values/meaning.zig");
    _ = @import("values/names.zig");
    _ = @import("values/plain.zig");
    _ = @import("values/rules.zig");
    _ = @import("values/texts.zig");
    _ = @import("values/used.zig");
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
    .{ .name = "changed.html", .bytes = "<!DOCTYPE html><html class=reftest-wait><link rel=match href=broken-ref.html><style>div { width: 50px; height: 50px; background: red } .on div { background: green }</style><body><section><div></div></section><script>const section = document.querySelector('section'); requestAnimationFrame(() => { section.className = 'on'; setTimeout(() => { section.append(document.createElement('div')); document.documentElement.classList.remove('reftest-wait') }, 50) })</script>" },
    .{ .name = "delayed.html", .bytes = "<!DOCTYPE html><html class=reftest-wait><link rel=match href=stacked-ref.html><style>div { width: 50px; height: 50px; background: green; transition: background-color 1s 1s } .on { background: red }</style><body><div></div><script>requestAnimationFrame(() => requestAnimationFrame(() => { document.querySelector('div').className = 'on'; document.documentElement.classList.remove('reftest-wait') }))</script>" },
    .{ .name = "unfonted.html", .bytes = "<!DOCTYPE html><link rel=match href=stacked-ref.html><style id=face>@font-face { font-family: a; src: url(face.ttf) }</style><body><script>addEventListener('load', () => requestAnimationFrame(() => requestAnimationFrame(() => face.remove())))</script>" },
    .{ .name = "scrolled.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html><style>body { margin: 0 } section { writing-mode: vertical-rl; width: 50px; height: 50px; overflow: scroll } p { width: 100px; height: 50px; margin: 0; background: red } p + p { width: 50px; background: green } p + p + p { width: 100px; background: red }</style><body><section id=list><p></p><p></p><p></p></section><script>list.scrollLeft = -90; list.scrollBy(-10, 0)</script>" },
    .{ .name = "hidden.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html><style>body { margin: 0 } section { width: 50px; height: 50px; overflow: hidden } p { height: 50px; margin: 0; background: red } p + p { background: green } p + p + p { background: red }</style><body><section id=box><p></p><p></p><p></p></section><script>box.scrollTop = 40; box.scrollBy(0, 10)</script>" },
    .{ .name = "hidden-and-more.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html><style>body { margin: 0 } section { width: 50px; height: 50px; overflow: hidden } p { height: 50px; margin: 0; background: red } p + p { background: green } p + p + p { background: red }</style><body><section id=box><p></p><p></p><p></p></section><script>box.scrollTop = 40; box.scrollBy(0, 10)</script><b></b>" },
    .{ .name = "hidden-from-right.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html><style>body { margin: 0 } section { display: flex; direction: rtl; width: 50px; height: 50px; overflow: hidden } p { flex: none; width: 50px; height: 50px; margin: 0; background: red } p + p { background: green } p + p + p { background: red }</style><body><section id=box><p></p><p></p><p></p></section><script>box.scrollLeft = -50</script><b></b>" },
    .{ .name = "window-scrolled.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html>" ++ far_square ++ "<script>scrollTo(0, 290); scrollBy(0, 10)</script>" },
    .{ .name = "into-view.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html>" ++ far_square ++ "<script>far.scrollIntoView()</script>" },
    .{ .name = "focused.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html>" ++ far_square ++ "<style>#far { bottom: 0; top: auto; background: red } #far:focus { background: green; outline: none } body { position: relative } i { position: fixed; inset: 50px 0 0; background: white } i + i { inset: 0 0 0 50px } b { position: fixed; top: 0; width: 50px; height: 50px; background: green }</style><script>far.focus()</script><i></i><i></i><b></b>" },
    .{ .name = "popover.html", .bytes = "<!DOCTYPE html><link rel=match href=wide-ref.html><style>p { inset: 0 auto auto 0; margin: 0; border: 0; padding: 0; width: 50px; height: 50px; background: green } section { width: 9px; height: 9px; overflow: hidden; opacity: 0.1 } b { position: absolute; z-index: 9; top: 0; left: 0; width: 50px; height: 50px; background: red }</style><body><section><p id=p popover></p></section><b></b><script>p.showPopover()</script>" },
    .{ .name = "broken.html", .bytes = "<!DOCTYPE html><link rel=match href=broken-ref.html><body><span>" ++ two_squares ++ "</span>" },
    .{ .name = "unbroken.html", .bytes = "<!DOCTYPE html><link rel=match href=broken-ref.html><body><span style='position: relative; z-index: 2'>" ++ two_squares ++ "</span>" },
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
    .{ .name = "direction-body.html", .bytes = "<!DOCTYPE html><link rel=match href=direction-body-ref.html><style>body { direction: rtl; height: 0; margin: 0 } html::before, html::after { content: ''; height: 50px; background: green } html::before { display: inline-block; width: 50px; vertical-align: top } html::after { display: block; margin-top: 50px; margin-inline-end: calc(100% - 50px) }</style><body>" },
    .{ .name = "direction-body-ref.html", .bytes = "<!DOCTYPE html><style>body { margin: 0; height: 0 } div { position: absolute; width: 50px; height: 50px; background: green }</style><body><div style='right: 0'></div><div style='left: 0; top: 100px'></div>" },
    .{ .name = "monospace.html", .bytes = "<!DOCTYPE html><link rel=match href=monospace-ref.html><style>body, pre { margin: 0 } i, p::before { content: ''; display: block; width: 1em; height: 1em; background: green } p { margin: 0 } p::before { font: medium monospace } .a { font-family: monospace } .b { font: 2em monospace } .c { font-family: serif } .d { font: 20px monospace } .e { font-family: monospace, serif }</style><body><div class=a><i></i><div class=b><i></i></div><div class=c><i></i></div></div><pre><i></i></pre><div class=d><i></i></div><div class=e><i></i></div><p></p>" },
    .{ .name = "monospace-ref.html", .bytes = "<!DOCTYPE html><style>body { margin: 0 } div { background: green }</style><body><div style='width: 13px; height: 13px'></div><div style='width: 26px; height: 26px'></div><div style='width: 16px; height: 16px'></div><div style='width: 13px; height: 13px'></div><div style='width: 20px; height: 20px'></div><div style='width: 16px; height: 16px'></div><div style='width: 13px; height: 13px'></div>" },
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
    .{ .name = "picture.html", .bytes = "<!DOCTYPE html><link rel=match href=picture-ref.html><style>body { font: 50px/50px serif } img { vertical-align: top } b { display: flex }</style><body><img src=green.png width=50><img src=green.png style='display: block; height: 50px'><b><img src='" ++ green_url ++ "' height=50></b>" },
    .{ .name = "embedded.html", .bytes = "<!DOCTYPE html><link rel=match href=picture-ref.html><style>body { font: 50px/0 serif } * { vertical-align: top } object, embed, video, canvas { background: green }</style><body><object data=green.png width=50 height=25><p style='width: 500px; height: 500px; background: red'>no</p></object><audio></audio><video poster=green.png style='display: block' width=50 height=25></video><embed src=green.png width=50 height=50><canvas width=20 height=10 style='display: block; width: 50px'></canvas><object><div style='width: 50px; height: 25px; background: green'></div></object><img style='background: red'>" },
    .{ .name = "unnamed.html", .bytes = "<!DOCTYPE html><link rel=match href=stacked-ref.html><style>body { font: 50px/0 serif } img { width: 50px; height: 50px; vertical-align: top; background: green }</style><body><img>" },
    .{ .name = "annotated.html", .bytes = "<!DOCTYPE html><style>body { border-collapse: collapse; margin: 0 } .cell { display: table-cell; border: 3px solid blue } rt { font-size: 8px; ruby-align: start }</style><div><ruby>xx<rt>a<div class=cell>b1</div></rt></ruby></div>" },
    .{ .name = "glass.html", .bytes = "<!DOCTYPE html><link rel=match href=glass-ref.html><style>html { opacity: 0.5 } body { background: rgb(119 119 119 / 50%) }</style><body>" ++ square },
    .{ .name = "glass-ref.html", .bytes = "<!DOCTYPE html><style>html { background: rgb(221 221 221) }</style><body><div style='opacity: 0.5'>" ++ square ++ "</div>" },
    .{ .name = "quirk-height.html", .bytes = "<link rel=match href=broken-ref.html><body><div style='display: flex; height: 200px; width: 50px'><div style='height: 50%; width: 50px'><section><div style='height: 100%; background: green'></div></section></div></div>" },
    .{ .name = "quirk-line.html", .bytes = "<link rel=match href=broken-ref.html><style>div { line-height: 300px; width: 50px; background: green } br { line-height: 50px } b { display: inline-block; width: 50px; height: 50px }</style><body><div><br><b></b><br></div>" },
    .{ .name = "stored.html", .bytes = "<!DOCTYPE html><link rel=match href=stored-ref.html><style>div { image-orientation: none } img { display: block; width: 100px }</style><body><div><img src='" ++ turned_url ++ "'></div>" },
    .{ .name = "stored-ref.html", .bytes = "<!DOCTYPE html><body><div style='width: 100px; height: 50px; background: green'></div>" },
    .{ .name = "flat.html", .bytes = "<!DOCTYPE html><link rel=match href=empty-ref.html><style>body { transform-style: preserve-3d; transform: rotateX(90deg) } div { width: 50px; height: 50px; background: red; transform: rotateX(-90deg) }</style><body><span><div></div></span>" },
    .{ .name = "empty-ref.html", .bytes = "<!DOCTYPE html><body>" },
    .{ .name = "picture-ref.html", .bytes = "<!DOCTYPE html><body><div style='width: 50px; height: 150px; background: green'></div>" },
};

/// The end of a sheet and a body that is as large as its root and green.
const filled = " body { margin: 0; height: 100% } div { height: 100%; background: green }</style><body><div></div>";

/// A page as tall as three windows, red but for a green square 300 pixels down.
const far_square = "<style>body { margin: 0; height: 1800px; background: linear-gradient(red 300px, white 300px) } #far { position: absolute; left: 0; top: 300px; width: 50px; height: 50px; background: green }</style><body><div id=far tabindex=0></div>";

/// The style of a green inline box.
const edged = "<style>span { font: 50px/50px serif; background: green }</style>";

/// The style of a line of a letter no one sees and a green square after it.
const hebrew = "<style>div { font: 50px/50px serif; width: 200px; color: transparent } b { display: inline-block; width: 50px; height: 50px; background: green }</style>";

/// A PNG of one green pixel.
const green_url = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNgaGD4DwAChAGAJVtEDQAAAABJRU5ErkJggg==";

/// A PNG of two green pixels beside each other, whose Exif data turns them on
/// top of each other.
const turned_url = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAGmVYSWZNTQAqAAAACAABARIAAwAAAAEABgAAAAAAANZnS2kAAAANSURBVHjaY2BoYAAiAAOHAQHpvUzRAAAAAElFTkSuQmCC";

/// Two blocks of 50 by 50 pixels, one after the other.
const two_squares = square ++ square;
const square = "<div style='width: 50px; height: 50px; background: green'></div>";

fn runPage(name: []const u8) !run.Outcome {
    return runShown(name, null);
}

/// Runs the page `name`, whose window shows `shown` in place of what it would,
/// where a new window shows what it should.
fn runShown(name: []const u8, shown: ?[4]u8) !run.Outcome {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (pages) |page| try tmp.dir.writeFile(testing.io, .{ .sub_path = page.name, .data = page.bytes });
    const green = try zui.image.encodePng(testing.allocator, 1, 1, &.{ 0, 128, 0, 255 });
    defer testing.allocator.free(green);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "green.png", .data = green });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "face.ttf", .data = "no face" });
    var renderer: run.Renderer(Backend) = try .init(testing.allocator, testing.io, tmp.dir, load, .{});
    defer renderer.deinit();
    if (shown) |color| {
        const drawn = try renderer.draw(name, null);
        const kept = &renderer.pictures.items[0].drawn.shot;
        kept.renewed = drawn.shot.picture;
        const pixels = try gpa.alloc([4]u8, drawn.shot.picture.pixels.len / 4);
        @memset(pixels, color);
        kept.picture.pixels = std.mem.sliceAsBytes(pixels);
    }
    return renderer.runTest(name, null);
}

test "what the scripts of a page change reaches the window that shows it" {
    const outcome = try runPage("changed.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a page whose window differs from a new one is stale, whatever its references say" {
    const cases = [_]struct { name: []const u8, is_match: bool, is_new_match: bool }{
        .{ .name = "match.html", .is_match = false, .is_new_match = true },
        .{ .name = "mismatch.html", .is_match = true, .is_new_match = true },
        .{ .name = "fail.html", .is_match = false, .is_new_match = false },
    };
    for (cases) |case| {
        const outcome = try runShown(case.name, .{ 0, 0, 255, 255 });
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(.stale, std.meta.activeTag(outcome));
        try testing.expectEqualStrings(case.name, outcome.stale.path);
        try testing.expectEqual(case.is_match, outcome.stale.is_match);
        try testing.expectEqual(case.is_new_match, outcome.stale.is_new_match);
    }
}

test "a window whose motion a new one would not show is not compared with it" {
    const outcome = try runPage("delayed.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a script scrolls from where the content of a container starts (cssom-view-1 §dom-element-scrollleft)" {
    const outcome = try runPage("scrolled.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a page whose script scrolls a box of overflow: hidden shows it there" {
    // What stands after the script comes in a layout of its own, which a new window
    // shows scrolled too.
    for ([_][]const u8{ "hidden.html", "hidden-and-more.html", "hidden-from-right.html" }) |name| {
        const outcome = try runPage(name);
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(.pass, std.meta.activeTag(outcome));
    }
}

test "a script scrolls the window, moves the focus and fills the top layer" {
    for ([_][]const u8{ "window-scrolled.html", "into-view.html", "focused.html", "popover.html" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const outcome = try runPage(name);
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(.pass, std.meta.activeTag(outcome));
    }
}

test "a page whose script takes a font away is not run" {
    const outcome = try runPage("unfonted.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.not_run, std.meta.activeTag(outcome));
    try testing.expectEqualStrings("takes a font away", outcome.not_run.detail);
}

test "changes of the runner's own leave a page as a new window shows it, whole and cut into views" {
    const gpa = testing.allocator;
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (pages) |page| try tmp.dir.writeFile(testing.io, .{ .sub_path = page.name, .data = page.bytes });
    var renderer: run.Renderer(Backend) = try .init(gpa, testing.io, tmp.dir, load, .{});
    defer renderer.deinit();
    for ([_][]const u8{ "broken.html", "white.html", "viewport-both.html", "glass.html", "annotated.html" }) |name| {
        const faults = try renderer.findLive(state.allocator(), name, 12, false);
        for (faults.?) |fault| std.debug.print("{s}: {f}\n", .{ name, fault });
        try testing.expectEqual(0, faults.?.len);
    }
    try testing.expectEqual(null, try renderer.findLive(state.allocator(), "changed.html", 6, false));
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

test "the blocks in an inline box positioned in flow stack in the block around it too (CSS 2.2 §9.2.1.1)" {
    const outcome = try runPage("unbroken.html");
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

test "the root uses the direction of the body and hands down its own (css-writing-modes-4 §8)" {
    const outcome = try runPage("direction-body.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a size that a keyword gives has a base of 13 pixels in monospace alone, as browsers have it" {
    const outcome = try runPage("monospace.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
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

test "an img draws its picture in the box that its attributes and a sheet size, on a line, as a block and as an item" {
    const outcome = try runPage("picture.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "an img shows its picture as the file stores it where image-orientation is none (css-images-3 §the-image-orientation)" {
    const outcome = try runPage("stored.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a block in an inline box stays out of the 3D space around the box (css-transforms-2 §3d-rendering-contexts)" {
    const outcome = try runPage("flat.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a picture stands for an object, an embed and a video, a clear one for a canvas, an object with no data shows its content and an img that names no picture nothing" {
    const outcome = try runPage("embedded.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "an img that names no picture is a replaced element, which takes a width and a height (HTML §15.4.2)" {
    const outcome = try runPage("unnamed.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "the canvas shows the color of the root or the body once, faded as the root is (css-backgrounds-3 §2.11.2)" {
    const outcome = try runPage("glass.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a share of a height in quirks mode passes the blocks with no height of their own (Quirks Mode Standard)" {
    const outcome = try runPage("quirk-height.html");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.pass, std.meta.activeTag(outcome));
}

test "a box that holds no text gives its line no height in quirks mode, and a br only a line of its own (Quirks Mode Standard)" {
    const outcome = try runPage("quirk-line.html");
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

/// The scripts of a test of positions.
const compares = "<!DOCTYPE html><script src=/resources/testharness.js></script><script src=/resources/testharnessreport.js></script><script src=/resources/check-layout-th.js></script>";

/// Runs `page` alone, a test of positions.
fn runPositions(page: []const u8) !run.Outcome {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "test.html", .data = page });
    var renderer: run.Renderer(Backend) = try .init(testing.allocator, testing.io, tmp.dir, load, .{});
    defer renderer.deinit();
    return renderer.runTest("test.html", null);
}

test "a test of positions passes when each number in it holds (cssom-view-1 §extensions-to-the-htmlelement-interface)" {
    for ([_][]const u8{
        // From the corner of the page, and from the padding edge of a
        // positioned element, whatever the parent.
        "<body onload=\"checkLayout('.a')\"><div class=a data-offset-x=8 data-offset-y=8 data-expected-width=106 data-expected-client-width=100 style='position: relative; width: 100px; border: 3px solid'><div><p data-offset-x=5 data-offset-y=7 data-total-x=7 data-expected-height=14 style='margin: 7px 0 0 5px; height: 10px; border: 2px solid'></p></div></div>",
        // A static cell is what the offsets inside it count from, and no
        // offset of a positioned element counts from it.
        "<body><table style='border-spacing: 10px'><td class=a data-offset-x=10 style='padding: 6px'><div data-offset-x=6 style='width: 20px; height: 20px'></div><div data-offset-x=24 style='position: absolute'></div></table><script>checkLayout('.a');</script>",
        // The caption is in the box of the table.
        "<body><table class=a data-expected-height=30 style='border-spacing: 0'><caption style='height: 20px'></caption><td style='padding: 0; height: 10px' data-offset-y=20></table><script>window.onload = function() { checkLayout('.a', false); done(); }</script>",
        // An inline box is as large as its lines, and starts where its first
        // one does.
        "<body style='margin: 0; width: 60px'><p style='margin: 0; font: 16px/20px monospace'>ab <span class=a data-offset-x=24 data-offset-y=2 data-expected-width=40 data-expected-height=36 data-expected-client-width=0>cd efgh</span></p><script>document.fonts.ready.then(() => checkLayout('.a'));</script>",
        // A box in a line is as high as its rounded height, and not as what
        // its rounded edges leave.
        "<body style='margin: 0'><p style='margin: 0; width: 10px; line-height: 0'><b style='display: inline-block; vertical-align: top; width: 10px; height: 10.75px'></b><b class=a data-expected-height=8 style='display: inline-block; vertical-align: top; width: 10px; height: 7.5px'></b></p><script>checkLayout('.a')</script>",
        // An element with no box reads 0, and a number may be off by less
        // than one.
        "<body><p class=a style='display: none' data-expected-width=0 data-offset-x=0></p><p class=a style='width: 20px' data-expected-width=20.9></p><script>checkLayout('.a')</script>",
        "<body><div style='overflow: auto; width: 50px; height: 40px' class=a data-expected-scroll-width=70 data-expected-scroll-height=90><div style='width: 70px; height: 90px'></div></div><script>checkLayout('body > .a')</script>",
        // The 12 pixels of a stable gutter are no padding, and a percent of the
        // padding is as wide as layout made it.
        "<body><div style='width: 200px'><div class=a data-expected-width=126 data-expected-client-width=100 data-expected-scroll-width=100 data-expected-padding-left=10 style='box-sizing: border-box; width: 126px; padding: 0 5%; border: 1px solid; position: relative; overflow: auto; scrollbar-gutter: stable both-edges'><p data-offset-x=10 data-expected-width=80></p></div></div><script>checkLayout('.a')</script>",
    }) |body| {
        const page = try std.mem.concat(testing.allocator, u8, &.{ compares, body });
        defer testing.allocator.free(page);
        const outcome = try runPositions(page);
        defer outcome.deinit(testing.allocator);
        errdefer std.debug.print("{s}: {any}\n", .{ body, outcome });
        try testing.expectEqual(.pass, std.meta.activeTag(outcome));
    }
}

test "a test of positions compares at each time that its scripts ask, in the window that their changes reach" {
    const page = compares ++
        \\<script src=support/style-change.js></script><body style='margin: 0'>
        \\<div id=item style='width: 20px'></div><p id=next class=other style='margin: 0; height: 10px'></p><script>
        \\setup({ explicit_done: true });
        \\function change(phase, expected) {
        \\  for (var id in expected) {
        \\    var element = document.getElementById(id);
        \\    element.className += ' ' + phase;
        \\    for (var name in expected[id]) element.setAttribute(name, expected[id][name]);
        \\  }
        \\  checkLayout('.' + phase, false);
        \\}
        \\change('before', { item: { 'data-expected-width': 20 }, next: { 'data-offset-y': 0 } });
        \\item.style.height = '30px';
        \\grow(item, 50);
        \\change('after', { item: { 'data-expected-width': 50 }, next: { 'data-offset-y': NEXT } });
        \\done();
        \\</script>
    ;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "support");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "support/style-change.js", .data = "function grow(element, width) { element.style.width = width + 'px'; }" });
    for ([_][]const u8{ "30", "31" }) |next| {
        const written = try std.mem.replaceOwned(u8, testing.allocator, page, "NEXT", next);
        defer testing.allocator.free(written);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "test.html", .data = written });
        var renderer: run.Renderer(Backend) = try .init(testing.allocator, testing.io, tmp.dir, load, .{});
        defer renderer.deinit();
        const outcome = try renderer.runTest("test.html", null);
        defer outcome.deinit(testing.allocator);
        errdefer std.debug.print("{any}\n", .{outcome});
        if (std.mem.eql(u8, next, "30")) {
            try testing.expectEqual(.pass, std.meta.activeTag(outcome));
            continue;
        }
        try testing.expectEqual(.misplaced, std.meta.activeTag(outcome));
        try testing.expectEqual(1, outcome.misplaced.failed);
        try testing.expectEqual(4, outcome.misplaced.count);
        // The fault is not in how zui follows the change.
        try testing.expect(!outcome.misplaced.is_stale);
        try testing.expectEqualStrings("offset-y 30 not 31 of p.other before after", outcome.misplaced.first());
    }
}

test "a test of positions fails with the first number that does not hold" {
    const outcome = try runPositions(compares ++ "<body><p class='a b' data-offset-x=9 data-expected-width=50 style='width: 20px'><b data-expected-width=1px>x</b></p><script>checkLayout('.a')</script>");
    defer outcome.deinit(testing.allocator);
    try testing.expectEqual(.misplaced, std.meta.activeTag(outcome));
    try testing.expectEqual(3, outcome.misplaced.failed);
    try testing.expectEqual(3, outcome.misplaced.count);
    try testing.expectEqualStrings("offset-x 8 not 9 of p.a b", outcome.misplaced.first());
    try testing.expectEqualStrings("offset-x 8 not 9 of p.a b\nexpected-width 20 not 50 of p.a b\nexpected-width 8 not 1px of b\n", outcome.misplaced.differences);
}

test "a test of positions that asks or holds more than was compared is not run, and says why" {
    const Case = struct { []const u8, Page.Reason, []const u8 };
    const held = "<p class=a style='width: 20px' data-expected-width=20></p>";
    for ([_]Case{
        .{ "<body>" ++ held ++ "<script>checkLayout('.a'); location.reload();</script>", .script, "location" },
        .{ "<body>" ++ held ++ "<script>setup({ single_test: true }); checkLayout('.a');</script>", .script, "setup" },
        .{ "<body>" ++ held ++ "<script>checkLayout(document.body)</script>", .script, "checkLayout(node)" },
        .{ "<body onload=\"checkLayout('.a')\">" ++ held ++ "<script src=support/change.js></script>", .script, "support/change.js" },
        .{ "<body>" ++ held ++ "<script>checkLayout('.a')</script>" ++ held, .unmeasured, "data-expected-width that no selector picks" },
        .{ "<body>" ++ held ++ "<p onerror='go()'></p><script>checkLayout('.a')</script>", .script, "onerror" },
        .{ "<body><iframe></iframe>" ++ held ++ "<script>checkLayout('.a')</script>", .element, "iframe" },
        .{ "<body>" ++ held ++ "<script>checkLayout('.a:first-child')</script>", .unmeasured, "selector .a:first-child" },
        .{ "<body>" ++ held ++ "<p><b data-offset-x=8></b></p><script>checkLayout('.a')</script>", .unmeasured, "data-offset-x that no selector picks" },
        .{ "<body><div class=a data-expected-heigth=0>" ++ held ++ "</div><script>checkLayout('.a')</script>", .unmeasured, "data-expected-heigth" },
        .{ "<body><b class=a data-expected-margin-left=0>x</b>" ++ held ++ "<script>checkLayout('.a')</script>", .unmeasured, "data-expected-margin-left of a used margin" },
        .{ "<body>" ++ held ++ "<script>checkLayout('.b')</script>", .unmeasured, "data-expected-width that no selector picks" },
        .{ "<body><p class=a></p><script>checkLayout('.a')</script>", .unmeasured, "no number" },
    }) |case| {
        const body, const reason, const detail = case;
        const page = try std.mem.concat(testing.allocator, u8, &.{ compares, body });
        defer testing.allocator.free(page);
        const outcome = try runPositions(page);
        defer outcome.deinit(testing.allocator);
        errdefer std.debug.print("{s}: {any}\n", .{ body, outcome });
        try testing.expectEqual(.not_run, std.meta.activeTag(outcome));
        try testing.expectEqual(reason, outcome.not_run.reason);
        try testing.expectEqualStrings(detail, outcome.not_run.detail);
    }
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

test "a picture whose digest is not the one its integrity() names does not load (css-values-5 §request-url-modifiers)" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "green.png", .data = "green" });
    const document = try html.parse(gpa,
        \\<!DOCTYPE html>
        \\<style>
        \\a { background: url("green.png" integrity("sha256-ukeIsiaqjcLm3HQki7n2GM+oyVngwmwUe+SPaDmgsIg=") crossorigin(anonymous)) }
        \\b { background: url("green.png" integrity("sha256-AAAA")) 0 0 }
        \\</style>
    );
    var page: Page = try .init(gpa, testing.io, tmp.dir, "test.html", document);
    defer page.deinit();
    try testing.expect(std.mem.find(u8, page.sheet, "a { background: url(\"green.png\") }") != null);
    try testing.expect(std.mem.find(u8, page.sheet, "b { background: url(\"\") 0 0 }") != null);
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

test "a font comes from a data url, whatever type the url gives it" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\<!DOCTYPE html>
        \\<link rel="match" href="ref.html">
        \\<style>
        \\@font-face { font-family: a; src: url(data:font/otf;base64,T1RUTwA=) }
        \\@font-face { font-family: b; src: url("data:;charset=utf-8,wOF2%00") }
        \\@font-face { font-family: c; src: url("data:font/ttf,none") }
        \\</style>
    ;
    const document = try html.parse(gpa, source);
    var page: Page = try .init(gpa, testing.io, tmp.dir, "test.html", document);
    defer page.deinit();
    try testing.expect(page.blocker == null);
    try testing.expectEqual(2, page.fonts.len);
    try testing.expectEqualStrings("OTTO\x00", page.fonts[0].bytes.?);
    try testing.expectEqualStrings("wOF2\x00", page.fonts[1].bytes.?);
    for (page.fonts) |font| {
        const src = try gpa.print("src: url(\"{s}\")", .{font.name});
        defer gpa.free(src);
        try testing.expect(std.mem.find(u8, page.sheet, src) != null);
    }
    try testing.expect(std.mem.find(u8, page.sheet, "url(\"data:font/ttf,none\")") != null);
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
