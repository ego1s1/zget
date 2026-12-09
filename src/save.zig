const std = @import("std");
const Io = std.Io;
const http = std.http;

fn getHost(uri: std.Uri) ?[]const u8 {
    const host = uri.host orelse return null;
    return switch (host) {
        .raw => |h| h,
        .percent_encoded => |h| h,
    };
}

pub fn save(link: []const u8, content: []const u8, allocator: std.mem.Allocator, stdout: *Io.Writer) !void {
    _ = content;
    try stdout.print("==> save  {s}\n", .{link});
    const uri = try std.Uri.parse(link);
    if (getHost(uri)) |host| {
        try stdout.print("{s}\n", .{host});
    }
    _ = allocator;
}
