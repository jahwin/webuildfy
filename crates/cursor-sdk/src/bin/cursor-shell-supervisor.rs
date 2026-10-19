fn main() {
    let Some(directory) = std::env::args_os().nth(1) else {
        std::process::exit(2)
    };
    #[cfg(unix)]
    if let Err(error) = cursor_sdk::local::serve_shell_supervisor(std::path::Path::new(&directory))
    {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
