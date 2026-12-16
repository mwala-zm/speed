//! Full-screen terminal interface: a speedometer dial whose needle follows
//! the live measurement, beside a panel of large readouts and speed graphs.

const std = @import("std");
const Io = std.Io;

const speedtest = @import("speedtest.zig");
const Session = @import("Session.zig");
const RunLog = @import("RunLog.zig");
const Terminal = @import("terminal.zig").Terminal;
const Size = @import("terminal.zig").Size;

const frame_interval: Io.Duration = .fromMilliseconds(33);

/// Size of the interface, which is centered in the window.
const width = 62;
const height = 23;
/// Columns between the dial and the readout panel.
const gutter = 4;
const panel_width = width - Gauge.cols - gutter;

const Rgb = struct {
    r: u8,
    g: u8,
    b: u8,

    fn mix(a: Rgb, b: Rgb, t: f64) Rgb {
        const k = std.math.clamp(t, 0, 1);
        return .{ .r = channel(a.r, b.r, k), .g = channel(a.g, b.g, k), .b = channel(a.b, b.b, k) };
    }

    fn channel(a: u8, b: u8, t: f64) u8 {
        const from: f64 = @floatFromInt(a);
        const to: f64 = @floatFromInt(b);
        return @trunc(from + (to - from) * t + 0.5);
    }

    fn eql(a: Rgb, b: Rgb) bool {
        return a.r == b.r and a.g == b.g and a.b == b.b;
    }
};

/// A two-color gradient, used along the dial and the progress bar.
const Theme = struct {
    from: Rgb,
    to: Rgb,

    fn at(theme: Theme, t: f64) Rgb {
        return theme.from.mix(theme.to, t);
    }

    const download: Theme = .{ .from = .{ .r = 0, .g = 170, .b = 255 }, .to = .{ .r = 50, .g = 235, .b = 165 } };
    const upload: Theme = .{ .from = .{ .r = 125, .g = 90, .b = 255 }, .to = .{ .r = 255, .g = 95, .b = 200 } };
    const idle: Theme = .{ .from = .{ .r = 90, .g = 150, .b = 255 }, .to = .{ .r = 90, .g = 150, .b = 255 } };
};

const palette = struct {
    const text: Rgb = .{ .r = 236, .g = 238, .b = 245 };
    const muted: Rgb = .{ .r = 128, .g = 134, .b = 152 };
    const faint: Rgb = .{ .r = 84, .g = 90, .b = 108 };
    const track: Rgb = .{ .r = 50, .g = 54, .b = 68 };
    const tick: Rgb = .{ .r = 104, .g = 110, .b = 130 };
    const red: Rgb = .{ .r = 255, .g = 95, .b = 95 };
    const green: Rgb = .{ .r = 80, .g = 220, .b = 140 };
};

const bold = "\x1b[1m";
const reset = "\x1b[0m";

/// Writes one frame, keeping the interface centered in the window.
const Screen = struct {
    w: *Io.Writer,
    /// Whether the terminal takes 24-bit colors; otherwise each color is
    /// mapped to the nearest entry of the 256-color palette.
    truecolor: bool,
    pad_left: usize = 0,

    fn color(s: *Screen, c: Rgb) Io.Writer.Error!void {
        if (s.truecolor) {
            try s.w.print("\x1b[38;2;{d};{d};{d}m", .{ c.r, c.g, c.b });
        } else {
            try s.w.print("\x1b[38;5;{d}m", .{nearest256(c)});
        }
    }

    fn text(s: *Screen, c: Rgb, string: []const u8) Io.Writer.Error!void {
        try s.color(c);
        try s.w.writeAll(string);
    }

    fn spaces(s: *Screen, n: usize) Io.Writer.Error!void {
        try s.w.splatByteAll(' ', n);
    }

    fn begin(s: *Screen) Io.Writer.Error!void {
        try s.spaces(s.pad_left);
    }

    /// Erases the rest of the row before moving on, so that shorter text
    /// fully replaces whatever the previous frame drew there.
    fn end(s: *Screen) Io.Writer.Error!void {
        try s.w.writeAll(reset ++ "\x1b[K\r\n");
    }

    fn blank(s: *Screen) Io.Writer.Error!void {
        try s.w.writeAll("\x1b[K\r\n");
    }
};

fn nearest256(c: Rgb) u8 {
    const level = struct {
        fn of(v: u8) u8 {
            return @intCast((@as(u16, v) * 5 + 127) / 255);
        }
    };
    return 16 + 36 * level.of(c.r) + 6 * level.of(c.g) + level.of(c.b);
}

