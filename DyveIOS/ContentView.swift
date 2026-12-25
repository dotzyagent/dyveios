import SwiftUI
import Speech
import AVFoundation
import UIKit

@MainActor final class Dyve: ObservableObject {
    @Published var heard = ""
    @Published var reply = "tap mic and say open youtube"
    @Published var listening = false
    @Published var log: [String] = []
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let audio = AVAudioEngine()
    private let synth = AVSpeechSynthesizer()

    func toggle() { listening ? stop() : start() }
    func start() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                guard status == .authorized else { self.reply = "speech permission denied"; return }
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    DispatchQueue.main.async { ok ? self.begin() : (self.reply = "mic permission denied") }
                }
            }
        }
    }
    private func begin() {
        guard let recognizer, recognizer.isAvailable else { reply = "speech recognizer unavailable"; return }
        stopEngine()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try? session.setActive(true, options: .notifyOthersOnDeactivation)
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req] buffer, _ in req?.append(buffer) }
        audio.prepare()
        do { try audio.start() } catch { reply = "mic start failed \(error.localizedDescription)"; return }
        listening = true
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let result {
                    self.heard = result.bestTranscription.formattedString
                    if result.isFinal { self.run(self.heard); self.stop() }
                }
                if error != nil { self.stop() }
            }
        }
    }
    func stop() {
        listening = false
        stopEngine()
        request?.endAudio(); task?.cancel(); request = nil; task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    private func stopEngine() {
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
    }
    func speak(_ text: String) {
        reply = text
        log.insert(text, at: 0)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        u.rate = 0.52
        synth.speak(u)
    }
    private func open(_ s: String, _ name: String) {
        guard let url = URL(string: s) else { speak("bad link"); return }
        UIApplication.shared.open(url) { [weak self] ok in
            DispatchQueue.main.async { self?.speak(ok ? "opening \(name)" : "could not open \(name)") }
        }
    }
    func run(_ raw: String) {
        let cmd = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        heard = raw
        let apps: [String: String] = [
            "youtube": "youtube://", "spotify": "spotify://", "instagram": "instagram://",
            "tiktok": "snssdk1233://", "roblox": "roblox://", "shortcuts": "shortcuts://",
            "settings": "App-prefs:", "camera": "camera://", "photos": "photos-redirect://",
            "mail": "mailto:", "messages": "sms:", "phone": "tel:", "facetime": "facetime://",
            "maps": "maps://", "notes": "mobilenotes://", "clock": "clock-alarm://",
            "app store": "itms-apps://", "files": "shareddocuments://", "safari": "https://www.apple.com"
        ]
        if cmd.hasPrefix("open ") {
            let name = String(cmd.dropFirst(5))
            if let scheme = apps[name] { open(scheme, name) } else { speak("i do not know \(name) yet") }
        } else if cmd.hasPrefix("run shortcut ") {
            let name = String(cmd.dropFirst(13)).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            open("shortcuts://run-shortcut?name=\(name)", "shortcut")
        } else if cmd.hasPrefix("search ") {
            let q = String(cmd.dropFirst(7)).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            open("https://duckduckgo.com/?q=\(q)", "search")
        } else if cmd.hasPrefix("say ") {
            speak(String(raw.dropFirst(4)))
        } else if cmd.contains("flashlight") || cmd.contains("torch") {
            torch(on: !cmd.contains("off"))
        } else if cmd.contains("brightness up") {
            UIScreen.main.brightness = min(1, UIScreen.main.brightness + 0.25); speak("brightness up")
        } else if cmd.contains("brightness down") {
            UIScreen.main.brightness = max(0.05, UIScreen.main.brightness - 0.25); speak("brightness down")
        } else if cmd.contains("what time") || cmd == "time" {
            speak(Date().formatted(date: .omitted, time: .shortened))
        } else if cmd.contains("what day") || cmd == "date" {
            speak(Date().formatted(date: .complete, time: .omitted))
        } else if cmd.hasPrefix("copy ") {
            UIPasteboard.general.string = String(raw.dropFirst(5)); speak("copied")
        } else if cmd.contains("help") {
            speak("try open youtube, search cats, run shortcut name, torch on, brightness up, what time")
        } else if cmd.isEmpty {
            speak("i heard nothing")
        } else {
            speak("unknown command, say help")
        }
    }
    private func torch(on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { speak("no torch"); return }
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
            speak(on ? "torch on" : "torch off")
        } catch { speak("torch failed") }
    }
}

struct ContentView: View {
    @StateObject private var dyve = Dyve()
    @State private var typed = ""
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Text("★").font(.system(size: 76)).foregroundStyle(.blue)
                Text("dyveios").font(.largeTitle.bold()).foregroundStyle(.white)
                Text("v0.1 build 2 · dotzy voice control").font(.caption).foregroundStyle(.gray)
                Text(dyve.heard.isEmpty ? "…" : dyve.heard).foregroundStyle(.purple).multilineTextAlignment(.center)
                Text(dyve.reply).foregroundStyle(.white).multilineTextAlignment(.center)
                Button(action: dyve.toggle) {
                    Image(systemName: dyve.listening ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 86)).foregroundStyle(dyve.listening ? .red : .blue)
                }
                HStack {
                    TextField("type a command", text: $typed).textFieldStyle(.roundedBorder)
                    Button("run") { dyve.run(typed) }.buttonStyle(.borderedProminent)
                }
                Text("open youtube · search cats · run shortcut … · torch on · brightness up · what time")
                    .font(.caption).foregroundStyle(.gray).multilineTextAlignment(.center)
                Text("honest limit: ios blocks normal apps from tapping inside other apps. dyveios opens apps and runs shortcuts, it does not fake taps.")
                    .font(.caption2).foregroundStyle(.orange).multilineTextAlignment(.center)
                List(dyve.log, id: \.self) { Text($0) }.listStyle(.plain).frame(maxHeight: 140)
            }.padding()
        }
    }
}
