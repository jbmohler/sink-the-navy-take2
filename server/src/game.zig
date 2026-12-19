//! Game model and rules. Pure logic: no I/O, no locking.
//! All game data lives in the game's arena; mutation copies slices into the
//! arena (old copies are simply abandoned, and games are small).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Board sizes the host can choose (columns = rows): small, standard, large.
pub const SIZES = [_]u8{ 12, 14, 16 };
pub const DEFAULT_SIZE = 14;
pub const MAX_PLAYERS = 12;
pub const MAX_NAME_CHARS = 20;
pub const KICK_OFFLINE_SECS = 60;
/// Ship sizes in type order B, C, D, S.
pub const ship_len = [4]u8{ 5, 4, 3, 2 };

pub const Hits = struct {
    B: u8 = 0,
    C: u8 = 0,
    D: u8 = 0,
    S: u8 = 0,

    pub fn get(h: Hits, i: usize) u8 {
        return switch (i) {
            0 => h.B,
            1 => h.C,
            2 => h.D,
            else => h.S,
        };
    }
    pub fn add(h: *Hits, i: usize, v: u8) void {
        switch (i) {
            0 => h.B += v,
            1 => h.C += v,
            2 => h.D += v,
            else => h.S += v,
        }
    }
    pub fn total(h: Hits) u32 {
        return @as(u32, h.B) + h.C + h.D + h.S;
    }
};

pub const Report = struct { player: u32, hits: Hits };

pub const Turn = struct {
    n: u32,
    shooter: u32,
    cells: []u16,
    reports: []Report,
    done: bool,
    /// Snake order: taken while the rotation runs backward through `order`.
    back: bool = false,
};

pub const Ships = struct { B: []u16, C: []u16, D: []u16, S: []u16 };
pub const Reveal = struct { salt: []const u8, ships: Ships };

pub const Player = struct {
    id: u32,
    name: []const u8,
    token: []const u8,
    commitment: ?[]const u8 = null,
    eliminated: bool = false,
    eliminatedTurn: u32 = 0,
    kicked: bool = false,
    reveal: ?Reveal = null,

    pub fn active(p: Player) bool {
        return !p.eliminated and !p.kicked;
    }
};

pub const Phase = enum { lobby, playing, finished };

/// standard: 1, 2, …, n, 1, 2, …  snake: 1, 2, …, n, n, …, 2, 1, 1, 2, …
pub const TurnOrder = enum { standard, snake };

pub fn validSize(n: u32) bool {
    for (SIZES) |z| if (z == n) return true;
    return false;
}

/// Everything persisted to disk for a game.
pub const Data = struct {
    code: []const u8,
    createdAt: i64,
    updatedAt: i64,
    phase: Phase = .lobby,
    /// Board is size × size cells. Fixed once the game starts.
    size: u8 = DEFAULT_SIZE,
    turnOrder: TurnOrder = .standard,
    hostId: u32 = 0,
    nextId: u32 = 1,
    players: []Player = &.{},
    order: []u32 = &.{},
    turns: []Turn = &.{},
    winners: []u32 = &.{},
};

pub const Error = error{
    GameStarted,
    GameFull,
    BadName,
    NameTaken,
    NotHost,
    NotEnoughPlayers,
    NotAllReady,
    NotPlaying,
    NotYourTurn,
    WrongShotCount,
    BadCell,
    DuplicateShot,
    AlreadyShot,
    NotReporting,
    WrongTurn,
    NotPending,
    ImpossibleHits,
    NotFinished,
    AlreadyRevealed,
    BadCommitment,
    BadReveal,
    NoSuchPlayer,
    KickNotAllowed,
    BadSize,
    SizeChanged,
    OutOfMemory,
};

