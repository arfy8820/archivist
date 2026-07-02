mod config;
mod input;
mod paths;
mod podcast_dl;
mod process;
mod types;
mod util;
mod yt_dlp;

use clap::{Args, Parser, Subcommand};
use config::{
    ConfigAction, ConfigCommand, ConfigProperty, load_config, parse_config_property, print_json,
    save_config, set_config_property, show_config_property,
};
use input::{confirm_no_default, prompt_required, prompt_with_initial};
use paths::{config_file, podcast_archive_file, sync_log_file, youtube_archive_file};
use process::{run_process, run_process_with_log};
use std::env;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command as ProcessCommand;
use types::{Config, ProbeInfo, ProcessResult, SourceType, Target, infer_source_type};
use util::{format_command, log_info, sanitize_label};

const APP_NAME: &str = "archivist";
const VERSION: &str = env!("CARGO_PKG_VERSION");

#[derive(Parser, Debug, Clone)]
#[command(
    name = APP_NAME,
    version = VERSION,
    about = "Personal media archiving CLI",
    long_about = "Archivist stores named media targets in a TOML config file, then delegates downloads and metadata lookups to yt-dlp and podcast-dl.",
    after_help = "Examples:\n  archivist add --url https://www.youtube.com/@example --type youtube\n  archivist list --all\n  archivist sync my-target\n  archivist config edit",
    disable_version_flag = true
)]
struct Cli {
    #[arg(
        short = 'c',
        long = "config-file",
        value_name = "PATH",
        help = "Use a specific TOML config file"
    )]
    config_file: Option<PathBuf>,
    #[arg(
        short = 'j',
        long = "json",
        help = "Print supported command output as JSON"
    )]
    json: bool,
    #[arg(
        short = 'v',
        long = "verbose",
        help = "Show informational command logging"
    )]
    verbose: bool,
    #[arg(long, help = "Print the Archivist version")]
    version: bool,
    #[command(subcommand)]
    command: Option<Commands>,
}

#[derive(Subcommand, Debug, Clone)]
enum Commands {
    #[command(about = "List configured targets")]
    List(ListArgs),
    #[command(about = "Add a target to the config")]
    Add(AddArgs),
    #[command(about = "Remove a target from the config")]
    Remove(RemoveArgs),
    #[command(about = "Download one target or all targets")]
    Sync(SyncArgs),
    #[command(about = "Show the inferred source type for a target")]
    Probe(ProbeArgs),
    #[command(about = "Print downloader-provided info for a target")]
    Info(InfoArgs),
    #[command(about = "Show, edit, or update config properties")]
    Config(ConfigCommand),
}

#[derive(Args, Debug, Clone)]
struct AddArgs {
    #[arg(
        long = "url",
        value_name = "URL",
        help = "URL to store on the target; may be supplied multiple times"
    )]
    urls: Vec<String>,
    #[arg(
        long,
        value_name = "NAME",
        help = "Target label to store in the config"
    )]
    label: Option<String>,
    #[arg(
        long,
        value_name = "TEMPLATE",
        help = "Per-target output template override"
    )]
    output: Option<String>,
    #[arg(
        long = "type",
        value_name = "TYPE",
        help = "Target source type: auto, youtube, or podcast"
    )]
    source_type: Option<String>,
    #[arg(
        long,
        help = "Store downloads under a subdirectory named after the target"
    )]
    subdir: bool,
    #[arg(
        long = "include-all",
        help = "For YouTube /playlists URLs, also add the base URL without prompting"
    )]
    include_all: bool,
}

#[derive(Args, Debug, Clone)]
struct RemoveArgs {
    #[arg(value_name = "NAME", help = "Target label to remove")]
    name: String,
    #[arg(long = "delete-archive", help = "Also remove the target archive file")]
    delete_archive: bool,
}

#[derive(Args, Debug, Clone)]
struct SyncArgs {
    #[arg(value_name = "NAME", help = "Target label to sync")]
    name: Option<String>,
    #[arg(long, help = "Sync all targets explicitly")]
    all: bool,
}

