use hbb_common::{
    log,
    tokio::{
        self,
        io::{AsyncReadExt, AsyncWriteExt},
        net::{TcpStream, UdpSocket},
        sync::oneshot,
        task::JoinHandle,
        time::{sleep, timeout, Instant},
    },
};
use std::{
    net::{Ipv4Addr, SocketAddrV4},
    time::Duration,
};

const NAT_PMP_PORT: u16 = 5351;
const NAT_PMP_WAITS_MS: [u64; 3] = [150, 300, 600];
const SSDP_GROUP: SocketAddrV4 = SocketAddrV4::new(Ipv4Addr::new(239, 255, 255, 250), 1900);
const SSDP_WAIT: Duration = Duration::from_millis(1200);
const SSDP_SENDS_MS: [u64; 2] = [0, 400];
const SSDP_TARGETS: [&str; 2] = [
    "urn:schemas-upnp-org:device:InternetGatewayDevice:1",
    "urn:schemas-upnp-org:device:InternetGatewayDevice:2",
];
const HTTP_WAIT: Duration = Duration::from_secs(3);
const MAX_HTTP_REPLY: usize = 256 * 1024;
const OPEN_WAIT: Duration = Duration::from_secs(2);
const LEASE_SECS: u32 = 600;
const RENEW_EVERY: Duration = Duration::from_secs(240);
const PORT_IN_USE: u32 = 718;

#[derive(Clone, Debug, PartialEq)]
struct Control {
    addr: SocketAddrV4,
    path: String,
    service: String,
}

#[derive(Clone, Debug)]
enum Router {
    NatPmp { gateway: Ipv4Addr },
    Upnp { control: Control, client: Ipv4Addr, label: String },
}

pub struct Lease {
    pub external: SocketAddrV4,
    router: Router,
    internal_port: u16,
    keeper: JoinHandle<()>,
}

impl Lease {
    pub fn kind(&self) -> &'static str {
        match self.router {
            Router::NatPmp { .. } => "nat-pmp",
            Router::Upnp { .. } => "upnp",
        }
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        self.keeper.abort();
        let (router, internal, external) = (self.router.clone(), self.internal_port, self.external.port());
        std::thread::spawn(move || {
            if let Ok(runtime) = tokio::runtime::Builder::new_current_thread().enable_all().build() {
                runtime.block_on(close(&router, internal, external));
            }
        });
    }
}

pub async fn open(local_ip: Ipv4Addr, port: u16, label: String) -> Option<Lease> {
    if !local_ip.is_private() || port == 0 {
        return None;
    }
    let (found, wait) = oneshot::channel();
    tokio::spawn(async move {
        found.send(find(local_ip, port, label).await).ok();
    });
    timeout(OPEN_WAIT, wait).await.ok()?.ok()?
}

async fn find(local_ip: Ipv4Addr, port: u16, label: String) -> Option<Lease> {
    let discovery = tokio::spawn(discover(local_ip));
    let mut mapped = None;
    if let Some(gateway) = nat_pmp_gateway(local_ip).await {
        let router = Router::NatPmp { gateway };
        mapped = map(&router, port, port).await.map(|external| (router, external));
    }
    let (router, external) = match mapped {
        Some(mapped) => {
            discovery.abort();
            mapped
        }
        None => {
            let router = Router::Upnp {
                control: discovery.await.ok()??,
                client: local_ip,
                label: clean_label(&label),
            };
            let external = map(&router, port, port).await?;
            (router, external)
        }
    };
    if !is_public(external.ip()) {
        close(&router, port, external.port()).await;
        return None;
    }
    let renewed = router.clone();
    let keeper = tokio::spawn(async move {
        loop {
            sleep(RENEW_EVERY).await;
            if !renew(&renewed, port, external.port()).await {
                log::info!("[direct] the router did not renew the open port");
            }
        }
    });
    Some(Lease {
        external,
        router,
        internal_port: port,
        keeper,
    })
}

async fn map(router: &Router, internal: u16, external: u16) -> Option<SocketAddrV4> {
    match router {
        Router::NatPmp { gateway } => nat_pmp_map(*gateway, internal, external).await,
        Router::Upnp { control, client, label } => upnp_map(control, *client, label, internal, external).await,
    }
}