pub const Run = struct {
    /// Its strings are owned by the session.
    result: speedtest.Result,
    report: RunLog.Report,
    /// The unit that was selected when the user quit.
    unit: speedtest.Unit,
};

/// Runs the interface until the user quits, recording each completed test in
/// `log`. Returns the last completed test, if any.
pub fn run(session: *Session, log: *const RunLog, truecolor: bool, unit: speedtest.Unit) !?Run {
    const io = session.io;

    var terminal: Terminal = try .enter();
    defer terminal.leave();

    var buffer: [64 * 1024]u8 = undefined;
    var stdout: Io.File.Writer = .init(.stdout(), io, &buffer);
    const w = &stdout.interface;

    // Alternate screen, hidden cursor, no line wrapping (a wrapped line in a
    // narrow window would push the rest of the frame out of place).
    try w.writeAll("\x1b[?1049h\x1b[?25l\x1b[?7l");
    try w.flush();
    defer {
        w.writeAll("\x1b[?7h\x1b[?25h\x1b[?1049l") catch {};
        w.flush() catch {};
    }

    var screen: Screen = .{ .w = w, .truecolor = truecolor };
    var saved: SavedRuns = .{ .log = log, .arena_state = .init(session.gpa) };
    defer saved.arena_state.deinit();
    var ui: Ui = .{ .session = session, .log = log, .saved = &saved, .unit = unit };
    var last_size: Size = .{ .cols = 0, .rows = 0 };
    try session.start();

    while (true) {
        var keys: [16]u8 = undefined;
        for (terminal.readKeys(&keys)) |key| switch (key) {
            // 3 is Ctrl-C, which arrives as a byte in raw mode.
            'q', 'Q', 3 => return if (ui.result) |result| .{ .result = result, .report = ui.report, .unit = ui.unit } else null,
            'u', 'U' => ui.unit = ui.unit.other(),
            'h', 'H' => {
                ui.show_saved = !ui.show_saved;
                if (ui.show_saved) saved.reload();
            },
            'r', 'R' => if (ui.outcome != .running) {
                ui = .{ .session = session, .log = log, .saved = &saved, .unit = ui.unit };
                try session.start();
            },
            else => {},
        };

        const size: Size = terminal.size(io) orelse .{ .cols = 80, .rows = 24 };
        if (size.cols != last_size.cols or size.rows != last_size.rows) {
            // The window was resized: start from a clean slate.
            try w.writeAll("\x1b[2J");
            last_size = size;
        }

        ui.update();
        try w.writeAll("\x1b[H");
        if (size.cols < width or size.rows < height) {
            try screen.text(palette.muted, "Window too small.");
            try screen.end();
            try w.print("Needs {d}x{d}, has {d}x{d}." ++ reset ++ "\x1b[K\x1b[J", .{ width, height, size.cols, size.rows });
        } else {
            screen.pad_left = (size.cols - width) / 2;
            for (0..(size.rows - height) / 2) |_| try screen.blank();
            try ui.render(&screen);
        }
        try w.flush();
        try io.sleep(frame_interval, .awake);
    }
}

