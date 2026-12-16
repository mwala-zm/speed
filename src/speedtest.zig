//! Internet speed test against the public Ookla (speedtest.net) server network.
//!
//! The flow mirrors what `speedtest-cli` does: fetch the nearby server list,
//! pick the server with the lowest latency, then measure download and upload
//! throughput over a few parallel HTTP connections.

const std = @import("std");
const Io = std.Io;
const http = std.http;
const Allocator = std.mem.Allocator;

const servers_url = "https://www.speedtest.net/api/js/servers?engine=js&limit=10";
const config_url = "https://www.speedtest.net/speedtest-config.php";
const user_agent = "speed-zig/1.0";

/// How many of the nearest servers are probed for latency.
const max_candidates = 5;
/// Parallel connections used for each throughput phase.
const connections = 4;
/// Throughput is only counted after this ramp-up period, which keeps TCP
/// handshakes, slow start and socket buffer fill out of the measurement.
const warmup: Io.Duration = .fromMilliseconds(1500);
const measure: Io.Duration = .fromSeconds(7);
const probe_timeout: Io.Duration = .fromSeconds(5);
/// Size of each upload request body.
const upload_size = 4 * 1024 * 1024;

pub const Server = struct {
    /// `host:port` of the server.
    host: []const u8,
    name: []const u8 = "",
    country: []const u8 = "",
    sponsor: []const u8 = "",
};

/// The network the test is running from, as seen by speedtest.net.
pub const Network = struct {
    isp: []const u8,
    ip: []const u8,
    country: []const u8,
};

pub const Result = struct {
    download_mbps: f64,
    upload_mbps: f64,
    ping_ms: f64,
    server: Server,
    /// Null when the network could not be identified.
    network: ?Network,
};

/// The unit speeds are shown in. Measurements are always kept in Mbps.
pub const Unit = enum {
    megabits,
    megabytes,

    pub fn label(unit: Unit) []const u8 {
        return switch (unit) {
            .megabits => "Mbps",
            .megabytes => "MB/s",
        };
    }

    pub fn fromMbps(unit: Unit, speed: f64) f64 {
        return switch (unit) {
            .megabits => speed,
            .megabytes => speed / 8,
        };
    }

    pub fn other(unit: Unit) Unit {
        return switch (unit) {
            .megabits => .megabytes,
            .megabytes => .megabits,
        };
    }
};

pub const Phase = enum(u8) { connecting, finding_server, download, upload, done };

/// Live state of a running test, written by `run` and safe to read from
/// another task. The plain fields are written before `phase` advances past
/// the stage noted on each, so read `phase` first.
pub const Progress = struct {
    phase: std.atomic.Value(Phase) = .init(.connecting),
    /// Set once `phase` is past `.connecting`.
    network: ?Network = null,
    /// Set once `phase` is past `.finding_server`.
    server: ?Server = null,
    ping_ms: f64 = 0,
    /// Current throughput estimates, in kilobits per second.
    download_kbps: std.atomic.Value(u64) = .init(0),
    upload_kbps: std.atomic.Value(u64) = .init(0),
    /// How far through the current throughput phase the test is, 0 to 1000.
    permille: std.atomic.Value(u32) = .init(0),

    fn advance(p: *Progress, phase: Phase) void {
        p.permille.store(0, .release);
        p.phase.store(phase, .release);
    }
};

pub const Error = error{
    /// The server list could not be retrieved; most likely there is no
    /// internet connection.
    ServerListUnavailable,
    /// None of the candidate servers answered the latency probe.
    NoServerReachable,
    /// A throughput phase transferred no data at all.
    TransferFailed,
} || Allocator.Error || Io.Cancelable;

/// Converts a byte count over a duration to megabits per second.
pub fn mbps(bytes: u64, elapsed: Io.Duration) f64 {
    const ns: f64 = @floatFromInt(elapsed.nanoseconds);
    if (ns <= 0) return 0;
    const bits: f64 = @floatFromInt(bytes * 8);
    return bits / (ns / std.time.ns_per_s) / 1_000_000;
}

