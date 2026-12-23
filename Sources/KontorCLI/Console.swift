import Darwin
import Foundation

/// The terminal as the sign-in sees it; tests script it.
struct Console: Sendable {
    /// Asks one question. `hidden` input is not echoed. nil: no terminal, or end of input.
    var ask: @Sendable (_ prompt: String, _ hidden: Bool) -> String?
    var show: @Sendable (String) -> Void

    static let terminal = Console(ask: { prompt, hidden in
        // Reads /dev/tty, never stdin, so a PIN cannot be piped in from a file or another command.
        // One byte longer than any valid answer would need; longer input is cut and then refused by its type.
        var buffer = [CChar](repeating: 0, count: 256)
        defer { _ = memset_s(&buffer, buffer.count, 0, buffer.count) }
        let flags = RPP_REQUIRE_TTY | (hidden ? RPP_ECHO_OFF : RPP_ECHO_ON)
        guard readpassphrase(prompt, &buffer, buffer.count, flags) != nil else { return nil }
        return String(validatingCString: buffer)
    }, show: { print($0) })
}
