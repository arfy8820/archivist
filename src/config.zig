const std = @import("std");
const Context = @import("context.zig");
const model = @import("model.zig");
const toml = @import("toml.zig");
const Allocator = std.mem.Allocator;

pub const Property = enum {
    all,
    youtube_dir,
    podcast_dir,
    default_youtube_template,
    default_podcast_template,
    targets,
    yt_dlp_options,
    podcast_dl_options,

    pub fn parse(input: []const u8) ?Property {
        const name = model.trim(input);
        if (name.len == 0) return .all;
        inline for (@typeInfo(Property).@"enum".field_names) |field| {
            if (!model.eql(u8, field, "all") and std.ascii.eqlIgnoreCase(name, field)) {
                return @field(Property, field);
            }
        }
        const aliases = [_]struct { Property, []const []const u8 }{
            .{ .youtube_dir, &.{"youtube-dir"} },
            .{ .podcast_dir, &.{"podcast-dir"} },
            .{ .default_youtube_template, &.{"default-youtube-template"} },
            .{ .default_podcast_template, &.{"default-podcast-template"} },
            .{ .yt_dlp_options, &.{ "yt_dlp", "yt_dlp_opts", "yt-dlp" } },
            .{ .podcast_dl_options, &.{ "podcast_dl", "podcast_dl_opts", "podcast-dl", "podcast-dl-options" } },
        };
        for (aliases) |group| {
            for (group[1]) |alias| {
                if (std.ascii.eqlIgnoreCase(name, alias)) return group[0];
            }
        }
        return null;
    }
};

pub const Options = union(enum) {
    unset,
    default_youtube,
    configured: toml.Datum,

    pub fn append(self: Options, ctx: Context, args: *model.TextList, property: []const u8) !void {
        switch (self) {
            .unset => {},
            .default_youtube => try args.append(ctx.allocator, "--no-progress"),
            .configured => |datum| {
                const items = datum.array() catch {
                    ctx.err("{s} must be a TOML array of strings.\n", .{property});
                    return error.Reported;
                };
                for (items, 0..) |value, i| {
                    const item = (toml.Datum{ .value = value }).string() catch {
                        ctx.err("{s} must be an array of strings; item {d} is not a string.\n", .{ property, i });
                        return error.Reported;
                    };
                    try args.append(ctx.allocator, item);
                }
            },
        }
    }

    pub fn jsonStringify(self: Options, json: *std.json.Stringify) !void {
        switch (self) {
            .unset => try json.write(null),
            .default_youtube => try json.write([_][]const u8{"--no-progress"}),
            .configured => |value| try json.write(value),
        }
    }

    fn write(self: Options, writer: *std.Io.Writer) !void {
        switch (self) {
            .unset => try writer.writeAll("null"),
            .default_youtube => try toml.writeStrings(writer, &.{"--no-progress"}),
            .configured => |value| try value.write(writer),
        }
    }
};

pub const Config = struct {
    youtube_dir: []const u8,
    podcast_dir: []const u8,
    default_youtube_template: []const u8 = "%(playlist)s/%(upload_date>%Y-%m-%d)s - %(title)s.%(ext)s",
    default_podcast_template: []const u8 = "{{release_year}}-{{release_month}}-{{release_day}} - {{title}}",
    targets: model.Targets,
    yt_dlp_options: Options = .default_youtube,
    podcast_dl_options: Options = .unset,

    pub fn defaults(ctx: Context) !Config {
        return .{
            .youtube_dir = try model.joinPath(ctx.allocator, ctx.home(), "Videos/YouTube"),
            .podcast_dir = try model.joinPath(ctx.allocator, ctx.home(), "Music/Podcasts"),
            .targets = .empty,
        };
    }

    pub fn directory(self: Config, source: model.Source) []const u8 {
        return switch (source) {
            .youtube => self.youtube_dir,
            .podcast => self.podcast_dir,
        };
    }

    pub fn template(self: Config, source: model.Source) []const u8 {
        return switch (source) {
            .youtube => self.default_youtube_template,
            .podcast => self.default_podcast_template,
        };
    }
};

pub const Loaded = struct {
    config: Config,
    document: ?toml.Document = null,

    pub fn deinit(self: Loaded) void {
        if (self.document) |document| document.deinit();
    }
};

