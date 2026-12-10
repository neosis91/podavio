import AVFoundation
import FlutterMacOS

/// PCM mono 16 bits via AVFoundation. Le fichier temporaire porte
/// `podavio-pcm-` pour que Dart puisse l’effacer sans toucher l’épisode.
enum AudioDecodePlugin {
  static let channelName = "fr.podavio.podavio/audio_decode"

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      if call.method == "cancelDecode" {
        result(nil)
        return
      }
      guard call.method == "decodeToPcm" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any]
      let path = (args?["path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let rate = args?["sampleRate"] as? Int ?? 11025
      let deadlineMs = args?["deadlineMs"] as? Int ?? 360_000
      guard !path.isEmpty else {
        result(nil)
        return
      }
      let deadline = Date().addingTimeInterval(Double(deadlineMs) / 1000)
      Task.detached(priority: .userInitiated) {
        do {
          let decoded = try await decode(path: path, sampleRate: rate, deadline: deadline)
          DispatchQueue.main.async { result(decoded) }
        } catch {
          DispatchQueue.main.async {
            result(
              FlutterError(
                code: "decode",
                message: error.localizedDescription,
                details: nil
              )
            )
          }
        }
      }
    }
  }

  private static func decode(
    path: String,
    sampleRate: Int,
    deadline: Date
  ) async throws -> [String: Any]? {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let tracks: [AVAssetTrack]
    if #available(macOS 13.0, *) {
      tracks = try await asset.loadTracks(withMediaType: .audio)
    } else {
      tracks = asset.tracks(withMediaType: .audio)
    }
    guard let track = tracks.first else { return nil }
    let reader = try AVAssetReader(asset: asset)
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: sampleRate,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { return nil }
    reader.add(output)
    guard reader.startReading() else {
      throw reader.error ?? decodeError("Lecture audio impossible.")
    }
    let analysis = sampleRate == 11025 ? podavio_analysis_create() : nil
    defer { podavio_analysis_destroy(analysis) }
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("podavio-pcm-\(UUID().uuidString).pcm")
    FileManager.default.createFile(atPath: file.path, contents: nil)
    let handle = try FileHandle(forWritingTo: file)
    var samples = 0
    var carry: UInt8?
    var timedOut = false
    while true {
      if Date() >= deadline {
        timedOut = true
        reader.cancelReading()
        break
      }
      guard let buffer = output.copyNextSampleBuffer() else { break }
      defer { CMSampleBufferInvalidate(buffer) }
      guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
      let length = CMBlockBufferGetDataLength(block)
      var data = Data(count: length)
      data.withUnsafeMutableBytes { raw in
        if let base = raw.baseAddress {
          _ = CMBlockBufferCopyDataBytes(
            block,
            atOffset: 0,
            dataLength: length,
            destination: base
          )
        }
      }
      handle.write(data)
      samples += length / 2
      feed(analysis, data, &carry)
    }
    try handle.close()
    if timedOut {
      try? FileManager.default.removeItem(at: file)
      throw decodeError("Délai de décodage dépassé.")
    }
    if reader.status == .failed {
      try? FileManager.default.removeItem(at: file)
      throw reader.error ?? decodeError("Décodage audio interrompu.")
    }
    if samples <= 0 {
      try? FileManager.default.removeItem(at: file)
      return nil
    }
    var result: [String: Any] = [
      "path": file.path,
      "sampleRate": sampleRate,
      "samples": samples,
      "durationMs": samples * 1000 / sampleRate,
    ]
    if sampleRate == 11025 {
      attachAnalysis(analysis, to: &result)
    }
    return result
  }

  /// Le bloc peut se terminer sur un octet. On le garde pour le suivant,
  /// afin que l’analyseur voie le même flux que le fichier.
  private static func feed(
    _ analysis: OpaquePointer?,
    _ data: Data,
    _ carry: inout UInt8?
  ) {
    guard let analysis else { return }
    var bytes = data
    if let pending = carry {
      var joined = Data([pending])
      joined.append(data)
      bytes = joined
      carry = nil
    }
    let even = bytes.count & ~1
    if even >= 2 {
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        podavio_analysis_add_s16le(analysis, base, Int32(even))
      }
    }
    if bytes.count % 2 == 1 {
      carry = bytes[bytes.count - 1]
    }
  }

  private static func attachAnalysis(
    _ analysis: OpaquePointer?,
    to result: inout [String: Any]
  ) {
    guard let analysis else { return }
    var produced = PodavioAnalysisBytes()
    podavio_analysis_finish(analysis, &produced)
    defer { podavio_analysis_bytes_free(&produced) }
    let fingerprint: Data
    if let pointer = produced.fingerprint, produced.fingerprint_bytes > 0 {
      fingerprint = Data(bytes: pointer, count: Int(produced.fingerprint_bytes))
    } else {
      fingerprint = Data()
    }
    result["fingerprint"] = FlutterStandardTypedData(bytes: fingerprint)
    result["fingerprintMs"] = Int(produced.fingerprint_ms)
    result["logMelMs"] = Int(produced.log_mel_ms)
    if let pointer = produced.log_mel, produced.log_mel_bytes > 0 {
      result["logMel"] = FlutterStandardTypedData(
        bytes: Data(bytes: pointer, count: Int(produced.log_mel_bytes))
      )
    }
  }

  private static func decodeError(_ message: String) -> NSError {
    NSError(domain: "fr.podavio.podavio", code: 1, userInfo: [
      NSLocalizedDescriptionKey: message,
    ])
  }
}
