import Cocoa
import WebKit

final class Snapper: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    let outputPath: String

    init(inputURL: URL, outputPath: String) {
        self.outputPath = outputPath
        self.webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 344, height: 440))
        super.init()
        webView.navigationDelegate = self
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 344, height: 440),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFrontRegardless()
        webView.loadFileURL(inputURL, allowingReadAccessTo: inputURL.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            let config = WKSnapshotConfiguration()
            config.rect = NSRect(x: 0, y: 0, width: 344, height: 440)
            config.snapshotWidth = NSNumber(value: 688)
            webView.takeSnapshot(with: config) { image, _ in
                guard let image,
                      let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else {
                    print("snapshot failed")
                    exit(1)
                }
                try? png.write(to: URL(fileURLWithPath: self.outputPath))
                print("saved \(self.outputPath) \(rep.pixelsWide)x\(rep.pixelsHigh)")
                exit(0)
            }
        }
    }
}

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: snap input.html output.png")
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let snapper = Snapper(
    inputURL: URL(fileURLWithPath: args[1]),
    outputPath: args[2]
)
withExtendedLifetime(snapper) {
    app.run()
}
