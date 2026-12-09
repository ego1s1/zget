const std = @import("std");
const Io = std.Io;
const http = std.http;
const dom = @import("dom.zig");
const save = @import("save.zig").save;
const max_depth: u8 = 2;

pub fn crawl(link: []const u8, depth: u8, allocator: std.mem.Allocator, client: *http.Client, stdout: *Io.Writer) anyerror!void {
    if (depth > max_depth) return;

    var body_writer: Io.Writer.Allocating = .init(allocator);
    defer body_writer.deinit();

    const uri = try std.Uri.parse(link);

    // send get request with custom user-agent
    var req = try client.request(.GET, uri, .{
        .extra_headers = &.{
            .{
                .name = "User-Agent",
                .value = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:161.0) Gecko/20100101 Firefox/161.0",
            },
        },
    });
    defer req.deinit();

    try req.sendBodiless();

    var redirect_buf: [1024]u8 = undefined;
    var resp = try req.receiveHead(&redirect_buf);

    // allocate decompression buffer matching content-encoding
    const decompress_buffer: []u8 = switch (resp.head.content_encoding) {
        .identity => &.{},
        .zstd => try allocator.alloc(u8, std.compress.zstd.default_window_len),
        .deflate, .gzip => try allocator.alloc(u8, std.compress.flate.max_window_len),
        .compress => return error.UnsupportedCompressionMethod,
    };
    defer if (decompress_buffer.len > 0) allocator.free(decompress_buffer);

    var transfer_buf: [4096]u8 = undefined;
    var decompress: http.Decompress = undefined;
    const reader = resp.readerDecompressing(&transfer_buf, &decompress, decompress_buffer);
    _ = try reader.streamRemaining(&body_writer.writer);

    const body = body_writer.written();

    // print outside traversal loop
    try save(link, body, allocator, stdout);

    const doc: *dom.Node = try dom.parseHtmlToDom(allocator, body);
    defer {
        doc.deinit(allocator);
        allocator.destroy(doc);
    }

    var links = try dom.getLinks(allocator, doc);
    defer links.deinit(allocator);

    // recurse outside traversal loop
    const base = std.mem.trimEnd(u8, link, "/");
    for (links.items) |sub_link| {
        if (std.mem.startsWith(u8, sub_link, "#") or
            std.mem.startsWith(u8, sub_link, "/") or
            std.mem.startsWith(u8, sub_link, "https"))
            continue;

        const next_url = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ base, sub_link });
        defer allocator.free(next_url);

        try crawl(next_url, depth + 1, allocator, client, stdout);
    }
}
