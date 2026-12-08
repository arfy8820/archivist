const std = @import("std");
const builtin = @import("builtin");
const cli_module = @import("cli.zig");
const config_module = @import("config.zig");
const Context = @import("context.zig");
const download = @import("download.zig");
const Input = @import("input.zig").Input;
const label_module = @import("label.zig");
const model = @import("model.zig");
const process = @import("process.zig");
const c = @import("c");

const Cli = cli_module.Cli;
const Config = config_module.Config;
const Target = model.Target;
const Source = model.Source;
const version = @import("build_options").version;

pub fn main(init: std.process.Init) u8 {
    const ctx: Context = .{ .allocator = init.arena.allocator(), .io = init.io, .env = init.environ_map };
    const args = init.minimal.args.toSlice(ctx.allocator) catch |err| return unexpected(ctx, err);
    _ = c.setlocale(c.LC_CTYPE, "");
    const parsed = cli_module.parse(ctx, args[1..]) catch |err| switch (err) {
        error.InvalidArguments => return 2,
        error.ConfigActionRequired => {
            ctx.err("{s}", .{@import("help.zig").config});
            return 2;
        },
        else => return unexpected(ctx, err),
    };
    return switch (parsed) {
        .help => |help| show: {
            ctx.out("{s}", .{help});
            break :show 0;
        },
        .cli => |cli| run(ctx, cli) catch |err| switch (err) {
            error.Reported => 1,
            error.PromptCanceled => canceled: {
                ctx.out("\n", .{});
                break :canceled 130;
            },
            else => unexpected(ctx, err),
        },
    };
}

fn unexpected(ctx: Context, err: anyerror) u8 {
    ctx.err("Archivist: {s}\n", .{@errorName(err)});
    return 1;
}

fn run(ctx: Context, cli: Cli) !u8 {
    if (cli.version) {
        if (cli.json) ctx.json(.{ .version = version }) else ctx.out("archivist version {s}\n", .{version});
        return 0;
    }
    const command = cli.command orelse {
        if (cli.config_file) |path| {
            try createConfig(ctx, path, true);
        } else {
            ctx.out("archivist version {s}\nuse -h or --help for usage information.\n", .{version});
        }
        return 0;
    };
    const path = cli.config_file orelse try config_module.defaultPath(ctx);
    if (command == .edit) return edit(ctx, path);

    if (cli.verbose) ctx.out("Loading config from {s}\n", .{path});
    const loaded = try config_module.load(ctx, path);
    defer loaded.deinit();
    const config = loaded.config;
    const args = cli.positionals.items;
    const first = if (args.len != 0) args[0] else null;

    if (cli.all and first != null) {
        ctx.err("Use either '{s} --all' or '{s} <name>', not both.\n", .{ @tagName(command), @tagName(command) });
        return 2;
    }
    switch (command) {
        .list => try list(ctx, cli, config, try selectTargets(ctx, config, first)),
        .add => return add(ctx, cli, path, config),
        .remove => return remove(ctx, cli, path, config, first.?),
        .sync => return sync(ctx, cli, config, first),
        .probe => {
            const name = first.?;
            const target = try lookup(ctx, config, name);
            const source = @tagName(target.sourceType());
            if (cli.json) ctx.json(.{ .name = name, .source = source, .url = target.primaryUrl() }) else ctx.out("{s}\n", .{source});
        },
        .info => return info(ctx, cli, try lookup(ctx, config, first.?)),
        .show, .set => {
            const property = config_module.Property.parse(first orelse "") orelse {
                const unknown = try std.ascii.allocLowerString(ctx.allocator, model.trim(first.?));
                ctx.err("Unknown config property: {s}\n", .{unknown});
                return 1;
            };
            if (command == .show) {
                try config_module.show(ctx, config, property, cli.json);
            } else {
                try config_module.set(ctx, path, config, property, try std.mem.join(ctx.allocator, " ", args[1..]));
            }
        },
        .config, .edit => unreachable,
    }
    return 0;
}

fn createConfig(ctx: Context, path: []const u8, report_existing: bool) !void {
    const already_exists = try config_module.exists(ctx, path);
    if (!already_exists) {
        if (config_module.save(ctx, path, try Config.defaults(ctx), false)) |_| {
            ctx.out("Created new default config at '{s}'.\n", .{path});
            return;
        } else |err| {
            if (err != error.PathAlreadyExists) return err;
        }
    }
    if (report_existing) ctx.out("Config already exists at '{s}'.\n", .{path});
}

