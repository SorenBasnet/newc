import AppKit

// Startup sequence is fixed by docs/architecture.md ("Engine lifecycle").
guard BREngine.loadFramework() else { exit(1) }
_ = BRApplication.shared                                   // first AppKit touch
let appDelegate = AppDelegate()
NSApp.delegate = appDelegate                               // strong ref kept by this global
guard BREngine.initialize(withArgc: CommandLine.argc,
                          argv: CommandLine.unsafeArgv) else { exit(1) }
BREngine.runMessageLoop()                                  // blocks until quit
HistoryStore.shared.flush()                                // AI tabs are not in the bridge's tab list, so tabDidClose may never flush
BREngine.shutdown()
