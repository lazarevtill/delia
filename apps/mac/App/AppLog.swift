import Foundation
import os

/// The app-level logger, named so it never shadows a file-private `log` (docs/architecture/privacy.md: codes only).
let appLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "app")
