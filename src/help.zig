pub const root =
    \\Archivist stores named media targets in a TOML config file, then delegates downloads and metadata lookups to yt-dlp and podcast-dl.
    \\
    \\Usage: archivist [OPTIONS] [COMMAND]
    \\
    \\Commands:
    \\  list    List configured targets
    \\  add     Add a target to the config
    \\  remove  Remove a target from the config
    \\  sync    Download one target or all targets
    \\  probe   Show the inferred source type for a target
    \\  info    Print downloader-provided info for a target
    \\  config  Show, edit, or update config properties
    \\  help    Print this message or the help of the given subcommand(s)
    \\
    \\Options:
    \\  -c, --config-file <PATH>
    \\          Use a specific TOML config file
    \\
    \\  -j, --json
    \\          Print supported command output as JSON
    \\
    \\  -v, --verbose
    \\          Show informational command logging
    \\
    \\      --version
    \\          Print the Archivist version
    \\
    \\  -h, --help
    \\          Print help (see a summary with '-h')
    \\
    \\Examples:
    \\  archivist add --url https://www.youtube.com/@example --type youtube
    \\  archivist list --all
    \\  archivist sync my-target
    \\  archivist config edit
    \\
;

pub const summary =
    \\Personal media archiving CLI
    \\
    \\Usage: archivist [OPTIONS] [COMMAND]
    \\
    \\Commands:
    \\  list    List configured targets
    \\  add     Add a target to the config
    \\  remove  Remove a target from the config
    \\  sync    Download one target or all targets
    \\  probe   Show the inferred source type for a target
    \\  info    Print downloader-provided info for a target
    \\  config  Show, edit, or update config properties
    \\  help    Print this message or the help of the given subcommand(s)
    \\
    \\Options:
    \\  -c, --config-file <PATH>  Use a specific TOML config file
    \\  -j, --json                Print supported command output as JSON
    \\  -v, --verbose             Show informational command logging
    \\      --version             Print the Archivist version
    \\  -h, --help                Print help (see more with '--help')
    \\
    \\Examples:
    \\  archivist add --url https://www.youtube.com/@example --type youtube
    \\  archivist list --all
    \\  archivist sync my-target
    \\  archivist config edit
    \\
;

pub const list =
    \\List configured targets
    \\
    \\Usage: archivist list [OPTIONS] [NAME]
    \\
    \\Arguments:
    \\  [NAME]  Target label to list
    \\
    \\Options:
    \\      --all   List all targets explicitly
    \\  -h, --help  Print help
    \\
;

pub const add =
    \\Add a target to the config
    \\
    \\Usage: archivist add [OPTIONS]
    \\
    \\Options:
    \\      --url <URL>          URL to store on the target; may be supplied multiple times
    \\      --label <NAME>       Target label to store in the config
    \\      --output <TEMPLATE>  Per-target output template override
    \\      --type <TYPE>        Target source type: auto, youtube, or podcast
    \\      --subdir             Store downloads under a subdirectory named after the target
    \\      --include-all        For YouTube /playlists URLs, also add the base URL without prompting
    \\  -h, --help               Print help
    \\
;

pub const remove =
    \\Remove a target from the config
    \\
    \\Usage: archivist remove [OPTIONS] <NAME>
    \\
    \\Arguments:
    \\  <NAME>  Target label to remove
    \\
    \\Options:
    \\      --delete-archive  Also remove the target archive file
    \\  -h, --help            Print help
    \\
;

pub const sync =
    \\Download one target or all targets
    \\
    \\Usage: archivist sync [OPTIONS] [NAME]
    \\
    \\Arguments:
    \\  [NAME]  Target label to sync
    \\
    \\Options:
    \\      --all   Sync all targets explicitly
    \\  -h, --help  Print help
    \\
;

pub const probe =
    \\Show the inferred source type for a target
    \\
    \\Usage: archivist probe <NAME>
    \\
    \\Arguments:
    \\  <NAME>  Target label to inspect
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;

pub const info =
    \\Print downloader-provided info for a target
    \\
    \\Usage: archivist info <NAME>
    \\
    \\Arguments:
    \\  <NAME>  Target label to query
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;

pub const config =
    \\Show, edit, or update config properties
    \\
    \\Usage: archivist config <COMMAND>
    \\
    \\Commands:
    \\  show  Show all config or one config property
    \\  set   Set or clear a config property
    \\  edit  Open the config file in your editor
    \\  help  Print this message or the help of the given subcommand(s)
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;

pub const show =
    \\Show all config or one config property
    \\
    \\Usage: archivist config show [PROPERTY]
    \\
    \\Arguments:
    \\  [PROPERTY]  Property name or alias to show
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;

pub const set =
    \\Set or clear a config property
    \\
    \\Usage: archivist config set <PROPERTY> [VALUE]...
    \\
    \\Arguments:
    \\  <PROPERTY>  Property name or alias to update
    \\  [VALUE]...  New value; omit to clear supported properties
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;

pub const edit =
    \\Open the config file in your editor
    \\
    \\Usage: archivist config edit
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;
