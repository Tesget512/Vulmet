import Foundation

public enum WineActivatorError: Error, Equatable {
    case missingWine
    case missingProgram
}

public struct WineActivatorCommand: Equatable, Sendable {
    public let wine: String
    public let prefix: String?
    public let program: [String]

    public init(wine: String, prefix: String?, program: [String]) {
        self.wine = wine
        self.prefix = prefix
        self.program = program
    }

    public static func parse(_ arguments: [String]) throws -> WineActivatorCommand {
        var wine: String?
        var prefix: String?
        var program: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                program = Array(arguments.dropFirst(index + 1))
                break
            }
            switch argument {
            case "--wine":
                index += 1
                guard index < arguments.count else {
                    throw WineActivatorError.missingWine
                }
                wine = arguments[index]
            case "--prefix":
                index += 1
                guard index < arguments.count else {
                    throw WineActivatorError.missingProgram
                }
                prefix = arguments[index]
            default:
                throw WineActivatorError.missingProgram
            }
            index += 1
        }
        guard let wine, !wine.isEmpty else {
            throw WineActivatorError.missingWine
        }
        guard !program.isEmpty else {
            throw WineActivatorError.missingProgram
        }
        return WineActivatorCommand(wine: wine, prefix: prefix, program: program)
    }
}
