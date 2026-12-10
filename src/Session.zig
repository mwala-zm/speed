//! One speed test running in the background, so that the caller stays free
//! to draw progress and react to input while it runs.

const std = @import("std");
const Io = std.Io;
const speedtest = @import("speedtest.zig");

const Session = @This();

gpa: std.mem.Allocator,
io: Io,
/// Owns every string in `progress` and in the result of the current test.
arena_state: std.heap.ArenaAllocator,
progress: speedtest.Progress = .{},
finished: std.atomic.Value(bool) = .init(false),
future: ?Io.Future(speedtest.Error!speedtest.Result) = null,

pub fn init(gpa: std.mem.Allocator, io: Io) Session {
    return .{ .gpa = gpa, .io = io, .arena_state = .init(gpa) };
}

/// Starts a test, abandoning the previous one (and its strings) if any.
/// The session must not move while a test is running.
pub fn start(s: *Session) Io.ConcurrentError!void {
    s.stop();
    _ = s.arena_state.reset(.retain_capacity);
    s.progress = .{};
    s.finished.store(false, .release);
    s.future = try s.io.concurrent(task, .{s});
}

pub fn isFinished(s: *Session) bool {
    return s.finished.load(.acquire);
}

/// Blocks until the test started by `start` completes.
pub fn await(s: *Session) speedtest.Error!speedtest.Result {
    return s.future.?.await(s.io);
}

pub fn deinit(s: *Session) void {
    s.stop();
    s.arena_state.deinit();
}

fn stop(s: *Session) void {
    if (s.future) |*future| {
        if (future.cancel(s.io)) |_| {} else |_| {}
    }
    s.future = null;
}

fn task(s: *Session) speedtest.Error!speedtest.Result {
    defer s.finished.store(true, .release);
    return speedtest.run(s.arena_state.allocator(), s.gpa, s.io, &s.progress);
}
