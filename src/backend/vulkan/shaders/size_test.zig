//! How much code a driver compiles for each stage of the shaders, which takes
//! no GPU to know. A driver copies a function into every place that calls it,
//! and a first start of a program waits for those copies: over the versions
//! of `record.frag`, NVIDIA's compiler took 1.0 billion instructions where
//! this counts 5,700, 3.3 where it counts 16,200, and 9.5 where it counts
//! 27,100.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const record_vert align(4) = @embedFile("record.vert.spv").*;
const record_frag align(4) = @embedFile("record.frag.spv").*;
const video_vert align(4) = @embedFile("video.vert.spv").*;
const video_frag align(4) = @embedFile("video.frag.spv").*;

/// A stage, and the most instructions of SPIR-V it may have with every call
/// copied in. Raise one only in a commit that says why the first start of
/// every program should take longer. A function that several places call can
/// often be called from one, in a loop over what they ask.
const Stage = struct {
    name: []const u8,
    code: []align(4) const u8,
    limit: usize,
};

const stages = [_]Stage{
    .{ .name = "record.vert", .code = &record_vert, .limit = 5_500 },
    .{ .name = "record.frag", .code = &record_frag, .limit = 17_000 },
    .{ .name = "video.vert", .code = &video_vert, .limit = 300 },
    .{ .name = "video.frag", .code = &video_frag, .limit = 2_900 },
};

/// The functions of a SPIR-V module of one entry point.
const Module = struct {
    entry: u32,
    functions: std.hash_map.Auto(u32, Function),
    /// The functions that each function calls, one after another.
    calls: std.ArrayList(u32),

    const Function = struct {
        name: []const u8,
        /// How many instructions it has, its first and its last among them.
        len: usize = 0,
        first_call: usize,
        end_call: usize,
    };

    /// The numbers of SPIR-V 1.6 §3.52 for the instructions that `init` reads.
    const Opcode = enum(u16) { name = 5, entry_point = 15, function = 54, function_end = 56, function_call = 57, _ };

    /// The names of the functions are those in `words`.
    fn init(gpa: Allocator, words: []const u32) (Allocator.Error || error{InvalidModule})!Module {
        var module: Module = .{ .entry = 0, .functions = .empty, .calls = .empty };
        errdefer module.deinit(gpa);
        var names: std.hash_map.Auto(u32, []const u8) = .empty;
        defer names.deinit(gpa);
        // §2.3: five words of header, then the instructions, whose first word
        // holds how many words each has and what it is.
        var index: usize = 5;
        var current: ?u32 = null;
        while (index < words.len) {
            const len = words[index] >> 16;
            if (len == 0 or index + len > words.len) return error.InvalidModule;
            const operands = words[index + 1 ..][0 .. len - 1];
            const opcode: Opcode = @fromBackingInt(@truncate(words[index]));
            index += len;
            switch (opcode) {
                .name => try names.put(gpa, operands[0], std.mem.sliceTo(std.mem.sliceAsBytes(operands[1..]), 0)),
                .entry_point => module.entry = operands[1],
                .function => {
                    current = operands[1];
                    try module.functions.put(gpa, operands[1], .{ .name = names.get(operands[1]) orelse "", .first_call = module.calls.items.len, .end_call = module.calls.items.len });
                },
                else => {},
            }
            const function = module.functions.getPtr(current orelse continue).?;
            function.len += 1;
            if (opcode == .function_call) {
                try module.calls.append(gpa, operands[2]);
                function.end_call += 1;
            }
            if (opcode == .function_end) current = null;
        }
        return module;
    }

    fn deinit(module: *Module, gpa: Allocator) void {
        module.calls.deinit(gpa);
        module.functions.deinit(gpa);
        module.* = undefined;
    }

    /// Adds to `copies` the function `id` and what it calls, once for each
    /// call, and returns how many instructions they have. SPIR-V has no
    /// function call itself, so this ends.
    fn count(module: *const Module, gpa: Allocator, id: u32, copies: *Copies) (Allocator.Error || error{InvalidModule})!usize {
        const function = module.functions.get(id) orelse return error.InvalidModule;
        const copied = try copies.getOrPutValue(gpa, id, 0);
        copied.value_ptr.* += 1;
        var len = function.len;
        for (module.calls.items[function.first_call..function.end_call]) |called| len += try module.count(gpa, called, copies);
        return len;
    }
};

/// How often each function is copied.
const Copies = std.hash_map.Auto(u32, usize);

test "each stage of the shaders stays small with every call copied in" {
    const gpa = testing.allocator;
    var is_over = false;
    for (stages) |stage| {
        var module: Module = try .init(gpa, std.mem.bytesAsSlice(u32, stage.code));
        defer module.deinit(gpa);
        var copies: Copies = .empty;
        defer copies.deinit(gpa);
        const len = try module.count(gpa, module.entry, &copies);
        if (len <= stage.limit) continue;
        is_over = true;
        std.debug.print("{s} has {d} instructions with every call copied in, and its limit is {d}. Its largest functions:\n", .{ stage.name, len, stage.limit });
        var iterator = copies.iterator();
        while (iterator.next()) |copied| {
            const function = module.functions.get(copied.key_ptr.*).?;
            const share = function.len * copied.value_ptr.*;
            if (share >= len / 20) std.debug.print("  {d} instructions in {d} copies of {s}\n", .{ share, copied.value_ptr.*, function.name });
        }
    }
    try testing.expect(!is_over);
}

test "a function that two calls reach counts twice" {
    const instruction = struct {
        fn word(len: u32, opcode: Module.Opcode) u32 {
            return (len << 16) | @backingInt(opcode);
        }
    }.word;
    // Function 1 calls 2 twice, and 2 calls 3.
    const words = [_]u32{
        0x07230203, 0x00010600, 0, 10, 0, //
        instruction(4, .entry_point), 4, 1, 0, //
        instruction(5, .function), 9, 1, 0, 9, //
        instruction(4, .function_call), 9, 5, 2, //
        instruction(4, .function_call), 9, 6, 2, //
        instruction(1, .function_end), //
        instruction(5, .function), 9, 2, 0, 9, //
        instruction(4, .function_call), 9, 7, 3, //
        instruction(1, .function_end), //
        instruction(5, .function),     9, 3, 0, 9, //
        instruction(1, .function_end),
    };
    const gpa = testing.allocator;
    var module: Module = try .init(gpa, &words);
    defer module.deinit(gpa);
    var copies: Copies = .empty;
    defer copies.deinit(gpa);
    try testing.expectEqual(4 + 2 * (3 + 2), try module.count(gpa, module.entry, &copies));
    try testing.expectEqual(2, copies.get(3).?);
}