/// Runs a full speed test. Strings in the result are allocated in `arena`.
/// `gpa` must be thread-safe. `progress` is updated as the test advances.
pub fn run(
    arena: Allocator,
    gpa: Allocator,
    io: Io,
    progress: *Progress,
) Error!Result {
    var client: http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    const network = try fetchNetwork(arena, &client);
    progress.network = network;
    progress.advance(.finding_server);

    const servers = try fetchServers(arena, &client);
    const best = try pickServer(arena, io, &client, servers);
    progress.server = best.server;
    progress.ping_ms = best.ping_ms;
    progress.advance(.download);

    const download_url = try std.fmt.allocPrint(
        arena,
        "http://{s}/speedtest/random4000x4000.jpg",
        .{best.server.host},
    );
    const download = try throughput(io, &client, .download, download_url, progress);

    progress.advance(.upload);
    // The upload endpoint is derived from `host` rather than taken from the
    // server list's `url` field: on some servers that URL only redirects.
    const upload_url = try std.fmt.allocPrint(
        arena,
        "http://{s}/speedtest/upload.php",
        .{best.server.host},
    );
    const upload = try throughput(io, &client, .upload, upload_url, progress);
    progress.permille.store(1000, .release);
    progress.phase.store(.done, .release);

    return .{
        .network = network,
        .download_mbps = download,
        .upload_mbps = upload,
        .ping_ms = best.ping_ms,
        .server = best.server,
    };
}

pub fn parseServers(arena: Allocator, json: []const u8) ![]Server {
    return std.json.parseFromSliceLeaky([]Server, arena, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
}

/// Asks speedtest.net how it sees this client. Failing to identify the
/// network is not fatal to the test, so that case returns null.
fn fetchNetwork(arena: Allocator, client: *http.Client) (Allocator.Error || Io.Cancelable)!?Network {
    var body: Io.Writer.Allocating = .init(arena);
    const res = client.fetch(.{
        .location = .{ .url = config_url },
        .response_writer = &body.writer,
        .headers = .{ .user_agent = .{ .override = user_agent } },
    }) catch |err| {
        try propagateCancel(err);
        return null;
    };
    if (res.status != .ok) return null;
    return try parseNetwork(arena, body.written());
}

/// Extracts the `<client ip=".." isp=".." country=".." />` element from the
/// speedtest.net configuration document.
pub fn parseNetwork(arena: Allocator, xml: []const u8) Allocator.Error!?Network {
    const start = std.mem.find(u8, xml, "<client ") orelse return null;
    const len = std.mem.findScalar(u8, xml[start..], '>') orelse return null;
    const tag = xml[start..][0..len];
    return .{
        .isp = try unescape(arena, attribute(tag, "isp") orelse return null),
        .ip = attribute(tag, "ip") orelse "",
        .country = attribute(tag, "country") orelse "",
    };
}

fn attribute(tag: []const u8, comptime name: []const u8) ?[]const u8 {
    const key = " " ++ name ++ "=\"";
    const start = (std.mem.find(u8, tag, key) orelse return null) + key.len;
    const len = std.mem.findScalar(u8, tag[start..], '"') orelse return null;
    return tag[start..][0..len];
}

/// Decodes the predefined XML entities, e.g. `AT&amp;T` to `AT&T`.
fn unescape(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.mem.findScalar(u8, text, '&') == null) return text;
    const entities = [_][2][]const u8{
        .{ "&amp;", "&" }, .{ "&lt;", "<" }, .{ "&gt;", ">" }, .{ "&quot;", "\"" }, .{ "&apos;", "'" },
    };
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    outer: while (i < text.len) {
        for (entities) |entity| {
            if (std.mem.startsWith(u8, text[i..], entity[0])) {
                try out.appendSlice(arena, entity[1]);
                i += entity[0].len;
                continue :outer;
            }
        }
        try out.append(arena, text[i]);
        i += 1;
    }
    return out.items;
}

