import Darwin

/// Whether something on this Mac could listen there without getting in anyone's way.
/// Both kinds of addresses are tried: the Mac would let us take 127.0.0.1 from a server that listens on all of them.
public func isPortFree(_ port: Int) -> Bool {
    func canBind(_ family: Int32, anyAddress: Bool) -> Bool {
        let s = Darwin.socket(family, SOCK_STREAM, 0); guard s >= 0 else { return true }
        defer { close(s) }
        var yes: Int32 = 1; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        if family == AF_INET6 {
            var a = sockaddr_in6(); a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); a.sin6_family = sa_family_t(AF_INET6); a.sin6_port = in_port_t(port).bigEndian; a.sin6_addr = anyAddress ? in6addr_any : in6addr_loopback
            return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0 } }
        }
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET); a.sin_port = in_port_t(port).bigEndian; a.sin_addr.s_addr = anyAddress ? 0 : inet_addr("127.0.0.1")
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 } }
    }
    return canBind(AF_INET, anyAddress: true) && canBind(AF_INET, anyAddress: false) && canBind(AF_INET6, anyAddress: true) && canBind(AF_INET6, anyAddress: false)
}
