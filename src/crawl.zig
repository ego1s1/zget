const std = @import("std");
const Io = std.Io;
const http = std.http;
const dom = @import("dom.zig");

/// fetch link over HTTP(S), decode the response body
/// parse it into a DOM tree, then walk descendants to print discovered <a href> links.
pub fn crawl(link: []const u8, allocator: std.mem.Allocator, client: *http.Client, stdout: *Io.Writer) !void {
    // Allocating writer collects the fully decoded response body.
    var body_writer: Io.Writer.Allocating = .init(allocator);
    defer body_writer.deinit();

    const uri = try std.Uri.parse(link);

    // build GET request
    // compression; the readerDecompressing path below handles decoding
    var req = client.request(.GET, uri, .{
        .extra_headers = &.{
            .{
                .name = "User-Agent",
                .value = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:161.0) Gecko/20100101 Firefox/161.0",
            },
        },
    }) catch |err| {
        std.log.err("Failed to create request: {s}", .{@errorName(err)});
        return err;
    };
    defer req.deinit();

    // send request headers (no request body) and read response headers
    try req.sendBodiless();

    var redirect_buf: [1024]u8 = undefined;
    var resp = try req.receiveHead(&redirect_buf);

    // allocate the window buffer required by the server's Content-Encoding.
    // the decompressing reader decodes compressed bodies into plain bytes.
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

    // stream the (decompressed) response body into our allocating writer
    _ = try reader.streamRemaining(&body_writer.writer);

    const body = body_writer.written();

    // parse the HTML into a real DOM node tree (document root + descendants)
    const doc = try dom.parseHtmlToDom(allocator, body);
    // ensure the entire DOM tree is freed (children recursively, then root)
    defer {
        doc.deinit(allocator);
        allocator.destroy(doc);
    }

    // depth first walk over descendants; prints found <a href="..."> links
    try dom.walkDescendants(doc, stdout);
}
