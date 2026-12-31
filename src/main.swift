import Cocoa

// MARK: - Entry

if CommandLine.arguments.dropFirst().first == "--version" {
    print("QuickVoice Community \(ProductInfo.running)")
    print(ProductInfo.installedLine)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// Never bind permissions or consume the welcome screen for a copy on our install image.
let volume = try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeNameKey])
if volume?.volumeIsReadOnly == true && volume?.volumeName == "QuickVoice Install" {
    let alert = NSAlert()
    alert.messageText = "先把 QuickVoice 拖到「应用程序」"
    alert.informativeText = "回到安装盘，把 QuickVoice Community 拖到旁边的文件夹。再从「应用程序」中双击打开。"
    alert.addButton(withTitle: "知道了")
    app.activate()
    alert.runModal()
    exit(0)
}
// LocalChoice migration writes defaults during AppDelegate initialization.
let firstLaunch = SetupGuide.shouldOffer(in: CommunityDirectory.url)
if firstLaunch { SetupGuide.markPending() }
let delegate = AppDelegate()
delegate.offerSetup = firstLaunch
app.delegate = delegate
app.run()
