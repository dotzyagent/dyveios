import SwiftUI
import Speech
import AVFoundation
import UIKit

// Dyve v0.7 (build 7) - language detect it/en, debounced partials - italiano it-IT + English fallback commands - "hey dyve" wake word while the app is open.
// Tap mic to start wake listening, tap again to stop. Recognition
// restarts continuously: a partial containing "hey dyve" arms Dyve,
// a final with a command after the wake phrase runs it, and a bare
// "hey dyve" replies "sì, ti ascolto" and runs the next final command.
// Self-hearing fix: recognition is paused while Dyve speaks and only
// resumes after speech finishes (plus a short echo guard). Transcripts
// containing Dyve's own phrases ("i heard", "try help", ...) are ignored,
// so Dyve can never hear itself and loop.
@MainActor final class Dyve: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var heard = ""; @Published var debug = ""
    @Published var reply = "modalità testo - scrivi un comando qui sotto (es. apri whatsapp)"
    @Published var listening = false
    @Published var armed = false; private var lastWakeCommand = ""; private var lastWakeAt = Date.distantPast
    @Published var speaking = false
    @Published var log: [String] = []
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "it-IT")) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let audio = AVAudioEngine()
    private let synth = AVSpeechSynthesizer()
    private var wakeEnabled = false
    private var restartWork: DispatchWorkItem?
    private var ignoreUntil = Date.distantPast
    private var lastSpoken = "";    private var lang = "it";    private var pendingWork: DispatchWorkItem?;    private var pendingCommand = ""

    override init() {
        super.init()
        synth.delegate = self
    }

    func toggle() { (wakeEnabled || speaking) ? stop() : start() }

    func start() {
        wakeEnabled = true; armed = false; listening = false; pendingWork?.cancel(); pendingCommand = ""
        reply = lang == "en" ? "checking voice and microphone permission" : "controllo permessi voce e microfono"; debug = "dyving: auth=\(SFSpeechRecognizer.authorizationStatus().rawValue) mic=\(AVAudioSession.sharedInstance().recordPermission.rawValue)"
        SFSpeechRecognizer.requestAuthorization { [weak self] st in
            DispatchQueue.main.async {
                guard let self, self.wakeEnabled else { return }
                if st != .authorized { self.fail(self.lang == "en" ? "speech permission denied - enable Speech Recognition in Settings" : "permesso riconoscimento vocale negato - attivalo in Impostazioni"); return }
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    DispatchQueue.main.async {
                        guard self.wakeEnabled else { return }
                        ok ? self.begin() : self.fail(self.lang == "en" ? "microphone permission denied - enable Microphone in Settings" : "permesso microfono negato - attivalo in Impostazioni")
                    }
                }
            }
        }
    }

    func stop() {
        wakeEnabled = false; armed = false; listening = false
        speaking = false; lastSpoken = ""
        synth.stopSpeaking(at: .immediate)
        restartWork?.cancel(); restartWork = nil; pendingWork?.cancel(); pendingCommand = ""
        pauseRecognition()
        reply = ""; debug = ""
    }

    private func fail(_ m: String) { wakeEnabled = false; listening = false; reply = m; debug = "error: \(m)" }

    private func pauseRecognition() {
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
    }

    private func begin() {
        guard wakeEnabled, !speaking, !synth.isSpeaking else { return }; guard SFSpeechRecognizer.authorizationStatus() == .authorized, AVAudioSession.sharedInstance().recordPermission == .granted else { fail(lang == "en" ? "voice or microphone permission missing - enable it in Settings" : "permesso voce o microfono mancante - attivalo in Impostazioni"); return }
        pauseRecognition()
        let session = AVAudioSession.sharedInstance()
        do { try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers, .allowBluetooth]); try session.setActive(true) } catch { fail("audio session: \(error.localizedDescription)"); return }
        
        guard let recognizer, recognizer.isAvailable else { fail("riconoscimento vocale non disponibile"); return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.contextualStrings = ["dyve", "ehi dyve", "ciao dyve", "hey dyve", "apri", "avvia", "lancia", "vai a", "apri whatsapp", "avvia whatsapp", "lancia whatsapp", "che ore sono", "che giorno è", "batteria", "aiuto", "fermati", "open", "launch", "start", "ghostmox", "youtube", "spotify", "tiktok", "instagram", "whatsapp", "telegram", "discord", "github", "chatgpt", "claude", "gemini", "gmail", "drive", "docs", "calendar", "weather", "wallet", "health", "home", "flashlight", "brightness", "shortcut"]
        request = req
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0); guard format.sampleRate > 0 else { fail("formato del microfono non disponibile"); return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buf, _ in req.append(buf) }
        audio.prepare()
        do { try audio.start() } catch { fail("microfono non avviato"); return }
        listening = true
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.wakeEnabled else { return }
                guard !self.speaking, Date() > self.ignoreUntil else { return }
                if let result {
                    let raw = result.bestTranscription.formattedString
                    let t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                    if self.isSelfEcho(t) { return }
                    self.heard = raw; self.debug = "sentito: \(raw)"
                    self.handle(t, final: result.isFinal)
                } else if let error, !self.speaking { self.debug = "errore di riconoscimento: \(error.localizedDescription)";
                    self.restart(after: 0.8)
                }
            }
        }
    }

    private func isSelfEcho(_ t: String) -> Bool {
        let own = ["i heard", "try help", "sì, ti ascolto", "listening for hey dyve", "tap mic say", "say something first", "ho sentito", "prova a dire aiuto", "in ascolto", "di prima qualcosa", "apro", "sono le", "oggi è", "batteria al", "torcia accesa", "luminosità"]
        if own.contains(where: { t.contains($0) }) { return true }
        return !lastSpoken.isEmpty && t.count > 8 && lastSpoken.contains(t)
    }

    private func wakeTail(_ t: String) -> String? {
        for w in ["ehi dyve", "ciao dyve", "ei dyve", "hey dyve", "hey dive", "hey dave", "hey diva", "hi dyve", "a dyve", "hey dyv"] {
            if let r = t.range(of: w) {
                return String(t[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
            }
        }
        return nil
    }

    private func normalize(_ raw: String) -> String { var s = raw.lowercased(); s = s.replacingOccurrences(of: "’", with: ""); s = s.replacingOccurrences(of: "'", with: ""); s = String(s.map { $0.isLetter || $0.isNumber || $0 == " " ? $0 : " " }); let map = ["uatsapp":"whatsapp", "uozzap":"whatsapp", "messaggi":"messages", "foto":"photos", "fotocamera":"camera", "impostazioni":"settings", "mappe":"maps", "musica":"music", "orologio":"clock", "calendario":"calendar", "meteo":"weather", "telefono":"phone", "posta":"mail", "whats app": "whatsapp", "what sap": "whatsapp", "you tube": "youtube", "tik tok": "tiktok", "insta gram": "instagram", "tele gram": "telegram", "git hub": "github", "chat g p t": "chatgpt", "appstore": "app store", "open up": "open", "please": ""]; for (k, v) in map { s = s.replacingOccurrences(of: k, with: v) }; var words = s.split(separator: " ").map(String.init); while words.count > 1, ["o", "oh", "eh", "ehm", "uhm", "mm"].contains(words[0]) { words.removeFirst() }; if words.count > 1, ["a", "e", "the"].contains(words[0]), ["apri", "avvia", "lancia", "vai", "open", "launch", "start", "go"].contains(words[1]) { words.removeFirst() }; if words.count > 2, words[1] == "the" { words.remove(at: 1) }; if words.last == "app", words.count > 1 { words.removeLast() }; return words.joined(separator: " ") }; private func isImmediateCommand(_ cmd: String) -> Bool { let cmd = normalize(cmd); let apps: Set<String> = ["youtube","spotify","tiktok","instagram","roblox","whatsapp","telegram","discord","x","twitter","github","chatgpt","chat gpt","openai","claude","gemini","gmail","google mail","drive","google drive","docs","google docs","calendar","google calendar","weather","wallet","apple wallet","health","apple health","home","apple home","safari","settings","messages","maps","photos","notes","clock","files","music","camera","mail","app store","shortcuts"]; for verb in ["apri ", "avvia ", "lancia ", "vai a ", "open ", "launch ", "start ", "go to "] where cmd.hasPrefix(verb) { return apps.contains(normalize(String(cmd.dropFirst(verb.count)))) }; return cmd.contains("torcia") || cmd.contains("flashlight") || cmd.contains("torch") || cmd.contains("che ore") || cmd == "what time is it" || cmd == "aiuto" || cmd == "help" || cmd.contains("batteria") || cmd.contains("battery") }; 
    
    private func detectLang(_ cmd: String) {         let words = Set(cmd.split(separator: " ").map(String.init)); let itWords: Set<String> = ["apri", "avvia", "lancia", "vai", "che", "ore", "ora", "giorno", "oggi", "batteria", "torcia", "aiuto", "ciao", "buongiorno", "fermati", "ferma", "basta", "cerca", "copia", "scorciatoia", "luminosità", "messaggi", "foto", "impostazioni", "mappe", "musica", "ehi", "dimmi", "accendi", "spegni", "favore"]; let enWords: Set<String> = ["open", "launch", "start", "go", "what", "time", "day", "today", "battery", "flashlight", "torch", "help", "hello", "hi", "hey", "stop", "search", "copy", "shortcut", "brightness", "messages", "photos", "settings", "maps", "music", "please", "tell", "turn"]; let itScore = words.intersection(itWords).count + (cmd.hasPrefix("ehi ") || cmd.hasPrefix("ciao ") ? 2 : 0); let enScore = words.intersection(enWords).count + (cmd.hasPrefix("hey ") || cmd.hasPrefix("hi ") ? 2 : 0); if itScore > enScore { lang = "it" } else if enScore > itScore { lang = "en" }     }     
private func schedule(_ cmd: String, final: Bool) {         let cmd = normalize(cmd); if cmd.isEmpty { return }
                                                   detectLang(cmd); pendingCommand = cmd; pendingWork?.cancel(); debug = final ? "finale, attendo: \(cmd)" : "parziale, attendo finale: \(cmd)"; let work = DispatchWorkItem { [weak self] in guard let self, self.pendingCommand == cmd else { return }; self.pendingCommand = ""; self.execute(cmd) }; pendingWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + (final ? 0.9 : 1.8), execute: work)     }     
private func handle(_ t: String, final: Bool) {
        let t = normalize(t); if t.isEmpty { return }
    detectLang(t); if let tail = wakeTail(t) { if tail.isEmpty { if final { armed = true; speak(lang == "en" ? "yes, I'm listening" : "sì, ti ascolto") } else if !armed { armed = true; reply = lang == "en" ? "yes, I'm listening" : "sì, ti ascolto"; debug = "sentito: \(t)" } } else { armed = false; schedule(tail, final: final) }; return 
                                              } } else { armed = false; schedule(tail, final: final); return }; }; if armed { if isImmediateCommand(t) || final { armed = false; schedule(t, final: final); return } }
                                              if isImmediateCommand(t) { schedule(t, final: final); return }; if final, t.hasPrefix("open ") || t.hasPrefix("launch ") || t.hasPrefix("search ") || t.hasPrefix("run shortcut ") { schedule(t, final: final); return }; if final { restart(after: 1.2) } }; 
    
    
    
    private func execute(_ cmd: String) { let c = normalize(cmd); if lastWakeCommand == c, Date().timeIntervalSince(lastWakeAt) <= 3 { return }; lastWakeCommand = c; lastWakeAt = Date(); debug = "run: \(c)"; run(c) }; 
    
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
        restartWork?.cancel(); restartWork = nil; pendingWork?.cancel(); pendingCommand = ""
        pauseRecognition()
        ignoreUntil = .distantFuture; DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.speechEnded(s) }
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers]); try? AVAudioSession.sharedInstance().setActive(true); let u = AVSpeechUtterance(string: s)
        u.voice = AVSpeechSynthesisVoice(language: lang == "en" ? "en-US" : "it-IT") ?? AVSpeechSynthesisVoice(language: lang == "en" ? "it-IT" : "en-US")
        u.rate = 0.52
        synth.speak(u)
    }

    private func speechEnded(_ text: String) {
        guard speaking, text.lowercased() == lastSpoken else { return }
        speaking = false
        ignoreUntil = Date().addingTimeInterval(0.9)
        if wakeEnabled { listening = false; debug = "dyving: restarting"; restart(after: 0.45) }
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
    private func open(_ url: String, _ label: String) { let parts = url.split(separator: "|").map(String.init); guard let first = parts.first, let u = URL(string: first) else { debug = "error: bad url \(url)"; speak("bad url"); return }; debug = "opening \(label): \(first)"; let fallback: () -> Void = { [weak self] in guard let self else { return }; if parts.count > 1, let f = URL(string: parts[1]) { self.debug = "fallback: \(parts[1])"; UIApplication.shared.open(f, options: [:]) { ok in DispatchQueue.main.async { self.debug = ok ? "opened \(label) via fallback" : "could not open \(label)"; self.speak(ok ? "opening \(label)" : "could not open \(label)") } } } else { self.debug = "could not open \(label)"; self.speak("could not open \(label)") } }; if parts.count > 1, u.scheme != "https", u.scheme != "http", !UIApplication.shared.canOpenURL(u) { fallback(); return }; UIApplication.shared.open(u, options: [:]) { [weak self] ok in DispatchQueue.main.async { guard let self else { return }; if ok { self.debug = "opened \(label)"; self.speak("opening \(label)") } else { self.debug = "scheme failed: \(first)"; fallback() } } } }; func run(_ raw: String) {
        var cmd = normalize(raw); detectLang(cmd)
        for w in ["ehi dyve ", "ciao dyve ", "ei dyve ", "hey dyve ", "hi dyve "] where cmd.hasPrefix(w) { cmd = String(cmd.dropFirst(w.count)); break }
        if isSelfEcho(cmd) { return }
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s }
        if ["fermati", "ferma", "basta", "annulla", "stop", "quit", "cancel"].contains(cmd) { stop(); speak(lang == "en" ? "stopped" : "fermato"); return }; let verbs = ["apri ", "avvia ", "lancia ", "vai a ", "vai su ", "accedi a ", "mostrami ", "open ", "launch ", "start ", "go to ", "show me "]; if let verb = verbs.first(where: { cmd.hasPrefix($0) }) {
            let name = normalize(String(cmd.dropFirst(verb.count)))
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
            else { speak(lang == "en" ? "I heard \(cmd). Try saying help" : "ho sentito \(cmd). prova a dire aiuto") }
        } else if cmd.hasPrefix("run shortcut ") || cmd.hasPrefix("esegui scorciatoia ") || cmd.hasPrefix("scorciatoia ") {
            let name = String(cmd.dropFirst(cmd.hasPrefix("run shortcut ") ? 13 : cmd.hasPrefix("esegui scorciatoia ") ? 19 : 12))
            open("shortcuts://run-shortcut?name=\(enc(name))", "scorciatoia \(name)")
        } else if cmd.hasPrefix("search ") || cmd.hasPrefix("cerca ") {
            open("https://duckduckgo.com/?q=\(enc(String(cmd.dropFirst(cmd.hasPrefix("cerca ") ? 6 : 7))))", "ricerca")
        } else if cmd.hasPrefix("say ") || cmd.hasPrefix("di ") || cmd.hasPrefix("dì ") || cmd.hasPrefix("ripeti ") {
            speak(String(cmd.dropFirst(cmd.hasPrefix("ripeti ") ? 7 : cmd.hasPrefix("say ") ? 4 : 3)))
        } else if cmd.contains("torcia") || cmd.contains("flashlight") || cmd.contains("torch") {
            torch(on: !cmd.contains("off") && !cmd.contains("spegni"))
        } else if cmd.contains("luminosità") || cmd.contains("luminosita") || cmd.contains("brightness") {
            let up = cmd.contains("su") || cmd.contains("massima") || cmd.contains("up") || cmd.contains("max") || cmd.contains("full")
            UIScreen.main.brightness = up ? 1.0 : 0.25
            speak(lang == "en" ? (up ? "brightness max" : "brightness low") : (up ? "luminosità massima" : "luminosità bassa"))
        } else if cmd.hasPrefix("copy ") || cmd.hasPrefix("copia ") {
            UIPasteboard.general.string = String(cmd.dropFirst(cmd.hasPrefix("copia ") ? 6 : 5))
            speak(lang == "en" ? "copied" : "copiato")
        } else if cmd.contains("che ore") || cmd.contains("che ora") || cmd == "ora" || cmd.contains("what time") || cmd == "time" {
            let f = DateFormatter(); f.locale = Locale(identifier: lang == "en" ? "en_US" : "it_IT"); f.timeStyle = .short
            speak(lang == "en" ? "it is \(f.string(from: Date()))" : "sono le \(f.string(from: Date()))")
        } else if cmd.contains("che giorno") || cmd.contains("che data") || cmd.contains("oggi") || cmd.contains("what day") || cmd.contains("date") {
            let f = DateFormatter(); f.locale = Locale(identifier: lang == "en" ? "en_US" : "it_IT"); f.dateStyle = .full
            speak(lang == "en" ? "today is \(f.string(from: Date()))" : "oggi è \(f.string(from: Date()))")
        } else if cmd.contains("batteria") || cmd.contains("battery") {
            UIDevice.current.isBatteryMonitoringEnabled = true
            speak(UIDevice.current.batteryLevel < 0 ? (lang == "en" ? "battery unavailable" : "batteria non disponibile") : (lang == "en" ? "battery \(Int(UIDevice.current.batteryLevel * 100)) percent" : "batteria al \(Int(UIDevice.current.batteryLevel * 100)) per cento"))
        } else if cmd.contains("ciao") || cmd.contains("buongiorno") || cmd.contains("hello") || cmd.contains("hi dyve") {
            speak(lang == "en" ? "hello ghostmox" : "ciao ghostmox")
        } else if cmd == "aiuto" || cmd == "help" || cmd.contains("cosa puoi fare") || cmd == "comandi" {
            speak(lang == "en" ? "try: hey dyve open youtube, launch whatsapp, what time is it, battery, flashlight, help. Italian works too: apri whatsapp, che ore sono, aiuto. Also: ehi dyve apri youtube," : "prova: ehi dyve apri youtube, avvia whatsapp, lancia telegram, apri discord, che ore sono, che giorno è, batteria, torcia, aiuto. Funziona anche in inglese: open whatsapp, open telegram, open discord, open x, open github, open chatgpt, open claude, open gemi hey dyve then a command, open whatsapp, open telegram, open discord, open x, open github, open chatgpt, open claude, open gemini, open gmail, open drive, open docs, open calendar, open weather, open wallet, open health, open home, search cats, flashlight on, what time is it, run shortcut name")
        } else if cmd.isEmpty {
            speak(lang == "en" ? "say something first, for example open whatsapp" : "di prima qualcosa, ad esempio apri whatsapp")
        } else {
            speak("ho sentito \(cmd). prova a dire aiuto")
        }
    }

    private func torch(on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            speak(lang == "en" ? "no flashlight here" : "qui non c'è la torcia"); return
        }
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
            speak(lang == "en" ? (on ? "flashlight on" : "flashlight off") : (on ? "torcia accesa" : "torcia spenta"))
        } catch { speak(lang == "en" ? "torch failed" : "torcia non disponibile") }
    }
}

