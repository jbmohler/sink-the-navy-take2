//! Minimal HTTP/1.1 over std.net: one request per connection (Connection: close),
//! plus static file serving. Deliberately small; the API surface is tiny.

const std = @import("std");
const posix = std.posix;

pub const MAX_REQUEST = 64 * 1024;

pub const Request = struct {
    method: []const u8,
    path: []const u8,
    query: []const u8,
    body: []const u8,
};

pub const ParseError = error{ BadRequest, TooLarge, Closed };

pub fn setTimeouts(stream: std.net.Stream, recv_secs: i64, send_secs: i64) void {
    const rcv = posix.timeval{ .sec = recv_secs, .usec = 0 };
    const snd = posix.timeval{ .sec = send_secs, .usec = 0 };
    posix.setsockopt(stream.handle, posix.SOL.SOCKET, posix.SO.RCVTIMEO, std.mem.asBytes(&rcv)) catch {};
    posix.setsockopt(stream.handle, posix.SOL.SOCKET, posix.SO.SNDTIMEO, std.mem.asBytes(&snd)) catch {};
}

/// Reads one request into `buf`. Returned slices point into `buf`.
pub fn readRequest(stream: std.net.Stream, buf: []u8) ParseError!Request {
    var len: usize = 0;
    const head_end = while (true) {
        if (std.mem.indexOf(u8, buf[0..len], "\r\n\r\n")) |i| break i;
        if (len == buf.len) return error.TooLarge;
        const n = stream.read(buf[len..]) catch return error.Closed;
        if (n == 0) return error.Closed;
        len += n;
    };
    const head = buf[0..head_end];
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    const request_line = lines.next() orelse return error.BadRequest;
    var parts = std.mem.splitScalar(u8, request_line, ' ');
    const method = parts.next() orelse return error.BadRequest;
    const target = parts.next() orelse return error.BadRequest;

    var content_length: usize = 0;
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " ");
        if (std.ascii.eqlIgnoreCase(name, "content-length")) {
            const v = std.mem.trim(u8, line[colon + 1 ..], " ");
            content_length = std.fmt.parseInt(usize, v, 10) catch return error.BadRequest;
        }
    }
    const body_start = head_end + 4;
    if (body_start + content_length > buf.len) return error.TooLarge;
    while (len < body_start + content_length) {
        const n = stream.read(buf[len..]) catch return error.Closed;
        if (n == 0) return error.Closed;
        len += n;
    }
    const q = std.mem.indexOfScalar(u8, target, '?');
    return .{
        .method = method,
        .path = if (q) |i| target[0..i] else target,
        .query = if (q) |i| target[i + 1 ..] else "",
        .body = buf[body_start .. body_start + content_length],
    };
}

/// Returns the raw value of `key` in a query string (values we use need no decoding).
pub fn queryParam(query: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
        if (std.mem.eql(u8, kv[0..eq], key)) return kv[eq + 1 ..];
    }
    return null;
}

fn statusText(status: u16) []const u8 {
    return switch (status) {
        200 => "OK",
        201 => "Created",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        409 => "Conflict",
        413 => "Payload Too Large",
        500 => "Internal Server Error",
        503 => "Service Unavailable",
        else => "Unknown",
    };
}

pub fn respond(stream: std.net.Stream, status: u16, content_type: []const u8, extra_headers: []const u8, body: []const u8) !void {
    var head_buf: [512]u8 = undefined;
    const head = try std.fmt.bufPrint(&head_buf, "HTTP/1.1 {d} {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\n{s}Connection: close\r\n\r\n", .{
        status, statusText(status), content_type, body.len, extra_headers,
    });
    try stream.writeAll(head);
    try stream.writeAll(body);
}

pub fn json(stream: std.net.Stream, status: u16, body: []const u8) !void {
    try respond(stream, status, "application/json", "Cache-Control: no-store\r\n", body);
}

pub fn jsonError(stream: std.net.Stream, status: u16, msg: []const u8) !void {
    var buf: [256]u8 = undefined;
    const body = std.fmt.bufPrint(&buf, "{{\"error\":\"{s}\"}}", .{msg}) catch "{\"error\":\"error\"}";
    try json(stream, status, body);
}

fn contentType(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    const map = .{
        .{ ".html", "text/html; charset=utf-8" },
        .{ ".js", "text/javascript; charset=utf-8" },
        .{ ".css", "text/css; charset=utf-8" },
        .{ ".svg", "image/svg+xml" },
        .{ ".png", "image/png" },
        .{ ".ico", "image/x-icon" },
        .{ ".json", "application/json" },
        .{ ".woff2", "font/woff2" },
        .{ ".txt", "text/plain; charset=utf-8" },
    };
    inline for (map) |m| {
        if (std.ascii.eqlIgnoreCase(ext, m[0])) return m[1];
    }
    return "application/octet-stream";
}

/// Serves a file from the client build. Unknown paths without an extension
/// (e.g. /g/ABC234) get index.html so the SPA can route them.
pub fn serveStatic(stream: std.net.Stream, gpa: std.mem.Allocator, dir: std.fs.Dir, req_path: []const u8) !void {
    var rel = std.mem.trimLeft(u8, req_path, "/");
    if (rel.len == 0) rel = "index.html";
    const safe = std.mem.indexOf(u8, rel, "..") == null and std.mem.indexOfScalar(u8, rel, '\\') == null and
        std.mem.indexOfScalar(u8, rel, 0) == null;
    if (!safe) return jsonError(stream, 400, "Bad path");

    var path = rel;
    const data = dir.readFileAlloc(gpa, rel, 16 * 1024 * 1024) catch blk: {
        if (std.fs.path.extension(rel).len != 0) return respond(stream, 404, "text/plain", "", "Not found");
        path = "index.html";
        break :blk dir.readFileAlloc(gpa, path, 16 * 1024 * 1024) catch
            return respond(stream, 404, "text/plain", "", "Client not built");
    };
    defer gpa.free(data);
    const cache = if (std.mem.startsWith(u8, path, "assets/"))
        "Cache-Control: public, max-age=31536000, immutable\r\n"
    else
        "Cache-Control: no-cache\r\n";
    try respond(stream, 200, contentType(path), cache, data);
}

test "parse query" {
    try std.testing.expectEqualStrings("abc", queryParam("x=1&token=abc", "token").?);
    try std.testing.expect(queryParam("x=1", "token") == null);
}
