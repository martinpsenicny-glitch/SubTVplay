import SwiftUI
import WebKit
import Vision
import AVFoundation

struct ContentView: View {
    @AppStorage("geminiApiKey") private var apiKey: String = ""
    @AppStorage("gameContext") private var gameContext: String = "Akční adventura / RPG, překládej přirozenou herní češtinou."
    @AppStorage("glossaryText") private var glossaryText: String = ""
    @AppStorage("streamUrlString") private var streamUrlString: String = "https://www.xbox.com/play"

    @State private var isMonitoring: Bool = false
    @State private var ttsEnabled: Bool = true
    @State private var showSettings: Bool = false

    @State private var roiRect = CGRect(x: 0.10, y: 0.72, width: 0.80, height: 0.18)

    @State private var lastCapturedHash: Int? = nil
    @State private var lastRecognizedEnglish: String = ""
    @State private var translatedCzech: String = "Překlad titulků se zobrazí zde."
    @State private var statusText: String = "Připraveno"
    @State private var isTranslating: Bool = false

    @State private var webViewRef: WKWebView? = nil
    @State private var monitorTask: Task<Void, Never>? = nil

    @StateObject private var tvServer = TVSubtitleServer()
    private let translator = SubtitleTranslatorService()
    private let speaker = SpeechService()

    var body: some View {
        GeometryReader { geo in
            let streamAreaSize = CGSize(width: geo.size.width, height: geo.size.height * 0.60)

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.systemGray6))