pub fn message(e: anyerror) []const u8 {
    return switch (e) {
        error.GameStarted => "The game has already started",
        error.GameFull => "The game is full",
        error.BadName => "Name must be 1-20 printable characters",
        error.NameTaken => "That name is already taken",
        error.NotHost => "Only the host can do that",
        error.NotEnoughPlayers => "At least 2 players are needed",
        error.NotAllReady => "Not every player has placed their ships",
        error.NotPlaying => "The game is not in progress",
        error.NotYourTurn => "It is not your turn to shoot",
        error.WrongShotCount => "Wrong number of shots",
        error.BadCell => "Invalid cell",
        error.DuplicateShot => "The same cell was shot twice",
        error.AlreadyShot => "That cell has already been shot",
        error.NotReporting => "No hit reports are expected now",
        error.WrongTurn => "Report is for the wrong turn",
        error.NotPending => "You don't need to report this turn",
        error.ImpossibleHits => "Reported hits are impossible",
        error.NotFinished => "The game is not finished",
        error.AlreadyRevealed => "Board already revealed",
        error.BadCommitment => "Commitment must be 64 lowercase hex characters",
        error.BadReveal => "Malformed board reveal",
        error.NoSuchPlayer => "No such player",
        error.KickNotAllowed => "You can't remove that player",
        error.BadSize => "Board size must be 12, 14 or 16",
        error.SizeChanged => "The board size has changed; place your ships again",
        error.OutOfMemory => "Out of memory",
        else => "Error",
    };
}

fn appendOne(comptime T: type, a: Allocator, old: []T, item: T) Allocator.Error![]T {
    const n = try a.alloc(T, old.len + 1);
    @memcpy(n[0..old.len], old);
    n[old.len] = item;
    return n;
}

pub const Presence = struct { conns: u32 = 0, last_seen_ms: i64 = 0 };

