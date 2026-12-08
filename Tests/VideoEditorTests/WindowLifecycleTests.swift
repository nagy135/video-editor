import AppKit
import Testing
@testable import VideoEditor

@MainActor
struct WindowLifecycleTests {
    @Test func activationAndReopenRestoreWelcomeOrExistingEditor() throws {
        let app = NSApplication.shared
        let delegate = EditorAppDelegate(paths: [])
        let notification = Notification(name: NSApplication.didBecomeActiveNotification, object: app)

        // Early activation must not create a welcome window before launch finishes.
        let initialWindows = app.windows.count
        delegate.applicationDidBecomeActive(notification)
        #expect(app.windows.count == initialWindows)

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let welcome = try #require(app.windows.first { $0.title == "Video Editor" })
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: app))
            welcome.close()
        }
        #expect(welcome.isVisible)

        welcome.close()
        #expect(!welcome.isVisible)
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        #expect(welcome.isVisible)

        welcome.close()
        delegate.applicationDidBecomeActive(notification)
        #expect(welcome.isVisible)

        delegate.application(app, open: [URL(fileURLWithPath: "/missing/window-lifecycle-test.mp4")])
        let editor = try #require(app.windows.first { $0.title == "Video Editor — window-lifecycle-test.mp4" })
        defer { editor.close() }
        #expect(editor.isVisible)
        #expect(!welcome.isVisible)

        editor.orderOut(nil)
        delegate.applicationDidBecomeActive(notification)
        #expect(editor.isVisible)
        #expect(!welcome.isVisible)

        editor.miniaturize(nil)
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        #expect(!editor.isMiniaturized)
        #expect(editor.isVisible)
        #expect(!welcome.isVisible)

        editor.close()
        #expect(!welcome.isVisible)
        delegate.applicationDidBecomeActive(notification)
        #expect(welcome.isVisible)
        #expect(!editor.isVisible)
        #expect(app.windows.filter { $0.title == "Video Editor" }.count == 1)
    }
}
