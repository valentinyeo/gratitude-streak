import AVFoundation
import Capacitor
import Speech

/// Writes down what is said, on the phone itself. Every breath ends a part, and the parts come in the order they were said.
/// Everything here runs on the main queue, except handing the sound to the newest part.
@objc(OwnSpeechPlugin)
public class OwnSpeechPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "OwnSpeechPlugin"
    public let jsName = "OwnSpeech"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "able", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "start", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise)
    ]

    private final class Part {
        let request = SFSpeechAudioBufferRecognitionRequest()
        let born = Date()
        var task: SFSpeechRecognitionTask?
        var before = ""
        var text = ""
        var ended = false
        var done = false
        var all: String { [before, text].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    private let breath = 1.8, patience = 9.0, goodbye = 3.0, minute = 60.0
    private let gate = NSLock()
    private var feed: SFSpeechAudioBufferRecognitionRequest?
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var parts: [Part] = []
    private var long = false
    private var listening = false
    private var starting = false
    private var cancelled = false
    private var misses = 0
    private var spoke = Date()
    private var quiet: Timer?

    private func own() -> SFSpeechRecognizer? {
        for locale in [Locale.current, Locale(identifier: "en-US")] {
            if let found = SFSpeechRecognizer(locale: locale), found.supportsOnDeviceRecognition { return found }
        }
        return nil
    }

    override public func load() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in self?.finish() }
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in self?.finish() }
    }

    @objc func able(_ call: CAPPluginCall) {
        call.resolve(["hears": own() != nil])
    }

    @objc func start(_ call: CAPPluginCall) {
        let long = call.getBool("long") ?? false
        DispatchQueue.main.async {
            guard !self.starting, !self.listening, self.parts.isEmpty else { return call.reject("Still listening", "Busy") }
            self.starting = true
            self.cancelled = false
            SFSpeechRecognizer.requestAuthorization { status in
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        self.starting = false
                        guard status == .authorized, granted else { return call.reject("Not allowed", "Denied") }
                        do { try self.open(long: long) } catch {
                            self.close()
                            return call.reject(error.localizedDescription, "Failed")
                        }
                        call.resolve()
                        if self.cancelled { self.finish() }
                    }
                }
            }
        }
    }

    @objc func stop(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            self.cancelled = true
            self.finish()
            call.resolve()
        }
    }

    private struct Trouble: LocalizedError { let errorDescription: String? }

    private func open(long: Bool) throws {
        guard let recognizer = own() else { throw Trouble(errorDescription: "No recognition on this phone") }
        recognizer.queue = .main
        self.recognizer = recognizer
        self.long = long
        misses = 0
        spoke = Date()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        let engine = AVAudioEngine(), input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Trouble(errorDescription: "No microphone") }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] sound, _ in
            guard let self else { return }
            self.gate.lock()
            self.feed?.append(sound)
            self.gate.unlock()
        }
        self.engine = engine
        engine.prepare()
        try engine.start()
        listening = true
        begin()
    }

    private func begin() {
        let part = Part()
        part.request.requiresOnDeviceRecognition = true
        part.request.shouldReportPartialResults = true
        part.request.addsPunctuation = true
        part.request.taskHint = .dictation
        parts.append(part)
        gate.lock()
        feed = part.request
        gate.unlock()
        part.task = recognizer?.recognitionTask(with: part.request) { [weak self] result, error in
            guard let self, !part.done else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                // after a pause some versions of iOS start over with only the new words
                if !text.isEmpty, text.count < part.text.count / 2, text.split(separator: " ").first != part.text.split(separator: " ").first {
                    part.before = part.all
                }
                // the same words again are silence, and only new ones keep the microphone open
                let more = !text.isEmpty && text != part.text
                if more { part.text = text; self.spoke = Date() }
                if result.isFinal { return self.complete(part) }
                if more, !part.ended { self.wait(part, self.breath) }
            } else if error != nil {
                self.complete(part)
            }
        }
        wait(part, patience)
    }

    private var goesOn: Bool { long && Date().timeIntervalSince(spoke) < minute }

    /// Nothing new for a while: this part is over. In a long talk the next one is already listening, until he says nothing for about a minute.
    private func wait(_ part: Part, _ time: TimeInterval) {
        quiet?.invalidate()
        quiet = Timer.scheduledTimer(withTimeInterval: time, repeats: false) { [weak self] _ in
            guard let self, self.listening, !part.ended else { return }
            if self.goesOn { self.end(part); self.begin() } else { self.finish() }
        }
    }

    private func end(_ part: Part) {
        guard !part.ended else { return }
        part.ended = true
        part.request.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + goodbye) { [weak self] in self?.complete(part) }
    }

    private func complete(_ part: Part) {
        guard !part.done else { return }
        part.done = true
        part.task?.cancel()
        let cut = !part.ended
        part.ended = true
        if part.all.isEmpty, Date().timeIntervalSince(part.born) < 1 { misses += 1 } else { misses = 0 }
        while let first = parts.first, first.done {
            parts.removeFirst()
            if !first.all.isEmpty { notifyListeners("heard", data: ["text": first.all]) }
        }
        if listening, cut {
            if misses > 2 { return fail() }
            if goesOn { return begin() }
            finish()
        }
        over()
    }

    private func fail() {
        recognizer = nil // so finish() doesn't say that all went well
        finish()
        for part in parts where !part.done {
            part.done = true
            part.task?.cancel()
            if !part.all.isEmpty { notifyListeners("heard", data: ["text": part.all]) }
        }
        parts = []
        notifyListeners("over", data: ["why": "Failed"])
    }

    private func finish() {
        guard listening else { return }
        listening = false
        close()
        parts.forEach(end)
        over()
    }

    private func over() {
        guard !listening, parts.isEmpty, recognizer != nil else { return }
        recognizer = nil
        notifyListeners("over", data: [:])
    }

    private func close() {
        quiet?.invalidate()
        quiet = nil
        gate.lock()
        feed = nil
        gate.unlock()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }
}
