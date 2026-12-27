#!/usr/bin/env python3
"""usage: inject.py <state-dir> move    X Y
       inject.py <state-dir> click   X Y [left|middle|right]
       inject.py <state-dir> drag    X1 Y1 X2 Y2
       inject.py <state-dir> press   X Y [left|middle|right]
       inject.py <state-dir> lift    X Y [left|middle|right]
       inject.py <state-dir> scroll  X Y DX DY [wheel|fingers|flick]
       inject.py <state-dir> key     NAME [SECONDS]
       inject.py <state-dir> hold    NAME
       inject.py <state-dir> release NAME
       inject.py <state-dir> type    TEXT|-
       inject.py <state-dir> caps_lock
       inject.py <state-dir> layout  us|de
       inject.py <state-dir> seat

Sends pointer and keyboard input to the window of one compositor.sh session.

move    puts the pointer at X Y, in the pixels of the session's output, which
        are the pixels of its screenshots.
click   moves there, then presses and releases a button, left by default.
drag    presses the left button at X1 Y1, moves to X2 Y2 in steps, and
        releases there.
press   moves to X Y, presses a button, left by default, and leaves it
        down. Every later move drags with it, until lift: a client that
        starts a drag of its own when the button goes down has time to,
        as it has with a person's hand.
lift    moves to X Y and releases a button that press holds.
scroll  moves to X Y, then turns the wheel DY clicks down and DX clicks to
        the right. A negative count turns it up or to the left. It sends one
        click to a frame, as a wheel does, and a click is 15 on
        wl_pointer.axis. With `wheel` after the counts it does the same.
        With `fingers`, two fingers on a touchpad scroll by DX and DY
        pixels instead, in eight moves 10 ms apart, rest for 300 ms and
        lift: the window hears wl_pointer.axis_source of a finger with
        each move and wl_pointer.axis_stop at the end. With `flick` they
        lift while they still move, so a window that coasts goes on at
        the speed of DX and DY pixels in 80 ms.
key     presses and releases one key: a character of the US layout, or enter,
        escape, tab, backspace, delete, insert, space, left, right, up, down,
        home, end, page_up, page_down, f1 to f12. Modifiers go in front, as in
        ctrl+shift+p. They are ctrl, shift, alt and super, and one of them
        alone is a key too. With SECONDS it keeps the key down that long
        before it releases it, which is how a key repeats.
hold    presses the key and the modifiers in front of it and leaves them
        down. Every later command runs with them held: a click is a
        ctrl+click after `hold ctrl`.
release releases a key that hold pressed, and the modifiers named with it.
type    types TEXT on a US layout. A newline presses enter and a tab presses
        tab. It refuses text with a character the layout lacks, before it
        sends anything. Given -, it reads the text from standard input, so
        that a secret stays off the command line and out of the transcripts
        of capture.sh: `printf %s "$KEY" | inject.py "$STATE" type -`. A
        newline at its end presses enter too, which printf %s leaves out.
        It names no character of text read so, only how many the layout
        lacks. To type a lone -, pipe it in the same way.
caps_lock
        presses and releases Caps Lock, which turns the lock on when it is
        off and off when it is on.
layout  switches the keyboard to the US layout or to the German one, which
        the keymap holds as its second group. It sends the group with the
        modifiers, as a desktop does that switches layouts. A key then types
        what the layout has at its place: `key [` types ü on the German
        layout. type and the names of key stay those of the US layout.
seat    puts a pointer and a keyboard on the seat and keeps them until the
        compositor ends. compositor.sh start runs it. It does what the other
        commands ask, so the window sees one pointer and one keyboard for the
        whole session, the pointer stays where a command left it, and a held
        key stays held.

Every other command hands its work to the seat process of the session in
<state-dir> and to no other, waits until the compositor has processed the
input, and exits 0. It exits 1 with the message on a protocol error or when
no seat process answers, and 2 on a bad command line.
The client has still to react: run compositor.sh settle before looking.
"""

