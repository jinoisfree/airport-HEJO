// 사람 한 명의 그림 재료(시안의 `p` 객체). 생김새(`PersonLook`)와 무리(`PersonRole`)에서
// 시안의 `JOBS`·`FUNS`·`applyJob`·`applyFun`과 같은 값을 채운다.
import CoreGraphics

struct BeltFigure {
    enum Hat { case cap, pilot, hard, pill }
    enum Prop { case baton, trolley, shield }

    var act: PersonAct = .stand
    var flip = false
    var tied = false
    var phase: Double = 0

    var shirt: UInt32 = 0x2F80ED
    var pants: UInt32 = 0x2D3A5A
    var skin: UInt32 = 0xF6C9A8
    var hair: UInt32 = 0x23262E
    var bag: PersonBag = .none
    var bagColor: UInt32 = 0xF2B01E
    var capColor: UInt32 = 0xFF7B72
    var longHair = false
    var skirt = false
    var suit = false
    var hat: Hat?

    // 직원 옷차림
    var vest: UInt32?
    var scarf: UInt32?
    var badge = false
    var belt = false
    var cuffs = false
    var epaulet = false
    var bun = false
    var prop: Prop?

    // 재미있는 손님
    var fun: FunCharacter?
    var hero = false
    var cape: UInt32 = 0
    var cowl = false
    var gloves: UInt32?
    var boots: UInt32?
    var trunks: UInt32?
    var emblemH = false
    var beltColor: UInt32 = 0
    var collar = false

    /// 경찰특공대(시안의 `bulk`). `nil`이면 특공대가 아니다.
    var swat: SwatBuild?

    init(look: PersonLook, pose: PersonPose) {
        act = pose.act
        flip = pose.flip
        tied = pose.tied
        phase = look.phase
        shirt = look.shirt
        pants = look.pants
        skin = look.skin
        hair = look.hair
        bag = look.bag
        bagColor = look.bagColor
        capColor = look.capColor
        longHair = look.longHair
        skirt = look.skirt
        suit = look.suit
        hat = look.cap ? .cap : nil
        switch look.role {
        case .passenger: break
        case .staff(let job): applyJob(job)
        case .swat(let build): applySwat(build)
        case .fun(let character): applyFun(character)
        }
    }

    /// 시안의 `applyJob`이 지우는 값들.
    private mutating func resetOutfit() {
        skirt = false
        longHair = false
        suit = false
        hat = nil
        vest = nil
        scarf = nil
        badge = false
        belt = false
        cuffs = false
        epaulet = false
        bun = false
        prop = nil
        gloves = nil
        boots = nil
    }

    /// 시안의 `JOBS`.
    private mutating func applyJob(_ job: StaffJob) {
        resetOutfit()
        switch job {
        case .pilot:
            shirt = 0x24345C; pants = 0x24345C; suit = true; hat = .pilot; capColor = 0x24345C
            cuffs = true; epaulet = true; bag = .carrier; bagColor = 0x3A4253
        case .crew:
            shirt = 0xD93A54; pants = 0xD93A54; skirt = true; hat = .pill; capColor = 0xD93A54
            scarf = 0xF4F1EA; bun = true; bag = .carrier; bagColor = 0x2B3350
        case .marshal:
            shirt = 0x2F5FA8; pants = 0x27324A; vest = 0xFF8A1F; hat = .cap; capColor = 0x2F5FA8
            prop = .baton; bag = .none
        case .security:
            shirt = 0xA9CCF2; pants = 0x1F2937; hat = .pilot; capColor = 0x1F2937; badge = true; belt = true; bag = .none
        case .handler:
            shirt = 0x3FB6C9; pants = 0x27324A; vest = 0xC6E535; hat = .cap; capColor = 0x27324A
            prop = .trolley; bag = .none
        case .mechanic:
            shirt = 0x4E86D9; pants = 0x4E86D9; hat = .hard; capColor = 0xF2C94C; belt = true
            bag = .handbag; bagColor = 0xD9412F
        case .info:
            shirt = 0x8B5BE0; pants = 0x2D3A5A; scarf = 0xF2C94C; badge = true; bag = .none
        case .cleaner:
            shirt = 0x27AE60; pants = 0x46506A; vest = 0xF2C94C; hat = .cap; capColor = 0x27AE60
            bag = .handbag; bagColor = 0x8B95A7
        }
    }

    /// 시안의 `JOBS.swat`와 `build`·방패. 특공대 그림(`swat`, `swat2`)은 피부·위상·자세·좌우만 읽는다.
    private mutating func applySwat(_ build: SwatBuild) {
        resetOutfit()
        shirt = 0x566D99
        pants = 0x485C85
        bag = .none
        swat = build
        if build == .classicShield { prop = .shield }
    }

    /// 시안의 `FUNS`와 `applyFun`.
    private mutating func applyFun(_ character: FunCharacter) {
        resetOutfit()
        hat = nil
        fun = character
        bag = .none
        switch character {
        case .astronaut:
            shirt = 0xEEF2F8; pants = 0xDCE3EE; bag = .backpack; bagColor = 0xC9D2E3
        case .nightHero:
            hero = true; shirt = 0x8E929C; pants = 0x23262E; cape = 0x2B2E38; cowl = true
            gloves = 0x1B1F2A; boots = 0x8E929C; beltColor = 0xC9CDD6; collar = true
        case .blueHero:
            hero = true; shirt = 0x3B8FE8; pants = 0x3B8FE8; cape = 0xE5383B; emblemH = true
            gloves = 0xE5383B; boots = 0xE5383B; trunks = 0x1F2A5C; beltColor = 0xE5383B; collar = true; hair = 0x1F2A44
        case .fighter:
            skin = 0xF6C9A8
        case .dino:
            shirt = 0x3DBE6B; pants = 0x3DBE6B; bag = .carrier; bagColor = 0xFF7B72
        }
    }

    var moving: Bool { act == .walk || act == .run }
    var running: Bool { act == .run }
}
