const std = @import("std");
const model = @import("model.zig");

/// Create missing components while accepting symlinks to existing directories.
pub fn ensureDirectory(dir: std.Io.Dir, io: std.Io, path: []const u8) !void {
    try model.validatePath(path);
    // Zig 0.17.1's createDirPath checks existing entries without following
    // symlinks. Walk back to a parent only when mkdir reports a missing path.
    var components = std.fs.path.componentIterator(path);
    var component = components.last() orelse {
        const stat = try dir.statFile(io, path, .{});
        if (stat.kind != .directory) return error.NotDir;
        return;
    };
    while (true) {
        dir.createDir(io, component.path, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {
                const stat = try dir.statFile(io, component.path, .{ .follow_symlinks = true });
                if (stat.kind != .directory) return error.NotDir;
            },
            error.FileNotFound => {
                component = components.previous() orelse return err;
                continue;
            },
            else => return err,
        };
        component = components.next() orelse return;
    }
}

test "ensureDirectory accepts directory symlinks and creates missing descendants" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDir(io, "media", .default_dir);
    try tmp.dir.symLink(io, "media", "video", .{ .is_directory = true });
    try ensureDirectory(tmp.dir, io, "video");
    try ensureDirectory(tmp.dir, io, "video/target/nested");
    try ensureDirectory(tmp.dir, io, "video/target/nested");
    try std.testing.expectEqual(.directory, (try tmp.dir.statFile(io, "media/target/nested", .{})).kind);
    try std.testing.expectEqual(.sym_link, (try tmp.dir.statFile(io, "video", .{ .follow_symlinks = false })).kind);

    const file = try tmp.dir.createFile(io, "file", .{});
    file.close(io);
    try tmp.dir.symLink(io, "file", "file-link", .{});
    try std.testing.expectError(error.NotDir, ensureDirectory(tmp.dir, io, "file-link"));
    try tmp.dir.symLink(io, "missing", "dangling", .{ .is_directory = true });
    try std.testing.expectError(error.FileNotFound, ensureDirectory(tmp.dir, io, "dangling/target"));
}