fn fetchServers(arena: Allocator, client: *http.Client) Error![]Server {
    var body: Io.Writer.Allocating = .init(arena);
    const res = client.fetch(.{
        .location = .{ .url = servers_url },
        .response_writer = &body.writer,
        .headers = .{ .user_agent = .{ .override = user_agent } },
    }) catch |err| {
        try propagateCancel(err);
        return error.ServerListUnavailable;
    };
    if (res.status != .ok) return error.ServerListUnavailable;
    const servers = parseServers(arena, body.written()) catch return error.ServerListUnavailable;
    if (servers.len == 0) return error.ServerListUnavailable;
    return servers;
}

const Best = struct { server: Server, ping_ms: f64 };

const Probe = struct {
    client: *http.Client,
    url: []const u8,
    /// Latency in microseconds; 0 until the probe succeeds.
    latency_us: std.atomic.Value(u64) = .init(0),
    done: std.atomic.Value(bool) = .init(false),

    fn run(p: *Probe) void {
        defer p.done.store(true, .release);
        const io = p.client.io;
        var best: ?u64 = null;
        // The first request pays for the TCP handshake, so it is not counted.
        for (0..4) |i| {
            const start = Io.Timestamp.now(io, .awake);
            const res = p.client.fetch(.{
                .location = .{ .url = p.url },
                .headers = .{ .user_agent = .{ .override = user_agent } },
            }) catch return;
            if (res.status != .ok) return;
            if (i == 0) continue;
            const us: u64 = @intCast(@max(1, start.untilNow(io, .awake).toMicroseconds()));
            best = if (best) |b| @min(b, us) else us;
        }
        if (best) |b| p.latency_us.store(b, .release);
    }
};

/// Probes the nearest servers concurrently and returns the lowest-latency one.
fn pickServer(arena: Allocator, io: Io, client: *http.Client, servers: []const Server) Error!Best {
    const candidates = servers[0..@min(servers.len, max_candidates)];
    const probes = try arena.alloc(Probe, candidates.len);

    var group: Io.Group = .init;
    for (probes, candidates) |*probe, server| {
        probe.* = .{
            .client = client,
            .url = try std.fmt.allocPrint(arena, "http://{s}/speedtest/latency.txt", .{server.host}),
        };
        group.concurrent(io, Probe.run, .{probe}) catch probe.run();
    }

    // Wait for every probe, but never longer than `probe_timeout` so that one
    // unresponsive server cannot stall the whole test.
    const start = Io.Timestamp.now(io, .awake);
    while (start.untilNow(io, .awake).nanoseconds < probe_timeout.nanoseconds) {
        var pending = false;
        for (probes) |*probe| {
            if (!probe.done.load(.acquire)) pending = true;
        }
        if (!pending) break;
        io.sleep(.fromMilliseconds(20), .awake) catch |err| {
            group.cancel(io);
            return err;
        };
    }
    group.cancel(io);

    var best: ?Best = null;
    for (probes, candidates) |*probe, server| {
        const us = probe.latency_us.load(.acquire);
        if (us == 0) continue;
        const ms = @as(f64, @floatFromInt(us)) / 1000.0;
        if (best == null or ms < best.?.ping_ms) best = .{ .server = server, .ping_ms = ms };
    }
    return best orelse error.NoServerReachable;
}

const Direction = enum { download, upload };

