import Foundation
import KontorCLI

@main
enum Kontor {
    static func main() async {
        // This repository registers no connectors.
        exit(await KontorCommandLine.run(arguments: Array(CommandLine.arguments.dropFirst()), connectors: { _ in [] }))
    }
}
