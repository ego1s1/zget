const std = @import("std");
const Io = std.Io;

/// a single HTML attribute
pub const Attr = struct {
    name: []const u8,
    value: []const u8,
};

/// node kinds in our minimal DOM tree.
pub const NodeKind = enum {
    document,
    element,
    text,
    comment,
};

pub const Node = struct {
    kind: NodeKind,
    tag: []const u8 = "",
    text: []const u8 = "",
    parent: ?*Node = null,
    /// child node pointers
    children: std.ArrayList(*Node) = .empty,
    /// attributes for element nodes
    attrs: std.ArrayList(Attr) = .empty,

    /// recursively free this node's subtree and its own dynamic storage.
    pub fn deinit(self: *Node, allocator: std.mem.Allocator) void {
        // Recursively free children first.
        for (self.children.items) |child| {
            child.deinit(allocator);
            allocator.destroy(child);
        }
        self.children.deinit(allocator);
        self.attrs.deinit(allocator);
    }

    /// case-insensitive attribute lookup (HTML attribute names are ASCII case-insensitive).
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

/// void elements that never have closing tags / children in HTML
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

/// Tags whose contents are treated as raw text until the matching closing tag.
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

/// Create a new heap-allocated node. Caller is responsible for destroying it
/// (normally via the tree root's deinit).
fn newNode(allocator: std.mem.Allocator, kind: NodeKind) !*Node {
    const node = try allocator.create(Node);
    node.* = .{ .kind = kind };
    return node;
}

/// Parse an HTML string into a DOM tree rooted at a `.document` node.
///
/// Construction:
/// - A document root node is created.
/// - An open-element stack tracks the current insertion point (starts with root).
/// - Text between tags becomes `.text` nodes.
/// - `<!-- ... -->` becomes `.comment` nodes.
/// - Opening tags create `.element` nodes, attach attributes, and are pushed onto
///   the stack unless they are void/self-closing.
/// - Closing tags pop the stack back to the nearest matching ancestor (if any).
/// - Raw-text tags (`script`, `style`) consume content until their closing tag.
///
/// Memory/cleanup:
/// - All nodes are heap-allocated. On success the caller owns the returned root
///   and must call `root.deinit(allocator); allocator.destroy(root);`.
/// - On error, the partially-built tree is cleaned up via `errdefer`.
pub fn parseHtmlToDom(allocator: std.mem.Allocator, html: []const u8) !*Node {
    const root = try newNode(allocator, .document);
    errdefer {
        // On error, free everything we built.
        root.deinit(allocator);
        allocator.destroy(root);
    }

    // Stack of open elements. Backed by an ArrayList; we own its storage.
    var stack: std.ArrayList(*Node) = .empty;
    defer stack.deinit(allocator);
    try stack.append(allocator, root);

    var i: usize = 0;
    while (i < html.len) {
        if (html[i] != '<') {
            // Text node: consume until next '<'.
            const start = i;
            while (i < html.len and html[i] != '<') i += 1;
            if (i > start) {
                const text_node = try newNode(allocator, .text);
                errdefer {
                    // If we fail to attach, destroy the orphan.
                    text_node.deinit(allocator);
                    allocator.destroy(text_node);
                }
                text_node.text = html[start..i];
                try stack.items[stack.items.len - 1].appendChild(allocator, text_node);
            }
            continue;
        }

        // We are at '<'.
        if (std.mem.startsWith(u8, html[i..], "<!--")) {
            // Comment: <!-- ... -->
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
            // DOCTYPE or other declaration: skip until '>'.
            const end = std.mem.indexOfScalarPos(u8, html, i + 2, '>') orelse html.len;
            i = if (end < html.len) end + 1 else html.len;
            continue;
        }

        if (i + 1 < html.len and html[i + 1] == '?') {
            // Processing instruction like <?xml ...?>: skip until '?>' or '>'.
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
            // Closing tag: </tag>
            var j = i + 2;
            j = skipWs(html, j);
            const name_start = j;
            while (j < html.len and isNameChar(html[j])) j += 1;
            const tag_name = html[name_start..j];
            // Skip to '>'
            const gt = std.mem.indexOfScalarPos(u8, html, j, '>') orelse html.len;
            i = if (gt < html.len) gt + 1 else html.len;

            if (tag_name.len == 0) continue;

            // Pop back to the matching ancestor (if present). Never pop the root.
            var k: usize = stack.items.len;
            while (k > 1) {
                k -= 1;
                if (stack.items[k].kind == .element and std.ascii.eqlIgnoreCase(stack.items[k].tag, tag_name)) {
                    // Pop everything above and including the matched element.
                    stack.shrinkRetainingCapacity(k);
                    break;
                }
            }
            continue;
        }

        // Opening tag (or malformed '<' followed by name).
        if (i + 1 < html.len and (std.ascii.isAlphabetic(html[i + 1]) or html[i + 1] == '!')) {
            var j = i + 1;
            const name_start = j;
            while (j < html.len and isNameChar(html[j])) j += 1;
            const tag_name = html[name_start..j];
            if (tag_name.len == 0) {
                // Lone '<', treat as text.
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

            // parse attributes until '>' or '/>'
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
                    // Stray '/', skip it.
                    j += 1;
                    continue;
                }

                // attribute name
                const attr_name_start = j;
                while (j < html.len and isNameChar(html[j])) j += 1;
                // also accept some stray chars in attr names minimally (like @, but rare); stop on whitespace/=/>/
                if (j == attr_name_start) {
                    // unknown char in tag; skip to avoid infinite loop
                    j += 1;
                    continue;
                }
                const attr_name = html[attr_name_start..j];
                j = skipWs(html, j);

                var attr_value: []const u8 = "";
                if (j < html.len and html[j] == '=') {
                    j += 1; // skip '='
                    j = skipWs(html, j);
                    if (j < html.len and (html[j] == '"' or html[j] == '\'')) {
                        const quote = html[j];
                        j += 1;
                        const val_start = j;
                        while (j < html.len and html[j] != quote) j += 1;
                        attr_value = html[val_start..j];
                        if (j < html.len) j += 1; // consume closing quote
                    } else {
                        // Unquoted attribute value.
                        const val_start = j;
                        while (j < html.len and !std.ascii.isWhitespace(html[j]) and html[j] != '>' and html[j] != '/') : (j += 1) {}
                        // Handle the case where '>' is not hit but '/' might be part of value is unlikely; stop on '/' only when followed by '>' handled above.
                        // But we need to be careful not to consume '/' inside unquoted value; HTML unquoted values can't contain '/>' ambiguity in practice here.
                        attr_value = html[val_start..j];
                    }
                }

                try elem.attrs.append(allocator, .{ .name = attr_name, .value = attr_value });
            }

            // attach element to current open node
            try stack.items[stack.items.len - 1].appendChild(allocator, elem);

            const is_void = isVoidTag(tag_name);
            if (!self_closing and !is_void) {
                // push onto stack so descendants become children
                try stack.append(allocator, elem);

                // raw text tags: consume everything until matching closing tag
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
                    // position at the '<' of the closing tag
                    i = close_pos;
                    continue;
                }
            }

            i = j;
            continue;
        }

        // stray '<' not forming a tag/decl/comment: emit as text.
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

/// find the position of the closing tag for a raw-text element
/// returns index of '<' of the closing tag, or html.len if not found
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
                // Ensure it's actually the closing tag (next char is >, whitespace, or /)
                if (name_end >= html.len) return i;
                const c = html[name_end];
                if (c == '>' or c == '/' or std.ascii.isWhitespace(c)) return i;
            }
        }
        i += 1;
    }
    return html.len;
}

pub fn walkDescendants(node: *const Node, stdout: *Io.Writer) !void {
    for (node.children.items) |child| {
        if (child.kind == .element and std.ascii.eqlIgnoreCase(child.tag, "a")) {
            if (child.getAttr("href")) |href| {
                if (std.mem.startsWith(u8, href, "#")) {
                    continue;
                }
                try stdout.print("{s}\n", .{href});
            }
        }
        // Recurse into all descendants (depth-first).
        try walkDescendants(child, stdout);
    }
}
