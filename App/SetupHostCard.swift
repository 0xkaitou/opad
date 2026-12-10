import SwiftUI
import Citadel
import CommonCrypto
import CCitadelBcrypt
import Crypto
import NIOCore
import NIOPosix
import NIOSSH
import Security
import UniformTypeIdentifiers

struct SetupField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let theme: Theme
    var secure: Bool
    var keyboard: UIKeyboardType
    var began: () -> Void
    var submit: () -> Void

    init(_ placeholder: String, text: Binding<String>, theme: Theme, secure: Bool = false,
         keyboard: UIKeyboardType = .default, began: @escaping () -> Void = {}, submit: @escaping () -> Void = {}) {
        self.placeholder = placeholder
        _text = text
        self.theme = theme
        self.secure = secure
        self.keyboard = keyboard
        self.began = began
        self.submit = submit
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SetupField
        weak var field: UITextField?
        init(_ parent: SetupField) { self.parent = parent }
        @objc func edit(_ sender: UITextField) { parent.text = sender.text ?? "" }
        @objc func focus(_ note: Notification) {
            if note.object as? String == parent.placeholder { field?.becomeFirstResponder() }
        }
        func textFieldDidBeginEditing(_ textField: UITextField) { parent.began() }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            parent.submit()
            return false
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextField {
        let field = HardwareQuietTextField()
        context.coordinator.field = field
        field.delegate = context.coordinator
        field.addTarget(context.coordinator,action:#selector(Coordinator.edit(_:)),for:.editingChanged)
        NotificationCenter.default.addObserver(context.coordinator,selector:#selector(Coordinator.focus(_:)),
                                               name:Notification.Name("opad.setupFieldFocus"),object:nil)
        field.writingToolsBehavior = .none
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.inputAccessoryView = nil
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.smartInsertDeleteType = .no
        field.inlinePredictionType = .no
        field.textContentType = .none
        field.keyboardType = keyboard
        field.isSecureTextEntry = secure
        field.returnKeyType = .done
        field.focusEffect = nil
        field.accessibilityLabel = placeholder
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return field
    }
    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        field.font = UIFont(name:"JetBrainsMonoNF-Regular",size:13)
        field.textColor = theme.fg
        field.tintColor = theme.accent
        field.attributedPlaceholder = NSAttributedString(string:placeholder,attributes:[.foregroundColor:theme.fgMuted])
        if field.text != text { field.text = text }
    }
}

enum SetupCredential {
    case password(String)
    case key(Curve25519.Signing.PrivateKey)

    static func generated() -> Self { .key(Curve25519.Signing.PrivateKey()) }
    static func imported(_ data: Data, passphrase: String) throws -> Self {
        guard !passphrase.isEmpty else { return .key(try Curve25519.Signing.PrivateKey(sshEd25519:data)) }
        return .key(try SetupEncryptedKey.read(data,password:passphrase))
    }
    var publicKey: String? {
        guard case let .key(key) = self else { return nil }
        return String(openSSHPublicKey:NIOSSHPrivateKey(ed25519Key:key).publicKey)
    }
    fileprivate func auth(_ user: String) -> SSHAuthenticationMethod {
        switch self {
        case .password(let text): return .passwordBased(username:user,password:text)
        case .key(let key): return .ed25519(username:user,privateKey:key)
        }
    }
    func store(for host: Host) throws {
        switch self {
        case .password(let text): try Vault.save(Data(text.utf8),"password/" + host.id)
        case .key(let key): try Vault.save(key.rawRepresentation,"key/" + host.id)
        }
    }
}

