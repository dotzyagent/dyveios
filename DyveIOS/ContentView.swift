import SwiftUI
import Speech
import AVFoundation
import UIKit

// Dyve v0.3 (build 3) - "hey dyve" wake word while the app is open.
// Tap mic to start wake listening, tap again to stop. Recognition
// restarts continuously: a partial containing "hey dyve" arms Dyve,
// a final with a command after the wake phrase runs it, and a bare
// "hey dyve" replies "yes ghostmox" and runs the next final command.
// Self-hearing fix: recognition is paused while Dyve speaks and only
// resumes after speech finishes (plus a short echo guard). Transcripts
// containing Dyve's own phrases ("i heard", "try help", ...) are ignored,
// so Dyve can never hear itself and loop.
@MainActor final class Dyve: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var heard = ""
    @Published var reply = "text mode - type a command below"
    @Published var listening = false
    @Published var armed = false; private var lastWakeCommand = ""; private var lastWakeAt = Date.distantPast
    @Published var speaking = false
    @Published var log: [String] = []
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let audio = AVAudioEngine()
    private let synth = AVSpeechSynthesizer()
    private var wakeEnabled = false
    private var restartWork: DispatchWorkItem?
    private var ignoreUntil = Date.distantPast
    private var lastSpoken = ""

    override init() {
        super.init()
        synth.delegate = self
    }

    func toggle() { (wakeEnabled || speaking) ? stop() : start() }

    func start() {
        wakeEnabled = true; armed = false; listening = true
        reply = "listening for hey dyve"
        SFSpeechRecognizer.requestAuthorization { [weak self] st in
            DispatchQueue.main.async {
                guard let self, self.wakeEnabled else { return }
                if st != .authorized { self.fail("speech denied"); return }
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    DispatchQueue.main.async {
                        guard self.wakeEnabled else { return }
                        ok ? self.begin() : self.fail("microphone denied")
                    }
                }
            }
        }
    }

    func stop() {
        wakeEnabled = false; armed = false; listening = false
        speaking = false; lastSpoken = ""
        synth.stopSpeaking(at: .immediate)
        restartWork?.cancel(); restartWork = nil
        pauseRecognition()
        reply = "tap mic say hey dyve open youtube"
    }

    private func fail(_ m: String) { wakeEnabled = false; listening = false; reply = m }

    private func pauseRecognition() {
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
    }

    private func begin() {
        guard wakeEnabled, !speaking, !synth.isSpeaking else { return }
        pauseRecognition()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers])
        try? session.setActive(true)
        guard let recognizer, recognizer.isAvailable else { fail("recognizer unavailable"); return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.contextualStrings = ["dyve", "hey dyve", "ghostmox", "youtube", "spotify", "tiktok", "instagram", "whatsapp", "telegram", "discord", "github", "chatgpt", "claude", "gemini", "gmail", "drive", "docs", "calendar", "weather", "wallet", "health", "home", "flashlight", "brightness", "shortcut"]
        request = req
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buf, _ in req.append(buf) }
        audio.prepare()
        do { try audio.start() } catch { fail("microphone failed"); return }
        listening = true
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.wakeEnabled else { return }
                guard !self.speaking, Date() > self.ignoreUntil else { return }
                if let result {
                    let raw = result.bestTranscription.formattedString
                    let t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                    if self.isSelfEcho(t) { return }
                    self.heard = raw
                    self.handle(t, final: result.isFinal)
                } else if error != nil, !self.speaking {
                    self.restart(after: 0.8)
                }
            }
        }
    }

    private func isSelfEcho(_ t: String) -> Bool {
        let own = ["i heard", "try help", "yes ghostmox", "listening for hey dyve", "tap mic say", "say something first"]
        if own.contains(where: { t.contains($0) }) { return true }
        return !lastSpoken.isEmpty && t.count > 8 && lastSpoken.contains(t)
    }

    private func wakeTail(_ t: String) -> String? {
        for w in ["hey dyve", "hey dive", "hey dave", "a dyve"] {
            if let r = t.range(of: w) {
                return String(t[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
            }
        }
        return nil
    }

    private func isImmediateCommand(_ cmd: String) -> Bool { let apps: Set<String> = ["youtube","spotify","tiktok","instagram","roblox","whatsapp","telegram","discord","x","twitter","github","chatgpt","chat gpt","openai","claude","gemini","gmail","google mail","drive","google drive","docs","google docs","calendar","google calendar","weather","wallet","apple wallet","health","apple health","home","apple home","safari","settings","messages","maps","photos","notes","clock","files","music","camera","mail","app store","shortcuts"]; if cmd.hasPrefix("open ") { return apps.contains(String(cmd.dropFirst(5))) }; if cmd.hasPrefix("launch ") { return apps.contains(String(cmd.dropFirst(7))) }; return cmd.contains("flashlight") || cmd.contains("torch") || cmd == "what time is it" || cmd == "help" }; private func handle(_ t: String, final: Bool) {
        if let tail = wakeTail(t) {
            if tail.isEmpty { if !armed { armed = true; reply = "yes ghostmox" } } else if isImmediateCommand(tail) { armed = false; if lastWakeCommand != tail || Date().timeIntervalSince(lastWakeAt) > 3 { lastWakeCommand = tail; lastWakeAt = Date(); run(tail) }; return }
            guard final else { return }
            if tail.isEmpty { speak("yes ghostmox") } else { armed = false; if lastWakeCommand != tail || Date().timeIntervalSince(lastWakeAt) > 3 { lastWakeCommand = tail; lastWakeAt = Date(); run(tail) } }
        } else if armed, isImmediateCommand(t) { armed = false; if lastWakeCommand != t || Date().timeIntervalSince(lastWakeAt) > 3 { lastWakeCommand = t; lastWakeAt = Date(); run(t) } } else if armed, final {
            armed = false
            run(t)
        } else if final, !speaking {
            restart(after: 0.4)
        }
    }

    private func restart(after delay: Double) {
        guard wakeEnabled, !speaking else { return }
        restartWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.begin() }
        restartWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    func speak(_ s: String) {
        reply = s
        lastSpoken = s.lowercased()
        log.insert(s, at: 0)
        if log.count > 20 { log.removeLast() }
        // Pause recognition until speech finishes (delegate resumes it).
        speaking = true; listening = false
        restartWork?.cancel(); restartWork = nil
        pauseRecognition()
        ignoreUntil = .distantFuture
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        let u = AVSpeechUtterance(string: s)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        u.rate = 0.52
        synth.speak(u)
    }

    private func speechEnded(_ text: String) {
        guard speaking, text.lowercased() == lastSpoken else { return }
        speaking = false
        ignoreUntil = Date().addingTimeInterval(0.9)
        if wakeEnabled { listening = true; restart(after: 0.45) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let text = utterance.speechString
        Task { @MainActor in self.speechEnded(text) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let text = utterance.speechString
        Task { @MainActor in self.speechEnded(text) }
    }

    // url may be "scheme://|https://fallback" for apps whose scheme is
    // best-effort; the web fallback opens the app or its site.
    private func open(_ url: String, _ label: String) {
        let parts = url.split(separator: "|").map(String.init)
        guard let first = parts.first, let u = URL(string: first) else { speak("bad url"); return }
        UIApplication.shared.open(u, options: [:]) { [weak self] ok in
            DispatchQueue.main.async {
                guard let self else { return }
                if ok { self.speak("opening \(label)") }
                else if parts.count > 1, let f = URL(string: parts[1]) {
                    UIApplication.shared.open(f)
                    self.speak("opening \(label)")
                } else { self.speak("could not open \(label)") }
            }
        }
    }

    func run(_ raw: String) {
        var cmd = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        if cmd.hasPrefix("hey dyve ") { cmd = String(cmd.dropFirst(9)) }
        if isSelfEcho(cmd) { return }
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s }
        if cmd.hasPrefix("open ") || cmd.hasPrefix("launch ") {
            let name = cmd.replacingOccurrences(of: "open ", with: "").replacingOccurrences(of: "launch ", with: "")
            let apps: [String: String] = [
                "youtube": "youtube://|https://www.youtube.com",
                "spotify": "spotify://|https://open.spotify.com",
                "tiktok": "snssdk1233://|https://www.tiktok.com",
                "instagram": "instagram://|https://www.instagram.com",
                "roblox": "roblox://|https://www.roblox.com",
                "whatsapp": "whatsapp://|https://wa.me",
                "telegram": "tg://|https://t.me",
                "discord": "discord://|https://discord.com/app",
                "x": "twitter://|https://x.com",
                "twitter": "twitter://|https://x.com",
                "github": "github://|https://github.com",
                "chatgpt": "chatgpt://|https://chatgpt.com",
                "chat gpt": "chatgpt://|https://chatgpt.com",
                "openai": "chatgpt://|https://chatgpt.com",
                "claude": "claude://|https://claude.ai",
                "gemini": "googlegemini://|https://gemini.google.com/app",
                "gmail": "googlegmail://|https://mail.google.com",
                "google mail": "googlegmail://|https://mail.google.com",
                "drive": "googledrive://|https://drive.google.com",
                "google drive": "googledrive://|https://drive.google.com",
                "docs": "googledocs://|https://docs.google.com",
                "google docs": "googledocs://|https://docs.google.com",
                "calendar": "calshow://",
                "google calendar": "googlecalendar://|https://calendar.google.com",
                "weather": "weather://",
                "wallet": "shoebox://",
                "apple wallet": "shoebox://",
                "health": "x-apple-health://",
                "apple health": "x-apple-health://",
                "home": "com.apple.home://|App-Prefs:",
                "apple home": "com.apple.home://|App-Prefs:",
                "safari": "https://duckduckgo.com",
                "settings": "App-Prefs:",
                "messages": "sms:",
                "maps": "maps://",
                "photos": "photos-redirect://",
                "notes": "mobilenotes://",
                "clock": "clock-alarm://",
                "files": "shareddocuments://",
                "music": "music://",
                "camera": "camera://",
                "mail": "mailto:",
                "app store": "itms-apps://",
                "shortcuts": "shortcuts://",
            ]
            if let u = apps[name] { open(u, name) }
            else { speak("i heard \(cmd). try help") }
        } else if cmd.hasPrefix("run shortcut ") {
            let name = String(cmd.dropFirst(13))
            open("shortcuts://run-shortcut?name=\(enc(name))", "shortcut \(name)")
        } else if cmd.hasPrefix("search ") {
            open("https://duckduckgo.com/?q=\(enc(String(cmd.dropFirst(7))))", "search")
        } else if cmd.hasPrefix("say ") {
            speak(String(cmd.dropFirst(4)))
        } else if cmd.contains("flashlight") || cmd.contains("torch") {
            torch(on: !cmd.contains("off"))
        } else if cmd.contains("brightness") {
            let up = cmd.contains("up") || cmd.contains("max") || cmd.contains("full")
            UIScreen.main.brightness = up ? 1.0 : 0.25
            speak(up ? "brightness max" : "brightness low")
        } else if cmd.hasPrefix("copy ") {
            UIPasteboard.general.string = String(cmd.dropFirst(5))
            speak("copied")
        } else if cmd.contains("what time") || cmd == "time" {
            let f = DateFormatter(); f.timeStyle = .short
            speak("it is \(f.string(from: Date()))")
        } else if cmd.contains("what day") || cmd.contains("date") {
            let f = DateFormatter(); f.dateStyle = .full
            speak(f.string(from: Date()))
        } else if cmd.contains("battery") {
            UIDevice.current.isBatteryMonitoringEnabled = true
            speak("battery \(Int(UIDevice.current.batteryLevel * 100)) percent")
        } else if cmd.contains("hello") || cmd.contains("hi dyve") {
            speak("hello ghostmox")
        } else if cmd == "help" {
            speak("try: hey dyve open youtube, hey dyve then a command, open whatsapp, open telegram, open discord, open x, open github, open chatgpt, open claude, open gemini, open gmail, open drive, open docs, open calendar, open weather, open wallet, open health, open home, search cats, flashlight on, what time is it, run shortcut name")
        } else if cmd.isEmpty {
            speak("say something first")
        } else {
            speak("i heard \(cmd). try help")
        }
    }

    private func torch(on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            speak("no flashlight here"); return
        }
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
            speak(on ? "flashlight on" : "flashlight off")
        } catch { speak("torch failed") }
    }
}

