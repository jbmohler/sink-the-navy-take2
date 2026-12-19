//! HTTP routes for /api/* (see API.md).

const std = @import("std");
const game = @import("game.zig");
const http = @import("http.zig");
const store_mod = @import("store.zig");
const Store = store_mod.Store;
const Entry = store_mod.Entry;
const Allocator = std.mem.Allocator;
const Stream = std.net.Stream;

const PING_MS: i32 = 15_000;

const JoinReq = struct { name: []const u8, token: ?[]const u8 = null };
const ReadyReq = struct { token: []const u8, commitment: ?[]const u8 = null, size: ?u32 = null };
const Settings = struct { size: ?u32 = null, turnOrder: ?game.TurnOrder = null };
const SettingsReq = struct { token: []const u8, size: ?u32 = null, turnOrder: ?game.TurnOrder = null };
const TokenReq = struct { token: []const u8 };
const ShotsReq = struct { token: []const u8, cells: []u16 };
const ReportReq = struct { token: []const u8, turn: u32, hits: game.Hits };
const KickReq = struct { token: []const u8, playerId: u32 };
const RevealReq = struct { token: []const u8, salt: []const u8, ships: game.Ships };

/// A response computed under the store lock and written after releasing it, so
/// a slow client never holds up anyone else.
const Reply = struct { status: u16, body: []const u8 };

fn err(a: Allocator, status: u16, msg: []const u8) Reply {
    const body = std.fmt.allocPrint(a, "{{\"error\":\"{s}\"}}", .{msg}) catch "{\"error\":\"error\"}";
    return .{ .status = status, .body = body };
}

fn isToken(t: []const u8) bool {
    if (t.len != 32) return false;
    for (t) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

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
    if (n == 4 and std.mem.eql(u8, segs[3], "events")) {
        if (!std.mem.eql(u8, req.method, "GET")) return http.jsonError(stream, 405, "Use GET");
        return events(s, stream, segs[2], http.queryParam(req.query, "token") orelse "");
    }
    const r = blk: {
        s.mutex.lock();
        defer s.mutex.unlock();
        break :blk try route(s, req, segs[0..n], a);
    };
    return http.json(stream, r.status, r.body);
}

/// Runs with `s.mutex` held. Never touches the network.
fn route(s: *Store, req: http.Request, segs: []const []const u8, a: Allocator) !Reply {
    const is_get = std.mem.eql(u8, req.method, "GET");
    const is_post = std.mem.eql(u8, req.method, "POST");

    if (segs.len == 2) {
        if (!is_post) return err(a, 405, "Use POST");
        const body: Settings = if (std.mem.trim(u8, req.body, " \t\r\n").len == 0) .{} else std.json.parseFromSliceLeaky(Settings, a, req.body, .{ .ignore_unknown_fields = true }) catch
            return err(a, 400, "Bad request body");
        const size = body.size orelse game.DEFAULT_SIZE;
        if (!game.validSize(size)) return gameError(a, error.BadSize);
        const e = s.create(@intCast(size), body.turnOrder orelse .standard) catch return err(a, 503, "Too many games");
        return .{ .status = 201, .body = try std.fmt.allocPrint(a, "{{\"code\":\"{s}\"}}", .{e.g.d.code}) };
    }

    const code = segs[2];
    if (segs.len == 3) {
        if (!is_get) return err(a, 405, "Use GET");
        const e = s.get(code) orelse return err(a, 404, "No such game");
        const snap = try s.snapshotAlloc(e);
        defer s.gpa.free(snap);
        return .{ .status = 200, .body = try a.dupe(u8, snap) };
    }

    const action = segs[3];
    if (!is_post) return err(a, 405, "Use POST");
    const e = s.get(code) orelse return err(a, 404, "No such game");
    const g = &e.g;
    const opts: std.json.ParseOptions = .{ .ignore_unknown_fields = true };

    if (std.mem.eql(u8, action, "join")) {
        const body = std.json.parseFromSliceLeaky(JoinReq, a, req.body, opts) catch
            return err(a, 400, "Bad request body");
        var token: [32]u8 = undefined;
        if (body.token) |t| {
            // Client-chosen token: makes join safe to retry if the reply was lost.
            if (!isToken(t)) return err(a, 400, "Bad token");
            @memcpy(&token, t);
            if (g.byToken(&token)) |p| return joined(a, p);
        } else {
            var raw: [16]u8 = undefined;
            std.crypto.random.bytes(&raw);
            token = std.fmt.bytesToHex(raw, .lower);
        }
        const p = g.join(body.name, &token) catch |e2| return gameError(a, e2);
        const resp = joined(a, p);
        s.changed(e);
        return resp;
    }

    // Every other action is authenticated by token.
    const tok = std.json.parseFromSliceLeaky(TokenReq, a, req.body, opts) catch
        return err(a, 400, "Bad request body");
    if (tok.token.len != 32) return err(a, 401, "Unknown player");
    const p = g.byToken(tok.token) orelse return err(a, 401, "Unknown player");

    const result: game.Error!void = blk: {
        if (std.mem.eql(u8, action, "ready")) {
            const body = std.json.parseFromSliceLeaky(ReadyReq, a, req.body, opts) catch
                return err(a, 400, "Bad request body");
            break :blk g.setReady(p, body.commitment, body.size);
        } else if (std.mem.eql(u8, action, "settings")) {
            const body = std.json.parseFromSliceLeaky(SettingsReq, a, req.body, opts) catch
                return err(a, 400, "Bad request body");
            break :blk g.configure(p, body.size, body.turnOrder);
        } else if (std.mem.eql(u8, action, "start")) {
            break :blk g.start(p, std.crypto.random);
        } else if (std.mem.eql(u8, action, "shots")) {
            const body = std.json.parseFromSliceLeaky(ShotsReq, a, req.body, opts) catch
                return err(a, 400, "Bad request body");
            break :blk g.fire(p, body.cells);
        } else if (std.mem.eql(u8, action, "report")) {
            const body = std.json.parseFromSliceLeaky(ReportReq, a, req.body, opts) catch
                return err(a, 400, "Bad request body");
            break :blk g.report(p, body.turn, body.hits);
        } else if (std.mem.eql(u8, action, "kick")) {
            const body = std.json.parseFromSliceLeaky(KickReq, a, req.body, opts) catch
                return err(a, 400, "Bad request body");
            break :blk g.kick(p, body.playerId, g.offlineSecs(body.playerId, std.time.milliTimestamp()));
        } else if (std.mem.eql(u8, action, "reveal")) {
            const body = std.json.parseFromSliceLeaky(RevealReq, a, req.body, opts) catch
                return err(a, 400, "Bad request body");
            break :blk g.reveal(p, .{ .salt = body.salt, .ships = body.ships });
        } else {
            return err(a, 404, "Not found");
        }
    };
    result catch |e2| return gameError(a, e2);
    s.changed(e);
    return .{ .status = 200, .body = "{}" };
}