/// OpenSSH's bcrypt round count is linear. Citadel's high-level reader caps it
/// at 17; current ssh-keygen writes 24. Use its pinned bcrypt_pbkdf implementation
/// and CommonCrypto AES-CTR for encrypted Ed25519 files.
private enum SetupEncryptedKey {
    enum Invalid: Error { case format, cipher, rounds, password }
    private static let initializeHash: Void = {
        citadel_set_crypto_hash_sha512 { output,input,length in
            _ = CC_SHA512(input,CC_LONG(length),output)
        }
    }()
    private static func string(_ buffer: inout ByteBuffer) throws -> [UInt8] {
        guard let size: UInt32 = buffer.readInteger(), let bytes = buffer.readBytes(length:Int(size)) else { throw Invalid.format }
        return bytes
    }
    static func read(_ file: Data,password: String) throws -> Curve25519.Signing.PrivateKey {
        guard file.count <= 65536 else { throw Invalid.format }
        let armor = String(decoding:file,as:UTF8.self).split(whereSeparator:{ $0.isNewline })
        guard armor.first == "-----BEGIN OPENSSH PRIVATE KEY-----",
              armor.last == "-----END OPENSSH PRIVATE KEY-----",
              let binary = Data(base64Encoded:armor.dropFirst().dropLast().joined()) else { throw Invalid.format }
        var reader = ByteBuffer(bytes:binary)
        guard reader.readBytes(length:15) == Array("openssh-key-v1\0".utf8) else { throw Invalid.format }
        let cipher = String(decoding:try string(&reader),as:UTF8.self)
        if cipher == "none" { return try Curve25519.Signing.PrivateKey(sshEd25519:file) }
        let lengths = ["aes128-ctr":16,"aes192-ctr":24,"aes256-ctr":32]
        guard let keyLength = lengths[cipher], try string(&reader) == Array("bcrypt".utf8) else { throw Invalid.cipher }
        var options = ByteBuffer(bytes:try string(&reader))
        let salt = try string(&options)
        guard let rounds: UInt32 = options.readInteger(), (1...1024).contains(rounds), !salt.isEmpty,
              options.readableBytes == 0 else { throw Invalid.rounds }
        guard reader.readInteger(as:UInt32.self) == 1 else { throw Invalid.format }
        var publicBlob = ByteBuffer(bytes:try string(&reader))
        guard try string(&publicBlob) == Array("ssh-ed25519".utf8) else { throw Invalid.format }
        let expected = try string(&publicBlob)
        let encrypted = try string(&reader)
        guard expected.count == 32, publicBlob.readableBytes == 0, reader.readableBytes == 0,
              !encrypted.isEmpty, encrypted.count % 16 == 0 else { throw Invalid.format }

        _ = initializeHash
        var derived = [UInt8](repeating:0,count:keyLength + 16)
        defer { derived.withUnsafeMutableBytes { $0.initializeMemory(as:UInt8.self,repeating:0) } }
        let pass = Array(password.utf8)
        guard citadel_bcrypt_pbkdf(pass,pass.count,salt,salt.count,&derived,keyLength + 16,rounds) == 0 else { throw Invalid.password }
        var cryptor: CCCryptorRef?
        let status = derived.withUnsafeBytes { bytes in
            CCCryptorCreateWithMode(CCOperation(kCCDecrypt),CCMode(kCCModeCTR),CCAlgorithm(kCCAlgorithmAES),
                CCPadding(ccNoPadding),bytes.baseAddress!.advanced(by:keyLength),bytes.baseAddress,keyLength,
                nil,0,0,CCModeOptions(kCCModeOptionCTR_BE),&cryptor)
        }
        guard status == kCCSuccess, let cryptor else { throw Invalid.cipher }
        defer { CCCryptorRelease(cryptor) }
        var plaintext = [UInt8](repeating:0,count:encrypted.count)
        defer { plaintext.withUnsafeMutableBytes { $0.initializeMemory(as:UInt8.self,repeating:0) } }
        var produced = 0
        guard CCCryptorUpdate(cryptor,encrypted,encrypted.count,&plaintext,encrypted.count,&produced) == kCCSuccess,
              produced == encrypted.count else { throw Invalid.cipher }

        var payload = ByteBuffer(bytes:plaintext)
        guard let check: UInt32 = payload.readInteger(), payload.readInteger(as:UInt32.self) == check,
              try string(&payload) == Array("ssh-ed25519".utf8), try string(&payload) == expected else { throw Invalid.password }
        let secret = try string(&payload)
        guard secret.count == 64, Array(secret.suffix(32)) == expected else { throw Invalid.format }
        _ = try string(&payload) // OpenSSH comment
        let padding = Array(payload.readableBytesView)
        guard padding.count < 16, padding.enumerated().allSatisfy({ Int($0.element) == $0.offset + 1 }) else { throw Invalid.format }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation:Data(secret.prefix(32)))
        guard Array(key.publicKey.rawRepresentation) == expected else { throw Invalid.format }
        return key
    }
}