/// Earlier runs from the log, as last read for the history view.
const SavedRuns = struct {
    log: *const RunLog,
    arena_state: std.heap.ArenaAllocator,
    entries: []const RunLog.Entry = &.{},
    failed: bool = false,

    /// Rows left for runs between the title, the column names and the status.
    const max_rows = height - 6;

    fn reload(s: *SavedRuns) void {
        s.entries = &.{};
        _ = s.arena_state.reset(.retain_capacity);
        s.failed = false;
        s.entries = s.log.load(s.arena_state.allocator()) catch {
            s.failed = true;
            return;
        };
    }

    /// Draws the latest runs, newest last, in place of the dial. Uses every
    /// row of the interface except the status row.
    fn write(s: *const SavedRuns, screen: *Screen, unit: speedtest.Unit) Io.Writer.Error!void {
        const w = screen.w;
        const shown = s.entries[s.entries.len -| max_rows..];

        try screen.begin();
        try w.writeAll(bold);
        try screen.text(palette.text, "HISTORY");
        try w.writeAll(reset);
        try screen.color(palette.faint);
        if (shown.len > 0) try w.print("  latest {d} of {d} saved runs", .{ shown.len, s.entries.len });
        try screen.end();
        try screen.blank();

        try screen.begin();
        if (s.failed) {
            try screen.text(palette.red, "Could not read the run history.");
        } else if (shown.len == 0) {
            try screen.text(palette.muted, "No runs saved yet.");
        } else {
            try screen.color(palette.muted);
            try w.print("{s: <16}  {s: >8}  {s: >8}  {s: >7}  NETWORK", .{
                "TIME (UTC)",                                    if (unit == .megabits) "DN Mbps" else "DN MB/s",
                if (unit == .megabits) "UP Mbps" else "UP MB/s", "PING ms",
            });
        }
        try screen.end();

        for (0..max_rows) |i| {
            if (i >= shown.len) {
                try screen.blank();
                continue;
            }
            const e = shown[i];
            try screen.begin();
            try screen.color(palette.muted);
            if (e.time.len >= 16) {
                try w.print("{s} {s}", .{ e.time[0..10], e.time[11..16] });
            } else {
                try w.print("{s: <16}", .{"unknown"});
            }
            try screen.color(Theme.download.to);
            try w.print("  {d: >8.2}", .{unit.fromMbps(e.download_mbps)});
            try screen.color(Theme.upload.to);
            try w.print("  {d: >8.2}", .{unit.fromMbps(e.upload_mbps)});
            try screen.color(palette.text);
            try w.print("  {d: >7.1}  ", .{e.ping_ms});
            try screen.text(palette.muted, truncate(e.isp orelse "unknown", width - 47));
            try screen.end();
        }
        try screen.blank();
        try screen.blank();
    }
};

/// The longest prefix of `string` with at most `max` characters.
fn truncate(string: []const u8, max: usize) []const u8 {
    const view = std.unicode.Utf8View.init(string) catch return string[0..@min(string.len, max)];
    var it = view.iterator();
    return it.peek(max);
}

const History = struct {
    samples: [panel_width]f64 = undefined,
    len: usize = 0,

    fn push(h: *History, value: f64) void {
        if (h.len == h.samples.len) {
            std.mem.copyForwards(f64, h.samples[0 .. h.len - 1], h.samples[1..]);
            h.len -= 1;
        }
        h.samples[h.len] = value;
        h.len += 1;
    }

    /// Draws the samples as a bar graph scaled to their own maximum.
    fn write(h: *const History, screen: *Screen, theme: Theme) Io.Writer.Error!void {
        const bars = [_][]const u8{ "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" };
        var max: f64 = 0;
        for (h.samples[0..h.len]) |s| max = @max(max, s);
        for (h.samples[0..h.len], 0..) |s, i| {
            const level: usize = if (max <= 0) 0 else @trunc(s / max * 7.999);
            const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(h.samples.len - 1));
            try screen.text(theme.at(t), bars[@min(level, 7)]);
        }
    }
};

