import XCTest
@testable import BuslinienAssistent

final class BuslinienAssistentTests: XCTestCase {

    func testCloudSyncCodecGzipRoundTrip() throws {
        var points: [RoutePoint] = []
        for i in 0..<4000 {
            points.append(RoutePoint(
                latitude: 52.3700 + Double(i) * 0.0001,
                longitude: 8.6300 + Double(i) * 0.00008,
                isBusStop: i % 100 == 0,
                busStopName: i % 100 == 0 ? "Haltestelle \(i / 100)" : nil,
                streetName: "Breslauer Straße"
            ))
        }
        let route = BusRoute(id: "r_test", name: "Linie 433: Espelkamp → Lübbecke", points: points)
        let encoded = try XCTUnwrap(CloudSyncCodec.encodeRouteCompacted(route))
        XCTAssertLessThan(encoded.utf8.count, CloudSyncCodec.maxFirestorePayloadBytes)

        let decoded = try XCTUnwrap(CloudSyncCodec.decode(BusRoute.self, jsonGzip: encoded, legacyJson: nil))
        XCTAssertEqual(decoded.id, route.id)
        XCTAssertEqual(decoded.name, route.name)
        XCTAssertEqual(decoded.points.count, route.points.count)
    }

    func testTaggedRoundaboutSuppressesEntryExitFakeTurns() {
        var pts: [RoutePoint] = []
        // Approach north 80m
        for i in 0..<8 {
            pts.append(RoutePoint(latitude: 52.3000 + Double(i) * 0.00009, longitude: 8.6000, streetName: "Hauptstraße"))
        }
        // Tagged roundabout arc
        pts.append(RoutePoint(latitude: 52.3008, longitude: 8.6002, junctionType: "roundabout", roundaboutExitNumber: 2))
        pts.append(RoutePoint(latitude: 52.3010, longitude: 8.6001, junctionType: "roundabout", roundaboutExitNumber: 2))
        pts.append(RoutePoint(latitude: 52.3011, longitude: 8.5999, junctionType: "roundabout", roundaboutExitNumber: 2))
        // Exit north 80m
        for i in 1...8 {
            pts.append(RoutePoint(latitude: 52.3011 + Double(i) * 0.00009, longitude: 8.6000, streetName: "Bahnhofstraße"))
        }

        let plan = RouteManeuverPlanner.build(points: pts)
        XCTAssertEqual(plan.roundabouts.count, 1)
        XCTAssertEqual(plan.roundabouts[0].exitNumber, 2)
        XCTAssertTrue(plan.turns.isEmpty, "Roundabout suppression zone must prevent fake L/R turns near entry/exit")
    }

    func testVoiceStateMachineNeverRepeatsOnGpsJitter() {
        let vm = VoiceGuidanceStateMachine()
        let rb = PlannedRoundabout(id: "rb_10", entryIndex: 10, exitIndex: 14, entryDistanceMeters: 300, exitDistanceMeters: 340, exitNumber: 2, exitStreetName: "Bahnhofstraße")

        // Preview fires once at 200m
        let p1 = vm.evaluate(roundabout: (rb, 200), turn: nil, now: 10)
        XCTAssertNotNil(p1)
        XCTAssertTrue(p1!.contains("zweite Ausfahrt"))

        // Jitter back & forth around 200m must NOT repeat
        XCTAssertNil(vm.evaluate(roundabout: (rb, 215), turn: nil, now: 16))
        XCTAssertNil(vm.evaluate(roundabout: (rb, 185), turn: nil, now: 22))

        // Execute fires once at 55m
        let p2 = vm.evaluate(roundabout: (rb, 55), turn: nil, now: 30)
        XCTAssertNotNil(p2)

        // Jitter around 50m must NOT repeat
        XCTAssertNil(vm.evaluate(roundabout: (rb, 62), turn: nil, now: 35))
        XCTAssertNil(vm.evaluate(roundabout: (rb, 40), turn: nil, now: 40))
    }
}
