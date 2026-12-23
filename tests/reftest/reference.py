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
never gets otherwise. `wait <ms>` moves the page's clock on by that much,
as zui's window does. `tests/reftest/main.zig` does the same steps to
zui's window.

Nothing between a page's first step and its snapshot follows the wall
clock, so a loaded machine takes the same picture as an idle one:

- Each event carries the page's clock, `window.zuiClock`, as its time, from
  a base taken once per page, so two clicks are a double click when their
  times are within GTK's double-click time, which is set to zui's.
- The harness goes on from a step only once the page has received every
  event the step sent: WebKit sends a view's mouse events to the page one
  at a time, each once the page has handled the one before, while a call
  of the page's script goes at once, and could overtake them.
- The page pauses each transition and animation at its start in the task
  that started it: the page's listeners of the steps' events, which run
  after the page's own, ask `document.getAnimations()`, which brings the
  style up to date, and pause what they have not seen at the page's clock.
  A `wait` then sets each to the time from its start: a transition a step
  started that far from it, and an animation that runs from the page's
  start at the time of every `wait` so far. An animation that is paused
  stays where it is. So the snapshot shows a transition at a sampled time.
- The caret does not blink: GTK's `gtk-cursor-blink` is off, so a focused
  field shows it as zui's window does at the time of its first frame.

Without this, WebKit reads the wall clock, and pages fail under load.

`ZUI_REFTEST_LAG=<ms>` in the environment makes the harness as slow as a
busy machine on purpose: it sends the release of a click or of a key that
long of the wall clock after the press, and begins each `wait` half that
long after the step before has ended. The pictures stay the same.

The view sits in an offscreen window, but GTK still needs a display. The
script runs only as a client of the isolated compositor of
`tools/compositor/`, and refuses any other display, so that it never
reaches the user's desktop.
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

# zui's window counts a press as the next click of a double click when it
# comes at most 500 ms and 4 pixels from the press before
# (`MultiClick` in src/Pointer.zig). WebKitGTK's `ClickCounter` counts one
# that comes under GTK's time and distance, so each is one more.
DOUBLE_CLICK_TIME = 500 + 1
DOUBLE_CLICK_DISTANCE = 4 + 1

# The longest the page may take to receive a step's events, in ms of the
# wall clock. Only a run that would fail reads it.
RECEIVE_LIMIT = 30000

# What the page runs before its first step: it counts the events of the
# steps that reach it, and pauses at its start each transition and
# animation that a step starts. The listeners count in the capture phase,
# which a page's own handler cannot stop, and pause in the bubble phase,
# after the page's handlers and before the task that dispatched the event
# ends, so that nothing a step started runs on the wall clock.
# `document.getAnimations()` brings the style up to date first.
PAGE_CLOCK = """
window.zuiClock = 0;
window.zuiSeen = {};
window.zuiWant = null;
window.zuiCatch = () => {
  for (const a of document.getAnimations()) {
    if (a.zuiStart !== undefined || a.playState === 'paused') continue;
    a.zuiStart = window.zuiClock;
    a.pause();
    a.currentTime = 0;
  }
};
window.zuiReceived = () => Object.entries(window.zuiWant ?? {}).every(([type, count]) => (window.zuiSeen[type] ?? 0) >= count);
for (const type of ['mousemove', 'mousedown', 'mouseup', 'keydown', 'keyup']) {
  window.zuiSeen[type] = 0;
  window.addEventListener(type, event => {
    if (!event.isTrusted) return;
    window.zuiSeen[type] += 1;
    if (window.zuiReceived()) window.zuiArrived?.();
  }, true);
}
for (const type of ['mousemove', 'mousedown', 'mouseup', 'click', 'dblclick', 'keydown', 'keyup', 'focusin', 'focusout']) {
  window.addEventListener(type, event => { if (event.isTrusted) window.zuiCatch(); });
}
"""

