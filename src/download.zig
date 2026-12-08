const std = @import("std");
const Context = @import("context.zig");
const Config = @import("config.zig").Config;
const model = @import("model.zig");
const Source = model.Source;
const Target = model.Target;
const Allocator = std.mem.Allocator;

pub fn archivePath(allocator: Allocator, directory: []const u8, source: Source) ![]const u8 {
    return model.joinPath(allocator, directory, switch (source) {
        .youtube => ".download-archive.txt",
        .podcast => "archive.json",
    });
}

pub fn youtubeInfoArgs(url: []const u8) [7][]const u8 {
    return .{ "yt-dlp", "-I", "0", "--print", "playlist:description", "--skip-download", url };
}

pub fn podcastInfoArgs(url: []const u8) [6][]const u8 {
    return .{ "deno", "x", "podcast-dl", "--info", "--url", url };
}

pub fn probeArgs(url: []const u8) [6][]const u8 {
    return .{ "yt-dlp", "--dump-json", "--skip-download", "--playlist-end", "1", url };
}

pub fn syncArgs(ctx: Context, config: Config, name: []const u8, target: Target, directory: []const u8) ![]const []const u8 {
    const source = target.sourceType();
    const archive = try archivePath(ctx.allocator, directory, source);
    const template = if (target.output_template) |text|
        if (model.trim(text).len == 0) config.template(source) else text
    else
        config.template(source);
    var args: model.TextList = .empty;
    errdefer args.deinit(ctx.allocator);

    switch (source) {
        .youtube => {
            try args.append(ctx.allocator, "yt-dlp");
            try config.yt_dlp_options.append(ctx, &args, "yt_dlp_options");
            try args.appendSlice(ctx.allocator, &.{
                "--download-archive", archive,
                "--paths",            if (target.subdir) try model.joinPath(ctx.allocator, config.youtube_dir, name) else config.youtube_dir,
                "-o",                 template,
            });
            try args.appendSlice(ctx.allocator, target.urls);
        },
        .podcast => {
            try args.appendSlice(ctx.allocator, &.{ "deno", "x", "podcast-dl" });
            try config.podcast_dl_options.append(ctx, &args, "podcast_dl_options");
            try args.appendSlice(ctx.allocator, &.{
                "--url",              target.primaryUrl(),
                "--out-dir",          directory,
                "--threads",          "3",
                "--episode-template", template,
                "--archive",          archive,
                "--include-meta",     "--include-episode-meta",
            });
        },
    }
    return args.toOwnedSlice(ctx.allocator);
}

pub const ProbeInfo = struct {
    channel: ?[]const u8 = null,
    channel_id: ?[]const u8 = null,
    channel_handle: ?[]const u8 = null,
    uploader: ?[]const u8 = null,
    uploader_id: ?[]const u8 = null,

    pub fn suggestion(self: ProbeInfo) ?[]const u8 {
        return normalizeHandle(self.channel_handle) orelse normalizeHandle(self.uploader_id) orelse self.channel orelse self.uploader;
    }
};

fn normalizeHandle(handle: ?[]const u8) ?[]const u8 {
    const text = model.trim(handle orelse return null);
    if (text.len == 0 or std.mem.startsWith(u8, text, "UC") or std.mem.indexOfScalar(u8, text, ' ') != null) return null;
    return if (text[0] == '@') text[1..] else text;
}

test "YouTube options and paths match the downloader contract" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var env: std.process.Environ.Map = .init(allocator);
    const ctx: Context = .{ .allocator = allocator, .io = std.testing.io, .env = &env };
    var config = try Config.defaults(ctx);
    config.youtube_dir = "videos";
    const args = try syncArgs(ctx, config, "label", .{ .urls = &.{"url"}, .subdir = true }, "videos/label");
    const expected = [_][]const u8{ "yt-dlp", "--no-progress", "--download-archive", "videos/label/.download-archive.txt", "--paths", "videos/label", "-o", config.default_youtube_template, "url" };
    try std.testing.expectEqual(expected.len, args.len);
    for (expected, args) |want, actual| try std.testing.expectEqualStrings(want, actual);
}

test "podcast sync uses its own template, options and primary URL" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var env: std.process.Environ.Map = .init(allocator);
    const ctx: Context = .{ .allocator = allocator, .io = std.testing.io, .env = &env };
    const document = try @import("toml.zig").Document.parse("options = ['--debug']");
    defer document.deinit();
    var config = try Config.defaults(ctx);
    config.podcast_dl_options = .{ .configured = document.root().get("options").? };
    const target: Target = .{
        .urls = &.{ "https://example.com/feed.xml", "unused" },
        .output_template = "{{title}}",
    };
    const args = try syncArgs(ctx, config, "label", target, "podcasts/label");
    const expected = [_][]const u8{
        "deno",      "x",                           "podcast-dl",     "--debug",                "--url",              target.primaryUrl(),
        "--out-dir", "podcasts/label",              "--threads",      "3",                      "--episode-template", "{{title}}",
        "--archive", "podcasts/label/archive.json", "--include-meta", "--include-episode-meta",
    };
    try std.testing.expectEqual(expected.len, args.len);
    for (expected, args) |want, actual| try std.testing.expectEqualStrings(want, actual);
}