const Ui = struct {
    session: *Session,
    log: *const RunLog,
    saved: *SavedRuns,
    /// Whether the history view is open in place of the dial.
    show_saved: bool = false,
    unit: speedtest.Unit,
    frame: u64 = 0,
    /// Where the needle currently is, in Mbps. It eases toward the live
    /// measurement instead of jumping to it.
    needle: f64 = 0,
    download_history: History = .{},
    upload_history: History = .{},
    outcome: union(enum) { running, done, failed: speedtest.Error } = .running,
    result: ?speedtest.Result = null,
    report: RunLog.Report = .{},

    fn update(ui: *Ui) void {
        ui.frame += 1;
        const progress = &ui.session.progress;
        const phase = progress.phase.load(.acquire);

        if (ui.outcome == .running and ui.session.isFinished()) {
            if (ui.session.await()) |result| {
                ui.result = result;
                ui.report = ui.log.record(result);
                if (ui.show_saved) ui.saved.reload();
                ui.outcome = .done;
            } else |err| {
                ui.outcome = .{ .failed = err };
            }
        }

        const target: f64 = if (ui.outcome != .running) 0 else switch (phase) {
            .download => kbpsToMbps(progress.download_kbps.load(.acquire)),
            .upload => kbpsToMbps(progress.upload_kbps.load(.acquire)),
            else => 0,
        };
        ui.needle += (target - ui.needle) * 0.12;
        if (@abs(target - ui.needle) < 0.005) ui.needle = target;

        if (ui.outcome == .running and ui.frame % 10 == 0) switch (phase) {
            .download => ui.download_history.push(target),
            .upload => ui.upload_history.push(target),
            else => {},
        };
    }

    fn render(ui: *Ui, screen: *Screen) Io.Writer.Error!void {
        const w = screen.w;
        const progress = &ui.session.progress;
        const phase = progress.phase.load(.acquire);
        const running = ui.outcome == .running;
        const measuring = running and (phase == .download or phase == .upload);
        const theme: Theme = if (!running) .idle else switch (phase) {
            .download => .download,
            .upload => .upload,
            else => .idle,
        };

        if (ui.show_saved) {
            try ui.saved.write(screen, ui.unit);
            return ui.statusRow(screen, theme, phase);
        }

        // Title.
        try screen.begin();
        try w.writeAll(bold);
        try screen.text(palette.text, "SPEED");
        try w.writeAll(reset);
        try screen.text(palette.faint, "  internet speed test");
        try screen.end();
        try screen.blank();

        // Dial on the left, readouts on the right.
        var gauge: Gauge = .{};
        const needle_at = Gauge.fraction(ui.needle, ui.unit);
        if (measuring or ui.needle > 0.01) {
            gauge.drawArc(.{ .filled_to = needle_at });
        } else if (running) {
            // Nothing to measure yet: a glow sweeps back and forth.
            const t = @as(f64, @floatFromInt(ui.frame % 90)) / 90.0;
            gauge.drawArc(.{ .glow_at = if (t < 0.5) t * 2 else 2 - t * 2 });
        } else {
            gauge.drawArc(.{});
        }
        gauge.drawTicks();
        gauge.drawNeedle(needle_at);
        gauge.drawLabels(ui.unit);
        if (running) switch (phase) {
            .download => gauge.drawCaption("DOWNLOAD"),
            .upload => gauge.drawCaption("UPLOAD"),
            else => {},
        };

        for (0..Gauge.rows) |row| {
            try screen.begin();
            try gauge.writeRow(screen, row, theme);
            try screen.spaces(gutter);
            try ui.panelRow(screen, row, phase);
            try screen.end();
        }
        try screen.blank();

        // Progress through the current phase.
        const permille: usize = if (ui.outcome == .done) 1000 else progress.permille.load(.acquire);
        const filled = if (measuring or ui.outcome == .done) permille * width / 1000 else 0;
        const bar_theme: Theme = if (ui.outcome == .done) .{ .from = Theme.download.from, .to = Theme.upload.to } else theme;
        try screen.begin();
        for (0..width) |i| {
            if (i < filled) {
                try screen.text(bar_theme.at(@as(f64, @floatFromInt(i)) / (width - 1)), "━");
            } else {
                try screen.text(palette.track, "─");
            }
        }
        try screen.end();
        try screen.blank();

        // Network and server.
        try screen.begin();
        try screen.text(palette.muted, "Network  ");
        if (phase == .connecting) {
            try screen.text(palette.faint, "…");
        } else if (progress.network) |network| {
            try screen.text(palette.text, network.isp);
            try screen.text(palette.faint, "  ");
            try w.writeAll(network.ip);
        } else {
            try screen.text(palette.faint, "unknown");
        }
        try screen.end();

        try screen.begin();
        try screen.text(palette.muted, "Server   ");
        if (@backingInt(phase) > @backingInt(speedtest.Phase.finding_server)) {
            const server = progress.server.?;
            try screen.text(palette.text, server.sponsor);
            try screen.text(palette.faint, "  ");
            try w.print("{s}, {s}", .{ server.name, server.country });
        } else {
            try screen.text(palette.faint, "…");
        }
        try screen.end();

        // A failure message, or how this run compares with earlier ones,
        // gets the otherwise empty row above the status.
        try screen.begin();
        switch (ui.outcome) {
            .failed => |err| try screen.text(palette.red, brief(err)),
            .done => if (ui.report.failure != null) {
                try screen.text(palette.red, "Could not update the run history.");
            } else if (ui.report.comparison) |c| {
                try change(screen, "↓ ", c.download);
                try change(screen, "↑ ", c.upload);
                try change(screen, "ping ", c.ping);
                try screen.color(palette.faint);
                if (c.runs == 1) {
                    try w.writeAll("vs your last run");
                } else {
                    try w.print("vs median of last {d} runs", .{c.runs});
                }
            },
            .running => {},
        }
        try screen.end();

        try ui.statusRow(screen, theme, phase);
    }

    /// Status on the left, keys on the right. This last row has no newline:
    /// on a window exactly `height` rows tall one would scroll.
    fn statusRow(ui: *Ui, screen: *Screen, theme: Theme, phase: speedtest.Phase) Io.Writer.Error!void {
        const w = screen.w;
        const running = ui.outcome == .running;
        try screen.begin();
        var used: usize = 2;
        switch (ui.outcome) {
            .running => {
                // The dot pulses while the test is working.
                const pulse = (@sin(@as(f64, @floatFromInt(ui.frame)) * 0.2) + 1) / 2;
                try screen.text(palette.faint.mix(theme.to, pulse), "● ");
                const message = switch (phase) {
                    .connecting => "Identifying your network",
                    .finding_server => "Finding the best server",
                    .download => "Measuring download speed",
                    .upload => "Measuring upload speed",
                    .done => "Finishing",
                };
                try screen.text(palette.text, message);
                const dots: usize = @intCast((ui.frame / 12) % 4);
                try screen.color(palette.muted);
                try w.splatByteAll('.', dots);
                used += message.len + dots;
            },
            .done => {
                try screen.text(palette.green, "✓ ");
                try screen.text(palette.text, "Test complete");
                used += "Test complete".len;
            },
            .failed => {
                try screen.text(palette.red, "✗ ");
                try screen.text(palette.text, "Test failed");
                used += "Test failed".len;
            },
        }
        const history_key = if (ui.show_saved) " back   " else " history   ";
        const keys_len = "u Mbps   h".len + history_key.len + "q quit".len +
            if (running) 0 else "r run again   ".len;
        try screen.spaces(width - used - keys_len);
        try screen.text(palette.text, "u ");
        try screen.text(palette.muted, ui.unit.other().label());
        try screen.spaces(3);
        try screen.text(palette.text, "h");
        try screen.text(palette.muted, history_key);
        if (!running) {
            try screen.text(palette.text, "r");
            try screen.text(palette.muted, " run again   ");
        }
        try screen.text(palette.text, "q");
        try screen.text(palette.muted, " quit");
        try w.writeAll(reset ++ "\x1b[K\x1b[J");
    }

    /// A labeled percentage change, such as "↓ +12%".
    fn change(screen: *Screen, label: []const u8, percent: i64) Io.Writer.Error!void {
        try screen.text(palette.muted, label);
        try screen.color(palette.text);
        try screen.w.print("{s}{d}%  ", .{ if (percent > 0) "+" else "", percent });
    }

    /// One row of the readout panel beside the dial.
    fn panelRow(ui: *Ui, screen: *Screen, row: usize, phase: speedtest.Phase) Io.Writer.Error!void {
        const w = screen.w;
        const progress = &ui.session.progress;
        const stage = @backingInt(phase);
        switch (row) {
            0 => try screen.text(palette.muted, "PING"),
            1 => if (stage > @backingInt(speedtest.Phase.finding_server)) {
                try w.writeAll(bold);
                try screen.color(palette.text);
                try w.print("{d:.1}", .{progress.ping_ms});
                try w.writeAll(reset);
                try screen.text(palette.muted, " ms");
            } else {
                try screen.text(palette.faint, "—");
            },
            3 => try heading(screen, Theme.download, "↓ DOWNLOAD", "↓ DOWNLOAD".len - 2, ui.unit),
            4...6 => try reading(screen, Theme.download, progress.download_kbps.load(.acquire), stage >= @backingInt(speedtest.Phase.download), row - 4, ui.unit),
            7 => try ui.download_history.write(screen, .download),
            9 => try heading(screen, Theme.upload, "↑ UPLOAD", "↑ UPLOAD".len - 2, ui.unit),
            10...12 => try reading(screen, Theme.upload, progress.upload_kbps.load(.acquire), stage >= @backingInt(speedtest.Phase.upload), row - 10, ui.unit),
            13 => try ui.upload_history.write(screen, .upload),
            else => {},
        }
    }

    /// "↓ DOWNLOAD" on the left and the unit on the right. `visible` is the
    /// title's width on screen (the arrow is three bytes but one column).
    fn heading(screen: *Screen, theme: Theme, title: []const u8, visible: usize, unit: speedtest.Unit) Io.Writer.Error!void {
        try screen.text(theme.to, title);
        try screen.spaces(panel_width - visible - unit.label().len);
        try screen.text(palette.faint, unit.label());
    }

    /// One of the three rows of a large speed readout.
    fn reading(screen: *Screen, theme: Theme, kbps: u64, started: bool, row: usize, unit: speedtest.Unit) Io.Writer.Error!void {
        if (!started or kbps == 0) {
            if (row == 1) try screen.text(palette.faint, "—");
            return;
        }
        var buf: [16]u8 = undefined;
        const speed = unit.fromMbps(kbpsToMbps(kbps));
        // Four-digit speeds drop a decimal so they still fit the panel.
        const digits = if (speed >= 1000)
            std.fmt.bufPrint(&buf, "{d:.1}", .{speed}) catch unreachable
        else
            std.fmt.bufPrint(&buf, "{d:.2}", .{speed}) catch unreachable;
        try screen.color(theme.to);
        try big.writeRow(screen.w, digits, row);
    }
};

