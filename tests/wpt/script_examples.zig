//! Tests of `Script.zig` and `members.zig`: small pages, and what each holds
//! at every stage at which a browser lays it out or draws it.

const std = @import("std");
const testing = std.testing;
const Document = @import("Document.zig");
const Script = @import("Script.zig");
const html = @import("html.zig");

fn write(page: *const Document, node: Document.Index, w: *std.Io.Writer) !void {
    if (page.kind(node) == .text) return w.writeAll(page.text(node));
    if (page.isHtml(node, "script")) return;
    try w.print("<{s}", .{page.name(node)});
    for (page.attributesOf(node)) |item| {
        const name = item.name.of(page.bytes);
        if (!std.mem.eql(u8, name, "onload")) try w.print(" {s}=\"{s}\"", .{ name, item.value.of(page.bytes) });
    }
    try w.writeAll(">");
    var children = page.children(node);
    while (children.next()) |child| try write(page, child, w);
    try w.print("</{s}>", .{page.name(node)});
}

fn runPage(arena: std.mem.Allocator, source: []const u8) !Script.Result {
    const document = try html.parse(arena, try std.mem.concat(arena, u8, &.{ "<!DOCTYPE html>", source }));
    return (try Script.run(arena, arena, testing.io, .cwd(), "css/a/b.html", &document)).?;
}

/// Checks what the body of `source` holds at each stage.
fn expectStages(source: []const u8, expected: []const []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const result = try runPage(arena, source);
    if (result == .unread) {
        std.debug.print("unread: {s}\n", .{result.unread});
        return error.TestUnexpectedResult;
    }
    for (result.finished.stages, 0..) |*stage, i| {
        var out: std.Io.Writer.Allocating = .init(arena);
        if (stage.document.find("body")) |body| {
            var children = stage.document.children(body);
            while (children.next()) |child| try write(&stage.document, child, &out.writer);
        }
        if (i < expected.len) try testing.expectEqualStrings(expected[i], out.written());
    }
    try testing.expectEqual(expected.len, result.finished.stages.len);
}

/// Checks what the one paragraph of a page holds after `script`, which finds
/// it as `p`.
fn expectText(script: []const u8, expected: []const u8) !void {
    const source = try std.mem.concat(testing.allocator, u8, &.{ "<body><p id=p></p><script>", script, "</script>" });
    defer testing.allocator.free(source);
    const page = try testing.allocator.print("<p id=\"p\">{s}</p>", .{expected});
    defer testing.allocator.free(page);
    try expectStages(source, &.{page});
}

fn expectUnread(source: []const u8, why: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const result = try runPage(arena_state.allocator(), source);
    if (result != .unread) return error.TestUnexpectedResult;
    try testing.expectEqualStrings(why, result.unread);
}

test "a page without a script has no stages" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const document = try html.parse(arena, "<!DOCTYPE html><p>a");
    try testing.expectEqual(null, try Script.run(arena, arena, testing.io, .cwd(), "a.html", &document));
}

test "a read of the layout ends a stage, and a script sees what stands before it" {
    try expectStages("<body><p id=a>a</p><script>document.body.offsetTop; a.className = 'x';</script><p>b</p>", &.{
        "<p id=\"a\">a</p>",
        "<p id=\"a\" class=\"x\">a</p><p>b</p>",
    });
    try expectStages("<body><script>if (document.getElementById('a') === null) document.body.append('none');</script><p id=a></p>", &.{"none<p id=\"a\"></p>"});
    try expectStages("<body><p id=a></p><script>a.getBoundingClientRect(); a.title = 't'; getComputedStyle(a).width; a.title = 'u'</script>", &.{
        "<p id=\"a\"></p>", "<p id=\"a\" title=\"t\"></p>", "<p id=\"a\" title=\"u\"></p>",
    });
    // What two layouts find the same is laid out once.
    try expectStages("<body><p id=a></p><script>a.offsetTop; a.title = 't'; a.removeAttribute('title'); a.offsetTop</script>", &.{"<p id=\"a\"></p>"});
}

test "handlers, timers and frames run in their order" {
    try expectStages("<body onload=\"go('load')\"><script>function go(name) { document.body.append(name + ' ') } document.addEventListener('DOMContentLoaded', () => go('ready')); setTimeout(() => go('timer'), 10); requestAnimationFrame(() => go('frame'));</script>", &.{
        "", "ready load timer frame ",
    });
    try expectStages("<html class=reftest-wait><body><script>window.onload = () => { requestAnimationFrame(() => { document.body.append('a'); requestAnimationFrame(() => { document.body.append('b'); document.documentElement.classList.remove('reftest-wait'); }); }); };</script>", &.{ "", "a", "ab" });
    try expectStages("<html class=reftest-wait><body><script src=/common/reftest-wait.js></script><script>onload = function() { document.body.append('a'); setTimeout(takeScreenshot, 500); setTimeout(() => document.body.append('late'), 900); }</script>", &.{ "", "a", "a" });
    try expectStages("<html class=reftest-wait><body><script>document.documentElement.addEventListener('TestRendered', () => { document.body.append('a'); document.documentElement.className = ''; })</script>", &.{ "", "a" });
}