pub fn defaultPath(ctx: Context) ![]const u8 {
    const dir = ctx.nonemptyEnv("ARCHIVIST_CONFIG_DIR") orelse
        try model.joinPath(ctx.allocator, ctx.home(), ".config/archivist");
    return model.joinPath(ctx.allocator, dir, "config.toml");
}

pub fn exists(ctx: Context, path: []const u8) !bool {
    std.Io.Dir.cwd().access(ctx.io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    return true;
}

pub fn load(ctx: Context, path: []const u8) !Loaded {
    var config = try Config.defaults(ctx);
    const text = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.allocator, .limited(std.math.maxInt(c_int))) catch |err| switch (err) {
        error.FileNotFound => return .{ .config = config },
        else => {
            ctx.err("Failed to load config from '{s}': {s}\n", .{ path, @errorName(err) });
            return error.Reported;
        },
    };
    const document = toml.Document.parse(text) catch |err| {
        ctx.err("Failed to parse config from '{s}': {s}\n", .{ path, @errorName(err) });
        return error.Reported;
    };
    errdefer document.deinit();
    if (document.diagnostic()) |diagnostic| {
        ctx.err("Failed to parse config from '{s}': {s}\n", .{ path, diagnostic });
        return error.Reported;
    }
    readConfig(ctx.allocator, &config, document.root()) catch |err| {
        ctx.err("Failed to parse config from '{s}': {s}\n", .{ path, @errorName(err) });
        return error.Reported;
    };
    return .{ .config = config, .document = document };
}

fn readConfig(allocator: Allocator, config: *Config, root: toml.Datum) !void {
    inline for (.{ "youtube_dir", "podcast_dir", "default_youtube_template", "default_podcast_template" }) |name| {
        if (root.get(name)) |datum| {
            const value = try datum.string();
            if (std.mem.endsWith(u8, name, "_template") or model.trim(value).len != 0) @field(config, name) = value;
        }
    }
    if (root.get("targets")) |datum| config.targets = try readTargets(allocator, datum);
    config.yt_dlp_options = if (root.get("yt_dlp_options")) |value| .{ .configured = value } else .unset;
    config.podcast_dl_options = if (root.get("podcast_dl_options")) |value| .{ .configured = value } else .unset;
}

fn readTargets(allocator: Allocator, datum: toml.Datum) !model.Targets {
    const table = try datum.table();
    var targets: model.Targets = .empty;
    errdefer targets.deinit(allocator);
    for (0..table.keys()) |i| {
        const entry = table.at(i);
        _ = try entry.table();
        const values = try (entry.get("urls") orelse return error.MissingTargetUrls).array();
        const urls = try allocator.alloc([]const u8, values.len);
        for (urls, values) |*url, value| url.* = try (toml.Datum{ .value = value }).string();
        try targets.put(allocator, table.key(i), .{
            .urls = urls,
            .source = if (entry.get("source")) |value| try value.string() else "auto",
            .subdir = if (entry.get("subdir")) |value| try value.boolean() else false,
            .output_template = if (entry.get("output_template")) |value| try value.string() else null,
        });
    }
    return targets;
}

pub fn save(ctx: Context, path: []const u8, config: Config, replace: bool) !void {
    saveFile(ctx, path, config, replace) catch |err| {
        if (!replace and err == error.PathAlreadyExists) return err;
        ctx.err("Failed to save config to '{s}': {s}\n", .{ path, @errorName(err) });
        return error.Reported;
    };
}

