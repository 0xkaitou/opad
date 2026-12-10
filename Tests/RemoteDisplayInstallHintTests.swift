import XCTest

final class RemoteDisplayInstallHintTests: XCTestCase {
    func testCommandsFromHelperLine() {
        let line = "no streaming backend installed on host — install one: sudo pacman -S xpra xorg-server-xvfb && yay -S xpra-html5 (or ~/.local/share/xpra-html5/www) | yay -S kasmvncserver-bin | sudo pacman -S x11vnc websockify novnc xorg-server-xvfb"
        XCTAssertEqual(RemoteDisplayInstallHint.commands(from: line), [
            "sudo pacman -S xpra xorg-server-xvfb && yay -S xpra-html5",
            "yay -S kasmvncserver-bin",
            "sudo pacman -S x11vnc websockify novnc xorg-server-xvfb",
        ])
        XCTAssertEqual(RemoteDisplayInstallHint.commands(from: "no streaming backend (xpra found) — install: yay -S xpra-html5 (or place it) | yay -S kasmvncserver-bin").first,
                       "yay -S xpra-html5")
        XCTAssertEqual(RemoteDisplayInstallHint.commands(from: "Host helper exited with status 2"), [])
    }

    func testTitleNamesTheHost() {
        XCTAssertEqual(RemoteDisplayInstallHint.title(hostName: "box", primary: "no streaming backend installed on host"),
                       "no streaming backend installed on box")
        XCTAssertEqual(RemoteDisplayInstallHint.title(hostName: "box", primary: "Stream connection closed"), "box: Stream connection closed")
        XCTAssertEqual(RemoteDisplayInstallHint.title(hostName: " ", primary: "x"), "x")
    }
}
