// 무빙워크 사람들의 구성(시안의 `makeBelt` 앞부분): 씨앗 하나로 승객·직원·재미있는 캐릭터를 같은 차례로 뽑는다.
import CoreGraphics
import Foundation

/// 시안의 색표.
enum BeltColors {
    static let skin: [UInt32] = [0xF6C9A8, 0xEDB590, 0xD29A72, 0xB97F5A]
    static let hair: [UInt32] = [0x23262E, 0x3B2A20, 0x6B4526, 0x8C6A3F, 0xB9B4AC]
    static let pants: [UInt32] = [0x2D3A5A, 0x46506A, 0x6B5140, 0x1F2937, 0x7A8399]
    static let bright: [UInt32] = [0xF26B4E, 0x2F80ED, 0xF2C94C, 0x27AE60, 0x9B6BDF, 0xE86AA6, 0x3FB6C9, 0xF4F1EA]
    static let bags: [UInt32] = [0xF2B01E, 0xFF7B72, 0x4CC38A, 0x5B8DEF, 0xB79CFF, 0xD9C7A0, 0x3FB6C9]
    static let suits: [UInt32] = [0x2B3350, 0x3A3F4B, 0x1F2937]
    static let elderHair: UInt32 = 0xC9C5BD
}

/// 공항 직원 옷차림(시안의 `JOBS`에서 색과 든 것).
struct StaffOutfit {
    var shirt: UInt32
    var pants: UInt32
    var capColor: UInt32?
    var bag: PersonBag
    var bagColor: UInt32?
    var skirt = false
    var suit = false
    /// 손에 든 소품(유도봉·카트). 소품이 있으면 걷지 않을 때 서 있는다(카트는 늘 걷는다).
    var prop: Prop?

    enum Prop { case baton, trolley }

    static func of(_ job: StaffJob) -> StaffOutfit {
        switch job {
        case .pilot: StaffOutfit(shirt: 0x24345C, pants: 0x24345C, capColor: 0x24345C, bag: .carrier, bagColor: 0x3A4253, suit: true)
        case .crew: StaffOutfit(shirt: 0xD93A54, pants: 0xD93A54, capColor: 0xD93A54, bag: .carrier, bagColor: 0x2B3350, skirt: true)
        case .marshal: StaffOutfit(shirt: 0x2F5FA8, pants: 0x27324A, capColor: 0x2F5FA8, bag: .none, prop: .baton)
        case .security: StaffOutfit(shirt: 0xA9CCF2, pants: 0x1F2937, capColor: 0x1F2937, bag: .none)
        case .handler: StaffOutfit(shirt: 0x3FB6C9, pants: 0x27324A, capColor: 0x27324A, bag: .none, prop: .trolley)
        case .mechanic: StaffOutfit(shirt: 0x4E86D9, pants: 0x4E86D9, capColor: 0xF2C94C, bag: .handbag, bagColor: 0xD9412F)
        case .info: StaffOutfit(shirt: 0x8B5BE0, pants: 0x2D3A5A, capColor: nil, bag: .none)
        case .cleaner: StaffOutfit(shirt: 0x27AE60, pants: 0x46506A, capColor: 0x27AE60, bag: .handbag, bagColor: 0x8B95A7)
        }
    }

    /// 경찰특공대(시안의 `JOBS.swat`).
    static let swatShirt: UInt32 = 0x566D99
    static let swatPants: UInt32 = 0x485C85
    static let swatCap: UInt32 = 0x141824
}

extension PersonLook {
    /// 직원 옷을 입힌다(시안의 `applyJob`). 머리 모양·치마·모자 같은 승객 변형은 지운다.
    mutating func dress(as job: StaffJob) {
        let outfit = StaffOutfit.of(job)
        role = .staff(job)
        shirt = outfit.shirt
        pants = outfit.pants
        if let color = outfit.capColor { capColor = color }
        bag = outfit.bag
        if let color = outfit.bagColor { bagColor = color }
        skirt = outfit.skirt
        suit = outfit.suit
        longHair = false
        cap = false
    }