import json
import os
import select
import socket
import struct
import sys
import time

# Linux evdev codes, which wl_keyboard and the virtual keyboard both use.
# Each row is the code of its first key, the characters its keys type, and
# the characters they type with shift.
ROWS = (
    (2, "1234567890-=", "!@#$%^&*()_+"),
    (16, "qwertyuiop[]", "QWERTYUIOP{}"),
    (30, "asdfghjkl;'`", 'ASDFGHJKL:"~'),
    (43, "\\zxcvbnm,./", "|ZXCVBNM<>?"),
)
SPACE = 57
# The name on the command line, the evdev code, and the xkb symbol.
NAMED = (
    ("escape", 1, "Escape"),
    ("backspace", 14, "BackSpace"),
    ("enter", 28, "Return"),
    ("f1", 59, "F1"),
    ("f2", 60, "F2"),
    ("f3", 61, "F3"),
    ("f4", 62, "F4"),
    ("f5", 63, "F5"),
    ("f6", 64, "F6"),
    ("f7", 65, "F7"),
    ("f8", 66, "F8"),
    ("f9", 67, "F9"),
    ("f10", 68, "F10"),
    ("f11", 87, "F11"),
    ("f12", 88, "F12"),
    ("home", 102, "Home"),
    ("up", 103, "Up"),
    ("page_up", 104, "Prior"),
    ("left", 105, "Left"),
    ("right", 106, "Right"),
    ("end", 107, "End"),
    ("down", 108, "Down"),
    ("page_down", 109, "Next"),
    ("insert", 110, "Insert"),
    ("delete", 111, "Delete"),
)
TAB = 15
# The name on the command line, the evdev code, the xkb symbol, the xkb
# modifier, and the bit of that modifier in wl_keyboard.modifiers.
MODIFIERS = (
    ("shift", 42, "Shift_L", "Shift", 1 << 0),
    ("ctrl", 29, "Control_L", "Control", 1 << 2),
    ("alt", 56, "Alt_L", "Mod1", 1 << 3),
    ("super", 125, "Super_L", "Mod4", 1 << 6),
)
SHIFT = (MODIFIERS[0][1], MODIFIERS[0][4])
CAPS_LOCK = 58
# The bit of Lock in wl_keyboard.modifiers.
LOCK = 1 << 1
# The second group of the keymap: the characters each row's keys type on
# the German layout, with and without shift, in the order of ROWS.
GERMAN = (
    ("1234567890ß´", '!"§$%&/()=?`'),
    ("qwertzuiopü+", "QWERTZUIOPÜ*"),
    ("asdfghjklöä^", "ASDFGHJKLÖÄ°"),
    ("#yxcvbnm,.-", "'YXCVBNM;:_"),
)
# The groups of the keymap by the name `layout` takes.
GROUPS = {"us": 0, "de": 1}
SYMBOLS = {
    " ": "space", "!": "exclam", '"': "quotedbl", "#": "numbersign",
    "$": "dollar", "%": "percent", "&": "ampersand", "'": "apostrophe",
    "(": "parenleft", ")": "parenright", "*": "asterisk", "+": "plus",
    ",": "comma", "-": "minus", ".": "period", "/": "slash", ":": "colon",
    ";": "semicolon", "<": "less", "=": "equal", ">": "greater",
    "?": "question", "@": "at", "[": "bracketleft", "\\": "backslash",
    "]": "bracketright", "^": "asciicircum", "_": "underscore",
    "`": "grave", "{": "braceleft", "|": "bar", "}": "braceright",
    "~": "asciitilde", "ß": "ssharp", "´": "acute", "§": "section",
    "ü": "udiaeresis", "Ü": "Udiaeresis", "ö": "odiaeresis",
    "Ö": "Odiaeresis", "ä": "adiaeresis", "Ä": "Adiaeresis", "°": "degree",
}  # fmt: skip