#[derive(Args, Debug, Clone)]
struct ListArgs {
    #[arg(value_name = "NAME", help = "Target label to list")]
    name: Option<String>,
    #[arg(long, help = "List all targets explicitly")]
    all: bool,
}

#[derive(Args, Debug, Clone)]
struct ProbeArgs {
    #[arg(value_name = "NAME", help = "Target label to inspect")]
    name: String,
}

#[derive(Args, Debug, Clone)]
struct InfoArgs {
    #[arg(value_name = "NAME", help = "Target label to query")]
    name: String,
}

fn main() {
    let cli = Cli::parse();
    let code = run(cli);
    std::process::exit(code);
}

fn run(cli: Cli) -> i32 {
    if cli.version {
        if cli.json {
            print_json(&serde_json::json!({ "version": VERSION }));
        } else {
            println!("archivist version {VERSION}");
        }
        return 0;
    }

    let config_path = cli.config_file.clone().unwrap_or_else(config_file);

    let Some(command) = cli.command.clone() else {
        if cli.config_file.is_some() {
            return handle_default_config(&config_path);
        }

        println!("archivist version {VERSION}");
        println!("use -h or --help for usage information.");
        return 0;
    };

    if matches!(
        command,
        Commands::Config(ConfigCommand {
            action: ConfigAction::Edit
        })
    ) {
        return handle_edit_config(&config_path);
    }

    log_info(
        cli.verbose,
        &format!("Loading config from {}", config_path.display()),
    );

    let config = match load_config(&config_path) {
        Ok(config) => config,
        Err(error) => {
            eprintln!("{error}");
            return 1;
        }
    };

    match command {
        Commands::List(args) => handle_list(&cli, &config, args),
        Commands::Add(args) => handle_add(&cli, &config_path, config, args),
        Commands::Remove(args) => handle_remove(&config_path, config, args),
        Commands::Sync(args) => handle_sync(&cli, &config, args),
        Commands::Probe(args) => handle_probe(&cli, &config, args),
        Commands::Info(args) => handle_info(&cli, &config, args),
        Commands::Config(args) => handle_config(&cli, &config_path, config, args),
    }
}

fn handle_default_config(config_path: &Path) -> i32 {
    if config_path.exists() {
        println!("Config already exists at '{}'.", config_path.display());
        return 0;
    }

    let config = Config::default();
    match save_config(config_path, &config) {
        Ok(()) => {
            println!("Created new default config at '{}'.", config_path.display());
            0
        }
        Err(error) => {
            eprintln!("{error}");
            1
        }
    }
}

fn handle_edit_config(config_path: &Path) -> i32 {
    if !config_path.exists() {
        let config = Config::default();
        if let Err(error) = save_config(config_path, &config) {
            eprintln!("{error}");
            return 1;
        }
        println!("Created new default config at '{}'.", config_path.display());
    }

    println!("Opening config '{}'.", config_path.display());
    match open_config_editor(config_path) {
        Ok(()) => 0,
        Err(error) => {
            eprintln!("{error}");
            1
        }
    }
}

fn open_config_editor(config_path: &Path) -> Result<(), String> {
    if let Some(editor) = env::var_os("VISUAL")
        .filter(|value| !value.is_empty())
        .or_else(|| env::var_os("EDITOR").filter(|value| !value.is_empty()))
    {
        return run_editor_command(&editor.to_string_lossy(), config_path);
    }

    run_system_editor(config_path)
}

fn run_editor_command(editor: &str, config_path: &Path) -> Result<(), String> {
    let status = ProcessCommand::new(editor)
        .arg(config_path)
        .status()
        .map_err(|error| format!("Failed to run editor '{editor}': {error}"))?;

    editor_status_result(editor, status)
}

#[cfg(target_os = "macos")]
fn run_system_editor(config_path: &Path) -> Result<(), String> {
    let status = ProcessCommand::new("open")
        .arg("-t")
        .arg(config_path)
        .status()
        .map_err(|error| format!("Failed to open system text editor: {error}"))?;

    editor_status_result("open -t", status)
}

