"""Renders each reference test's page with WebKitGTK and saves a PNG.

usage: reference.py <out-dir> <font-dir> <test.html>...

Each page is loaded in a WebKit view of 400 by 300 pixels at scale 1, with
`<font-dir>` as its base, so that `url("InterVariable.ttf")` in its
`@font-face` finds the typeface zui draws with. A `url()` of a font file
that the page's own directory holds is given as that file's URI, so that a
page of fonts reads the same files its test hands zui. Once the page and its fonts
have loaded, the view's visible region goes to `<out-dir>/<name>.png`, where
`<name>` is the directory that holds the page, with the page's selection
drawn, which a snapshot leaves out unless asked.

A page whose `<meta name="sizes" content="360x300 560x300 800x300">` lists
sizes is rendered once at each, in a view of that size, to
`<out-dir>/<name>@<width>x<height>.png`, so that its media and container
queries are seen on both sides of their breakpoints. A page whose
`<meta name="prefers" content="dark">` asks for a dark color scheme is
rendered with GTK's `gtk-application-prefer-dark-theme` set, which is what
WebKitGTK's `prefers-color-scheme` reads, and one whose preferences hold
`reduce` with GTK's `gtk-enable-animations` unset, which is what its
`prefers-reduced-motion` reads.

Every view has WebKit's SpringTimingFunction feature on, so that a page's
`spring()` timing function, which zui reads too, has a reference.

A page whose `<meta name="input" content="...">` holds steps, split by
`;`, has them done before the snapshot: `move <x> <y>` sends the view a
pointer motion, `press <x> <y>` a motion and a press of the left button,
`click <x> <y>` a motion, a press and a release, and `tab` a press of Tab,
after an event that gives the window the focus, which an offscreen window
never gets otherwise. `wait <ms>` moves the page's clock on by that much
and holds every transition and animation that runs at that time on it,
as zui's window does: a transition the steps started since the last
`wait` that far from its start, one that a `wait` held already that much
further, and an animation that runs from the page's start at the time
of every `wait` so far. An animation that is paused stays where it is.
So the snapshot shows a transition at a sampled time.
`tests/reftest/main.zig` does the same steps to zui's window.

The view sits in an offscreen window, but GTK still needs a display. The
script runs only as a client of the isolated compositor of the `verify-zui`
skill, and refuses any other display, so that it never reaches the owner's
desktop.
"""

import os
import pathlib
import re
import sys

WIDTH = 400
HEIGHT = 300
INPUT = re.compile(r'<meta name="input" content="([^"]*)">')
SIZES = re.compile(r'<meta name="sizes" content="([^"]*)">')
PREFERS = re.compile(r'<meta name="prefers" content="([^"]*)">')
PAGE_FONT = re.compile(r'url\("([^"/:]+\.(?:ttf|otf))"\)')


def page_fonts(path, text):
    """The page's text with each `url()` of a font file in its own
    directory given as that file's URI."""
    directory = os.path.dirname(os.path.abspath(path))

    def uri(found):
        file = os.path.join(directory, found.group(1))
        if not os.path.isfile(file):
            return found.group(0)
        return f'url("{pathlib.Path(file).as_uri()}")'

    return PAGE_FONT.sub(uri, text)


def jobs_of(path):
    """The renderings a page asks for: its file, the size of each, the name
    of its picture, and whether it asks for a dark color scheme and for
    less motion."""
    with open(path, encoding="utf-8") as page:
        text = page.read()
    name = os.path.basename(os.path.dirname(os.path.abspath(path)))
    found = PREFERS.search(text)
    preferences = found.group(1).split() if found else []
    is_dark = "dark" in preferences
    is_reduced = "reduce" in preferences
    found = SIZES.search(text)
    if not found:
        return [(path, WIDTH, HEIGHT, name, is_dark, is_reduced)]
    jobs = []
    for size in found.group(1).split():
        width, height = (int(part) for part in size.split("x"))
        jobs.append((path, width, height, f"{name}@{width}x{height}", is_dark, is_reduced))
    return jobs


