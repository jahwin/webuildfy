import Foundation
import Speech

// One file in, UTF-8 transcript out. Speech authorization is controlled by macOS.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
guard CommandLine.arguments.count == 2 else { fail("An audio file is required.") }
let file = URL(fileURLWithPath: CommandLine.arguments[1])
SFSpeechRecognizer.requestAuthorization { authorization in
    guard authorization == .authorized else { fail("Allow Speech Recognition for Webuildfy in System Settings to attach audio.") }
    guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { fail("Speech recognition is unavailable for this language or device.") }
    let request = SFSpeechURLRecognitionRequest(url: file)
    request.shouldReportPartialResults = false
    if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
    // Retain the task until a final transcript or explicit failure.
    activeTask = recognizer.recognitionTask(with: request) { result, error in
        if let result, result.isFinal {
            FileHandle.standardOutput.write(Data(result.bestTranscription.formattedString.utf8))
            exit(0)
        }
        if let error { fail(error.localizedDescription) }
    }
}
var activeTask: SFSpeechRecognitionTask?
RunLoop.main.run()