#[cfg(all(unix, not(target_os = "macos")))]
fn run_system_editor(config_path: &Path) -> Result<(), String> {
    let status = ProcessCommand::new("xdg-open")
        .arg(config_path)
        .status()
        .map_err(|error| {
            format!(
                "Failed to open system editor. Set VISUAL or EDITOR, or install xdg-open: {error}"
            )
        })?;

    editor_status_result("xdg-open", status)
}

#[cfg(windows)]
fn run_system_editor(config_path: &Path) -> Result<(), String> {
    let status = ProcessCommand::new("cmd")
        .args(["/C", "start", "", &config_path.display().to_string()])
        .status()
        .map_err(|error| format!("Failed to open system editor: {error}"))?;

    editor_status_result("start", status)
}

fn editor_status_result(editor: &str, status: std::process::ExitStatus) -> Result<(), String> {
    if status.success() {
        Ok(())
    } else {
        Err(format!(
            "Editor command '{editor}' exited with status {}.",
            status.code().unwrap_or(1)
        ))
    }
}

fn handle_add(cli: &Cli, config_path: &Path, mut config: Config, args: AddArgs) -> i32 {
    let mut urls = resolve_urls(args.urls);
    let primary_url = urls.first().cloned().unwrap_or_default();

    let requested_source = match parse_source_arg(args.source_type.as_deref()) {
        Ok(source) => source,
        Err(error) => {
            eprintln!("{error}");
            return 2;
        }
    };
    let source_type = requested_source.unwrap_or_else(|| infer_source_type(&primary_url));

    let output_template = match args
        .output
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        Some(value) => Some(value.to_string()),
        None => prompt_output_template(&config, source_type),
    };

    yt_dlp::expand_playlist_urls(&mut urls, source_type, args.include_all, |base_url| {
        confirm_no_default(&format!(
            "Also add '{base_url}' to capture videos not in a playlist? [y/N]: "
        ))
    });
    let label = match resolve_label(cli, &primary_url, source_type, args.label.as_deref()) {
        Ok(label) if !label.is_empty() => label,
        Ok(_) => {
            eprintln!("Label cannot be empty.");
            return 1;
        }
        Err(error) => {
            eprintln!("{error}");
            return 1;
        }
    };

    let subdir = if args.subdir {
        true
    } else {
        confirm_no_default("Store target in subdirectory? [y/N]: ")
    };
    let source = requested_source
        .map(SourceType::name)
        .unwrap_or("auto")
        .to_string();
    let target = Target {
        urls,
        source,
        subdir,
        output_template,
    };

    config.targets.insert(label.clone(), target);

    match save_config(config_path, &config) {
        Ok(()) => {
            println!("Added mapping '{label}'.");
            0
        }
        Err(error) => {
            eprintln!("{error}");
            1
        }
    }
}

fn prompt_output_template(config: &Config, source_type: SourceType) -> Option<String> {
    let default = match source_type {
        SourceType::YouTube => &config.default_youtube_template,
        SourceType::Podcast => &config.default_podcast_template,
    };

    prompt_with_initial("Output template: ", default).and_then(|value| {
        let trimmed = value.trim();
        if trimmed.is_empty() || trimmed == default {
            None
        } else {
            Some(trimmed.to_string())
        }
    })
}

fn handle_remove(config_path: &Path, mut config: Config, args: RemoveArgs) -> i32 {
    let existing = config.targets.remove(&args.name);

    if let Err(error) = save_config(config_path, &config) {
        eprintln!("{error}");
        return 1;
    }

    if existing.is_some() {
        println!("Removed mapping '{}'.", args.name);
    } else {
        println!("No mapping found for '{}'. Config unchanged.", args.name);
    }

    if !args.delete_archive {
        return 0;
    }

    let archive_path = match existing
        .as_ref()
        .map(Target::source_type)
        .unwrap_or(SourceType::YouTube)
    {
        SourceType::YouTube => youtube_archive_file(&config, &args.name),
        SourceType::Podcast => podcast_archive_file(&config, &args.name),
    };

    match fs::remove_file(&archive_path) {
        Ok(()) => {
            println!("Removed archive file '{}'.", archive_path.display());
            0
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            println!("Archive file '{}' did not exist.", archive_path.display());
            1
        }
        Err(error) => {
            eprintln!(
                "Failed to remove archive file '{}': {error}",
                archive_path.display()
            );
            1
        }
    }
}

