import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// Takes one look at the screen when the student asks, and reads the text on it.
///
/// The picture is held only long enough to recognise its text on this Mac and is
/// never written to disk. Kaddo's own windows are left out of the picture.
/// Nothing here runs on a timer: every look starts from a student request.
enum ScreenReader {
    /// The display the pointer is on and the app in front, noted before Kaddo
    /// starts looking.
    @MainActor
    static func currentTarget() -> (displayID: CGDirectDisplayID?, appName: String?) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        var appName: String?
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            appName = front.localizedName
        }
        return (number?.uint32Value, appName)
    }

    /// Reads the text on one display. Asks macOS for permission the first time.
    static func read(displayID: CGDirectDisplayID?, appName: String?) async -> ScreenReading {
        guard #available(macOS 14.0, *) else { return .unsupportedSystem }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            return .permissionNeeded
        }
        do {
            let text = try await recognizedText(displayID: displayID)
            guard ScreenContext.block(text: text, appName: nil) != nil else { return .nothingReadable }
            return .text(text, appName: appName)
        } catch {
            // macOS can withdraw the permission while Kaddo is running.
            return CGPreflightScreenCaptureAccess() ? .failed : .permissionNeeded
        }
    }

    @available(macOS 14.0, *)
    private static func recognizedText(displayID: CGDirectDisplayID?) async throws -> String {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID })
            ?? content.displays.first else {
            throw CocoaError(.featureUnsupported)
        }
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownProcess }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

        // Full pixel size keeps small text readable; very large displays are scaled down.
        var scale = CGFloat(filter.pointPixelScale)
        let longestSide = CGFloat(max(display.width, display.height)) * scale
        if longestSide > 3_840 { scale *= 3_840 / longestSide }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(CGFloat(display.width) * scale))
        configuration.height = max(1, Int(CGFloat(display.height) * scale))
        configuration.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        try Task.checkCancellation()
        return try LocalDocumentOCR.recognize(image).text
    }
}