pub const Game = struct {
    arena: std.heap.ArenaAllocator,
    d: Data,
    /// Runtime-only: SSE connection count per player id (ids are < 256).
    presence: [256]Presence = [_]Presence{.{}} ** 256,

    pub fn alloc(g: *Game) Allocator {
        return g.arena.allocator();
    }

    pub fn player(g: *Game, id: u32) ?*Player {
        for (g.d.players) |*p| if (p.id == id) return p;
        return null;
    }

    pub fn byToken(g: *Game, token: []const u8) ?*Player {
        for (g.d.players) |*p| {
            if (p.token.len == token.len and std.crypto.timing_safe.eql([32]u8, p.token[0..32].*, token[0..32].*))
                return p;
        }
        return null;
    }

    pub fn lastTurn(g: *Game) ?*Turn {
        if (g.d.turns.len == 0) return null;
        return &g.d.turns[g.d.turns.len - 1];
    }

    /// Hits per ship type taken by player `id` in completed turns.
    pub fn hitsOn(g: *Game, id: u32) Hits {
        var h: Hits = .{};
        for (g.d.turns) |t| {
            if (!t.done) continue;
            for (t.reports) |r| if (r.player == id) {
                for (0..4) |i| h.add(i, r.hits.get(i));
            };
        }
        return h;
    }

    pub fn shipsAfloat(g: *Game, id: u32) u32 {
        const h = g.hitsOn(id);
        var n: u32 = 0;
        for (0..4) |i| {
            if (h.get(i) < ship_len[i]) n += 1;
        }
        return n;
    }

    pub fn cellCount(g: *Game) u32 {
        return @as(u32, g.d.size) * g.d.size;
    }

    fn activeAt(g: *Game, idx: usize) bool {
        const p = g.player(g.d.order[idx]) orelse return false;
        return p.active();
    }

    const Shooter = struct { id: u32, back: bool };

    /// Who shoots the current (or next) turn, and the snake direction for that turn.
    fn nextShooter(g: *Game) ?Shooter {
        if (g.d.phase != .playing or g.d.order.len == 0) return null;
        const n = g.d.order.len;
        const t = g.lastTurn() orelse {
            for (0..n) |i| if (g.activeAt(i)) return .{ .id = g.d.order[i], .back = false };
            return null;
        };
        if (!t.done) return .{ .id = t.shooter, .back = t.back };
        const idx = std.mem.indexOfScalar(u32, g.d.order, t.shooter) orelse 0;
        switch (g.d.turnOrder) {
            .standard => {
                for (1..n + 1) |i| {
                    const j = (idx + i) % n;
                    if (g.activeAt(j)) return .{ .id = g.d.order[j], .back = false };
                }
                return null;
            },
            .snake => {
                // Carry on in the same direction; at the end of the line turn around,
                // starting with the same seat, so the player at each end shoots twice.
                if (scan(g, idx, t.back, false)) |j| return .{ .id = g.d.order[j], .back = t.back };
                if (scan(g, idx, !t.back, true)) |j| return .{ .id = g.d.order[j], .back = !t.back };
                return null;
            },
        }
    }

    /// First active seat from `idx` (included or not) walking forward or backward.
    fn scan(g: *Game, idx: usize, back: bool, inclusive: bool) ?usize {
        var j: isize = @intCast(idx);
        const step: isize = if (back) -1 else 1;
        if (!inclusive) j += step;
        while (j >= 0 and j < g.d.order.len) : (j += step) {
            if (g.activeAt(@intCast(j))) return @intCast(j);
        }
        return null;
    }

    pub fn currentShooter(g: *Game) ?u32 {
        return if (g.nextShooter()) |s| s.id else null;
    }

    pub fn isReporting(g: *Game) bool {
        if (g.d.phase != .playing) return false;
        const t = g.lastTurn() orelse return false;
        return !t.done;
    }

    pub fn currentTurnNumber(g: *Game) u32 {
        return switch (g.d.phase) {
            .lobby => 0,
            .finished => @intCast(g.d.turns.len),
            .playing => if (g.isReporting()) @intCast(g.d.turns.len) else @intCast(g.d.turns.len + 1),
        };
    }

    fn hasReported(t: *const Turn, id: u32) bool {
        for (t.reports) |r| if (r.player == id) return true;
        return false;
    }

    /// Player ids that still owe a report for the current turn.
    pub fn pendingReports(g: *Game, a: Allocator) ![]u32 {
        var list: std.ArrayList(u32) = .empty;
        if (!g.isReporting()) return list.toOwnedSlice(a);
        const t = g.lastTurn().?;
        for (g.d.players) |p| {
            if (p.active() and !hasReported(t, p.id)) try list.append(a, p.id);
        }
        return list.toOwnedSlice(a);
    }

    // ---------------------------------------------------------------- lobby

    pub fn join(g: *Game, raw_name: []const u8, token: []const u8) Error!*Player {
        if (g.d.phase != .lobby) return error.GameStarted;
        if (g.d.players.len >= MAX_PLAYERS or g.d.nextId > 255) return error.GameFull;
        const name = std.mem.trim(u8, raw_name, " \t\r\n");
        if (name.len == 0 or name.len > 80) return error.BadName;
        if (!std.unicode.utf8ValidateSlice(name)) return error.BadName;
        const chars = std.unicode.utf8CountCodepoints(name) catch return error.BadName;
        if (chars > MAX_NAME_CHARS) return error.BadName;
        for (name) |c| if (c < 0x20 or c == 0x7f) return error.BadName;
        for (g.d.players) |p| {
            if (std.ascii.eqlIgnoreCase(p.name, name)) return error.NameTaken;
        }
        const a = g.alloc();
        const p: Player = .{
            .id = g.d.nextId,
            .name = try a.dupe(u8, name),
            .token = try a.dupe(u8, token),
        };
        g.d.nextId += 1;
        g.d.players = try appendOne(Player, a, g.d.players, p);
        if (g.d.hostId == 0) g.d.hostId = p.id;
        return &g.d.players[g.d.players.len - 1];
    }

    /// `size`, if given, is the board size the client placed its ships on.
    pub fn setReady(g: *Game, p: *Player, commitment: ?[]const u8, size: ?u32) Error!void {
        if (g.d.phase != .lobby) return error.GameStarted;
        if (commitment) |c| {
            if (size) |z| if (z != g.d.size) return error.SizeChanged;
            if (c.len != 64) return error.BadCommitment;
            for (c) |ch| if (!std.ascii.isDigit(ch) and !(ch >= 'a' and ch <= 'f')) return error.BadCommitment;
            p.commitment = try g.alloc().dupe(u8, c);
        } else {
            p.commitment = null;
        }
    }

    /// Host only, in the lobby. A new board size un-readies everyone: their
    /// commitments name cells of the old board.
    pub fn configure(g: *Game, p: *Player, size: ?u32, turn_order: ?TurnOrder) Error!void {
        if (g.d.phase != .lobby) return error.GameStarted;
        if (p.id != g.d.hostId) return error.NotHost;
        if (size) |z| {
            if (!validSize(z)) return error.BadSize;
            if (z != g.d.size) {
                g.d.size = @intCast(z);
                for (g.d.players) |*q| q.commitment = null;
            }
        }
        if (turn_order) |o| g.d.turnOrder = o;
    }

    pub fn start(g: *Game, p: *Player, rand: std.Random) Error!void {
        if (g.d.phase != .lobby) return error.GameStarted;
        if (p.id != g.d.hostId) return error.NotHost;
        if (g.d.players.len < 2) return error.NotEnoughPlayers;
        for (g.d.players) |q| if (q.commitment == null) return error.NotAllReady;
        const order = try g.alloc().alloc(u32, g.d.players.len);
        for (g.d.players, 0..) |q, i| order[i] = q.id;
        rand.shuffle(u32, order);
        g.d.order = order;
        g.d.phase = .playing;
    }

    // -------------------------------------------------------------- playing

    pub fn fire(g: *Game, p: *Player, cells: []const u16) Error!void {
        if (g.d.phase != .playing) return error.NotPlaying;
        if (g.isReporting()) return error.NotYourTurn;
        const who = g.nextShooter() orelse return error.NotYourTurn;
        if (who.id != p.id) return error.NotYourTurn;
        if (cells.len != g.shipsAfloat(p.id)) return error.WrongShotCount;
        for (cells, 0..) |c, i| {
            if (c >= g.cellCount()) return error.BadCell;
            for (cells[0..i]) |d| if (d == c) return error.DuplicateShot;
            for (g.d.turns) |t| {
                if (std.mem.indexOfScalar(u16, t.cells, c) != null) return error.AlreadyShot;
            }
        }
        const a = g.alloc();
        g.d.turns = try appendOne(Turn, a, g.d.turns, .{
            .n = @intCast(g.d.turns.len + 1),
            .shooter = p.id,
            .cells = try a.dupe(u16, cells),
            .reports = &.{},
            .done = false,
            .back = who.back,
        });
    }

    pub fn report(g: *Game, p: *Player, turn_n: u32, hits: Hits) Error!void {
        if (!g.isReporting()) return error.NotReporting;
        const t = g.lastTurn().?;
        if (t.n != turn_n) return error.WrongTurn;
        if (!p.active() or hasReported(t, p.id)) return error.NotPending;
        const before = g.hitsOn(p.id);
        for (0..4) |i| {
            if (@as(u32, before.get(i)) + hits.get(i) > ship_len[i]) return error.ImpossibleHits;
        }
        if (hits.total() > t.cells.len) return error.ImpossibleHits;
        t.reports = try appendOne(Report, g.alloc(), t.reports, .{ .player = p.id, .hits = hits });
        try g.maybeFinishTurn();
    }

    /// Completes the current turn once every active player has reported.
    fn maybeFinishTurn(g: *Game) Error!void {
        if (!g.isReporting()) return;
        const t = g.lastTurn().?;
        for (g.d.players) |p| {
            if (p.active() and !hasReported(t, p.id)) return;
        }
        t.done = true;

        // Players still in the game when this turn was taken.
        var before: [MAX_PLAYERS]u32 = undefined;
        var nb: usize = 0;
        for (g.d.players) |p| if (p.active()) {
            before[nb] = p.id;
            nb += 1;
        };
        for (g.d.players) |*p| {
            if (p.active() and g.shipsAfloat(p.id) == 0) {
                p.eliminated = true;
                p.eliminatedTurn = t.n;
            }
        }
        try g.checkEnd(before[0..nb]);
    }

    /// Ends the game when fewer than two players remain. If nobody remains,
    /// `candidates` (everyone in at the start of the final turn) tie.
    fn checkEnd(g: *Game, candidates: []const u32) Error!void {
        var remaining: [MAX_PLAYERS]u32 = undefined;
        var n: usize = 0;
        for (g.d.players) |p| if (p.active()) {
            remaining[n] = p.id;
            n += 1;
        };
        if (n >= 2) return;
        const winners = if (n == 1) remaining[0..1] else candidates;
        g.d.winners = try g.alloc().dupe(u32, winners);
        g.d.phase = .finished;
    }

    pub fn kick(g: *Game, actor: *Player, target_id: u32, target_offline_secs: i64) Error!void {
        switch (g.d.phase) {
            .lobby => {
                if (actor.id != g.d.hostId and actor.id != target_id) return error.NotHost;
                const idx = for (g.d.players, 0..) |p, i| {
                    if (p.id == target_id) break i;
                } else return error.NoSuchPlayer;
                const a = g.alloc();
                const n = try a.alloc(Player, g.d.players.len - 1);
                @memcpy(n[0..idx], g.d.players[0..idx]);
                @memcpy(n[idx..], g.d.players[idx + 1 ..]);
                g.d.players = n;
                if (g.d.hostId == target_id) g.d.hostId = if (n.len > 0) n[0].id else 0;
            },
            .playing => {
                const target = g.player(target_id) orelse return error.NoSuchPlayer;
                if (!target.active()) return error.KickNotAllowed;
                const allowed = actor.id == g.d.hostId or actor.id == target_id or
                    (actor.active() and target_offline_secs >= KICK_OFFLINE_SECS);
                if (!allowed) return error.KickNotAllowed;
                var before: [MAX_PLAYERS]u32 = undefined;
                var nb: usize = 0;
                for (g.d.players) |p| if (p.active() and p.id != target_id) {
                    before[nb] = p.id;
                    nb += 1;
                };
                target.kicked = true;
                if (g.isReporting()) try g.maybeFinishTurn();
                if (g.d.phase == .playing) try g.checkEnd(before[0..nb]);
            },
            .finished => return error.NotPlaying,
        }
    }

    /// Accepted once the game is over, or earlier from a player who is out (all ships
    /// sunk, or removed). An early reveal is stored but kept out of snapshots until the
    /// game finishes, so it can't leak which shots hit whom while play continues.
    pub fn reveal(g: *Game, p: *Player, r: Reveal) Error!void {
        const out = p.eliminated or p.kicked;
        if (g.d.phase != .finished and !(g.d.phase == .playing and out)) return error.NotFinished;
        if (p.reveal != null) return error.AlreadyRevealed;
        if (r.salt.len != 64) return error.BadReveal;
        for (r.salt) |ch| if (!std.ascii.isHex(ch)) return error.BadReveal;
        const a = g.alloc();
        const lists = [4][]u16{ r.ships.B, r.ships.C, r.ships.D, r.ships.S };
        var copies: [4][]u16 = undefined;
        for (lists, 0..) |l, i| {
            if (l.len > 5) return error.BadReveal;
            for (l) |c| if (c >= g.cellCount()) return error.BadReveal;
            copies[i] = try a.dupe(u16, l);
        }
        p.reveal = .{
            .salt = try a.dupe(u8, r.salt),
            .ships = .{ .B = copies[0], .C = copies[1], .D = copies[2], .S = copies[3] },
        };
    }

    // ------------------------------------------------------------- snapshot

    const PublicHits = struct { B: []u32, C: []u32, D: []u32, S: []u32 };
    const PublicPlayer = struct {
        id: u32,
        name: []const u8,
        ready: bool,
        commitment: ?[]const u8,
        online: bool,
        offlineSecs: i64,
        eliminated: bool,
        eliminatedTurn: u32,
        kicked: bool,
        hits: PublicHits,
        revealed: bool,
        reveal: ?Reveal,
    };

    pub fn offlineSecs(g: *Game, id: u32, now_ms: i64) i64 {
        const pr = g.presence[id & 0xff];
        if (pr.conns > 0) return 0;
        return @divTrunc(@max(0, now_ms - pr.last_seen_ms), 1000);
    }

    /// Writes the public GameState JSON (see API.md). Never includes tokens.
    pub fn writeSnapshot(g: *Game, gpa: Allocator, w: *std.Io.Writer, now_ms: i64) !void {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();

        const players = try a.alloc(PublicPlayer, g.d.players.len);
        for (g.d.players, 0..) |p, i| {
            var lists: [4]std.ArrayList(u32) = .{ .empty, .empty, .empty, .empty };
            for (g.d.turns) |t| {
                if (!t.done) continue;
                for (t.reports) |r| if (r.player == p.id) {
                    for (0..4) |k| {
                        for (0..r.hits.get(k)) |_| try lists[k].append(a, t.n);
                    }
                };
            }
            players[i] = .{
                .id = p.id,
                .name = p.name,
                .ready = p.commitment != null,
                .commitment = p.commitment,
                .online = g.presence[p.id & 0xff].conns > 0,
                .offlineSecs = g.offlineSecs(p.id, now_ms),
                .eliminated = p.eliminated,
                .eliminatedTurn = p.eliminatedTurn,
                .kicked = p.kicked,
                .hits = .{ .B = lists[0].items, .C = lists[1].items, .D = lists[2].items, .S = lists[3].items },
                .revealed = p.reveal != null,
                .reveal = if (g.d.phase == .finished) p.reveal else null,
            };
        }
        const shooter = g.currentShooter();
        try std.json.Stringify.value(.{
            .code = g.d.code,
            .phase = g.d.phase,
            .size = g.d.size,
            .turnOrder = g.d.turnOrder,
            .hostId = g.d.hostId,
            .players = players,
            .order = g.d.order,
            .turn = g.currentTurnNumber(),
            .turnPhase = @as(?[]const u8, if (g.d.phase != .playing) null else if (g.isReporting()) "reporting" else "shooting"),
            .currentPlayerId = shooter,
            .shotsAllowed = if (shooter) |s| g.shipsAfloat(s) else 0,
            .pendingReports = try g.pendingReports(a),
            .turns = g.d.turns,
            .winners = g.d.winners,
        }, .{}, w);
    }
};

