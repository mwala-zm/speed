//! speedy: measure your internet speed from the terminal.
//!
//! In a terminal it runs as a full-screen interface. When output is piped,
//! or with `--plain`, it prints plain text instead.

const std = @import("std");
const Io = std.Io;

const speedtest = @import("speedtest.zig");
const Session = @import("Session.zig");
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
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--plain")) {
            plain = true;
        } else if (std.mem.eql(u8, arg, "--version")) {
            var buffer: [64]u8 = undefined;
            var stdout: Io.File.Writer = .init(.stdout(), io, &buffer);
            try stdout.interface.print("speedy {s}\n", .{version});
            try stdout.interface.flush();
            return 0;
        } else {
            const help = std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help");
            std.debug.print(
                \\usage: speedy [--plain]
                \\
                \\Runs an internet speed test: download, upload, ping and your network.
                \\
                \\  --plain    print plain text instead of the full-screen interface
                \\             (the default when output is not a terminal)
                \\  --version  print the version and exit
                \\
            , .{});
            return if (help) 0 else 2;
        }
    }

    var session: Session = .init(init.gpa, io);
    defer session.deinit();

    var buffer: [1024]u8 = undefined;
    var stdout: Io.File.Writer = .init(.stdout(), io, &buffer);
    const out_colors: Colors = .detect(.stdout(), io);
    const err_colors: Colors = .detect(.stderr(), io);

    const interactive = !plain and try Io.File.stdin().isTty(io) and try Io.File.stdout().isTty(io);
    if (interactive) {
        // Leave the last result in the scrollback once the interface closes.
        const colorterm = init.environ_map.get("COLORTERM") orelse "";
        const truecolor = std.mem.eql(u8, colorterm, "truecolor") or std.mem.eql(u8, colorterm, "24bit");
        if (try tui.run(&session, truecolor)) |result| {
            try printResult(&stdout.interface, result, out_colors);
            try stdout.interface.flush();
        }
        return 0;
    }

    try session.start();
    const result = runPlain(&session, err_colors) catch |err| {
        std.debug.print("{s}{s}{s}\n", .{ err_colors.red, speedtest.describe(err), err_colors.reset });
        return 1;
    };
    try printResult(&stdout.interface, result, out_colors);
    try stdout.interface.flush();
    return 0;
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

fn printResult(w: *Io.Writer, r: speedtest.Result, color: Colors) Io.Writer.Error!void {
    const rule_bytes: [80]u8 = @splat('-');
    const rule: []const u8 = &rule_bytes;
    try w.print("\n{s}Download: {d:.2} Mbps ({d:.2} MB/s) | Upload: {d:.2} Mbps ({d:.2} MB/s) | Ping: {d:.2} ms{s}\n", .{
        color.green, r.download_mbps, r.download_mbps / 8, r.upload_mbps, r.upload_mbps / 8, r.ping_ms, color.reset,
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
}