fn saveFile(ctx: Context, path: []const u8, config: Config, replace: bool) !void {
    const cwd = std.Io.Dir.cwd();
    const destination = if (replace) cwd.realPathFileAlloc(ctx.io, path, ctx.allocator) catch |err| switch (err) {
        error.FileNotFound => path,
        else => return err,
    } else path;
    if (std.fs.path.dirname(destination)) |parent| try cwd.createDirPath(ctx.io, parent);
    var options: std.Io.Dir.CreateFileAtomicOptions = .{ .replace = replace };
    if (replace) {
        if (cwd.statFile(ctx.io, destination, .{})) |stat| {
            if (stat.kind != .file) return error.ExpectedConfigFile;
            options.permissions = stat.permissions;
        } else |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        }
    }
    var file = try cwd.createFileAtomic(ctx.io, destination, options);
    defer file.deinit(ctx.io);
    var buffer: [4096]u8 = undefined;
    var output = file.file.writer(ctx.io, &buffer);
    const writer = &output.interface;
    inline for (.{ "youtube_dir", "podcast_dir", "default_youtube_template", "default_podcast_template" }) |name| {
        try writer.writeAll(name ++ " = ");
        try toml.quote(writer, @field(config, name));
        try writer.writeByte('\n');
    }
    inline for (.{ "yt_dlp_options", "podcast_dl_options" }) |name| {
        const value = @field(config, name);
        if (value != .unset) {
            try writer.writeAll(name ++ " = ");
            try value.write(writer);
            try writer.writeByte('\n');
        }
    }
    try writeTargets(ctx.allocator, writer, config.targets);
    try writer.flush();
    if (replace) try file.replace(ctx.io) else try file.link(ctx.io);
}

fn writeTargets(allocator: Allocator, writer: *std.Io.Writer, targets: model.Targets) !void {
    if (targets.count() == 0) return writer.writeAll("\n[targets]\n");
    for (try model.sortedNames(allocator, targets)) |name| {
        const target = targets.get(name).?;
        try writer.writeAll("\n[targets.");
        try toml.writeKey(writer, name);
        try writer.writeAll("]\nurls = ");
        try toml.writeStrings(writer, target.urls);
        try writer.writeAll("\nsource = ");
        try toml.quote(writer, target.source);
        try writer.writeByte('\n');
        if (target.subdir) try writer.writeAll("subdir = true\n");
        if (target.output_template) |value| {
            try writer.writeAll("output_template = ");
            try toml.quote(writer, value);
            try writer.writeByte('\n');
        }
    }
}

pub const TargetSelection = struct {
    targets: model.Targets,
    names: []const []const u8,

    pub fn jsonStringify(self: TargetSelection, json: *std.json.Stringify) !void {
        try json.beginObject();
        for (self.names) |name| {
            try json.objectField(name);
            try json.write(self.targets.get(name).?);
        }
        try json.endObject();
    }
};

pub fn show(ctx: Context, config: Config, property: Property, json: bool) !void {
    switch (property) {
        inline .youtube_dir, .podcast_dir, .default_youtube_template, .default_podcast_template => |tag| {
            const field = @tagName(tag);
            const value = @field(config, field);
            if (json) {
                var object: std.json.ObjectMap = .empty;
                try object.put(ctx.allocator, field, .{ .string = value });
                ctx.json(std.json.Value{ .object = object });
            } else ctx.out("{s}\n", .{value});
        },
        inline .yt_dlp_options, .podcast_dl_options => |tag| {
            const options = @field(config, @tagName(tag));
            if (json) {
                ctx.json(options);
            } else {
                var buffer: [4096]u8 = undefined;
                var writer = std.Io.File.stdout().writerStreaming(ctx.io, &buffer);
                try options.write(&writer.interface);
                try writer.interface.writeByte('\n');
                try writer.interface.flush();
            }
        },
        .targets => {
            if (json) {
                ctx.json(TargetSelection{ .targets = config.targets, .names = try model.sortedNames(ctx.allocator, config.targets) });
            } else {
                var buffer: [4096]u8 = undefined;
                var writer = std.Io.File.stdout().writerStreaming(ctx.io, &buffer);
                var text: std.Io.Writer.Allocating = .init(ctx.allocator);
                try writeTargets(ctx.allocator, &text.writer, config.targets);
                try writer.interface.writeAll(std.mem.trimStart(u8, text.written(), "\n"));
                try writer.interface.writeByte('\n');
                try writer.interface.flush();
            }
        },
        .all => {
            if (json) {
                ctx.json(ConfigJson{ .config = config, .names = try model.sortedNames(ctx.allocator, config.targets) });
            } else {
                ctx.out("youtube_dir: {s}\npodcast_dir: {s}\ndefault_youtube_template: {s}\ndefault_podcast_template: {s}\ntargets: {d}\nyt_dlp_options: {s}\npodcast_dl_options: {s}\n", .{
                    config.youtube_dir,                                                 config.podcast_dir,     config.default_youtube_template,
                    config.default_podcast_template,                                    config.targets.count(), if (config.yt_dlp_options == .unset) "unset" else "configured",
                    if (config.podcast_dl_options == .unset) "unset" else "configured",
                });
            }
        },
    }
}