/// Short error messages that fit the interface's width.
fn brief(err: speedtest.Error) []const u8 {
    return switch (err) {
        error.ServerListUnavailable => "Can't reach the speed test service. Check your connection.",
        error.NoServerReachable => "No speed test server responded. Try again later.",
        error.TransferFailed => "The server stopped responding mid-test. Try again later.",
        error.OutOfMemory => "Out of memory.",
        error.Canceled => "The speed test was canceled.",
    };
}

fn kbpsToMbps(kbps: u64) f64 {
    return @as(f64, @floatFromInt(kbps)) / 1000.0;
}

/// Large numerals, three rows tall. Each glyph is a 3x5 pixel bitmap drawn
/// with half-block characters, two pixel rows per row of text.
const big = struct {
    const digit_glyphs = [10][5]u3{
        .{ 0b111, 0b101, 0b101, 0b101, 0b111 },
        .{ 0b010, 0b110, 0b010, 0b010, 0b111 },
        .{ 0b111, 0b001, 0b111, 0b100, 0b111 },
        .{ 0b111, 0b001, 0b111, 0b001, 0b111 },
        .{ 0b101, 0b101, 0b111, 0b001, 0b001 },
        .{ 0b111, 0b100, 0b111, 0b001, 0b111 },
        .{ 0b111, 0b100, 0b111, 0b101, 0b111 },
        .{ 0b111, 0b001, 0b001, 0b001, 0b001 },
        .{ 0b111, 0b101, 0b111, 0b101, 0b111 },
        .{ 0b111, 0b101, 0b111, 0b001, 0b111 },
    };

    /// Whether pixel (x, y) of `char` is set. The five bitmap rows sit on
    /// pixel rows 1 to 5, leaving row 0 empty so the glyph rests on the
    /// bottom edge of its three text rows.
    fn pixel(char: u8, x: usize, y: usize) bool {
        if (y == 0) return false;
        if (char == '.') return y == 5;
        const bits = digit_glyphs[char - '0'][y - 1];
        return (bits >> @intCast(2 - x)) & 1 == 1;
    }

    fn writeRow(w: *Io.Writer, string: []const u8, row: usize) Io.Writer.Error!void {
        for (string, 0..) |char, i| {
            if (i != 0) try w.writeByte(' ');
            const glyph_width: usize = if (char == '.') 1 else 3;
            for (0..glyph_width) |x| {
                const top = pixel(char, x, row * 2);
                const bottom = pixel(char, x, row * 2 + 1);
                try w.writeAll(if (top and bottom) "█" else if (top) "▀" else if (bottom) "▄" else " ");
            }
        }
    }
};