# What each character needs: its evdev code and whether shift is held.
CHARACTERS = {" ": (SPACE, False), "\n": (28, False), "\t": (TAB, False)}
for first, plain, shifted in ROWS:
    for offset, (low, high) in enumerate(zip(plain, shifted)):
        CHARACTERS[low] = (first + offset, False)
        CHARACTERS[high] = (first + offset, True)
KEYS = {name: code for name, code, _ in NAMED} | {"tab": TAB, "space": SPACE}

BUTTONS = {"left": 0x110, "right": 0x111, "middle": 0x112}
DRAG_STEPS = 8
# What wl_pointer.axis reports for one click of a wheel.
WHEEL_STEP = 15
# How many moves fingers make of one scroll, the seconds between two, and
# the seconds they rest before they lift when they do not flick.
PAN_MOVES = 8
PAN_INTERVAL = 0.01
PAN_REST = 0.3
# How long the seat process waits for a command on a connection it accepted.
REQUEST_TIMEOUT = 2


def keymap_text():
    """The US layout and the German one as an xkb keymap of two groups,
    built from the tables above.

    Key <Kn> is evdev code n, and an xkb keycode is the evdev code plus 8.
    """

    def symbol(character):
        return SYMBOLS.get(character, character)

    def kind(character):
        return "ALPHABETIC" if character.isalpha() else "TWO_LEVEL"

    codes = sorted(
        {code for code, _ in CHARACTERS.values()}
        | set(KEYS.values())
        | {code for _, code, _, _, _ in MODIFIERS}
        | {CAPS_LOCK}
    )
    keys = []
    for (first, plain, shifted), (german, german_shifted) in zip(ROWS, GERMAN):
        for offset, (low, high, de_low, de_high) in enumerate(zip(plain, shifted, german, german_shifted)):
            keys.append(
                f'key <K{first + offset}> {{ type[Group1] = "{kind(low)}", '
                f'type[Group2] = "{kind(de_low)}", '
                f"symbols[Group1] = [ {symbol(low)}, {symbol(high)} ], "
                f"symbols[Group2] = [ {symbol(de_low)}, {symbol(de_high)} ] }};"
            )
    keys.append(f"key <K{SPACE}> {{ [ space ] }};")
    keys.append(
        f'key <K{TAB}> {{ type = "TWO_LEVEL", '
        "symbols[Group1] = [ Tab, ISO_Left_Tab ] };"
    )
    keys += [f"key <K{code}> {{ [ {name} ] }};" for _, code, name in NAMED]
    for _, code, name, modifier, _ in MODIFIERS:
        keys.append(f"key <K{code}> {{ [ {name} ] }};")
        keys.append(f"modifier_map {modifier} {{ <K{code}> }};")
    keys.append(f"key <K{CAPS_LOCK}> {{ [ Caps_Lock ] }};")
    keys.append(f"modifier_map Lock {{ <K{CAPS_LOCK}> }};")
    return "\n".join(
        [
            "xkb_keymap {",
            'xkb_keycodes "evdev" {',
            "minimum = 8;",
            "maximum = 255;",
            *[f"<K{code}> = {code + 8};" for code in codes],
            "};",
            'xkb_types "us" {',
            'type "ONE_LEVEL" {',
            "modifiers = none;",
            'level_name[Level1] = "Any";',
            "};",
            'type "TWO_LEVEL" {',
            "modifiers = Shift;",
            "map[Shift] = Level2;",
            'level_name[Level1] = "Base";',
            'level_name[Level2] = "Shift";',
            "};",
            'type "ALPHABETIC" {',
            "modifiers = Shift+Lock;",
            "map[Shift] = Level2;",
            "map[Lock] = Level2;",
            'level_name[Level1] = "Base";',
            'level_name[Level2] = "Caps";',
            "};",
            "};",
            'xkb_compatibility "us" {',
            "interpret Caps_Lock {",
            "action = LockMods(modifiers=Lock);",
            "};",
            "interpret Any+AnyOf(all) {",
            "repeat = False;",
            "action = SetMods(modifiers=modMapMods,clearLocks);",
            "};",
            "};",
            'xkb_symbols "us" {',
            'name[Group1] = "English (US)";',
            'name[Group2] = "German";',
            *keys,
            "};",
            "};",
            "",
        ]
    )