async fn renew(router: &Router, internal: u16, external: u16) -> bool {
    match router {
        Router::NatPmp { gateway } => {
            let request = nat_pmp_map_request(internal, external, LEASE_SECS);
            let reply = nat_pmp(*gateway, &request, 129, 16).await;
            reply.is_some_and(|reply| u16::from_be_bytes([reply[10], reply[11]]) == external)
        }
        Router::Upnp { control, client, label } => upnp_add(control, *client, label, internal, external).await.is_ok(),
    }
}

async fn close(router: &Router, internal: u16, external: u16) {
    match router {
        Router::NatPmp { gateway } => {
            nat_pmp(*gateway, &nat_pmp_map_request(internal, 0, 0), 129, 16).await;
        }
        Router::Upnp { control, .. } => upnp_delete(control, external).await,
    }
}

fn is_public(ip: &Ipv4Addr) -> bool {
    let shared = ip.octets()[0] == 100 && ip.octets()[1] & 0xc0 == 64;
    !(ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || ip.is_unspecified()
        || ip.is_broadcast()
        || ip.is_multicast()
        || shared)
}

fn clean_label(label: &str) -> String {
    let kept: String = label
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == ' ' || *c == '-')
        .take(32)
        .collect();
    if kept.trim().is_empty() {
        "Remote Desktop".to_owned()
    } else {
        kept
    }
}

fn likely_gateways(local_ip: Ipv4Addr) -> [Ipv4Addr; 2] {
    let [a, b, c, _] = local_ip.octets();
    [Ipv4Addr::new(a, b, c, 1), Ipv4Addr::new(a, b, c, 254)]
}

async fn nat_pmp_gateway(local_ip: Ipv4Addr) -> Option<Ipv4Addr> {
    let asks = likely_gateways(local_ip)
        .into_iter()
        .filter(|gateway| *gateway != local_ip)
        .map(|gateway| {
            Box::pin(async move {
                nat_pmp(gateway, &[0, 0], 128, 12).await.map(|_| gateway).ok_or(())
            })
        });
    futures::future::select_ok(asks).await.ok().map(|(gateway, _)| gateway)
}

fn nat_pmp_map_request(internal: u16, external: u16, seconds: u32) -> [u8; 12] {
    let mut request = [0u8; 12];
    request[1] = 1;
    request[4..6].copy_from_slice(&internal.to_be_bytes());
    request[6..8].copy_from_slice(&external.to_be_bytes());
    request[8..12].copy_from_slice(&seconds.to_be_bytes());
    request
}

fn nat_pmp_reply(data: &[u8], op: u8, len: usize) -> Option<&[u8]> {
    (data.len() >= len && data[0] == 0 && data[1] == op && data[2..4] == [0, 0]).then(|| &data[..len])
}

async fn nat_pmp(gateway: Ipv4Addr, request: &[u8], op: u8, len: usize) -> Option<Vec<u8>> {
    let sock = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).await.ok()?;
    sock.connect((gateway, NAT_PMP_PORT)).await.ok()?;
    let mut buf = [0u8; 32];
    for wait in NAT_PMP_WAITS_MS {
        sock.send(request).await.ok()?;
        match timeout(Duration::from_millis(wait), sock.recv(&mut buf)).await {
            Ok(Ok(n)) => return nat_pmp_reply(&buf[..n], op, len).map(|reply| reply.to_vec()),
            Ok(Err(_)) => return None,
            Err(_) => {}
        }
    }
    None
}

async fn nat_pmp_map(gateway: Ipv4Addr, internal: u16, external: u16) -> Option<SocketAddrV4> {
    let address = nat_pmp(gateway, &[0, 0], 128, 12).await?;
    let ip = Ipv4Addr::new(address[8], address[9], address[10], address[11]);
    let mapped = nat_pmp(gateway, &nat_pmp_map_request(internal, external, LEASE_SECS), 129, 16).await?;
    if u16::from_be_bytes([mapped[8], mapped[9]]) != internal {
        return None;
    }
    let port = u16::from_be_bytes([mapped[10], mapped[11]]);
    (port != 0).then_some(SocketAddrV4::new(ip, port))
}

fn header<'a>(head: &'a str, name: &str) -> Option<&'a str> {
    head.lines().find_map(|line| {
        let (key, value) = line.split_once(':')?;
        key.trim().eq_ignore_ascii_case(name).then_some(value.trim())
    })
}