fn handle_list(cli: &Cli, config: &Config, args: ListArgs) -> i32 {
    if args.all && args.name.is_some() {
        eprintln!("Use either 'list --all' or 'list <name>', not both.");
        return 2;
    }

    let entries: Vec<(&String, &Target)> = match args.name.as_ref() {
        Some(label) => match config.targets.get_key_value(label) {
            Some(entry) => vec![entry],
            None => {
                eprintln!("No entry found for label '{label}'.");
                return 1;
            }
        },
        None => {
            let mut entries: Vec<_> = config.targets.iter().collect();
            entries.sort_by(|left, right| left.0.cmp(right.0));
            entries
        }
    };

    if cli.json {
        print_json(
            &entries
                .into_iter()
                .collect::<std::collections::BTreeMap<_, _>>(),
        );
    } else {
        print_list_defaults(config);
        if entries.is_empty() {
            println!("No archive mappings configured.");
        } else {
            for (name, target) in entries {
                print_target(name, target);
            }
        }
    }
    0
}

fn handle_probe(cli: &Cli, config: &Config, args: ProbeArgs) -> i32 {
    let Some(target) = config.targets.get(&args.name) else {
        eprintln!("No entry found for label '{}'.", args.name);
        return 1;
    };

    let source = target.source_type().name();
    if cli.json {
        print_json(
            &serde_json::json!({ "name": args.name, "source": source, "url": target.primary_url() }),
        );
    } else {
        println!("{source}");
    }
    0
}

fn handle_info(cli: &Cli, config: &Config, args: InfoArgs) -> i32 {
    let Some(target) = config.targets.get(&args.name) else {
        eprintln!("No entry found for label '{}'.", args.name);
        return 1;
    };

    let (executable, command_args) = match target.source_type() {
        SourceType::YouTube => ("yt-dlp", yt_dlp::info_args(target.primary_url())),
        SourceType::Podcast => ("deno", podcast_dl::info_args(target.primary_url())),
    };

    log_info(
        cli.verbose,
        &format!("Running: {}", format_command(executable, &command_args)),
    );

    match run_process(executable, &command_args) {
        Ok(result) => print_process_output(result),
        Err(error) => {
            eprintln!("Failed to run {executable}: {error}");
            1
        }
    }
}

fn handle_sync(cli: &Cli, config: &Config, args: SyncArgs) -> i32 {
    if args.all && args.name.is_some() {
        eprintln!("Use either 'sync --all' or 'sync <name>', not both.");
        return 2;
    }

    if let Err(error) = ensure_sync_directories(config) {
        eprintln!("{error}");
        return 1;
    }

    let entries: Vec<(String, Target)> = match args.name {
        Some(label) => match config.targets.get(&label) {
            Some(target) => vec![(label, target.clone())],
            None => {
                eprintln!("No entry found for label '{label}'.");
                return 1;
            }
        },
        None => {
            let mut entries: Vec<_> = config
                .targets
                .iter()
                .map(|(name, target)| (name.clone(), target.clone()))
                .collect();
            entries.sort_by(|left, right| left.0.cmp(&right.0));
            entries
        }
    };

    if entries.is_empty() {
        println!("No archive mappings configured.");
        return 0;
    }

    let mut final_code = 0;
    for (name, target) in entries {
        let (executable, command_args) = match target.source_type() {
            SourceType::YouTube => match yt_dlp::build_sync_args(config, &name, &target) {
                Ok(args) => ("yt-dlp", args),
                Err(error) => {
                    eprintln!("{error}");
                    final_code = 1;
                    continue;
                }
            },
            SourceType::Podcast => match podcast_dl::build_sync_args(config, &name, &target) {
                Ok(args) => ("deno", args),
                Err(error) => {
                    eprintln!("{error}");
                    final_code = 1;
                    continue;
                }
            },
        };

        let command_line = format_command(executable, &command_args);
        println!("Syncing '{name}'...");
        log_info(cli.verbose, &format!("Running: {command_line}"));
        let log_path = sync_log_file(config, &name, target.source_type());
        let result = run_process_with_log(executable, &command_args, &log_path, &command_line);

        match &result {
            Ok(result) => {
                log_info(cli.verbose, &format!("Wrote log to {}", log_path.display()));
                print_sync_result(&name, result);
                if result.exit_code != 0 {
                    final_code = result.exit_code;
                }
            }
            Err(error) => {
                eprintln!("Failed to run {executable}: {error}");
                final_code = 1;
            }
        }
    }

    final_code
}