class ProtocolError(Exception):
    pass


class Closed(ProtocolError):
    pass


def string(text):
    data = text.encode() + b"\0"
    return struct.pack("=I", len(data)) + data + b"\0" * (-len(data) % 4)


class Connection:
    """A Wayland client that knows the few messages this script needs."""

    def __init__(self, path):
        self.socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.socket.connect(path)
        self.received = b""
        self.last_id = 1
        self.last_time = 0
        self.handlers = {1: self.on_display}
        self.globals = {}
        self.registry = self.new_id()
        self.handlers[self.registry] = self.on_registry
        self.request(1, 1, struct.pack("=I", self.registry))
        self.round_trip()

    def new_id(self):
        self.last_id += 1
        return self.last_id

    def request(self, target, opcode, arguments=b"", fds=()):
        size = 8 + len(arguments)
        message = struct.pack("=II", target, (size << 16) | opcode) + arguments
        if fds:
            socket.send_fds(self.socket, [message], fds)
        else:
            self.socket.sendall(message)

    def on_display(self, opcode, arguments):
        if opcode == 0:
            target, code, length = struct.unpack_from("=III", arguments)
            message = arguments[12 : 12 + length - 1].decode(errors="replace")
            raise ProtocolError(f"error {code} on object {target}: {message}")

    def on_registry(self, opcode, arguments):
        if opcode == 0:
            name, length = struct.unpack_from("=II", arguments)
            interface = arguments[8 : 8 + length - 1].decode()
            (version,) = struct.unpack_from("=I", arguments, 8 + length + (-length % 4))
            self.globals[interface] = (name, version)

    def bind(self, interface, version):
        if interface not in self.globals:
            raise ProtocolError(f"the compositor does not offer {interface}")
        name, offered = self.globals[interface]
        bound = self.new_id()
        self.request(
            self.registry,
            0,
            struct.pack("=I", name)
            + string(interface)
            + struct.pack("=II", min(version, offered), bound),
        )
        return bound

    def round_trip(self):
        """Returns once the compositor has handled every request so far."""
        callback = self.new_id()
        done = []
        self.handlers[callback] = lambda opcode, arguments: done.append(opcode)
        self.request(1, 0, struct.pack("=I", callback))
        while not done:
            self.dispatch()
        del self.handlers[callback]

    def dispatch(self):
        """Handles one event, and waits for it if none has come."""
        while not self.handle_one():
            self.receive()

    def drain(self):
        """Handles what the socket holds. Call it when the socket is readable."""
        self.receive()
        while self.handle_one():
            pass

    def receive(self):
        data = self.socket.recv(65536)
        if not data:
            raise Closed("the compositor closed the connection")
        self.received += data

    def handle_one(self):
        """Handles the first event received, if the whole of it is here."""
        if len(self.received) < 8:
            return False
        target, word = struct.unpack_from("=II", self.received)
        size = word >> 16
        if len(self.received) < size:
            return False
        arguments = self.received[8:size]
        self.received = self.received[size:]
        handler = self.handlers.get(target)
        if handler:
            handler(word & 0xFFFF, arguments)
        return True

    def time(self):
        """Milliseconds for an input event, later than the event before."""
        now = time.monotonic_ns() // 1_000_000
        self.last_time = max(now, self.last_time + 1)
        return self.last_time & 0xFFFFFFFF