    /// 재미있는 캐릭터 옷을 입힌다(시안의 `applyFun`). 시안처럼 그 캐릭터가 정한 값만 바꾸고 나머지는 둔다.
    mutating func dress(as character: FunCharacter) {
        role = .fun(character)
        skirt = false
        longHair = false
        suit = false
        cap = false
        switch character {
        case .astronaut:
            shirt = 0xEEF2F8; pants = 0xDCE3EE; bag = .backpack; bagColor = 0xC9D2E3
        case .nightHero:
            shirt = 0x8E929C; pants = 0x23262E; bag = .none
        case .blueHero:
            shirt = 0x3B8FE8; pants = 0x3B8FE8; hair = 0x1F2A44; bag = .none
        case .fighter:
            bag = .none; skin = 0xF6C9A8
        case .dino:
            shirt = 0x3DBE6B; pants = 0x3DBE6B; bag = .carrier; bagColor = 0xFF7B72
        }
    }
}

/// 말풍선 글(글 자체 대신 표의 자리만 들고 있어 사람 값을 복사할 때 부담이 없다).
enum BeltWord: Equatable, Sendable {
    case none
    case pass(Int)
    case arrest(Int)
    case fall

    var text: String {
        switch self {
        case .none: ""
        case .pass(let index): BeltTuning.passWords[index]
        case .arrest(let index): BeltTuning.arrestWords[index]
        case .fall: BeltTuning.fallWord
        }
    }
}

/// 계산 안에서 쓰는 사람 한 명(그릴 값 `BeltPerson`의 바탕).
struct BeltRider: Equatable, Sendable {
    let id: Int
    var look: PersonLook
    var act: PersonAct
    var flip: Bool
    var size: CGFloat
    var x: CGFloat
    /// 처음 자리(벨트 위쪽에서의 거리).
    var y0: CGFloat
    var y: CGFloat = 0
    /// 비키는 옆 거리, 밀린 거리, 느낌표가 남은 시간.
    var dx: CGFloat = 0
    var push: CGFloat = 0
    var wow: Double = 0
    /// 이야기하는 두 사람 가운데 앞사람(점 세 개 말풍선을 띄운다).
    var pair = false
    /// 유도봉·카트를 든 직원.
    var hasProp = false
    var say: BeltWord = .none
    var sayTime: Double = 0
    var reactCooldown: Double = 0
    var tied = false
    var fallen = false
    var fallAmount: Double = 0
    var fallTime: Double = 0

    var isStaff: Bool { if case .staff = look.role { true } else { false } }
    var fun: FunCharacter? { if case .fun(let character) = look.role { character } else { nil } }
}

