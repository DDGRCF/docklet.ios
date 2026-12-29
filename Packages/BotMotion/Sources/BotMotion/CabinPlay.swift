import Foundation

/// 分组和编号与 Android RoomModels 一致，每组九款。
public enum CabinCatalog {
    public static let sections = ["dolls", "animals", "blocks", "cubeDolls", "sprites", "pets"]
    public static let groups = sections.indices.map { Array(($0 * 9)..<($0 * 9 + 9)) }
    private static let models: [(name: String, background: UInt32, grounded: Bool)] = [
        ("panda", 0xFFDBF6EB, true),
        ("capybara", 0xFFFFF0D5, true),
        ("tiger", 0xFFFFF0DB, true),
        ("lion", 0xFFFFF4D6, true),
        ("robot", 0xFFDFE8FA, true),
        ("cat", 0xFFFCE8F0, true),
        ("dog", 0xFFF7EDE1, true),
        ("bunny", 0xFFD5F2EC, true),
        ("fox", 0xFFFDEADF, true),
        ("azure_dragon", 0xFFDCF4F5, false),
        ("ember_dragon", 0xFFFDE8DF, false),
        ("frost_dragon", 0xFFE2F3FF, false),
        ("storm_dragon", 0xFFEAE4FB, false),
        ("koi_fish", 0xFFFFF0E8, false),
        ("phoenix", 0xFFFFF0DF, false),
        ("spirit_deer", 0xFFE5F4F8, true),
        ("nine_tail_fox", 0xFFFCEEE8, true),
        ("star_jellyfish", 0xFFE6ECFF, false),
        ("cube_bot", 0xFFDFE8FA, true),
        ("cube_tv", 0xFFFCEEE6, true),
        ("cube_knight", 0xFFE4EAF6, true),
        ("cube_astro", 0xFFE6ECFA, false),
        ("cube_arcade", 0xFFECE4FC, true),
        ("cube_cat", 0xFFF2E8FC, true),
        ("cube_dino", 0xFFE0F4E4, true),
        ("cube_owl", 0xFFF2EFE2, false),
        ("cube_core", 0xFFE2E8FA, false),
        ("head_bot", 0xFFDFE8FA, true),
        ("head_kitty", 0xFFFCECF4, true),
        ("head_tv", 0xFFE0F4F0, true),
        ("head_shiba", 0xFFFBEEDB, true),
        ("head_frog", 0xFFE2F4DF, true),
        ("head_panda", 0xFFEEF2EE, true),
        ("head_dev", 0xFFE4EAF6, true),
        ("head_slime", 0xFFE6F2FF, false),
        ("head_king", 0xFFEFE8FA, false),
        ("leiyi", 0xFFFFF6D8, false),
        ("gaia", 0xFFF2E8EA, true),
        ("cassius", 0xFFE6F3FC, true),
        ("blake", 0xFFEAE8F8, true),
        ("muse", 0xFFFCEAE8, false),
        ("puni", 0xFFFAF6E8, false),
        ("hamoret", 0xFFECEEF4, false),
        ("mika", 0xFFFFF4E4, false),
        ("blazing_ape", 0xFFFCECE2, true),
        ("pet_panda", 0xFFDBF6EB, true),
        ("pet_capybara", 0xFFFFF0D5, true),
        ("pet_tiger", 0xFFFFF0DB, true),
        ("pet_lion", 0xFFFFF4D6, true),
        ("pet_robot", 0xFFDFE8FA, true),
        ("pet_cat", 0xFFFCE8F0, true),
        ("pet_dog", 0xFFF7EDE1, true),
        ("pet_bunny", 0xFFD5F2EC, true),
        ("pet_fox", 0xFFFDEADF, true),
    ]

    public static func valid(_ slot: Int) -> Bool { models.indices.contains(slot) }
    public static func name(_ slot: Int) -> String { models[slot].name }
    public static func background(_ slot: Int) -> UInt32 { models[slot].background }
    public static func grounded(_ slot: Int) -> Bool { models[slot].grounded }

    public static func defaultSlot(for tool: String) -> Int {
        switch tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pi": return 5
        case "codex": return 4
        case "claude": return 3
        case "omp": return 2
        case "opencode": return 0
        case "devin": return 6
        case "grok": return 8
        case "agy", "antigravity": return 1
        default: return 7
        }
    }
}

