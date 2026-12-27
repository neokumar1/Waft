// The privileged helper. launchd starts it when Waft asks to change fan speeds,
// and it exits again once nothing needs it.

import FanControl
import Foundation
import IOKit.pwr_mgt
import WaftCore

guard getuid() == 0 else {
    FileHandle.standardError.write(Data("The Waft helper is started by macOS and needs to run as root.\n".utf8))
    exit(EXIT_FAILURE)
}

// The installer writes the requirement into the launchd plist, which only root can change.
guard let flag = CommandLine.arguments.firstIndex(of: "--client"), flag + 1 < CommandLine.arguments.count else {
    FileHandle.standardError.write(Data("Missing --client requirement.\n".utf8))
    exit(EXIT_FAILURE)
}

let service = try HelperService(clientRequirement: CommandLine.arguments[flag + 1])
service.run()
dispatchMain()