                if tvServer.isRunning {
                    HStack {
                        Image(systemName: "tv.fill")
                            .foregroundColor(.blue)
                        Text("TV adresa: \(tvServer.localEndpointText)")
                            .font(.caption.monospaced())
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.12))
                }

                ZStack(alignment: .topLeading) {
                    StreamWebView(
                        url: URL(string: streamUrlString) ?? URL(string: "https://www.xbox.com/play")!,
                        onWebViewReady: { webView in
                            self.webViewRef = webView
                        }
                    )
                    .frame(width: streamAreaSize.width, height: streamAreaSize.height)
                    .clipped()

                    roiOverlay(in: streamAreaSize)

                    VStack {
                        Spacer()
                        Text(translatedCzech)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.78))
                            .cornerRadius(8)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 10)
                    }
                    .frame(width: streamAreaSize.width, height: streamAreaSize.height)
                    .allowsHitTesting(false)
                }
                .frame(width: streamAreaSize.width, height: streamAreaSize.height)

                bottomPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(
                apiKey: $apiKey,
                streamUrlString: $streamUrlString,
                gameContext: $gameContext,
                glossaryText: $glossaryText
            )
        }
        .onDisappear {
            stopMonitoring()
            tvServer.stop()
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: {
                if isMonitoring {
                    stopMonitoring()
                } else {
                    startMonitoring()
                }
            }) {
                Label(isMonitoring ? "Stop" : "Start", systemImage: isMonitoring ? "stop.fill" : "play.fill")
                    .font(.subheadline.bold())
            }
            .buttonStyle(.borderedProminent)
            .tint(isMonitoring ? .red : .green)

            Button(action: {
                Task { await captureAndProcessOnce(forceTranslate: true) }
            }) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(isTranslating)

            Button(action: {
                if tvServer.isRunning {
                    tvServer.stop()
                } else {
                    tvServer.updateSubtitle(translatedCzech)
                    tvServer.start()
                }
            }) {
                Image(systemName: tvServer.isRunning ? "tv.fill" : "tv")
            }
            .buttonStyle(.bordered)
            .tint(tvServer.isRunning ? .blue : .gray)

            Toggle(isOn: $ttsEnabled) {
                Image(systemName: ttsEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
            }
            .labelsHidden()
            .onChange(of: ttsEnabled) { _, enabled in
                if !enabled {
                    speaker.stop()
                }
            }

            Spacer()

            Text(statusText)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)

            Button(action: { showSettings = true }) {
                Image(systemName: "gearshape.fill")
            }
            .buttonStyle(.bordered)
        }
    }

    private func roiOverlay(in size: CGSize) -> some View {
        let rect = CGRect(
            x: roiRect.origin.x * size.width,
            y: roiRect.origin.y * size.height,
            width: roiRect.width * size.width,
            height: roiRect.height * size.height
        )

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .stroke(Color.yellow, lineWidth: 2.5)
                .background(Color.yellow.opacity(0.08))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            let newX = (rect.minX + value.translation.width) / size.width
                            let newY = (rect.minY + value.translation.height) / size.height
                            roiRect.origin.x = min(max(0, newX), 1.0 - roiRect.width)
                            roiRect.origin.y = min(max(0, newY), 1.0 - roiRect.height)
                        }
                )

            Circle()
                .fill(Color.yellow)
                .frame(width: 18, height: 18)
                .position(x: rect.maxX, y: rect.maxY)
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            let newW = (value.location.x - rect.minX) / size.width
                            let newH = (value.location.y - rect.minY) / size.height
                            roiRect.size.width = min(max(0.15, newW), 1.0 - roiRect.origin.x)
                            roiRect.size.height = min(max(0.08, newH), 1.0 - roiRect.origin.y)
                        }
                )
        }
    }

    private var bottomPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Rozpoznaný anglický text (OCR):")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                Spacer()
                Text("Výřez: \(Int(roiRect.width * 100))% × \(Int(roiRect.height * 100))%")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            ScrollView {
                Text(lastRecognizedEnglish.isEmpty ? "—" : lastRecognizedEnglish)
                    .font(.footnote)
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
    }

    private func startMonitoring() {
        isMonitoring = true
        lastCapturedHash = nil
        statusText = "Sleduji titulky..."

        monitorTask = Task {
            while !Task.isCancelled && isMonitoring {
                await captureAndProcessOnce(forceTranslate: false)
                try? await Task.sleep(nanoseconds: 900_000_000)
            }
        }
    }

    private func stopMonitoring() {
        isMonitoring = false
        monitorTask?.cancel()
        monitorTask = nil
        speaker.stop()
        statusText = "Zastaveno"
    }

    private func captureAndProcessOnce(forceTranslate: Bool) async {
        guard let webView = webViewRef else {
            statusText = "Čekám na okno streamu..."
            return
        }

        do {
            let fullSnapshot = try await webView.takeSnapshotImage()
            guard let croppedCGImage = cropImage(fullSnapshot, toNormalizedRect: roiRect) else {
                statusText = "Chyba ořezu výřezu"
                return
            }

            let frameHash = computeQuickSampleHash(cgImage: croppedCGImage)
            if !forceTranslate && frameHash == lastCapturedHash {
                return
            }
            lastCapturedHash = frameHash

            statusText = "Čtu text (Vision OCR)..."
            let recognized = try await OCRService.recognizeEnglishText(in: croppedCGImage)
            let cleaned = recognized.trimmingCharacters(in: .whitespacesAndNewlines)

            if cleaned.isEmpty {
                statusText = "Žádný text v rámečku"
                return
            }

            if !forceTranslate && cleaned == lastRecognizedEnglish {
                statusText = "Text beze změny"
                return
            }

            lastRecognizedEnglish = cleaned

            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                statusText = "Chybí Gemini API klíč"
                translatedCzech = "Nastav prosím Gemini API klíč v ozubeném kolečku."
                return
            }

            isTranslating = true
            statusText = "Překládám přes AI..."
            defer { isTranslating = false }

            let czech = try await translator.translateToCzech(
                englishText: cleaned,
                apiKey: apiKey,
                gameContext: gameContext,
                glossary: glossaryText
            )

            translatedCzech = czech
            tvServer.updateSubtitle(czech)
            statusText = "Přeloženo"

            if ttsEnabled {
                speaker.speak(czech)
            }
        } catch {
            statusText = "Chyba: \(error.localizedDescription)"
        }
    }

    private func cropImage(_ image: UIImage, toNormalizedRect normRect: CGRect) -> CGImage? {
        guard let cg = image.cgImage else { return nil }
        let width = CGFloat(cg.width)
        let height = CGFloat(cg.height)

        let pixelRect = CGRect(
            x: normRect.origin.x * width,
            y: normRect.origin.y * height,
            width: normRect.width * width,
            height: normRect.height * height
        ).integral

        return cg.cropping(to: pixelRect)
    }

    private func computeQuickSampleHash(cgImage: CGImage) -> Int {
        let sampleW = 32
        let sampleH = 16
        let colorSpace = CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH)

        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        let quantized = pixels.map { $0 / 16 }
        var hasher = Hasher()
        hasher.combine(quantized)
        return hasher.finalize()
    }
}

