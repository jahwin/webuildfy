use std::env;
use std::path::PathBuf;
use webuildfy_db::{bootstrap, default_database_path};

fn main() {
    if let Err(error) = run() {
        eprintln!("webuildfy-db: {error}");
        std::process::exit(1);
    }
}

fn run() -> webuildfy_db::Result<()> {
    let mut args = env::args().skip(1);
    let command = args.next().unwrap_or_else(|| "migrate".to_string());

    match command.as_str() {
        "migrate" => {
            let path = database_path_from_args(args)?;
            let resolved = bootstrap(&path)?;
            println!("Database ready at {}", resolved.display());
        }
        "path" => {
            println!("{}", default_database_path().display());
        }
        "help" | "-h" | "--help" => print_help(),
        other => {
            eprintln!("Unknown command: {other}");
            print_help();
            std::process::exit(2);
        }
    }

    Ok(())
}

fn database_path_from_args(
    mut args: impl Iterator<Item = String>,
) -> webuildfy_db::Result<PathBuf> {
    if let Some(flag) = args.next() {
        if flag == "--path" {
            if let Some(path) = args.next() {
                return Ok(PathBuf::from(path));
            }
            eprintln!("Missing value for --path");
            std::process::exit(2);
        }
        eprintln!("Unexpected argument: {flag}");
        std::process::exit(2);
    }
    Ok(default_database_path())
}

fn print_help() {
    eprintln!(
        "\
Webuildfy database utility

Usage:
  webuildfy-db migrate [--path <file>]
  webuildfy-db path
  webuildfy-db help

Default database path:
  {}",
        default_database_path().display()
    );
}
