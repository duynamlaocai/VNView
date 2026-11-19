use std::net::Ipv4Addr;

pub fn local_ip_config(ip: &str) -> &'static str {
    match ip.parse::<Ipv4Addr>() {
        Ok(addr) if !addr.is_unspecified() && !addr.is_loopback() => imp::config(addr),
        _ => "",
    }
}

#[cfg(any(windows, target_os = "macos", test))]
fn agreed(labels: &[&'static str]) -> &'static str {
    match labels.split_first() {
        Some((first, rest)) if rest.iter().all(|label| label == first) => *first,
        _ => "",
    }
}

#[cfg(any(target_os = "macos", test))]
fn config_method_label(method: &str) -> &'static str {
    match method {
        "DHCP" | "BOOTP" => "dhcp",
        "Manual" | "INFORM" => "static",
        _ => "",
    }
}

#[cfg(any(target_os = "linux", test))]
#[derive(Debug, PartialEq)]
struct AddressLine {
    interface: String,
    dynamic: bool,
}

#[cfg(any(target_os = "linux", test))]
fn address_lines(output: &str, ip: Ipv4Addr) -> Vec<AddressLine> {
    let wanted = format!("{}/", ip);
    output
        .lines()
        .filter_map(|line| {
            let mut tokens = line.split_whitespace();
            tokens.next()?;
            let interface = tokens.next()?.trim_end_matches(':');
            let interface = interface.split('@').next().unwrap_or_default().to_string();
            tokens.by_ref().find(|token| *token == "inet")?;
            if !tokens.next()?.starts_with(&wanted) {
                return None;
            }
            let dynamic = tokens
                .take_while(|token| !token.contains('\\') && *token != "valid_lft")
                .any(|token| token == "dynamic");
            Some(AddressLine { interface, dynamic })
        })
        .collect()
}

#[cfg(any(target_os = "linux", test))]
fn linux_label(
    lines: &[AddressLine],
    is_ethernet: impl Fn(&str) -> bool,
    udhcpc_running: impl FnOnce() -> bool,
) -> &'static str {
    if lines.is_empty() || !lines.iter().all(|line| is_ethernet(&line.interface)) {
        ""
    } else if lines.iter().all(|line| line.dynamic) {
        "dhcp"
    } else if lines.iter().any(|line| line.dynamic) || udhcpc_running() {
        ""
    } else {
        "static"
    }
}

#[cfg(windows)]
mod imp {
    use std::net::Ipv4Addr;
    use winapi::shared::nldef::{IpPrefixOriginDhcp, IpPrefixOriginManual};
    use winapi::shared::winerror::{ERROR_BUFFER_OVERFLOW, ERROR_SUCCESS};
    use winapi::shared::ws2def::{AF_INET, SOCKADDR_IN};
    use winapi::um::iphlpapi::GetAdaptersAddresses;
    use winapi::um::iptypes::{
        GAA_FLAG_SKIP_ANYCAST, GAA_FLAG_SKIP_DNS_SERVER, GAA_FLAG_SKIP_FRIENDLY_NAME,
        GAA_FLAG_SKIP_MULTICAST, IP_ADAPTER_ADDRESSES,
    };

