import Foundation
import Testing

@testable import OkoCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

struct WalkTests {
    @Test func sectorsAndDirections() {
        let pairs: [(Double, Sector)] = [
            (0, .front), (20, .front), (22.5, .frontRight), (30, .frontRight), (90, .right),
            (-180, .rear), (-90, .left), (350, .front), (-40, .frontLeft), (337.5, .front),
        ]
        for (angle, expected) in pairs { #expect(Sector.of(angle) == expected) }
        #expect(Sector.delta(350, 10) == 20)
        #expect(Sector.delta(10, 350) == -20)
        #expect(Sector.delta(0, 180) == 180)
        let next = Sector.nextTarget(current: 45, missing: [.right, .left])
        #expect(next?.0 == .right)
        #expect(next?.1 == true)
        #expect(Sector.nextTarget(current: 0, missing: [.left])?.1 == false)
        #expect(Sector.nextTarget(current: 0, missing: []) == nil)
    }

    @Test func startSideUsesAverageAndMargin() {
        let votes = [["REAR_LEFT": 0.8, "LEFT": 0.1], ["REAR_LEFT": 0.7, "REAR": 0.2]]
        #expect(StartSide.resolve(votes) == .rearLeft)
        #expect(StartSide.resolve([["LEFT": 0.5, "FRONT_LEFT": 0.45]]) == nil)
        #expect(StartSide.resolve([["LEFT": 0.56, "FRONT_LEFT": 0.44]]) == nil)
        #expect(StartSide.resolve([]) == nil)
        let heading = StartSide.frontHeading(30, .right)
        #expect(heading == 300)
        let session = InspectionSession(startHeading: heading)
        #expect(Sector.of(session.position(30)) == .right)
        #expect(Sector.of(session.position(120)) == .rear)
    }

    @Test func captureQualityAndReplacement() throws {
        let session = InspectionSession(startHeading: 180)
        let box = CGRect(x: 0.1, y: 0, width: 0.8, height: 0.9)
        #expect(InspectionSession.score(box: box, conf: 0.91) == 0.91)
        #expect(InspectionSession.score(box: box, conf: 0.91, isMoto: true) == 0)
        #expect(InspectionSession.score(box: CGRect(x: 0.4, y: 0, width: 0.2, height: 0.2), conf: 1) == 0)
        #expect(InspectionSession.score(box: CGRect(x: 0, y: 0, width: 0.3, height: 0.7), conf: 1) == 0)
        #expect(session.shouldCapture(sector: .front, score: 0.4, now: 1000))
        session.markCapturing(now: 1000)
        #expect(!session.shouldCapture(sector: .front, score: 1, now: 3000))
        let shot = Shot(sector: .front, file: "a.jpg", score: 0.4, conf: 0.9, box: box, takenAt: 1100)
        let data = try JSONEncoder().encode(shot)
        #expect(try JSONDecoder().decode(Shot.self, from: data) == shot)
        session.record(shot)
        #expect(session.missing.count == 7)
        #expect(!session.shouldCapture(sector: .left, score: 1, now: 1799))
        #expect(session.shouldCapture(sector: .left, score: 1, now: 1800))
        #expect(!session.shouldCapture(sector: .front, score: 1, now: 3600))
        #expect(!session.shouldCapture(sector: .front, score: 0.5, now: 3601))
        #expect(session.shouldCapture(sector: .front, score: 0.51, now: 3601))
        let better = Shot(sector: .front, file: "b.jpg", score: 0.51, conf: 0.95, box: box, takenAt: 3700)
        #expect(session.record(better) == "a.jpg")
        #expect(session.shots[.front] == better)
    }

    @Test func lockRequiresTwoMismatchesAndLearnsViews() {
        let lock = TargetLock()
        let first = [0.99, 0.005, 0.005]
        let other = [0.005, 0.005, 0.99]
        #expect(lock.check(probs: other, recentPlate: nil, now: 0) == .unknown)
        lock.addShot(probs: first, now: 0)
        #expect(lock.check(probs: other, recentPlate: nil, now: 100) == .other)
        #expect(!lock.warning)
        #expect(lock.check(probs: other, recentPlate: nil, now: 800) == .other)
        #expect(lock.warning)
        #expect(lock.check(probs: first, recentPlate: nil, now: 1500) == .same)
        #expect(!lock.warning)
        #expect(lock.check(probs: [0.5, 0.495, 0.005], recentPlate: nil, now: 2000) == .same)
        #expect(lock.check(probs: [0.005, 0.99, 0.005], recentPlate: nil, now: 4000) == .same)
    }

    @Test func plateOverridesModelAndWorksWithoutIt() throws {
        let ours = try #require(PlateParser.parse("о111оо76"))
        let theirs = try #require(PlateParser.parse("а123вс777"))
        let lock = TargetLock()
        lock.lockPlate(ours)
        lock.lockPlate(theirs)
        #expect(lock.plate == ours)
        #expect(lock.check(probs: nil, recentPlate: theirs, now: 100) == .other)
        #expect(lock.warning)
        lock.addShot(probs: [1, 0], now: 200)
        #expect(lock.check(probs: [0, 1], recentPlate: ours, now: 300) == .same)
        #expect(!lock.warning)
        #expect(lock.check(probs: [1, 0], recentPlate: theirs, now: 400) == .other)
        #expect(lock.warning)
    }

    @Test func plateFormatsAndNoise() throws {
        for raw in ["о111оо76", "O111OO 76 RUS", "0111OO76", "O1I1OO76"] {
            let plate = try #require(PlateParser.parse(raw))
            #expect(plate.text == "О111ОО76")
            #expect(plate.series == "ООО")
            #expect(plate.number == "111")
            #expect(plate.kind == "standard")
            #expect(plate.display == "О 111 ОО | 76")
        }
        #expect(PlateParser.parse("A123BC 777")?.text == "А123ВС777")
        #expect(PlateParser.parse("| Х 456 КМ | 199 RUS")?.text == "Х456КМ199")
        #expect(PlateParser.parse("АВ123 77")?.kind == "taxi")
        for raw in ["", "LADA", "А000АА77", "Ж123ЖЖ77", "А123ВС00"] {
            #expect(PlateParser.parse(raw) == nil)
        }
        #expect(PlateParser.region("76/RUS") == "76")
        #expect(PlateParser.region("C 777 RUS") == "777")
        #expect(PlateParser.region("RUS") == nil)
        #expect(PlateParser.body("E369/Tc7E") == "Е369ТС")
        #expect(PlateParser.body("E369TC") == "Е369ТС")
        #expect(PlateParser.body("E369TG9") == nil)
        #expect(PlateReader.parse(["76", "E369Tc"], byX: ["E369Tc", "76"])?.text == "Е369ТС76")
    }

    @Test func liveVotesExpireSeparatelyFromDisplay() throws {
        let plate = try #require(PlateParser.parse("E369TC76"))
        let reader = PlateReader()
        reader.vote(plate, now: 1000)
        #expect(reader.current == nil)
        reader.vote(plate, now: 2000)
        #expect(reader.recent(now: 3500) == plate)
        #expect(reader.recent(now: 3501) == nil)
        #expect(reader.current == plate)
        reader.reset()
        #expect(reader.current == nil)
        #expect(reader.recent(now: 3500) == nil)
    }

    @Test func realInspectionRegionVotes() throws {
        let a = try #require(PlateParser.parse("E369TC76"))
        let b = try #require(PlateParser.parse("E369TC16"))
        let reads: [PlateRead] = [
            .of(a, "front_left.jpg", 0.87), .of(b, "front_left.jpg", 0.87),
            PlateRead(file: "front_left.jpg", conf: 0.87, region: "76", regionOnly: true),
            PlateRead(file: "rear_left.jpg", conf: 0.86, body: PlateParser.body("E369/Tc7E")),
        ]
        let result = try #require(PlateVote.pick(live: nil, reads: reads))
        #expect(result.plate.text == "Е369ТС76")
        #expect(result.conf == 0.9)
        #expect(result.why == nil)
        #expect(result.note == "прочитан на 2 фото (3 чтений)")
        #expect(result.evidence == "front_left.jpg")
    }

    @Test func ambiguousAndMissingReads() throws {
        let a = try #require(PlateParser.parse("E369TC76"))
        let b = try #require(PlateParser.parse("E369TC16"))
        let c = try #require(PlateParser.parse("E368TC76"))
        let single: [PlateRead] = [.of(a, "f.jpg", 0.9)]
        #expect(PlateVote.pick(live: a, reads: single)?.conf == 0.95)
        #expect(PlateVote.pick(live: a, reads: [])?.conf == 0.95)
        #expect(PlateVote.pick(live: nil, reads: single)?.conf == 0.7)
        #expect(PlateVote.pick(live: nil, reads: single)?.why != nil)
        #expect(PlateVote.pick(live: c, reads: single)?.conf == 0.6)
        #expect(PlateVote.pick(live: nil, reads: single + [.of(b, "r.jpg", 0.9)])?.why != nil)
        #expect(PlateVote.pick(live: nil, reads: single + [.of(c, "r.jpg", 0.9)])?.why != nil)
        #expect(
            PlateVote.pick(live: nil, reads: [PlateRead(file: "a.jpg", conf: 0.9, region: "76", regionOnly: true)])
                == nil)
    }
}