// ------------------------------------------------------------------ tests

const testing = std.testing;

fn testGame() Game {
    return .{
        .arena = std.heap.ArenaAllocator.init(testing.allocator),
        .d = .{ .code = "TEST22", .createdAt = 0, .updatedAt = 0 },
    };
}

fn tok(comptime c: u8) []const u8 {
    return &([_]u8{c} ** 32);
}

test "lobby join and start" {
    var g = testGame();
    defer g.arena.deinit();
    const a = try g.join("Alice", tok('a'));
    _ = try g.join("Bob", tok('b'));
    try testing.expectError(error.NameTaken, g.join("alice", tok('c')));
    try testing.expectError(error.BadName, g.join("   ", tok('c')));
    try testing.expectError(error.NotAllReady, g.start(g.player(1).?, std.crypto.random));
    try g.setReady(g.player(1).?, "a" ** 64, null);
    try g.setReady(g.player(2).?, "b" ** 64, null);
    try testing.expectError(error.NotHost, g.start(g.player(2).?, std.crypto.random));
    try g.start(g.player(1).?, std.crypto.random);
    try testing.expectEqual(Phase.playing, g.d.phase);
    try testing.expectEqual(@as(usize, 2), g.d.order.len);
    _ = a;
}

test "turns, sinking, elimination and win" {
    var g = testGame();
    defer g.arena.deinit();
    _ = try g.join("A", tok('a'));
    _ = try g.join("B", tok('b'));
    try g.setReady(g.player(1).?, "a" ** 64, null);
    try g.setReady(g.player(2).?, "b" ** 64, null);
    try g.start(g.player(1).?, std.crypto.random);
    g.d.order[0] = 1;
    g.d.order[1] = 2;

    var next_cell: u16 = 0;
    // A shoots; B reports a hit on every shot until all of B's ships sink.
    // B has 14 ship cells; each A turn fires 4 shots.
    var guard: usize = 0;
    while (g.d.phase == .playing) : (guard += 1) {
        try testing.expect(guard < 100);
        const s = g.currentShooter().?;
        const shooter = g.player(s).?;
        const n = g.shipsAfloat(s);
        var cells: [4]u16 = undefined;
        for (0..n) |i| {
            cells[i] = next_cell;
            next_cell += 1;
        }
        try testing.expectError(error.NotYourTurn, g.fire(g.player(if (s == 1) 2 else 1).?, cells[0..n]));
        try g.fire(shooter, cells[0..n]);
        const t = g.lastTurn().?.n;
        try testing.expectError(error.WrongTurn, g.report(g.player(1).?, t + 1, .{}));
        try g.report(g.player(1).?, t, .{});
        if (s == 1) {
            // Fill B's ships in order with the shots.
            var h: Hits = .{};
            var left: u8 = @intCast(n);
            const got = g.hitsOn(2);
            for (0..4) |k| {
                const room = ship_len[k] - got.get(k);
                const take = @min(room, left);
                h.add(k, take);
                left -= take;
            }
            try g.report(g.player(2).?, t, h);
        } else {
            try g.report(g.player(2).?, t, .{});
        }
    }
    try testing.expectEqual(Phase.finished, g.d.phase);
    try testing.expectEqualSlices(u32, &.{1}, g.d.winners);
    try testing.expect(g.player(2).?.eliminated);
}

