//! Names for Vulkan's objects and labels for the passes of a frame,
//! through `VK_EXT_debug_utils`, so that a RenderDoc capture and a message
//! of the validation layer say which of zui's pipelines, images and passes
//! they are about. An instance enables the extension in a debug build, and
//! when RenderDoc captures, as `Context.zig` asks. Without it every call
//! here returns at once. The entry points come from the instance by name,
//! as `vk.Instance.init` takes the messenger's, since the loader exports
//! no extension's.

const Names = @This();

const std = @import("std");
const c = @import("vulkan_c");
const vk = @import("../ffi/vk.zig");

set_object_name: c.PFN_vkSetDebugUtilsObjectNameEXT = null,
cmd_begin_label: c.PFN_vkCmdBeginDebugUtilsLabelEXT = null,
cmd_end_label: c.PFN_vkCmdEndDebugUtilsLabelEXT = null,

/// Names nothing.
pub const none: Names = .{};

/// The entry points of `instance`, or none when it was made without the
/// extension.
pub fn init(instance: vk.Instance) Names {
    if (!instance.has_debug_utils) return .none;
    return .{
        .set_object_name = @ptrCast(c.vkGetInstanceProcAddr(instance.handle, "vkSetDebugUtilsObjectNameEXT")),
        .cmd_begin_label = @ptrCast(c.vkGetInstanceProcAddr(instance.handle, "vkCmdBeginDebugUtilsLabelEXT")),
        .cmd_end_label = @ptrCast(c.vkGetInstanceProcAddr(instance.handle, "vkCmdEndDebugUtilsLabelEXT")),
    };
}

/// Whether the calls name anything.
pub fn isActive(names: Names) bool {
    return names.set_object_name != null;
}

/// Names `object`, a `vk.Pipeline`, `vk.Image`, `vk.ImageView`,
/// `vk.Buffer` or `vk.CommandBuffer` of `device`, with `format` and `args`.
/// A name longer than 63 bytes names nothing.
pub fn name(names: Names, device: vk.Device, object: anytype, comptime format: []const u8, args: anytype) void {
    const set = names.set_object_name orelse return;
    var buffer: [64]u8 = undefined;
    const label = std.mem.printSentinel(&buffer, format, args, 0) catch return;
    const kind: c.VkObjectType, const handle: u64 = switch (@TypeOf(object)) {
        vk.Pipeline => .{ c.VK_OBJECT_TYPE_PIPELINE, @intFromPtr(object.handle) },
        vk.Image => .{ c.VK_OBJECT_TYPE_IMAGE, @intFromPtr(object.view.image) },
        vk.ImageView => .{ c.VK_OBJECT_TYPE_IMAGE, @intFromPtr(object.image) },
        vk.Buffer => .{ c.VK_OBJECT_TYPE_BUFFER, @intFromPtr(object.handle) },
        vk.CommandBuffer => .{ c.VK_OBJECT_TYPE_COMMAND_BUFFER, @intFromPtr(object.handle) },
        else => @compileError("Names.name takes a pipeline, an image, a buffer or a command buffer"),
    };
    const info: c.VkDebugUtilsObjectNameInfoEXT = .{
        .sType = c.VK_STRUCTURE_TYPE_DEBUG_UTILS_OBJECT_NAME_INFO_EXT,
        .objectType = kind,
        .objectHandle = handle,
        .pObjectName = label.ptr,
    };
    _ = set(device.handle, &info);
}

/// Opens a labelled region of the commands, which ends at `endLabel`.
/// Regions nest.
pub fn beginLabel(names: Names, commands: vk.CommandBuffer, label: [:0]const u8) void {
    const begin = names.cmd_begin_label orelse return;
    const info: c.VkDebugUtilsLabelEXT = .{
        .sType = c.VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT,
        .pLabelName = label.ptr,
    };
    begin(commands.handle, &info);
}

pub fn endLabel(names: Names, commands: vk.CommandBuffer) void {
    const end = names.cmd_end_label orelse return;
    end(commands.handle);
}
