import SwiftUI
import Speech
import AVFoundation
import UIKit

// Dyve v0.2 (build 3) — "hey dyve" wake word while the app is open.
// Tap mic to start wake listening, tap stop to disable it. Recognition
// restarts continuously: a partial containing "hey dyve" arms Dyve, a
// command after the wake phrase runs, and a bare "hey dyve" replies
// "yes ghostmox" and runs the next final command.
@MainActor final class Dyve: ObservableObject {
    @Published var heard = ""
    @Published var reply = "tap mic say hey dyve open youtube"
    @Published var listening = false
    @Published var armed = false
    @Published var log: [String] = []
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let audio = AVAudioEngine()
    private let synth = AVSpeechSynthesizer()
    private var wakeEnabled = false
    private var sessionID = 0
    private var restartWork: DispatchWorkItem?

    func toggle() { wakeEnabled ? stop() : start() }

    func start() {
        wakeEnabled = true
        armed = false
        listening = true
        reply = "listening for hey dyve"
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self, self.wakeEnabled else { return }
                guard status == .authorized else {
                    self.wakeEnabled = false; self.listening = false
                    self.reply = "speech permission denied"; return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    DispatchQueue.main.async {
                        guard self.wakeEnabled else { return }
                        if ok { self.begin() } else {
                            self.wakeEnabled = false; self.listening = false
                            self.reply = "mic permission denied"
                        }
                    }
                }
            }
        }
    }

    private func begin() {
        guard wakeEnabled else { return }
        guard let recognizer, recognizer.isAvailable else {
            wakeEnabled = false; listening = false; armed = false
            reply = "speech recognizer unavailable"; return
        }
        pauseRecognition()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
        try? session.setActive(true, options: .notifyOthersOnDeactivation)
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.contextualStrings = ["hey dyve", "dyve", "ghostmox", "youtube", "whatsapp", "instagram"]
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req] buffer, _ in req?.append(buffer) }
        audio.prepare()
        do { try audio.start() } catch {
            reply = "mic start failed \(error.localizedDescription)"
            restart(after: 2.0)
            return
        }
        listening = true
        sessionID += 1
        let id = sessionID
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, id == self.sessionID, self.wakeEnabled else { return }
                if let result {
                    self.handle(result.bestTranscription.formattedString, isFinal: result.isFinal)
                } else if error != nil {
                    // Continuous listening: restart after recognition errors
                    // (silence timeouts, interruptions) until tap stop.
                    self.restart(after: 0.6)
                }
            }
        }
    }

    // Returns the command after "hey dyve" ("" for a bare wake phrase),
    // or nil when the transcript contains no wake phrase. Common
    // mis-hearings of "dyve" count too.
    private func wakeCommand(in transcript: String) -> String? {
        let clean = transcript.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        for phrase in ["hey dyve", "hey dive", "hey dave", "hey div"] {
            if let range = clean.range(of: phrase) {
                return String(clean[range.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func handle(_ transcript: String, isFinal: Bool) {
        heard = transcript
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if let command = wakeCommand(in: transcript) {
            // Partial containing "hey dyve" arms Dyve.
            armed = true
            guard isFinal else {
                reply = command.isEmpty ? "armed — say a command" : "armed — \(command)"
                return
            }
            if command.isEmpty {
                // Bare "hey dyve": answer, stay armed, run next final command.
                // Pause first so Dyve does not hear its own voice.
                restart(after: 1.2)
                speak("yes ghostmox")
            } else {
                armed = false
                restart(after: 1.5)
                run(command)
            }
            return
        }
        if armed {
            guard isFinal, !trimmed.isEmpty else { return }
            armed = false
            restart(after: 1.5)
            run(transcript)
            return
        }
        // Not armed and no wake phrase: ignore and keep listening.
        if isFinal { restart(after: 0.3) }
    }

    // Stop the current recognition session and start a fresh one after a
    // delay, for as long as wake listening stays enabled.
    private func restart(after delay: TimeInterval) {
        pauseRecognition()
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.wakeEnabled else { return }
            self.begin()
        }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func pauseRecognition() {
        sessionID += 1
        stopEngine()
        request?.endAudio(); task?.cancel(); request = nil; task = nil
    }

    func stop() {
        wakeEnabled = false
        armed = false
        listening = false
        restartWork?.cancel(); restartWork = nil
        pauseRecognition()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        reply = "tap mic say hey dyve open youtube"
    }

    private func stopEngine() {
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
    }

    func speak(_ text: String) {
        reply = text
        log.insert(text, at: 0)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.52
        synth.speak(utterance)
    }

    private func open(_ s: String, _ name: String) {
        guard let url = URL(string: s) else { speak("bad link for \(name)"); return }
        UIApplication.shared.open(url) { [weak self] ok in
            Task { @MainActor in self?.speak(ok ? "opening \(name)" : "could not open \(name)") }
        }
    }

    func run(_ raw: String) {
        heard = raw
        if let command = wakeCommand(in: raw), command.isEmpty {
            armed = wakeEnabled
            speak("yes ghostmox")
            return
        }
        let commandText = wakeCommand(in: raw) ?? raw
        let cmd = commandText.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let apps: [String: String] = [
            "youtube": "youtube://", "whatsapp": "whatsapp://", "instagram": "instagram://",
            "telegram": "tg://", "spotify": "spotify://", "maps": "maps://",
            "safari": "https://duckduckgo.com", "settings": "App-Prefs:",
            "photos": "photos-redirect://", "camera": "camera://", "mail": "mailto:",
            "messages": "sms:", "phone": "tel:", "clock": "clock-alarm://",
            "notes": "mobilenotes://", "music": "music://", "files": "shareddocuments://",
            "shortcuts": "shortcuts://"
        ]
        if cmd.hasPrefix("open ") {
            let name = String(cmd.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if let link = apps[name] { open(link, name) }
            else { speak("i do not have a link for \(name) yet. try run shortcut \(name)") }
        } else if cmd.hasPrefix("run shortcut ") {
            let name = String(cmd.dropFirst(13)).trimmingCharacters(in: .whitespaces)
            let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
            open("shortcuts://run-shortcut?name=\(enc)", "shortcut \(name)")
        } else if cmd.hasPrefix("search ") || cmd.hasPrefix("search for ") {
            let q = cmd.replacingOccurrences(of: "search for ", with: "")
                .replacingOccurrences(of: "search ", with: "")
            let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
            open("https://duckduckgo.com/?q=\(enc)", "search")
        } else if cmd.hasPrefix("say ") {
            speak(String(commandText.dropFirst(4)))
        } else if cmd.contains("flashlight") || cmd.contains("torch") {
            torch(on: !cmd.contains("off"))
        } else if cmd.contains("brightness") {
            UIScreen.main.brightness = cmd.contains("down") || cmd.contains("low") ? 0.25 : 1.0
            speak("brightness set")
        } else if cmd.contains("what time") {
            let f = DateFormatter(); f.timeStyle = .short; speak("it is \(f.string(from: Date()))")
        } else if cmd.contains("what day") || cmd.contains("date") {
            let f = DateFormatter(); f.dateStyle = .full; speak(f.string(from: Date()))
        } else if cmd.hasPrefix("copy ") {
            UIPasteboard.general.string = String(commandText.dropFirst(5)); speak("copied")
        } else if cmd == "help" {
            speak("try: hey dyve open youtube, hey dyve then a command, open whatsapp, search cats, flashlight on, what time is it, run shortcut name")
        } else if cmd.isEmpty {
            speak("say something first")
        } else {
            speak("i heard \(cmd). try help")
        }
    }

    private func torch(on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            speak("no torch here"); return
        }
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
            speak(on ? "flashlight on" : "flashlight off")
        } catch { speak("torch failed") }
    }
}

struct ContentView: View {
    @StateObject private var dyve = Dyve()
    @State private var typed = ""
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "star.fill").foregroundColor(.yellow).font(.title)
                Text("dyveios").font(.largeTitle).bold().foregroundColor(.white)
                Text("v0.2 · build 3 · tap mic say hey dyve open youtube")
                    .font(.caption).foregroundColor(.gray).multilineTextAlignment(.center)
                Text(dyve.heard.isEmpty ? "…" : dyve.heard)
                    .foregroundColor(.purple).multilineTextAlignment(.center)
                Text(dyve.reply).foregroundColor(.white).multilineTextAlignment(.center)
                Text(dyve.armed ? "armed — say a command"
                     : dyve.listening ? "listening for hey dyve" : "wake word off")
                    .font(.caption)
                    .foregroundColor(dyve.armed ? .orange : .gray)
                Button(action: dyve.toggle) {
                    Image(systemName: dyve.listening ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 86))
                        .foregroundColor(dyve.armed ? .orange : dyve.listening ? .red : .blue)
                }
                Text(dyve.listening ? "tap stop to disable wake word" : "tap mic say hey dyve open youtube")
                    .font(.caption).foregroundColor(.gray)
                HStack {
                    TextField("type: hey dyve open youtube", text: $typed)
                        .textFieldStyle(.roundedBorder).autocapitalization(.none)
                    Button("run") { dyve.run(typed) }.buttonStyle(.borderedProminent)
                }
                Text("hey dyve open youtube · hey dyve (then a command) · open whatsapp · search cats · flashlight on · what time is it · run shortcut NAME")
                    .font(.caption).foregroundColor(.gray).multilineTextAlignment(.center)
                Text("honest limit: ios blocks normal apps from tapping inside other apps. dyveios opens apps and runs shortcuts, it does not fake taps.")
                    .font(.caption2).foregroundColor(.orange).multilineTextAlignment(.center)
                List(dyve.log, id: \.self) { Text($0).font(.caption) }
                    .listStyle(.plain).frame(maxHeight: 140)
            }
            .padding()
        }
    }
}