/// 行序与 RoomAtlas 导出器一致。
public enum CabinClip: Int, CaseIterable, Sendable {
    case idle, walkLeft, walkRight, catchBall, waveLeft, waveRight, earLeft, earRight, focus, orbit, signature
}

public enum CabinMode: Int, CaseIterable, Sendable { case auto, chat, play, solo }

/// 384 × 228 的投影空间。所有状态只在本机视图存在期间保留。
public struct CabinPlay {
    public struct Player: Sendable {
        public fileprivate(set) var x: Double
        public fileprivate(set) var y: Double
        public fileprivate(set) var clip: CabinClip = .idle
        public fileprivate(set) var frame = 0
        public var size: Double { 77 + (y - 121) * 0.22 }
        public var lift: Double { 88 * jump * (1 - jump) }
        fileprivate var jump = 0.0, gesture = 0.0, stride = 0.0
        fileprivate var tx = 0.0, ty = 0.0, vx = 0.0, vy = 0.0
    }

    public private(set) var players: [Player]
    public private(set) var ballX = 148.0, ballY = 177.0, height = 0.0
    public private(set) var passes = 0
    private var xGoal = 148.0, yGoal = 177.0, vx = 0.0, vy = 0.0, vz = 0.0
    private var flight = 0.0, pause = 0.0, time = 0.0
    private var receiver: Int?, remaining = 0, round = -1
    private var mode = CabinMode.auto

    public init(count: Int) {
        players = Array([Player(x: 87, y: 146), Player(x: 258, y: 133), Player(x: 195, y: 201)]
            .prefix(min(3,max(1,count))))
    }

    public func hit(x: Double, y: Double) -> Int? {
        players.indices.filter {
            let p = players[$0]
            return hypot(p.x-x, p.y - p.lift - p.size * 0.43 - y) < p.size * 0.42
        }.max { players[$0].y < players[$1].y }
    }