const Transfer = struct {
    client: *http.Client,
    direction: Direction,
    url: []const u8,
    bytes: std.atomic.Value(u64) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),

    fn worker(t: *Transfer, id: usize) void {
        var failures: usize = 0;
        var n: usize = 0;
        while (!t.stop.load(.acquire)) : (n += 1) {
            const result = switch (t.direction) {
                .download => t.downloadOnce(id, n),
                .upload => t.uploadOnce(),
            };
            result catch {
                failures += 1;
                if (failures >= 3) return;
            };
        }
    }

    fn downloadOnce(t: *Transfer, id: usize, n: usize) !void {
        // A unique query string defeats any caching between requests.
        var url_buf: [512]u8 = undefined;
        const url = try std.fmt.bufPrint(&url_buf, "{s}?x={d}.{d}", .{ t.url, id, n });

        var req = try t.client.request(.GET, try std.Uri.parse(url), .{
            .headers = .{
                .user_agent = .{ .override = user_agent },
                .accept_encoding = .{ .override = "identity" },
            },
        });
        var complete = false;
        defer endRequest(&req, complete);

        try req.sendBodiless();
        var redirect_buf: [2048]u8 = undefined;
        var response = try req.receiveHead(&redirect_buf);
        if (response.head.status != .ok) return error.BadStatus;

        const reader = response.reader(&.{});
        var buf: [16 * 1024]u8 = undefined;
        while (!t.stop.load(.acquire)) {
            const len = try reader.readSliceShort(&buf);
            _ = t.bytes.fetchAdd(len, .monotonic);
            if (len < buf.len) {
                complete = true;
                return;
            }
        }
    }

    fn uploadOnce(t: *Transfer) !void {
        const prefix = "content1=";
        const chunk: [16 * 1024]u8 = comptime blk: {
            @setEvalBranchQuota(100_000);
            const alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";
            var bytes: [16 * 1024]u8 = undefined;
            for (&bytes, 0..) |*b, i| b.* = alphabet[i % alphabet.len];
            break :blk bytes;
        };

        var req = try t.client.request(.POST, try std.Uri.parse(t.url), .{
            .redirect_behavior = .unhandled,
            .headers = .{
                .user_agent = .{ .override = user_agent },
                .content_type = .{ .override = "application/x-www-form-urlencoded" },
            },
        });
        var complete = false;
        defer endRequest(&req, complete);

        req.transfer_encoding = .{ .content_length = prefix.len + upload_size };
        var body = try req.sendBodyUnflushed(&.{});
        try body.writer.writeAll(prefix);
        var sent: usize = 0;
        while (sent < upload_size) : (sent += chunk.len) {
            if (t.stop.load(.acquire)) return;
            try body.writer.writeAll(&chunk);
            _ = t.bytes.fetchAdd(chunk.len, .monotonic);
        }
        try body.end();
        try req.connection.?.flush();

        var response = try req.receiveHead(&.{});
        if (response.head.status != .ok) return error.BadStatus;
        _ = try response.reader(&.{}).discardRemaining();
        complete = true;
    }

    /// Releases a request. An unfinished exchange must not be drained (that
    /// could mean reading tens of megabytes), so its connection is closed.
    fn endRequest(req: *http.Client.Request, complete: bool) void {
        if (!complete) {
            if (req.connection) |connection| connection.closing = true;
        }
        req.deinit();
    }
};