const ConfigJson = struct {
    config: Config,
    names: []const []const u8,

    pub fn jsonStringify(self: ConfigJson, json: *std.json.Stringify) !void {
        try json.beginObject();
        inline for (.{ "youtube_dir", "podcast_dir", "default_youtube_template", "default_podcast_template" }) |key| {
            try json.objectField(key);
            try json.write(@field(self.config, key));
        }
        try json.objectField("targets");
        try json.write(TargetSelection{ .targets = self.config.targets, .names = self.names });
        inline for (.{ "yt_dlp_options", "podcast_dl_options" }) |key| {
            const value = @field(self.config, key);
            if (value != .unset) {
                try json.objectField(key);
                try json.write(value);
            }
        }
        try json.endObject();
    }
};

pub fn set(ctx: Context, path: []const u8, config: Config, property: Property, value: []const u8) !void {
    var updated = config;
    var document: ?toml.Document = null;
    defer if (document) |parsed| parsed.deinit();
    const trimmed = model.trim(value);
    switch (property) {
        .all => {
            ctx.err("The 'set' action requires a specific property.\n", .{});
            return error.Reported;
        },
        inline .youtube_dir, .podcast_dir => |field| {
            if (trimmed.len == 0) {
                ctx.err("{s} requires a value.\n", .{@tagName(field)});
                return error.Reported;
            }
            @field(updated, @tagName(field)) = trimmed;
        },
        inline .default_youtube_template, .default_podcast_template => |field| {
            @field(updated, @tagName(field)) = value;
        },
        .targets => {
            updated.targets = if (trimmed.len == 0) .empty else targets: {
                document = try toml.Document.parse(value);
                if (document.?.diagnostic()) |diagnostic| {
                    ctx.err("targets must be a TOML table: {s}\n", .{diagnostic});
                    return error.Reported;
                }
                const datum = document.?.root().get("targets") orelse {
                    ctx.err("targets must be a TOML table: missing 'targets'.\n", .{});
                    return error.Reported;
                };
                break :targets readTargets(ctx.allocator, datum) catch |err| {
                    ctx.err("targets must be a TOML table: {s}\n", .{@errorName(err)});
                    return error.Reported;
                };
            };
        },
        inline .yt_dlp_options, .podcast_dl_options => |field| {
            @field(updated, @tagName(field)) = if (trimmed.len == 0) .unset else options: {
                document = try toml.Document.parse(try std.fmt.allocPrint(ctx.allocator, "value = {s}", .{value}));
                if (document.?.diagnostic()) |diagnostic| {
                    ctx.err("value must be valid TOML: {s}\n", .{diagnostic});
                    return error.Reported;
                }
                const root = document.?.root();
                if ((try root.table()).keys() != 1) {
                    ctx.err("value must be a TOML array of strings.\n", .{});
                    return error.Reported;
                }
                const parsed: Options = .{ .configured = root.get("value").? };
                var args: model.TextList = .empty;
                try parsed.append(ctx, &args, "value");
                break :options parsed;
            };
        },
    }
    try save(ctx, path, updated, true);
    ctx.out("Updated config.\n", .{});
}

test "read legacy TOML and write sorted target keys" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const document = try toml.Document.parse(
        \\yt_dlp_options = []
        \\[targets.z]
        \\urls = []
        \\[targets."a.b"]
        \\urls = [
        \\  "https://example.com/feed.xml", # existing comment
        \\]
    );
    defer document.deinit();
    try std.testing.expect(document.diagnostic() == null);
    const root = document.root();
    try std.testing.expectEqual(@as(usize, 0), (try root.get("yt_dlp_options").?.array()).len);
    const targets = try readTargets(allocator, root.get("targets").?);
    try std.testing.expectEqual(@as(usize, 0), targets.get("z").?.urls.len);
    try std.testing.expectEqual(model.Source.podcast, targets.get("a.b").?.sourceType());
    var text: std.Io.Writer.Allocating = .init(allocator);
    try writeTargets(allocator, &text.writer, targets);
    try std.testing.expect(std.mem.indexOf(u8, text.written(), "[targets.\"a.b\"]").? <
        std.mem.indexOf(u8, text.written(), "[targets.z]").?);
}