enum DyveMode: String, CaseIterable { case text = "Testo"; case dyving = "Dyving" }; struct ContentView: View {
    @StateObject private var dyve = Dyve()
    @State private var typed = ""
    @State private var mode: DyveMode = .text; @State private var pulse = false
    @State private var spin = false
    private let blue = Color(red: 0.15, green: 0.55, blue: 1.0)
    var body: some View {
        ZStack {
            Color.white.ignoresSafeArea()
            LinearGradient(colors: [Color(red: 0.62, green: 0.85, blue: 1), Color(red: 0.88, green: 0.95, blue: 1), .white, Color(red: 0.9, green: 0.96, blue: 1)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(); RadialGradient(colors: [blue.opacity(0.28), .clear], center: .top, startRadius: 10, endRadius: 380).ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 24) {
                    orb; header; modePicker; VStack(spacing: 18) { if mode == .dyving { micRing } else { typedRow } }.padding(18).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 32)).overlay(RoundedRectangle(cornerRadius: 32).stroke(.white.opacity(0.14), lineWidth: 1))
                    
                    
                }
                .padding(.horizontal, 22).padding(.top, 28).padding(.bottom, 36)
            }
        }
        .preferredColorScheme(.light).onChange(of: mode) { _, newMode in if newMode == .dyving { dyve.start() } else { dyve.stop(); dyve.reply = "modalità testo - scrivi un comando qui sotto (es. apri whatsapp)" } }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { pulse = true }
            withAnimation(.linear(duration: 16).repeatForever(autoreverses: false)) { spin = true }
        }
    }
    private var modePicker: some View { VStack(spacing: 8) { Picker("Modalità", selection: $mode) { Text("Text").tag(DyveMode.text); Text("Dyving").tag(DyveMode.dyving) }.pickerStyle(.segmented).tint(blue).padding(4).background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(blue.opacity(0.55), lineWidth: 1)) } }; private var header: some View {
        VStack(spacing: 6) {
            Text("Welcome to DyveIOS").font(.system(size: 30, weight: .semibold, design: .rounded)).tracking(0.5).foregroundStyle(Color(red: 0.02, green: 0.12, blue: 0.35))
            EmptyView()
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
            }.buttonStyle(.plain).accessibilityLabel(on ? "Ferma ascolto" : "Avvia ascolto ehi dyve"); Text(dyve.debug).font(.caption2).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center).lineLimit(3)
            
        }
    }
    private var typedRow: some View {
        HStack(spacing: 10) {
            TextField("", text: $typed)
                .textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 13)
                .background(.white.opacity(0.05), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.1), lineWidth: 1))
                .onSubmit(runTyped)
            Button(action: runTyped) {
                Image(systemName: "arrow.up").font(.headline.weight(.semibold)).foregroundStyle(.black)
                    .frame(width: 46, height: 46).background(blue, in: Circle()).shadow(color: blue.opacity(0.6), radius: 12)
            }.buttonStyle(.plain).accessibilityLabel("Esegui comando scritto")
        }
    }
    private func runTyped() {
        let c = typed.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return }
        typed = ""
        dyve.run(c)
    }
    }
