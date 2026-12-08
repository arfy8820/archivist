const std = @import("std");
const Context = @import("context.zig");
const model = @import("model.zig");
const help = @import("help.zig");

pub const Command = enum {
    list,
    add,
    remove,
    sync,
    probe,
    info,
    config,
    show,
    set,
    edit,

    fn topLevel(word: []const u8) ?Command {
        const command = std.meta.stringToEnum(Command, word) orelse return null;
        return switch (command) {
            .show, .set, .edit => null,
            else => command,
        };
    }

    fn configAction(word: []const u8) ?Command {
        const command = std.meta.stringToEnum(Command, word) orelse return null;
        return switch (command) {
            .show, .set, .edit => command,
            else => null,
        };
    }

    fn usage(self: Command) []const u8 {
        return switch (self) {
            inline else => |command| @field(help, @tagName(command)),
        };
    }
};

pub const Cli = struct {
    command: ?Command = null,
    config_file: ?[]const u8 = null,
    json: bool = false,
    verbose: bool = false,
    version: bool = false,
    all: bool = false,
    subdir: bool = false,
    include_all: bool = false,
    delete_archive: bool = false,
    urls: model.TextList = .empty,
    label: ?[]const u8 = null,
    output: ?[]const u8 = null,
    source_type: ?[]const u8 = null,
    positionals: model.TextList = .empty,
};

pub const Parsed = union(enum) {
    cli: Cli,
    help: []const u8,
};

const Option = enum {
    config_file,
    json,
    verbose,
    version,
    all,
    subdir,
    include_all,
    delete_archive,
    url,
    label,
    output,
    source_type,
};

const Spec = struct {
    option: Option,
    long: []const u8,
    short: ?u8 = null,
    value: bool = false,
};

const global_options = [_]Spec{
    .{ .option = .config_file, .long = "config-file", .short = 'c', .value = true },
    .{ .option = .json, .long = "json", .short = 'j' },
    .{ .option = .verbose, .long = "verbose", .short = 'v' },
    .{ .option = .version, .long = "version" },
};
const all_option = [_]Spec{.{ .option = .all, .long = "all" }};
const remove_options = [_]Spec{.{ .option = .delete_archive, .long = "delete-archive" }};
const add_options = [_]Spec{
    .{ .option = .url, .long = "url", .value = true },
    .{ .option = .label, .long = "label", .value = true },
    .{ .option = .output, .long = "output", .value = true },
    .{ .option = .source_type, .long = "type", .value = true },
    .{ .option = .subdir, .long = "subdir" },
    .{ .option = .include_all, .long = "include-all" },
};

fn options(command: ?Command) []const Spec {
    return switch (command orelse return &global_options) {
        .list, .sync => &all_option,
        .remove => &remove_options,
        .add => &add_options,
        else => &.{},
    };
}

fn badArgument(ctx: Context, command: ?Command, message: []const u8, argument: []const u8) error{InvalidArguments} {
    const text = if (command) |value| value.usage() else help.root;
    var lines = std.mem.splitScalar(u8, text, '\n');
    ctx.err("error: {s} '{s}'\n", .{ message, argument });
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "Usage:")) {
            ctx.err("\n{s}\n", .{line});
            break;
        }
    }
    ctx.err("\nFor more information, try '--help'.\n", .{});
    return error.InvalidArguments;
}

fn apply(ctx: Context, cli: *Cli, seen: *std.EnumSet(Option), spec: Spec, value: ?[]const u8) !void {
    if (spec.option != .url and seen.contains(spec.option))
        return badArgument(ctx, cli.command, "the argument cannot be used multiple times:", spec.long);
    seen.insert(spec.option);
    if (spec.value and value == null) return badArgument(ctx, cli.command, "a value is required for", spec.long);
    if (!spec.value and value != null) return badArgument(ctx, cli.command, "unexpected value for", spec.long);

    switch (spec.option) {
        .url => try cli.urls.append(ctx.allocator, value.?),
        .config_file => cli.config_file = value,
        .label => cli.label = value,
        .source_type => cli.source_type = value,
        .output => cli.output = value,
        .json => cli.json = true,
        .verbose => cli.verbose = true,
        .version => cli.version = true,
        .all => cli.all = true,
        .subdir => cli.subdir = true,
        .include_all => cli.include_all = true,
        .delete_archive => cli.delete_archive = true,
    }
}