struct StreamWebView: UIViewRepresentable {
    let url: URL
    let onWebViewReady: (WKWebView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        webView.load(URLRequest(url: url))

        DispatchQueue.main.async {
            onWebViewReady(webView)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if uiView.url != url {
            uiView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKUIDelegate {
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let targetURL = navigationAction.request.url {
                webView.load(URLRequest(url: targetURL))
            }
            return nil
        }
    }
}

extension WKWebView {
    func takeSnapshotImage() async throws -> UIImage {
        try await withCheckedThrowingContinuation { continuation in
            let config = WKSnapshotConfiguration()
            self.takeSnapshot(with: config) { image, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let image = image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: NSError(domain: "SnapshotError", code: -1, userInfo: [NSLocalizedDescriptionKey: "Prázdný snímek"]))
                }
            }
        }
    }
}

enum OCRService {
    static func recognizeEnglishText(in cgImage: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = request.results as? [VNRecognizedTextObservation] ?? []
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines.joined(separator: " "))
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US", "en-GB"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

final class SubtitleTranslatorService {
    private var recentHistory: [String] = []

    func translateToCzech(
        englishText: String,
        apiKey: String,
        gameContext: String,
        glossary: String
    ) async throws -> String {
        let model = "gemini-2.5-flash"
        let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)")!

        let historyBlock = recentHistory.suffix(4).joined(separator: "\n")
        let prompt = """
        Jsi překladatel herních titulků do přirozené, mluvené češtiny.
        Kontext hry: \(gameContext)
        Slovníček pojmů (dodržuj přesně): \(glossary.isEmpty ? "není" : glossary)
        Předchozí řádky dialogu pro kontext:
        \(historyBlock.isEmpty ? "žádné" : historyBlock)

        Přelož následující anglický titulek pouze do češtiny, bez vysvětlování a bez uvozovek:
        \(englishText)
        """

        let body: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt]
                    ]
                ]
            ]
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "Neznámá chyba API"
            throw NSError(domain: "GeminiAPI", code: 1, userInfo: [NSLocalizedDescriptionKey: errText])
        }

        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let candidates = json?["candidates"] as? [[String: Any]]
        let content = candidates?.first?["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]]
        let translated = (parts?.first?["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !translated.isEmpty {
            recentHistory.append("EN: \(englishText) -> CS: \(translated)")
            if recentHistory.count > 10 {
                recentHistory.removeFirst()
            }
        }

        return translated.isEmpty ? "Nepodařilo se získat překlad." : translated
    }
}

final class SpeechService {
    private let synthesizer = AVSpeechSynthesizer()

    init() {
        configureAudioSession()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }

    func speak(_ text: String) {
        configureAudioSession()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "cs-CZ")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var apiKey: String
    @Binding var streamUrlString: String
    @Binding var gameContext: String
    @Binding var glossaryText: String

    var body: some View {
        NavigationStack {
            Form {
                Section("Stream URL") {
                    TextField("URL streamu", text: $streamUrlString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                }

                Section("Gemini API klíč") {
                    SecureField("Vlož API klíč", text: $apiKey)
                        .textInputAutocapitalization(.never)
                }

                Section("Kontext hry") {
                    TextEditor(text: $gameContext)
                        .frame(minHeight: 80)
                }

                Section("Slovníček (např. John = Honza, Guild = Cech)") {
                    TextEditor(text: $glossaryText)
                        .frame(minHeight: 80)
                }
            }
            .navigationTitle("SubTVplay")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hotovo") { dismiss() }
                }
            }
        }
    }
}
