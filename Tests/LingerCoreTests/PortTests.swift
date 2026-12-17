import Darwin
import Foundation
import Testing
@testable import LingerCore

@Suite struct PortTests {
    /// Listens the way a development server does, and gives its port.
    private func listen(_ family: Int32, anyAddress: Bool) -> (socket: Int32, port: Int) {
        let s = socket(family, SOCK_STREAM, 0); var yes: Int32 = 1; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        if family == AF_INET6 {
            var a = sockaddr_in6(), size = socklen_t(MemoryLayout<sockaddr_in6>.size); a.sin6_len = UInt8(size); a.sin6_family = sa_family_t(AF_INET6); a.sin6_addr = anyAddress ? in6addr_any : in6addr_loopback
            withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { #expect(bind(s, $0, size) == 0 && Darwin.listen(s, 5) == 0 && getsockname(s, $0, &size) == 0) } }
            return (s, Int(UInt16(bigEndian: a.sin6_port)))
        }
        var a = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size); a.sin_len = UInt8(size); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = anyAddress ? 0 : inet_addr("127.0.0.1")
        withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { #expect(bind(s, $0, size) == 0 && Darwin.listen(s, 5) == 0 && getsockname(s, $0, &size) == 0) } }
        return (s, Int(UInt16(bigEndian: a.sin_port)))
    }

    /// Taking 127.0.0.1 from a server that listens everywhere is possible, and its visitors would then land on another machine.
    @Test(arguments: [(AF_INET, true), (AF_INET, false), (AF_INET6, true), (AF_INET6, false)]) func aPortWithAServerIsNotFree(_ family: Int32, _ anyAddress: Bool) {
        let server = listen(family, anyAddress: anyAddress)
        #expect(!isPortFree(server.port)); close(server.socket)
        // Anything on this Mac can take it right after that, but not every time.
        #expect(isPortFree(server.port) || (0..<5).contains { _ in let s = listen(family, anyAddress: anyAddress); close(s.socket); return isPortFree(s.port) })
    }
}