enum DyveMode: String, CaseIterable { case text = "Text"; case dyving = "Dyving" }; struct ContentView: View {
    @StateObject private var dyve = Dyve()
    @State private var typed = ""
    @State private var mode: DyveMode = .text; @State private var pulse = false
    @State private var spin = false
    private let blue = Color(red: 0.15, green: 0.55, blue: 1.0)
    private let chips: [(String, String, String)] = [
        ("YouTube", "play.rectangle", "open youtube"),
        ("WhatsApp", "message", "open whatsapp"),
        ("Telegram", "paperplane", "open telegram"),
        ("Discord", "bubble.left.and.bubble.right", "open discord"),
        ("X", "at", "open x"),
        ("GitHub", "chevron.left.forwardslash.chevron.right", "open github"),
        ("ChatGPT", "sparkles", "open chatgpt"),
        ("Claude", "asterisk", "open claude"),
        ("Gemini", "wand.and.stars", "open gemini"),
        ("Gmail", "envelope", "open gmail"),
        ("Drive", "folder", "open drive"),
        ("Docs", "doc.text", "open docs"),
        ("Calendar", "calendar", "open calendar"),
        ("Weather", "cloud.sun", "open weather"),
        ("Wallet", "wallet.pass", "open wallet"),
        ("Health", "heart", "open health"),
        ("Home", "house", "open home"),
        ("Flashlight", "flashlight.on.fill", "flashlight on"),
        ("Search cats", "magnifyingglass", "search cats"),
        ("Time", "clock", "what time is it"),
        ("Battery", "battery.75percent", "battery"),
        ("Help", "questionmark.circle", "help"),
    ]
    private var status: String {
        if dyve.speaking { return "SPEAKING - RECOGNITION PAUSED" }
        if dyve.armed { return "ARMED - SAY A COMMAND" }
        if dyve.listening { return "LISTENING FOR HEY DYVE" }
        return mode == .text ? "TEXT MODE - TYPE A COMMAND" : "DYVING MODE - TAP THE MIC FOR HEY DYVE"
    }
    var body: some View {
        ZStack {
            Color.white.ignoresSafeArea()
            LinearGradient(colors: [Color(red: 0.62, green: 0.85, blue: 1), Color(red: 0.88, green: 0.95, blue: 1), .white, Color(red: 0.9, green: 0.96, blue: 1)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(); RadialGradient(colors: [blue.opacity(0.28), .clear], center: .top, startRadius: 10, endRadius: 380).ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 24) {
                    orb; header; modePicker; statusPill; VStack(spacing: 18) { transcriptCard; chipGrid; logList; if mode == .dyving { micRing } else { typedRow } }.padding(18).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 32)).overlay(RoundedRectangle(cornerRadius: 32).stroke(.white.opacity(0.14), lineWidth: 1))
                    Text(mode == .dyving ? "DYVING: hey dyve open youtube - hey dyve (then a command) - open whatsapp - search cats" : "TEXT: open youtube - open whatsapp - search cats - flashlight on - what time is it")
                        .font(.caption2).foregroundStyle(blue.opacity(0.8)).multilineTextAlignment(.center)
                    Text("dyveios opens apps directly - no shortcut fallback for app opening. ios blocks normal apps from tapping inside other apps.")
                        .font(.caption2).foregroundStyle(blue.opacity(0.75)).multilineTextAlignment(.center)
                }
                .padding(.horizontal, 22).padding(.top, 28).padding(.bottom, 36)
            }
        }
        .preferredColorScheme(.light).onChange(of: mode) { _, newMode in if newMode == .dyving { dyve.start() } else { dyve.stop(); dyve.reply = "text mode - type a command below" } }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { pulse = true }
            withAnimation(.linear(duration: 16).repeatForever(autoreverses: false)) { spin = true }
        }
    }
    private var modePicker: some View { VStack(spacing: 8) { Picker("Mode", selection: $mode) { Text("Text").tag(DyveMode.text); Text("Dyving").tag(DyveMode.dyving) }.pickerStyle(.segmented).tint(blue).padding(4).background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(blue.opacity(0.55), lineWidth: 1)); Text(mode == .text ? "TEXT MODE - TYPE COMMANDS, MIC OFF" : "DYVING MODE - MIC + HEY DYVE WAKE").font(.caption2.weight(.semibold)).tracking(2).foregroundStyle(mode == .dyving ? blue : Color(red: 0.02, green: 0.12, blue: 0.35).opacity(0.7)) } }; private var header: some View {
        VStack(spacing: 6) {
            Text("Welcome to DyveIOS").font(.system(size: 30, weight: .semibold, design: .rounded)).tracking(0.5).foregroundStyle(Color(red: 0.02, green: 0.12, blue: 0.35))
            Text("DYVE - TEXT BY DEFAULT - DYVING FOR VOICE").font(.caption2.weight(.medium)).tracking(4).foregroundStyle(blue)
        }
    }
    private var orb: some View {
        let active = dyve.listening || dyve.armed || dyve.speaking
        return ZStack {
            Circle().fill(blue.opacity(active ? 0.35 : 0.18)).frame(width: 210, height: 210).blur(radius: 46).scaleEffect(pulse ? 1.08 : 0.94)
            Circle().stroke(blue.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 9])).frame(width: 196, height: 196).rotationEffect(.degrees(spin ? 360 : 0))
            Circle().stroke(.white.opacity(0.14), lineWidth: 1).frame(width: 164, height: 164)
            ForEach(0..<8, id: \.self) { i in Capsule().fill(LinearGradient(colors: [.white, Color(red: 0.55, green: 0.82, blue: 1), Color(red: 0.62, green: 0.5, blue: 1)], startPoint: .top, endPoint: .bottom)).frame(width: 36, height: 96).offset(y: -60).rotationEffect(.degrees(Double(i) * 45 + (spin ? 24 : 0))).blur(radius: 1).opacity(active ? 0.95 : 0.8) }; Circle().fill(RadialGradient(colors: [.white, Color(red: 0.45, green: 0.8, blue: 1), blue], center: .init(x: 0.38, y: 0.34), startRadius: 4, endRadius: 96))
                .frame(width: 138, height: 138).shadow(color: blue.opacity(active ? 0.95 : 0.55), radius: active ? 42 : 24).scaleEffect(pulse ? 1.035 : 0.985)
            Image(systemName: "star.fill").font(.system(size: 46, weight: .light)).foregroundStyle(.white).shadow(color: .white.opacity(0.9), radius: 12)
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(.white.opacity(0.85)).frame(width: 4, height: 4)
                    .offset(x: [74, -82, 58][i], y: [-58, 34, 78][i]).opacity(pulse ? 1 : 0.35)
            }
        }.frame(height: 224).animation(.easeInOut(duration: 0.35), value: active)
    }
    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle().fill(dyve.speaking ? .white : blue).frame(width: 7, height: 7).shadow(color: blue, radius: 6).opacity(pulse ? 1 : 0.4)
            Text(status).font(.caption2.weight(.semibold)).tracking(2.2).foregroundStyle(Color(red: 0.02, green: 0.12, blue: 0.35))
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(.white.opacity(0.7), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 1))
    }
    private var micRing: some View {
        let on = dyve.listening || dyve.armed || dyve.speaking
        return VStack(spacing: 10) {
            Button { dyve.toggle() } label: {
                ZStack {
                    Circle().stroke(blue.opacity(on ? 0.9 : 0.35), lineWidth: 2).frame(width: 92, height: 92).shadow(color: blue.opacity(on ? 0.8 : 0.25), radius: on ? 20 : 8)
                    Circle().fill(.white.opacity(0.04)).frame(width: 76, height: 76)
                    Image(systemName: dyve.speaking ? "waveform" : (on ? "stop.fill" : "mic.fill"))
                        .font(.system(size: 30, weight: .light)).foregroundStyle(.white)
                }
            }.buttonStyle(.plain).accessibilityLabel(on ? "Stop wake word" : "Start wake word")
            Text(on ? "tap stop to disable wake word" : "tap mic say hey dyve open youtube")
                .font(.caption).foregroundStyle(.white.opacity(0.45))
        }
    }
    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("HEARD").font(.caption2.weight(.semibold)).tracking(3).foregroundStyle(.white.opacity(0.4))
            Text(dyve.heard.isEmpty ? "-" : dyve.heard).font(.body.weight(.light)).foregroundStyle(.white.opacity(0.75))
            Text("DYVE").font(.caption2.weight(.semibold)).tracking(3).foregroundStyle(blue)
            Text(dyve.reply).font(.title3.weight(.light)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.09), lineWidth: 1))
    }
    private var chipGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("COMMANDS").font(.caption2.weight(.semibold)).tracking(4).foregroundStyle(.white.opacity(0.4))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
                ForEach(chips, id: \.0) { chip in
                    Button { dyve.run(chip.2) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: chip.1).font(.footnote).foregroundStyle(blue)
                            Text(chip.0).font(.subheadline.weight(.light)).foregroundStyle(.white).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(.white.opacity(0.045), in: Capsule())
                        .overlay(Capsule().stroke(blue.opacity(0.28), lineWidth: 1))
                    }.buttonStyle(.plain)
                }
            }
        }
    }
    private var typedRow: some View {
        HStack(spacing: 10) {
            TextField("type a command: open youtube", text: $typed)
                .textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 13)
                .background(.white.opacity(0.05), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.1), lineWidth: 1))
                .onSubmit(runTyped)
            Button(action: runTyped) {
                Image(systemName: "arrow.up").font(.headline.weight(.semibold)).foregroundStyle(.black)
                    .frame(width: 46, height: 46).background(blue, in: Circle()).shadow(color: blue.opacity(0.6), radius: 12)
            }.buttonStyle(.plain).accessibilityLabel("Run typed command")
        }
    }
    private func runTyped() {
        let c = typed.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return }
        typed = ""
        dyve.run(c)
    }
    @ViewBuilder private var logList: some View {
        if !dyve.log.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text("RECENT").font(.caption2.weight(.semibold)).tracking(4).foregroundStyle(.white.opacity(0.4))
                ForEach(Array(dyve.log.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 8) {
                        Circle().fill(blue.opacity(0.7)).frame(width: 4, height: 4)
                        Text(entry).font(.footnote.weight(.light)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
