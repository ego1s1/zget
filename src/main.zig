const std = @import("std");
const Io = std.Io;
const http = std.http;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    // initialise http client
    var client: http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    // buffer to capture response body
    var body_writer: Io.Writer.Allocating = .init(gpa);
    defer body_writer.deinit(); // free body on main exit

    const result = client.fetch(.{
        .location = .{ .url = "http://example.com/" },
        .method = .GET,
        .response_writer = &body_writer.writer,
    }) catch |err| {
        // handle errors
        std.log.err("HTTP GET failed: {s}", .{@errorName(err)});
        return err;
    };
    _ = result; // Contains `result.status` (e.g., .ok) if you want to check HTTP status codes

    // 4. Extract the collected bytes as a []const u8 slice (equivalent to string(body))
    const body = body_writer.written();

    // 5. Print the body to stdout with a trailing newline (equivalent to fmt.Println)
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout = &stdout_file_writer.interface;

    try stdout.print("{s}\n", .{body});
    try stdout.flush(); // Always flush buffered stdout before exiting
}
