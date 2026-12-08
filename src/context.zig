const std = @import("std");

allocator: std.mem.Allocator,
io: std.Io,
env: *const std.process.Environ.Map,

const Context = @This();

pub fn out(self: Context, comptime fmt: []const u8, args: anytype) void {
    self.print(.stdout(), fmt, args);
}

pub fn err(self: Context, comptime fmt: []const u8, args: anytype) void {
    self.print(.stderr(), fmt, args);
}

fn print(self: Context, file: std.Io.File, comptime fmt: []const u8, args: anytype) void {
    var buffer: [2048]u8 = undefined;
    var writer = file.writerStreaming(self.io, &buffer);
    writer.interface.print(fmt, args) catch return;
    writer.interface.flush() catch return;
}

pub fn json(self: Context, value: anytype) void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(self.io, &buffer);
    std.json.Stringify.value(value, .{ .whitespace = .indent_2 }, &writer.interface) catch return;
    writer.interface.writeByte('\n') catch return;
    writer.interface.flush() catch return;
}

pub fn nonemptyEnv(self: Context, name: []const u8) ?[]const u8 {
    const value = self.env.get(name) orelse return null;
    return if (value.len > 0) value else null;
}

pub fn home(self: Context) []const u8 {
    return self.nonemptyEnv("HOME") orelse self.nonemptyEnv("USERPROFILE") orelse ".";
}
