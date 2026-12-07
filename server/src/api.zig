//! HTTP routes for /api/* (see API.md).

const std = @import("std");
const game = @import("game.zig");
const http = @import("http.zig");
const store_mod = @import("store.zig");
const Store = store_mod.Store;
const Entry = store_mod.Entry;
const Allocator = std.mem.Allocator;
const Stream = std.net.Stream;

const PING_MS = 15_000;

const JoinReq = struct { name: []const u8 };
const ReadyReq = struct { token: []const u8, commitment: ?[]const u8 = null };
const TokenReq = struct { token: []const u8 };
const ShotsReq = struct { token: []const u8, cells: []u16 };
const ReportReq = struct { token: []const u8, turn: u32, hits: game.Hits };
const KickReq = struct { token: []const u8, playerId: u32 };
const RevealReq = struct { token: []const u8, salt: []const u8, ships: game.Ships };

pub fn handle(s: *Store, stream: Stream, req: http.Request, a: Allocator) !void {
    // Split "/api/games/<code>/<action>".
    var segs: [4][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.tokenizeScalar(u8, req.path, '/');
    while (it.next()) |seg| {
        if (n == segs.len) return http.jsonError(stream, 404, "Not found");
        segs[n] = seg;
        n += 1;
    }
    if (n < 2 or !std.mem.eql(u8, segs[1], "games")) return http.jsonError(stream, 404, "Not found");
    const is_get = std.mem.eql(u8, req.method, "GET");
    const is_post = std.mem.eql(u8, req.method, "POST");

    if (n == 2) {
        if (!is_post) return http.jsonError(stream, 405, "Use POST");
        s.mutex.lock();
        defer s.mutex.unlock();
        const e = s.create() catch return http.jsonError(stream, 503, "Too many games");
        const body = try std.fmt.allocPrint(a, "{{\"code\":\"{s}\"}}", .{e.g.d.code});
        return http.json(stream, 201, body);
    }

    const code = segs[2];
    if (n == 3) {
        if (!is_get) return http.jsonError(stream, 405, "Use GET");
        s.mutex.lock();
        defer s.mutex.unlock();
        const e = s.get(code) orelse return http.jsonError(stream, 404, "No such game");
        const snap = try s.snapshotAlloc(e);
        defer s.gpa.free(snap);
        return http.json(stream, 200, snap);
    }

    const action = segs[3];
    if (std.mem.eql(u8, action, "events")) {
        if (!is_get) return http.jsonError(stream, 405, "Use GET");
        return events(s, stream, code, http.queryParam(req.query, "token") orelse "");
    }
    if (!is_post) return http.jsonError(stream, 405, "Use POST");

    s.mutex.lock();
    defer s.mutex.unlock();
    const e = s.get(code) orelse return http.jsonError(stream, 404, "No such game");
    const g = &e.g;
    const opts: std.json.ParseOptions = .{ .ignore_unknown_fields = true };

    if (std.mem.eql(u8, action, "join")) {
        const body = std.json.parseFromSliceLeaky(JoinReq, a, req.body, opts) catch
            return http.jsonError(stream, 400, "Bad request body");
        var raw: [16]u8 = undefined;
        std.crypto.random.bytes(&raw);
        const token = std.fmt.bytesToHex(raw, .lower);
        const p = g.join(body.name, &token) catch |err| return gameError(stream, err);
        const resp = try std.fmt.allocPrint(a, "{{\"playerId\":{d},\"token\":\"{s}\"}}", .{ p.id, &token });
        s.changed(e);
        return http.json(stream, 200, resp);
    }

    // Every other action is authenticated by token.
    const tok = std.json.parseFromSliceLeaky(TokenReq, a, req.body, opts) catch
        return http.jsonError(stream, 400, "Bad request body");
    if (tok.token.len != 32) return http.jsonError(stream, 401, "Unknown player");
    const p = g.byToken(tok.token) orelse return http.jsonError(stream, 401, "Unknown player");

    const result: game.Error!void = blk: {
        if (std.mem.eql(u8, action, "ready")) {
            const body = std.json.parseFromSliceLeaky(ReadyReq, a, req.body, opts) catch
                return http.jsonError(stream, 400, "Bad request body");
            break :blk g.setReady(p, body.commitment);
        } else if (std.mem.eql(u8, action, "start")) {
            break :blk g.start(p, std.crypto.random);
        } else if (std.mem.eql(u8, action, "shots")) {
            const body = std.json.parseFromSliceLeaky(ShotsReq, a, req.body, opts) catch
                return http.jsonError(stream, 400, "Bad request body");
            break :blk g.fire(p, body.cells);
        } else if (std.mem.eql(u8, action, "report")) {
            const body = std.json.parseFromSliceLeaky(ReportReq, a, req.body, opts) catch
                return http.jsonError(stream, 400, "Bad request body");
            break :blk g.report(p, body.turn, body.hits);
        } else if (std.mem.eql(u8, action, "kick")) {
            const body = std.json.parseFromSliceLeaky(KickReq, a, req.body, opts) catch
                return http.jsonError(stream, 400, "Bad request body");
            break :blk g.kick(p, body.playerId, g.offlineSecs(body.playerId, std.time.milliTimestamp()));
        } else if (std.mem.eql(u8, action, "reveal")) {
            const body = std.json.parseFromSliceLeaky(RevealReq, a, req.body, opts) catch
                return http.jsonError(stream, 400, "Bad request body");
            break :blk g.reveal(p, .{ .salt = body.salt, .ships = body.ships });
        } else {
            return http.jsonError(stream, 404, "Not found");
        }
    };
    result catch |err| return gameError(stream, err);
    s.changed(e);
    return http.json(stream, 200, "{}");
}

fn gameError(stream: Stream, err: anyerror) !void {
    const status: u16 = switch (err) {
        error.NotHost, error.KickNotAllowed, error.NotYourTurn, error.NotPending => 403,
        error.NoSuchPlayer => 404,
        error.OutOfMemory => 500,
        error.BadName, error.BadCell, error.BadCommitment, error.BadReveal, error.WrongShotCount, error.DuplicateShot => 400,
        else => 409,
    };
    return http.jsonError(stream, status, game.message(err));
}

/// Server-Sent Events stream. Holds the connection open until the client goes away.
fn events(s: *Store, stream: Stream, code: []const u8, token: []const u8) !void {
    const sub = try s.gpa.create(Sub);
    defer s.gpa.destroy(sub);
    var e: *Entry = undefined;
    {
        s.mutex.lock();
        defer s.mutex.unlock();
        e = s.get(code) orelse return http.jsonError(stream, 404, "No such game");
        const pid: u32 = if (token.len == 32) (if (e.g.byToken(token)) |p| p.id else 0) else 0;
        sub.* = .{ .stream = stream, .player = pid };
        try stream.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n" ++
            "X-Accel-Buffering: no\r\nConnection: keep-alive\r\n\r\nretry: 2000\n\n");
        try e.subs.append(s.gpa, sub);
        if (pid != 0) e.g.presence[pid & 0xff].conns += 1;
        s.broadcast(e); // new viewer gets the state; others see the player come online
    }
    defer {
        s.mutex.lock();
        for (e.subs.items, 0..) |x, i| if (x == sub) {
            _ = e.subs.swapRemove(i);
            break;
        };
        if (sub.player != 0) {
            const pr = &e.g.presence[sub.player & 0xff];
            pr.conns -|= 1;
            pr.last_seen_ms = std.time.milliTimestamp();
            s.broadcast(e);
        }
        s.mutex.unlock();
    }

    // Wait for the client to hang up; ping periodically so dead peers are noticed.
    var fds = [_]std.posix.pollfd{.{ .fd = stream.handle, .events = std.posix.POLL.IN, .revents = 0 }};
    var scratch: [256]u8 = undefined;
    while (true) {
        const ready = std.posix.poll(&fds, PING_MS) catch return;
        if (ready > 0) {
            const got = stream.read(&scratch) catch return;
            if (got == 0) return; // client closed
            continue;
        }
        s.mutex.lock();
        defer s.mutex.unlock();
        if (sub.dead) return;
        stream.writeAll(": ping\n\n") catch return;
    }
}

const Sub = store_mod.Sub;
