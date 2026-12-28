// ============================================================================
// File: CLIArguments.swift
// Module: Layer 4 (Presentation / CLI Arguments)
// Purpose: Uniform declarative CLI flag parser and validation returning
//          structured errors (EX_USAGE = 64) for testability without exit().
// Concurrency: Pure Sendable value types; side-effect-free parsing.
// ============================================================================

import Foundation
import Darwin

struct CLIParseError: Error, Sendable, Equatable {
    let message: String
    let exitCode: Int32
}

struct ParsedCLI: Sendable, Equatable {
    var flags: Set<String> = []
    var values: [String: String] = [:]
    var extraArgs: [String: [String]] = [:]

    func has(_ flag: String) -> Bool { flags.contains(flag) }
    func value(for flag: String) -> String? { values[flag] }
    var isJsonFormat: Bool {
        (values["--format"]?.lowercased() == "json") || has("--json")
    }
    var isQuiet: Bool { has("--quiet") || has("-q") }
}

enum CLIFlagSpec {
    /// Flags requiring a mandatory single argument (`--flag val` or `--flag=val`).
    static let requiredValueFlags: Set<String> = [
        "--volume", "--device", "--import-config", "--metrics-port", "--metrics-bind",
        "--since", "--format", "--who-blocks"
    ]

    /// Flags accepting an optional single argument (`--flag [val]` or `--flag=val`).
    static let optionalValueFlags: Set<String> = [
        "--export-diagnostics", "--export-html", "--surface-scan",
        "--simulate-rule", "--snapshots", "--container-info", "--pre-sleep-shield"
    ]

    /// Flags accepting multiple positional arguments (`flag arg1 [arg2 [arg3]]`).
    static let multiArgCounts: [String: ClosedRange<Int>] = [
        "--thin-snapshots": 0...2,
        "--snooze": 3...3,
        "--acknowledge": 3...3
    ]

    /// Pure boolean flags taking zero arguments.
    static let booleanFlags: Set<String> = [
        "--version", "-v", "--help", "-h",
        "--export-config", "--unmasked", "--include-secrets", "--local-secrets",
        "--test-alert-script", "--test-telegram", "--test-webhook",
        "--list-disks", "--json", "--cli", "--status", "--check",
        "--watch-mounts", "--deep", "--all", "--send-report",
        "--verify", "--verify-volume", "--verify-apfs",
        "--list-rules", "--top-io", "--metrics-server",
        "--history", "--audit-log", "--reset-baselines", "--validate-config",
        "--notify", "--notify-if-unhealthy", "--no-alerts", "--force-notify",
        "--quiet", "-q", "--redact", "--dry-run", "--menubar"
    ]

    static let headlessFlags: Set<String> = [
        "--version", "-v", "--help", "-h",
        "--export-config", "--import-config", "--validate-config",
        "--export-diagnostics", "--export-html",
        "--surface-scan", "--test-alert-script", "--test-telegram", "--test-webhook",
        "--list-disks", "--json", "--cli", "--status", "--check", "--watch-mounts",
        "--deep", "--all", "--send-report", "--verify", "--verify-volume", "--verify-apfs",
        "--list-rules", "--simulate-rule", "--top-io",
        "--who-blocks", "--snapshots", "--thin-snapshots",
        "--metrics-server", "--metrics-port", "--metrics-bind",
        "--container-info", "--pre-sleep-shield",
        "--history", "--audit-log", "--snooze", "--acknowledge", "--reset-baselines"
    ]

