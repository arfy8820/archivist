const std = @import("std");
const builtin = @import("builtin");
const Context = @import("context.zig");
const filesystem = @import("filesystem.zig");
const c = @import("c");

pub const Result = struct {
    code: u8,
    stdout: []const u8,
    stderr: []const u8,
};

pub fn status(term: std.process.Child.Term) u8 {
    return switch (term) {
        .exited => |code| code,
        else => 1,
    };
}

fn validateArgs(argv: []const []const u8) !void {
    for (argv) |arg| {
        if (std.mem.indexOfScalar(u8, arg, 0) != null) return error.InvalidArgument;
    }
}

pub fn capture(ctx: Context, argv: []const []const u8) !Result {
    try validateArgs(argv);
    const result = try std.process.run(ctx.allocator, ctx.io, .{ .argv = argv });
    return .{ .code = status(result.term), .stdout = result.stdout, .stderr = result.stderr };
}

pub fn runEditor(ctx: Context, argv: []const []const u8) !u8 {
    var child = try std.process.spawn(ctx.io, .{
        .argv = argv,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
        .create_no_window = false,
    });
    defer child.kill(ctx.io);
    return status(try child.wait(ctx.io));
}

pub fn formatCommand(allocator: std.mem.Allocator, argv: []const []const u8) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(allocator);
    errdefer text.deinit();
    for (argv, 0..) |arg, i| {
        if (i > 0) try text.writer.writeByte(' ');
        if (std.mem.indexOfAny(u8, arg, " \t\"") == null) {
            try text.writer.writeAll(arg);
        } else {
            try text.writer.writeByte('"');
            for (arg) |byte| {
                if (byte == '"') try text.writer.writeByte('\\');
                try text.writer.writeByte(byte);
            }
            try text.writer.writeByte('"');
        }
    }
    return text.toOwnedSlice();
}

fn writeTimestamp(io: std.Io, writer: *std.Io.Writer) !void {
    const nanos = std.Io.Clock.real.now(io).nanoseconds;
    var seconds: c.time_t = @intCast(@divFloor(nanos, std.time.ns_per_s));
    const fraction: u32 = @intCast(@mod(nanos, std.time.ns_per_s));
    var buffer: [40]u8 = undefined;
    var len = timestampText(&buffer, c.localtime(&seconds), "%Y-%m-%dT%H:%M:%S%z");
    if (len != 24 or (buffer[19] != '+' and buffer[19] != '-')) {
        len = timestampText(&buffer, c.gmtime(&seconds), "%Y-%m-%dT%H:%M:%S");
        if (len != 19) return error.InvalidTimestamp;
    }
    try writer.print("Timestamp: {s}", .{buffer[0..19]});
    if (fraction != 0) {
        if (fraction % 1_000_000 == 0) {
            try writer.print(".{d:0>3}", .{fraction / 1_000_000});
        } else if (fraction % 1_000 == 0) {
            try writer.print(".{d:0>6}", .{fraction / 1_000});
        } else {
            try writer.print(".{d:0>9}", .{fraction});
        }
    }
    if (len == 24) {
        try writer.print("{s}:{s}\n", .{ buffer[19..22], buffer[22..24] });
    } else {
        try writer.writeAll("+00:00\n");
    }
}

fn timestampText(buffer: []u8, tm: [*c]const c.struct_tm, format: [:0]const u8) usize {
    if (tm == null) return 0;
    return c.strftime(buffer.ptr, buffer.len, format.ptr, tm);
}

pub fn logged(ctx: Context, argv: []const []const u8, log_path: []const u8, command_line: []const u8) !Result {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(log_path)) |parent| try filesystem.ensureDirectory(cwd, ctx.io, parent);
    const file = try cwd.createFile(ctx.io, log_path, .{});
    defer file.close(ctx.io);
    var buffer: [8192]u8 = undefined;
    var log = file.writer(ctx.io, &buffer);
    const writer = &log.interface;
    try writeTimestamp(ctx.io, writer);
    try writer.print("Command: {s}\n\nOutput is streamed while the subprocess runs. Chunks are prefixed with their source stream.\n\n", .{command_line});
    try writer.flush();

    try validateArgs(argv);
    var child = try std.process.spawn(ctx.io, .{
        .argv = argv,
        .stdin = .inherit,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer child.kill(ctx.io);
    var streams: std.Io.File.MultiReader.Buffer(2) = undefined;
    var reader: std.Io.File.MultiReader = undefined;
    reader.init(ctx.allocator, ctx.io, streams.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();

    var offsets = [2]usize{ 0, 0 };
    while (reader.fill(8192, .none)) |_| {
        for ([_][]const u8{ "STDOUT", "STDERR" }, 0..) |name, index| {
            const bytes = reader.reader(index).buffered();
            const chunk = bytes[offsets[index]..];
            if (chunk.len == 0) continue;
            offsets[index] = bytes.len;
            try writer.print("[{s}] ", .{name});
            try writer.writeAll(chunk);
            if (chunk[chunk.len - 1] != '\n' and chunk[chunk.len - 1] != '\r') try writer.writeByte('\n');
        }
        try writer.flush();
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => return err,
    }
    try reader.checkAnyError();
    const code = status(try child.wait(ctx.io));
    try writer.print("\nExitCode: {d}\n", .{code});
    try writer.flush();
    return .{
        .code = code,
        .stdout = try reader.toOwnedSlice(0),
        .stderr = try reader.toOwnedSlice(1),
    };
}

test "sync streams stdout and stderr to a log" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const allocator = arena.allocator();
    var env: std.process.Environ.Map = .init(allocator);
    const ctx: Context = .{ .allocator = allocator, .io = io, .env = &env };
    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &path_buffer);
    const path = try std.fs.path.join(allocator, &.{ path_buffer[0..len], "sync.log" });
    const result = try logged(ctx, &.{ "sh", "-c", "printf 'out\\n'; printf 'err\\n' >&2; exit 7" }, path, "sh -c test");
    try std.testing.expectEqual(@as(u8, 7), result.code);
    try std.testing.expectEqualStrings("out\n", result.stdout);
    try std.testing.expectEqualStrings("err\n", result.stderr);
    const log = try tmp.dir.readFileAlloc(io, "sync.log", allocator, .unlimited);
    for ([_][]const u8{ "Command: sh -c test", "[STDOUT] out", "[STDERR] err", "ExitCode: 7" }) |line| {
        try std.testing.expect(std.mem.indexOf(u8, log, line) != null);
    }
}
