import XCTest
@testable import PacketScope

final class CaptureDeviceFilterTests: XCTestCase {
    private let first = CapturePhoneDevice(id: "one", name: "Pixel", address: "192.168.1.12")
    private let second = CapturePhoneDevice(id: "two", name: "Pixel", address: "192.168.1.13")

    private func row(_ phone: CapturePhoneDevice? = nil, device: CaptureDevice? = .phone,
                     tunnel: Bool = false) -> CaptureSession {
        CaptureSession(id: UUID(), startedAt: Date(), method: tunnel ? "CONNECT" : "GET",
                       url: "https://api.example.test/", requestHeaders: [], isTunnel: tunnel,
                       device: device, phoneDevice: phone)
    }

    func testConcurrentPhonesWithSameNameCanBeFilteredWithinOneHost() {
        let sessions = [row(first), row(first, tunnel: true), row(second), row(), row(device: .mac), row(device: nil)]
        let index = CaptureDeviceIndex(sessions: sessions, allowed: [first, second])
        XCTAssertEqual(index.phones, [first, second])
        XCTAssertEqual(index.count(.all), 6)
        XCTAssertEqual(index.count(.mac), 2)
        XCTAssertEqual(index.count(.phones), 4)
        XCTAssertEqual(index.count(.phone(first.id)), 2)
        XCTAssertEqual(index.count(.phone(second.id)), 1)
        XCTAssertNotEqual(index.title(.phone(first.id)), index.title(.phone(second.id)))
        for filter in [CaptureDeviceFilter.all, .mac, .phones, .phone(first.id), .phone(second.id)] {
            XCTAssertEqual(sessions.filter(filter.includes).count, index.count(filter))
        }
        let matches = sessions.filter {
            CaptureDeviceFilter.phone(first.id).includes($0) &&
                CaptureFilter.host("api.example.test").includes($0) && CaptureFilter.http.includes($0)
        }
        XCTAssertEqual(matches.map(\.id), [sessions[0].id])
    }

    func testSelectionSurvivesRenamingAndAddressReassignment() {
        let updated = CapturePhoneDevice(id: first.id, name: "Pixel 6", address: "192.168.1.32")
        let replacement = CapturePhoneDevice(id: "new", name: "iPhone", address: first.address)
        let selection = CaptureDeviceFilter.phone(first.id)
        let before = CaptureDeviceIndex(sessions: [row(first)], allowed: [updated, replacement])
        XCTAssertEqual(before.title(selection), updated.detail)
        XCTAssertEqual(before.count(.phone(replacement.id)), 0)
        XCTAssertTrue(before.phones.contains(replacement))

        let sessions = [row(first), row(updated), row(replacement)]
        let after = CaptureDeviceIndex(sessions: sessions, allowed: [])
        XCTAssertEqual(sessions.filter(selection.includes).compactMap(\.phoneDevice), [first, updated])
        XCTAssertEqual(after.title(selection), updated.detail)
        XCTAssertEqual(after.count(selection), 2)
        XCTAssertEqual(after.phones.count, 2)
        XCTAssertEqual(sessions[0].deviceDetail, first.detail)
    }

    func testNativeArchiveRetainsDeviceSnapshotsAndAcceptsLegacySessions() throws {
        let encoded = try CaptureArchiveDocument(sessions: [row(first), row(), row(device: nil)]).encoded()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let sessions = try decoder.decode(CaptureArchive.self, from: encoded).sessions
        XCTAssertEqual(sessions.first?.phoneDevice, first)
        XCTAssertTrue(SessionFindIndex(sessions[0]).contains(first.name))
        XCTAssertTrue(SessionFindIndex(sessions[0]).contains(first.address))
        XCTAssertEqual(sessions[1].deviceDetail, "手机")
        XCTAssertNil(sessions[2].phoneDevice)
        XCTAssertEqual(CaptureDeviceIndex(sessions: sessions, allowed: []).phones, [first])
        XCTAssertEqual(sessions.filter(CaptureDeviceFilter.phone(first.id).includes).count, 1)
    }

    func testReauthorizedAddressWithSameNameDoesNotMergeOldHistory() {
        let new = CapturePhoneDevice(id: "new", name: first.name, address: first.address)
        let index = CaptureDeviceIndex(sessions: [row(first)], allowed: [new])
        XCTAssertNotEqual(index.title(.phone(first.id)), index.title(.phone(new.id)))
        XCTAssertEqual(index.count(.phone(first.id)), 1)
        XCTAssertEqual(index.count(.phone(new.id)), 0)
    }
}
