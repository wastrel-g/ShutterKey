import AVFoundation
import AppKit
import CoreMediaIO
import WebKit

@main
struct CameraCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        let checker = Checker()
        app.setActivationPolicy(.accessory)
        app.delegate = checker
        DispatchQueue.global().asyncAfter(deadline: .now() + 25) {
            print("Inconclusive: the web client timed out.")
            exit(2)
        }
        withExtendedLifetime(checker) { app.run() }
    }
}

@MainActor
private final class Checker: NSObject, NSApplicationDelegate, WKUIDelegate, WKScriptMessageHandler {
    private var panel: NSPanel?
    private var deniedByClient = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard confirmRestriction() else { exit(2) }
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera,
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        let count = discovery.devices.count
        let defaultFound = AVCaptureDevice.default(for: .video) != nil
        print("AVFoundation: \(count) video devices, default present: \(defaultFound)")
        guard count == 0, !defaultFound else { exit(1) }

        var address = CMIOObjectPropertyAddress(
            mSelector: UInt32(kCMIOHardwarePropertyDevices),
            mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: UInt32(kCMIOObjectPropertyElementMain))
        var bytes: UInt32 = 0
        let result = CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &bytes)
        guard result == noErr else {
            print("Core Media I/O status:", result)
            exit(2)
        }
        print("Core Media I/O device list bytes:", bytes)
        guard bytes == 0 else { exit(1) }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "result")
        let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        page.uiDelegate = self
        // WebKit waits for a visible document before handling a capture request.
        let panel = NSPanel(
            contentRect: NSRect(x: 24, y: 58, width: 310, height: 66),
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "ShutterKey"
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.contentView = page
        self.panel = panel
        panel.orderFrontRegardless()
        let html = """
            <!doctype html>
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
            <meta charset="utf-8">
            <style>:root{color-scheme:light dark} body{font:13px -apple-system;margin:20px;}</style>
            Проверка камеры в WebKit
            <script>
            (async () => {
              const report = result => window.webkit.messageHandlers.result.postMessage(result);
              report('Context');
              if (!isSecureContext || !navigator.mediaDevices) return report('Unavailable');
              report('Discovery');
              let devices;
              try { devices = await navigator.mediaDevices.enumerateDevices(); }
              catch { return report('EnumerationFailed'); }
              if (devices.some(device => device.kind === 'videoinput')) return report('Visible');
              report('Request');
              try {
                const stream = await navigator.mediaDevices.getUserMedia({video: true, audio: false});
                stream.getTracks().forEach(track => track.stop());
                report('UnexpectedStream');
              } catch (e) { report(e.name); }
            })();
            </script>
            """
        page.loadHTMLString(html, baseURL: URL(string: "https://shutterkey.invalid/"))
    }

    func webView(
        _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        deniedByClient = true
        return .deny
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let status = message.body as? String else { exit(2) }
        if ["Context", "Discovery", "Request"].contains(status) {
            print("WebKit stage:", status)
            fflush(nil)
            return
        }
        print("WebKit:", status, "permission intercepted:", deniedByClient)
        guard confirmRestriction() else { exit(2) }
        switch status {
        case "UnexpectedStream", "Visible": exit(1)
        case "NotFoundError", "OverconstrainedError":
            // Some WebKit releases return OverconstrainedError even for video: true
            // when the device list is empty. Require all three empty inventories too.
            guard !deniedByClient else { exit(2) }
            print("No video device or stream in the tested clients.")
            exit(0)
        default:
            print("Inconclusive: the web client did not establish absence of a camera.")
            exit(2)
        }
    }

    private func confirmRestriction() -> Bool {
        let domain = "com.apple.applicationaccess" as CFString
        let key = "allowCamera" as CFString
        guard CFPreferencesAppValueIsForced(key, domain),
            let value = CFPreferencesCopyAppValue(key, domain),
            CFGetTypeID(value) == CFBooleanGetTypeID(), (value as? Bool) == false
        else {
            print("Skipped: a system camera restriction is required.")
            return false
        }
        return true
    }
}
