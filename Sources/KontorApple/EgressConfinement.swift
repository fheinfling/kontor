import Darwin
import Foundation
import KontorCore

/// Tells whether the egress allowlist confines this process, by group and by a live test.
///
/// `scripts/egress/kontor.pf.conf` matches outbound sockets by their effective group, `kontor`.
/// The installed binary is setgid `kontor`, so a sync started from it carries that group;
/// a build from `.build/` run by hand does not, and then the allowlist does not apply.
/// The group alone proves nothing: macOS does not enable pf at boot. So a process in the group also
/// opens a loopback connection that the rules forbid, and only counts as confined when it is blocked.
public enum EgressConfinement {
    public static let groupName = "kontor"

    public enum Status: Equatable, Sendable {
        case confined(group: String)
        case unconfined(reason: String)
    }

    /// Takes up to a second in the `kontor` group while pf drops the test connection.
    public static func status() -> Status {
        let gid = getegid()
        guard let entry = getgrgid(gid), let cName = entry.pointee.gr_name else {
            return .unconfined(reason: "effective group id \(gid) has no name")
        }
        return status(group: String(cString: cName), forbiddenConnectionIsBlocked: forbiddenConnectionIsBlocked)
    }

    static func status(group name: String, forbiddenConnectionIsBlocked: () -> Bool) -> Status {
        guard name == groupName else {
            return .unconfined(
                reason: "running with effective group '\(name)', not '\(groupName)'; "
                    + "the pf allowlist in scripts/egress matches sockets by that group, so it does not apply to this process"
            )
        }
        guard forbiddenConnectionIsBlocked() else {
            return .unconfined(
                reason: "effective group '\(groupName)', but a forbidden test connection was not blocked: "
                    + "the pf allowlist is off or not loaded; see scripts/egress/README.md"
            )
        }
        return .confined(group: name)
    }

    /// Connects to a listener of our own on an ephemeral loopback port, which `kontor.pf.conf` blocks for the
    /// group. The listener is known to be up, so a connection that does not arrive was filtered. Nothing leaves
    /// the machine. Anything that prevents the test from running counts as not blocked.
    static func forbiddenConnectionIsBlocked() -> Bool {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { return false }
        defer { close(listener) }
        let client = socket(AF_INET, SOCK_STREAM, 0)
        guard client >= 0 else { return false }
        defer { close(client) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let connected = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address -> Int32? in
                guard bind(listener, address, length) == 0, listen(listener, 1) == 0,
                      getsockname(listener, address, &length) == 0,
                      fcntl(client, F_SETFL, O_NONBLOCK) == 0 else { return nil }
                return connect(client, address, length) == 0 ? 0 : errno
            }
        }
        guard var failure = connected else { return false }
        if failure == EINPROGRESS {
            var descriptor = pollfd(fd: client, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&descriptor, 1, 1000)
            if ready == 0 { return true }  // pf dropped the SYN
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard ready == 1, getsockopt(client, SOL_SOCKET, SO_ERROR, &failure, &size) == 0 else { return false }
        }
        // The errors a filtered packet can surface as. A refusal or a local failure proves nothing.
        return [EHOSTUNREACH, ENETUNREACH, EACCES, EPERM, ETIMEDOUT].contains(failure)
    }
}
