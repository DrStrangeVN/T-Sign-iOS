// language: Swift, file: BackgroundKeepAlive.swift, target: iOS 17+ / Swift 5.9

import AVFoundation
import Foundation

@MainActor
public final class BackgroundKeepAlive {
    public static let shared = BackgroundKeepAlive()

    private var activeTokens: Set<String> = []
    private var desiredActive: Bool = false
    private let audioQueue = DispatchQueue(label: "com.tsign.keepalive.audio", qos: .utility)
    private nonisolated(unsafe) var player: AVAudioPlayer?

    public var isActive: Bool {
        desiredActive
    }

    public func retain(reason: String, enabled: Bool) {
        guard enabled else { return }
        activeTokens.insert(reason)
        if !desiredActive {
            desiredActive = true
            startAsync()
        }
    }

    public func release(reason: String) {
        activeTokens.remove(reason)
        if activeTokens.isEmpty && desiredActive {
            desiredActive = false
            stopAsync()
        }
    }

    private func startAsync() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            if self.player?.isPlaying == true { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)

                let wavData = Self.makeSilentWavData(durationSeconds: 2.0)
                let p = try AVAudioPlayer(data: wavData)
                p.numberOfLoops = -1
                p.volume = 0.0
                p.prepareToPlay()
                p.play()
                self.player = p
            } catch {
                // Silent fallback if audio hardware unavailable (e.g. headless test runner)
            }
        }
    }

    public func stop() {
        activeTokens.removeAll()
        desiredActive = false
        stopAsync()
    }

    private func stopAsync() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.player?.stop()
            self.player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Generates an exact 16-bit PCM mono 8kHz silent WAV buffer in memory.
    nonisolated private static func makeSilentWavData(durationSeconds: Double) -> Data {
        let sampleRate: UInt32 = 8000
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let sampleCount = UInt32(Double(sampleRate) * durationSeconds)
        let dataSize = sampleCount * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.append("RIFF".data(using: .ascii)!)
        var leChunk = chunkSize.littleEndian
        data.append(Data(bytes: &leChunk, count: 4))
        data.append("WAVEfmt ".data(using: .ascii)!)
        var subchunk1Size = UInt32(16).littleEndian
        data.append(Data(bytes: &subchunk1Size, count: 4))
        var audioFormat = UInt16(1).littleEndian
        data.append(Data(bytes: &audioFormat, count: 2))
        var channels = numChannels.littleEndian
        data.append(Data(bytes: &channels, count: 2))
        var rate = sampleRate.littleEndian
        data.append(Data(bytes: &rate, count: 4))
        var byteRate = (sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)).littleEndian
        data.append(Data(bytes: &byteRate, count: 4))
        var blockAlign = (numChannels * (bitsPerSample / 8)).littleEndian
        data.append(Data(bytes: &blockAlign, count: 2))
        var bps = bitsPerSample.littleEndian
        data.append(Data(bytes: &bps, count: 2))
        data.append("data".data(using: .ascii)!)
        var leDataSize = dataSize.littleEndian
        data.append(Data(bytes: &leDataSize, count: 4))
        data.append(Data(count: Int(dataSize)))
        return data
    }
}
