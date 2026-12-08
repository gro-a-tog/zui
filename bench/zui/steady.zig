//! Starts a measurement of the benchmark the same way whoever runs it and
//! from wherever, so that a scene counts the same instructions each time.
//!
//! The count of a frame moves with where the program's memory lies. The
//! kernel places the strings of the environment and of the arguments at the
//! top of the stack, so their length moves every address on the stack, and
//! address space randomization moves the stack, the heap and the libraries
//! by whole pages. A `memcpy` takes another path for an address with
//! another alignment, and a hash map keyed by addresses fills in another
//! order, so the gradients scene moved by 0.39% with the size of the
//! environment (`.audit/probes/custom-speed/README.md`), and `bench-check`
//! inside `capture.sh` of the verify-zui skill failed a scene that a plain
//! shell passed.
//!
//! So a measurement starts the program again as
//! `/proc/self/exe zui-bench <arguments>`, with an environment of one
//! variable and with randomization off: the name the kernel records, the
//! arguments and the environment are then the same bytes whatever started
//! it, and so is every address. It does this through `std.process.replace`
//! and `std.process.spawn` (std/process.zig), with the executable named
//! apart from `argv[0]` by `Exe.explicit`. std has no wrapper for Linux's
//! `personality`, so `turnOffRandomization` makes the system call.

const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;
const Environ = std.process.Environ;

/// The name the program runs under, whatever path started it.
pub const program_name = "zui-bench";
/// The path the program starts itself again from. The kernel copies it to
/// the stack too, and it is the same wherever the binary lies.
const self_path = "/proc/self/exe";
/// The one variable of the environment a measurement runs in, which also
/// says that the program runs there already.
const variable = "ZUI_BENCH";
const value = "steady";

/// `ADDR_NO_RANDOMIZE` of `include/uapi/linux/personality.h`.
const addr_no_randomize = 0x0040000;
/// What `personality` takes to read the persona without changing it.
const query_persona = 0xffffffff;

/// Whether this process runs as `enter` starts it: under the fixed name,
/// with the one variable and nothing else in its environment.
pub fn isSteady(argv: []const []const u8, environ_map: *const Environ.Map) bool {
    if (argv.len == 0 or !std.mem.eql(u8, argv[0], program_name)) return false;
    if (environ_map.count() != 1) return false;
    const marked = environ_map.get(variable) orelse return false;
    return std.mem.eql(u8, marked, value);
}

/// Whether address space randomization is off for the programs this
/// process starts, and for itself when it was started so.
pub fn isUnrandomized() bool {
    const persona = linux.syscall1(.personality, query_persona);
    return persona & addr_no_randomize != 0;
}

/// Turns address space randomization off for every program this process
/// starts from now on. A kernel that refuses leaves it on, and the counts
/// then move by whole pages, which a measurement says by
/// `isUnrandomized`.
pub fn turnOffRandomization() void {
    const persona = linux.syscall1(.personality, query_persona);
    if (linux.errno(persona) != .SUCCESS) return;
    _ = linux.syscall1(.personality, persona | addr_no_randomize);
}

/// Fills `environ_map` with the environment a measurement runs in.
pub fn putEnviron(environ_map: *Environ.Map) std.mem.Allocator.Error!void {
    environ_map.clearRetainingCapacity();
    try environ_map.put(variable, value);
}

/// The way to start this program's own binary under `program_name`.
pub const exe: std.process.ReplaceOptions.Exe = .{ .explicit = .{ .dir = .cwd(), .path = self_path } };

pub const EnterError = std.process.ReplaceError;

/// Whether the program runs under Valgrind, whose launcher preloads its
/// core into the program. `std.valgrind.runningOnValgrind` asks Valgrind
/// itself, which a build without Valgrind's client requests, as a release
/// build is, cannot do.
pub fn isUnderValgrind(environ_map: *const Environ.Map) bool {
    const preload = environ_map.get("LD_PRELOAD") orelse return false;
    return std.mem.find(u8, preload, "/vgpreload_") != null;
}

/// Starts the program again with the same arguments in the environment of
/// a measurement, unless it runs there already. Under Valgrind it carries
/// on as it is, since `/proc/self/exe` is then Valgrind's tool, and
/// callgrind counts the same instructions wherever memory lies. It returns
/// only then, or with the error of a start that failed.
pub fn enter(io: Io, arena: std.mem.Allocator, argv: []const []const u8, environ_map: *const Environ.Map) EnterError!void {
    if (isSteady(argv, environ_map) or isUnderValgrind(environ_map)) return;
    turnOffRandomization();
    var steady: Environ.Map = .init(arena);
    try putEnviron(&steady);
    const args = try arena.alloc([]const u8, @max(argv.len, 1));
    @memcpy(args[1..], argv[1..]);
    args[0] = program_name;
    return std.process.replace(io, .{ .exe = exe, .argv = args, .environ_map = &steady });
}

const testing = std.testing;

test "only the fixed name with the one variable is steady" {
    var environ_map: Environ.Map = .init(testing.allocator);
    defer environ_map.deinit();
    try putEnviron(&environ_map);
    try testing.expect(isSteady(&.{ program_name, "check" }, &environ_map));
    try testing.expect(!isSteady(&.{ "/home/someone/zig-out/bin/zui-bench", "check" }, &environ_map));
    try testing.expect(!isSteady(&.{}, &environ_map));

    try environ_map.put("HOME", "/home/someone");
    try testing.expect(!isSteady(&.{ program_name, "check" }, &environ_map));
    try putEnviron(&environ_map);
    try environ_map.put(variable, "another");
    try testing.expect(!isSteady(&.{ program_name, "check" }, &environ_map));
}

test "a preload of Valgrind's core says that the program runs under Valgrind" {
    var environ_map: Environ.Map = .init(testing.allocator);
    defer environ_map.deinit();
    try testing.expect(!isUnderValgrind(&environ_map));
    try environ_map.put("LD_PRELOAD", "/usr/lib64/libfoo.so");
    try testing.expect(!isUnderValgrind(&environ_map));
    try environ_map.put("LD_PRELOAD", "/usr/libexec/valgrind/vgpreload_core-amd64-linux.so:/usr/libexec/valgrind/vgpreload_memcheck-amd64-linux.so");
    try testing.expect(isUnderValgrind(&environ_map));
}