fn edit(ctx: Context, path: []const u8) !u8 {
    try createConfig(ctx, path, false);
    ctx.out("Opening config '{s}'.\n", .{path});
    const editor = ctx.nonemptyEnv("VISUAL") orelse ctx.nonemptyEnv("EDITOR");
    const argv: []const []const u8 = if (editor) |command| &.{ command, path } else switch (builtin.os.tag) {
        .macos => &.{ "open", "-t", path },
        .windows => &.{ "notepad.exe", path },
        else => &.{ "xdg-open", path },
    };
    const command_name = if (editor == null and builtin.os.tag == .macos) "open -t" else argv[0];
    const code = process.runEditor(ctx, argv) catch |err| {
        ctx.err("Failed to run editor '{s}': {s}\n", .{ command_name, @errorName(err) });
        return 1;
    };
    if (code == 0) return 0;
    ctx.err("Editor command '{s}' exited with status {d}.\n", .{ command_name, code });
    return 1;
}

fn lookup(ctx: Context, config: Config, name: []const u8) !Target {
    return config.targets.get(name) orelse {
        ctx.err("No entry found for label '{s}'.\n", .{name});
        return error.Reported;
    };
}

fn selectTargets(ctx: Context, config: Config, name: ?[]const u8) ![]const []const u8 {
    if (name) |key| {
        _ = try lookup(ctx, config, key);
        return ctx.allocator.dupe([]const u8, &.{key});
    }
    return model.sortedNames(ctx.allocator, config.targets);
}

fn list(ctx: Context, cli: Cli, config: Config, names: []const []const u8) !void {
    if (cli.json) {
        ctx.json(config_module.TargetSelection{ .targets = config.targets, .names = names });
        return;
    }
    ctx.out("Default templates\n  YouTube: {s}\n  Podcast: {s}\n\n", .{ config.default_youtube_template, config.default_podcast_template });
    if (names.len == 0) ctx.out("No archive mappings configured.\n", .{});
    for (names) |name| {
        const target = config.targets.get(name).?;
        ctx.out("{s}\n  inferred source: {s}\n  Requested source: {s}\n", .{ name, @tagName(target.sourceType()), target.source });
        if (target.urls.len == 0) ctx.out("  URLs: none\n", .{});
        for (target.urls) |url| ctx.out("  URL: {s}\n", .{url});
        if (target.subdir) ctx.out("  Subdir: {s}\n", .{name});
        if (target.output_template) |template| ctx.out("  Output: {s}\n", .{template}) else ctx.out("  Output: default\n", .{});
    }
}

fn remove(ctx: Context, cli: Cli, path: []const u8, config: Config, name: []const u8) !u8 {
    var updated = config;
    const source = if (updated.targets.get(name)) |target| target.sourceType() else .youtube;
    const removed = updated.targets.orderedRemove(name);
    try config_module.save(ctx, path, updated, true);
    if (removed) {
        ctx.out("Removed mapping '{s}'.\n", .{name});
    } else {
        ctx.out("No mapping found for '{s}'. Config unchanged.\n", .{name});
    }
    if (!cli.delete_archive) return 0;
    const directory = try model.joinPath(ctx.allocator, config.directory(source), name);
    const archive = try download.archivePath(ctx.allocator, directory, source);
    std.Io.Dir.cwd().deleteFile(ctx.io, archive) catch |err| {
        if (err == error.FileNotFound) {
            ctx.out("Archive file '{s}' did not exist.\n", .{archive});
        } else {
            ctx.err("Failed to remove archive file '{s}': {s}\n", .{ archive, @errorName(err) });
        }
        return 1;
    };
    ctx.out("Removed archive file '{s}'.\n", .{archive});
    return 0;
}

