import Foundation
import TotalRecall
import VirtualAudio

// totalrecall on audio hardware the recording tests make up (see VirtualAudio): the same command line, recorder and
// saving as the tool's, but nothing of the Mac's audio, so that any number of tests record at once, anywhere.
//
// Usage: TotalRecallHarness WORLD TOTALRECALL-ARGUMENTS...
//   WORLD  the file the test describes the hardware in, as VirtualAudioWorld writes it

let arguments = CommandLine.arguments.dropFirst()
guard let world = arguments.first else {
    fputs("usage: TotalRecallHarness WORLD TOTALRECALL-ARGUMENTS...\n", stderr)
    exit(2)
}
do {
    runCommandLine(arguments.dropFirst(), audio: try VirtualAudio(following: URL(filePath: world)))
} catch {
    fputs("TotalRecallHarness: cannot read \(world): \(error)\n", stderr)
    exit(1)
}
