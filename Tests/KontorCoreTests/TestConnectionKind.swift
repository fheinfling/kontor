import KontorCore

extension ConnectionKind {
    /// A kind only tests use; real kinds are defined by connectors outside this package.
    static let test = ConnectionKind(rawValue: "test")
}
