import KontorCore
import Testing

@testable import KontorCLI

@Test func terminalControlCharactersAreReplaced() {
    let forged = "Shop\u{1B}[2K\rBALANCE\n\u{9B}31m\u{202E}x\u{2028}\u{7F}"
    #expect(KontorCommandLine.printable(forged) == "Shop\u{FFFD}[2K\u{FFFD}BALANCE\u{FFFD}\u{FFFD}31m\u{FFFD}x\u{FFFD}\u{FFFD}")
}

@Test func ordinaryTextIsPrintedUnchanged() {
    let text = "Müller & Söhne GmbH, 12,50 € 日本 e\u{301}"
    #expect(KontorCommandLine.printable(text) == text)
}