    pub fn config(ip: Ipv4Addr) -> &'static str {
        let Some(buffer) = adapter_addresses() else {
            return "";
        };
        const IF_TYPE_ETHERNET: u32 = 6;
        const IF_TYPE_WIFI: u32 = 71;
        let mut labels = Vec::new();
        let mut adapter = buffer.as_ptr() as *const IP_ADAPTER_ADDRESSES;
        while !adapter.is_null() {
            let current = unsafe { &*adapter };
            let lan_adapter = current.IfType == IF_TYPE_ETHERNET || current.IfType == IF_TYPE_WIFI;
            let mut unicast = current.FirstUnicastAddress;
            while !unicast.is_null() {
                let address = unsafe { &*unicast };
                if unicast_ipv4(&address.Address) == Some(ip) {
                    labels.push(if lan_adapter {
                        prefix_origin_label(address.PrefixOrigin)
                    } else {
                        ""
                    });
                }
                unicast = address.Next;
            }
            adapter = current.Next;
        }
        super::agreed(&labels)
    }

    fn adapter_addresses() -> Option<Vec<u64>> {
        let flags = GAA_FLAG_SKIP_ANYCAST
            | GAA_FLAG_SKIP_MULTICAST
            | GAA_FLAG_SKIP_DNS_SERVER
            | GAA_FLAG_SKIP_FRIENDLY_NAME;
        let mut size: u32 = 16 * 1024;
        for _ in 0..3 {
            let mut buffer = vec![0u64; (size as usize + 7) / 8];
            let status = unsafe {
                GetAdaptersAddresses(
                    AF_INET as u32,
                    flags,
                    std::ptr::null_mut(),
                    buffer.as_mut_ptr() as *mut IP_ADAPTER_ADDRESSES,
                    &mut size,
                )
            };
            if status == ERROR_SUCCESS {
                return Some(buffer);
            }
            if status != ERROR_BUFFER_OVERFLOW {
                return None;
            }
        }
        None
    }

    fn unicast_ipv4(address: &winapi::shared::ws2def::SOCKET_ADDRESS) -> Option<Ipv4Addr> {
        let sockaddr = address.lpSockaddr;
        if sockaddr.is_null()
            || (address.iSockaddrLength as usize) < std::mem::size_of::<SOCKADDR_IN>()
            || unsafe { (*sockaddr).sa_family } != AF_INET as u16
        {
            return None;
        }
        let sin = unsafe { &*(sockaddr as *const SOCKADDR_IN) };
        let bytes = unsafe { sin.sin_addr.S_un.S_un_b() };
        Some(Ipv4Addr::new(bytes.s_b1, bytes.s_b2, bytes.s_b3, bytes.s_b4))
    }

    fn prefix_origin_label(origin: u32) -> &'static str {
        if origin == IpPrefixOriginDhcp {
            "dhcp"
        } else if origin == IpPrefixOriginManual {
            "static"
        } else {
            ""
        }
    }
}

#[cfg(target_os = "macos")]
mod imp {
    use core_foundation::array::CFArray;
    use core_foundation::base::{kCFAllocatorDefault, CFType, TCFType};
    use core_foundation::dictionary::CFDictionary;
    use core_foundation::string::CFString;
    use std::net::Ipv4Addr;
    use system_configuration::dynamic_store::SCDynamicStore;
    use system_configuration::sys::dynamic_store::SCDynamicStoreCreate;

    const SERVICE_PREFIX: &str = "Network/Service/";
    const IPV4_SUFFIX: &str = "/IPv4";

    pub fn config(ip: Ipv4Addr) -> &'static str {
        let Some(store) = open_store() else {
            return "";
        };
        let state_prefix = format!("State:/{}", SERVICE_PREFIX);
        let pattern = format!("{}[^/]+{}", state_prefix, IPV4_SUFFIX);
        let Some(keys) = store.get_keys(pattern.as_str()) else {
            return "";
        };
        let labels: Vec<&'static str> = keys
            .iter()
            .filter_map(|key| {
                let key = key.to_string();
                let service = key.strip_prefix(&state_prefix)?.strip_suffix(IPV4_SUFFIX)?;
                let state = dictionary(&store, &key)?;
                if !string_array(&state, "Addresses")
                    .iter()
                    .any(|address| address.parse::<Ipv4Addr>().ok() == Some(ip))
                {
                    return None;
                }
                let setup_key = format!("Setup:/{}{}{}", SERVICE_PREFIX, service, IPV4_SUFFIX);
                Some(
                    dictionary(&store, &setup_key)
                        .and_then(|setup| string_value(&setup, "ConfigMethod"))
                        .map_or("", |method| super::config_method_label(&method)),
                )
            })
            .collect();
        super::agreed(&labels)
    }

    fn open_store() -> Option<SCDynamicStore> {
        let name = CFString::new("ip_config");
        let store = unsafe {
            SCDynamicStoreCreate(
                kCFAllocatorDefault,
                name.as_concrete_TypeRef(),
                None,
                std::ptr::null_mut(),
            )
        };
        if store.is_null() {
            None
        } else {
            Some(unsafe { SCDynamicStore::wrap_under_create_rule(store) })
        }
    }

    fn dictionary(store: &SCDynamicStore, key: &str) -> Option<CFDictionary> {
        store.get(key)?.downcast_into::<CFDictionary>()
    }

    fn value(dictionary: &CFDictionary, key: &str) -> Option<CFType> {
        let key = CFString::new(key);
        dictionary
            .find(key.as_CFTypeRef())
            .filter(|value| !value.is_null())
            .map(|value| unsafe { CFType::wrap_under_get_rule(*value) })
    }

    fn string_value(dictionary: &CFDictionary, key: &str) -> Option<String> {
        value(dictionary, key)?
            .downcast::<CFString>()
            .map(|text| text.to_string())
    }

    fn string_array(dictionary: &CFDictionary, key: &str) -> Vec<String> {
        value(dictionary, key)
            .and_then(|array| array.downcast::<CFArray>())
            .map(|array| {
                array
                    .iter()
                    .filter(|item| !item.is_null())
                    .filter_map(|item| {
                        unsafe { CFType::wrap_under_get_rule(*item) }
                            .downcast::<CFString>()
                            .map(|text| text.to_string())
                    })
                    .collect()
            })
            .unwrap_or_default()
    }
}

