const std = @import("std");
const Io = std.Io;
const http = std.http;

// crawl function
const crawl = @import("crawl.zig").crawl;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    // Timestamp is required by std.http.Client for TLS/certificate handling.
    const now = Io.Timestamp.now(io, .real);

    // Initialize HTTP client with allocator, IO backend, and current time.
    var client: http.Client = .{ .allocator = gpa, .io = io, .now = now };
    defer client.deinit();

    // Refresh system CA bundle; log but do not hard-fail if unavailable.
    client.ca_bundle.rescan(gpa, io, now) catch |err| {
        std.log.warn("CA bundle rescan failed: {s}", .{@errorName(err)});
    };

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout = &stdout_file_writer.interface;

    try crawl("https://www.wingram.org", gpa, &client, stdout);

    // Flush buffered stdout once at the end of main.
    try stdout.flush();
}