fn add(ctx: Context, cli: Cli, path: []const u8, config: Config) !u8 {
    var updated = config;
    var buffer: [4096]u8 = undefined;
    const stdin = std.Io.File.stdin();
    var reader = stdin.readerStreaming(ctx.io, &buffer);
    var input: Input = .{ .ctx = ctx, .reader = &reader.interface, .interactive = stdin.isTty(ctx.io) catch false };
    defer input.deinit();
    var urls: model.TextList = .empty;
    for (cli.urls.items) |url| {
        const trimmed = model.trim(url);
        if (trimmed.len != 0) try urls.append(ctx.allocator, trimmed);
    }
    if (urls.items.len == 0) {
        try urls.append(ctx.allocator, try input.required("URL: "));
        while (try input.confirm("Add another URL to this target? [y/N]: ")) {
            try urls.append(ctx.allocator, try input.required("URL: "));
        }
    }
    const url = urls.items[0];
    const type_arg = model.trim(cli.source_type orelse "auto");
    const requested_source = if (std.ascii.eqlIgnoreCase(type_arg, "auto")) null else Source.parse(type_arg) orelse {
        ctx.err("Unknown target type. Use 'auto', 'youtube', or 'podcast'.\n", .{});
        return 2;
    };
    const source = requested_source orelse Source.infer(url);
    const given_template = model.trim(cli.output orelse "");
    const default_template = config.template(source);
    const output_template = if (given_template.len > 0) given_template else template: {
        const candidate = model.trim((try input.prompt("Output template: ", default_template)) orelse "");
        break :template if (candidate.len != 0 and !model.eql(u8, candidate, default_template)) candidate else null;
    };

    if (source == .youtube) try expandPlaylists(ctx, &input, &urls, cli.include_all);

    const name_arg = model.trim(cli.label orelse "");
    const name = if (name_arg.len > 0)
        try label_module.sanitize(ctx.allocator, name_arg)
    else
        try resolveLabel(ctx, &input, cli.verbose, source, url);
    if (name.len == 0) {
        ctx.err("Label cannot be empty.\n", .{});
        return 1;
    }
    const subdir = cli.subdir or try input.confirm("Store target in subdirectory? [y/N]: ");
    try updated.targets.put(ctx.allocator, name, .{
        .urls = urls.items,
        .source = if (requested_source) |specified| @tagName(specified) else "auto",
        .subdir = subdir,
        .output_template = output_template,
    });
    try config_module.save(ctx, path, updated, true);
    ctx.out("Added mapping '{s}'.\n", .{name});
    return 0;
}

fn expandPlaylists(ctx: Context, input: *Input, urls: *model.TextList, include_all: bool) !void {
    const count = urls.items.len;
    for (0..count) |i| {
        const base = model.playlistBase(urls.items[i]) orelse continue;
        for (urls.items) |existing| {
            if (std.ascii.eqlIgnoreCase(model.normalizeUrl(existing), base)) break;
        } else {
            if (!include_all) {
                const prompt = try std.fmt.allocPrintSentinel(ctx.allocator, "Also add '{s}' to capture videos not in a playlist? [y/N]: ", .{base}, 0);
                if (!try input.confirm(prompt)) continue;
            }
            try urls.append(ctx.allocator, base);
        }
    }
}

fn probeFailure(ctx: Context, source: Source) void {
    const tool = if (source == .youtube) "yt-dlp" else "podcast";
    ctx.err("Could not probe {s} label automatically.\n", .{tool});
}

fn probeSuggestion(ctx: Context, source: Source, result: process.Result) ?[]const u8 {
    if (result.code != 0) {
        probeFailure(ctx, source);
        if (model.trim(result.stderr).len > 0) ctx.err("{s}\n", .{result.stderr});
        return null;
    }
    switch (source) {
        .youtube => {
            const parsed = std.json.parseFromSliceLeaky(download.ProbeInfo, ctx.allocator, result.stdout, .{
                .ignore_unknown_fields = true,
            }) catch |err| {
                probeFailure(ctx, source);
                ctx.err("Failed to parse yt-dlp metadata: {s}\n", .{@errorName(err)});
                return null;
            };
            return parsed.suggestion();
        },
        .podcast => {
            var lines = std.mem.splitScalar(u8, result.stdout, '\n');
            while (lines.next()) |line| {
                const title = model.trim(line);
                if (title.len != 0) return title;
            }
            probeFailure(ctx, source);
            ctx.err("podcast-dl --info did not return a podcast title.\n", .{});
            return null;
        },
    }
}