    public mutating func touch(x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return }
        if let i = hit(x: x, y: y) {
            let p = players[i]
            let elevation = (p.y - p.lift - y) / p.size
            if elevation > 0.52 {
                players[i].clip = x < p.x ? .earLeft : .earRight
            } else if elevation > 0.14 && abs(x-p.x) > p.size * 0.105 {
                players[i].clip = x < p.x ? .waveLeft : .waveRight
            } else {
                players[i].clip = .catchBall
                players[i].jump = 1
            }
            players[i].gesture = 1
            players[i].frame = 0
        } else if let i = players.indices.min(by: {
            hypot(players[$0].x-x, players[$0].y-y) < hypot(players[$1].x-x, players[$1].y-y)
        }) {
            remaining = players.count-1
            launch(x, y, i)
        }
    }

    private static func platformPoint(_ x: Double, _ y: Double) -> (Double,Double) {
        let scale = max(1,hypot((x-192)/153, (y-159)/51))
        return (min(338,max(46,192+(x-192)/scale)), min(209,max(121,159+(y-159)/scale)))
    }

    private mutating func launch(_ x: Double, _ y: Double, _ index: Int) {
        (xGoal, yGoal) = Self.platformPoint(min(338,max(46,x)), min(209,max(121,y)))
        flight = 0.54 + hypot(xGoal-ballX,yGoal-ballY) * 0.0014
        vx = (xGoal-ballX)/flight
        vy = (yGoal-ballY)/flight
        vz = 390*flight-height/flight
        receiver = index
        pause = 0
    }

    public mutating func advance(seconds: Double, mode: CabinMode, busy: Set<Int> = []) {
        guard seconds.isFinite else { return }
        if self.mode != mode {
            self.mode = mode
            time = 0
            round = -1
            receiver = nil
            pause = 0
            flight = 0
        }
        var dt = min(0.12,max(0,seconds))
        while dt > 0 {
            let step = min(dt,0.016)
            tick(step,busy)
            dt -= step
        }
    }

    private mutating func tick(_ dt: Double, _ busy: Set<Int>) {
        time += dt
        let cycle = Int(time/3.6)
        if round != cycle {
            round = cycle
            let stops = [(68.0,137.0),(307.0,187.0),(156.0,195.0),(292.0,128.0),(97.0,195.0),(188.0,133.0)]
            let center = [150.0,226.0,183.0][round%3]
            for i in players.indices {
                let role = (i+round)%players.count
                if role == 2 || mode == .solo {
                    let point = stops[(round + 2*i + 1)%stops.count]
                    players[i].tx = point.0
                    players[i].ty = point.1
                } else {
                    players[i].tx = center + (role == 0 ? -47 : 47)
                    players[i].ty = (role+round)%2 == 0 ? 136 : 176
                }
            }
            if receiver == nil && (mode == .play || (mode == .auto && cycle%3 == 1)) {
                remaining = mode == .play ? 3 : 1
                let next = (round+1)%players.count
                launch(players[next].x > 190 ? 302 : 68,198,next)
            }
        }
        let step = min(dt,flight)
        ballX += vx*step
        ballY += vy*step
        flight -= step
        if pause == 0 && (height > 0 || vz != 0) {
            height += vz*dt - 390*dt*dt
            vz -= 780*dt
            if height <= 0 { height = 0; vz = vz < -65 ? -vz * 0.37 : 0 }
        }
        for i in players.indices {
            var p = players[i]
            let chasing = i == receiver
            let x = (chasing ? xGoal : p.tx) - p.x
            let y = (chasing ? yGoal : p.ty) - p.y
            let speed = min(5, (chasing ? 186.0 : 75.0)/max(1,hypot(x,y)))
            p.vx += (x * speed - p.vx) * dt * 10
            p.vy += (y * speed - p.vy) * dt * 10
            p.x += p.vx * dt
            p.y += p.vy * dt
            p.jump = max(0,p.jump-dt*2.15)
            p.gesture = max(0,p.gesture-dt*1.45)
            let movement = hypot(p.vx,p.vy)
            p.stride += movement * dt * 0.36
            if p.gesture > 0 {
                p.frame = min(15,Int((1-p.gesture)*16))
            } else if movement > 28 {
                p.clip = p.vx < 0 ? .walkLeft : .walkRight
                p.frame = Int(p.stride)%16
            } else {
                let facesLeft = receiver == nil ? p.x > 185 : p.x > ballX
                let speaking = mode == .chat || (mode == .auto && cycle%3 == 0)
                if busy.contains(i) { p.clip = .focus }
                else if speaking && Int(time/1.8)%players.count == i { p.clip = facesLeft ? .waveLeft : .waveRight }
                else { p.clip = .idle }
                p.frame = (Int(time*10) + i*5)%16
            }
            players[i] = p
        }
        for _ in 0..<3 {
            for i in players.indices {
                for j in 0..<i {
                    let x = players[i].x - players[j].x
                    let y = (players[i].y - players[j].y)*1.45
                    let d = max(0.001,hypot(x,y))
                    if d >= 68 { continue }
                    let share = i == receiver ? 0.12 : (j == receiver ? 0.88 : 0.5)
                    let px = d <= 0.001 ? 68 : x*(68-d)/d
                    let py = y*(68-d)/d/1.45
                    players[i].x += px*share
                    players[i].y += py*share
                    players[j].x -= px*(1-share)
                    players[j].y -= py*(1-share)
                }
            }
            for i in players.indices {
                let point = Self.platformPoint(players[i].x,players[i].y)
                players[i].x = point.0
                players[i].y = point.1
            }
        }
        guard let i = receiver else { return }
        if pause == 0 && (flight > 0 || height >= 17 || hypot(players[i].x-ballX, players[i].y-ballY) >= 33) { return }
        if pause == 0 {
            passes += 1
            players[i].jump = 1
            players[i].gesture = 1
            players[i].clip = .catchBall
        }
        pause += dt
        let gather = min(1,pause / 0.125)
        ballX += (players[i].x - ballX) * gather
        ballY += (players[i].y + 1 - ballY) * gather
        height += (players[i].lift + players[i].size * 0.21 - height) * gather
        vz = 0
        if pause > 0.29 {
            if remaining == 0 { receiver = nil; pause = 0 }
            else {
                remaining -= 1
                let next = (i+1)%players.count
                let side = players[i].x < 192 ? 36.0 : -36.0
                launch(players[next].x+side,passes%2 == 0 ? 199 : 130,next)
            }
        }
    }
}