test "eliminated player may reveal early; hidden until the game ends" {
    var g = testGame();
    defer g.arena.deinit();
    _ = try g.join("A", tok('a'));
    _ = try g.join("B", tok('b'));
    _ = try g.join("C", tok('c'));
    for (1..4) |i| try g.setReady(g.player(@intCast(i)).?, "a" ** 64, null);
    try g.start(g.player(1).?, std.crypto.random);
    var cells = [_]u16{ 1, 2 };
    const r: Reveal = .{ .salt = "0" ** 64, .ships = .{ .B = &.{}, .C = &.{}, .D = &.{}, .S = cells[0..] } };
    try testing.expectError(error.NotFinished, g.reveal(g.player(3).?, r));
    try g.kick(g.player(1).?, 3, 0);
    try testing.expectEqual(Phase.playing, g.d.phase);
    try g.reveal(g.player(3).?, r);
    try testing.expectError(error.AlreadyRevealed, g.reveal(g.player(3).?, r));

    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try g.writeSnapshot(testing.allocator, &aw.writer, 0);
    try testing.expect(std.mem.indexOf(u8, aw.written(), "\"revealed\":true,\"reveal\":null") != null);
    try testing.expect(std.mem.indexOf(u8, aw.written(), "0000000000") == null);
}

test "already shot cell and impossible hits rejected" {
    var g = testGame();
    defer g.arena.deinit();
    _ = try g.join("A", tok('a'));
    _ = try g.join("B", tok('b'));
    try g.setReady(g.player(1).?, "a" ** 64, null);
    try g.setReady(g.player(2).?, "b" ** 64, null);
    try g.start(g.player(1).?, std.crypto.random);
    const s = g.player(g.currentShooter().?).?;
    try testing.expectError(error.WrongShotCount, g.fire(s, &.{ 1, 2 }));
    try testing.expectError(error.DuplicateShot, g.fire(s, &.{ 1, 2, 3, 1 }));
    try g.fire(s, &.{ 1, 2, 3, 4 });
    try testing.expectError(error.ImpossibleHits, g.report(g.player(1).?, 1, .{ .S = 3 }));
    try testing.expectError(error.ImpossibleHits, g.report(g.player(1).?, 1, .{ .B = 5 }));
    try g.report(g.player(1).?, 1, .{});
    try g.report(g.player(2).?, 1, .{});
    const s2 = g.player(g.currentShooter().?).?;
    try testing.expectError(error.AlreadyShot, g.fire(s2, &.{ 1, 5, 6, 7 }));
}

