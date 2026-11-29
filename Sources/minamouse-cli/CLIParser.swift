import Foundation

enum CLICommand: Equatable {
    case help
    case list(includeAll: Bool, json: Bool, verbose: Bool)
    case dumpDescriptors(outDir: String, includeAll: Bool, verbose: Bool)
    case probeLogitech(json: Bool, timeoutMs: Int, verbose: Bool)
}

enum CLIParseError: Error, LocalizedError, Equatable {
    case missingSubcommand
    case unknownSubcommand(String)
    case unknownOption(String)
    case missingOptionValue(String)
    case invalidOptionValue(String, String)
    case missingRequiredOption(String)
    case unexpectedArgument(String)

    var errorDescription: String? {
        switch self {
        case .missingSubcommand:
            return "Missing subcommand."
        case let .unknownSubcommand(cmd):
            return "Unknown subcommand: \(cmd)"
        case let .unknownOption(opt):
            return "Unknown option: \(opt)"
        case let .missingOptionValue(opt):
            return "Option \(opt) requires a value."
        case let .invalidOptionValue(opt, val):
            return "Invalid value '\(val)' for option \(opt)."
        case let .missingRequiredOption(opt):
            return "Missing required option: \(opt)"
        case let .unexpectedArgument(arg):
            return "Unexpected argument: \(arg)"
        }
    }
}

enum CLIParser {
    static let helpText = """
    Usage: minamouse-cli <subcommand> [options]

    Subcommands:
      list [--all] [--json] [--verbose]
          Enumerate HID interfaces (read-only, does not open devices).
          Default filters out Apple built-in/virtual devices (VID 0x05AC and 0x0000).

      dump-descriptors --out <dir> [--all] [--verbose]
          Write per-interface JSON files including raw ReportDescriptor hex bytes.
          Does not open devices. --out <dir> is required (no default path).

      probe-logitech [--json] [--timeout-ms N] [--verbose]
          Read-only HID++ probe of Logitech vendor interfaces (VID 0x046D, UsagePage 0xFF00).
          Default timeout is 1000 ms.

    Global Options:
      -h, --help        Show this help message and exit.
      --verbose         Print raw packet hex bytes (TX/RX and ignored packets) to stderr.
    """

    static func parse(_ arguments: [String]) throws -> CLICommand {
        let args = Array(arguments.dropFirst())
        guard let first = args.first else {
            throw CLIParseError.missingSubcommand
        }
        if first == "--help" || first == "-h" {
            return .help
        }

        let subcommand = first
        let rest = Array(args.dropFirst())
        if rest.contains("--help") || rest.contains("-h") {
            return .help
        }

        switch subcommand {
        case "list":
            var includeAll = false
            var json = false
            var verbose = false
            for arg in rest {
                switch arg {
                case "--all": includeAll = true
                case "--json": json = true
                case "--verbose": verbose = true
                default:
                    if arg.hasPrefix("-") {
                        throw CLIParseError.unknownOption(arg)
                    } else {
                        throw CLIParseError.unexpectedArgument(arg)
                    }
                }
            }
            return .list(includeAll: includeAll, json: json, verbose: verbose)

        case "dump-descriptors":
            var outDir: String?
            var includeAll = false
            var verbose = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--out":
                    i += 1
                    guard i < rest.count else {
                        throw CLIParseError.missingOptionValue("--out")
                    }
                    outDir = rest[i]
                case "--all":
                    includeAll = true
                case "--verbose":
                    verbose = true
                default:
                    if arg.hasPrefix("--out=") {
                        let val = String(arg.dropFirst("--out=".count))
                        guard !val.isEmpty else {
                            throw CLIParseError.missingOptionValue("--out")
                        }
                        outDir = val
                    } else if arg.hasPrefix("-") {
                        throw CLIParseError.unknownOption(arg)
                    } else {
                        throw CLIParseError.unexpectedArgument(arg)
                    }
                }
                i += 1
            }
            guard let resolvedOut = outDir, !resolvedOut.isEmpty else {
                throw CLIParseError.missingRequiredOption("--out <dir>")
            }
            return .dumpDescriptors(outDir: resolvedOut, includeAll: includeAll, verbose: verbose)

        case "probe-logitech":
            var json = false
            var timeoutMs = 1000
            var verbose = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--json":
                    json = true
                case "--verbose":
                    verbose = true
                case "--timeout-ms":
                    i += 1
                    guard i < rest.count else {
                        throw CLIParseError.missingOptionValue("--timeout-ms")
                    }
                    guard let parsed = Int(rest[i]), parsed > 0 else {
                        throw CLIParseError.invalidOptionValue("--timeout-ms", rest[i])
                    }
                    timeoutMs = parsed
                default:
                    if arg.hasPrefix("--timeout-ms=") {
                        let val = String(arg.dropFirst("--timeout-ms=".count))
                        guard let parsed = Int(val), parsed > 0 else {
                            throw CLIParseError.invalidOptionValue("--timeout-ms", val)
                        }
                        timeoutMs = parsed
                    } else if arg.hasPrefix("-") {
                        throw CLIParseError.unknownOption(arg)
                    } else {
                        throw CLIParseError.unexpectedArgument(arg)
                    }
                }
                i += 1
            }
            return .probeLogitech(json: json, timeoutMs: timeoutMs, verbose: verbose)

        default:
            if subcommand.hasPrefix("-") {
                throw CLIParseError.unknownOption(subcommand)
            }
            throw CLIParseError.unknownSubcommand(subcommand)
        }
    }
}
