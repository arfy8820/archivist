const std = @import("std");
const model = @import("model.zig");
const c = @import("c");

pub fn sanitize(allocator: std.mem.Allocator, label: []const u8) ![]const u8 {
    const text = model.trim(label);
    const view = std.unicode.Utf8View.init(text) catch return error.InvalidLabelEncoding;
    var result: std.ArrayList(u8) = .empty;
    var it = view.iterator();
    var spaced = false;
    while (it.nextCodepoint()) |cp| {
        if (cp >= 32 and model.isWhitespace(cp)) {
            spaced = true;
            break;
        }
    }

    it = view.iterator();
    var first = true;
    while (it.nextCodepointSlice()) |bytes| {
        const cp = std.unicode.utf8Decode(bytes) catch unreachable;
        if (cp >= 32 and model.isWhitespace(cp)) {
            first = true;
            continue;
        }
        if (cp < 32 or (cp < 128 and std.mem.indexOfScalar(u8, "<>:\"/\\|?*", @intCast(cp)) != null) or cp == '-') {
            if (result.items.len != 0 and result.items[result.items.len - 1] != '-') try result.append(allocator, '-');
        } else if (first and spaced) {
            var buffer: [4]u8 = undefined;
            const upper = c.towupper(@intCast(cp));
            const len = std.unicode.utf8Encode(@intCast(upper), &buffer) catch unreachable;
            try result.appendSlice(allocator, buffer[0..len]);
        } else {
            try result.appendSlice(allocator, bytes);
        }
        first = false;
    }
    if (result.items.len > 0 and result.items[result.items.len - 1] == '-') _ = result.pop();
    return result.toOwnedSlice(allocator);
}

test "sanitize labels" {
    const allocator = std.testing.allocator;
    const spaced = try sanitize(allocator, " the gilded shadows ");
    defer allocator.free(spaced);
    try std.testing.expectEqualStrings("TheGildedShadows", spaced);
    const dash = try sanitize(allocator, "youtube-linux");
    defer allocator.free(dash);
    try std.testing.expectEqualStrings("youtube-linux", dash);
    const invalid = try sanitize(allocator, "/this//that*");
    defer allocator.free(invalid);
    try std.testing.expectEqualStrings("this-that", invalid);
}