/// Measures throughput in Mbps over `connections` parallel transfers,
/// publishing a live estimate to `progress` along the way.
fn throughput(
    io: Io,
    client: *http.Client,
    direction: Direction,
    url: []const u8,
    progress: *Progress,
) Error!f64 {
    var transfer: Transfer = .{ .client = client, .direction = direction, .url = url };
    const live = switch (direction) {
        .download => &progress.download_kbps,
        .upload => &progress.upload_kbps,
    };

    var group: Io.Group = .init;
    var started: usize = 0;
    for (0..connections) |id| {
        group.concurrent(io, Transfer.worker, .{ &transfer, id }) catch continue;
        started += 1;
    }
    defer {
        transfer.stop.store(true, .release);
        group.cancel(io);
    }
    if (started == 0) return error.TransferFailed;

    const total_ns = warmup.nanoseconds + measure.nanoseconds;
    const begin = Io.Timestamp.now(io, .awake);
    // Only bytes moved inside the window (after the warm-up) are measured.
    var window: ?struct { start: Io.Timestamp, bytes: u64 } = null;

    while (true) {
        try io.sleep(.fromMilliseconds(100), .awake);
        const now = Io.Timestamp.now(io, .awake);
        const elapsed = begin.durationTo(now);
        const bytes = transfer.bytes.load(.monotonic);

        if (window == null and elapsed.nanoseconds >= warmup.nanoseconds) {
            window = .{ .start = now, .bytes = bytes };
        }
        const rate = if (window) |w|
            mbps(bytes - w.bytes, w.start.durationTo(now))
        else
            mbps(bytes, elapsed);
        // Right after the window opens it is too short to give a stable
        // estimate, so the previous value stays on display briefly.
        const stable = if (window) |w| w.start.durationTo(now).nanoseconds >= 500 * std.time.ns_per_ms else true;
        if (stable) live.store(@trunc(rate * 1000), .release);
        progress.permille.store(@intCast(@min(1000, @divTrunc(elapsed.nanoseconds * 1000, total_ns))), .release);

        if (elapsed.nanoseconds >= total_ns) {
            const w = window.?;
            if (bytes == w.bytes) return error.TransferFailed;
            live.store(@trunc(rate * 1000), .release);
            return rate;
        }
    }
}

fn propagateCancel(err: anyerror) Io.Cancelable!void {
    if (err == error.Canceled) return error.Canceled;
}

test mbps {
    // 12.5 MB in one second is 100 Mbps.
    try std.testing.expectApproxEqAbs(100.0, mbps(12_500_000, .fromSeconds(1)), 1e-9);
    // 1.25 MB over ten seconds is 1 Mbps.
    try std.testing.expectApproxEqAbs(1.0, mbps(1_250_000, .fromSeconds(10)), 1e-9);
    // 250 Mbps and 5 Mbps: both were misreported by the old digit-slicing code.
    try std.testing.expectApproxEqAbs(250.0, mbps(218_750_000, .fromSeconds(7)), 1e-9);
    try std.testing.expectApproxEqAbs(5.0, mbps(4_375_000, .fromSeconds(7)), 1e-9);
    try std.testing.expectEqual(0.0, mbps(100, .zero));
}

test parseServers {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();

    const json =
        \\[{"url":"http:\/\/sp1.example.net:8080\/speedtest\/upload.php","lat":"-15.4",
        \\"distance":45,"name":"Lusaka","country":"Zambia","cc":"ZM","sponsor":"Example ISP",
        \\"id":"11042","preferred":0,"https_functional":1,"host":"sp1.example.net:8080"}]
    ;
    const servers = try parseServers(arena_state.allocator(), json);
    try std.testing.expectEqual(1, servers.len);
    try std.testing.expectEqualStrings("sp1.example.net:8080", servers[0].host);
    try std.testing.expectEqualStrings("Example ISP", servers[0].sponsor);
    try std.testing.expectEqualStrings("Lusaka", servers[0].name);
}

test parseNetwork {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const xml =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<settings>
        \\<client ip="203.0.113.7" lat="-15.4" lon="28.2" isp="Example &amp; Sons" isprating="3.7" country="ZM" />
        \\<server-config threadcount="4" />
        \\</settings>
    ;
    const network = (try parseNetwork(arena, xml)).?;
    try std.testing.expectEqualStrings("Example & Sons", network.isp);
    try std.testing.expectEqualStrings("203.0.113.7", network.ip);
    try std.testing.expectEqualStrings("ZM", network.country);

    try std.testing.expectEqual(null, try parseNetwork(arena, "<settings></settings>"));
}

pub fn describe(err: Error) []const u8 {
    return switch (err) {
        error.ServerListUnavailable => "Unable to reach the speed test service. Check your internet connection and try again.",
        error.NoServerReachable => "No speed test server responded. Try again later.",
        error.TransferFailed => "The speed test server stopped responding mid-test. Try again later.",
        error.OutOfMemory => "Out of memory.",
        error.Canceled => "The speed test was canceled.",
    };
}