class Seat:
    """The session's seat and output, and the devices this script adds."""

    def __init__(self, connection):
        self.connection = connection
        self.size = (1280, 720)
        self.seat = connection.bind("wl_seat", 1)
        output = connection.bind("wl_output", 1)
        connection.handlers[output] = self.on_output
        self.pointers = connection.bind("zwlr_virtual_pointer_manager_v1", 1)
        self.keyboards = connection.bind("zwp_virtual_keyboard_manager_v1", 1)
        connection.round_trip()

    def on_output(self, opcode, arguments):
        if opcode == 1:
            flags, width, height, _ = struct.unpack("=Iiii", arguments)
            if flags & 1:
                self.size = (width, height)

    def pointer(self):
        pointer = self.connection.new_id()
        self.connection.request(self.pointers, 0, struct.pack("=II", self.seat, pointer))
        return Pointer(self, pointer)

    def keyboard(self):
        keyboard = self.connection.new_id()
        self.connection.request(self.keyboards, 0, struct.pack("=II", self.seat, keyboard))
        text = keymap_text().encode() + b"\0"
        fd = os.memfd_create("keymap")
        try:
            os.write(fd, text)
            # Format 1 is xkb_v1, the only one the protocol defines.
            self.connection.request(keyboard, 0, struct.pack("=II", 1, len(text)), [fd])
        finally:
            os.close(fd)
        return Keyboard(self.connection, keyboard)


class Pointer:
    def __init__(self, seat, pointer):
        self.connection = seat.connection
        self.pointer = pointer
        # Its output's size is read at each move, since it may change.
        self.seat = seat
        # The buttons that press holds down.
        self.held = set()

    def move(self, x, y):
        self.connection.request(
            self.pointer,
            1,
            struct.pack("=IIIII", self.connection.time(), x, y, *self.seat.size),
        )
        self.connection.request(self.pointer, 4)

    def button(self, button, pressed):
        self.connection.request(
            self.pointer,
            2,
            struct.pack("=III", self.connection.time(), button, int(pressed)),
        )
        self.connection.request(self.pointer, 4)

    def scroll(self, dx, dy):
        """Turns the wheel, one click on each axis to a frame."""
        while dx or dy:
            now = self.connection.time()
            # Axis 0 is vertical and axis 1 is horizontal.
            for axis, clicks in ((0, dy), (1, dx)):
                if clicks:
                    step = 1 if clicks > 0 else -1
                    # The value is a wl_fixed, which counts in 256ths.
                    self.connection.request(
                        self.pointer,
                        7,
                        struct.pack("=IIii", now, axis, step * WHEEL_STEP * 256, step),
                    )
                    # Source 0 is a wheel. The compositor puts it on the
                    # axis of the request before.
                    self.connection.request(self.pointer, 5, struct.pack("=I", 0))
            dx -= (dx > 0) - (dx < 0)
            dy -= (dy > 0) - (dy < 0)
            self.connection.request(self.pointer, 4)

    def pan(self, dx, dy, rests):
        """Two fingers scroll by dx and dy pixels in PAN_MOVES moves and
        lift, after a rest or while they move."""
        for move in range(PAN_MOVES):
            now = self.connection.time()
            for axis, pixels in ((0, dy), (1, dx)):
                # In 256ths, as a wl_fixed counts, so that the moves add up
                # to the whole distance.
                value = pixels * 256 * (move + 1) // PAN_MOVES - pixels * 256 * move // PAN_MOVES
                if value:
                    self.connection.request(self.pointer, 3, struct.pack("=IIi", now, axis, value))
                    # Source 1 is a finger.
                    self.connection.request(self.pointer, 5, struct.pack("=I", 1))
            self.connection.request(self.pointer, 4)
            self.connection.round_trip()
            time.sleep(PAN_INTERVAL)
        if rests:
            time.sleep(PAN_REST)
        # The fingers lift a moment before the next move would come.
        now = self.connection.time()
        for axis in (0, 1):
            self.connection.request(self.pointer, 6, struct.pack("=II", now, axis))
            self.connection.request(self.pointer, 5, struct.pack("=I", 1))
        self.connection.request(self.pointer, 4)


