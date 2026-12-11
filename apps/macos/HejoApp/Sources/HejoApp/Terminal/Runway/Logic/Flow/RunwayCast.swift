// 활주로 장면의 사람 생김새: 승객(시안 `mkPax`), 정비사, 발사 요원, 지상 유도원, 경찰특공대, 강도.
// 색은 시안의 팔레트를 그대로 옮겼다(`0xRRGGBB`).
import CoreGraphics

enum RunwayCast {
    static let skins: [UInt32] = [0xF6C9A8, 0xEDB590, 0xD29A72, 0xB97F5A]
    static let hairs: [UInt32] = [0x23262E, 0x3B2A20, 0x6B4526, 0x8C6A3F, 0xB9B4AC]
    static let pants: [UInt32] = [0x2D3A5A, 0x46506A, 0x6B5140, 0x1F2937, 0x7A8399]
    static let bright: [UInt32] = [0xF26B4E, 0x2F80ED, 0xF2C94C, 0x27AE60, 0x9B6BDF, 0xE86AA6, 0x3FB6C9, 0xF4F1EA]
    static let bags: [UInt32] = [0xF2B01E, 0xFF7B72, 0x4CC38A, 0x5B8DEF, 0xB79CFF, 0xD9C7A0, 0x3FB6C9]

    /// 승객 생김새와 크기(시안 `mkPax`). 아이·은발·정장, 가끔 재미있는 캐릭터. 특공대는 나오지 않는다.
    static func passenger(_ rng: inout SeededRandom) -> (look: PersonLook, size: Double) {
        var look = PersonLook()
        look.bag = rng.pick([PersonBag.carrier, .backpack, .handbag, .handbag])
        look.bagColor = rng.pick(bags)
        look.shirt = rng.pick(bright)
        look.pants = rng.pick(pants)
        look.skin = rng.pick(skins)
        look.hair = rng.pick(hairs)
        look.longHair = rng.next() < 0.4
        look.skirt = rng.next() < 0.25
        look.cap = rng.next() < 0.15
        look.suit = false
        look.capColor = rng.pick(bags)
        look.phase = rng.next()
        var size = 0.86 + rng.next() * 0.1
        let k = rng.next()
        if k < 0.12 {
            size *= 0.7; look.bag = .backpack; look.skirt = false
        } else if k < 0.22 {
            look.hair = 0xC9C5BD; look.longHair = false
        } else if k < 0.32 {
            look.suit = true; look.skirt = false; look.shirt = 0x2B3350
        } else if k < 0.40 {
            applyFun(&look, rng.pick(FunCharacter.allCases)); size = 0.9
        }
        if look.bag == .carrier { look.bag = .handbag }                        // 계단에서는 가방을 들고 오른다
        return (look, size)
    }

    /// 재미있는 캐릭터의 옷(시안 `FUNS`).
    static func applyFun(_ look: inout PersonLook, _ fun: FunCharacter) {
        look.role = .fun(fun)
        look.skirt = false; look.longHair = false; look.suit = false; look.cap = false
        switch fun {
        case .astronaut: look.shirt = 0xEEF2F8; look.pants = 0xDCE3EE; look.bag = .backpack; look.bagColor = 0xC9D2E3
        case .nightHero: look.shirt = 0x8E929C; look.pants = 0x23262E; look.bag = .none
        case .blueHero: look.shirt = 0x3B8FE8; look.pants = 0x3B8FE8; look.hair = 0x1F2A44; look.bag = .none
        case .fighter: look.skin = 0xF6C9A8; look.bag = .none
        case .dino: look.shirt = 0x3DBE6B; look.pants = 0x3DBE6B; look.bag = .carrier; look.bagColor = 0xFF7B72
        }
    }

    /// 정비사(시안 `mkMech`). 0 엔진, 1 꼬리날개 작업대, 2 앞바퀴.
    static let mechanics: [PersonLook] = [(0xF6C9A8, 0x3B2A20, PersonBag.none), (0xD29A72, 0x23262E, .handbag), (0xEDB590, 0x6B4526, .handbag)]
        .enumerated().map { i, v in
            staff(.mechanic, skin: v.0, hair: v.1, shirt: 0x4E86D9, pants: 0x4E86D9, cap: 0xF2C94C, bag: v.2, phase: [0.17, 0.53, 0.81][i])
        }
    static let mechanicSize: CGFloat = 0.88

    /// 우주선 발사 요원(흰 옷에 안전모): 0 탑 위 점검, 1·2 지상 관제.
    static let padCrew: [PersonLook] = (0..<3).map { i in
        staff(.mechanic, skin: [0xF6C9A8, 0xD29A72, 0xEDB590][i], hair: 0x23262E, shirt: 0xF4F7FB, pants: 0xC9D3E2,
              cap: i == 1 ? 0xFF8A1F : 0xF4F1EA, bag: .handbag, phase: Double(i) * 0.3)
    }
    static let padCrewSizes: [CGFloat] = [0.7, 0.88, 0.88]
    static let padCrewActs: [PersonAct] = [.chat, .phone, .chat]

    static let marshal = staff(.marshal, skin: 0xF6C9A8, hair: 0x23262E, shirt: 0x2F5FA8, pants: 0x27324A, cap: 0x2F5FA8, bag: .none, phase: 0.3)
    static let marshalSize: CGFloat = 0.88

    /// 뒤늦게 온 경찰특공대 다섯(체형이 서로 다름).
    static let swat: [PersonLook] = (0..<5).map { i in
        var look = PersonLook()
        look.role = .swat(RunwayTuning.swatBuilds[i])
        look.skin = [0xF6C9A8, 0xC98A63, 0xEDB590, 0xD29A72, 0xF6C9A8][i]
        look.hair = 0x23262E
        look.shirt = 0x566D99; look.pants = 0x485C85; look.capColor = 0x141824
        look.phase = Double(i) * 0.31
        return look
    }
    static let swatSize: CGFloat = 0.86

    /// 복면 강도(승객 그림 위에 복면·총·자루·모자를 덧그린다).
    static func robber(_ rng: inout SeededRandom) -> PersonLook {
        var look = PersonLook()
        look.shirt = rng.pick([0x2B3E9A, 0x2B3E9A, 0x1F2937])
        look.pants = 0x15181F
        look.skin = rng.pick(skins)
        look.hair = 0x15181F
        look.capColor = 0
        look.bagColor = 0
        look.phase = rng.next()
        return look
    }
    static let robberSize: CGFloat = 0.86

    private static func staff(_ job: StaffJob, skin: UInt32, hair: UInt32, shirt: UInt32, pants: UInt32, cap: UInt32,
                              bag: PersonBag, phase: Double) -> PersonLook {
        var look = PersonLook()
        look.role = .staff(job)
        look.skin = skin; look.hair = hair; look.shirt = shirt; look.pants = pants; look.capColor = cap
        look.bag = bag; look.bagColor = 0xD9412F
        look.phase = phase
        return look
    }
}
