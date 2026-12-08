const std = @import("std");
const builtin = @import("builtin");
const Context = @import("context.zig");
const trim = @import("model.zig").trim;
const c = @import("c");

const Terminal = if (builtin.os.tag == .macos) EditLine else Readline;

const EditLine = struct {
    editor: ?*c.EditLine = null,
    history: ?*c.History = null,
    message: [*:0]const u8 = "",
    initial: ?[*:0]const u8 = null,

    fn deinit(self: *EditLine) void {
        if (self.editor) |editor| c.el_end(editor);
        if (self.history) |history| c.history_end(history);
    }

    fn state(editor: ?*c.EditLine) *EditLine {
        var data: ?*anyopaque = null;
        _ = c.el_get(editor, c.EL_CLIENTDATA, &data);
        return @ptrCast(@alignCast(data.?));
    }

    fn showPrompt(editor: ?*c.EditLine) callconv(.c) [*c]const u8 {
        return state(editor).message;
    }

    fn insertInitial(editor: ?*c.EditLine, _: c_int) callconv(.c) u8 {
        const self = state(editor);
        const text = self.initial orelse return c.CC_NORM;
        self.initial = null;
        return if (c.el_insertstr(editor, text) == 0) c.CC_REFRESH else c.CC_ERROR;
    }

    fn init(self: *EditLine) !void {
        const editor = c.el_init("archivist", c.stdin(), c.stdout(), c.stderr()) orelse return error.LineEditingUnavailable;
        errdefer c.el_end(editor);
        const history = c.history_init() orelse return error.LineEditingUnavailable;
        errdefer c.history_end(history);
        var event: c.HistEvent = undefined;
        if (c.history(history, &event, c.H_SETSIZE, @as(c_int, 100)) < 0 or
            c.el_set(editor, c.EL_HIST, &c.history, history) < 0 or
            c.el_set(editor, c.EL_EDITOR, @as([*:0]const u8, "emacs")) < 0 or
            c.el_set(editor, c.EL_SIGNAL, @as(c_int, 1)) < 0 or
            c.el_set(editor, c.EL_CLIENTDATA, self) < 0 or
            c.el_set(editor, c.EL_PROMPT, &showPrompt) < 0 or
            c.el_set(editor, c.EL_ADDFN, @as([*:0]const u8, "archivist-prefill"), @as([*:0]const u8, "Insert initial text"), &insertInitial) < 0 or
            c.el_set(editor, c.EL_BIND, @as([*:0]const u8, "^]"), @as([*:0]const u8, "archivist-prefill"), @as(?[*:0]const u8, null)) < 0)
        {
            return error.LineEditingUnavailable;
        }
        self.editor = editor;
        self.history = history;
    }

    fn read(self: *EditLine, allocator: std.mem.Allocator, message: [:0]const u8, initial: ?[]const u8) ![]const u8 {
        if (self.editor == null) try self.init();
        const editor = self.editor.?;
        self.message = message.ptr;
        const prefill = if (initial) |value| try allocator.dupeSentinel(u8, value, 0) else null;
        defer if (prefill) |value| allocator.free(value);
        if (prefill) |value| {
            self.initial = value.ptr;
            // Queue the editor command immediately before reading, so insertion is literal.
            c.el_push(editor, "\x1d");
        }
        defer self.initial = null;
        var count: c_int = 0;
        const line = c.el_gets(editor, &count);
        if (line == null or count <= 0) return error.PromptCanceled;
        const text = std.mem.trimEnd(u8, std.mem.span(line), "\r\n");
        if (trim(text).len > 0) {
            var event: c.HistEvent = undefined;
            _ = c.history(self.history, &event, c.H_ENTER, line);
        }
        return allocator.dupe(u8, text);
    }
};

const Readline = struct {
    extern "c" fn readline(prompt: [*:0]const u8) ?[*:0]u8;
    extern "c" fn add_history(line: [*:0]const u8) void;
    extern "c" fn rl_insert_text(text: [*:0]const u8) c_int;
    extern "c" var rl_startup_hook: ?*const fn () callconv(.c) c_int;

    // Readline exposes its startup hook as a process-wide callback.
    var initial_text: ?[*:0]const u8 = null;

    fn prefill() callconv(.c) c_int {
        if (initial_text) |text| _ = rl_insert_text(text);
        return 0;
    }

    fn deinit(_: *Readline) void {}

    fn read(_: *Readline, allocator: std.mem.Allocator, message: [:0]const u8, initial: ?[]const u8) (std.mem.Allocator.Error || error{ PromptCanceled, LineEditingUnavailable })![]const u8 {
        const initial_line = if (initial) |value| try allocator.dupeSentinel(u8, value, 0) else null;
        defer if (initial_line) |value| allocator.free(value);
        initial_text = if (initial_line) |value| value.ptr else null;
        defer initial_text = null;
        const previous_hook = rl_startup_hook;
        defer rl_startup_hook = previous_hook;
        rl_startup_hook = &prefill;
        const line = readline(message.ptr) orelse return error.PromptCanceled;
        defer c.free(line);
        const text = std.mem.span(line);
        if (trim(text).len > 0) add_history(line);
        return allocator.dupe(u8, text);
    }
};

pub const Input = struct {
    ctx: Context,
    reader: *std.Io.Reader,
    interactive: bool,
    terminal: Terminal = .{},

    pub fn deinit(self: *Input) void {
        if (@import("build_options").line_editing) self.terminal.deinit();
    }

    pub fn prompt(self: *Input, message: [:0]const u8, initial: ?[]const u8) !?[]const u8 {
        if (@import("build_options").line_editing and self.interactive) {
            if (self.terminal.read(self.ctx.allocator, message, initial)) |line| {
                return line;
            } else |err| switch (err) {
                error.LineEditingUnavailable => {},
                else => return err,
            }
        }

        if (self.interactive and initial != null and initial.?.len > 0) {
            self.ctx.out("{s}[{s}] ", .{ message, initial.? });
        } else {
            self.ctx.out("{s}", .{message});
        }
        var text: std.Io.Writer.Allocating = .init(self.ctx.allocator);
        defer text.deinit();
        const bytes = try self.reader.streamDelimiterEnding(&text.writer, '\n');
        _ = self.reader.takeByte() catch |err| switch (err) {
            error.EndOfStream => if (bytes == 0) {
                return if (self.interactive) error.PromptCanceled else null;
            },
            else => return err,
        };
        return std.mem.trimEnd(u8, try text.toOwnedSlice(), "\r");
    }

    pub fn required(self: *Input, message: [:0]const u8) ![]const u8 {
        while (try self.prompt(message, null)) |line| {
            const trimmed = trim(line);
            if (trimmed.len > 0) return trimmed;
        }
        return error.PromptCanceled;
    }

    pub fn confirm(self: *Input, message: [:0]const u8) !bool {
        const line = try self.prompt(message, null) orelse return false;
        return std.ascii.eqlIgnoreCase(trim(line), "y") or std.ascii.eqlIgnoreCase(trim(line), "yes");
    }
};