fn plain(text: &str) -> bool {
    !text.is_empty() && text.len() <= 512 && text.chars().all(|c| c.is_ascii_graphic() && c != '"' && c != '<')
}

fn parse_location(url: &str) -> Option<(SocketAddrV4, String)> {
    let rest = url.strip_prefix("http://")?;
    let (host, path) = match rest.find('/') {
        Some(at) => (&rest[..at], &rest[at..]),
        None => (rest, "/"),
    };
    let addr = match host.parse::<SocketAddrV4>() {
        Ok(addr) => addr,
        Err(_) => SocketAddrV4::new(host.parse().ok()?, 80),
    };
    plain(path).then(|| (addr, path.to_owned()))
}

fn ssdp_location(reply: &str, from: Ipv4Addr) -> Option<(SocketAddrV4, String)> {
    if !reply.starts_with("HTTP/1.1 200") {
        return None;
    }
    let (addr, path) = parse_location(header(reply, "location")?)?;
    (*addr.ip() == from && from.is_private()).then_some((addr, path))
}

fn tag<'a>(xml: &'a str, name: &str) -> Option<&'a str> {
    let open = format!("<{}>", name);
    let start = xml.find(&open)? + open.len();
    let end = xml[start..].find(&format!("</{}>", name))? + start;
    Some(xml[start..end].trim())
}

fn control_path(url: &str) -> Option<String> {
    let path = match url.strip_prefix("http://") {
        Some(rest) => rest[rest.find('/')?..].to_owned(),
        None if url.starts_with('/') => url.to_owned(),
        None => format!("/{}", url),
    };
    plain(&path).then_some(path)
}

fn control_of(description: &str) -> Option<(String, String)> {
    let services = || description.split("<service>").skip(1).map(|part| part.split("</service>").next().unwrap_or(""));
    for wanted in [":WANIPConnection:", ":WANPPPConnection:"] {
        for service in services() {
            match (tag(service, "serviceType"), tag(service, "controlURL")) {
                (Some(kind), Some(url)) if kind.contains(wanted) && plain(kind) => {
                    return Some((kind.to_owned(), control_path(url)?));
                }
                _ => {}
            }
        }
    }
    None
}

fn unchunk(body: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut rest = body;
    while let Some(line_end) = rest.windows(2).position(|w| w == b"\r\n") {
        let size_text = String::from_utf8_lossy(&rest[..line_end]);
        let Ok(size) = usize::from_str_radix(size_text.split(';').next().unwrap_or("").trim(), 16) else {
            break;
        };
        let start = line_end + 2;
        let Some(chunk) = start.checked_add(size).and_then(|end| rest.get(start..end)) else {
            break;
        };
        if size == 0 {
            break;
        }
        out.extend_from_slice(chunk);
        rest = rest.get(start + size + 2..).unwrap_or(&[]);
    }
    out
}

fn parse_http(reply: &[u8]) -> Option<(u16, String)> {
    let split = reply.windows(4).position(|w| w == b"\r\n\r\n")?;
    let head = String::from_utf8_lossy(&reply[..split]).into_owned();
    let status = head.split_whitespace().nth(1)?.parse().ok()?;
    let body = &reply[split + 4..];
    let chunked = header(&head, "transfer-encoding").is_some_and(|v| v.eq_ignore_ascii_case("chunked"));
    let body = if chunked { unchunk(body) } else { body.to_vec() };
    Some((status, String::from_utf8_lossy(&body).into_owned()))
}

fn complete(reply: &[u8]) -> bool {
    let Some(split) = reply.windows(4).position(|w| w == b"\r\n\r\n") else {
        return false;
    };
    let head = String::from_utf8_lossy(&reply[..split]);
    let body = &reply[split + 4..];
    match header(&head, "content-length").and_then(|len| len.parse::<usize>().ok()) {
        Some(len) => body.len() >= len,
        None => body.ends_with(b"0\r\n\r\n"),
    }
}

