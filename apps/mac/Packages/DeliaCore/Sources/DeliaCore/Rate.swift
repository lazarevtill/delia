// The one sample rate of Delia's audio: every WAV holds, and every model takes, 16 kHz mono
// (docs/specs/recording.md R13, docs/specs/speech.md).

public let sampleRate = 16_000

/// Seconds as a whole number of samples, rounded down.
public func samples(_ seconds: Double) -> Int {
    Int(seconds * Double(sampleRate))
}

/// A sample count as seconds.
public func seconds(_ samples: Int) -> Double {
    Double(samples) / Double(sampleRate)
}