fn handle_config(cli: &Cli, config_path: &Path, config: Config, args: ConfigCommand) -> i32 {
    match args.action {
        ConfigAction::Edit => unreachable!("config edit is handled before config loading"),
        ConfigAction::Show { property } => match parse_config_property(property.as_deref()) {
            Ok(property) => {
                show_config_property(cli.json, &config, property);
                0
            }
            Err(error) => {
                eprintln!("{error}");
                1
            }
        },
        ConfigAction::Set { property, value } => {
            let property = match parse_config_property(Some(&property)) {
                Ok(ConfigProperty::All) => {
                    eprintln!("The 'set' action requires a specific property.");
                    return 1;
                }
                Ok(property) => property,
                Err(error) => {
                    eprintln!("{error}");
                    return 1;
                }
            };
            let value = if value.is_empty() {
                None
            } else {
                Some(value.join(" "))
            };
            match set_config_property(config, property, value.as_deref()) {
                Ok(updated) => match save_config(config_path, &updated) {
                    Ok(()) => {
                        println!("Updated config.");
                        0
                    }
                    Err(error) => {
                        eprintln!("{error}");
                        1
                    }
                },
                Err(error) => {
                    eprintln!("{error}");
                    1
                }
            }
        }
    }
}

fn parse_source_arg(value: Option<&str>) -> Result<Option<SourceType>, String> {
    match value {
        None => Ok(None),
        Some(value) if value.trim().eq_ignore_ascii_case("auto") => Ok(None),
        Some(value) => SourceType::parse(value)
            .map(Some)
            .ok_or_else(|| "Unknown target type. Use 'auto', 'youtube', or 'podcast'.".to_string()),
    }
}

fn resolve_urls(urls: Vec<String>) -> Vec<String> {
    let urls = urls
        .into_iter()
        .map(|url| url.trim().to_string())
        .filter(|url| !url.is_empty())
        .collect::<Vec<_>>();

    if !urls.is_empty() {
        return urls;
    }

    let mut urls = vec![prompt_required("URL: ")];

    while confirm_no_default("Add another URL to this target? [y/N]: ") {
        urls.push(prompt_required("URL: "));
    }

    urls
}

fn resolve_label(
    cli: &Cli,
    url: &str,
    source_type: SourceType,
    label: Option<&str>,
) -> Result<String, String> {
    if let Some(label) = label.map(str::trim).filter(|label| !label.is_empty()) {
        return Ok(sanitize_label(label));
    }

    match source_type {
        SourceType::Podcast => {
            let args = podcast_dl::info_args(url);
            println!("No label supplied. Probing podcast-dl for feed info...");
            log_info(
                cli.verbose,
                &format!("Running: {}", format_command("deno", &args)),
            );
            match podcast_dl::probe_label(url) {
                Ok(title) => Ok(choose_label_from_suggestion(&title)),
                Err(error) => {
                    eprintln!("Could not probe podcast label automatically.");
                    if !error.trim().is_empty() {
                        eprintln!("{error}");
                    }
                    Ok(sanitize_label(&prompt_required("Label: ")))
                }
            }
        }
        SourceType::YouTube => {
            let args = yt_dlp::probe_args(url);
            println!("No label supplied. Probing yt-dlp for metadata...");
            log_info(
                cli.verbose,
                &format!("Running: {}", format_command("yt-dlp", &args)),
            );
            match yt_dlp::probe(url) {
                Ok(info) => Ok(choose_label_from_probe(&info)),
                Err(error) => {
                    eprintln!("Could not probe label automatically.");
                    if !error.trim().is_empty() {
                        eprintln!("{error}");
                    }
                    Ok(sanitize_label(&prompt_required("Label: ")))
                }
            }
        }
    }
}

