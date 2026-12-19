//! Game registry: in-memory games, one JSON file per game on disk, and the
//! SSE subscribers that get a fresh GameState after every change.
//! Every public function must be called with `mutex` held unless noted.

const std = @import("std");
const game = @import("game.zig");
const Allocator = std.mem.Allocator;

pub const CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
pub const CODE_LEN = 6;
pub const MAX_GAMES = 5000;
pub const EXPIRE_MS: i64 = 7 * 24 * 3600 * 1000;

pub const Sub = struct {
    /// eventfd owned by the SSE thread; written to wake it up.
    wake_fd: std.posix.fd_t,
    player: u32, // 0 = spectator
    /// The client needs a fresh GameState.
    dirty: bool = false,
};

pub const Entry = struct {
    g: game.Game,
    subs: std.ArrayList(*Sub) = .empty,
};

pub const Store = struct {
    gpa: Allocator,
    mutex: std.Thread.Mutex = .{},
    games: std.StringHashMapUnmanaged(*Entry) = .empty,
    dir: std.fs.Dir,

    /// Opens (creating if needed) `<data_dir>/games` and loads every saved game.
    pub fn init(gpa: Allocator, data_dir: []const u8) !Store {
        var root = try std.fs.cwd().makeOpenPath(data_dir, .{});
        defer root.close();
        const dir = try root.makeOpenPath("games", .{ .iterate = true });
        var s: Store = .{ .gpa = gpa, .dir = dir };
        try s.loadAll();
        return s;
    }

    fn loadAll(s: *Store) !void {
        const now = std.time.milliTimestamp();
        var it = s.dir.iterate();
        while (try it.next()) |ent| {
            if (ent.kind != .file or !std.mem.endsWith(u8, ent.name, ".json")) continue;
            s.loadOne(ent.name, now) catch |err| {
                std.log.warn("skipping {s}: {s}", .{ ent.name, @errorName(err) });
            };
        }
        std.log.info("loaded {d} game(s)", .{s.games.count()});
    }

    fn loadOne(s: *Store, name: []const u8, now: i64) !void {
        const e = try s.gpa.create(Entry);
        errdefer s.gpa.destroy(e);
        e.* = .{ .g = .{ .arena = std.heap.ArenaAllocator.init(s.gpa), .d = undefined } };
        errdefer e.g.arena.deinit();
        const a = e.g.alloc();
        const bytes = try s.dir.readFileAlloc(a, name, 4 * 1024 * 1024);
        e.g.d = try std.json.parseFromSliceLeaky(game.Data, a, bytes, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        });
        for (&e.g.presence) |*p| p.last_seen_ms = now;
        try s.games.put(s.gpa, e.g.d.code, e);
    }

    pub fn get(s: *Store, raw_code: []const u8) ?*Entry {
        if (raw_code.len != CODE_LEN) return null;
        var code: [CODE_LEN]u8 = undefined;
        for (raw_code, 0..) |c, i| code[i] = std.ascii.toUpper(c);
        return s.games.get(&code);
    }

    pub fn create(s: *Store, size: u8, turn_order: game.TurnOrder) !*Entry {
        s.cleanup(std.time.milliTimestamp());
        if (s.games.count() >= MAX_GAMES) return error.TooManyGames;
        var code: [CODE_LEN]u8 = undefined;
        while (true) {
            for (&code) |*c| c.* = CODE_ALPHABET[std.crypto.random.uintLessThan(usize, CODE_ALPHABET.len)];
            if (s.games.get(&code) == null) break;
        }
        const e = try s.gpa.create(Entry);
        errdefer s.gpa.destroy(e);
        const now = std.time.milliTimestamp();
        e.* = .{ .g = .{ .arena = std.heap.ArenaAllocator.init(s.gpa), .d = undefined } };
        errdefer e.g.arena.deinit();
        e.g.d = .{
            .code = try e.g.alloc().dupe(u8, &code),
            .createdAt = now,
            .updatedAt = now,
            .size = size,
            .turnOrder = turn_order,
        };
        try s.games.put(s.gpa, e.g.d.code, e);
        try s.save(e);
        return e;
    }

    /// Atomically writes the game's JSON file (write to temp, then rename).
    pub fn save(s: *Store, e: *Entry) !void {
        var aw: std.Io.Writer.Allocating = .init(s.gpa);
        defer aw.deinit();
        try std.json.Stringify.value(e.g.d, .{}, &aw.writer);
        var name_buf: [32]u8 = undefined;
        var tmp_buf: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buf, "{s}.json", .{e.g.d.code});
        const tmp = try std.fmt.bufPrint(&tmp_buf, "{s}.json.tmp", .{e.g.d.code});
        try s.dir.writeFile(.{ .sub_path = tmp, .data = aw.written() });
        try s.dir.rename(tmp, name);
    }

    /// Call after every successful mutation: persist, then push to subscribers.
    pub fn changed(s: *Store, e: *Entry) void {
        e.g.d.updatedAt = std.time.milliTimestamp();
        s.save(e) catch |err| std.log.err("save {s}: {s}", .{ e.g.d.code, @errorName(err) });
        s.broadcast(e);
    }

    pub fn snapshotAlloc(s: *Store, e: *Entry) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(s.gpa);
        errdefer aw.deinit();
        try e.g.writeSnapshot(s.gpa, &aw.writer, std.time.milliTimestamp());
        return aw.toOwnedSlice();
    }

    /// Tells every subscriber's SSE thread to send the current GameState.
    /// Never blocks on the network: each SSE thread does its own writes.
    pub fn broadcast(s: *Store, e: *Entry) void {
        _ = s;
        for (e.subs.items) |sub| {
            sub.dirty = true;
            const one: u64 = 1;
            _ = std.posix.write(sub.wake_fd, std.mem.asBytes(&one)) catch {};
        }
    }

    /// Removes games idle for more than EXPIRE_MS (skipping any with live viewers).
    pub fn cleanup(s: *Store, now: i64) void {
        var victims: std.ArrayList([]const u8) = .empty;
        defer victims.deinit(s.gpa);
        var it = s.games.iterator();
        while (it.next()) |kv| {
            const e = kv.value_ptr.*;
            if (now - e.g.d.updatedAt > EXPIRE_MS and e.subs.items.len == 0)
                victims.append(s.gpa, kv.key_ptr.*) catch return;
        }
        for (victims.items) |code| {
            const e = s.games.fetchRemove(code).?.value;
            var name_buf: [32]u8 = undefined;
            const name = std.fmt.bufPrint(&name_buf, "{s}.json", .{code}) catch unreachable;
            s.dir.deleteFile(name) catch {};
            e.subs.deinit(s.gpa);
            e.g.arena.deinit();
            s.gpa.destroy(e);
        }
        if (victims.items.len > 0) std.log.info("expired {d} game(s)", .{victims.items.len});
    }
};

pub fn sendEvent(stream: std.net.Stream, snapshot: []const u8) !void {
    try stream.writeAll("event: state\ndata: ");
    try stream.writeAll(snapshot);
    try stream.writeAll("\n\n");
}