#[cfg(target_os = "linux")]
mod imp {
    use std::net::Ipv4Addr;
    use std::process::{Command, Stdio};

    const IP_COMMANDS: [&str; 4] = ["/usr/sbin/ip", "/sbin/ip", "/usr/bin/ip", "/bin/ip"];

    pub fn config(ip: Ipv4Addr) -> &'static str {
        let Some(output) = ip_addr_output() else {
            return "";
        };
        super::linux_label(&super::address_lines(&output, ip), is_ethernet, udhcpc_running)
    }

    fn is_ethernet(interface: &str) -> bool {
        if interface.is_empty() || interface.contains('/') || interface.starts_with('.') {
            return false;
        }
        std::fs::read_to_string(format!("/sys/class/net/{}/type", interface))
            .is_ok_and(|kind| kind.trim() == "1")
    }

    fn ip_addr_output() -> Option<String> {
        IP_COMMANDS.iter().find_map(|command| {
            let output = Command::new(command)
                .args(["-o", "-4", "addr", "show"])
                .stdin(Stdio::null())
                .stderr(Stdio::null())
                .output()
                .ok()?;
            if output.status.success() {
                String::from_utf8(output.stdout).ok()
            } else {
                None
            }
        })
    }

    fn udhcpc_running() -> bool {
        let Ok(entries) = std::fs::read_dir("/proc") else {
            return false;
        };
        entries.flatten().any(|entry| {
            entry.file_name().to_str().is_some_and(|name| name.bytes().all(|b| b.is_ascii_digit()))
                && std::fs::read_to_string(entry.path().join("comm"))
                    .is_ok_and(|comm| comm.trim() == "udhcpc")
        })
    }
}

#[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
mod imp {
    pub fn config(_ip: std::net::Ipv4Addr) -> &'static str {
        ""
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const DHCP_LINE: &str = "2: eth0    inet 192.0.2.10/24 brd 192.0.2.255 scope global dynamic noprefixroute eth0\\       valid_lft 86124sec preferred_lft 86124sec";
    const STATIC_LINE: &str = "2: eth0    inet 192.0.2.10/24 brd 192.0.2.255 scope global eth0\\       valid_lft forever preferred_lft forever";
    const LOOPBACK_LINE: &str = "1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever preferred_lft forever";
    const PEER_LINE: &str = "5: tun0    inet 192.0.2.10 peer 192.0.2.9/32 scope global tun0\\       valid_lft forever preferred_lft forever";
    const BUSYBOX_LINE: &str = "2: eth0    inet 192.0.2.10/24 brd 192.0.2.255 scope global eth0";
    const SECONDARY_DHCP_LINE: &str = "3: wlan0    inet 198.51.100.7/24 brd 198.51.100.255 scope global secondary dynamic wlan0\\       valid_lft 3600sec preferred_lft 3600sec";
    const VETH_LINE: &str = "9: eth0@if10    inet 192.0.2.10/24 brd 192.0.2.255 scope global eth0\\       valid_lft forever preferred_lft forever";
    const WIREGUARD_LINE: &str = "7: wg0    inet 192.0.2.10/32 scope global wg0\\       valid_lft forever preferred_lft forever";
    const TUN_DHCP_LINE: &str = "8: tun0    inet 192.0.2.10/24 brd 192.0.2.255 scope global dynamic tun0\\       valid_lft 3600sec preferred_lft 3600sec";