test "an element's handler runs once the page is read" {
    try expectStages("<head><link rel=stylesheet onload=\"document.body && document.body.append('link')\"></head><body one=1 onload=\"document.body.append('page')\"><p></p>", &.{ "<p></p>", "<p></p>linkpage" });
}

test "a handler that waits for a pointer, a key or a form never runs, and stays an attribute" {
    try expectStages("<body><p onclick='a(' OnKeyDown='b' onfocus='c'>x</p><script>document.querySelector('p').setAttribute('onsubmit', 'd')</script>", &.{"<p onclick=\"a(\" onkeydown=\"b\" onfocus=\"c\" onsubmit=\"d\">x</p>"});
}

test "a picture's handler runs once it has loaded, before the page's own" {
    const picture = "data:image/png;base64,";
    try expectStages("<body onload=\"document.body.append('page')\"><img id=i><script>i.src = '" ++ picture ++ "a'; i.onload = () => document.body.append('picture'); i.src = '" ++ picture ++ "b'; document.body.append('script ')</script><p></p>", &.{
        "<img id=\"i\" src=\"" ++ picture ++ "b\"></img>script <p></p>",
        "<img id=\"i\" src=\"" ++ picture ++ "b\"></img>script <p></p>picturepage",
    });
    try expectStages("<body><img id=i src=x><script>onload = () => { i.onload = () => document.body.append('late'); document.body.offsetTop; i.src = '" ++ picture ++ "' }</script>", &.{
        "<img id=\"i\" src=\"x\"></img>",
        "<img id=\"i\" src=\"" ++ picture ++ "\"></img>late",
    });
}

test "a promise runs what follows it after the task that settles it" {
    try expectStages(
        \\<html class="reftest-wait"><body><script src="/common/rendering-utils.js"></script><script>
        \\async function go() {
        \\  document.body.append('1');
        \\  await waitForAtLeastOneFrame();
        \\  document.body.append('2');
        \\  await document.fonts.ready;
        \\  document.body.append('3');
        \\  document.documentElement.classList.remove("reftest-wait");
        \\}
        \\onload = go;
        \\</script>
    , &.{ "", "1", "123" });
    try expectText("Promise.resolve('a').then(x => { p.append(x) }).then(() => p.append('c')); p.append('b');", "bac");
    try expectText("new Promise(resolve => { resolve('a'); resolve('b') }).then(x => p.append(x));", "a");
    try expectText("Promise.all([Promise.resolve('a'), 'b']).then(all => { for (const x of all) p.append(x) });", "ab");
    try expectUnread("<body><script>async function f() { await 1; } function g() { f(); document.body.append('x'); } g();</script>", "a call that waits, before others");
}

test "words, sums, loops, conditions and variables give what JavaScript gives" {
    try expectText("p.append(1 + 2 + 'a' + 1.5 + -3)", "3a1.5-3");
    try expectText("p.append(`${7 % 4}-${10 / 4}-${2 * 3}`)", "3-2.5-6");
    try expectText("for (let i = 0; i < 5; i++) { if (i == 1) continue; if (i === 4) break; p.append(i) }", "023");
    try expectText("let i = 3; while (i > 0) { p.append(i--) } p.append(++i)", "3211");
    try expectText("var f = []; for (let i = 0; i < 3; i++) f.push(() => p.append(i)); f.forEach(g => g())", "012");
    try expectText("var i = 1; { let i = 2; } if (true) { var j = i } p.append(j)", "1");
    try expectText("p.append(later(2)); function later(x) { return x > 1 ? 'big' : 'small' }", "big");
    try expectText("const o = { a: 'x', 'b': 2 }; o.a += o.b; p.append(o.a)", "x2");
    try expectText("p.append(null || 'or', '' && 'and', !0 && 'not')", "ornot");
    try expectText("const o = { b: 1, a: 'x' }; for (const name in o) p.append(name, o[name]); p.append(o['c'] == null)", "b1axtrue");
    try expectText("let a = [1, 2]; p.append(a.length, a[1]); p.append(a[2] == null)", "22true");
    try expectText("p.append(undefined === null, 1 === '1', 'a' != 'b')", "falsefalsetrue");
}

