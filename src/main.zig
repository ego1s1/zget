const std = @import("std");
const Io = std.Io;
const http = std.http;

// crawl function
const crawl = @import("crawl.zig").crawl;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const now = std.Io.Timestamp.now(io, .real);
    // initialise http client
    var client: http.Client = .{ .allocator = gpa, .io = io, .now = now };
    defer client.deinit();
    try client.ca_bundle.rescan(gpa, io, now);
    var stdout_buffer: [4096]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout = &stdout_file_writer.interface;

    try crawl("https://www.nokia.com/bell-labs/about/dennis-m-ritchie/", gpa, &client, stdout);
    try stdout.flush(); // Always flush buffered stdout before exiting
}