    static func parse(args: [String]) -> Result<ParsedCLI, CLIParseError> {
        var parsed = ParsedCLI()
        var i = 1
        while i < args.count {
            let raw = args[i]

            // Ignore macOS LaunchServices / AppKit synthetic arguments
            if raw.hasPrefix("-psn_") || raw.hasPrefix("-NS") || raw.hasPrefix("-Apple") {
                if i + 1 < args.count && !args[i + 1].hasPrefix("-") && !raw.hasPrefix("-psn_") {
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            if !raw.hasPrefix("-") {
                return .failure(CLIParseError(
                    message: "Error: Unexpected positional argument '\(raw)'. Use --help for usage information.\n",
                    exitCode: 64
                ))
            }

            // Support unified --flag=value form
            let flagName: String
            let inlineValue: String?
            if let eqIdx = raw.firstIndex(of: "=") {
                flagName = String(raw[..<eqIdx])
                inlineValue = String(raw[raw.index(after: eqIdx)...])
            } else {
                flagName = raw
                inlineValue = nil
            }

            if booleanFlags.contains(flagName) {
                if inlineValue != nil {
                    return .failure(CLIParseError(
                        message: "Error: Flag '\(flagName)' does not accept a value.\n",
                        exitCode: 64
                    ))
                }
                parsed.flags.insert(flagName)
                i += 1
                continue
            }

            if requiredValueFlags.contains(flagName) {
                parsed.flags.insert(flagName)
                if let val = inlineValue {
                    if val.isEmpty {
                        return .failure(CLIParseError(
                            message: "Error: Option '\(flagName)' requires a non-empty value.\n",
                            exitCode: 64
                        ))
                    }
                    parsed.values[flagName] = val
                    i += 1
                } else if i + 1 < args.count && !args[i + 1].hasPrefix("-") {
                    parsed.values[flagName] = args[i + 1]
                    i += 2
                } else {
                    return .failure(CLIParseError(
                        message: "Error: Option '\(flagName)' requires a value.\n",
                        exitCode: 64
                    ))
                }
                continue
            }

            if optionalValueFlags.contains(flagName) {
                parsed.flags.insert(flagName)
                if let val = inlineValue {
                    parsed.values[flagName] = val
                    i += 1
                } else if i + 1 < args.count && !args[i + 1].hasPrefix("-") {
                    parsed.values[flagName] = args[i + 1]
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            if let range = multiArgCounts[flagName] {
                parsed.flags.insert(flagName)
                var collected: [String] = []
                if let val = inlineValue, !val.isEmpty {
                    collected.append(contentsOf: val.split(separator: ",").map(String.init))
                    i += 1
                } else {
                    i += 1
                }
                while collected.count < range.upperBound && i < args.count && !args[i].hasPrefix("-") {
                    collected.append(args[i])
                    i += 1
                }
                if collected.count < range.lowerBound {
                    return .failure(CLIParseError(
                        message: "Error: Option '\(flagName)' requires \(range.lowerBound) argument(s), got \(collected.count).\n",
                        exitCode: 64
                    ))
                }
                if collected.count > range.upperBound {
                    return .failure(CLIParseError(
                        message: "Error: Option '\(flagName)' accepts at most \(range.upperBound) argument(s), got \(collected.count).\n",
                        exitCode: 64
                    ))
                }
                parsed.extraArgs[flagName] = collected
                if let first = collected.first {
                    parsed.values[flagName] = first
                }
                continue
            }

            return .failure(CLIParseError(
                message: "Error: Unrecognized option '\(raw)'. Use --help for usage information.\n",
                exitCode: 64
            ))
        }

        if let fmt = parsed.value(for: "--format")?.lowercased(), fmt != "text" && fmt != "json" {
            return .failure(CLIParseError(
                message: "Error: Invalid --format '\(fmt)'. Supported formats: text, json.\n",
                exitCode: 64
            ))
        }
        return .success(parsed)
    }

    static func parseAndValidate(args: [String]) -> ParsedCLI {
        switch parse(args: args) {
        case .success(let parsed):
            return parsed
        case .failure(let error):
            fputs(error.message, stderr)
            exit(error.exitCode)
        }
    }

    static func isHeadlessMode(args: [String]) -> Bool {
        for raw in args.dropFirst() {
            let flagName: String
            if let eqIdx = raw.firstIndex(of: "=") {
                flagName = String(raw[..<eqIdx])
            } else {
                flagName = raw
            }
            if headlessFlags.contains(flagName) {
                return true
            }
        }
        return false
    }
}