# Waits until the page has received `want`, the count of each type of event
# the steps sent so far, then pauses what the default actions of the last
# one started.
RECEIVE = """
window.zuiWant = want;
if (!window.zuiReceived()) {
  await new Promise((resolve, reject) => {
    const late = setTimeout(() => reject(new Error(`the page received ${JSON.stringify(window.zuiSeen)} of ${JSON.stringify(want)}`)), limit);
    window.zuiArrived = () => { clearTimeout(late); window.zuiArrived = null; resolve(); };
  });
}
window.zuiCatch();
"""

# Moves the page's clock on by `milliseconds` and sets each transition and
# animation it paused to the time from its start.
HOLD = """
window.zuiCatch();
window.zuiClock += milliseconds;
for (const a of document.getAnimations()) {
  if (a.zuiStart === undefined) continue;
  a.currentTime = window.zuiClock - a.zuiStart;
}
"""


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
            "start it with tools/compositor/compositor.sh "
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
    lag = int(os.environ.get("ZUI_REFTEST_LAG") or 0)
    pages = [job for path in sys.argv[3:] for job in jobs_of(path)]
    base_uri = GLib.filename_to_uri(font_dir + "/", None)

    gtk_settings = Gtk.Settings.get_default()
    gtk_settings.set_property("gtk-double-click-time", DOUBLE_CLICK_TIME)
    gtk_settings.set_property("gtk-double-click-distance", DOUBLE_CLICK_DISTANCE)
    gtk_settings.set_property("gtk-cursor-blink", False)

    window = None
    view = None
    failures = []
    # `clock` is the page's clock in ms, which only a `wait` moves, `base`
    # the time of the page's first event, and `sent` the count of each type
    # of DOM event that the steps so far make the page receive.
    state = {"index": -1, "steps": [], "size": None, "clock": 0, "base": 0, "sent": {}}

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

    def send(kind, device, fill, received, delay=0):
        """Sends the view an event of `kind` that `fill` fills in now, after
        `delay` ms of the wall clock, and counts the DOM events it makes the
        page receive."""
        event = Gdk.Event.new(kind)
        fill(event)
        event.set_device(device)
        for name in received:
            state["sent"][name] = state["sent"].get(name, 0) + 1
        later(delay, lambda: view.event(event))

    def later(delay, then):
        """Calls `then` after `delay` ms of the wall clock, or at once."""
        if not delay:
            then()
            return

        def once():
            then()
            return GLib.SOURCE_REMOVE
        GLib.timeout_add(delay, once)

    def now():
        """The time of an event on the page's clock, in ms from the base,
        which GDK never takes for its own `Gdk.CURRENT_TIME`, 0."""
        return state["base"] + int(state["clock"])

    def move(x, y):
        def fill(event):
            event.motion.window = view.get_window()
            event.motion.x, event.motion.y = x, y
            event.motion.x_root, event.motion.y_root = x, y
            event.motion.time = now()
        send(Gdk.EventType.MOTION_NOTIFY, devices()[0], fill, ["mousemove"])

    def button(kind, x, y, received, delay=0):
        def fill(event):
            event.button.window = view.get_window()
            event.button.x, event.button.y = x, y
            event.button.button = 1
            event.button.time = now()
        send(kind, devices()[0], fill, received, delay)

    def press(x, y):
        move(x, y)
        button(Gdk.EventType.BUTTON_PRESS, x, y, ["mousedown"])

    def click(x, y):
        press(x, y)
        button(Gdk.EventType.BUTTON_RELEASE, x, y, ["mouseup"], lag)

    def tab():
        keyboard = devices()[1]
        focus = Gdk.Event.new(Gdk.EventType.FOCUS_CHANGE)
        focus.focus_change.window = window.get_window()
        focus.focus_change.in_ = 1
        focus.set_device(keyboard)
        window.set_focus(view)
        window.event(focus)
        found, keys = Gdk.Keymap.get_for_display(Gdk.Display.get_default()).get_entries_for_keyval(Gdk.KEY_Tab)
        for kind, received, delay in ((Gdk.EventType.KEY_PRESS, ["keydown"], 0), (Gdk.EventType.KEY_RELEASE, ["keyup"], lag)):
            def fill(event):
                event.key.window = view.get_window()
                event.key.keyval = Gdk.KEY_Tab
                event.key.time = now()
                if found and keys:
                    event.key.hardware_keycode = keys[0].keycode
            send(kind, keyboard, fill, received, delay)

    def run_in_page(source, arguments, then):
        """Runs `source` in the page as the body of an async function of
        `arguments`, and calls `then` once it ends."""
        def on_done(_view, result, _data):
            try:
                view.call_async_javascript_function_finish(result)
            except GLib.Error as err:
                failures.append(f"{pages[state['index']][0]}: {err.message}")
            then()
        view.call_async_javascript_function(
            source, -1, GLib.Variant("a{sv}", arguments) if arguments else None,
            None, None, None, on_done, None)

    def act(steps, done):
        """Does `steps` in order, each once the page has received what the
        one before sent, and calls `done` after the last. A `wait` runs in
        the page, and the steps after it go on once it is held."""
        if not steps:
            done()
            return
        words = steps[0].split()
        rest = steps[1:]
        if words[0] == "wait":
            state["clock"] += float(words[1])
            later(lag // 2, lambda: run_in_page(HOLD, {"milliseconds": GLib.Variant("d", float(words[1]))}, lambda: act(rest, done)))
            return
        if words[0] == "tab":
            tab()
        elif words[0] == "move":
            move(float(words[1]), float(words[2]))
        elif words[0] == "press":
            press(float(words[1]), float(words[2]))
        elif words[0] == "click":
            click(float(words[1]), float(words[2]))
        else:
            failures.append(f"{pages[state['index']][0]}: no input step is named {words[0]}")
        want = {name: GLib.Variant("i", count) for name, count in state["sent"].items()}
        run_in_page(RECEIVE, {"want": GLib.Variant("a{sv}", want), "limit": GLib.Variant("i", RECEIVE_LIMIT)}, lambda: act(rest, done))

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
        state["clock"] = 0
        state["sent"] = {}
        view.load_html(page_fonts(path, text), base_uri)

    def on_load_changed(_view, event):
        if event != WebKit2.LoadEvent.FINISHED:
            return
        # Load every face the page declares, whether or not its text uses
        # it, then wait two frames, so the snapshot shows text in Inter and
        # not in a fallback. GTK's color scheme may reach the page only after
        # that, and WebKit then forgets the faces it loaded, so load them
        # again until the page has both.
        is_dark = pages[state["index"]][4]
        view.call_async_javascript_function(
            "for (let round = 0; round < 100; round++) {"
            "  await Promise.all([...document.fonts].map(face => face.load()));"
            "  await document.fonts.ready;"
            "  await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));"
            "  if (matchMedia('(prefers-color-scheme: dark)').matches == isDark && document.fonts.check('16px Inter')) return true;"
            "}"
            "return false;",
            -1, GLib.Variant("a{sv}", {"isDark": GLib.Variant("i", is_dark)}), None, None, None, on_fonts_ready, None)

    def on_fonts_ready(_view, result, _data):
        path = pages[state["index"]][0]
        try:
            has_inter = view.call_async_javascript_function_finish(result).to_boolean()
        except GLib.Error as err:
            has_inter = False
            print(f"reference.py: {path}: {err.message}", file=sys.stderr)
        if not has_inter:
            failures.append(f"{path}: Inter or the color scheme did not load")
        if not state["steps"]:
            view.get_snapshot(WebKit2.SnapshotRegion.VISIBLE, WebKit2.SnapshotOptions.INCLUDE_SELECTION_HIGHLIGHTING, None, on_snapshot, None)
            return
        # The page's clock, then its input, then two frames for its styles
        # to show, in which nothing the input started moves. The times of
        # the page's events count from the monotonic clock, which GDK's
        # times of a real event count from too, at this moment, so that the
        # DOM's timestamps of the events stay near the page's own.
        state["base"] = max(1, (GLib.get_monotonic_time() // 1000) & 0x7FFFFFFF)
        run_in_page(PAGE_CLOCK, None, lambda: act(state["steps"], lambda: view.call_async_javascript_function(
            "window.zuiCatch();"
            "await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));",
            -1, None, None, None, None, on_input_done, None)))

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
