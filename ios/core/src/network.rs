//! Network settings (the Android app's Settings > Network and its `data/net/Http.kt`):
//! IPv4 only and a proxy, set by the app with `st_set_network` and used by every HTTP
//! call of the core. A change applies to the next request: the agents are built again.

use anyhow::{Result, anyhow};
use serde::Deserialize;
use std::time::Duration;
use ureq::config::IpFamily;
use ureq::{Proxy, ProxyProtocol};

/// The settings as the app sends them (Android's keys): `proxy_type` is "none", "http"
/// or "socks"; a blank host or a port outside 1-65535 means no proxy, as on Android.
#[derive(Deserialize, Debug, Default)]
#[serde(default)]
struct Settings {
    ipv4_only: bool,
    proxy_type: String,
    proxy_host: String,
    proxy_port: i64,
}

/// Where the core's requests go.
#[derive(Debug, Clone, PartialEq)]
pub enum Route {
    Direct,
    Proxy(Proxy),
    /// a proxy that can't be used (a host that isn't one): requests fail rather than
    /// going around it
    Invalid(String),
}

#[derive(Debug, Clone, PartialEq)]
pub struct Network {
    pub ipv4_only: bool,
    pub route: Route,
}

impl Network {
    const DEFAULT: Network = Network { ipv4_only: false, route: Route::Direct };
}

/// The app's JSON, e.g. `{"ipv4_only": true, "proxy_type": "socks", "proxy_host":
/// "127.0.0.1", "proxy_port": 1080}`; missing fields keep their defaults.
pub fn parse(json: &str) -> Result<Network> {
    let s: Settings = serde_json::from_str(json).map_err(|e| anyhow!("network settings: {e}"))?;
    let host = s.proxy_host.trim();
    let protocol = match s.proxy_type.as_str() {
        "http" => Some(ProxyProtocol::Http),
        "socks" => Some(ProxyProtocol::Socks5),
        _ => None,
    };
    let route = match protocol {
        Some(p) if !host.is_empty() && (1..=65535).contains(&s.proxy_port) => {
            // SOCKS5 with the proxy resolving the name, as Android's unresolved address
            Proxy::builder(p).host(host).port(s.proxy_port as u16).resolve_target(false).build().map_or_else(
                |e| Route::Invalid(format!("Proxy {host}:{}: {e}", s.proxy_port)),
                Route::Proxy,
            )
        }
        _ => Route::Direct,
    };
    Ok(Network { ipv4_only: s.ipv4_only, route })
}

/// The settings in effect and an agent per IP family (any, IPv4, IPv6), built when first
/// used and dropped when the settings change.
struct State {
    network: Network,
    agents: [Option<ureq::Agent>; 3],
}

static STATE: parking_lot::RwLock<State> = parking_lot::const_rwlock(State { network: Network::DEFAULT, agents: [None, None, None] });

pub fn set(network: Network) {
    let mut s = STATE.write();
    if s.network != network {
        s.network = network;
        s.agents = Default::default();
    }
}

pub fn ipv4_only() -> bool {
    STATE.read().network.ipv4_only
}

/// The agent for `family` (0 any, 1 IPv4 only, 2 IPv6 only); IPv4 whatever `family`
/// is with IPv4 only on.
pub fn agent(family: u8) -> Result<ureq::Agent> {
    let read = STATE.read();
    let i = if read.network.ipv4_only { 1 } else { family.min(2) as usize };
    if let Route::Invalid(e) = &read.network.route {
        return Err(anyhow!("{e}"));
    }
    if let Some(a) = &read.agents[i] {
        return Ok(a.clone());
    }
    drop(read);
    let mut s = STATE.write();
    let State { network, agents } = &mut *s;
    Ok(agents[i].get_or_insert_with(|| build(network, i)).clone())
}

fn build(network: &Network, i: usize) -> ureq::Agent {
    ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_secs(20)))
        .http_status_as_error(false)
        .user_agent(crate::BROWSER_UA)
        .ip_family([IpFamily::Any, IpFamily::Ipv4Only, IpFamily::Ipv6Only][i])
        // not the environment's proxy (ureq's default): only the one set here
        .proxy(match &network.route {
            Route::Proxy(p) => Some(p.clone()),
            _ => None,
        })
        .build()
        .into()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn proxy(n: &Network) -> &Proxy {
        match &n.route {
            Route::Proxy(p) => p,
            r => panic!("not a proxy: {r:?}"),
        }
    }

    #[test]
    fn defaults_to_direct_on_any_family() {
        let n = parse("{}").unwrap();
        assert_eq!(n, Network::DEFAULT);
        let n = parse(r#"{"ipv4_only": true, "proxy_type": "none", "proxy_host": "10.0.0.1", "proxy_port": 8080}"#).unwrap();
        assert!(n.ipv4_only);
        assert_eq!(n.route, Route::Direct);
    }

    #[test]
    fn reads_an_http_proxy() {
        let n = parse(r#"{"proxy_type": "http", "proxy_host": " 127.0.0.1 ", "proxy_port": 8080}"#).unwrap();
        let p = proxy(&n);
        assert_eq!((p.protocol(), p.host(), p.port()), (ProxyProtocol::Http, "127.0.0.1", 8080));
        assert!(!n.ipv4_only);
    }

    #[test]
    fn reads_a_socks5_proxy_that_resolves_names() {
        let n = parse(r#"{"proxy_type": "socks", "proxy_host": "proxy.example.com", "proxy_port": 1080}"#).unwrap();
        let p = proxy(&n);
        assert_eq!((p.protocol(), p.host(), p.port()), (ProxyProtocol::Socks5, "proxy.example.com", 1080));
        assert!(!p.resolve_target());
    }

    #[test]
    fn no_proxy_without_a_host_or_a_port() {
        for json in [
            r#"{"proxy_type": "http", "proxy_host": "", "proxy_port": 8080}"#,
            r#"{"proxy_type": "http", "proxy_host": "   ", "proxy_port": 8080}"#,
            r#"{"proxy_type": "socks", "proxy_host": "127.0.0.1", "proxy_port": 0}"#,
            r#"{"proxy_type": "socks", "proxy_host": "127.0.0.1", "proxy_port": 70000}"#,
            r#"{"proxy_type": "ftp", "proxy_host": "127.0.0.1", "proxy_port": 21}"#,
        ] {
            assert_eq!(parse(json).unwrap().route, Route::Direct, "{json}");
        }
    }

    #[test]
    fn a_host_that_is_not_one_fails_closed() {
        let n = parse(r#"{"proxy_type": "http", "proxy_host": "a b/c", "proxy_port": 8080}"#).unwrap();
        assert!(matches!(n.route, Route::Invalid(_)), "{:?}", n.route);
    }

    #[test]
    fn rejects_json_that_is_not_settings() {
        assert!(parse("not json").is_err());
        assert!(parse(r#"{"ipv4_only": "yes"}"#).is_err());
    }
}
