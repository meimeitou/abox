//! ABox 1.7.0 integration example. Both peers must use the same trusted relay.
//! Caller supplies an operator-approved HTTPS URL and an already paired device.
use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayMode, RelayProtocolVersion, RelayUrl,
    endpoint::{Builder, presets},
};

pub fn private_builder(relay: &RelayUrl, relay_test: bool) -> Builder {
    let builder = Endpoint::builder(presets::Minimal)
        .relay_mode(RelayMode::custom([relay.clone()]))
        .min_relay_protocol_version(RelayProtocolVersion::V3);
    if relay_test {
        builder.clear_ip_transports()
    } else {
        builder
    }
}

pub fn paired_addr(
    id: EndpointId,
    relay: &RelayUrl,
    nearby: Option<&EndpointAddr>,
    relay_test: bool,
) -> EndpointAddr {
    let mut addr = EndpointAddr::new(id).with_relay_url(relay.clone());
    if !relay_test {
        if let Some(lan) = nearby.filter(|a| a.id == id) {
            for ip in lan.ip_addrs() {
                addr = addr.with_ip_addr(*ip);
            }
        }
    }
    addr
}