fn resolveLabel(ctx: Context, input: *Input, verbose: bool, source: Source, url: []const u8) ![]const u8 {
    const youtube = download.probeArgs(url);
    const podcast = download.podcastInfoArgs(url);
    const argv: []const []const u8 = switch (source) {
        .youtube => &youtube,
        .podcast => &podcast,
    };
    switch (source) {
        .youtube => ctx.out("No label supplied. Probing yt-dlp for metadata...\n", .{}),
        .podcast => ctx.out("No label supplied. Probing podcast-dl for feed info...\n", .{}),
    }
    if (verbose) ctx.out("Running: {s}\n", .{try process.formatCommand(ctx.allocator, argv)});
    const suggestion = if (process.capture(ctx, argv)) |result|
        probeSuggestion(ctx, source, result)
    else |err| failed: {
        probeFailure(ctx, source);
        ctx.err("{s}\n", .{@errorName(err)});
        break :failed null;
    };
    if (suggestion) |value| {
        const initial = try label_module.sanitize(ctx.allocator, value);
        const answer = model.trim((try input.prompt("Label: ", initial)) orelse "");
        return if (answer.len == 0) initial else label_module.sanitize(ctx.allocator, answer);
    }
    return label_module.sanitize(ctx.allocator, try input.required("Label: "));
}

fn info(ctx: Context, cli: Cli, target: Target) !u8 {
    const youtube = download.youtubeInfoArgs(target.primaryUrl());
    const podcast = download.podcastInfoArgs(target.primaryUrl());
    const argv: []const []const u8 = switch (target.sourceType()) {
        .youtube => &youtube,
        .podcast => &podcast,
    };
    if (cli.verbose) ctx.out("Running: {s}\n", .{try process.formatCommand(ctx.allocator, argv)});
    const result = process.capture(ctx, argv) catch |err| {
        ctx.err("Failed to run {s}: {s}\n", .{ argv[0], @errorName(err) });
        return 1;
    };
    if (result.stdout.len != 0) ctx.out("{s}{s}", .{ result.stdout, newlineIfMissing(result.stdout) });
    if (result.stderr.len != 0) ctx.err("{s}{s}", .{ result.stderr, newlineIfMissing(result.stderr) });
    return result.code;
}

fn newlineIfMissing(text: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, text, "\n")) "" else "\n";
}

fn sync(ctx: Context, cli: Cli, config: Config, name: ?[]const u8) !u8 {
    for ([_][]const u8{ config.youtube_dir, config.podcast_dir }) |dir| {
        ensureSyncDirectory(ctx, dir) catch |err| {
            ctx.err("Failed to create directories under '{s}': {s}\n", .{ dir, @errorName(err) });
            return 1;
        };
    }
    const names = try selectTargets(ctx, config, name);
    if (names.len == 0) ctx.out("No archive mappings configured.\n", .{});
    var final_code: u8 = 0;
    for (names) |key| {
        var arena = std.heap.ArenaAllocator.init(ctx.allocator);
        defer arena.deinit();
        var target_ctx = ctx;
        target_ctx.allocator = arena.allocator();
        const code = syncTarget(target_ctx, cli, config, key, config.targets.get(key).?) catch |err|
            if (err == error.Reported) 1 else return err;
        if (code != 0) final_code = code;
    }
    return final_code;
}

fn ensureSyncDirectory(ctx: Context, path: []const u8) !void {
    try model.validatePath(path);
    try std.Io.Dir.cwd().createDirPath(ctx.io, path);
}

fn syncTarget(ctx: Context, cli: Cli, config: Config, name: []const u8, target: Target) !u8 {
    const directory = try model.joinPath(ctx.allocator, config.directory(target.sourceType()), name);
    const argv = try download.syncArgs(ctx, config, name, target, directory);
    const command_line = try process.formatCommand(ctx.allocator, argv);
    ctx.out("Syncing '{s}'...\n", .{name});
    if (cli.verbose) ctx.out("Running: {s}\n", .{command_line});
    const path = try model.joinPath(ctx.allocator, directory, "sync.log");
    const result = process.logged(ctx, argv, path, command_line) catch |err| {
        ctx.err("Failed to run {s}: {s}\n", .{ argv[0], @errorName(err) });
        return 1;
    };
    if (cli.verbose) ctx.out("Wrote log to {s}\n", .{path});
    if (result.code == 0) {
        ctx.out("Sync succeeded for '{s}'.\n", .{name});
    } else {
        ctx.err("Warning: Sync for '{s}' returned with exit code {d}.\n", .{ name, result.code });
        if (model.trim(result.stderr).len != 0) ctx.err("{s}\n", .{result.stderr});
    }
    return result.code;
}

test {
    _ = config_module;
    _ = download;
    _ = label_module;
    _ = model;
    _ = process;
}
