//! The log of completed speed tests, kept so that runs can be compared.
//!
//! It is a JSON Lines file: one object per run, oldest first. The public IP
//! address is deliberately left out; the ISP name is enough to tell networks
//! apart.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const speedtest = @import("speedtest.zig");

const RunLog = @This();

gpa: Allocator,
io: Io,
/// Null when the environment does not say where state files belong.
path: ?[]const u8,
/// When false, runs are still compared with earlier ones but not saved.
save: bool = true,

/// How many earlier runs a new one is compared with.
const compared_runs = 10;

pub const Entry = struct {
    /// UTC, as `2026-01-31T18:05:00Z`.
    time: []const u8,
    download_mbps: f64,
    upload_mbps: f64,
    ping_ms: f64,
    /// Null when the network could not be identified.
    isp: ?[]const u8 = null,
    server: []const u8 = "",
    location: []const u8 = "",
};

/// Percentage changes from the median of earlier runs on the same network.
pub const Comparison = struct {
    download: i64,
    upload: i64,
    ping: i64,
    /// How many earlier runs the medians cover.
    runs: usize,
};

pub const Report = struct {
    /// Null when there is no earlier run on this network.
    comparison: ?Comparison = null,
    /// Why the log could not be read or written, if it could not.
    failure: ?anyerror = null,
};

/// Where the log lives on this platform, allocated in `arena`.
pub fn defaultPath(arena: Allocator, environ: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    if (builtin.os.tag == .windows) {
        const base = nonEmpty(environ.get("LOCALAPPDATA")) orelse return null;
        return try std.fs.path.join(arena, &.{ base, "speedy", "history.jsonl" });
    }
    // The XDG specification says to ignore relative paths.
    if (environ.get("XDG_STATE_HOME")) |base| {
        if (std.fs.path.isAbsolute(base)) {
            return try std.fs.path.join(arena, &.{ base, "speedy", "history.jsonl" });
        }
    }
    const home = nonEmpty(environ.get("HOME")) orelse return null;
    return try std.fs.path.join(arena, &.{ home, ".local", "state", "speedy", "history.jsonl" });
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

/// Compares a completed run with earlier ones, then saves it. A problem with
/// the log is reported rather than returned: the test itself succeeded.
pub fn record(log: *const RunLog, result: speedtest.Result) Report {
    var report: Report = .{};
    log.tryRecord(result, &report) catch |err| {
        report.failure = err;
    };
    return report;
}

fn tryRecord(log: *const RunLog, result: speedtest.Result, report: *Report) !void {
    var arena_state: std.heap.ArenaAllocator = .init(log.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const entry: Entry = .{
        .time = try formatTime(arena, Io.Clock.real.now(log.io).toSeconds()),
        .download_mbps = round(result.download_mbps),
        .upload_mbps = round(result.upload_mbps),
        .ping_ms = round(result.ping_ms),
        .isp = if (result.network) |network| network.isp else null,
        .server = result.server.sponsor,
        .location = try std.fmt.allocPrint(arena, "{s}, {s}", .{ result.server.name, result.server.country }),
    };
    report.comparison = compare(try log.load(arena), entry);
    if (log.save) try log.append(arena, entry);
}

/// Reads every run, oldest first, into `arena`. Lines that are not valid
/// entries are skipped, so one damaged line does not lose the rest.
pub fn load(log: *const RunLog, arena: Allocator) ![]Entry {
    const path = log.path orelse return error.NoStateDirectory;
    const text = Io.Dir.cwd().readFileAlloc(log.io, path, arena, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    var entries: std.ArrayList(Entry) = .empty;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        const entry = std.json.parseFromSliceLeaky(Entry, arena, line, .{
            .ignore_unknown_fields = true,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => continue,
        };
        try entries.append(arena, entry);
    }
    return entries.items;
}

fn append(log: *const RunLog, arena: Allocator, entry: Entry) !void {
    const path = log.path orelse return error.NoStateDirectory;
    const cwd = Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |dir| try cwd.createDirPath(log.io, dir);
    // Locked so that runs finishing together do not overwrite each other.
    const file = try cwd.createFile(log.io, path, .{ .truncate = false, .lock = .exclusive });
    defer file.close(log.io);
    const line = try std.fmt.allocPrint(arena, "{f}\n", .{std.json.fmt(entry, .{})});
    try file.writePositionalAll(log.io, line, try file.length(log.io));
}

/// Compares `entry` with the latest earlier runs on the same network.
fn compare(earlier: []const Entry, entry: Entry) ?Comparison {
    const isp = entry.isp orelse return null;
    var downloads: [compared_runs]f64 = undefined;
    var uploads: [compared_runs]f64 = undefined;
    var pings: [compared_runs]f64 = undefined;
    var n: usize = 0;
    var i = earlier.len;
    while (i > 0 and n < compared_runs) {
        i -= 1;
        if (!std.mem.eql(u8, earlier[i].isp orelse continue, isp)) continue;
        downloads[n] = earlier[i].download_mbps;
        uploads[n] = earlier[i].upload_mbps;
        pings[n] = earlier[i].ping_ms;
        n += 1;
    }
    if (n == 0) return null;
    return .{
        .download = change(median(downloads[0..n]), entry.download_mbps),
        .upload = change(median(uploads[0..n]), entry.upload_mbps),
        .ping = change(median(pings[0..n]), entry.ping_ms),
        .runs = n,
    };
}

fn median(values: []f64) f64 {
    std.mem.sort(f64, values, {}, std.sort.asc(f64));
    const middle = values.len / 2;
    if (values.len % 2 == 1) return values[middle];
    return (values[middle - 1] + values[middle]) / 2;
}

/// The change between two values, in whole percent.
fn change(from: f64, to: f64) i64 {
    if (from <= 0) return 0;
    return @round(std.math.clamp((to / from - 1) * 100, -100, 99_999));
}

fn round(value: f64) f64 {
    return @round(value * 100) / 100;
}

fn formatTime(arena: Allocator, unix_seconds: i64) Allocator.Error![]const u8 {
    const seconds: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(unix_seconds, 0)) };
    const year_day = seconds.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = seconds.getDaySeconds();
    return std.fmt.allocPrint(arena, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        year_day.year,
        month_day.month.numeric(),
        @as(u32, month_day.day_index) + 1,
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
    });
}

