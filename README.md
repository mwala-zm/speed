# SPEED

Do the speedy thing 😮‍💨

`speedy` is an internet speed test for your terminal. It finds the fastest
nearby speedtest.net server, then measures your download, upload and ping on a
live speedometer, and tells you which network you are on.

```
SPEED  internet speed test

⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⣠⣤⣶⣶⣿⣿⣿⣿⣿⣿⣶⣶⣤⣄⡀⠀⠀⠀⠀⠀⠀⠀⠀⠀    PING
⠀⠀⠀⠀⠀⠀⢀⣤⣾⣿⡿⠟⠋⠉⠁⠀⠀⡆⠀⠈⠉⠙⠻⢿⣿⣷⣤⡀⠀⠀⠀⠀⠀⠀    50.1 ms
⠀⠀⠀⠀⢀⣴⣿⡿⠛⠳⡀⠀⠀⠀⠀⠀100⠀⠀⠀⠀⢀⠞⠛⢿⣿⣦⡀⠀⠀⠀⠀
⠀⠀⠀⣠⣿⣿⠋⠀⠀⠀50⠀⠀⠀⠀⠀⢰⠀⠀⠀250⠀⠀⠀⠙⣿⣿⣄⠀⠀⠀    ↓ DOWNLOAD          Mbps
⠀⠀⣰⣿⡿⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢸⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠈⢿⣿⣆⠀⠀     ▄  ▄▄▄ ▄▄▄    ▄  ▄▄▄
⠀⢠⣿⡿⠱⠄10⠀⠀⠀⠀⠀⠀⠀⠀⢠⣧⠀⠀⠀⠀⠀⠀⠀500⠠⠎⢿⣿⡄⠀    ▀█  ▄▄█ █ █   ▀█  ▄▄█
⠀⣼⣿⠇⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢸⣿⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠸⣿⣧⠀    ▄█▄ █▄▄ █▄█ ▄ ▄█▄ ▄▄█
⠀⣿⣿⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣸⣿⡀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣿⣿⠀    ▁▁▅▇████████████
⠀⣿⣿⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠻⠿⠃⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣿⣿⠀
⠀⢻⣿⡖⠋⠀5⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀750⠙⢲⣿⡟⠀    ↑ UPLOAD            Mbps
⠀⠘⣿⣷⡀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⣾⣿⠃⠀
⠀⠀⠹⣿⣷⡀⠀⠀⠀0⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀1000⠀⠀⢀⣾⣿⠏⠀⠀    —
⠀⠀⠀⠙⣿⣿⣄⡠⠂⠀⠀⠀⠀DOWNLOAD⠀⠀⠀⠀⠐⢄⣠⣿⣿⠋⠀⠀⠀
⠀⠀⠀⠀⠈⠻⠋⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠙⠟⠁⠀⠀⠀⠀

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━─────────────────────

Network  Example Net  203.0.113.7
Server   Telone  Harare, Zimbabwe

● Measuring download speed..       u MB/s   h history   q quit
```

## Features

- **Live speedometer.** A dial whose needle follows the measurement as it
  happens, with large readouts and a speed graph for download and upload.
- **Your network.** Shows the ISP and public IP address the test ran from.
- **Best server, automatically.** Probes the nearest servers and uses the one
  with the lowest latency.
- **Run history.** Saves each result and shows how it compares with your
  earlier runs on the same network.
- **Mbps or MB/s.** Switch units at any time, even mid-test.
- **Script friendly.** Prints plain text when piped, so it works in scripts and
  cron jobs.
- **One small binary.** Written in Zig with no dependencies beyond the standard
  library.

## Install

### Homebrew (macOS and Linux)

```shell
brew tap mwala-zm/speed https://github.com/mwala-zm/speed
brew install --HEAD mwala-zm/speed/speedy
```

This builds from source, and Homebrew installs Zig for the build if you don't
have it.

### Install script (macOS and Linux)

```shell
curl -fsSL https://raw.githubusercontent.com/mwala-zm/speed/main/install.sh | sh
```

This downloads the latest prebuilt binary, verifies its checksum and puts it in
`~/.local/bin`. Set `SPEEDY_INSTALL_DIR` to install somewhere else.

### Arch Linux (AUR)

```shell
yay -S speedy-bin    # prebuilt binary
yay -S speedy-git    # or build the latest commit
```

### Debian, Ubuntu, Fedora, Alpine