test "tie when last players sink together" {
    var g = testGame();
    defer g.arena.deinit();
    _ = try g.join("A", tok('a'));
    _ = try g.join("B", tok('b'));
    _ = try g.join("C", tok('c'));
    for (1..4) |i| try g.setReady(g.player(@intCast(i)).?, "a" ** 64, null);
    try g.start(g.player(1).?, std.crypto.random);
    // Pretend earlier turns left A and B each with one submarine cell, and C kicked.
    try g.kick(g.player(1).?, 3, 0);
    try testing.expectEqual(Phase.playing, g.d.phase);
    const pre: Hits = .{ .B = 5, .C = 4, .D = 3, .S = 1 };
    const a = g.alloc();
    const reps = try a.alloc(Report, 2);
    reps[0] = .{ .player = 1, .hits = pre };
    reps[1] = .{ .player = 2, .hits = pre };
    g.d.order = try a.dupe(u32, &.{ 1, 2, 3 });
    g.d.turns = try appendOne(Turn, a, g.d.turns, .{ .n = 1, .shooter = 3, .cells = try a.dupe(u16, &.{100}), .reports = reps, .done = true });
    try testing.expectEqual(@as(?u32, 1), g.currentShooter());
    try testing.expectEqual(@as(u32, 1), g.shipsAfloat(1));
    try g.fire(g.player(1).?, &.{50});
    try g.report(g.player(1).?, 2, .{ .S = 1 });
    try g.report(g.player(2).?, 2, .{ .S = 1 });
    try testing.expectEqual(Phase.finished, g.d.phase);
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, g.d.winners);
}