fn choose_label_from_probe(probe: &ProbeInfo) -> String {
    if let Some(stable) = stable_suggested_label(probe) {
        return choose_label_from_suggestion(&stable);
    }

    match suggested_label(probe) {
        Some(suggestion) => choose_label_from_suggestion(&suggestion),
        None => sanitize_label(&prompt_required("Label: ")),
    }
}

fn choose_label_from_suggestion(suggestion: &str) -> String {
    let sanitized = sanitize_label(suggestion);
    match prompt_with_initial("Label: ", &sanitized) {
        Some(value) if !value.trim().is_empty() => sanitize_label(value.trim()),
        _ => sanitized,
    }
}

fn suggested_label(probe: &ProbeInfo) -> Option<String> {
    [
        normalize_handle(probe.channel_handle.as_deref()),
        normalize_handle(probe.uploader_id.as_deref()),
        probe.channel.as_deref().map(sanitize_label),
        probe.uploader.as_deref().map(sanitize_label),
    ]
    .into_iter()
    .flatten()
    .next()
}

fn stable_suggested_label(probe: &ProbeInfo) -> Option<String> {
    [
        normalize_handle(probe.channel_handle.as_deref()),
        normalize_handle(probe.uploader_id.as_deref()),
    ]
    .into_iter()
    .flatten()
    .next()
}

fn normalize_handle(value: Option<&str>) -> Option<String> {
    let trimmed = value?.trim();
    if trimmed.is_empty() || trimmed.starts_with("UC") || trimmed.contains(' ') {
        None
    } else {
        Some(sanitize_label(trimmed.strip_prefix('@').unwrap_or(trimmed)))
    }
}

fn ensure_sync_directories(config: &Config) -> Result<(), String> {
    fs::create_dir_all(&config.youtube_dir).map_err(|error| {
        format!(
            "Failed to create directories under '{}': {error}",
            config.youtube_dir
        )
    })?;
    fs::create_dir_all(&config.podcast_dir).map_err(|error| {
        format!(
            "Failed to create directories under '{}': {error}",
            config.podcast_dir
        )
    })?;
    Ok(())
}

fn print_sync_result(label: &str, result: &ProcessResult) {
    if result.exit_code == 0 {
        println!("Sync succeeded for '{label}'.");
    } else {
        eprintln!(
            "Warning: Sync for '{label}' returned with exit code {}.",
            result.exit_code
        );
    }

    if result.exit_code != 0 && !result.stderr.trim().is_empty() {
        eprintln!("{}", result.stderr);
    }
}

fn print_process_output(result: ProcessResult) -> i32 {
    if !result.stdout.is_empty() {
        print!("{}", result.stdout);
        if !result.stdout.ends_with('\n') {
            println!();
        }
    }

    if !result.stderr.is_empty() {
        eprint!("{}", result.stderr);
        if !result.stderr.ends_with('\n') {
            eprintln!();
        }
    }

    result.exit_code
}

fn print_list_defaults(config: &Config) {
    println!("Default templates");
    println!("  YouTube: {}", config.default_youtube_template);
    println!("  Podcast: {}", config.default_podcast_template);
    println!();
}

fn print_target(name: &str, target: &Target) {
    println!("{name}");
    println!("  inferred source: {}", target.source_type().name());
    println!("  Requested source: {}", target.source);
    match target.urls.as_slice() {
        [] => println!("  URLs: none"),
        [url] => println!("  URL: {url}"),
        urls => {
            for url in urls {
                println!("  URL: {url}");
            }
        }
    }
    if target.subdir {
        println!("  Subdir: {name}");
    }
    match &target.output_template {
        Some(template) => println!("  Output: {template}"),
        None => println!("  Output: default"),
    }
}
