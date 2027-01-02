import Darwin
import Foundation
#if canImport(SzcastAgentControlCore)
import SzcastAgentControlCore
#endif

@main
enum SzcastAgentControlCLIMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let executablePath = CommandLine.arguments.first
        let output = AgentControlCLI.execute(
            arguments: args,
            executablePath: executablePath
        )
        if !output.stdout.isEmpty {
            fputs(output.stdout, stdout)
        }
        if !output.stderr.isEmpty {
            fputs(output.stderr, stderr)
        }
        exit(output.exitCode.rawValue)
    }
}
