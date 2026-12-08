# AGENTS.md

## Project

Archivist is a Zig media archiving CLI.

Build and test the executable with `zig build` and `zig build test`. It uses `yt-dlp` for YouTube-style sources and `deno x podcast-dl` for podcast feeds.

## Current Files

The [README](../README.md#current-implementation) describes the module layout.

## Important Design Rule

Keep core behavior independent from the user interface where practical.

`src/main.zig` contains orchestration and console rendering. Keep new business rules in focused modules where practical instead of parser cases or print-only code paths.

## Coding Style

* Prefer clear Zig structs and enums.
* Use Zig error unions for recoverable failures.
* Avoid panics for expected user/configuration errors.
* Avoid adding heavy dependencies unless justified.
* Keep process execution behind a focused helper.
* Keep file system access out of pure domain logic.
* Use TOML for persisted config.

## CLI Behavior To Preserve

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

`list` and `sync` with no target mean all targets. `list <name>` lists one target; `list --all` explicitly lists all targets. Human-readable `list` output starts with the configured default templates. `add` may prompt for URL, output template, label, YouTube playlist expansion, and subdirectory behavior when options are omitted. Interactive detected-label and output-template prompts are pre-filled for editing; unchanged output template text means no target override. `--url` may be supplied multiple times. In interactive mode, `add` asks whether to add another URL to the target. `--subdir` stores the target under a key-named subdirectory by setting `subdir = true`. `--include-all` adds the base URL for YouTube URLs ending in `/playlists` without prompting.

## Config Shape

Current TOML config fields:

```text
youtube_dir
podcast_dir
default_youtube_template
default_podcast_template
targets
yt_dlp_options
podcast_dl_options
```

`yt_dlp_options` and `podcast_dl_options` are TOML arrays of strings. YouTube options are prepended to `yt-dlp` sync arguments. Podcast options are inserted after `deno x podcast-dl` and before Archivist's generated podcast-dl sync arguments.

## External Tools

Archivist may call:

* `yt-dlp`
* `deno x podcast-dl`

Do not scatter raw process calls throughout the codebase. Use or extend the existing process helper.

Log external tool commands clearly, but avoid leaking credentials or private tokens if authenticated URLs or headers are later supported.

During sync, subprocess stdout and stderr should stream into the per-target log file while the subprocess runs. Keep terminal output focused on command start and end-of-run summaries unless a later feature explicitly adds live terminal progress.

## Sync Behavior

Sync should be predictable and safe.

* Do not delete downloaded media unless explicitly requested.
* Do not silently rewrite unrelated config fields.
* Keep target names stable.
* Preserve archive files unless the user passes `remove --delete-archive`.
* Keep YouTube and podcast template behavior separate.

Current archive paths:

```text
YouTube: <youtube_dir>/<label>/.download-archive.txt
Podcast: <podcast_dir>/<label>/archive.json
```

Current sync log paths:

```text
YouTube: <youtube_dir>/<label>/sync.log
Podcast: <podcast_dir>/<label>/sync.log
```

## Podcast Support

Podcast support is first-class but currently delegates identity/archive behavior to podcast-dl.

When adding podcast features:

* Keep podcast naming templates separate from yt-dlp templates.
* Avoid assuming every episode has a clean title, date, duration, season, or episode number.
* Prefer stable episode identity using GUID if Archivist later owns podcast state.
* Fall back carefully to enclosure URL or another stable value.

## Testing Expectations

There are focused unit tests in the config, downloader, and process modules. When adding tests, prefer pure or near-pure behavior:

* Config parsing.
* Source type parsing and inference.
* Target validation.
* Template/argument construction.
* Command argument parsing where useful.

Avoid tests that require real network downloads unless they are explicitly integration tests.
