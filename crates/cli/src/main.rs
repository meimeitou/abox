use abox_core::Config;
use std::{env, fs, process::ExitCode, thread};
const USAGE: &str = "abox <check|probe|run> --config PATH
check: validate only; probe: one TCP check; run: repeat checks (no tunnel)";
fn main() -> ExitCode {
    let args: Vec<_> = env::args().skip(1).collect();
    match args.as_slice() {
        [] => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        [flag] if flag == "--help" || flag == "-h" => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        [flag] if flag == "--version" => {
            println!("abox {}", env!("CARGO_PKG_VERSION"));
            return ExitCode::SUCCESS;
        }
        [cmd, flag, _]
            if flag == "--config" && matches!(cmd.as_str(), "check" | "probe" | "run") => {}
        _ => {
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    }
    let cfg = match fs::read_to_string(&args[2])
        .map_err(|e| e.to_string())
        .and_then(|s| Config::parse(&s))
    {
        Ok(cfg) => cfg,
        Err(e) => {
            eprintln!("configuration: {e}");
            return ExitCode::from(2);
        }
    };
    if args[0] == "check" {
        println!("configuration OK");
        return ExitCode::SUCCESS;
    }
    loop {
        let result = cfg.probe();
        match &result {
            Ok(()) => println!("TCP reachable"),
            Err(e) => eprintln!("TCP failed: {e}"),
        }
        if args[0] == "probe" {
            return if result.is_ok() {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            };
        }
        thread::sleep(cfg.interval());
    }
}