/// Writes runs as a table.
pub fn writeTable(w: *Io.Writer, entries: []const Entry, unit: speedtest.Unit) Io.Writer.Error!void {
    var isp_width: usize = "NETWORK".len;
    for (entries) |e| isp_width = @max(isp_width, columns(e.isp orelse "unknown"));

    try w.writeAll("TIME (UTC)            DOWNLOAD        UPLOAD        PING  NETWORK");
    try w.splatByteAll(' ', isp_width - "NETWORK".len);
    try w.writeAll("  SERVER\n");
    for (entries) |e| {
        if (e.time.len >= 16) {
            try w.print("{s} {s}", .{ e.time[0..10], e.time[11..16] });
        } else {
            try w.writeAll("unknown         ");
        }
        const isp = e.isp orelse "unknown";
        try w.print("  {d: >7.2} {s}  {d: >7.2} {s}  {d: >7.2} ms  {s}", .{
            unit.fromMbps(e.download_mbps), unit.label(),
            unit.fromMbps(e.upload_mbps),   unit.label(),
            e.ping_ms,                      isp,
        });
        try w.splatByteAll(' ', isp_width - columns(isp));
        try w.print("  {s}, {s}\n", .{ e.server, e.location });
    }
}

fn columns(string: []const u8) usize {
    return std.unicode.utf8CountCodepoints(string) catch string.len;
}

fn testResult(isp: ?[]const u8, download: f64) speedtest.Result {
    return .{
        .download_mbps = download,
        .upload_mbps = 20,
        .ping_ms = 50,
        .server = .{ .host = "example.net:8080", .sponsor = "Telone", .name = "Harare", .country = "Zimbabwe" },
        .network = if (isp) |name| .{ .isp = name, .ip = "203.0.113.7", .country = "ZM" } else null,
    };
}

test "runs are saved and compared within a network" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // The parent directories do not exist yet.
    const path = try std.fs.path.join(arena, &.{ ".zig-cache", "tmp", &tmp.sub_path, "state", "speedy", "history.jsonl" });
    var log: RunLog = .{ .gpa = testing.allocator, .io = testing.io, .path = path };

    const first = log.record(testResult("Home \"Fibre\"", 100));
    try testing.expectEqual(null, first.failure);
    try testing.expectEqual(null, first.comparison);
    // Another network has nothing to compare with.
    try testing.expectEqual(null, log.record(testResult("Phone", 5)).comparison);
    try testing.expectEqual(null, log.record(testResult(null, 5)).comparison);

    log.save = false;
    const second = log.record(testResult("Home \"Fibre\"", 112)).comparison.?;
    try testing.expectEqual(12, second.download);
    try testing.expectEqual(0, second.upload);
    try testing.expectEqual(1, second.runs);

    const entries = try log.load(arena);
    try testing.expectEqual(3, entries.len);
    try testing.expectEqualStrings("Home \"Fibre\"", entries[0].isp.?);
    try testing.expectEqualStrings("Harare, Zimbabwe", entries[0].location);
    try testing.expectEqual(null, entries[2].isp);

    const text = try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
    try testing.expect(std.mem.find(u8, text, "203.0.113.7") == null);
}

test "damaged lines are skipped" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "history.jsonl", .data =
        \\{"time":"2026-01-31T18:05:00Z","download_mbps":10,"upload_mbps":2,"ping_ms":9,"later_field":1}
        \\{"time":"2026-01-
        \\{"time":"2026-02-01T18:05:00Z","download_mbps":11.5,"upload_mbps":2,"ping_ms":9}
        \\
    });
    const path = try std.fs.path.join(arena, &.{ ".zig-cache", "tmp", &tmp.sub_path, "history.jsonl" });
    const log: RunLog = .{ .gpa = testing.allocator, .io = testing.io, .path = path };
    const entries = try log.load(arena);
    try testing.expectEqual(2, entries.len);
    try testing.expectEqual(11.5, entries[1].download_mbps);
}

test "only the latest runs are compared" {
    var entries: [compared_runs + 5]Entry = undefined;
    for (&entries, 0..) |*e, i| e.* = .{
        .time = "",
        .download_mbps = if (i < 5) 1000 else 100,
        .upload_mbps = 10,
        .ping_ms = 40,
        .isp = "Home",
    };
    const c = compare(&entries, .{ .time = "", .download_mbps = 50, .upload_mbps = 20, .ping_ms = 40, .isp = "Home" }).?;
    try std.testing.expectEqual(Comparison{ .download = -50, .upload = 100, .ping = 0, .runs = compared_runs }, c);
}

test "median" {
    var odd = [_]f64{ 9, 1, 5 };
    var even = [_]f64{ 8, 2, 4, 6 };
    try std.testing.expectEqual(5.0, median(&odd));
    try std.testing.expectEqual(5.0, median(&even));
}

test "time format" {
    const time = try formatTime(std.testing.allocator, 1_769_882_700);
    defer std.testing.allocator.free(time);
    try std.testing.expectEqualStrings("2026-01-31T18:05:00Z", time);
}