/// A speedometer drawn with braille characters: each terminal cell holds a
/// 2x4 grid of dots, which gives enough resolution for a smooth arc.
const Gauge = struct {
    const cols = 34;
    const rows = 14;
    const center_x: f64 = cols; // in dots: half of cols * 2
    const center_y: f64 = 32;
    const radius: f64 = 30;
    /// The arc runs clockwise from lower-left (225°) to lower-right (-45°).
    const start_angle: f64 = 225.0 * std.math.pi / 180.0;
    const sweep: f64 = 270.0 * std.math.pi / 180.0;

    /// Marks on the dial, evenly spaced along the arc. The scale is
    /// non-linear so that slow and fast connections both move the needle.
    /// Both units reach the same top speed.
    const Scale = struct {
        ticks: [tick_count]f64,
        labels: [tick_count][]const u8,

        const megabits: Scale = .{
            .ticks = .{ 0, 5, 10, 50, 100, 250, 500, 750, 1000 },
            .labels = .{ "0", "5", "10", "50", "100", "250", "500", "750", "1000" },
        };
        const megabytes: Scale = .{
            .ticks = .{ 0, 1, 5, 10, 25, 50, 75, 100, 125 },
            .labels = .{ "0", "1", "5", "10", "25", "50", "75", "100", "125" },
        };

        fn of(unit: speedtest.Unit) *const Scale {
            return switch (unit) {
                .megabits => &megabits,
                .megabytes => &megabytes,
            };
        }
    };
    const tick_count = 9;

    /// Later tones win when several marks share a cell.
    const Tone = enum { track, tick, glow, lit, needle };
    const TextTone = enum { label, caption };

    dots: [rows][cols]u8 = @splat(@splat(0)),
    tones: [rows][cols]Tone = @splat(@splat(.track)),
    /// For `lit` cells, the position along the arc; for `glow` cells, the
    /// brightness. Both are 0 to 1.
    amounts: [rows][cols]f32 = @splat(@splat(0)),
    text: [rows][cols]u8 = @splat(@splat(0)),
    text_tones: [rows][cols]TextTone = @splat(@splat(.label)),

    /// Maps a speed in Mbps to a position along the arc for `unit`, 0 to 1.
    fn fraction(mbps: f64, unit: speedtest.Unit) f64 {
        if (mbps <= 0) return 0;
        const speed = unit.fromMbps(mbps);
        const ticks = &Scale.of(unit).ticks;
        for (ticks[1..], 1..) |tick, i| {
            if (speed <= tick) {
                const below = ticks[i - 1];
                const within = (speed - below) / (tick - below);
                return (@as(f64, @floatFromInt(i - 1)) + within) / (tick_count - 1);
            }
        }
        return 1;
    }

    fn angle(f: f64) f64 {
        return start_angle - f * sweep;
    }

    fn dot(g: *Gauge, x: f64, y: f64, tone: Tone, amount: f64) void {
        if (x < 0 or y < 0) return;
        const xi: usize = @trunc(x);
        const yi: usize = @trunc(y);
        const col = xi / 2;
        const row = yi / 4;
        if (col >= cols or row >= rows) return;
        // Braille dot numbering: the left column is bits 0, 1, 2, 6 from
        // top to bottom and the right column is bits 3, 4, 5, 7.
        const bits = [2][4]u8{ .{ 0x01, 0x02, 0x04, 0x40 }, .{ 0x08, 0x10, 0x20, 0x80 } };
        g.dots[row][col] |= bits[xi % 2][yi % 4];
        if (@backingInt(tone) >= @backingInt(g.tones[row][col])) {
            g.tones[row][col] = tone;
            g.amounts[row][col] = @floatCast(amount);
        }
    }

    const Arc = struct {
        /// The arc is lit, in the theme's gradient, up to this fraction.
        filled_to: f64 = 0,
        /// When set, a soft glow is centered on this fraction instead.
        glow_at: ?f64 = null,
    };

    fn drawArc(g: *Gauge, arc: Arc) void {
        const steps = 480;
        for (0..steps + 1) |i| {
            const f = @as(f64, @floatFromInt(i)) / steps;
            var tone: Tone = .track;
            var amount: f64 = 0;
            if (arc.glow_at) |at| {
                const brightness = 1 - @abs(f - at) / 0.16;
                if (brightness > 0) {
                    tone = .glow;
                    amount = brightness;
                }
            } else if (arc.filled_to > 0 and f <= arc.filled_to) {
                tone = .lit;
                amount = f;
            }
            const a = angle(f);
            var r = radius - 1.5;
            while (r <= radius + 1.5) : (r += 0.5) {
                g.dot(center_x + r * @cos(a), center_y - r * @sin(a), tone, amount);
            }
        }
    }

    /// A short mark inside the arc at each labeled speed.
    fn drawTicks(g: *Gauge) void {
        for (0..tick_count) |i| {
            const a = angle(@as(f64, @floatFromInt(i)) / (tick_count - 1));
            var r = radius - 5.0;
            while (r <= radius - 3.0) : (r += 0.5) {
                g.dot(center_x + r * @cos(a), center_y - r * @sin(a), .tick, 0);
            }
        }
    }

    /// The needle is two dots wide near the hub and tapers to a point.
    fn drawNeedle(g: *Gauge, f: f64) void {
        const a = angle(f);
        const length = radius - 11.0;
        var r: f64 = 0;
        while (r <= length) : (r += 0.5) {
            const x = center_x + r * @cos(a);
            const y = center_y - r * @sin(a);
            g.dot(x, y, .needle, 0);
            if (r < length * 0.55) {
                // Offset sideways, perpendicular to the needle.
                g.dot(x - 0.8 * @sin(a), y - 0.8 * @cos(a), .needle, 0);
                g.dot(x + 0.8 * @sin(a), y + 0.8 * @cos(a), .needle, 0);
            }
        }
        // Hub.
        var dy: f64 = -2;
        while (dy <= 2) : (dy += 1) {
            var dx: f64 = -2;
            while (dx <= 2) : (dx += 1) {
                if (dx * dx + dy * dy <= 5) g.dot(center_x + dx, center_y + dy, .needle, 0);
            }
        }
    }

    fn drawLabels(g: *Gauge, unit: speedtest.Unit) void {
        for (Scale.of(unit).labels, 0..) |label, i| {
            const a = angle(@as(f64, @floatFromInt(i)) / (tick_count - 1));
            const x = center_x + (radius - 9.0) * @cos(a);
            const y = center_y - (radius - 9.0) * @sin(a);
            const row: usize = @trunc(y / 4);
            const middle: usize = @trunc(x / 2);
            g.put(row, middle -| (label.len / 2), label, .label);
        }
    }

    /// Names the current phase in the opening at the bottom of the dial.
    fn drawCaption(g: *Gauge, caption: []const u8) void {
        g.put(rows - 2, (cols -| caption.len) / 2, caption, .caption);
    }

    fn put(g: *Gauge, row: usize, col: usize, string: []const u8, tone: TextTone) void {
        if (row >= rows) return;
        for (string, 0..) |char, offset| {
            if (col + offset >= cols) break;
            g.text[row][col + offset] = char;
            g.text_tones[row][col + offset] = tone;
        }
    }

    fn writeRow(g: *const Gauge, screen: *Screen, row: usize, theme: Theme) Io.Writer.Error!void {
        var current: ?Rgb = null;
        for (0..cols) |col| {
            const char = g.text[row][col];
            const amount: f64 = g.amounts[row][col];
            const color: Rgb = if (char != 0) switch (g.text_tones[row][col]) {
                .label => palette.muted,
                .caption => theme.to,
            } else switch (g.tones[row][col]) {
                .track => palette.track,
                .tick => palette.tick,
                .glow => palette.track.mix(theme.to, amount),
                .lit => theme.at(amount),
                .needle => palette.text,
            };
            if (current == null or !current.?.eql(color)) {
                try screen.color(color);
                current = color;
            }
            if (char != 0) {
                try screen.w.writeByte(char);
            } else {
                try screen.w.print("{u}", .{@as(u21, 0x2800) + g.dots[row][col]});
            }
        }
    }
};

