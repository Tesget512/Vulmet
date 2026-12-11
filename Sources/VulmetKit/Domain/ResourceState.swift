public enum ResourceState<Value> {
    case loading
    case ready(Value)
    case failed(String)

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var value: Value? {
        if case let .ready(value) = self { return value }
        return nil
    }

    public var error: String? {
        if case let .failed(message) = self { return message }
        return nil
    }
}
