//! The platform-specific parts of the full-screen interface: switching the
//! terminal to raw mode, reading keys without blocking, and asking for the
//! window size.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

pub const Size = struct { cols: usize, rows: usize };

pub const Terminal = if (builtin.os.tag == .windows) Windows else Posix;

const Posix = struct {
    const posix = std.posix;

    original: posix.termios,

    /// Puts the terminal in raw mode until `leave` is called.
    pub fn enter() !Posix {
        const original = try posix.tcgetattr(posix.STDIN_FILENO);
        var raw = original;
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.ISIG = false;
        raw.lflag.IEXTEN = false;
        raw.iflag.IXON = false;
        raw.iflag.ICRNL = false;
        // Reads return immediately, with zero bytes when no key is waiting.
        raw.cc[@backingInt(posix.V.MIN)] = 0;
        raw.cc[@backingInt(posix.V.TIME)] = 0;
        try posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, raw);
        return .{ .original = original };
    }

    pub fn leave(t: *const Posix) void {
        posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, t.original) catch {};
    }

    /// Returns the keys pressed since the last call, without waiting.
    /// Ctrl-C arrives as byte 3 because signal keys are turned off.
    pub fn readKeys(t: *const Posix, buffer: []u8) []u8 {
        _ = t;
        const n = posix.read(posix.STDIN_FILENO, buffer) catch 0;
        return buffer[0..n];
    }

    pub fn size(t: *const Posix, io: Io) ?Size {
        _ = t;
        var winsize: posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
        const result = io.operate(.{ .device_io_control = .{
            .file = .stdout(),
            .code = posix.T.IOCGWINSZ,
            .arg = &winsize,
        } }) catch return null;
        if (result.device_io_control < 0 or winsize.col == 0 or winsize.row == 0) return null;
        return .{ .cols = winsize.col, .rows = winsize.row };
    }
};

const Windows = struct {
    const HANDLE = std.os.windows.HANDLE;
    const BOOL = i32;
    const DWORD = u32;

    const std_input_handle: DWORD = @bitCast(@as(i32, -10));
    const std_output_handle: DWORD = @bitCast(@as(i32, -11));

    const enable_processed_input: DWORD = 0x0001;
    const enable_line_input: DWORD = 0x0002;
    const enable_echo_input: DWORD = 0x0004;
    const enable_virtual_terminal_input: DWORD = 0x0200;
    const enable_processed_output: DWORD = 0x0001;
    const enable_virtual_terminal_processing: DWORD = 0x0004;
    const utf8_code_page: c_uint = 65001;
    const key_event: u16 = 0x0001;

    const Coord = extern struct { x: i16, y: i16 };
    const SmallRect = extern struct { left: i16, top: i16, right: i16, bottom: i16 };
    const ScreenBufferInfo = extern struct {
        size: Coord,
        cursor_position: Coord,
        attributes: u16,
        window: SmallRect,
        maximum_window_size: Coord,
    };
    const KeyEvent = extern struct {
        key_down: BOOL,
        repeat_count: u16,
        virtual_key_code: u16,
        virtual_scan_code: u16,
        char: u16,
        control_key_state: DWORD,
    };
    const InputRecord = extern struct {
        event_type: u16,
        event: extern union { key: KeyEvent, other: [16]u8 },
    };

    extern "kernel32" fn GetStdHandle(handle: DWORD) callconv(.winapi) ?HANDLE;
    extern "kernel32" fn GetConsoleMode(console: HANDLE, mode: *DWORD) callconv(.winapi) BOOL;
    extern "kernel32" fn SetConsoleMode(console: HANDLE, mode: DWORD) callconv(.winapi) BOOL;
    extern "kernel32" fn GetConsoleOutputCP() callconv(.winapi) c_uint;
    extern "kernel32" fn SetConsoleOutputCP(code_page: c_uint) callconv(.winapi) BOOL;
    extern "kernel32" fn GetNumberOfConsoleInputEvents(console: HANDLE, count: *DWORD) callconv(.winapi) BOOL;
    extern "kernel32" fn ReadConsoleInputW(console: HANDLE, buffer: [*]InputRecord, length: DWORD, read: *DWORD) callconv(.winapi) BOOL;
    extern "kernel32" fn GetConsoleScreenBufferInfo(console: HANDLE, info: *ScreenBufferInfo) callconv(.winapi) BOOL;

    input: HANDLE,
    output: HANDLE,
    input_mode: DWORD,
    output_mode: DWORD,
    code_page: c_uint,

    /// Puts the console in raw mode, with escape sequences and UTF-8 output
    /// turned on, until `leave` is called.
    pub fn enter() !Windows {
        const input = GetStdHandle(std_input_handle) orelse return error.NotATerminal;
        const output = GetStdHandle(std_output_handle) orelse return error.NotATerminal;

        var t: Windows = .{
            .input = input,
            .output = output,
            .input_mode = 0,
            .output_mode = 0,
            .code_page = GetConsoleOutputCP(),
        };
        if (GetConsoleMode(input, &t.input_mode) == 0) return error.NotATerminal;
        if (GetConsoleMode(output, &t.output_mode) == 0) return error.NotATerminal;

        // Without escape sequence support the interface cannot be drawn.
        const output_mode = t.output_mode | enable_processed_output | enable_virtual_terminal_processing;
        if (SetConsoleMode(output, output_mode) == 0) return error.UnsupportedTerminal;

        const input_mode = t.input_mode & ~(enable_line_input | enable_echo_input | enable_processed_input);
        if (SetConsoleMode(input, input_mode | enable_virtual_terminal_input) == 0) {
            _ = SetConsoleMode(input, input_mode);
        }
        _ = SetConsoleOutputCP(utf8_code_page);
        return t;
    }

    pub fn leave(t: *const Windows) void {
        _ = SetConsoleOutputCP(t.code_page);
        _ = SetConsoleMode(t.input, t.input_mode);
        _ = SetConsoleMode(t.output, t.output_mode);
    }

    /// Returns the keys pressed since the last call, without waiting.
    /// Ctrl-C arrives as byte 3 because processed input is turned off.
    pub fn readKeys(t: *const Windows, buffer: []u8) []u8 {
        var len: usize = 0;
        while (len < buffer.len) {
            var pending: DWORD = 0;
            if (GetNumberOfConsoleInputEvents(t.input, &pending) == 0 or pending == 0) break;
            var records: [1]InputRecord = undefined;
            var read: DWORD = 0;
            if (ReadConsoleInputW(t.input, &records, 1, &read) == 0 or read == 0) break;
            // Mouse, focus and resize events also arrive here; skip them.
            const record = records[0];
            if (record.event_type != key_event or record.event.key.key_down == 0) continue;
            const char = record.event.key.char;
            if (char == 0 or char > 127) continue;
            buffer[len] = @intCast(char);
            len += 1;
        }
        return buffer[0..len];
    }

    pub fn size(t: *const Windows, io: Io) ?Size {
        _ = io;
        var info: ScreenBufferInfo = undefined;
        if (GetConsoleScreenBufferInfo(t.output, &info) == 0) return null;
        const cols = @as(i32, info.window.right) - info.window.left + 1;
        const rows = @as(i32, info.window.bottom) - info.window.top + 1;
        if (cols <= 0 or rows <= 0) return null;
        return .{ .cols = @intCast(cols), .rows = @intCast(rows) };
    }
};
