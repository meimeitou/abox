//! Explicit addresses are hints for an authenticated endpoint, never identities.
use super::*;

#[derive(Default, Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Direction {
    #[default]
    Auto,
    Listen,
    Dial,
}

#[derive(Default, Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Route {
    pub direction: Direction,
    pub addresses: Vec<String>,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Edit {
    Port {
        port: u16,
    },
    Route {
        peer: EndpointId,
        route: Route,
    },
    Offer {
        token: String,
    },
    Join {
        peer: EndpointId,
        token: String,
        route: Route,
    },
}

fn valid_socket(addr: SocketAddr) -> bool {
    let ip = addr.ip().to_canonical();
    addr.port() != 0
        && !ip.is_unspecified()
        && !ip.is_multicast()
        && !matches!(ip, IpAddr::V4(v) if v.is_broadcast())
}

fn valid_address(s: &str) -> bool {
    if let Ok(addr) = s.parse::<SocketAddr>() {
        return valid_socket(addr);
    }
    let Some((host, port)) = s.rsplit_once(':') else {
        return false;
    };
    host.len() <= 253
        && host.split('.').all(|l| {
            !l.is_empty()
                && l.len() <= 63
                && !l.starts_with('-')
                && !l.ends_with('-')
                && l.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
        && host
            .rsplit('.')
            .next()
            .is_some_and(|l| l.bytes().any(|c| c.is_ascii_alphabetic()))
        && port.bytes().all(|c| c.is_ascii_digit())
        && port.parse::<u16>().is_ok_and(|p| p > 0)
}

impl Route {
    pub fn check(&self) -> Result<()> {
        ensure!(
            self.addresses.len() <= 8 && self.addresses.iter().all(|s| valid_address(s)),
            "无效直连地址"
        );
        ensure!(
            self.direction != Direction::Dial || !self.addresses.is_empty(),
            "请填写对方地址"
        );
        Ok(())
    }

    pub(super) fn can_dial(&self, discovered: bool, internet: bool, relay_only: bool) -> bool {
        match self.direction {
            Direction::Listen => false,
            Direction::Auto => discovered || internet || !self.addresses.is_empty(),
            Direction::Dial => !relay_only && !self.addresses.is_empty(),
        }
    }

    // Resolve on each reconnect. A slow DNS response must not suppress other
    // addresses. Iroh probes the combined candidates on one authenticated dial.
    pub(super) async fn resolve(self, mut base: EndpointAddr) -> Result<EndpointAddr> {
        let mut dns = JoinSet::new();
        for s in self.addresses {
            if let Ok(addr) = s.parse::<SocketAddr>() {
                if valid_socket(addr) {
                    base = base.with_ip_addr(addr);
                }
            } else if valid_address(&s) {
                dns.spawn(async move {
                    let mut found = Vec::new();
                    if let Ok(addrs) = tokio::net::lookup_host(s).await {
                        found.extend(addrs.filter(|a| valid_socket(*a)).take(4));
                    }
                    found
                });
            }
        }
        let wait = if base.addrs.is_empty() { 2000 } else { 350 };
        let _ = timeout(Duration::from_millis(wait), async {
            while let Some(result) = dns.join_next().await {
                if let Ok(addrs) = result {
                    for addr in addrs {
                        base.addrs.insert(iroh::TransportAddr::Ip(addr));
                    }
                }
            }
        })
        .await;
        ensure!(!base.addrs.is_empty(), "没有可用直连地址");
        Ok(base)
    }
}

impl Lan {
    pub fn direct(&self, json: &str) -> Result<()> {
        ensure!(json.len() <= 4096);
        let edit: Edit = serde_json::from_str(json)?;
        let parse = |s: String| -> Result<Ticket> {
            data_encoding::HEXLOWER
                .decode(s.as_bytes())?
                .try_into()
                .map_err(|_| anyhow::anyhow!("无效邀请"))
        };
        let cmd = match edit {
            Edit::Port { port } => Command::Port(port),
            Edit::Route { peer, route } => {
                route.check()?;
                ensure!(
                    self.state
                        .borrow()
                        .devices
                        .iter()
                        .any(|p| p.trusted && p.id == peer.to_string())
                );
                Command::Route(peer, route)
            }
            Edit::Offer { token } => {
                Command::Ticket(None, Some(parse(token)?), Some(Route::default()))
            }
            Edit::Join { peer, token, route } => {
                route.check()?;
                ensure!(!route.addresses.is_empty() && route.direction != Direction::Listen);
                Command::Ticket(Some(peer), Some(parse(token)?), Some(route))
            }
        };
        self.commands.try_send(cmd)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn direction_and_address_limits() {
        for s in [
            "[::1]:5001",
            "10.0.2.2:17890",
            "mac.local:55",
            "localhost:65535",
        ] {
            assert!(valid_address(s), "{s}");
        }
        for s in [
            "[::]:1",
            "::1:95",
            "0.0.0.0:4",
            "224.1.1.1:3",
            "host:0",
            "http://host:80",
            "999.0.1.5:1",
            "a:65536",
            "mac.local",
            "bad@name:1",
        ] {
            assert!(!valid_address(s), "{s}");
        }
        let mut r = Route::default();
        assert!(!r.can_dial(false, false, false));
        r.direction = Direction::Listen;
        assert!(!r.can_dial(true, true, false));
        r.direction = Direction::Dial;
        assert!(r.check().is_err());
        r.addresses = vec!["localhost:55".to_string(); 9];
        assert!(r.check().is_err());
        assert!(!r.can_dial(true, true, true));
    }

    #[track_caller]
    fn wait(mut f: impl FnMut() -> bool) {
        for _ in 0..260 {
            if f() {
                return;
            }
            std::thread::sleep(Duration::from_millis(60));
        }
        panic!("direct connection timed out");
    }

    // This peer never advertises an address and cannot be dialed. The local
    // endpoint has the lower key, so it would normally win a simultaneous dial.
    #[test]
    fn authenticated_inbound_survives_a_stalled_preferred_dial() -> Result<()> {
        let root =
            std::env::temp_dir().join(format!("abox-race-{}", SecretKey::generate().public()));
        let mut local = Identity::load(&root)?;
        let mut remote = Identity::load(&root.join("remote"))?;
        let id = |v: &Identity| SecretKey::from_bytes(&v.secret).public();
        if id(&remote) < id(&local) {
            std::mem::swap(&mut remote.secret, &mut local.secret);
        }
        let remote_id = id(&remote);
        let port = std::net::UdpSocket::bind("0.0.0.0:0")?.local_addr()?.port();
        local.listen_port = port;
        local.trusted.insert(remote_id);
        local.routes.insert(
            remote_id.to_string(),
            Route {
                direction: Direction::Auto,
                addresses: vec!["127.0.0.1:1".to_owned()],
            },
        );
        local.save(&root)?;
        let a = Lan::start(root.clone())?;
        let peer = || {
            a.snapshot()
                .devices
                .into_iter()
                .find(|p| p.id == remote_id.to_string())
        };
        wait(|| peer().is_some_and(|p| p.initiated && !p.connected));
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(async {
                let b = bind_endpoint(&Mode::Local, &remote, 0).await?;
                let addr = EndpointAddr::new(id(&local))
                    .with_ip_addr(SocketAddr::from(([127, 0, 0, 1], port)));
                let c = timeout(Duration::from_secs(3), b.connect(addr, ALPN)).await??;
                for _ in 0..2 {
                    let (mut tx, mut rx) = c.open_bi().await?;
                    tx.write_all(b"ping").await?;
                    tx.finish()?;
                    assert_eq!(
                        timeout(Duration::from_secs(4), rx.read_to_end(4)).await??,
                        b"pong"
                    );
                }
                wait(|| peer().is_some_and(|p| p.connected && !p.initiated));
                b.close().await;
                Ok::<_, anyhow::Error>(())
            })?;
        drop(a);
        drop(lock_runtime(&root, Duration::from_secs(5))?);
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[test]
    fn direct_ticket_one_way_restart_and_forget() -> Result<()> {
        let root =
            std::env::temp_dir().join(format!("abox-direct-{}", SecretKey::generate().public()));
        let a = root.join("a");
        let b = root.join("b");
        let port = std::net::UdpSocket::bind("0.0.0.0:0")?.local_addr()?.port();
        let mut host = Identity::load(&a)?;
        host.listen_port = port;
        host.save(&a)?;
        let server = Lan::start(a.clone())?;
        let client = Lan::start(b.clone())?;
        wait(|| !server.snapshot().id.is_empty() && !client.snapshot().id.is_empty());
        let aid = server.snapshot().id;
        let bid = client.snapshot().id;
        let token = "80".repeat(32);
        let route =
            json!({"direction":"dial","addresses":["127.0.0.1:1",format!("localhost:{port}")]});
        server.direct(&json!({"op":"offer","token":token}).to_string())?;
        client.direct(&json!({"op":"join","peer":aid,"token":token,"route":route}).to_string())?;
        wait(|| {
            client.snapshot().pairing_peer == Some(aid.clone())
                && server.snapshot().pairing_peer == Some(bid.clone())
        });
        assert!(!client.snapshot().devices.iter().any(|p| p.trusted));
        assert!(Identity::load(&b)?.routes.is_empty());
        server.trust(&bid, true)?;
        wait(|| {
            server
                .snapshot()
                .devices
                .iter()
                .any(|p| p.id == bid && p.trusted)
        });
        server.direct(
            &json!({"op":"route","peer":bid,"route":{"direction":"listen","addresses":[]}})
                .to_string(),
        )?;
        client.trust(&aid, true)?;
        let active = |node: &Lan, id: &str, dial: bool| {
            node.snapshot().devices.into_iter().find(|d| {
                d.id == id
                    && d.connected
                    && d.initiated == dial
                    && d.path.as_deref() != Some("relay")
            })
        };
        wait(|| active(&server, &bid, false).is_some() && active(&client, &aid, true).is_some());
        let first = active(&client, &aid, true).unwrap().session;
        drop(server);
        wait(|| active(&client, &aid, true).is_none());
        let server = Lan::start(a.clone())?;
        wait(|| active(&server, &bid, false).is_some() && active(&client, &aid, true).is_some());
        assert_ne!(first, active(&client, &aid, true).unwrap().session);
        assert_eq!(Identity::load(&b)?.routes[&aid].addresses.len(), 2);
        client.trust(&aid, false)?;
        wait(|| {
            !client
                .snapshot()
                .devices
                .iter()
                .any(|d| d.id == aid && d.trusted)
        });
        assert!(Identity::load(&b)?.routes.is_empty());
        drop((server, client));
        let _a = lock_runtime(&a, Duration::from_secs(4))?;
        let _b = lock_runtime(&b, Duration::from_secs(4))?;
        drop((_a, _b));
        fs::remove_dir_all(root)?;
        Ok(())
    }
}
