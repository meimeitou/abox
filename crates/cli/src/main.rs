#[cfg(unix)]
mod client;
#[cfg(unix)]
mod config;
#[cfg(unix)]
mod daemon;
#[cfg(unix)]
mod executor;
#[cfg(unix)]
mod management;
#[cfg(unix)]
mod shares;
#[cfg(unix)]
mod terminal;
#[cfg(unix)]
mod transfers;

#[cfg(unix)]
fn main() -> anyhow::Result<()> {
    client::main()
}

#[cfg(not(unix))]
fn main() {
    eprintln!("Use the ABox desktop app on this platform");
    std::process::exit(1);
}
