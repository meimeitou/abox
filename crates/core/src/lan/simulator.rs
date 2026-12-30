//! AVD NAT may pass outgoing mDNS but drop all multicast back to the guest.
//! Only debug hosts advertise here, on loopback, and peer debug hosts can discover each other even when multicast is filtered.
//! No trust, relay addresses or file/clipboard data cross this socket.
use super::*;
use tokio::net::UdpSocket;

const PORTS: [u16; 4] = [45481, 45482, 45483, 45484];
const QUERY: &[u8] = b"abox-avd/1";

fn decode(buf: &[u8]) -> Option<EndpointAddr> {
    let text = std::str::from_utf8(buf).ok()?.strip_prefix("abox-avd/1 ")?;
    let (id, addr) = text.split_once(' ')?;
    let addr: SocketAddr = addr.parse().ok()?;
    private(addr.ip())?;
    if addr.port() == 0 {
        return None;
    }
    Some(EndpointAddr::new(id.parse().ok()?).with_ip_addr(addr))
}

#[cfg(not(target_os = "android"))]
pub(super) fn start(
    jobs: &mut JoinSet<()>,
    endpoint: &Endpoint,
    ips: &[Ipv4Addr],
    tx: mpsc::Sender<EndpointAddr>,
) {
    let Some(bound) = endpoint
        .bound_sockets()
        .into_iter()
        .find(SocketAddr::is_ipv4)
    else {
        return;
    };
    let Some(ip) = ips.iter().find(|ip| ip.is_private()) else {
        return;
    };
    let answer = format!("abox-avd/1 {} {ip}:{}", endpoint.id(), bound.port());
    let own = usize::from(cfg!(target_os = "ios"));
    // An isolated test build may coexist with the regular debug client.
    for port in PORTS.into_iter().skip(1 - own).step_by(2) {
        poll_host(jobs, Ipv4Addr::LOCALHOST, port, tx.clone());
    }
    jobs.spawn(async move {
        let socket = 'bind: loop {
            for port in PORTS.into_iter().skip(own).step_by(2) {
                match UdpSocket::bind((Ipv4Addr::LOCALHOST, port)).await {
                    Ok(socket) => break 'bind socket,
                    Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => continue,
                    Err(_) => return,
                }
            }
            tokio::time::sleep(Duration::from_secs(2)).await;
        };
        let mut buf = [0; 32];
        while let Ok((n, from)) = socket.recv_from(&mut buf).await {
            if from.ip().is_loopback() && &buf[..n] == QUERY {
                let _ = socket.send_to(answer.as_bytes(), from).await;
            }
        }
    });
}

#[cfg(target_os = "android")]
pub(super) fn start(
    jobs: &mut JoinSet<()>,
    _: &Endpoint,
    ips: &[Ipv4Addr],
    tx: mpsc::Sender<EndpointAddr>,
) {
    let mut prop = [0; libc::PROP_VALUE_MAX as usize];
    // SAFETY: the name is NUL terminated and prop has Android's maximum value size.
    let n = unsafe { libc::__system_property_get(c"ro.kernel.qemu".as_ptr(), prop.as_mut_ptr()) };
    if n != 1
        || prop[0] != b'1' as libc::c_char
        || !ips.iter().any(|v| v.octets()[..3] == [10, 0, 2])
    {
        return;
    }
    for port in PORTS {
        poll_host(jobs, Ipv4Addr::new(10, 0, 2, 2), port, tx.clone());
    }
}

fn poll_host(jobs: &mut JoinSet<()>, host: Ipv4Addr, port: u16, tx: mpsc::Sender<EndpointAddr>) {
    jobs.spawn(async move {
        let Ok(socket) = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).await else {
            return;
        };
        if socket.connect((host, port)).await.is_err() {
            return;
        }
        let mut tick = interval(Duration::from_secs(2));
        let mut seen: Option<(EndpointId, Instant)> = None;
        let mut buf = [0; 128];
        loop {
            tick.tick().await;
            if seen.is_some_and(|(_, last)| last.elapsed() > Duration::from_secs(7)) {
                let (id, _) = seen.take().unwrap();
                let _ = tx.send(EndpointAddr::new(id)).await;
            }
            if socket.send(QUERY).await.is_err() {
                continue;
            }
            let Ok(Ok(len)) = timeout(Duration::from_secs(1), socket.recv(&mut buf)).await else {
                continue;
            };
            let Some(addr) = decode(&buf[..len]) else {
                continue;
            };
            if let Some((id, _)) = seen
                && id != addr.id
            {
                let _ = tx.send(EndpointAddr::new(id)).await;
            }
            seen = Some((addr.id, Instant::now()));
            if tx.send(addr).await.is_err() {
                break;
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_nonzero_lan_endpoints() {
        let id = SecretKey::generate().public();
        let parse = |addr: &str| decode(format!("abox-avd/1 {id} {addr}").as_bytes());
        assert_eq!(parse("192.168.1.5:3210").unwrap().id, id);
        for invalid in [
            "8.8.8.8:53",
            "127.0.0.1:2000",
            "10.5.1.2:0",
            "10.0.0.2:123 other",
        ] {
            assert!(parse(invalid).is_none());
        }
        assert!(decode(b"abox-avd/1 not-an-id 10.0.0.1:5000").is_none());
    }
}
