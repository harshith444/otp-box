import ServiceManagement
import SwiftUI

enum Paint {
    static func hex(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
    static let rani = hex(0xE5177A), marigold = hex(0xFFB31A), peacock = hex(0x00806E)
    static let wine = hex(0x3B0A24), blush = hex(0xFFF3F8)

    static func big(_ size: CGFloat) -> Font { .system(size: size, weight: .black).width(.expanded) }
}

struct Pill: ButtonStyle {
    var fill = Paint.marigold
    var ink = Paint.wine
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .bold)).foregroundStyle(ink)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(fill, in: Capsule()).opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// What drops down from the top bar.
struct CodesView: View {
    @ObservedObject var model: Model
    var openEmails: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("OTP BOX").font(Paint.big(24)).accessibilityAddTraits(.isHeader)
                Spacer()
                if !model.codes.isEmpty {
                    Button("Clear all") { model.clear() }.buttonStyle(Pill(fill: Paint.wine, ink: Paint.blush))
                }
            }
            .foregroundStyle(Paint.wine).padding(16).background(Paint.marigold)

            if model.texts == .needsAccess { access }

            TimelineView(.periodic(from: .now, by: 1)) { t in
                if model.codes.isEmpty {
                    VStack(spacing: 6) {
                        Text("No codes yet").font(Paint.big(17))
                        Text("New codes show up here and go away after 10 minutes.").font(.system(size: 13)).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(Paint.wine).padding(.vertical, 38).padding(.horizontal, 24).frame(maxWidth: .infinity)
                } else {
                    let rows = VStack(spacing: 0) {
                        ForEach(Array(model.codes.enumerated()), id: \.element.id) { i, c in
                            CodeRow(code: c, newest: i == 0, copied: model.copied == c.id, now: t.date) { model.copy(c) }
                        }
                    }
                    if model.codes.count > 4 { ScrollView { rows }.frame(height: 400) } else { rows }
                }
            }

            HStack(spacing: 8) {
                sources
                Spacer()
                Button("Emails") { openEmails() }.buttonStyle(Pill())
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(Pill(fill: .clear, ink: Paint.blush))
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 10).background(Paint.wine)
        }
        .frame(width: 350).background(Paint.blush).environment(\.colorScheme, .light)
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Texts are off").font(.system(size: 14, weight: .heavy))
            Text("Turn on OTP Box in Full Disk Access, then quit and open this app again.").font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Full Disk Access") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }.buttonStyle(Pill())
        }
        .foregroundStyle(Paint.blush).padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Paint.peacock)
    }

    private var sources: some View {
        let mailOK = model.accounts.filter { model.mail[$0.email] == .live }.count
        return VStack(alignment: .leading, spacing: 2) {
            Text(model.texts == .live ? "Texts on" : model.texts == .connecting ? "Texts starting" : "Texts off")
            Text(model.accounts.isEmpty ? "No emails added" : "\(mailOK) of \(model.accounts.count) emails on")
        }
        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Paint.blush)
    }
}

struct CodeRow: View {
    let code: Code
    let newest: Bool
    let copied: Bool
    let now: Date
    let copy: () -> Void

    private var ago: String {
        let s = max(0, Int(now.timeIntervalSince(code.date)))
        return s < 60 ? "\(s) sec ago" : "\(s / 60) min ago"
    }
    private var spaced: String {
        guard code.value.count == 6, code.value.allSatisfy(\.isNumber) else { return code.value }
        return code.value.prefix(3) + " " + code.value.suffix(3)
    }

    var body: some View {
        let ink = newest ? Paint.blush : Paint.wine
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(code.name).font(.system(size: 13.5, weight: .heavy)).lineLimit(1)
                Text(spaced).font(Paint.big(newest ? 31 : 22).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.5)
                    .accessibilityLabel(code.value.map(String.init).joined(separator: " "))
                Text("\(ago), \(code.source)").font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if code.sender != code.name {
                    Text("From \(code.sender)").font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Button(copied ? "Copied" : "Copy", action: copy)
                .buttonStyle(Pill(fill: copied ? Paint.peacock : Paint.marigold, ink: copied ? Paint.blush : Paint.wine))
                .accessibilityLabel("Copy code from \(code.name)")
        }
        .foregroundStyle(ink).padding(.horizontal, 16).padding(.vertical, newest ? 15 : 11)
        .background(newest ? Paint.rani : Paint.blush)
        .overlay(alignment: .bottom) { if !newest { Paint.wine.opacity(0.18).frame(height: 1) } }
    }
}

