import XCTest

final class DisplayLayoutTests: XCTestCase {
    let bounds = CGRect(x:0,y:0,width:1500,height:1000)
    func testDisconnectAndReconnectRestoreTreeWithLiveEdits() throws {
        var desk = Desktop(config:Config(workspaces:[[.terminal,.web,.pencil]]))
        desk.joinDisplays(tabletBounds:bounds)
        let original = desk.spaces[0]
        XCTAssertEqual(original.root?.tiles.map(\.kind),[.terminal,.web])
        XCTAssertEqual(desk.active,5)
        XCTAssertEqual(desk.spaces[5].root?.tiles.first?.kind,.pencil)
        desk.leaveDisplays(external:0,tablet:5,tabletBounds:bounds)
        XCTAssertNil(desk.spaces[0].root)
        let web = try XCTUnwrap(desk.spaces[5].root?.tiles.first(where:{$0.kind == .web}))
        desk.spaces[5].root = desk.spaces[5].root?.replacing(web.id) { old in
            var changed = old; changed.address = "https://example.org"; return .leaf(changed)
        }
        desk.joinDisplays(tabletBounds:bounds)
        XCTAssertEqual(desk.spaces[0].root?.tiles.map(\.id),original.root?.tiles.map(\.id))
        XCTAssertEqual(desk.spaces[0].root?.tiles.last?.address,"https://example.org")
    }
    func testFullTabletDoesNotLoseTilesOnUnplugOrRestoreDeletedOnes() {
        var desk = Desktop(config:Config(workspaces:[]))
        for i in 0..<9 {
            for _ in 0..<8 { XCTAssertTrue(desk.insertDisplayTile(Tile(kind:.terminal),into:i,bounds:bounds)) }
        }
        let ids = Set(desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] })
        desk.joinDisplays(tabletBounds:bounds)
        desk.leaveDisplays(external:1,tablet:7,tabletBounds:bounds)
        XCTAssertEqual(Set(desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] }),ids)
        desk.spaces[0].close()
        desk.joinDisplays(tabletBounds:bounds)
        XCTAssertEqual(desk.spaces.flatMap { $0.root?.tiles ?? [] }.count,ids.count-1)
        XCTAssertEqual(desk.active,7)
        XCTAssertEqual(desk.displayMemory?.externalWorkspace,1)
    }
}
