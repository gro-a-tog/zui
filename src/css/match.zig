pub const Index = @import("match/Index.zig");
pub const Matched = @import("match/Matched.zig");
pub const random = @import("match/random.zig");
const check = @import("match/check.zig");
const Filter = @import("match/Filter.zig");

test {
    _ = Index;
    _ = Matched;
    _ = check;
    _ = Filter;
    _ = @import("match/examples.zig");
}
