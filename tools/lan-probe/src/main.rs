use std::time::Duration;

use anyhow::{Context, Result, ensure};
use futures_util::StreamExt;
use iroh::{Endpoint, EndpointAddr, RelayMode, endpoint::presets};
use iroh_mdns_address_lookup::{DiscoveryEvent, MdnsAddressLookup};
use tokio::time::timeout;

const ALPN: &[u8] = b"abox/lan-probe/1";

#[tokio::main]
async fn main() -> Result<()> {
    let endpoint = Endpoint::builder(presets::Minimal)
        .relay_mode(RelayMode::Disabled)
        .alpns(vec![ALPN.to_vec()])
        .bind()
        .await?;
    println!("local={} relay=disabled", endpoint.id());
    if let Some(addr) = endpoint.bound_sockets().iter().find(|s| s.is_ipv4()) {
        println!("udp={}", addr.port());
    }
    let result = timeout(Duration::from_secs(45), probe(&endpoint)).await;
    endpoint.close().await;
    result.context("probe timed out after 45s")?
}

async fn probe(endpoint: &Endpoint) -> Result<()> {
    let mdns = MdnsAddressLookup::builder()
        .service_name("abox-probe")
        .build(endpoint.id())?;
    let mut events = mdns.subscribe().await;
    endpoint.address_lookup()?.add(mdns);

    let args: Vec<_> = std::env::args().skip(1).collect();
    let (peer, dial) = match args.as_slice() {
        [flag, id, addr] if flag == "--connect" => {
            let peer = EndpointAddr::new(id.parse()?).with_ip_addr(addr.parse()?);
            println!("explicit={}", peer.id);
            (peer, true)
        }
        [] | [_] => {
            ensure!(
                args.is_empty() || args[0] == "--accept",
                "expected --accept or --connect ID IP:PORT"
            );
            let peer = loop {
                if let DiscoveryEvent::Discovered { endpoint_info, .. } =
                    events.next().await.context("discovery stopped")?
                {
                    let id = endpoint_info.endpoint_id;
                    if id != endpoint.id() && endpoint_info.data.ip_addrs().next().is_some() {
                        break id;
                    }
                }
            };
            println!("discovered={peer}");

            // Both peers discover independently. Use a stable tie-break to avoid duplicate dials.
            let dial = args.is_empty() && endpoint.id() < peer;
            (EndpointAddr::new(peer), dial)
        }
        _ => anyhow::bail!("expected --accept or --connect ID IP:PORT"),
    };
    let expected = peer.id;
    let conn = if dial {
        endpoint.connect(peer, ALPN).await?
    } else {
        endpoint.accept().await.context("endpoint closed")?.await?
    };
    ensure!(conn.remote_id() == expected, "unexpected peer");
    let paths = conn.paths();
    let path = paths
        .iter()
        .find(|p| p.is_selected())
        .context("no selected path")?;
    ensure!(path.is_ip(), "expected a direct IP path");
    println!("direct={:?}", path.remote_addr());

    if dial {
        let (mut tx, mut rx) = conn.open_bi().await?;
        tx.write_all(b"ping").await?;
        tx.finish()?;
        ensure!(rx.read_to_end(4).await? == b"pong", "invalid response");
        println!("PASS sent ping, received pong");
    } else {
        let (mut tx, mut rx) = conn.accept_bi().await?;
        ensure!(rx.read_to_end(4).await? == b"ping", "invalid request");
        tx.write_all(b"pong").await?;
        tx.finish()?;
        tx.stopped().await?;
        println!("PASS received ping, sent pong");
    }
    Ok(())
}