test "gauge scale" {
    const expectApprox = std.testing.expectApproxEqAbs;
    try expectApprox(0.0, Gauge.fraction(0, .megabits), 1e-9);
    try expectApprox(0.125, Gauge.fraction(5, .megabits), 1e-9);
    try expectApprox(0.5, Gauge.fraction(100, .megabits), 1e-9);
    // Halfway between the 100 and 250 marks.
    try expectApprox(0.5625, Gauge.fraction(175, .megabits), 1e-9);
    try expectApprox(1.0, Gauge.fraction(1000, .megabits), 1e-9);
    try expectApprox(1.0, Gauge.fraction(5000, .megabits), 1e-9);
    // 40 Mbps is 5 MB/s, the third mark on that scale.
    try expectApprox(0.25, Gauge.fraction(40, .megabytes), 1e-9);
    try expectApprox(1.0, Gauge.fraction(1000, .megabytes), 1e-9);
}

test "history keeps the most recent samples" {
    var history: History = .{};
    for (0..40) |i| history.push(@floatFromInt(i));
    try std.testing.expectEqual(panel_width, history.len);
    try std.testing.expectEqual(16.0, history.samples[0]);
    try std.testing.expectEqual(39.0, history.samples[panel_width - 1]);
}

test "truncate keeps whole characters" {
    try std.testing.expectEqualStrings("Téléc", truncate("Télécom", 5));
    try std.testing.expectEqualStrings("Net", truncate("Net", 5));
}

test "big numerals" {
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    for (0..3) |row| {
        try big.writeRow(&out.writer, "1.7", row);
        try out.writer.writeByte('\n');
    }
    try std.testing.expectEqualStrings(
        \\ ▄    ▄▄▄
        \\▀█      █
        \\▄█▄ ▄   █
        \\
    , out.written());
}

test "256-color fallback" {
    try std.testing.expectEqual(16, nearest256(.{ .r = 0, .g = 0, .b = 0 }));
    try std.testing.expectEqual(231, nearest256(.{ .r = 255, .g = 255, .b = 255 }));
    try std.testing.expectEqual(196, nearest256(.{ .r = 255, .g = 0, .b = 0 }));
}