Download the package for your system from the
[latest release](https://github.com/mwala-zm/speed/releases/latest), then:

```shell
sudo apt install ./speedy_*_amd64.deb                # Debian, Ubuntu
sudo dnf install ./speedy-*.x86_64.rpm               # Fedora, RHEL
sudo apk add --allow-untrusted ./speedy_*_x86_64.apk # Alpine
```

Packages for ARM (`arm64`, `aarch64`) are on the same page.

### Nix

```shell
nix run github:mwala-zm/speed            # run without installing
nix profile install github:mwala-zm/speed
```

### Windows

```powershell
choco install speedy                 # Chocolatey
winget install MwalaMulenga.Speedy   # winget
```

Or download `speedy-windows-x86_64.zip` from the
[latest release](https://github.com/mwala-zm/speed/releases/latest). Use
Windows Terminal for the full-screen interface.

### From source

You need [Zig](https://ziglang.org/download/) 0.17.1 or newer.

```shell
git clone https://github.com/mwala-zm/speed.git
cd speed
zig build -Doptimize=ReleaseSafe
./zig-out/bin/speedy
```

## Usage

```shell
speedy
```

A test takes about 20 seconds. The interface needs a window of at least 62
columns by 23 rows.

| Key | Action |
| --- | --- |
| `r` | Run the test again, once one has finished |
| `u` | Switch between Mbps and MB/s |
| `h` | Show or hide your run history |
| `q` | Quit. The last result stays in your terminal |

### Options

| Option | Effect |
| --- | --- |
| `--plain` | Print plain text instead of the full-screen interface |
| `--bytes` | Show speeds in megabytes (MB/s) instead of megabits (Mbps) |
| `--history` | List your latest 20 runs instead of running a test |
| `--no-log` | Do not save this run to the history |
| `--version` | Print the version |
| `--help` | Print usage |

### Run history

Each completed test is added to a log on your computer, and compared with the
median of your last 10 runs on the same network (ISP). To see the latest runs,
press `h` in the interface or run `speedy --history`. Times are in UTC.

The log has one JSON object per line, so it is easy to process with other
tools. It records the time, speeds, ping, ISP and server, but not your IP
address. Delete the file to clear your history.

| Platform | Location |
| --- | --- |
| macOS, Linux | `~/.local/state/speedy/history.jsonl`, or under `$XDG_STATE_HOME` if set |
| Windows | `%LOCALAPPDATA%\speedy\history.jsonl` |

### Plain output

When the output is piped or redirected, or with `--plain`, `speedy` skips the
interface. Progress messages and the comparison with earlier runs go to stderr,
and the results go to stdout:

```console
$ speedy --plain
Finding the best server...
Measuring download speed...
Measuring upload speed...

Download: 219.55 Mbps (27.44 MB/s) | Upload: 26.65 Mbps (3.33 MB/s) | Ping: 48.89 ms
--------------------------------------------------------------------------------
NETWORK: Example Net | IP: 203.0.113.7 | COUNTRY: ZM
SERVER: speedtest2.telone.co.zw:8080 | SPONSOR: Telone | LOCATION: Harare, Zimbabwe
--------------------------------------------------------------------------------
```

The exit code is 0 on success and 1 if the test could not be completed.

## How it works

1. **Network.** Asks speedtest.net how it sees you, which gives your ISP and
   public IP address.
2. **Server.** Fetches the nearest servers and times a small request to the
   five closest. The fastest to answer is used, and that time is your ping.
3. **Download.** Pulls data over four parallel connections for about 8
   seconds. The first 1.5 seconds are a warm-up and are not counted.
4. **Upload.** Sends data the same way.

Good to know:

- The network name comes from speedtest.net's database of who owns each IP
  address. On a VPN it shows the VPN provider, and it can be out of date for
  providers that use addresses registered to another company.
- Results vary from run to run with network conditions, as with any speed
  test.
- The dial tops out at 1000 Mbps. Faster connections pin the needle, but the
  numbers stay accurate.

## Development

```shell
zig build run    # build and run
zig build test   # unit tests
zig fmt src      # format
```

| File | Contents |
| --- | --- |
| `src/main.zig` | Command-line options and plain output |
| `src/speedtest.zig` | The speed test itself |
| `src/Session.zig` | Runs a test in the background |
| `src/RunLog.zig` | Saves runs and compares them |
| `src/tui.zig` | The full-screen interface |
| `src/terminal.zig` | Raw mode, key input and window size, per platform |
| `packaging/` | Package definitions and the release build script |

### Releasing

Bump `version` in `build.zig.zon`, then push a matching tag such as `v1.0.0`.
The release workflow builds the binaries and packages for every platform and
publishes them as a GitHub release. See [packaging/README.md](packaging/README.md)
for how to submit a release to the AUR, Chocolatey and winget.

Have fun
