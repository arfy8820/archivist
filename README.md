# Archivist

Archivist is a personal media archiving CLI for downloading and organizing media from YouTube-style sources and podcast feeds.

Archivist is a Zig executable that stores named targets in a TOML config file, runs external downloaders, and writes per-sync process logs. Existing Archivist TOML files work with the Zig build.

## Requirements

* Zig 0.17.1
* On macOS, the Command Line Tools SDK provides libedit. On Linux, install the GNU Readline development library for editable prompts. Build with `-Dline-editing=false` to use basic stdin prompts on either platform.
* `yt-dlp` on `PATH` for YouTube, YouTube playlist, SoundCloud, and other yt-dlp-supported sources
* `deno` on `PATH` for podcast targets, because podcast sync runs `deno x podcast-dl ...`

## Build

```bash
zig build
```

The executable is installed at `zig-out/bin/archivist`. Run it through the build with

```bash
zig build run -- --help
```

Run the test suite with `zig build test`. The executable reports version `1.1.0`.

## Configuration

By default, Archivist reads and writes:

```text
~/.config/archivist/config.toml
```

Set `ARCHIVIST_CONFIG_DIR` to change the config directory, or pass `--config-file`/`-c` to use a specific config file:

```bash
archivist --config-file ./config.toml list
```

To create a new default config at an explicit path:

```bash
archivist --config-file ./config.toml
```

Default media directories are:

```text
~/Videos/YouTube
~/Music/Podcasts
```

Current config shape:

```toml
youtube_dir = "/Users/me/Videos/YouTube"
podcast_dir = "/Users/me/Music/Podcasts"
default_youtube_template = "%(playlist)s/%(upload_date>%Y-%m-%d)s - %(title)s.%(ext)s"
default_podcast_template = "{{release_year}}-{{release_month}}-{{release_day}} - {{title}}"

[targets.youtube-linux]
urls = ["https://www.youtube.com/example"]
source = "youtube"
subdir = true

[targets.my-podcast]
urls = ["https://example.com/feed.xml"]
source = "podcast"
subdir = true
```

Targets may store one or more URLs:

```toml
[targets.example]
urls = [
  "https://www.youtube.com/@example/playlists",
  "https://www.youtube.com/@example",
]
source = "youtube"
```

`yt_dlp_options` and `podcast_dl_options` are TOML arrays of strings. They are added before Archivist's generated sync arguments for each downloader.

## Commands

Global options:

```bash
archivist --json list
archivist --verbose sync my-target
archivist --config-file ./config.toml config show
archivist --version
```

Target management:

```bash
archivist add --url https://www.youtube.com/example --label youtube-linux --type youtube
archivist add --url https://www.youtube.com/example --label youtube-linux --type youtube --subdir
archivist add --url https://www.youtube.com/@example/playlists --label example --type youtube --include-all
archivist add --url https://example.com/feed.xml --label my-podcast --type podcast
archivist add --url https://example.com/feed.xml --type podcast --output "{{title}}"
archivist list
archivist list --all
archivist list my-podcast
archivist probe my-podcast
archivist info my-podcast
archivist remove my-podcast
archivist remove my-podcast --delete-archive
```

`list` without a target lists all configured targets. `list <target>` lists one target, and `list --all` explicitly lists all targets. Human-readable list output starts with the configured default YouTube and podcast templates.

If `--label` is omitted, Archivist probes the first URL and prompts for a label with the detected label pre-filled for editing. YouTube labels are probed with `yt-dlp --dump-json`; podcast labels are probed with `deno x podcast-dl --info`. Interactive `add` pre-fills the output template prompt with the selected source's default template; leaving it unchanged stores no per-target override, while editing it stores `output_template` on the target. `add` prompts whether to store downloads in a target subdirectory unless `--subdir` is passed. When no `--url` is supplied, interactive add asks whether to add another URL to the target.