class Keyboard:
    """The session's keyboard and the keys that are down on it.

    A key is a pair of its evdev code and its bit in wl_keyboard.modifiers,
    which is 0 for a key that is no modifier.
    """

    def __init__(self, connection, keyboard):
        self.connection = connection
        self.keyboard = keyboard
        self.down = {}
        # The modifiers that are locked, and the group of the keymap.
        self.locked = 0
        self.group = 0

    def is_down(self, key):
        return key[0] in self.down

    def set(self, key, pressed):
        code, bit = key
        self.connection.request(
            self.keyboard,
            1,
            struct.pack("=III", self.connection.time(), code, int(pressed)),
        )
        if pressed:
            self.down[code] = bit
        else:
            del self.down[code]
        if bit:
            self.send_modifiers()

    def send_modifiers(self):
        """The compositor takes the modifier state and the group of a
        virtual keyboard from this request alone and never works it out
        from the keys."""
        held = 0
        for other in self.down.values():
            held |= other
        self.connection.request(
            self.keyboard, 2, struct.pack("=IIII", held, 0, self.locked, self.group)
        )

    def toggle_caps_lock(self):
        self.set((CAPS_LOCK, 0), True)
        self.set((CAPS_LOCK, 0), False)
        self.locked ^= LOCK
        self.send_modifiers()

    def set_group(self, group):
        self.group = group
        self.send_modifiers()

    def press(self, keys):
        """Presses the keys that are up, in order, and returns those."""
        pressed = [key for key in keys if not self.is_down(key)]
        for key in pressed:
            self.set(key, True)
        return pressed

    def lift(self, keys):
        """Releases the keys that are down, the last one first."""
        for key in reversed(keys):
            if self.is_down(key):
                self.set(key, False)

    def stroke(self, keys, seconds=0):
        """Presses the keys, waits, and releases the ones it pressed."""
        pressed = self.press(keys)
        if seconds:
            self.connection.round_trip()
            time.sleep(seconds)
        self.lift(pressed)


def parse_point(x, y, size):
    try:
        point = (int(x), int(y))
    except ValueError:
        raise SystemExit(f"{x} {y} is not a position in whole pixels")
    if not (0 <= point[0] < size[0] and 0 <= point[1] < size[1]):
        raise SystemExit(f"{x} {y} is outside the {size[0]} by {size[1]} output")
    return point


def parse_count(text):
    try:
        return int(text)
    except ValueError:
        raise SystemExit(f"{text} is not a whole number of wheel clicks or of pixels")


def parse_seconds(text):
    try:
        seconds = float(text)
    except ValueError:
        seconds = -1
    if not 0 < seconds < float("inf"):
        raise SystemExit(f"{text} is not a time in seconds above zero")
    return seconds


def parse_key(name):
    """The keys of a name such as ctrl+shift+p, in the order to press them.

    Each is a pair of the evdev code and the modifier bit, and the last one
    is the key the name ends with.
    """
    if name.endswith("+"):
        # The key is the plus itself, alone or as in ctrl++.
        front, last = (name[:-2].split("+") if len(name) > 1 else []), "+"
    else:
        *front, last = name.split("+")
    modifiers = {known: (code, bit) for known, code, _, _, bit in MODIFIERS}
    keys = []
    for word in front:
        if word not in modifiers:
            raise SystemExit(f"{word} is not a modifier: use ctrl, shift, alt or super")
        keys.append(modifiers[word])
    if last in modifiers:
        return keys + [modifiers[last]]
    if last in KEYS:
        return keys + [(KEYS[last], 0)]
    if last in CHARACTERS and last not in "\n\t":
        code, shifted = CHARACTERS[last]
        if shifted and SHIFT not in keys:
            keys.append(SHIFT)
        return keys + [(code, 0)]
    raise SystemExit(f"{last} is not a key: see the names at the top of {sys.argv[0]}")