/// The probe authenticates and closes the transport without opening a remote shell.
@MainActor final class SetupHostVerifier: ObservableObject {
    enum State: Equatable { case idle, checking, trust(String), failed(String), connected(String) }
    @Published private(set) var state = State.idle
    @Published private(set) var connectionHint = "Connecting…"
    private var checkID = UUID()
    private var task: Task<Void,Never>?
    private var channel: Channel?
    private var pending: (key:String,host:Host,credential:SetupCredential,success:(Host)->Void)?

    func cancel() {
        checkID = UUID()
        pending = nil
        task?.cancel()
        task = nil
        channel?.close(promise:nil)
        channel = nil
        state = .idle
    }

    func test(_ host: Host, credential: SetupCredential, success: @escaping (Host)->Void) {
        cancel()
        connectionHint = "Connecting…"
        state = .checking
        let id = checkID
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if checkID == id {
                    channel?.close(promise:nil)
                    task = nil
                    channel = nil
                }
            }
            let validator = TrustCheck(host:host) { [weak self] key, fingerprint in
                guard let self, self.checkID == id else { return }
                self.pending = (key,host,credential,success)
                self.state = .trust(fingerprint)
            }
            let socket = SocketLifecycle { [weak self] channel in
                guard let self, self.checkID == id else { channel.close(promise:nil); return }
                self.channel = channel
            }
            do {
                try await SSHPreflight.connect(host: host.hostname, port: host.port ?? 22) {
                    guard checkID == id else { return }
                    connectionHint = SSHConnectionFailure.waitingHint
                }
                try Task.checkCancellation()
                let client = try await SSHClient.connect(host:host.hostname,port:host.port ?? 22,
                    authenticationMethod:credential.auth(host.username),hostKeyValidator:.custom(validator),
                    reconnect:.never,group:.singleton,channelHandlers:[socket],connectTimeout:.seconds(15))
                socket.authenticated(on:client.eventLoop)
                try? await client.close()
                guard checkID == id else { return }
                try credential.store(for:host)
                state = .connected("Connected as " + host.username + "@" + host.hostname)
                success(host)
            } catch {
                guard checkID == id, pending == nil else { return }
                if error is AuthenticationFailed || error is SSHClientError {
                    state = .failed("SSH authentication failed")
                } else if let message = SSHConnectionFailure.message(error, host: host.hostname) {
                    state = .failed(message)
                } else {
                    state = .failed(error.localizedDescription.components(separatedBy:.newlines).first ?? "Connection failed")
                }
            }
        }
    }

    func trust() {
        guard let p = pending else { return }
        let name = "trust/" + p.host.id
        let pin = Data(p.key.utf8)
        // Insert only: another connection may have pinned a different key while
        // the fingerprint was visible. Never replace its decision.
        var item = Vault.query(name)
        item[kSecValueData as String] = pin
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let result = SecItemAdd(item as CFDictionary,nil)
        guard result == errSecSuccess || (result == errSecDuplicateItem && Vault.read(name) == pin) else {
            cancel()
            state = .failed(result == errSecDuplicateItem ? "SSH host key changed" : "Could not save trusted host key")
            return
        }
        test(p.host,credential:p.credential,success:p.success)
    }
}