test "a list spreads its items, and a loop writes a variable of outside" {
    try expectText("const a = [2, 3]; [1, ...a, ...[]].forEach(n => p.append(n)); p.append(...a)", "12323");
    try expectText("let n = 0; for (n of [4, 5]) p.append(n); p.append(n)", "455");
    try expectText("function f() { for (k in { a: 1 }) {} } f(); p.append(k, void 0 == null)", "atrue");
    try expectText("window.kept = 7; p.append(kept, window.kept)", "77");
    try expectStages("<body><i>1</i><i>2</i><script>[...document.querySelectorAll('i')].forEach((e, i) => e.append(i))</script>", &.{"<i>10</i><i>21</i>"});
}

test "a pattern takes a value apart, and what it misses has a default" {
    try expectText("const [a, , b = 'x', ...c] = [1, 2, undefined, 4, 5]; p.append(a, b, c.length, c[1])", "1x25");
    try expectText("let { a, b: { c }, d = a + 1, ['e' + a]: e, ...rest } = { a: 1, b: { c: 2 }, e1: 3, f: 4 }; p.append(a, c, d, e, Object.keys(rest).join())", "1223f");
    try expectText("var [a, b] = 'hi', { length } = 'four'; p.append(b, a, length)", "ih4");
    try expectText("for (const [name, { at }] of [['x', { at: 1 }], ['y', { at: 2 }]]) p.append(name, at)", "x1y2");
    try expectText("[[1, 2], [3, 4]].forEach(([a, b], i) => p.append(a * b + i))", "213");
    try expectText("const f = ({ a, b = 'none' } = {}, c = b, ...d) => p.append(a == null, b, c, d.length, ';'); f(); f({ a: 1 }, null, 3, 4)", "truenonenone0;falsenonenull2;");
    try expectText("var a = 1; var { a, b } = { b: 2 }; p.append(a == null, b); for (var [a] of [[7]]) {} p.append(a)", "true27");
}

test "an object takes names alone, computed ones, functions and the fields of another" {
    try expectText("const a = 1, b = 'k'; const o = { a, [b + a]: 2, 3: 'n', f(x) { return x * 2 }, ...{ a: 5, z: 6 } }; p.append(o.a, o['k1'], o[3], o.f(4), o['z'])", "52n86");
    try expectText("const o = { a: 0, b: 0 }; o.a = 1; o['b'] = 2; o[7] = 3; p.append(o.a + o.b + o['7'])", "6");
    try expectText("const l = [1, 2]; l[0] = 5; l[2] = 6; p.append(l.join('-'))", "5-2-6");
    try expectText("const o = { b: 1, a: 2 }; p.append(Object.keys(o).join(), Object.values(o).join(), Object.entries(o).map(([k, v]) => k + v).join(''))", "b,a1,2b1a2");
    try expectText("const o = Object.assign({ a: 1 }, { b: 2 }, null, { a: 3 }); p.append(o.a, o.b, Object.fromEntries([['x', 4]]).x, Object.entries(['q'])[0].join('='))", "3240=q");
}

test "a list, a text and a number have the functions that JavaScript gives them" {
    try expectText("p.append([1].concat(2, [3, [4]]).length, [3, 1, 2].sort().join(), [3, 1, 2].sort((a, b) => b - a).join(''), [1, 10, 9].sort().join())", "41,2,33211,10,9");
    try expectText("p.append([1, 2, 3, 4].slice(1, -1).join(), [1, 2, 3].slice(-2).join(), [1, 2, 3].slice(2, 1).length, [1, 2].reverse().join())", "2,32,302,1");
    try expectText("p.append([1, 2, 3].map(n => n * 2).join(), [1, 2, 3].filter(n => n % 2).join(), [1, 2, 3].find(n => n > 1), [1, 2].findIndex(n => n > 5))", "2,4,61,32-1");
    try expectText("p.append([1, 2].some(n => n > 1), [1, 2].every(n => n > 1), [1, 2, 3].reduce((a, b) => a + b), [1, 2].reduce((a, b) => a + b, 'x'))", "truefalse6x12");
    try expectText("p.append([1, [2, [3]]].flat().length, [1, 2].flatMap(n => [n, n]).join(), [null, 1, undefined].join('.'), [1, 2].includes(2), [1, 2].indexOf('2'))", "31,1,2,2.1.true-1");
    try expectText("const l = [1, 2, 3]; p.append(l.pop(), l.shift(), l.unshift(8, 9), l.join(), [1, 2].fill(0).join(), [].pop() == null)", "3138,9,20,0true");
    try expectText("const l = [1, 2]; l.forEach(n => l.push(n)); p.append(l.length); for (const [i, n] of ['a'].entries()) p.append(i, n)", "40a");
    try expectText("p.append([1, [2, 'a'], null], `${['b', 3]}`)", "1,2,a,b,3");
    try expectText("p.append(Array.isArray([]), Array.isArray('a'), Array.from('ab').join(), Array.from({ length: 3 }, (_, i) => i * i).join(), Array.of(1, 2).length)", "truefalsea,b0,1,42");
    try expectText("for (const i in ['a', 'b']) p.append(i + 1); for (const c of 'xy') p.append(c, '.')", "0111x.y.");
    try expectText("p.append('a, b,'.split(', ').length, 'abc'.split('').join('-'), 'a b'.split(' ')[1], 'x'.split('y').length)", "2a-b-cb1");
    try expectText("p.append('abcd'.slice(1, -1), 'abcd'.slice(3, 1), 'abcd'.substring(3, 1), 'abcd'.substring(-1, 1), 'abc'.charAt(1), 'abc'.charAt(9), 'abc'[2])", "bcbcabc");
    try expectText("p.append(' a '.trim(), 'a'.padStart(3, '01'), 'a'.padEnd(2) + '.', 'ab'.repeat(2), 'aba'.replace('a', 'x'), 'aba'.replaceAll('a', 'x'))", "a01aa .ababxbaxbx");
    try expectText("p.append('Ab'.toUpperCase(), 'Ab'.toLowerCase(), 'abc'.includes('bc'), 'abc'.startsWith('b'), 'abc'.endsWith('c'), 'abc'.indexOf('c'), 'a'.concat(1, 'b'))", "ABabtruefalsetrue2a1b");
    try expectText("p.append((1.005).toFixed(2), ' ', (2.5).toFixed(), ' ', (-1.5).toFixed(), ' ', (0.1).toFixed(3), ' ', (12).toString())", "1.00 3 -2 0.100 12");
}