`info <target>` prints downloader-provided info for a target. Podcast targets run `deno x podcast-dl --info --url <url>`. YouTube targets run `yt-dlp -I 0 --print playlist:description --skip-download <url>`.

When adding a YouTube URL ending in `/playlists`, Archivist asks whether to also add the base URL to capture videos not in a playlist. `--include-all` answers yes without prompting.

Sync:

```bash
archivist sync
archivist sync --all
archivist sync youtube-linux
```

`sync` without a target syncs all configured targets.

Configuration:

```bash
archivist config show
archivist config show youtube_dir
archivist config set youtube_dir /Volumes/archive/youtube
archivist config set podcast_dir /Volumes/archive/podcasts
archivist config set default_youtube_template "%(playlist)s/%(upload_date>%Y-%m-%d)s - %(title)s.%(ext)s"
archivist config set default_podcast_template "{{release_year}}-{{release_month}}-{{release_day}} - {{title}}"
archivist config set yt_dlp_options '["--ignore-errors", "--no-warnings"]'
archivist config set podcast_dl_options '["--debug"]'
archivist config set podcast_dl_options
archivist config edit
```

Passing no value to `yt_dlp_options`, `podcast_dl_options`, or `targets` clears that property. Directory properties require a value.

`config edit` opens the config file in `$VISUAL` or `$EDITOR` if set. Otherwise, Archivist uses `open -t` on macOS, `xdg-open` on Linux, or Notepad on Windows.

Recognized config property aliases include:

```text
youtube_dir, youtube-dir
podcast_dir, podcast-dir
default_youtube_template, default-youtube-template
default_podcast_template, default-podcast-template
targets
yt_dlp_options, yt_dlp_opts, yt_dlp, yt-dlp
podcast_dl_options, podcast_dl_opts, podcast_dl, podcast-dl
```

## Download Layout

YouTube sync runs:

```text
yt-dlp --download-archive <youtube_dir>/<label>/.download-archive.txt --paths <youtube_dir> -o <template> <url> [<url>...]
```

If a target has `subdir = true`, YouTube `--paths` points at `<youtube_dir>/<target key>`. If `subdir` is false or omitted, `--paths` points at `<youtube_dir>`.

Podcast sync runs:

```text
deno x podcast-dl --url <url> --out-dir <podcast_dir>/<label> --threads 3 --episode-template <template> --archive <podcast_dir>/<label>/archive.json --include-meta --include-episode-meta
```

For podcast targets, `--output` overrides only the episode filename template. Archivist stores podcast downloads, archive state, and the latest sync log under `<podcast_dir>/<label>`.

The latest sync log for each target is written beside that target's archive file:

```text
<youtube_dir>/<label>/sync.log
<podcast_dir>/<label>/sync.log
```

Each sync replaces the previous `sync.log` for that target. During sync, downloader stdout and stderr are streamed into the log file as the subprocess runs. The terminal still shows the per-target summary after the subprocess exits.

## Current Implementation

```text
build.zig          Build, run, and test steps
build.zig.zon      Package metadata and Zig version
src/cli.zig        Command-line parsing
src/help.zig       Command help text
src/main.zig       Command handlers and output
src/model.zig      Targets, source inference, and path helpers
src/config.zig     TOML configuration and property commands
src/toml.zig       TOML parsing and writing helpers
src/input.zig      Interactive prompts and stdin fallback
src/label.zig      Label sanitization
src/download.zig   Downloader arguments and metadata
src/process.zig    Subprocess execution and streamed logs
src/context.zig    Command I/O and environment
```

The build includes the TOML parser and its license under `vendor/tomlc17`, pinned to commit `93f6a3eedeaeba594cd6b8831222e1e036823142`. [tomlc17 source](https://github.com/cktan/tomlc17/tree/93f6a3eedeaeba594cd6b8831222e1e036823142)

See [docs/architecture.md](docs/architecture.md) for architecture notes.