struct SetupHostCard: View {
    @ObservedObject var flow: SetupFlow
    let connected: (Host)->Void
    let skip: ()->Void
    private enum Method { case password, key }
    @StateObject private var verifier = SetupHostVerifier()
    @StateObject private var bonjour = BonjourSSHDiscovery()
    @State private var method: Method?
    @State private var alias = ""
    @State private var hostname = ""
    @State private var port = "22"
    @State private var username = ""
    @State private var password = ""
    @State private var passphrase = ""
    @State private var key: SetupCredential?
    @State private var importJob: UUID?
    @State private var importing = false
    @State private var importMode = false
    @State private var message = ""
    @State private var keyNotice = ""
    @State private var highlighted = 0
    @State private var control = "Alias"
    @State private var shareAnchor = UIView()
    private var testTitle: String { method == .key ? "I added it, test connection" : "Test connection" }
    private var controls: [String] {
        if case .trust = verifier.state { return ["Trust","Cancel","Back","Skip for now"] }
        if busy { return ["Back","Skip for now"] }
        var result = ["Alias","Hostname","Port","Username"]
        if method == .password { result.append("Password") }
        else {
            result += ["Generate a new key","Import a key"]
            if importMode { result += ["Key passphrase","Choose key file"] }
            if key != nil { result += ["Copy","Copy install command","Share"] }
        }
        switch verifier.state {
        case .failed: result.append("Retry")
        case .idle: result.append(testTitle)
        default: break
        }
        return result + ["Back","Skip for now"]
    }
    private func move(_ direction: Int) {
        let options = controls
        let index = options.firstIndex(of:control) ?? (direction > 0 ? -1 : 0)
        control = options[(index + options.count + direction) % options.count]
        if ["Alias","Hostname","Port","Username","Password","Key passphrase"].contains(control) { focusField() }
        else { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil) }
    }
    private func focusField() {
        NotificationCenter.default.post(name:Notification.Name("opad.setupFieldFocus"),object:control)
    }
    private func perform(_ name: String) {
        control = name
        switch name {
        case "Back": clear(); method = nil
        case "Skip for now": clear(); skip()
        case "Trust": verifier.trust()
        case "Cancel": verifier.cancel()
        case "Generate a new key": importJob = nil; key = .generated(); importMode = false; passphrase = ""; message = ""; keyNotice = ""
        case "Import a key": importMode = true; key = nil; keyNotice = ""
        case "Choose key file": importing = true
        case "Copy":
            AppPasteboard.board.string = key?.publicKey
            keyNotice = "Public key copied"
        case "Copy install command":
            if let publicKey = key?.publicKey {
                AppPasteboard.board.string = SSHKeyInstallCommand.format(publicKey: publicKey)
                keyNotice = "Install command copied"
            }
        case "Share":
            guard let publicKey = key?.publicKey, let presenter = shareAnchor.window?.rootViewController,
                  presenter.presentedViewController == nil else { return }
            let activity = UIActivityViewController(activityItems:[publicKey],applicationActivities:nil)
            activity.popoverPresentationController?.sourceView = shareAnchor
            activity.popoverPresentationController?.sourceRect = shareAnchor.bounds
            presenter.present(activity,animated:true)
        case "Retry", "Test connection", "I added it, test connection": test()
        default: focusField()
        }
    }
    private func action(_ title: String) -> some View {
        Button(title) { perform(title) }.buttonStyle(SetupActionStyle(theme:t,primary:control == title))
    }

    private var t: Theme { flow.theme }
    private var busy: Bool {
        switch verifier.state { case .checking,.trust: return true; default: return false }
    }
    private func choose(_ value: Method) {
        verifier.cancel()
        flow.beginManualHost()
        method = value
        control = "Alias"
        message = ""
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            if let seed = flow.seedCheckHost {
                SetupSeedHostCard(host:seed, verifier:flow.seedVerifier, flow:flow)
            } else if let method {
                HStack {
                    Text(method == .key ? "Add with Ed25519 key" : "Add with password")
                    Spacer()
                    action("Back").accessibilityIdentifier("setup-host-back")
                }
                VStack(alignment:.leading,spacing:6) {
                    if !bonjour.hosts.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("NEARBY LAN HOSTS")
                                .font(StockAppearance.font(size: 10, weight: .semibold))
                                .foregroundStyle(Color(t.accent))
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(bonjour.hosts) { discovered in
                                        Button {
                                            alias = discovered.alias
                                            hostname = discovered.hostname
                                            port = String(discovered.port)
                                            control = "Username"
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(discovered.alias).fontWeight(.medium)
                                                Text(discovered.hostname).foregroundStyle(Color(t.fgMuted))
                                            }
                                            .font(StockAppearance.font(size: 11))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Color(t.bg))
                                            .overlay {
                                                Rectangle().strokeBorder(Color(hostname == discovered.hostname ? t.accent : t.borderInactive), lineWidth: 1)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityIdentifier("bonjour-host-\(discovered.alias)")
                                    }
                                }
                            }
                        }
                    }
                    field("Alias",$alias)
                    field("Hostname",$hostname)
                    HStack { field("Port",$port,keyboard:.numberPad); field("Username",$username) }
                    if method == .password {
                        field("Password",$password,secure:true)
                        Text("Keys are safer. You can switch later in Settings.").foregroundStyle(Color(t.fgMuted))
                    } else {
                        action("Generate a new key")
                        action("Import a key")
                        if importMode {
                            field("Key passphrase",$passphrase,secure:true)
                            action("Choose key file")
                        }
                        if let publicKey = key?.publicKey {
                            ScrollView(.horizontal) {
                                Text(publicKey).fixedSize().textSelection(.enabled).accessibilityIdentifier("setup-host-public-key")
                            }
                            HStack {
                                action("Copy")
                                action("Copy install command").accessibilityIdentifier("setup-copy-install-command")
                                action("Share").background(SetupShareAnchor(view:shareAnchor).allowsHitTesting(false))
                            }
                            if !keyNotice.isEmpty {
                                Text(keyNotice).foregroundStyle(Color(t.ok))
                            }
                            ScrollView(.horizontal) {
                                Text(SSHKeyInstallCommand.format(publicKey: publicKey))
                                    .fixedSize()
                                    .foregroundStyle(Color(t.fgMuted))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }.disabled(busy)
                switch verifier.state {
                case .checking: Text(verifier.connectionHint)
                case .trust(let fingerprint):
                    Text("Host key · " + username + "@" + hostname)
                    Text(fingerprint).textSelection(.enabled)
                    HStack { action("Trust"); action("Cancel") }
                case .connected(let text): Text(text).foregroundStyle(Color(t.ok))
                case .failed(let text): Text(text).foregroundStyle(Color(t.err)); action("Retry")
                case .idle:
                    action(testTitle)
                }
                if importJob != nil { Text("Reading key…").foregroundStyle(Color(t.fgMuted)) }
                if !message.isEmpty { Text(message).foregroundStyle(Color(t.err)) }
                action("Skip for now")
            } else {
                if flow.sshNeedsDecision {
                    Text("Choose an authentication method to test this host, or skip SSH.")
                }
                ForEach(Array(["Add with password","Add with Ed25519 key","Skip for now"].enumerated()),id:\.offset) { index, title in
                    Button(title) { select(index) }.buttonStyle(SetupActionStyle(theme:t,primary:index == highlighted))
                }
            }
        }
        .buttonStyle(SetupActionStyle(theme:t,primary:false))
        .onAppear {
            if alias.isEmpty, let host = flow.host {
                alias = host.name; hostname = host.hostname; port = String(host.port ?? 22); username = host.username
            }
            bonjour.start()
        }
        .onDisappear { bonjour.stop(); clear() }
        .onChange(of:flow.keyEvent?.0) {
            guard flow.seedCheckHost == nil else { return }
            if method != nil {
                switch flow.keyEvent?.1 {
                case "up": move(-1)
                case "down","tab": move(1)
                case "space": if controls.contains(control) { perform(control) }
                default: break
                }
                return
            }
            switch flow.keyEvent?.1 {
            case "up": highlighted = (highlighted + 2) % 3
            case "down","tab": highlighted = (highlighted + 1) % 3
            case "space": select(highlighted)
            default: break
            }
        }
        .onChange(of:verifier.state) {
            if case .trust = verifier.state { control = "Trust" }
            if case .failed = verifier.state { control = "Retry" }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
            do {
                let file = try result.get()
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom:file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount:65537) ?? Data()
                guard data.count <= 65536 else { throw CocoaError(.fileReadTooLarge) }
                let request = UUID(), phrase = passphrase
                importJob = request
                message = ""
                Task {
                    let result = await Task.detached(priority:.userInitiated) {
                        Result { try SetupCredential.imported(data,passphrase:phrase) }
                    }.value
                    guard importJob == request else { return }
                    importJob = nil
                    do {
                        key = try result.get()
                        passphrase = ""
                    } catch {
                        key = nil
                        message = "Could not import Ed25519 key. Check its format and passphrase."
                    }
                }
            } catch where (error as NSError).code == NSUserCancelledError {
            } catch { key = nil; message = "Could not import Ed25519 key. Check its format and passphrase." }
        }
    }
    private func select(_ index: Int) {
        if index == 2 { clear(); skip() } else { choose(index == 0 ? .password : .key) }
    }
    private func field(_ placeholder: String, _ binding: Binding<String>, secure: Bool = false, keyboard: UIKeyboardType = .default) -> some View {
        SetupField(placeholder,text:binding,theme:t,secure:secure,keyboard:keyboard,began:{ control = placeholder },submit:{ move(1) })
            .padding(.horizontal,8).frame(height:32).background(Color(t.bg))
            .overlay { Rectangle().strokeBorder(Color(control == placeholder ? t.accent : t.borderInactive)).allowsHitTesting(false) }
    }
    private func test() {
        let name = alias.trimmingCharacters(in:.whitespacesAndNewlines)
        let server = hostname.trimmingCharacters(in:.whitespacesAndNewlines)
        let user = username.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,!server.isEmpty,!user.isEmpty,let port = Int(port),(1...65535).contains(port) else {
            message = "Enter an alias, hostname, username and a port from 1 to 65535."
            return
        }
        var host = Host(name:name,hostname:server,username:user,port:port)
        do {
            if var existing = try Config.load(at:flow.documents).hosts?.first(where:{ $0.id == host.id }) {
                existing.name = name; host = existing
            }
        } catch { message = "Could not read saved host configuration"; return }
        let credential: SetupCredential
        if method == .password {
            guard !password.isEmpty else { message = "Enter a password"; return }
            credential = .password(password)
        } else {
            guard let key else { message = "Generate or import an Ed25519 key"; return }
            credential = key
        }
        message = ""
        flow.beginManualHost(host)
        verifier.test(host,credential:credential) { host in password = ""; passphrase = ""; key = nil; connected(host) }
    }
    private func clear() {
        verifier.cancel()
        password = ""; passphrase = ""; key = nil; importJob = nil; importMode = false; message = ""; keyNotice = ""
    }
}

