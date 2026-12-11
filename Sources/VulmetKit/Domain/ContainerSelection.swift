import Foundation

public enum ContainerSelection: Hashable, Sendable {
    case wine(String)
    case crossover(String)

    public var id: String {
        switch self {
        case let .wine(path):
            "wine:\(path)"
        case let .crossover(name):
            "crossover:\(name)"
        }
    }
}
