# Architecture Notes

## Current Shape

Archivist builds as one Zig executable. The CLI parser, configuration store, downloader integration, process runner, and prompt handling live in separate modules. The Zig standard library handles JSON and subprocess I/O. The vendored tomlc17 library parses TOML and libedit or Readline provides terminal editing where enabled.

## Implemented Data Flow

```text
CLI argv
    -> CLI parser
    -> run
        -> resolve config path
        -> load TOML config
        -> command handler
            -> optional config write
            -> optional external process call
            -> optional process log write
    -> exit code
```

`src/main.zig` owns command handling, prompts, and console rendering. Domain types, config persistence, process execution, paths, and downloader argument construction live in separate modules.

## Domain Model

The core types include

* `Source` with `youtube` and `podcast`.
* `Target`, keyed by target name, including `urls`, `source`, boolean `subdir`, and `output_template`.
* `Config`, including YouTube and podcast roots, default templates, targets, and optional TOML option blocks.
* `process.Result` for external process outcomes.

Source inference is intentionally simple:

* YouTube mode is selected for YouTube, youtu.be, SoundCloud, and unknown URLs.
* Podcast mode is selected for feed/RSS/XML-looking URLs and a few known podcast hosts.
* Explicit target source wins over inference.

## Paths

Default paths:

```text
youtube_dir default: ~/Videos/YouTube
podcast_dir default: ~/Music/Podcasts
config dir default: ~/.config/archivist
config file: <config dir>/config.toml
```

`ARCHIVIST_CONFIG_DIR` overrides the config directory. The global `--config-file` CLI option overrides the config file path for a run.

## Config Store

Config is loaded and saved as TOML with the same schema as the Rust version. Writes replace the config atomically, and targets are written in label order.

Current config fields:

```toml
youtube_dir = "..."
podcast_dir = "..."
default_youtube_template = "..."
default_podcast_template = "..."

[targets.example]
urls = ["..."]
source = "youtube"
subdir = true
```

`yt_dlp_options` and `podcast_dl_options` are parsed and persisted as TOML arrays of strings. YouTube options are prepended to `yt-dlp` sync arguments. Podcast options are inserted after `deno x podcast-dl` and before Archivist's generated podcast-dl sync arguments.

## Process Runner

The process runner returns an exit code and captured stdout and stderr. During sync it reads both child streams concurrently and flushes their labeled chunks to the target log as they arrive. It adds an exit code after the child finishes, then the command handler prints the per-target summary.

## yt-dlp Integration

The yt-dlp path provides:

* Metadata probing with `yt-dlp --dump-json --skip-download --playlist-end 1 <url>`.
* Label suggestions from channel handle, uploader id, channel, or uploader.
* Sync arguments using `--download-archive`, `--paths`, and `-o`.

The archive file for a YouTube target is:

```text
<youtube_dir>/<label>/.download-archive.txt
```

The latest sync log for a YouTube target is:

```text
<youtube_dir>/<label>/sync.log
```

Targets can store one or more URLs. Sync passes all stored YouTube URLs to one yt-dlp invocation sharing the same archive file. When adding a YouTube URL ending in `/playlists`, Archivist can add the base URL to the target URL list as well.

## podcast-dl Integration

Podcast support runs podcast-dl through Deno:

```text
deno x podcast-dl ...
```

It provides:

* Feed title probing with `deno x podcast-dl --info --url <url>`.
* Sync arguments using `--out-dir`, `--episode-template`, `--archive`, `--include-meta`, and `--include-episode-meta`.

Podcast output is rooted at:

```text
<podcast_dir>/<label>
```

The podcast archive file is:

```text
<podcast_dir>/<label>/archive.json
```

The latest sync log for a podcast target is:

```text
<podcast_dir>/<label>/sync.log
```

## CLI Behavior

Implemented commands:

```text
list [--all|name]
config show [property]
config set <property> [value]
config edit
probe <name>
info <name>
sync [--all|name]
add [--url URL]... [--label LABEL] [--output TEMPLATE] [--type auto|youtube|podcast] [--subdir] [--include-all]
remove <name> [--delete-archive]
```

Implemented global options:

```text
--config-file, -c
--json, -j
--verbose, -v
--version
```

JSON output is available for `list`, `config show`, `probe`, and `--version`. `info` prints raw downloader output. Human-readable `list` output starts with the configured default templates. `config edit` opens the config without parsing it first, so it can be used to repair invalid TOML. Sync still prints human-readable process status and streams subprocess output to process logs.

## Error Handling

Zig error unions carry failures through the config, prompt, and process helpers. The CLI turns those failures into diagnostics and exit codes.

Current exit code conventions:

* `0` for success.
* `1` for config, external process, or command execution failures.
* `2` for usage errors.
* `130` for a canceled interactive prompt.
* Sync returns the last non-zero downloader exit code if any target fails.

## Future GUI Requirements To Preserve

To keep a GUI path open, avoid adding behavior that depends on console output as the only state channel.

Useful future work:

* Structured sync result values.
* Dry-run support.
* Cancellation and progress events for process execution.
* Tests for config parsing, target validation, template resolution, and argument construction.
* Moving prompt/rendering code out of orchestration once application services exist.