async fn http(addr: SocketAddrV4, request: String) -> Option<(u16, String)> {
    let exchange = async {
        let mut stream = TcpStream::connect(addr).await.ok()?;
        stream.write_all(request.as_bytes()).await.ok()?;
        let mut reply = Vec::new();
        let mut buf = [0u8; 4096];
        while reply.len() < MAX_HTTP_REPLY && !complete(&reply) {
            match stream.read(&mut buf).await {
                Ok(0) | Err(_) => break,
                Ok(n) => reply.extend_from_slice(&buf[..n]),
            }
        }
        parse_http(&reply)
    };
    timeout(HTTP_WAIT, exchange).await.ok()?
}

async fn discover(local_ip: Ipv4Addr) -> Option<Control> {
    let sock = UdpSocket::bind((local_ip, 0)).await.ok()?;
    let gateways = likely_gateways(local_ip);
    let start = Instant::now();
    let deadline = start + SSDP_WAIT;
    let mut sends = SSDP_SENDS_MS.map(|ms| start + Duration::from_millis(ms)).into_iter().peekable();
    let mut buf = [0u8; 2048];
    let (addr, path) = loop {
        if sends.next_if(|at| *at <= Instant::now()).is_some() {
            for target in SSDP_TARGETS {
                let search = format!(
                    "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: {}\r\n\r\n",
                    target
                );
                sock.send_to(search.as_bytes(), SSDP_GROUP).await.ok();
            }
            continue;
        }
        let wake = sends.peek().copied().unwrap_or(deadline).min(deadline);
        match tokio::time::timeout_at(wake, sock.recv_from(&mut buf)).await {
            Ok(Ok((n, std::net::SocketAddr::V4(from)))) => {
                if gateways.contains(from.ip()) && *from.ip() != local_ip {
                    if let Some(found) = ssdp_location(&String::from_utf8_lossy(&buf[..n]), *from.ip()) {
                        break found;
                    }
                }
            }
            Ok(_) => {}
            Err(_) if wake < deadline => {}
            Err(_) => return None,
        }
    };
    let request = format!("GET {} HTTP/1.1\r\nHost: {}\r\nConnection: close\r\n\r\n", path, addr);
    let (status, description) = http(addr, request).await?;
    if status != 200 {
        return None;
    }
    let (service, path) = control_of(&description)?;
    Some(Control { addr, path, service })
}

fn soap_request(control: &Control, action: &str, args: &[(&str, &str)]) -> String {
    let args: String = args.iter().map(|(name, value)| format!("<{0}>{1}</{0}>", name, value)).collect();
    let body = format!(
        "<?xml version=\"1.0\"?>\r\n<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:{0} xmlns:u=\"{1}\">{2}</u:{0}></s:Body></s:Envelope>\r\n",
        action, control.service, args
    );
    format!(
        "POST {} HTTP/1.1\r\nHost: {}\r\nContent-Type: text/xml; charset=\"utf-8\"\r\nSOAPAction: \"{}#{}\"\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{}",
        control.path,
        control.addr,
        control.service,
        action,
        body.len(),
        body
    )
}

async fn soap(control: &Control, action: &str, args: &[(&str, &str)]) -> Result<String, Option<u32>> {
    match http(control.addr, soap_request(control, action, args)).await {
        Some((200, body)) => Ok(body),
        Some((_, body)) => Err(tag(&body, "errorCode").and_then(|code| code.parse().ok())),
        None => Err(None),
    }
}

async fn upnp_add(control: &Control, client: Ipv4Addr, label: &str, internal: u16, external: u16) -> Result<(), Option<u32>> {
    let (internal, external, client, lease) =
        (internal.to_string(), external.to_string(), client.to_string(), LEASE_SECS.to_string());
    let args = [
        ("NewRemoteHost", ""),
        ("NewExternalPort", external.as_str()),
        ("NewProtocol", "UDP"),
        ("NewInternalPort", internal.as_str()),
        ("NewInternalClient", client.as_str()),
        ("NewEnabled", "1"),
        ("NewPortMappingDescription", label),
        ("NewLeaseDuration", lease.as_str()),
    ];
    soap(control, "AddPortMapping", &args).await.map(|_| ())
}

async fn upnp_delete(control: &Control, external: u16) {
    let port = external.to_string();
    let args = [("NewRemoteHost", ""), ("NewExternalPort", port.as_str()), ("NewProtocol", "UDP")];
    soap(control, "DeletePortMapping", &args).await.ok();
}