test "a number is read from a text, and Math gives what it gives" {
    try expectText("p.append(parseFloat('12.5px'), ' ', parseFloat('.5'), ' ', parseFloat('1.e3'), ' ', parseFloat('7.'), ' ', parseFloat('-1e-1x'), ' ', parseFloat('1e'), ' ', parseInt(' 42.9'))", "12.5 0.5 1000 7 -0.1 1 42");
    try expectText("p.append(Number.isNaN(parseFloat('px')), Number.isInteger(2), Number.isInteger(2.5), Number.isFinite(Infinity), Number('3') + 1, String(4) + 1)", "truetruefalsefalse441");
    try expectText("p.append(Math.max(1, 3, 2), Math.min(4, 2), Math.abs(-1), Math.floor(-1.5), Math.ceil(1.2), Math.round(2.5), Math.round(-2.5), Math.trunc(-1.7))", "321-223-2-1");
    try expectText("p.append(Math.sqrt(16), Math.pow(2, 5), Math.sign(-3), Math.hypot(3, 4), Math.round(Math.sin(Math.PI / 6) * 10), Math.round(Math.atan2(1, 1) * 100))", "432-15579");
}

test "an error leaves what it is thrown in, up to what catches it" {
    try expectText("try { p.append(1); throw 'a'; p.append(2) } catch (e) { p.append(e) } finally { p.append(3) } p.append(4)", "1a34");
    try expectText("function f(x) { if (x) throw new Error('no ' + x); return 'yes' } for (const x of [0, 1]) try { p.append(f(x)) } catch ({ name, message }) { p.append(name, message) }", "yesErrorno 1");
    try expectText("function f() { try { return 1 } finally { p.append(2) } } p.append(f()); function g() { try { throw 1 } catch { return 3 } finally { return 4 } } p.append(g())", "214");
    try expectText("for (const x of [1, 2, 3]) { try { if (x == 2) continue; p.append(x) } finally { p.append('.') } }", "1..3.");
    try expectText("try { try { throw 1 } finally { p.append('a') } } catch (e) { p.append(e) }", "a1");
    try expectText("try { [1, 2].forEach(x => { p.append(x); throw x + 5 }) } catch (e) { p.append(e) }", "16");
}

test "a value names its kind, and an object says what it holds" {
    try expectText("p.append(typeof 1, typeof 'a', typeof true, typeof undefined, typeof null, typeof [], typeof {}, typeof (() => 1), typeof Math, typeof parseInt)", "numberstringbooleanundefinedobjectobjectobjectfunctionobjectfunction");
    try expectText("const o = { a: undefined }; p.append('a' in o, 'b' in o, !('b' in o) && typeof o === 'object')", "truefalsetrue");
    try expectText("for (var k in { x: 1 }) p.append(k); for (k in { y: 1 }) p.append(k)", "xy");
    try expectText("if (document.getElementById) p.append(typeof document.createElement)", "function");
    try expectStages("<body><script>document.body.append(new Image(4, 5), new Image)</script>", &.{"<img width=\"4\" height=\"5\"></img><img></img>"});
}