def session_runtime(state):
    """The directory that compositor.sh made for the session in `state`."""
    try:
        with open(os.path.join(state, "runtime")) as file:
            runtime = file.read().strip()
    except OSError:
        raise SystemExit(f"no session is running in {state}: compositor.sh start makes one")
    # This is what keeps input off the user's desktop: the directory must
    # be one that compositor.sh made, whatever the file says.
    if not os.path.basename(runtime).startswith("zui-verify."):
        raise SystemExit(f"{runtime} is not a directory that compositor.sh made")
    return runtime


def act(seat, pointer, keyboard, command, arguments):
    """Sends the input of one command. It reads every argument first, so a
    bad one is refused before the window sees anything."""
    if command in ("key", "hold", "release"):
        keys = parse_key(arguments[0])
        seconds = parse_seconds(arguments[1]) if arguments[1:] else 0
        if command == "release":
            if not keyboard.is_down(keys[-1]):
                raise SystemExit(f"{arguments[0]} is not held")
            keyboard.lift(keys)
        elif keyboard.is_down(keys[-1]):
            raise SystemExit(f"{arguments[0]} is held: release it first")
        elif command == "hold":
            keyboard.press(keys)
        else:
            keyboard.stroke(keys, seconds)
    elif command == "caps_lock":
        keyboard.toggle_caps_lock()
    elif command == "layout":
        if arguments[0] not in GROUPS:
            raise SystemExit(f"{arguments[0]} is not a layout: use us or de")
        keyboard.set_group(GROUPS[arguments[0]])
    elif command == "type":
        missing = sorted({c for c in arguments[0] if c not in CHARACTERS})
        if missing:
            raise SystemExit(f"the US layout cannot type {' '.join(map(repr, missing))}")
        for character in arguments[0]:
            code, shifted = CHARACTERS[character]
            keyboard.stroke([SHIFT, (code, 0)] if shifted else [(code, 0)])
    elif command == "scroll":
        point = parse_point(arguments[0], arguments[1], seat.size)
        dx, dy = parse_count(arguments[2]), parse_count(arguments[3])
        source = arguments[4] if arguments[4:] else "wheel"
        if source not in ("wheel", "fingers", "flick"):
            raise SystemExit(f"{source} is not what scrolls: use wheel, fingers or flick")
        pointer.move(*point)
        if source == "wheel":
            pointer.scroll(dx, dy)
        else:
            pointer.pan(dx, dy, source == "fingers")
    else:
        if command in ("click", "press", "lift") and arguments[2:] and arguments[2] not in BUTTONS:
            raise SystemExit(f"{arguments[2]} is not a button: use left, middle or right")
        # The third and fourth numbers of a drag are where it ends, and it
        # holds the left button.
        button = BUTTONS[arguments[2] if command != "drag" and arguments[2:] else "left"]
        if command == "press" and button in pointer.held:
            raise SystemExit("the button is held: lift it first")
        if command == "lift" and button not in pointer.held:
            raise SystemExit("the button is not held: press it first")
        points = [
            parse_point(arguments[i], arguments[i + 1], seat.size)
            for i in range(0, len(arguments) - len(arguments) % 2, 2)
        ]
        pointer.move(*points[0])
        if command == "click":
            pointer.button(button, True)
            pointer.button(button, False)
        if command == "press":
            pointer.button(button, True)
            pointer.held.add(button)
        if command == "lift":
            pointer.button(button, False)
            pointer.held.discard(button)
        if command == "drag":
            (x1, y1), (x2, y2) = points
            pointer.button(BUTTONS["left"], True)
            for step in range(1, DRAG_STEPS + 1):
                pointer.move(
                    x1 + (x2 - x1) * step // DRAG_STEPS,
                    y1 + (y2 - y1) * step // DRAG_STEPS,
                )
            pointer.button(BUTTONS["left"], False)


