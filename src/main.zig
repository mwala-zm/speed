//! speedy: measure your internet speed from the terminal.
//!
//! In a terminal it runs as a full-screen interface. When output is piped,
//! or with `--plain`, it prints plain text instead.

const std = @import("std");
const Io = std.Io;

const speedtest = @import("speedtest.zig");
const Session = @import("Session.zig");
const RunLog = @import("RunLog.zig");
const tui = @import("tui.zig");

const version = @import("build_options").version;

/// Color escape codes, or empty strings for output that is not a terminal
/// (a file or a pipe should receive clean text).
const Colors = struct {
    reset: []const u8 = "",
    green: []const u8 = "",
    cyan: []const u8 = "",
    yellow: []const u8 = "",
    magenta: []const u8 = "",
    red: []const u8 = "",

    const on: Colors = .{
        .reset = "\x1b[0m",
        .green = "\x1b[32m",
        .cyan = "\x1b[36m",
        .yellow = "\x1b[33m",
        .magenta = "\x1b[35m",
        .red = "\x1b[31m",
    };

    fn detect(file: Io.File, io: Io) Colors {
        // Windows consoles only interpret escape codes once asked to.
        file.enableAnsiEscapeCodes(io) catch {};
        const supported = file.supportsAnsiEscapeCodes(io) catch false;
        return if (supported) .on else .{};
    }
};

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var plain = false;
    var show_history = false;
    var save = true;
    var unit: speedtest.Unit = .megabits;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--plain")) {
            plain = true;
        } else if (std.mem.eql(u8, arg, "--bytes")) {
            unit = .megabytes;
        } else if (std.mem.eql(u8, arg, "--history")) {
            show_history = true;
        } else if (std.mem.eql(u8, arg, "--no-log")) {
            save = false;
        } else if (std.mem.eql(u8, arg, "--version")) {
            var buffer: [64]u8 = undefined;
            var stdout: Io.File.Writer = .initStreaming(.stdout(), io, &buffer);
            try stdout.interface.print("speedy {s}\n", .{version});
            try stdout.interface.flush();
            return 0;
        } else {
            const help = std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help");
            std.debug.print(
                \\usage: speedy [--plain] [--bytes] [--no-log]
                \\       speedy --history [--bytes]
                \\
                \\Runs an internet speed test: download, upload, ping and your network.
                \\
                \\  --plain    print plain text instead of the full-screen interface
                \\             (the default when output is not a terminal)
                \\  --bytes    show speeds in megabytes (MB/s) instead of megabits (Mbps)
                \\  --history  list your latest runs instead of running a test
                \\  --no-log   do not save this run to the history
                \\  --version  print the version and exit
                \\
            , .{});
            return if (help) 0 else 2;
        }
    }

    const log: RunLog = .{
        .gpa = init.gpa,
        .io = io,
        .path = try RunLog.defaultPath(init.arena.allocator(), init.environ_map),
        .save = save,
    };
    if (show_history) return printHistory(init.arena.allocator(), &log, unit);

    var session: Session = .init(init.gpa, io);
    defer session.deinit();

    var buffer: [1024]u8 = undefined;
    var stdout: Io.File.Writer = .initStreaming(.stdout(), io, &buffer);
    const out_colors: Colors = .detect(.stdout(), io);
    const err_colors: Colors = .detect(.stderr(), io);

    const interactive = !plain and try Io.File.stdin().isTty(io) and try Io.File.stdout().isTty(io);
    if (interactive) {
        // Leave the last result in the scrollback once the interface closes.
        const colorterm = init.environ_map.get("COLORTERM") orelse "";
        const truecolor = std.mem.eql(u8, colorterm, "truecolor") or std.mem.eql(u8, colorterm, "24bit");
        if (try tui.run(&session, &log, truecolor, unit)) |run| {
            try printResult(&stdout.interface, run.result, out_colors, run.unit);
            try stdout.interface.flush();
            printReport(run.report, err_colors);
        }
        return 0;
    }

    try session.start();
    const result = runPlain(&session, err_colors) catch |err| {
        std.debug.print("{s}{s}{s}\n", .{ err_colors.red, speedtest.describe(err), err_colors.reset });
        return 1;
    };
    try printResult(&stdout.interface, result, out_colors, unit);
    try stdout.interface.flush();
    printReport(log.record(result), err_colors);
    return 0;
}

