//! Two-device diagnostic. Exchange the two "offer" lines over a trusted channel.
//! QAD obtains the mapped addresses. Only IP candidates are passed to connect.
#[tokio::main]
async fn main() -> anyhow::Result<()> {
    use iroh::{Endpoint, EndpointAddr, Watcher, endpoint::presets};
    use std::{io::BufRead, time::Duration};
    use tokio::time::{sleep, timeout};
    let alpn = b"abox/direct-probe/1";
    let local = std::env::args().nth(1).as_deref() == Some("--loopback");
    let builder = if local {
        Endpoint::builder(presets::Minimal).relay_mode(iroh::RelayMode::Disabled)
    } else {
        Endpoint::builder(presets::N0)
    };
    let (builder, bind_ip) = abox_core::lan::probe_bind(builder, !local)?;
    let ep = builder
        .clear_address_lookup()
        .alpns(vec![alpn.to_vec()])
        .bind()
        .await?;
    abox_core::lan::check_probe_bind(&ep, bind_ip)?;
    let ip = if local {
        let addr = ep
            .bound_sockets()
            .into_iter()
            .find(|a| a.is_ipv4())
            .ok_or_else(|| anyhow::anyhow!("no IPv4 socket"))?;
        std::net::SocketAddrV4::new(std::net::Ipv4Addr::LOCALHOST, addr.port())
    } else {
        let mut report = ep.net_report();
        let _ = timeout(Duration::from_secs(12), report.initialized()).await;
        sleep(Duration::from_secs(3)).await;
        let Some(r) = report.get() else {
            println!("no-report");
            return Ok(());
        };
        println!(
            "udp4={} udp6={} varies4={:?} public6={}",
            r.udp_v4,
            r.udp_v6,
            r.mapping_varies_by_dest_ipv4,
            r.global_v6.is_some()
        );
        let Some(ip) = r.global_v4 else {
            println!("no-ipv4");
            return Ok(());
        };
        ip
    };
    println!("offer {} {}", ep.id(), ip);
    let line = std::io::stdin()
        .lock()
        .lines()
        .next()
        .unwrap_or(Ok(String::new()))?;
    let mut parts = line.split_whitespace();
    anyhow::ensure!(parts.next() == Some("offer"));
    let peer = EndpointAddr::new(
        parts
            .next()
            .ok_or_else(|| anyhow::anyhow!("missing offer field"))?
            .parse()?,
    )
    .with_ip_addr(
        parts
            .next()
            .ok_or_else(|| anyhow::anyhow!("missing offer field"))?
            .parse()?,
    );
    let id = peer.id;
    let dial = async {
        let c = ep.connect(peer, alpn).await?;
        anyhow::ensure!(c.paths().iter().any(|p| p.is_selected() && !p.is_relay()));
        let (mut tx, mut rx) = c.open_bi().await?;
        tx.write_all(b"direct probe").await?;
        tx.finish()?;
        anyhow::ensure!(rx.read_to_end(64).await? == b"direct probe");
        println!("direct echo confirmed");
        Ok::<_, anyhow::Error>(())
    };
    let listen = async {
        while let Some(incoming) = ep.accept().await {
            let c = incoming.await?;
            if c.remote_id() != id {
                continue;
            }
            let (mut tx, mut rx) = c.accept_bi().await?;
            let data = rx.read_to_end(64).await?;
            tx.write_all(&data).await?;
            tx.finish()?;
            tx.stopped().await?;
            break;
        }
        Ok::<_, anyhow::Error>(())
    };
    let result = timeout(Duration::from_secs(20), async {
        tokio::join!(dial, listen)
    })
    .await;
    ep.close().await;
    let (sent, received) = result?;
    sent?;
    received?;
    Ok(())
}
