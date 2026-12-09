const std = @import("std");
const Io = std.Io;

// html attribute pair
pub const Attr = struct {
    name: []const u8,
    value: []const u8,
};

// dom node types
pub const NodeKind = enum {
    document,
    element,
    text,
    comment,
};

// heap-allocated dom tree node
pub const Node = struct {
    kind: NodeKind,
    tag: []const u8 = "",
    text: []const u8 = "",
    parent: ?*Node = null,
    children: std.ArrayList(*Node) = .empty,
    attrs: std.ArrayList(Attr) = .empty,

    // free descendants first, then own lists (caller destroys root)
    pub fn deinit(self: *Node, allocator: std.mem.Allocator) void {
        for (self.children.items) |child| {
            child.deinit(allocator);
            allocator.destroy(child);
        }
        self.children.deinit(allocator);
        self.attrs.deinit(allocator);
    }

    // ascii case-insensitive attribute lookup
    pub fn getAttr(self: *const Node, key: []const u8) ?[]const u8 {
        for (self.attrs.items) |attr| {
            if (std.ascii.eqlIgnoreCase(attr.name, key)) return attr.value;
        }
        return null;
    }

    fn appendChild(self: *Node, allocator: std.mem.Allocator, child: *Node) !void {
        child.parent = self;
        try self.children.append(allocator, child);
    }
};

// void elements with no closing tag
fn isVoidTag(tag: []const u8) bool {
    const void_tags = [_][]const u8{
        "area", "base", "br",    "col",    "embed", "hr",  "img", "input",
        "link", "meta", "param", "source", "track", "wbr",
    };
    for (void_tags) |vt| {
        if (std.ascii.eqlIgnoreCase(tag, vt)) return true;
    }
    return false;
}

// elements parsed as raw text until closing tag
fn isRawTextTag(tag: []const u8) bool {
    return std.ascii.eqlIgnoreCase(tag, "script") or std.ascii.eqlIgnoreCase(tag, "style");
}

fn isNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == ':' or c == '.';
}

fn skipWs(html: []const u8, pos: usize) usize {
    var i = pos;
    while (i < html.len and std.ascii.isWhitespace(html[i])) i += 1;
    return i;
}

fn newNode(allocator: std.mem.Allocator, kind: NodeKind) !*Node {
    const node = try allocator.create(Node);
    node.* = .{ .kind = kind };
    return node;
}

