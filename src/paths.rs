use crate::types::{Config, SourceType};
use std::env;
use std::path::{Path, PathBuf};

const APP_NAME: &str = "archivist";

pub fn config_directory() -> PathBuf {
    match env::var_os("ARCHIVIST_CONFIG_DIR") {
        Some(value) if !value.is_empty() => PathBuf::from(value),
        _ => user_home_directory().join(".config").join(APP_NAME),
    }
}

pub fn config_file() -> PathBuf {
    config_directory().join("config.toml")
}

pub fn youtube_archive_file(config: &Config, label: &str) -> PathBuf {
    Path::new(&config.youtube_dir)
        .join(label)
        .join(".download-archive.txt")
}

pub fn podcast_archive_file(config: &Config, label: &str) -> PathBuf {
    Path::new(&config.podcast_dir)
        .join(label)
        .join("archive.json")
}

pub fn sync_log_file(config: &Config, label: &str, source_type: SourceType) -> PathBuf {
    let archive_file = match source_type {
        SourceType::YouTube => youtube_archive_file(config, label),
        SourceType::Podcast => podcast_archive_file(config, label),
    };

    archive_file.with_file_name("sync.log")
}

fn user_home_directory() -> PathBuf {
    env::home_dir()
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn youtube_sync_log_sits_alongside_archive() {
        let config = Config {
            youtube_dir: "/tmp/youtube".to_string(),
            ..Config::default()
        };

        assert_eq!(
            sync_log_file(&config, "example", SourceType::YouTube),
            Path::new("/tmp/youtube").join("example").join("sync.log")
        );
    }

    #[test]
    fn podcast_sync_log_sits_alongside_archive() {
        let config = Config {
            podcast_dir: "/tmp/podcasts".to_string(),
            ..Config::default()
        };

        assert_eq!(
            sync_log_file(&config, "example", SourceType::Podcast),
            Path::new("/tmp/podcasts").join("example").join("sync.log")
        );
    }
}