/// Lists the latest runs, newest last.
fn printHistory(arena: std.mem.Allocator, log: *const RunLog, unit: speedtest.Unit) !u8 {
    const entries = log.load(arena) catch |err| {
        std.debug.print("Could not read the run history: {t}\n", .{err});
        return 1;
    };
    if (entries.len == 0) {
        std.debug.print("No runs saved yet.\n", .{});
        return 0;
    }
    const shown = entries[entries.len -| 20..];
    var buffer: [1024]u8 = undefined;
    var stdout: Io.File.Writer = .initStreaming(.stdout(), log.io, &buffer);
    try RunLog.writeTable(&stdout.interface, shown, unit);
    try stdout.interface.flush();
    std.debug.print("\nShowing {d} of {d} saved runs. Full log: {s}\n", .{ shown.len, entries.len, log.path.? });
    return 0;
}

/// Goes to stderr, so that stdout carries only the results.
fn printReport(report: RunLog.Report, color: Colors) void {
    if (report.comparison) |c| {
        std.debug.print("Compared with your median on this network (last {d} {s}): download {s}{d}%, upload {s}{d}%, ping {s}{d}%\n", .{
            c.runs,           if (c.runs == 1) "run" else "runs",
            plus(c.download), c.download,
            plus(c.upload),   c.upload,
            plus(c.ping),     c.ping,
        });
    }
    if (report.failure) |err| {
        std.debug.print("{s}Could not update the run history: {t}{s}\n", .{ color.yellow, err, color.reset });
    }
}

fn plus(value: i64) []const u8 {
    return if (value > 0) "+" else "";
}

/// Runs one test, reporting each phase on stderr as it begins so that
/// stdout carries only the results.
fn runPlain(session: *Session, color: Colors) speedtest.Error!speedtest.Result {
    var announced: ?speedtest.Phase = null;
    while (true) {
        const phase = session.progress.phase.load(.acquire);
        if (announced != phase) {
            announced = phase;
            switch (phase) {
                .connecting => {},
                .finding_server => std.debug.print("{s}Finding the best server...{s}\n", .{ color.magenta, color.reset }),
                .download => std.debug.print("{s}Measuring download speed...{s}\n", .{ color.cyan, color.reset }),
                .upload => std.debug.print("{s}Measuring upload speed...{s}\n", .{ color.yellow, color.reset }),
                .done => {},
            }
        }
        if (session.isFinished()) return session.await();
        try session.io.sleep(.fromMilliseconds(50), .awake);
    }
}

fn printResult(w: *Io.Writer, r: speedtest.Result, color: Colors, unit: speedtest.Unit) Io.Writer.Error!void {
    const other = unit.other();
    const rule_bytes: [80]u8 = @splat('-');
    const rule: []const u8 = &rule_bytes;
    try w.print("\n{s}Download: {d:.2} {s} ({d:.2} {s}) | Upload: {d:.2} {s} ({d:.2} {s}) | Ping: {d:.2} ms{s}\n", .{
        color.green,
        unit.fromMbps(r.download_mbps),
        unit.label(),
        other.fromMbps(r.download_mbps),
        other.label(),
        unit.fromMbps(r.upload_mbps),
        unit.label(),
        other.fromMbps(r.upload_mbps),
        other.label(),
        r.ping_ms,
        color.reset,
    });
    try w.print("{s}{s}{s}\n", .{ color.magenta, rule, color.reset });
    if (r.network) |network| {
        try w.print("{s}NETWORK: {s} | IP: {s} | COUNTRY: {s}{s}\n", .{
            color.cyan, network.isp, network.ip, network.country, color.reset,
        });
    }
    try w.print("{s}SERVER: {s} | SPONSOR: {s} | LOCATION: {s}, {s}{s}\n", .{
        color.cyan, r.server.host, r.server.sponsor, r.server.name, r.server.country, color.reset,
    });
    try w.print("{s}{s}{s}\n", .{ color.magenta, rule, color.reset });
}

test {
    _ = speedtest;
    _ = tui;
    _ = RunLog;
}