/// The window for adding and removing emails.
struct EmailsView: View {
    @ObservedObject var model: Model
    @State private var email = ""
    @State private var password = ""
    @State private var server = ""
    @State private var problem: String?
    @State private var busy = false
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    private var known: String? { MailAccount.host(for: email.trimmingCharacters(in: .whitespaces)) }
    private var host: String { known ?? server.trimmingCharacters(in: .whitespaces) }
    private var isGmail: Bool { host == "imap.gmail.com" }
    private var microsoft: Bool { MailAccount.isMicrosoft(email.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your emails").font(Paint.big(24)).accessibilityAddTraits(.isHeader)
            if model.accounts.isEmpty { Text("None yet. Add your first one below.").font(.system(size: 13)) }
            ForEach(model.accounts) { a in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.email).font(.system(size: 14, weight: .bold)).lineLimit(1).truncationMode(.middle)
                        Text(say(model.mail[a.email])).font(.system(size: 12))
                    }
                    Spacer()
                    Button("Remove") { model.remove(a) }.buttonStyle(Pill(fill: Paint.wine, ink: Paint.blush))
                        .accessibilityLabel("Remove \(a.email)")
                }
                .padding(.vertical, 4)
            }
            Paint.wine.opacity(0.25).frame(height: 1)

            Text("Add an email").font(.system(size: 16, weight: .heavy))
            TextField("Email address", text: $email).textContentType(.username)
            if microsoft {
                Text("Outlook and Hotmail need a different sign-in that isn't built yet.").font(.system(size: 12.5, weight: .semibold))
            } else {
                if known == nil, email.contains("@") { TextField("Mail server, such as imap.example.com", text: $server) }
                SecureField("App password", text: $password)
                Text("Use an app password, not your normal password. It is saved only in your Mac's Keychain.")
                    .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                if isGmail {
                    Button("Make a Gmail app password") { NSWorkspace.shared.open(URL(string: "https://myaccount.google.com/apppasswords")!) }
                        .buttonStyle(Pill(fill: Paint.peacock, ink: Paint.blush))
                }
            }
            if let problem { Text(problem).font(.system(size: 13, weight: .bold)).foregroundStyle(Paint.rani).fixedSize(horizontal: false, vertical: true) }
            Button(busy ? "Checking" : "Add email") { add() }.buttonStyle(Pill())
                .disabled(busy || microsoft || !email.contains("@") || password.isEmpty || host.isEmpty)

            Paint.wine.opacity(0.25).frame(height: 1)
            Toggle("Open OTP Box when I log in to this Mac", isOn: $openAtLogin).toggleStyle(.checkbox).font(.system(size: 13))
                .onChange(of: openAtLogin) { _, on in
                    try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                }
        }
        .textFieldStyle(.roundedBorder).foregroundStyle(Paint.wine).tint(Paint.rani)
        .padding(22).frame(width: 400, alignment: .leading).background(Paint.blush).environment(\.colorScheme, .light)
    }

    private func say(_ s: SourceState?) -> String {
        switch s {
        case .live: "On"
        case .problem(let p): p
        default: "Connecting"
        }
    }

    private func add() {
        busy = true
        problem = nil
        Task {
            problem = await model.add(email: email, password: password, host: host)
            busy = false
            password = ""
            if problem == nil {
                email = ""
                server = ""
            }
        }
    }
}

/// Starts reading as soon as the app opens, before anything is clicked.
final class Launcher: NSObject, NSApplicationDelegate {
    @MainActor static let model = Model()
    func applicationDidFinishLaunching(_ notification: Notification) { Self.model.start() }
}

struct OTPBoxApp: App {
    @NSApplicationDelegateAdaptor(Launcher.self) private var launcher
    @ObservedObject private var model = Launcher.model


    var body: some Scene {
        MenuBarExtra {
            DropDown(model: model)
        } label: {
            // Only shows that a code is waiting, never the code itself.
            Image(systemName: model.codes.isEmpty ? "key" : "key.fill").accessibilityLabel("OTP Box")
            if !model.codes.isEmpty { Text("\(model.codes.count)") }
        }
        .menuBarExtraStyle(.window)

        Window("OTP Box emails", id: "emails") { EmailsView(model: model) }
            .windowResizability(.contentSize).defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled)
    }
}

private struct DropDown: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow
    @State private var height: CGFloat = 0
    var body: some View {
        CodesView(model: model) {
            openWindow(id: "emails")
            NSApp.activate()
        }
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .background(HangFromMenuBar(height: height))
    }
}

/// macOS keeps the drop-down at its old height when the list gets shorter, which leaves a gap
/// under the menu bar. This makes the window exactly as tall as the list and keeps its top edge still.
private struct HangFromMenuBar: NSViewRepresentable {
    let height: CGFloat

    final class Holder: NSView {
        var height: CGFloat = 0
        private var watch: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let watch { NotificationCenter.default.removeObserver(watch) }
            watch = nil
            guard let window else { return }
            // Reopening can bring back an old size, so fit again each time it opens.
            watch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fitSoon() }
            }
            fitSoon()
        }

        // After the current layout pass: resizing a window in the middle of one is not allowed.
        func fitSoon() { DispatchQueue.main.async { [weak self] in self?.fit() } }

        private func fit() {
            guard let window, height > 0, abs(window.frame.height - height) > 0.5 else { return }
            var f = window.frame
            f.origin.y = f.maxY - height
            f.size.height = height
            window.setFrame(f, display: true)
        }
    }

    func makeNSView(context: Context) -> Holder { Holder() }
    func updateNSView(_ view: Holder, context: Context) {
        view.height = height
        view.fitSoon()
    }
}