test "an element takes what it computes for itself as its own style" {
    const own = "<p id=\"p\" style=\"color: revert-layer;\"></p>";
    try expectStages("<body><p id=p></p><script>p.style.setProperty('color', getComputedStyle(p).getPropertyValue('COLOR'))</script>", &.{ "<p id=\"p\"></p>", own });
    try expectStages("<body><p id=p></p><script>p.style.color = window.getComputedStyle(p).color; const s = getComputedStyle(p); p.style.backgroundColor = s['background-color']</script>", &.{ "<p id=\"p\"></p>", own, "<p id=\"p\" style=\"color: revert-layer; background-color: revert-layer;\"></p>" });
    for ([_][]const u8{
        "const c = getComputedStyle(p).color; p.className = 'a'; p.style.color = c",
        "document.body.style.color = getComputedStyle(p).color",
        "p.style.backgroundColor = getComputedStyle(p).color",
        "p.style.color = 'red'; p.style.top = getComputedStyle(p).top",
        "p.append(getComputedStyle(p).color)",
    }) |script| {
        const source = try std.mem.concat(testing.allocator, u8, &.{ "<body><p id=p></p><script>", script, "</script>" });
        defer testing.allocator.free(source);
        try expectUnread(source, "a text of a layout");
    }
    try expectUnread("<body><script>if (getComputedStyle(document.body).color == 'red') document.body.remove()</script>", "a condition on a layout");
    try expectUnread("<body><script>[document.body.offsetTop].includes(0)</script>", "a comparison with a layout");
}

test "a text changes in place" {
    const page = "<body><p id=p>abcd</p><script>const t = p.firstChild; ";
    try expectStages(page ++ "t.appendData('e'); t.insertData(1, '-'); t.deleteData(3, 1); t.replaceData(3, 9, 'xy')</script>", &.{"<p id=\"p\">a-bxy</p>"});
}

test "nodes are found as the page stands" {
    const page = "<body><ul id=u><li class='a b'>1</li><li class=b>2</li></ul><script>";
    try expectStages(page ++ "const l = document.getElementsByClassName('b'); l[0].className = ''; l[0].append('x')</script>", &.{"<ul id=\"u\"><li class=\"\">1</li><li class=\"b\">2x</li></ul>"});
    try expectStages(page ++ "u.querySelector('li:not(.a)').append('x'); document.querySelectorAll('ul > li').forEach((e, i) => e.append(i))</script>", &.{"<ul id=\"u\"><li class=\"a b\">10</li><li class=\"b\">2x1</li></ul>"});
    try expectStages(page ++ "u.firstChild.nextSibling.append(u.children.length); u.lastElementChild.previousElementSibling.parentNode.append(document.getElementsByTagName('LI').length)</script>", &.{"<ul id=\"u\"><li class=\"a b\">1</li><li class=\"b\">22</li>2</ul>"});
    try expectStages(page ++ "for (const e of Array.from(u.children)) if (e.matches('.a')) e.closest('ul').title = e.textContent</script>", &.{"<ul id=\"u\" title=\"1\"><li class=\"a b\">1</li><li class=\"b\">2</li></ul>"});
}

test "nodes are made, moved and taken out" {
    const page = "<body><div id=d><b>1</b><i>2</i></div><script>const b = d.firstChild, i = d.lastChild; ";
    try expectStages(page ++ "const e = document.createElement('EM'); e.appendChild(document.createTextNode('n')); d.insertBefore(e, i)</script>", &.{"<div id=\"d\"><b>1</b><em>n</em><i>2</i></div>"});
    try expectStages(page ++ "d.appendChild(b); i.remove()</script>", &.{"<div id=\"d\"><b>1</b></div>"});
    try expectStages(page ++ "d.removeChild(b); d.replaceChild(b, i); b.after('x', i); b.before('y')</script>", &.{"<div id=\"d\">y<b>1</b>x<i>2</i></div>"});
    try expectStages(page ++ "d.prepend(i.cloneNode(true)); b.replaceWith(i.cloneNode())</script>", &.{"<div id=\"d\"><i>2</i><i></i><i>2</i></div>"});
    try expectStages(page ++ "const f = document.createDocumentFragment(); f.append(i, b); d.replaceChildren(f)</script>", &.{"<div id=\"d\"><i>2</i><b>1</b></div>"});
    try expectStages(page ++ "b.innerHTML = '<u>x</u>y'; i.insertAdjacentHTML('beforebegin', '<s>z</s>'); i.firstChild.data = 3</script>", &.{"<div id=\"d\"><b><u>x</u>y</b><s>z</s><i>3</i></div>"});
    try expectStages(page ++ "b.textContent = ''; i.innerText = 'x\\ny'</script>", &.{"<div id=\"d\"><b></b><i>x<br></br>y</i></div>"});
    try expectStages("<body><table><tbody id=t></table><script>t.innerHTML = '<tr><td>1<td>2'</script>", &.{"<table><tbody id=\"t\"><tr><td>1</td><td>2</td></tr></tbody></table>"});
}