/// 씨앗과 사람 수로 구성을 만든다. 같은 씨앗·같은 수면 늘 같은 구성이고, 쓴 난수 생성기를 이어서 돌려준다(추격에 쓴다).
enum BeltCast {
    static func make(count: Int, length: CGFloat, seed: UInt32) -> (riders: [BeltRider], random: SeededRandom) {
        var r = SeededRandom(seed: seed)
        let span = length + BeltTuning.spanMargin
        var people: [BeltRider] = []

        func one(_ act: PersonAct, _ index: Int) -> BeltRider {
            let kind = r.next()
            var look = PersonLook()
            look.bag = r.pick([PersonBag.carrier, .backpack, .handbag])
            look.bagColor = r.pick(BeltColors.bags)
            look.shirt = r.pick(BeltColors.bright)
            look.pants = r.pick(BeltColors.pants)
            look.skin = r.pick(BeltColors.skin)
            look.hair = r.pick(BeltColors.hair)
            look.longHair = r.next() < BeltTuning.longHairShare
            look.skirt = r.next() < BeltTuning.skirtShare
            let flip = r.next() < 0.5
            var size = BeltTuning.sizeBase + CGFloat(r.next()) * BeltTuning.sizeRange
            look.capColor = r.pick(BeltColors.bags)
            var x = 14 + (CGFloat(r.next()) - 0.5) * 9
            let y0 = (CGFloat(index) / CGFloat(count)) * span + (CGFloat(r.next()) - 0.5) * (span / CGFloat(count)) * 0.8
            look.phase = r.next()
            var act = act
            var hasProp = false
            if act != .chat && act != .run && r.next() < BeltTuning.staffShare {
                let job = r.pick(StaffJob.allCases)
                look.dress(as: job)
                if let prop = StaffOutfit.of(job).prop {
                    hasProp = true
                    if act != .walk { act = prop == .trolley ? .walk : .stand }
                    if prop == .trolley { x = flip ? 17 : 11 }
                }
            } else if kind < BeltTuning.kidShare {
                size *= BeltTuning.kidScale; look.bag = .backpack; look.skirt = false
            } else if kind < BeltTuning.elderShare {
                look.hair = BeltColors.elderHair; look.longHair = false
            } else if kind < BeltTuning.suitShare {
                look.suit = true; look.skirt = false
                look.shirt = r.pick(BeltColors.suits)
                look.bag = r.pick([PersonBag.carrier, .handbag])
            } else if kind < BeltTuning.capShare {
                look.cap = true; look.longHair = false
            }
            let isStaff: Bool = if case .staff = look.role { true } else { false }
            if act == .run && !isStaff { look.bag = .backpack; look.skirt = false }
            if look.bag == .carrier { x = flip ? max(x, 13) : min(x, 15) }
            return BeltRider(id: 0, look: look, act: act, flip: flip, size: size, x: x, y0: y0, hasProp: hasProp)
        }

        func numbered(_ rider: BeltRider, _ id: Int) -> BeltRider {
            var copy = BeltRider(id: id, look: rider.look, act: rider.act, flip: rider.flip, size: rider.size, x: rider.x, y0: rider.y0)
            copy.pair = rider.pair
            copy.hasProp = rider.hasProp
            return copy
        }

        while people.count < count {
            var act = r.pick(BeltTuning.acts)
            if act == .chat && people.count + 2 > count { act = .stand }
            var p = one(act, people.count)
            if act == .chat {
                // 두 사람이 마주 보고 나란히 선다.
                var q = one(.chat, people.count)
                q.y0 = p.y0 + BeltTuning.chatGap
                p.x = BeltTuning.chatLeftX; q.x = BeltTuning.chatRightX
                p.flip = false; q.flip = true
                if p.look.bag == .carrier { p.look.bag = .handbag }
                if q.look.bag == .carrier { q.look.bag = .handbag }
                p.pair = true
                people.append(numbered(p, people.count))
                people.append(numbered(q, people.count))
            } else {
                people.append(numbered(p, people.count))
            }
        }

        // 구성 보정: 뛰는 사람은 한 명까지, 뛰는 사람이 있으면 걷는 사람도 한 명 이상.
        let solo = people.indices.filter { people[$0].act != .chat }
        for index in solo.filter({ people[$0].act == .run }).dropFirst() { people[index].act = .walk }
        if count >= 5 && !people.contains(where: { $0.act == .run }) {
            if let index = solo.first(where: { people[$0].act == .stand && !people[$0].isStaff }) {
                people[index].act = .run; people[index].look.bag = .backpack; people[index].look.skirt = false
            }
        }
        if people.contains(where: { $0.act == .run }) && !people.contains(where: { $0.act == .walk }) {
            if let index = solo.first(where: { (people[$0].act == .stand || people[$0].act == .phone) && !people[$0].hasProp }) {
                people[index].act = .walk
            }
        }
        // 재미있는 캐릭터 한 명.
        let funIndex = solo.first { (people[$0].act == .walk || people[$0].act == .stand) && !people[$0].isStaff && people[$0].size > 0.85 }
            ?? solo.first { people[$0].act != .run && !people[$0].hasProp }
            ?? solo.first
        if let index = funIndex {
            people[index].size = max(people[index].size, BeltTuning.funMinimumSize)
            let character = FunCharacter.allCases[Int((seed / 14) % UInt32(FunCharacter.allCases.count))]
            people[index].look.dress(as: character)
            people[index].hasProp = false
            people[index].act = .walk
            if people[index].look.bag == .carrier {
                people[index].x = people[index].flip ? max(people[index].x, 13) : min(people[index].x, 15)
            }
        }
        // 재미있는 캐릭터가 하나뿐인 걷는 사람을 차지했으면 다른 사람 하나를 걷게 한다(캐릭터는 추격 때 뛰므로 따로 센다).
        if people.contains(where: { $0.act == .run && $0.fun == nil }) && !people.contains(where: { $0.act == .walk && $0.fun == nil }) {
            if let index = solo.first(where: { (people[$0].act == .stand || people[$0].act == .phone) && !people[$0].hasProp && people[$0].fun == nil }) {
                people[index].act = .walk
            }
        }
        for index in people.indices { people[index].y = people[index].y0 }
        return (people, r)
    }
}

/// 구성의 씨앗: 프로젝트 ID와 그날 날짜(기기 시간대).
enum BeltSeed {
    static func make(projectID: String?, date: Date, calendar: Calendar = .current) -> UInt32 {
        SeededRandom.seed("\(projectID ?? "-")|\(day(date, calendar: calendar))")
    }

    /// `yyyy-MM-dd`(그 달력의 시간대).
    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