test "snapshot serializes" {
    var g = testGame();
    defer g.arena.deinit();
    _ = try g.join("Al \"q\"", tok('a'));
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try g.writeSnapshot(testing.allocator, &aw.writer, 0);
    try testing.expect(std.mem.indexOf(u8, aw.written(), "\"phase\":\"lobby\"") != null);
    try testing.expect(std.mem.indexOf(u8, aw.written(), "aaaa") == null); // token not leaked
}

/// Plays turns with no hits until `want.len` turns are done; checks the shooters.
fn expectShooters(g: *Game, want: []const u32) !void {
    var next_cell: u16 = 0;
    for (g.d.turns) |t| next_cell += @intCast(t.cells.len);
    for (want) |id| {
        try testing.expectEqual(@as(?u32, id), g.currentShooter());
        var cells: [4]u16 = undefined;
        const n = g.shipsAfloat(id);
        for (0..n) |i| {
            cells[i] = next_cell;
            next_cell += 1;
        }
        try g.fire(g.player(id).?, cells[0..n]);
        const t = g.lastTurn().?.n;
        for (g.d.players) |p| if (p.active()) try g.report(g.player(p.id).?, t, .{});
    }
}

fn startThree(g: *Game, order: TurnOrder) !void {
    _ = try g.join("A", tok('a'));
    _ = try g.join("B", tok('b'));
    _ = try g.join("C", tok('c'));
    try g.configure(g.player(1).?, null, order);
    for (1..4) |i| try g.setReady(g.player(@intCast(i)).?, "a" ** 64, null);
    try g.start(g.player(1).?, std.crypto.random);
    @memcpy(g.d.order, &[_]u32{ 1, 2, 3 });
}