test "attributes, classes and styles are written" {
    const page = "<body><p id=p class='a b' style='color: red'></p><script>";
    try expectStages(page ++ "p.setAttribute('TITLE', 1); p.dir = 'rtl'; p.hidden = true; p.classList.toggle('a'); p.classList.add('c', 'b')</script>", &.{"<p id=\"p\" class=\"b c\" style=\"color: red\" title=\"1\" dir=\"rtl\" hidden=\"\"></p>"});
    try expectStages(page ++ "p.style.backgroundColor = 'green'; p.style['z-index'] = 2; p.style.color = ''; p.classList.replace('a', 'z')</script>", &.{"<p id=\"p\" class=\"z b\" style=\"background-color: green; z-index: 2;\"></p>"});
    try expectStages(page ++ "p.style.setProperty('--x', 'Y', 'important'); p.style.removeProperty('color'); p.removeAttribute('class')</script>", &.{"<p id=\"p\" style=\"--x: Y !important;\"></p>"});
    try expectStages(page ++ "p.style = 'top: 0'; p.className += ' c'; p.toggleAttribute('open')</script>", &.{"<p id=\"p\" class=\"a b c\" style=\"top: 0\" open=\"\"></p>"});
}

test "a scroll follows the layout that it needs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const result = try runPage(arena_state.allocator(), "<body><p id=p></p><script>p.scrollTop = 5; p.scrollTo({ left: 7, behavior: 'instant' }); p.title = 'x'; p.scrollBy(1, 2)</script>");
    const stages = result.finished.stages;
    try testing.expectEqual(2, stages.len);
    try testing.expectEqual(2, stages[0].scrolls.items.len);
    try testing.expectEqual(5, stages[0].scrolls.items[0].y);
    try testing.expectEqual(null, stages[0].scrolls.items[0].x);
    try testing.expectEqual(7, stages[0].scrolls.items[1].x);
    try testing.expect(stages[1].scrolls.items[0].is_relative);
}

test "a comparison of positions follows the layout that it needs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const loads = "<script src=/resources/testharness.js></script><script src=/resources/check-layout-th.js></script><script src=/css/css-anchor-position/support/test-common.js></script><script>";
    const page = "<body><p id=p></p>" ++ loads ++
        \\async function go() {
        \\  checkLayout('#p', false);
        \\  p.title = 'x';
        \\  await waitUntilNextAnimationFrame();
        \\  p.className = 'y';
        \\  await checkLayoutForAnchorPos('.y');
        \\  checkLayout('p');
        \\  p.className = 'z';
        \\}
        \\setup({ explicit_done: true });
        \\onload = go;
        \\</script>
    ;
    const stages = (try runPage(arena_state.allocator(), page)).finished.stages;
    try testing.expectEqual(3, stages.len);
    try testing.expectEqual(1, stages[0].checks.items.len);
    try testing.expectEqualStrings("#p", stages[0].checks.items[0]);
    try testing.expectEqual(2, stages[1].checks.items.len);
    try testing.expectEqualStrings(".y", stages[1].checks.items[0]);
    try testing.expectEqualStrings("p", stages[1].checks.items[1]);
    try testing.expectEqual(0, stages[2].checks.items.len);
    // A stage scrolls before its positions are compared.
    try expectUnread("<body><p id=p></p>" ++ loads ++ "p.scrollTop = 1; checkLayout('p'); p.scrollTop = 2</script>", "scrolls what it has compared");
    try expectUnread("<body><p id=p></p>" ++ loads ++ "test(() => {})</script>", "test");
}

test "a frame between two scrolls of one layout shows the first" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const result = try runPage(arena_state.allocator(), "<body><p id=p></p><script>p.scrollTop = 5; p.scrollLeft = 5; requestAnimationFrame(() => p.scrollTop = 0)</script>");
    try testing.expectEqual(1, result.finished.stages.len);
    const scrolls = result.finished.stages[0].scrolls.items;
    try testing.expectEqual(3, scrolls.len);
    try testing.expectEqual(scrolls[0].time, scrolls[1].time);
    try testing.expect(scrolls[2].time > scrolls[1].time);
}