def serve(state):
    """Holds the session's pointer and keyboard and does what commands ask.

    A command connects to the socket `seat` beside the compositor's, writes
    one line of JSON, a list of its name and its arguments, and reads one
    back: the exit code and the message.
    """
    runtime = session_runtime(state)
    connection = Connection(os.path.join(runtime, "wayland-0"))
    seat = Seat(connection)
    pointer = seat.pointer()
    keyboard = seat.keyboard()
    connection.round_trip()
    # The socket appears once the devices are on the seat, so a command
    # that finds it finds them too.
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    listener.bind(os.path.join(runtime, "seat"))
    listener.listen()
    while True:
        ready, _, _ = select.select([connection.socket, listener], [], [])
        if connection.socket in ready:
            connection.drain()
        if listener not in ready:
            continue
        client, _ = listener.accept()
        client.settimeout(REQUEST_TIMEOUT)
        failure = None
        with client, client.makefile("rw") as stream:
            try:
                command, *arguments = json.loads(stream.readline())
            except (OSError, ValueError):
                continue
            try:
                act(seat, pointer, keyboard, command, arguments)
                connection.round_trip()
                reply = (0, "")
            except SystemExit as error:
                reply = (2, str(error))
            except ProtocolError as error:
                reply = (1, str(error))
                failure = error
            try:
                stream.write(json.dumps(reply) + "\n")
                stream.flush()
            except OSError:
                pass
        # The compositor ends a connection that broke the protocol, so
        # this process has nothing left to send on.
        if failure:
            raise failure


def send(state, command, arguments):
    """Has the session's seat process do one command. Returns its reply."""
    path = os.path.join(session_runtime(state), "seat")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        try:
            client.connect(path)
        except OSError:
            raise ProtocolError(f"no seat process answers in this session; see {state}/seat.log")
        with client.makefile("rw") as stream:
            stream.write(json.dumps([command, *arguments]) + "\n")
            stream.flush()
            reply = stream.readline()
    if not reply:
        raise ProtocolError(f"the seat process ended before it answered; see {state}/seat.log")
    return json.loads(reply)


def count_input(state):
    """Counts one more input in `state`, which compositor.sh settle reads to
    wait for the window to react before it takes the picture as settled."""
    path = os.path.join(state, "inputs")
    try:
        with open(path) as file:
            count = int(file.read().strip() or 0)
    except (OSError, ValueError):
        count = 0
    with open(path, "w") as file:
        file.write(f"{count + 1}\n")


def main():
    usage = __doc__.split("\n\n")[0]
    if len(sys.argv) < 3:
        print(usage, file=sys.stderr)
        return 2
    state, command, arguments = sys.argv[1], sys.argv[2], sys.argv[3:]
    counts = {
        "move": (2,),
        "click": (2, 3),
        "drag": (4,),
        "press": (2, 3),
        "lift": (2, 3),
        "scroll": (4, 5),
        "key": (1, 2),
        "hold": (1,),
        "release": (1,),
        "type": (1,),
        "caps_lock": (0,),
        "layout": (1,),
        "seat": (0,),
    }
    if command not in counts or len(arguments) not in counts[command]:
        print(usage, file=sys.stderr)
        return 2
    if command == "type" and arguments[0] == "-":
        arguments = [sys.stdin.read()]
        missing = sum(1 for c in arguments[0] if c not in CHARACTERS)
        if missing:
            print(f"the US layout cannot type {missing} of the characters read from standard input", file=sys.stderr)
            return 2
    try:
        if command == "seat":
            try:
                serve(state)
            except Closed:
                pass
            return 0
        code, message = send(state, command, arguments)
        if code == 0:
            count_input(state)
    except SystemExit as error:
        print(error, file=sys.stderr)
        return 2
    except (ProtocolError, OSError) as error:
        print(f"inject.py: {error}", file=sys.stderr)
        return 1
    if message:
        print(message if code == 2 else f"inject.py: {message}", file=sys.stderr)
    return code


if __name__ == "__main__":
    sys.exit(main())