test "standard turn order" {
    var g = testGame();
    defer g.arena.deinit();
    try startThree(&g, .standard);
    try expectShooters(&g, &.{ 1, 2, 3, 1, 2, 3, 1 });
}

test "snake turn order: the player at each end shoots twice" {
    var g = testGame();
    defer g.arena.deinit();
    try startThree(&g, .snake);
    try expectShooters(&g, &.{ 1, 2, 3, 3, 2, 1, 1, 2, 3, 3 });
    try testing.expect(g.d.turns[3].back and !g.d.turns[2].back);
}

test "snake order skips players who are out and turns at the new end" {
    var g = testGame();
    defer g.arena.deinit();
    try startThree(&g, .snake);
    try expectShooters(&g, &.{ 1, 2 });
    try g.kick(g.player(1).?, 3, 0);
    // 3 is gone: 2 is now the end of the line and shoots again.
    try expectShooters(&g, &.{ 2, 1, 1, 2, 2 });
}

test "board size and turn order settings" {
    var g = testGame();
    defer g.arena.deinit();
    _ = try g.join("A", tok('a'));
    _ = try g.join("B", tok('b'));
    try testing.expectEqual(@as(u8, 14), g.d.size);
    try g.setReady(g.player(1).?, "a" ** 64, 14);
    try g.setReady(g.player(2).?, "b" ** 64, null);
    try testing.expectError(error.NotHost, g.configure(g.player(2).?, 12, null));
    try testing.expectError(error.BadSize, g.configure(g.player(1).?, 13, null));
    // Same size, new order: nobody is un-readied.
    try g.configure(g.player(1).?, 14, .snake);
    try testing.expect(g.player(2).?.commitment != null);
    try g.configure(g.player(1).?, 16, null);
    try testing.expectEqual(TurnOrder.snake, g.d.turnOrder);
    try testing.expect(g.player(1).?.commitment == null and g.player(2).?.commitment == null);
    // A placement made for the old board is refused.
    try testing.expectError(error.SizeChanged, g.setReady(g.player(1).?, "a" ** 64, 14));
    try g.setReady(g.player(1).?, "a" ** 64, 16);
    try g.setReady(g.player(2).?, "b" ** 64, 16);
    try g.start(g.player(1).?, std.crypto.random);
    try testing.expectError(error.GameStarted, g.configure(g.player(1).?, 12, null));
    const s = g.player(g.currentShooter().?).?;
    try testing.expectError(error.BadCell, g.fire(s, &.{ 0, 1, 2, 256 }));
    try g.fire(s, &.{ 0, 1, 2, 255 });
}
