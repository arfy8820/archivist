const std = @import("std");
const c = @import("c");

pub const Document = struct {
    result: c.toml_result_t,

    pub fn parse(text: []const u8) !Document {
        if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
        return .{ .result = c.toml_parse(text.ptr, std.math.cast(c_int, text.len) orelse return error.ConfigTooLarge) };
    }

    pub fn deinit(self: Document) void {
        c.toml_free(self.result);
    }

    pub fn root(self: Document) Datum {
        return .{ .value = self.result.toptab };
    }

    pub fn diagnostic(self: *const Document) ?[]const u8 {
        if (self.result.ok) return null;
        return std.mem.sliceTo(&self.result.errmsg, 0);
    }
};

pub const Datum = struct {
    value: c.toml_datum_t,

    pub fn get(self: Datum, key: [:0]const u8) ?Datum {
        const value = c.toml_get(self.value, key.ptr);
        return if (value.type == c.TOML_UNKNOWN) null else .{ .value = value };
    }

    pub fn string(self: Datum) ![]const u8 {
        if (self.value.type != c.TOML_STRING) return error.ExpectedString;
        return self.value.u.str.ptr[0..@intCast(self.value.u.str.len)];
    }

    pub fn boolean(self: Datum) !bool {
        if (self.value.type != c.TOML_BOOLEAN) return error.ExpectedBoolean;
        return self.value.u.boolean;
    }

    pub fn array(self: Datum) ![]const c.toml_datum_t {
        if (self.value.type != c.TOML_ARRAY) return error.ExpectedArray;
        if (self.value.u.arr.size == 0) return &.{};
        return self.value.u.arr.elem[0..@intCast(self.value.u.arr.size)];
    }

    pub fn table(self: Datum) !Table {
        if (self.value.type != c.TOML_TABLE) return error.ExpectedTable;
        return .{ .datum = self };
    }

    pub const Table = struct {
        datum: Datum,

        pub fn keys(self: Table) usize {
            return @intCast(self.datum.value.u.tab.size);
        }

        pub fn key(self: Table, index: usize) []const u8 {
            const tab = self.datum.value.u.tab;
            return tab.key[index][0..@intCast(tab.len[index])];
        }

        pub fn at(self: Table, index: usize) Datum {
            return .{ .value = self.datum.value.u.tab.value[index] };
        }
    };

    fn dateTime(self: Datum, buffer: []u8) []const u8 {
        const timestamp = self.value.u.ts;
        var writer: std.Io.Writer = .fixed(buffer);
        if (self.value.type != c.TOML_TIME) {
            writer.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u16, @intCast(timestamp.year)), @as(u16, @intCast(timestamp.month)), @as(u16, @intCast(timestamp.day)) }) catch unreachable;
        }
        if (self.value.type != c.TOML_DATE) {
            if (self.value.type != c.TOML_TIME) writer.writeByte('T') catch unreachable;
            writer.print("{d:0>2}:{d:0>2}:{d:0>2}", .{ @as(u16, @intCast(timestamp.hour)), @as(u16, @intCast(timestamp.minute)), @as(u16, @intCast(timestamp.second)) }) catch unreachable;
            if (timestamp.usec != 0) {
                var fraction: [6]u8 = undefined;
                const digits = std.fmt.bufPrint(&fraction, "{d:0>6}", .{@as(u32, @intCast(timestamp.usec))}) catch unreachable;
                writer.print(".{s}", .{std.mem.trimEnd(u8, digits, "0")}) catch unreachable;
            }
        }
        if (self.value.type == c.TOML_DATETIMETZ) {
            const minutes = @abs(timestamp.tz);
            if (minutes == 0) {
                writer.writeByte('Z') catch unreachable;
            } else {
                writer.print("{c}{d:0>2}:{d:0>2}", .{ @as(u8, if (timestamp.tz < 0) '-' else '+'), minutes / 60, minutes % 60 }) catch unreachable;
            }
        }
        return writer.buffered();
    }

    pub fn jsonStringify(self: Datum, json: *std.json.Stringify) std.Io.Writer.Error!void {
        switch (self.value.type) {
            c.TOML_STRING => try json.write(self.string() catch unreachable),
            c.TOML_BOOLEAN => try json.write(self.value.u.boolean),
            c.TOML_INT64 => try json.write(self.value.u.int64),
            c.TOML_FP64 => if (std.math.isFinite(self.value.u.fp64)) try json.write(self.value.u.fp64) else try json.write(null),
            c.TOML_DATE, c.TOML_TIME, c.TOML_DATETIME, c.TOML_DATETIMETZ => {
                var buffer: [40]u8 = undefined;
                try json.write(self.dateTime(&buffer));
            },
            c.TOML_ARRAY => {
                try json.beginArray();
                for (self.array() catch unreachable) |item| try json.write(Datum{ .value = item });
                try json.endArray();
            },
            c.TOML_TABLE => {
                try json.beginObject();
                const entries = self.table() catch unreachable;
                for (0..entries.keys()) |i| {
                    try json.objectField(entries.key(i));
                    try json.write(entries.at(i));
                }
                try json.endObject();
            },
            else => unreachable,
        }
    }

    pub fn write(self: Datum, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self.value.type) {
            c.TOML_STRING => try quote(writer, self.string() catch unreachable),
            c.TOML_BOOLEAN => try writer.writeAll(if (self.value.u.boolean) "true" else "false"),
            c.TOML_INT64 => try writer.print("{d}", .{self.value.u.int64}),
            c.TOML_FP64 => {
                const number = self.value.u.fp64;
                if (std.math.isFinite(number)) {
                    try writer.print("{e}", .{number});
                } else if (std.math.isNan(number)) {
                    try writer.writeAll("nan");
                } else {
                    try writer.writeAll(if (number < 0) "-inf" else "inf");
                }
            },
            c.TOML_DATE, c.TOML_TIME, c.TOML_DATETIME, c.TOML_DATETIMETZ => {
                var buffer: [40]u8 = undefined;
                try writer.writeAll(self.dateTime(&buffer));
            },
            c.TOML_ARRAY => {
                try writer.writeByte('[');
                for (self.array() catch unreachable, 0..) |item, i| {
                    if (i != 0) try writer.writeAll(", ");
                    try (Datum{ .value = item }).write(writer);
                }
                try writer.writeByte(']');
            },
            c.TOML_TABLE => {
                try writer.writeByte('{');
                const entries = self.table() catch unreachable;
                for (0..entries.keys()) |i| {
                    if (i != 0) try writer.writeAll(", ");
                    try writeKey(writer, entries.key(i));
                    try writer.writeAll(" = ");
                    try entries.at(i).write(writer);
                }
                try writer.writeByte('}');
            },
            else => unreachable,
        }
    }
};

pub fn quote(writer: *std.Io.Writer, value: []const u8) !void {
    try writer.writeByte('"');
    for (value) |byte| {
        switch (byte) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            0...31, 127 => try writer.print("\\u{x:0>4}", .{@as(u16, byte)}),
            else => try writer.writeByte(byte),
        }
    }
    try writer.writeByte('"');
}

pub fn writeKey(writer: *std.Io.Writer, name: []const u8) !void {
    if (name.len == 0) return quote(writer, name);
    for (name) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') return quote(writer, name);
    }
    try writer.writeAll(name);
}

pub fn writeStrings(writer: *std.Io.Writer, values: []const []const u8) !void {
    if (values.len > 1) {
        try writer.writeAll("[\n");
        for (values) |value| {
            try writer.writeAll("    ");
            try quote(writer, value);
            try writer.writeAll(",\n");
        }
        return writer.writeByte(']');
    }
    try writer.writeByte('[');
    if (values.len == 1) try quote(writer, values[0]);
    try writer.writeByte(']');
}
