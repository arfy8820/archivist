const std = @import("std");
const Allocator = std.mem.Allocator;

pub const TextList = std.ArrayList([]const u8);
pub const eql = std.mem.eql;

pub fn trim(value: []const u8) []const u8 {
    const view = std.unicode.Utf8View.init(value) catch return std.mem.trim(u8, value, " \t\r\n\x0b\x0c");
    var it = view.iterator();
    var start: ?usize = null;
    var end: usize = 0;
    while (it.nextCodepointSlice()) |bytes| {
        if (!isWhitespace(std.unicode.utf8Decode(bytes) catch unreachable)) {
            if (start == null) start = it.i - bytes.len;
            end = it.i;
        }
    }
    return value[start orelse 0 .. end];
}

pub fn isWhitespace(cp: u21) bool {
    return switch (cp) {
        0x09...0x0d, 0x20, 0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => true,
        else => false,
    };
}

pub const Source = enum {
    youtube,
    podcast,

    pub fn parse(value: []const u8) ?Source {
        const name = trim(value);
        for ([_][]const u8{ "youtube", "yt", "yt-dlp" }) |alias| {
            if (std.ascii.eqlIgnoreCase(name, alias)) return .youtube;
        }
        for ([_][]const u8{ "podcast", "podcast-dl", "rss" }) |alias| {
            if (std.ascii.eqlIgnoreCase(name, alias)) return .podcast;
        }
        return null;
    }

    pub fn infer(url: []const u8) Source {
        for ([_][]const u8{ "youtube.com", "youtu.be", "soundcloud.com" }) |host| {
            if (std.ascii.findIgnoreCase(url, host) != null) return .youtube;
        }
        for ([_][]const u8{ "feed", "rss", "libsyn.com", "megaphone.fm", "supportingcast.fm" }) |hint| {
            if (std.ascii.findIgnoreCase(url, hint) != null) return .podcast;
        }
        if (url.len >= 4 and std.ascii.eqlIgnoreCase(url[url.len - 4 ..], ".xml")) return .podcast;
        return .youtube;
    }
};

pub const Target = struct {
    urls: []const []const u8,
    source: []const u8 = "auto",
    subdir: bool = false,
    output_template: ?[]const u8 = null,

    pub fn sourceType(self: Target) Source {
        return Source.parse(self.source) orelse Source.infer(self.primaryUrl());
    }

    pub fn primaryUrl(self: Target) []const u8 {
        return if (self.urls.len > 0) self.urls[0] else "";
    }

    pub fn jsonStringify(self: Target, json: *std.json.Stringify) !void {
        try json.beginObject();
        try json.objectField("urls");
        try json.write(self.urls);
        try json.objectField("source");
        try json.write(self.source);
        if (self.subdir) {
            try json.objectField("subdir");
            try json.write(true);
        }
        if (self.output_template) |template| {
            try json.objectField("output_template");
            try json.write(template);
        }
        try json.endObject();
    }
};

pub const Targets = std.array_hash_map.String(Target);

pub fn sortedNames(allocator: Allocator, targets: Targets) ![][]const u8 {
    const names = try allocator.dupe([]const u8, targets.keys());
    std.mem.sort([]const u8, names, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);
    return names;
}

pub fn playlistBase(url: []const u8) ?[]const u8 {
    const base = normalizeUrl(url);
    const suffix = "/playlists";
    if (std.ascii.findIgnoreCase(base, "youtube.com") == null and
        std.ascii.findIgnoreCase(base, "youtu.be") == null) return null;
    if (base.len < suffix.len or !std.ascii.eqlIgnoreCase(base[base.len - suffix.len ..], suffix)) return null;
    return base[0 .. base.len - suffix.len];
}

pub fn normalizeUrl(url: []const u8) []const u8 {
    return std.mem.trimEnd(u8, trim(url), "/");
}

pub fn validatePath(path: []const u8) !void {
    if (std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
}

pub fn joinPath(allocator: Allocator, root: []const u8, name: []const u8) ![]const u8 {
    try validatePath(name);
    if (std.fs.path.isAbsolute(name)) return name;
    try validatePath(root);
    return std.fs.path.join(allocator, &.{ root, name });
}

test "source inference and playlist root" {
    try std.testing.expectEqual(Source.youtube, Source.infer("https://youtube.com/rss"));
    try std.testing.expectEqual(Source.podcast, Source.infer("https://example.com/FEED.XML"));
    try std.testing.expectEqualStrings("https://youtube.com/@example", playlistBase("https://youtube.com/@example/PLAYLISTS/").?);
    try std.testing.expect(playlistBase("https://example.com/playlists") == null);
}