test "the window scrolls as its root does, and an element comes into view" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const result = try runPage(arena_state.allocator(), "<body><p id=p></p><script>scrollTo(0, 5); scrollBy({ top: 6 }); document.scrollingElement.scrollLeft = 7; p.scrollIntoView({ block: 'center' }); p.scrollIntoView(false); p.scrollIntoView()</script>");
    try testing.expectEqual(1, result.finished.stages.len);
    const scrolls = result.finished.stages[0].scrolls.items;
    try testing.expectEqual(6, scrolls.len);
    for (scrolls[0..3]) |scroll| {
        try testing.expectEqual(scrolls[0].node, scroll.node);
        try testing.expectEqual(null, scroll.into_view);
    }
    try testing.expectEqual(5, scrolls[0].y);
    try testing.expectEqual(6, scrolls[1].y);
    try testing.expect(scrolls[1].is_relative);
    try testing.expectEqual(7, scrolls[2].x);
    try testing.expectEqual(Script.IntoView{ .block = .center }, scrolls[3].into_view);
    try testing.expectEqual(Script.IntoView{ .block = .end }, scrolls[4].into_view);
    try testing.expectEqual(Script.IntoView{}, scrolls[5].into_view);
}

test "the focus goes to an element that takes it, once the page is laid out without it" {
    const before = "<p id=\"p\" tabindex=\"0\"></p><a id=\"a\" href=\"\"></a><b id=\"b\"></b>";
    const page = "<body><p id=p tabindex=0></p><a id=a href></a><b id=b></b><script>";
    const on_first = "<p id=\"p\" tabindex=\"0\" zui-wpt-focus=\"\"></p><a id=\"a\" href=\"\"></a><b id=\"b\"></b>";
    const on_second = "<p id=\"p\" tabindex=\"0\"></p><a id=\"a\" href=\"\" zui-wpt-focus=\"\"></a><b id=\"b\"></b>";
    try expectStages(page ++ "p.focus(); b.focus()</script>", &.{ before, on_first });
    try expectStages(page ++ "p.focus(); a.focus()</script>", &.{ before, on_first, on_second });
    try expectStages(page ++ "a.focus(); p.blur(); a.blur()</script>", &.{ before, on_second, before });
    // An element that leaves the page loses it.
    try expectStages(page ++ "p.focus(); document.body.prepend(p)</script>", &.{ before, on_first, before });
}

test "a popover that opens closes each automatic one that it is not inside of (HTML §6.12.1)" {
    try expectStages(
        "<body><p id=a popover></p><p id=b popover=manual></p><p id=c popover=auto></p><script>a.showPopover(); b.togglePopover(); c.showPopover()</script>",
        &.{"<p id=\"a\" popover=\"\"></p><p id=\"b\" popover=\"manual\" zui-wpt-popover=\"2\"></p><p id=\"c\" popover=\"auto\" zui-wpt-popover=\"3\"></p>"},
    );
    try expectStages(
        "<body><div id=a popover><div id=b popover></div></div><script>a.showPopover(); b.showPopover(); b.hidePopover()</script>",
        &.{"<div id=\"a\" popover=\"\" zui-wpt-popover=\"1\"><div id=\"b\" popover=\"\"></div></div>"},
    );
}

test "a modal dialog takes the focus from the page and gives it back (HTML §4.11.4)" {
    const page = "<body><p id=p tabindex=0></p><dialog id=d><a id=a href></a></dialog><script>p.focus(); d.showModal(); p.focus(); ";
    const before = "<p id=\"p\" tabindex=\"0\"></p><dialog id=\"d\"><a id=\"a\" href=\"\"></a></dialog>";
    const focused = "<p id=\"p\" tabindex=\"0\" zui-wpt-focus=\"\"></p><dialog id=\"d\"><a id=\"a\" href=\"\"></a></dialog>";
    const open = "<p id=\"p\" tabindex=\"0\"></p><dialog id=\"d\" open=\"\" zui-wpt-modal=\"1\"><a id=\"a\" href=\"\"></a></dialog>";
    try expectStages(page ++ "</script>", &.{ before, focused, open });
    try expectStages(page ++ "document.body.offsetTop; d.close()</script>", &.{ before, focused, open, focused });
}