private struct SetupShareAnchor: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

private struct SetupSeedHostCard: View {
    let host: Host
    @ObservedObject var verifier: SetupHostVerifier
    @ObservedObject var flow: SetupFlow
    @State private var selection = 0

    private var options: [String] {
        switch verifier.state {
        case .trust: return ["Trust","Cancel","Skip for now"]
        case .failed,.idle: return ["Retry","Edit host","Skip for now"]
        case .checking: return ["Cancel"]
        case .connected: return ["Edit host"]
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(host.name + " · " + host.username + "@" + host.hostname)
            switch verifier.state {
            case .idle: Text("Connection check paused.")
            case .checking: Text(verifier.connectionHint)
            case .trust(let fingerprint):
                Text("Verify this host key")
                Text(fingerprint).textSelection(.enabled)
            case .failed(let message): Text(message).foregroundStyle(Color(flow.theme.err))
            case .connected(let message): Text(message).foregroundStyle(Color(flow.theme.ok))
            }
            HStack {
                ForEach(Array(options.enumerated()),id:\.element) { i,title in
                    Button(title) { act(title) }.buttonStyle(SetupActionStyle(theme:flow.theme,primary:i == selection))
                }
            }
        }
        .onChange(of:verifier.state) { selection = 0 }
        .onChange(of:flow.keyEvent?.0) {
            switch flow.keyEvent?.1 {
            case "up": selection = (selection + options.count - 1) % options.count
            case "down","tab": selection = (selection + 1) % options.count
            case "space": if options.indices.contains(selection) { act(options[selection]) }
            default: break
            }
        }
    }
    private func act(_ title: String) {
        switch title {
        case "Trust": verifier.trust()
        case "Cancel": verifier.cancel()
        case "Retry": flow.retrySeedHost()
        case "Edit host": flow.beginManualHost(host); verifier.cancel(); flow.seedCheckHost = nil
        default: flow.skipSeedHost()
        }
    }
}