    fn ip(text: &str) -> Ipv4Addr {
        text.parse().unwrap()
    }

    fn line(interface: &str, dynamic: bool) -> AddressLine {
        AddressLine { interface: interface.to_string(), dynamic }
    }

    fn ethernet_only(interface: &str) -> bool {
        interface.starts_with("eth") || interface.starts_with("wlan")
    }

    #[test]
    fn dynamic_flag_reads_as_dhcp() {
        let output = format!("{}\n{}", LOOPBACK_LINE, DHCP_LINE);
        let lines = address_lines(&output, ip("192.0.2.10"));
        assert_eq!(lines, vec![line("eth0", true)]);
        assert_eq!(linux_label(&lines, ethernet_only, || panic!("udhcpc check not needed")), "dhcp");
    }

    #[test]
    fn permanent_address_reads_as_static_unless_udhcpc_runs() {
        let lines = address_lines(STATIC_LINE, ip("192.0.2.10"));
        assert_eq!(lines, vec![line("eth0", false)]);
        assert_eq!(linux_label(&lines, ethernet_only, || false), "static");
        assert_eq!(linux_label(&lines, ethernet_only, || true), "");
        assert_eq!(address_lines(BUSYBOX_LINE, ip("192.0.2.10")), vec![line("eth0", false)]);
    }

    #[test]
    fn only_the_exact_address_matches() {
        assert!(address_lines(DHCP_LINE, ip("192.0.2.1")).is_empty());
        assert!(address_lines(PEER_LINE, ip("192.0.2.10")).is_empty());
        assert_eq!(address_lines(SECONDARY_DHCP_LINE, ip("198.51.100.7")), vec![line("wlan0", true)]);
        assert_eq!(linux_label(&[], ethernet_only, || false), "");
    }

    #[test]
    fn interface_suffix_is_dropped() {
        assert_eq!(address_lines(VETH_LINE, ip("192.0.2.10")), vec![line("eth0", false)]);
    }

    #[test]
    fn tunnel_interfaces_give_no_label() {
        let wireguard = address_lines(WIREGUARD_LINE, ip("192.0.2.10"));
        assert_eq!(wireguard, vec![line("wg0", false)]);
        assert_eq!(linux_label(&wireguard, ethernet_only, || false), "");
        let tun = address_lines(TUN_DHCP_LINE, ip("192.0.2.10"));
        assert_eq!(tun, vec![line("tun0", true)]);
        assert_eq!(linux_label(&tun, ethernet_only, || false), "");
        let mixed = [line("eth0", true), line("tun0", true)];
        assert_eq!(linux_label(&mixed, ethernet_only, || false), "");
    }

    #[test]
    fn conflicting_lines_give_no_label() {
        let output = format!("{}\n{}", DHCP_LINE, STATIC_LINE);
        let lines = address_lines(&output, ip("192.0.2.10"));
        assert_eq!(lines, vec![line("eth0", true), line("eth0", false)]);
        assert_eq!(linux_label(&lines, ethernet_only, || false), "");
    }

    #[test]
    fn config_methods_map_to_labels() {
        assert_eq!(config_method_label("DHCP"), "dhcp");
        assert_eq!(config_method_label("BOOTP"), "dhcp");
        assert_eq!(config_method_label("Manual"), "static");
        assert_eq!(config_method_label("INFORM"), "static");
        assert_eq!(config_method_label("VPN"), "");
        assert_eq!(config_method_label("LinkLocal"), "");
        assert_eq!(config_method_label("Automatic"), "");
        assert_eq!(config_method_label(""), "");
    }

    #[test]
    fn labels_must_agree() {
        assert_eq!(agreed(&[]), "");
        assert_eq!(agreed(&["dhcp"]), "dhcp");
        assert_eq!(agreed(&["static", "static"]), "static");
        assert_eq!(agreed(&["dhcp", "static"]), "");
        assert_eq!(agreed(&["", ""]), "");
    }

    #[test]
    fn unusable_addresses_give_no_label() {
        assert_eq!(local_ip_config(""), "");
        assert_eq!(local_ip_config("0.0.0.0"), "");
        assert_eq!(local_ip_config("127.0.0.1"), "");
        assert_eq!(local_ip_config("2001:db8::1"), "");
        assert_eq!(local_ip_config("not an address"), "");
    }
}
