use serde::Deserialize;
use std::{
    io,
    net::{SocketAddr, TcpStream},
    time::Duration,
};

pub const ABI_VERSION: u32 = 4;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Config {
    endpoint: SocketAddr,
    interval_secs: u32,
}

impl Config {
    pub fn parse(input: &str) -> Result<Self, String> {
        let cfg: Self = toml::from_str(input).map_err(|e| e.to_string())?;
        if cfg.endpoint.port() == 0 || cfg.endpoint.ip().is_unspecified() {
            return Err("endpoint must specify a destination IP and nonzero port".into());
        }
        if !(1..=86400).contains(&cfg.interval_secs) {
            return Err("interval_secs must be 1..=86400".into());
        }
        Ok(cfg)
    }
    pub fn interval(&self) -> Duration {
        Duration::from_secs(self.interval_secs.into())
    }
    pub fn probe(&self) -> io::Result<()> {
        TcpStream::connect_timeout(&self.endpoint, Duration::from_secs(3)).map(drop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const EXAMPLE: &str = include_str!("../../../config/client.example.toml");
    #[test]
    fn sample() {
        assert_eq!(
            Config::parse(EXAMPLE).unwrap().interval(),
            Duration::from_secs(30)
        );
    }
    #[test]
    fn invalid_config() {
        for s in [
            EXAMPLE.replace("8080", "0"),
            EXAMPLE.replace("30", "0"),
            format!("{EXAMPLE}typo = true"),
        ] {
            assert!(Config::parse(&s).is_err());
        }
    }
    #[test]
    fn loopback() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let cfg = Config {
            endpoint: listener.local_addr().unwrap(),
            interval_secs: 1,
        };
        cfg.probe().unwrap();
    }
}

#[cfg(feature = "lan")]
pub mod lan;

/// Verify a completed local copy against the manifest independently of transport.
#[cfg(feature = "lan")]
pub fn file_sha256(path: &std::path::Path) -> std::io::Result<String> {
    use sha2::{Digest, Sha256};
    use std::io::Read;
    let mut file = std::fs::File::open(path)?;
    let mut hash = Sha256::new();
    let mut buf = vec![0; 512 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            return Ok(data_encoding::HEXLOWER.encode(&hash.finalize()));
        }
        hash.update(&buf[..n]);
    }
}
