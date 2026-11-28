import Foundation
import Network
import UIKit

final class TVSubtitleServer: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var localEndpointText: String = "Vypnuto"
    @Published var port: UInt16 = 8765

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "cz.psenda.subtvplay.server", qos: .userInitiated)
    private let stateQueue = DispatchQueue(label: "cz.psenda.subtvplay.state")

    private var currentSubtitle: String = ""
    private var revision: Int = 0

    func updateSubtitle(_ text: String) {
        stateQueue.async {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != self.currentSubtitle {
                self.currentSubtitle = trimmed
                self.revision += 1
            }
        }
    }

    func start() {
        stop()

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            localEndpointText = "Neplatný port"
            return
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true

            let newListener = try NWListener(using: params, on: nwPort)
            newListener.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        if let ip = Self.getWiFiIPAddress() {
                            self.localEndpointText = "http://\(ip):\(self.port)/"
                        } else {
                            self.localEndpointText = "Port \(self.port) (zkontroluj Wi-Fi)"
                        }
                    case .failed(let error):
                        self.isRunning = false
                        self.localEndpointText = "Chyba: \(error.localizedDescription)"
                    case .cancelled:
                        self.isRunning = false
                        self.localEndpointText = "Vypnuto"
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            newListener.start(queue: queue)
            self.listener = newListener
        } catch {
            DispatchQueue.main.async {
                self.isRunning = false
                self.localEndpointText = "Chyba spuštění: \(error.localizedDescription)"
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        DispatchQueue.main.async {
            self.isRunning = false
            self.localEndpointText = "Vypnuto"
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }

            let requestString = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = requestString.components(separatedBy: "\r\n").first ?? ""
            let path = firstLine.components(separatedBy: " ").dropFirst().first ?? "/"

            if path.hasPrefix("/subtitle") {
                let payload = self.snapshotJSON()
                self.sendHTTPResponse(connection: connection, status: "200 OK", contentType: "application/json; charset=utf-8", body: payload)
            } else {
                let html = Self.viewerHTML
                self.sendHTTPResponse(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: html)
            }
        }
    }

    private func snapshotJSON() -> String {
        var textSnapshot = ""
        var revSnapshot = 0
        stateQueue.sync {
            textSnapshot = self.currentSubtitle
            revSnapshot = self.revision
        }

        let escaped = textSnapshot
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")

        return "{\"text\":\"\(escaped)\",\"revision\":\(revSnapshot)}"
    }

    private func sendHTTPResponse(connection: NWConnection, status: String, contentType: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(bodyData.count)",
            "Access-Control-Allow-Origin: *",
            "Cache-Control: no-store",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var responseData = Data(header.utf8)
        responseData.append(bodyData)

        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static func getWiFiIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            let addr = ptr.pointee.ifa_addr.pointee
            if (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING),
               addr.sa_family == UInt8(AF_INET) {
                let name = String(cString: ptr.pointee.ifa_name)
                if name == "en0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(&ptr.pointee.ifa_addr.pointee, socklen_t(addr.sa_len),
                                   &hostname, socklen_t(hostname.count),
                                   nil, 0, NI_NUMERICHOST) == 0 {
                        address = String(cString: hostname)
                        break
                    }
                }
            }
        }
        return address
    }

    private static let viewerHTML = """
    <!doctype html>
    <html lang="cs">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1.0">
      <title>SubTVplay TV</title>
      <style>
        html, body {
          margin: 0;
          padding: 0;
          width: 100%;
          height: 100%;
          background: #0b0d10;
          color: #ffffff;
          font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
          display: flex;
          align-items: flex-end;
          justify-content: center;
          overflow: hidden;
        }
        .box {
          max-width: 90%;
          margin-bottom: 6vh;
          padding: 20px 32px;
          background: rgba(0, 0, 0, 0.82);
          border-radius: 14px;
          font-size: clamp(24px, 3.6vw, 52px);
          font-weight: 600;
          line-height: 1.3;
          text-align: center;
          box-shadow: 0 8px 30px rgba(0,0,0,0.6);
        }
      </style>
    </head>
    <body>
      <div id="sub" class="box">Čekám na titulky...</div>
      <script>
        let lastRev = -1;
        async function poll() {
          try {
            const res = await fetch('/subtitle', { cache: 'no-store' });
            if (res.ok) {
              const data = await res.json();
              if (data.revision !== lastRev) {
                lastRev = data.revision;
                const el = document.getElementById('sub');
                el.textContent = data.text && data.text.length > 0 ? data.text : ' ';
              }
            }
          } catch (_) {}
        }
        setInterval(poll, 250);
        poll();
      </script>
    </body>
    </html>
    """
}