test "a script with one thing that is not known is unread whole" {
    try expectUnread("<body><script>document.body.append('a'); if (false) { unknown() }</script>", "unknown");
    try expectUnread("<body><script>document.body.append('a'); if (false) { document.body.animate() }</script>", ".animate");
    try expectUnread("<body><script>let a = document.body.offsetTop; document.body.append(a + 1)</script>", "a text of a layout");
    try expectUnread("<body><script>if (document.body.offsetTop > 1) document.body.remove()</script>", "a condition on a layout");
    try expectUnread("<body><script>document.querySelector('p').remove()</script>", "null.remove");
    try expectUnread("<body><script>document.body.value = 2</script>", "body.value");
    try expectUnread("<body><script>document.body.scrollTop = 5</script>", "scrolls the body");
    try expectUnread("<body><style>html { Scroll-Behavior: smooth }</style><script>scrollTo(0, 5)</script>", "a scroll that may take time");
    try expectUnread("<body><p id=p></p><script>p.scrollIntoView({ behavior: 'smooth' })</script>", "scrollIntoView with smooth");
    try expectUnread("<body><p id=p tabindex=0 onblur='a()'></p><script>p.focus()</script>", "moves the focus past a handler");
    try expectUnread("<body><p id=p tabindex=0></p><script>p.focus({ preventScroll: true })</script>", "focus with options");
    try expectUnread("<body><p id=p></p><script>p.showPopover()</script>", "showPopover of no popover");
    try expectUnread("<body><p id=p popover><b autofocus></b></p><script>p.showPopover()</script>", "a popover that takes the focus");
    try expectUnread("<body><dialog id=d open></dialog><script>d.showModal()</script>", "showModal where none can open");
    try expectUnread("<body><script>if (1 == '1') document.body.remove()</script>", "number == string");
    try expectUnread("<body><script>while (true) {}</script>", "a script that does not end");
    try expectUnread("<body><script src=other.js></script>", "css/a/other.js");
    try expectUnread("<body><script>for (const name in document.body) {}</script>", "the names in node");
    try expectUnread("<body><script>for (const name in { a: 1, '0': 2 }) {}</script>", "the order of 0");
    try expectUnread("<body><script type=module></script>", "script of type module");
    try expectUnread("<body><p onscroll='a()'></p><script></script>", "onscroll");
    try expectUnread("<body><p onfocus='a()' autofocus></p><script></script>", "onfocus");
    try expectUnread("<body><p id=p></p><script>p.click()</script>", ".click");
    try expectUnread("<body><p id=p>\u{e9}</p><script>p.firstChild.insertData(1, 'x')</script>", "a place in a text");
    try expectUnread("<body><img id=i><script>i.onload = () => i.remove(); i.src = 'none.png'</script>", "onload of css/a/none.png");
    try expectUnread("<html class=reftest-wait><body><script></script>", "nothing ends reftest-wait");
    try expectUnread("<body><script>document.body.innerHTML = '</div>a'</script>", "innerHTML that closes what is around it");
    try expectUnread("<body><script>document.body.innerHTML = '<img onerror=x>'</script>", "innerHTML with onerror");
    try expectUnread("<body><script>const s = document.createElement('script'); document.body.append(s)</script>", "adds a script");
}

test "a value or a function that is not known leaves the script unread" {
    try expectUnread("<body><script>[1].at(0)</script>", ".at");
    try expectUnread("<body><script>const f = document.getElementById; f('a')</script>", "a method without its object");
    try expectUnread("<body><script>throw 1</script>", "an error that nothing catches");
    try expectUnread("<body><script>async function f() { throw 1 } f()</script>", "a promise that fails");
    try expectUnread("<body><script>try { document.body.value = 1 } catch {}</script>", "body.value");
    try expectUnread("<body><script>document.body.append(typeof document.body.offsetTop)</script>", "typeof of a layout");
    try expectUnread("<body><script>'a' in document.body.style</script>", "in style");
    try expectUnread("<body><script>const [a] = 5</script>", "each of number");
    try expectUnread("<body><script>const { a } = null</script>", "the fields of null");
    try expectUnread("<body><script>Array(5)</script>", "a call of arrays");
    try expectUnread("<body><script>const a = []; a.push(a); document.body.append(`${a}`)</script>", "lists that nest too deep");
    try expectUnread("<body><script>Object.keys(document.body)</script>", "the names in node");
    try expectUnread("<body><script>Object.keys({ 1: 2 })</script>", "the order of 1");
    try expectUnread("<body><script>[2, 1].sort((a, b) => a > b)</script>", "an order of boolean");
    try expectUnread("<body><script>[1, 2].indexOf(2, 1)</script>", "index_of from a place");
    try expectUnread("<body><script>const a = []; a[3] = 1</script>", "an assignment to a place of array");
    try expectUnread("<body><script>'\\u00e9a'.indexOf('a')</script>", "a place in a text");
    try expectUnread("<body><script>'\\u00a0a'.trim()</script>", "a place in a text");
    try expectUnread("<body><script>'a'.replace('a', '$1')</script>", "replace with a pattern");
    try expectUnread("<body><script>'a'.replace(/a/, 'b')</script>", "'a'.replace(/a/, 'b')");
    try expectUnread("<body><script>Number('inf')</script>", "the number inf");
    try expectUnread("<body><script>parseInt('ff', 16)</script>", "parseInt of a base");
    try expectUnread("<body><script>(1e21).toFixed(2)</script>", "toFixed of 1000000000000000000000");
    try expectUnread("<body><script>Math.max(1, document.body)</script>", "a number of node");
    try expectUnread("<body><script>Array.isArray(document.body.offsetTop)</script>", "isArray of a layout");
    try expectUnread("<body><script>if (Number.isNaN(document.body.offsetTop)) document.body.remove()</script>", "a condition on a layout");
}
