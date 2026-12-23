/// Hermes에 등록한 SSH 컴퓨터 한 대의 상태(계약 6절 **작업을 맡길 컴퓨터**).
public struct MachineStatus: Codable, Sendable, Equatable {
    public let name: String
    /// 직원이 이 컴퓨터를 쓰도록 허용했는지.
    public let allowed: Bool
    /// 연결 여부. 제때 확인하지 못했으면 nil이다.
    public let reachable: Bool?

    public init(name: String, allowed: Bool, reachable: Bool?) {
        self.name = name
        self.allowed = allowed
        self.reachable = reachable
    }

    enum CodingKeys: String, CodingKey { case name, allowed, reachable }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        allowed = try values.decode(Bool.self, forKey: .allowed)
        reachable = try values.decode(Bool?.self, forKey: .reachable)
    }

    // reachable은 null이어도 키가 있어야 한다.
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(name, forKey: .name)
        try values.encode(allowed, forKey: .allowed)
        try values.encode(reachable, forKey: .reachable)
    }
}

public struct MachineList: Codable, Sendable, Equatable {
    /// false면 이 서버의 Hermes에서 상태를 읽을 수 없다.
    public let supported: Bool
    public let items: [MachineStatus]

    public init(supported: Bool, items: [MachineStatus]) {
        self.supported = supported
        self.items = items
    }
}