fn takeValue(args: []const [:0]const u8, index: *usize) ?[]const u8 {
    if (index.* + 1 >= args.len) return null;
    const next = args[index.* + 1];
    if (next.len > 1 and next[0] == '-') return null;
    index.* += 1;
    return next;
}

fn helpCommand(ctx: Context, command: ?Command, args: []const [:0]const u8) !Parsed {
    var current = command;
    for (args) |arg| {
        current = (if (current == null)
            Command.topLevel(arg)
        else if (current == .config)
            Command.configAction(arg)
        else
            null) orelse return badArgument(ctx, current, "unrecognized subcommand", arg);
    }
    return .{ .help = if (current) |value| value.usage() else help.root };
}

pub fn parse(ctx: Context, args: []const [:0]const u8) !Parsed {
    var cli: Cli = .{};
    var seen: std.EnumSet(Option) = .{};
    var positional_only = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const word = args[i];
        if (!positional_only and model.eql(u8, word, "--")) {
            positional_only = true;
            continue;
        }
        if (!positional_only and std.mem.startsWith(u8, word, "--")) {
            var parts = std.mem.splitScalar(u8, word[2..], '=');
            const name = parts.first();
            const inline_value = parts.rest();
            const has_value = name.len != word.len - 2;
            if (model.eql(u8, name, "help") and !has_value)
                return .{ .help = if (cli.command) |command| command.usage() else help.root };
            for (options(cli.command)) |spec| {
                if (!model.eql(u8, name, spec.long)) continue;
                const value = if (has_value) inline_value else if (spec.value) takeValue(args, &i) else null;
                try apply(ctx, &cli, &seen, spec, value);
                break;
            } else return badArgument(ctx, cli.command, "unexpected argument", word);
            continue;
        }
        if (!positional_only and word.len > 1 and word[0] == '-') {
            var short_index: usize = 1;
            while (short_index < word.len) : (short_index += 1) {
                const short = word[short_index];
                if (short == 'h') return .{ .help = if (cli.command) |command| command.usage() else help.summary };
                for (options(cli.command)) |spec| {
                    if (spec.short != short) continue;
                    const rest = word[short_index + 1 ..];
                    const value = if (!spec.value) null else if (rest.len > 0)
                        if (rest[0] == '=') rest[1..] else rest
                    else
                        takeValue(args, &i);
                    try apply(ctx, &cli, &seen, spec, value);
                    if (spec.value) short_index = word.len;
                    break;
                } else return badArgument(ctx, cli.command, "unexpected argument", word);
            }
            continue;
        }

        if (cli.command == null or cli.command == .config) {
            if (!positional_only and model.eql(u8, word, "help")) return helpCommand(ctx, cli.command, args[i + 1 ..]);
            if (positional_only and cli.command == null) return badArgument(ctx, null, "unexpected argument", word);
            cli.command = (if (cli.command == null) Command.topLevel(word) else Command.configAction(word)) orelse
                return badArgument(ctx, cli.command, "unrecognized subcommand", word);
            continue;
        }

        const limit: usize = switch (cli.command.?) {
            .add, .edit => 0,
            .set => std.math.maxInt(usize),
            else => 1,
        };
        if (cli.positionals.items.len == limit) return badArgument(ctx, cli.command, "unexpected argument", word);
        try cli.positionals.append(ctx.allocator, word);
    }
    switch (cli.command orelse return .{ .cli = cli }) {
        .config => return error.ConfigActionRequired,
        .remove, .probe, .info, .set => |command| {
            if (cli.positionals.items.len == 0) return badArgument(ctx, command, "the following required argument was not provided:", if (command == .set) "<PROPERTY>" else "<NAME>");
        },
        else => {},
    }
    return .{ .cli = cli };
}