// build dom tree from html slice; caller frees root with deinit + destroy
pub fn parseHtmlToDom(allocator: std.mem.Allocator, html: []const u8) !*Node {
    const root = try newNode(allocator, .document);
    errdefer {
        root.deinit(allocator);
        allocator.destroy(root);
    }

    // open-element stack starting at document root
    var stack: std.ArrayList(*Node) = .empty;
    defer stack.deinit(allocator);
    try stack.append(allocator, root);

    var i: usize = 0;
    while (i < html.len) {
        if (html[i] != '<') {
            const start = i;
            while (i < html.len and html[i] != '<') i += 1;
            if (i > start) {
                const text_node = try newNode(allocator, .text);
                errdefer {
                    text_node.deinit(allocator);
                    allocator.destroy(text_node);
                }
                text_node.text = html[start..i];
                try stack.items[stack.items.len - 1].appendChild(allocator, text_node);
            }
            continue;
        }

        if (std.mem.startsWith(u8, html[i..], "<!--")) {
            const content_start = i + 4;
            const end = std.mem.indexOfPos(u8, html, content_start, "-->") orelse html.len;
            const comment_node = try newNode(allocator, .comment);
            errdefer {
                comment_node.deinit(allocator);
                allocator.destroy(comment_node);
            }
            comment_node.text = html[content_start..@min(end, html.len)];
            try stack.items[stack.items.len - 1].appendChild(allocator, comment_node);
            i = if (end < html.len) end + 3 else html.len;
            continue;
        }

        if (std.mem.startsWith(u8, html[i..], "<!")) {
            const end = std.mem.indexOfScalarPos(u8, html, i + 2, '>') orelse html.len;
            i = if (end < html.len) end + 1 else html.len;
            continue;
        }

        if (i + 1 < html.len and html[i + 1] == '?') {
            const end = std.mem.indexOfPos(u8, html, i + 2, "?>") orelse
                (std.mem.indexOfScalarPos(u8, html, i + 2, '>') orelse html.len);
            if (end < html.len and std.mem.startsWith(u8, html[end..], "?>")) {
                i = end + 2;
            } else if (end < html.len) {
                i = end + 1;
            } else {
                i = html.len;
            }
            continue;
        }

        if (i + 1 < html.len and html[i + 1] == '/') {
            var j = i + 2;
            j = skipWs(html, j);
            const name_start = j;
            while (j < html.len and isNameChar(html[j])) j += 1;
            const tag_name = html[name_start..j];
            const gt = std.mem.indexOfScalarPos(u8, html, j, '>') orelse html.len;
            i = if (gt < html.len) gt + 1 else html.len;

            if (tag_name.len == 0) continue;

            // pop back to matching ancestor without popping root
            var k: usize = stack.items.len;
            while (k > 1) {
                k -= 1;
                if (stack.items[k].kind == .element and std.ascii.eqlIgnoreCase(stack.items[k].tag, tag_name)) {
                    stack.shrinkRetainingCapacity(k);
                    break;
                }
            }
            continue;
        }

        if (i + 1 < html.len and (std.ascii.isAlphabetic(html[i + 1]) or html[i + 1] == '!')) {
            var j = i + 1;
            const name_start = j;
            while (j < html.len and isNameChar(html[j])) j += 1;
            const tag_name = html[name_start..j];
            if (tag_name.len == 0) {
                const text_node = try newNode(allocator, .text);
                errdefer {
                    text_node.deinit(allocator);
                    allocator.destroy(text_node);
                }
                text_node.text = html[i .. i + 1];
                try stack.items[stack.items.len - 1].appendChild(allocator, text_node);
                i += 1;
                continue;
            }

            const elem = try newNode(allocator, .element);
            errdefer {
                elem.deinit(allocator);
                allocator.destroy(elem);
            }
            elem.tag = tag_name;

            var self_closing = false;
            while (j < html.len) {
                j = skipWs(html, j);
                if (j >= html.len) break;
                if (html[j] == '>') {
                    j += 1;
                    break;
                }
                if (html[j] == '/' and j + 1 < html.len and html[j + 1] == '>') {
                    self_closing = true;
                    j += 2;
                    break;
                }
                if (html[j] == '/') {
                    j += 1;
                    continue;
                }

                const attr_name_start = j;
                while (j < html.len and isNameChar(html[j])) j += 1;
                if (j == attr_name_start) {
                    j += 1;
                    continue;
                }
                const attr_name = html[attr_name_start..j];
                j = skipWs(html, j);

                var attr_value: []const u8 = "";
                if (j < html.len and html[j] == '=') {
                    j += 1;
                    j = skipWs(html, j);
                    if (j < html.len and (html[j] == '"' or html[j] == '\'')) {
                        const quote = html[j];
                        j += 1;
                        const val_start = j;
                        while (j < html.len and html[j] != quote) j += 1;
                        attr_value = html[val_start..j];
                        if (j < html.len) j += 1;
                    } else {
                        const val_start = j;
                        while (j < html.len and !std.ascii.isWhitespace(html[j]) and html[j] != '>' and html[j] != '/') : (j += 1) {}
                        attr_value = html[val_start..j];
                    }
                }

                try elem.attrs.append(allocator, .{ .name = attr_name, .value = attr_value });
            }

            try stack.items[stack.items.len - 1].appendChild(allocator, elem);

            const is_void = isVoidTag(tag_name);
            if (!self_closing and !is_void) {
                try stack.append(allocator, elem);

                if (isRawTextTag(tag_name)) {
                    const close_pos = findRawTextClose(html, j, tag_name);
                    if (close_pos > j) {
                        const text_node = try newNode(allocator, .text);
                        errdefer {
                            text_node.deinit(allocator);
                            allocator.destroy(text_node);
                        }
                        text_node.text = html[j..close_pos];
                        try elem.appendChild(allocator, text_node);
                    }
                    i = close_pos;
                    continue;
                }
            }

            i = j;
            continue;
        }

        const text_node = try newNode(allocator, .text);
        errdefer {
            text_node.deinit(allocator);
            allocator.destroy(text_node);
        }
        text_node.text = html[i .. i + 1];
        try stack.items[stack.items.len - 1].appendChild(allocator, text_node);
        i += 1;
    }

    return root;
}

// find '<' of closing tag for raw-text elements or return html.len
fn findRawTextClose(html: []const u8, pos: usize, tag_name: []const u8) usize {
    var i = pos;
    while (i < html.len) {
        if (html[i] != '<') {
            i += 1;
            continue;
        }
        if (i + 2 + tag_name.len <= html.len and html[i + 1] == '/') {
            const name_start = i + 2;
            const name_end = name_start + tag_name.len;
            if (std.ascii.eqlIgnoreCase(html[name_start..name_end], tag_name)) {
                if (name_end >= html.len) return i;
                const c = html[name_end];
                if (c == '>' or c == '/' or std.ascii.isWhitespace(c)) return i;
            }
        }
        i += 1;
    }
    return html.len;
}

// collect non-anchor, non-root-relative hrefs depth-first
fn collectLinks(
    allocator: std.mem.Allocator,
    node: *const Node,
    links: *std.ArrayList([]const u8),
) !void {
    for (node.children.items) |child| {
        if (child.kind == .element and std.ascii.eqlIgnoreCase(child.tag, "a")) {
            if (child.getAttr("href")) |href| {
                if (!std.mem.startsWith(u8, href, "#") and !std.mem.startsWith(u8, href, "/")) {
                    try links.append(allocator, href);
                }
            }
        }
        try collectLinks(allocator, child, links);
    }
}

// return caller-owned list of collected hrefs from descendants
pub fn getLinks(
    allocator: std.mem.Allocator,
    root: *const Node,
) !std.ArrayList([]const u8) {
    var links: std.ArrayList([]const u8) = .empty;
    errdefer links.deinit(allocator);

    try collectLinks(allocator, root, &links);
    return links;
}

pub fn walkDescendants(node: *const Node, stdout: *Io.Writer) !void {
    for (node.children.items) |child| {
        if (child.kind == .element and std.ascii.eqlIgnoreCase(child.tag, "a")) {
            if (child.getAttr("href")) |href| {
                if (!std.mem.startsWith(u8, href, "#")) {
                    try stdout.print("{s}\n", .{href});
                }
            }
        }
        try walkDescendants(child, stdout);
    }
}