async fn upnp_map(control: &Control, client: Ipv4Addr, label: &str, internal: u16, external: u16) -> Option<SocketAddrV4> {
    let other = 20000 + (internal % 40000);
    let mut mapped = None;
    for port in [external, other] {
        match upnp_add(control, client, label, internal, port).await {
            Ok(()) => {
                mapped = Some(port);
                break;
            }
            Err(Some(PORT_IN_USE)) => {}
            Err(Some(_)) => return None,
            Err(None) => {
                upnp_delete(control, port).await;
                return None;
            }
        }
    }
    let port = mapped?;
    let address = soap(control, "GetExternalIPAddress", &[]).await.ok();
    let ip = address.as_deref().and_then(|body| tag(body, "NewExternalIPAddress")).and_then(|ip| ip.parse().ok());
    match ip {
        Some(ip) => Some(SocketAddrV4::new(ip, port)),
        None => {
            upnp_delete(control, port).await;
            None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const DESCRIPTION: &str = "<root><device><serviceList><service><serviceType>urn:schemas-upnp-org:service:Layer3Forwarding:1</serviceType><controlURL>/ctl/L3F</controlURL></service></serviceList><deviceList><device><service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:2</serviceType><serviceId>urn:upnp-org:serviceId:WANIPConn1</serviceId><controlURL>/ctl/IPConn</controlURL></service></device></deviceList></device></root>";

    #[test]
    fn the_wan_service_is_found_in_a_router_description() {
        assert_eq!(
            control_of(DESCRIPTION),
            Some(("urn:schemas-upnp-org:service:WANIPConnection:2".to_owned(), "/ctl/IPConn".to_owned()))
        );
        assert_eq!(control_of("<root></root>"), None);
    }

    #[test]
    fn a_control_url_keeps_only_its_path() {
        assert_eq!(control_path("http://192.168.1.1:5000/ctl/IPConn").as_deref(), Some("/ctl/IPConn"));
        assert_eq!(control_path("ctl/IPConn").as_deref(), Some("/ctl/IPConn"));
        assert_eq!(control_path("/ctl\r\nHost: x"), None);
    }

    #[test]
    fn a_router_answer_must_point_at_the_router_itself() {
        let reply = "HTTP/1.1 200 OK\r\nST: x\r\nLocation: http://192.168.1.1:5000/rootDesc.xml\r\n\r\n";
        let router = Ipv4Addr::new(192, 168, 1, 1);
        assert_eq!(
            ssdp_location(reply, router),
            Some((SocketAddrV4::new(router, 5000), "/rootDesc.xml".to_owned()))
        );
        assert_eq!(ssdp_location(reply, Ipv4Addr::new(192, 168, 1, 7)), None);
        let outside = "HTTP/1.1 200 OK\r\nLOCATION: http://203.0.113.5/desc.xml\r\n\r\n";
        assert_eq!(ssdp_location(outside, Ipv4Addr::new(203, 0, 113, 5)), None);
        assert_eq!(ssdp_location("NOTIFY * HTTP/1.1\r\nLocation: http://192.168.1.1/\r\n\r\n", router), None);
    }

    #[test]
    fn a_location_without_a_port_uses_port_80() {
        let router = Ipv4Addr::new(10, 0, 0, 1);
        assert_eq!(parse_location("http://10.0.0.1"), Some((SocketAddrV4::new(router, 80), "/".to_owned())));
        assert_eq!(parse_location("https://10.0.0.1/x"), None);
        assert_eq!(parse_location("http://router.example/x"), None);
    }

    #[test]
    fn a_nat_pmp_reply_is_checked_for_kind_result_and_length() {
        let good = [0, 129, 0, 0, 0, 0, 0, 9, 0x13, 0x88, 0x13, 0x89, 0, 0, 2, 88];
        assert!(nat_pmp_reply(&good, 129, 16).is_some());
        assert!(nat_pmp_reply(&good, 128, 12).is_none());
        assert!(nat_pmp_reply(&good[..12], 129, 16).is_none());
        let refused = [0, 129, 0, 2, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0];
        assert!(nat_pmp_reply(&refused, 129, 16).is_none());
    }

    #[test]
    fn a_nat_pmp_map_request_carries_ports_and_time() {
        assert_eq!(nat_pmp_map_request(5000, 5001, 600), [0, 1, 0, 0, 0x13, 0x88, 0x13, 0x89, 0, 0, 2, 88]);
    }

    #[test]
    fn only_a_public_address_counts() {
        assert!(is_public(&Ipv4Addr::new(8, 8, 8, 8)));
        assert!(!is_public(&Ipv4Addr::new(192, 168, 1, 1)));
        assert!(!is_public(&Ipv4Addr::new(100, 64, 3, 4)));
        assert!(!is_public(&Ipv4Addr::new(0, 0, 0, 0)));
    }

    #[test]
    fn an_http_reply_is_read_plain_and_chunked() {
        let plain = b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok";
        assert_eq!(parse_http(plain), Some((200, "ok".to_owned())));
        let chunked = b"HTTP/1.1 500 Internal\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n";
        assert_eq!(parse_http(chunked), Some((500, "abcde".to_owned())));
        assert_eq!(parse_http(b"garbage"), None);
        let huge = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nffffffffffffffff\r\nx";
        assert_eq!(parse_http(huge), Some((200, String::new())));
        let short = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n9\r\nabc";
        assert_eq!(parse_http(short), Some((200, String::new())));
    }

    #[test]
    fn a_reply_is_complete_at_its_stated_length_or_last_chunk() {
        assert!(!complete(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n"));
        assert!(!complete(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nab"));
        assert!(complete(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nabcd"));
        assert!(complete(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n0\r\n\r\n"));
        assert!(!complete(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n"));
    }

    #[test]
    fn a_label_keeps_only_safe_characters() {
        assert_eq!(clean_label("Acme <Remote> & Co"), "Acme Remote  Co");
        assert_eq!(clean_label("<>"), "Remote Desktop");
    }

    async fn local_socket() -> (Ipv4Addr, UdpSocket, u16) {
        let Ok(std::net::IpAddr::V4(local_ip)) = hbb_common::socket_client::get_lan_ipv4() else {
            panic!("no LAN address");
        };
        let sock = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).await.unwrap();
        let port = sock.local_addr().unwrap().port();
        (local_ip, sock, port)
    }

    async fn wait_for_outside_packet(sock: &UdpSocket) {
        if let Ok(wait) = std::env::var("PORT_MAP_HOLD_SECS") {
            let mut buf = [0u8; 64];
            let got = timeout(Duration::from_secs(wait.parse().unwrap()), sock.recv_from(&mut buf)).await;
            println!("packet_from_outside={}", matches!(got, Ok(Ok(_))));
        }
    }

    #[tokio::test]
    #[ignore]
    async fn live_router_opens_and_closes_a_port() {
        let (local_ip, sock, port) = local_socket().await;
        let started = Instant::now();
        let lease = open(local_ip, port, "Port Test".to_owned()).await.expect("the router opened no port");
        println!("kind={} external_port={} took={}ms", lease.kind(), lease.external.port(), started.elapsed().as_millis());
        wait_for_outside_packet(&sock).await;
        let (router, external) = (lease.router.clone(), lease.external.port());
        drop(lease);
        sleep(Duration::from_secs(1)).await;
        if let Router::NatPmp { gateway } = router {
            let reopened = nat_pmp_map(gateway, port + 1, external).await.expect("no answer");
            println!("closed_after_drop={}", reopened.port() == external);
            close(&Router::NatPmp { gateway }, port + 1, reopened.port()).await;
        }
    }

    #[tokio::test]
    #[ignore]
    async fn live_router_opens_and_closes_a_port_over_upnp() {
        let (local_ip, sock, port) = local_socket().await;
        let started = Instant::now();
        let control = discover(local_ip).await.expect("no UPnP router answered");
        let router = Router::Upnp { control, client: local_ip, label: clean_label("Port Test") };
        let external = map(&router, port, port).await.expect("the router opened no port");
        println!("kind=upnp external_port={} took={}ms", external.port(), started.elapsed().as_millis());
        wait_for_outside_packet(&sock).await;
        assert!(renew(&router, port, external.port()).await, "renew failed");
        close(&router, port, external.port()).await;
    }

    #[test]
    fn an_error_code_is_read_from_a_soap_fault() {
        let fault = "<s:Fault><detail><UPnPError><errorCode>718</errorCode></UPnPError></detail></s:Fault>";
        assert_eq!(tag(fault, "errorCode"), Some("718"));
    }
}
