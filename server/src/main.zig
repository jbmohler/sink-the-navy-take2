//! Sink the Navy server: JSON API under /api, static client everywhere else.
//! Configured by env: PORT (8080), DATA_DIR (./data), PUBLIC_DIR (./public).

const std = @import("std");
const http = @import("http.zig");
const api = @import("api.zig");
const Store = @import("store.zig").Store;

var gpa_state: std.heap.GeneralPurposeAllocator(.{ .thread_safe = true }) = .init;
var store: Store = undefined;
var public_dir: std.fs.Dir = undefined;

pub fn main() !void {
    const gpa = gpa_state.allocator();

    // Writing to a closed socket must return an error, not kill the process.
    const ign: std.posix.Sigaction = .{
        .handler = .{ .handler = std.posix.SIG.IGN },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.PIPE, &ign, null);

    const port = std.fmt.parseInt(u16, std.posix.getenv("PORT") orelse "8080", 10) catch 8080;
    const data_dir = std.posix.getenv("DATA_DIR") orelse "data";
    const pub_path = std.posix.getenv("PUBLIC_DIR") orelse "public";

    store = try Store.init(gpa, data_dir);
    public_dir = std.fs.cwd().openDir(pub_path, .{}) catch |err| blk: {
        std.log.warn("public dir {s}: {s}; serving API only", .{ pub_path, @errorName(err) });
        break :blk std.fs.cwd();
    };

    _ = try std.Thread.spawn(.{}, janitor, .{});

    const addr = try std.net.Address.parseIp("0.0.0.0", port);
    var server = try addr.listen(.{ .reuse_address = true });
    std.log.info("listening on :{d} (data: {s}, public: {s})", .{ port, data_dir, pub_path });

    while (true) {
        const conn = server.accept() catch |err| {
            std.log.warn("accept: {s}", .{@errorName(err)});
            continue;
        };
        const t = std.Thread.spawn(.{ .stack_size = 512 * 1024 }, handleConn, .{conn.stream}) catch {
            conn.stream.close();
            continue;
        };
        t.detach();
    }
}

/// Hourly removal of games idle for a week.
fn janitor() void {
    while (true) {
        std.Thread.sleep(3600 * std.time.ns_per_s);
        store.mutex.lock();
        store.cleanup(std.time.milliTimestamp());
        store.mutex.unlock();
    }
}

fn handleConn(stream: std.net.Stream) void {
    defer stream.close();
    const gpa = gpa_state.allocator();
    http.setTimeouts(stream, 15, 5);

    const buf = gpa.alloc(u8, http.MAX_REQUEST) catch return;
    defer gpa.free(buf);
    const req = http.readRequest(stream, buf) catch |err| {
        if (err == error.TooLarge) http.jsonError(stream, 413, "Request too large") catch {};
        if (err == error.BadRequest) http.jsonError(stream, 400, "Bad request") catch {};
        return;
    };

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();

    if (std.mem.startsWith(u8, req.path, "/api/")) {
        api.handle(&store, stream, req, arena.allocator()) catch |err| {
            std.log.warn("{s} {s}: {s}", .{ req.method, req.path, @errorName(err) });
        };
    } else if (std.mem.eql(u8, req.method, "GET") or std.mem.eql(u8, req.method, "HEAD")) {
        http.serveStatic(stream, gpa, public_dir, req.path) catch {};
    } else {
        http.jsonError(stream, 405, "Method not allowed") catch {};
    }
}

test {
    _ = @import("game.zig");
    _ = @import("http.zig");
    _ = @import("store.zig");
    _ = @import("api.zig");
}