def refuse_foreign_display():
    """Exits unless the display is the one compositor.sh made for us."""
    runtime = os.environ.get("XDG_RUNTIME_DIR", "")
    socket = os.path.join(runtime, os.environ.get("WAYLAND_DISPLAY", "") or "-")
    isolated = os.path.basename(runtime.rstrip("/")).startswith("zui-verify.")
    if not isolated or not os.path.exists(socket):
        sys.exit(
            "reference.py: refusing to run outside the isolated compositor; "
            "start it with .claude/skills/verify-zui/scripts/compositor.sh "
            "or run `zig build reftest`"
        )


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__.strip().splitlines()[2])
    refuse_foreign_display()
    # cage serves an X display through Xwayland too. GTK takes the Wayland
    # socket checked above and nothing else.
    os.environ.pop("DISPLAY", None)
    os.environ["GDK_BACKEND"] = "wayland"
    os.environ["NO_AT_BRIDGE"] = "1"

    import gi

    gi.require_version("Gtk", "3.0")
    gi.require_version("Gdk", "3.0")
    gi.require_version("WebKit2", "4.1")
    from gi.repository import GLib, Gdk, Gtk, WebKit2

    out_dir, font_dir = sys.argv[1], os.path.abspath(sys.argv[2])
    pages = [job for path in sys.argv[3:] for job in jobs_of(path)]
    base_uri = GLib.filename_to_uri(font_dir + "/", None)

    window = None
    view = None
    failures = []
    state = {"index": -1, "steps": [], "size": None}

    def open_view(width, height):
        """Makes a window and a view of the size, unless the last were of
        it. An offscreen window grows to a new size but does not shrink."""
        nonlocal window, view
        if state["size"] == (width, height):
            return
        if window is not None:
            window.destroy()
        window = Gtk.OffscreenWindow()
        window.set_default_size(width, height)
        view = WebKit2.WebView()
        view.set_size_request(width, height)
        settings = view.get_settings()
        settings.set_allow_file_access_from_file_urls(True)
        settings.set_enable_javascript(True)
        features = WebKit2.Settings.get_all_features()
        for i in range(features.get_length()):
            if features.get(i).get_identifier() == "SpringTimingFunction":
                settings.set_feature_enabled(features.get(i), True)
        window.add(view)
        window.show_all()
        view.connect("load-changed", on_load_changed)
        state["size"] = (width, height)

    def devices():
        seat = Gdk.Display.get_default().get_default_seat()
        return seat.get_pointer(), seat.get_keyboard()

    def send(kind, device, fill):
        event = Gdk.Event.new(kind)
        fill(event)
        event.set_device(device)
        view.event(event)

    def move(x, y):
        def fill(event):
            event.motion.window = view.get_window()
            event.motion.x, event.motion.y = x, y
            event.motion.x_root, event.motion.y_root = x, y
            event.motion.time = Gdk.CURRENT_TIME
        send(Gdk.EventType.MOTION_NOTIFY, devices()[0], fill)

    def button(kind, x, y):
        def fill(event):
            event.button.window = view.get_window()
            event.button.x, event.button.y = x, y
            event.button.button = 1
            event.button.time = Gdk.CURRENT_TIME
        send(kind, devices()[0], fill)

    def press(x, y):
        move(x, y)
        button(Gdk.EventType.BUTTON_PRESS, x, y)

    def click(x, y):
        press(x, y)
        button(Gdk.EventType.BUTTON_RELEASE, x, y)

    def tab():
        keyboard = devices()[1]
        focus = Gdk.Event.new(Gdk.EventType.FOCUS_CHANGE)
        focus.focus_change.window = window.get_window()
        focus.focus_change.in_ = 1
        focus.set_device(keyboard)
        window.set_focus(view)
        window.event(focus)
        found, keys = Gdk.Keymap.get_for_display(Gdk.Display.get_default()).get_entries_for_keyval(Gdk.KEY_Tab)
        for kind in (Gdk.EventType.KEY_PRESS, Gdk.EventType.KEY_RELEASE):
            def fill(event):
                event.key.window = view.get_window()
                event.key.keyval = Gdk.KEY_Tab
                event.key.time = Gdk.CURRENT_TIME
                if found and keys:
                    event.key.hardware_keycode = keys[0].keycode
            send(kind, keyboard, fill)

    def act(steps, done):
        """Does `steps` in order, and calls `done` after the last. A `wait`
        runs in the page, and the steps after it go on once it is held."""
        for at, step in enumerate(steps):
            words = step.split()
            if words[0] == "tab":
                tab()
            elif words[0] == "move":
                move(float(words[1]), float(words[2]))
            elif words[0] == "press":
                press(float(words[1]), float(words[2]))
            elif words[0] == "click":
                click(float(words[1]), float(words[2]))
            elif words[0] == "wait":
                rest = steps[at + 1:]
                hold(float(words[1]), lambda: act(rest, done))
                return
            else:
                failures.append(f"{pages[state['index']][0]}: no input step is named {words[0]}")
        done()

    def hold(milliseconds, then):
        """Lets two frames pass for the steps before to start what they
        start, then moves the page's clock on by `milliseconds` and holds
        each transition and animation that runs where that clock has it."""
        def on_held(_view, result, _data):
            try:
                view.call_async_javascript_function_finish(result)
            except GLib.Error as err:
                failures.append(f"{pages[state['index']][0]}: {err.message}")
            then()
        view.call_async_javascript_function(
            "await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));"
            "window.zuiClock = (window.zuiClock ?? 0) + milliseconds;"
            "for (const a of document.getAnimations()) {"
            "  if (a.zuiHeld === undefined) {"
            "    if (a.playState === 'paused') continue;"
            "    a.zuiHeld = a instanceof CSSTransition ? milliseconds : window.zuiClock;"
            "  } else {"
            "    a.zuiHeld += milliseconds;"
            "  }"
            "  a.pause();"
            "  a.currentTime = a.zuiHeld;"
            "}",
            -1, GLib.Variant("a{sv}", {"milliseconds": GLib.Variant("d", milliseconds)}),
            None, None, None, on_held, None)

    def next_page():
        state["index"] += 1
        if state["index"] == len(pages):
            Gtk.main_quit()
            return
        path, width, height, _name, is_dark, is_reduced = pages[state["index"]]
        Gtk.Settings.get_default().set_property("gtk-application-prefer-dark-theme", is_dark)
        Gtk.Settings.get_default().set_property("gtk-enable-animations", not is_reduced)
        open_view(width, height)
        with open(path, encoding="utf-8") as page:
            text = page.read()
        found = INPUT.search(text)
        state["steps"] = [step.strip() for step in found.group(1).split(";") if step.strip()] if found else []
        view.load_html(page_fonts(path, text), base_uri)

    def on_load_changed(_view, event):
        if event != WebKit2.LoadEvent.FINISHED:
            return
        # Load every face the page declares, whether or not its text uses
        # it, then wait two frames, so the snapshot shows text in Inter and
        # not in a fallback.
        view.call_async_javascript_function(
            "await Promise.all([...document.fonts].map(face => face.load()));"
            "await document.fonts.ready;"
            "await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));"
            "return document.fonts.check('16px Inter');",
            -1, None, None, None, None, on_fonts_ready, None)

    def on_fonts_ready(_view, result, _data):
        path = pages[state["index"]][0]
        try:
            has_inter = view.call_async_javascript_function_finish(result).to_boolean()
        except GLib.Error as err:
            has_inter = False
            print(f"reference.py: {path}: {err.message}", file=sys.stderr)
        if not has_inter:
            failures.append(f"{path}: Inter did not load")
        if not state["steps"]:
            view.get_snapshot(WebKit2.SnapshotRegion.VISIBLE, WebKit2.SnapshotOptions.INCLUDE_SELECTION_HIGHLIGHTING, None, on_snapshot, None)
            return
        # The page's input, then two frames for its styles to show.
        act(state["steps"], lambda: view.call_async_javascript_function(
            "await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));",
            -1, None, None, None, None, on_input_done, None))

    def on_input_done(_view, result, _data):
        try:
            view.call_async_javascript_function_finish(result)
        except GLib.Error as err:
            failures.append(f"{pages[state['index']][0]}: {err.message}")
        view.get_snapshot(WebKit2.SnapshotRegion.VISIBLE, WebKit2.SnapshotOptions.INCLUDE_SELECTION_HIGHLIGHTING, None, on_snapshot, None)

    def on_snapshot(_view, result, _data):
        path, width, height, name, _is_dark, _is_reduced = pages[state["index"]]
        surface = view.get_snapshot_finish(result)
        size = (surface.get_width(), surface.get_height())
        if size != (width, height):
            failures.append(f"{path}: the snapshot is {size[0]}x{size[1]}, not {width}x{height}")
        surface.write_to_png(os.path.join(out_dir, name + ".png"))
        next_page()

    os.makedirs(out_dir, exist_ok=True)
    GLib.idle_add(next_page)
    Gtk.main()
    for failure in failures:
        print("reference.py: " + failure, file=sys.stderr)
    with open(os.path.join(out_dir, "status"), "w", encoding="utf-8") as status:
        status.write("failed\n" if failures else "ok\n")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