fn joined(a: Allocator, p: *const game.Player) Reply {
    const body = std.fmt.allocPrint(a, "{{\"playerId\":{d},\"token\":\"{s}\"}}", .{ p.id, p.token }) catch
        return .{ .status = 500, .body = "{\"error\":\"Out of memory\"}" };
    return .{ .status = 200, .body = body };
}

fn gameError(a: Allocator, e: anyerror) Reply {
    const status: u16 = switch (e) {
        error.NotHost, error.KickNotAllowed, error.NotYourTurn, error.NotPending => 403,
        error.NoSuchPlayer => 404,
        error.OutOfMemory => 500,
        error.BadName, error.BadSize, error.BadCell, error.BadCommitment, error.BadReveal, error.WrongShotCount, error.DuplicateShot => 400,
        else => 409,
    };
    return err(a, status, game.message(e));
}

/// Server-Sent Events stream. Holds the connection open until the client goes away.
/// Other threads never write to this socket: `Store.broadcast` only marks the sub
/// dirty and wakes it through its eventfd; this thread builds the snapshot under the
/// lock and writes it after releasing the lock.
fn events(s: *Store, stream: Stream, code: []const u8, token: []const u8) !void {
    const linux = std.os.linux;
    const efd = try std.posix.eventfd(0, linux.EFD.NONBLOCK | linux.EFD.CLOEXEC);
    defer std.posix.close(efd);
    const sub = try s.gpa.create(Sub);
    defer s.gpa.destroy(sub);
    const e: *Entry = (blk: {
        s.mutex.lock();
        defer s.mutex.unlock();
        const ent = s.get(code) orelse break :blk null;
        const pid: u32 = if (token.len == 32) (if (ent.g.byToken(token)) |p| p.id else 0) else 0;
        sub.* = .{ .wake_fd = efd, .player = pid, .dirty = true };
        try ent.subs.append(s.gpa, sub);
        if (pid != 0) ent.g.presence[pid & 0xff].conns += 1;
        s.broadcast(ent); // others see the player come online; we get the state below
        break :blk ent;
    }) orelse return http.jsonError(stream, 404, "No such game");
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

    stream.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n" ++
        "X-Accel-Buffering: no\r\nConnection: keep-alive\r\n\r\nretry: 2000\n\n") catch return;

    // Send state whenever woken; ping when idle so dead peers are noticed;
    // stop when the client hangs up.
    var fds = [_]std.posix.pollfd{
        .{ .fd = stream.handle, .events = std.posix.POLL.IN, .revents = 0 },
        .{ .fd = efd, .events = std.posix.POLL.IN, .revents = 0 },
    };
    var scratch: [256]u8 = undefined;
    var timeout: i32 = 0; // dirty from the start: send the first state right away
    while (true) {
        const ready = std.posix.poll(&fds, timeout) catch return;
        timeout = PING_MS;
        if (fds[0].revents != 0) {
            const got = stream.read(&scratch) catch return;
            if (got == 0) return; // client closed
        }
        if (fds[1].revents != 0) {
            var cnt: [8]u8 = undefined;
            _ = std.posix.read(efd, &cnt) catch {};
        }
        const snap: ?[]u8 = blk: {
            s.mutex.lock();
            defer s.mutex.unlock();
            if (!sub.dirty) break :blk null;
            sub.dirty = false;
            break :blk s.snapshotAlloc(e) catch null;
        };
        if (snap) |b| {
            defer s.gpa.free(b);
            store_mod.sendEvent(stream, b) catch return;
        } else if (ready == 0) {
            stream.writeAll(": ping\n\n") catch return;
        }
    }
}

const Sub = store_mod.Sub;
