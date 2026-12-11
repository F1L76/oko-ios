import Foundation

#if canImport(AVFoundation)
    import AVFoundation
#endif

/// Checks for persistent low-frequency harmonics in an inspection video's engine recording.
/// Unrecognized sound always leaves the decision to the inspector.
enum EngineSound {
    struct Result {
        let running: Bool
        let lines: [Double]
        let strongestDb, lowMinusMidDb: Double
        var describe: String {
            lines.prefix(4).sorted().map { String(format: "%.0f", $0) }.joined(separator: ", ") + " Гц"
        }
    }
    private static let nfft = 8192
    #if canImport(AVFoundation)
        /// Use off the main thread. Request interleaved mono Float32 PCM in the track's native sample rate.
        static func analyze(video: URL) -> Result? {
            let asset = AVURLAsset(url: video)
            guard let track = asset.tracks(withMediaType: .audio).first,
                let reader = try? AVAssetReader(asset: asset)
            else { return nil }
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1,
                ])
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 15, preferredTimescale: 600))
            guard reader.startReading() else { return nil }
            var pcm = [Float]()
            var rate = 0
            while let sample = output.copyNextSampleBuffer() {
                guard let format = CMSampleBufferGetFormatDescription(sample),
                    let desc = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                    desc.mChannelsPerFrame == 1, desc.mBytesPerFrame == 4,
                    let block = CMSampleBufferGetDataBuffer(sample)
                else { return nil }
                rate = Int(desc.mSampleRate)
                let bytes = CMBlockBufferGetDataLength(block)
                guard bytes > 0, bytes.isMultiple(of: 4) else { continue }
                var chunk = [Float](repeating: 0, count: bytes / 4)
                let code = chunk.withUnsafeMutableBytes { ptr in
                    CMBlockBufferCopyDataBytes(
                        block, atOffset: 0, dataLength: bytes, destination: ptr.baseAddress!)
                }
                guard code == kCMBlockBufferNoErr else { return nil }
                pcm.append(contentsOf: chunk)
            }
            guard reader.status == .completed else { return nil }
            return analyze(pcm, rate)
        }
    #endif

    static func analyze(_ pcm: [Float], _ sampleRate: Int) -> Result? {
        guard sampleRate >= 3200 else { return nil }
        let dec = max(1, sampleRate / 4000)
        let fs = Double(sampleRate) / Double(dec)
        let win = Int(fs)
        let hop = win / 2
        let df = fs / Double(nfft)
        let half = Int(10 / df)
        let count = pcm.count / dec
        guard count >= win + 3 * hop else { return nil }
        var y = [Double](repeating: 0, count: count)
        for i in y.indices {
            var sum: Float = 0
            for j in 0..<dec { sum += pcm[i * dec + j] }
            y[i] = Double(sum / Float(dec))
        }
        let hann = (0..<win).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(win - 1)) }
        var average = [Double](repeating: 0, count: nfft / 2 + 1)
        var per = [[Double]]()
        for start in stride(from: 0, through: count - win, by: hop) {
            let mean = y[start..<(start + win)].reduce(0, +) / Double(win)
            var re = [Double](repeating: 0, count: nfft)
            var im = re
            for i in 0..<win { re[i] = (y[start + i] - mean) * hann[i] }
            fft(&re, &im)
            var power = [Double](repeating: 0, count: average.count)
            for k in average.indices {
                power[k] = re[k] * re[k] + im[k] * im[k]
                average[k] += power[k]
            }
            per.append(prominence(power, half))
        }
        for k in average.indices { average[k] /= Double(per.count) }
        let avg = prominence(average, half)
        var peaks = [(hz: Double, db: Double)]()
        for i in Int(25 / df)..<Int(250 / df) {
            guard avg[i] >= 8, !avg[(i - 2)...(i + 2)].contains(where: { $0 > avg[i] }) else { continue }
            let persistent = per.filter { max($0[i - 1], $0[i], $0[i + 1]) >= 6 }.count
            if Double(persistent) / Double(per.count) >= 0.6 { peaks.append((Double(i) * df, avg[i])) }
        }
        var pairs = 0
        for a in peaks.indices {
            for b in peaks.indices.dropFirst(a + 1) {
                let ratio = peaks[b].hz / peaks[a].hz
                if (1...4).contains(where: { q in
                    ((q + 1)...8).contains { p in abs(ratio - Double(p) / Double(q)) <= 0.02 * ratio }
                }) {
                    pairs += 1
                }
            }
        }
        let strongest = peaks.map(\.db).max() ?? 0
        func band(_ left: Double, _ right: Double) -> Double {
            10 * log10(average[Int(left / df)..<Int(right / df)].reduce(0, +) + 1e-12)
        }
        let low = band(40, 250) - band(500, 1500)
        let running = (pairs >= 1 && strongest >= 10 && low >= 8) || (pairs >= 3 && strongest >= 15)
        return Result(
            running: running, lines: peaks.sorted { $0.db > $1.db }.map(\.hz),
            strongestDb: strongest, lowMinusMidDb: low)
    }

    private static func prominence(_ power: [Double], _ half: Int) -> [Double] {
        let db = power.map { 10 * log10($0 + 1e-12) }
        var prefix = [Double](repeating: 0, count: db.count + 1)
        for i in db.indices { prefix[i + 1] = prefix[i] + db[i] }
        return db.indices.map { i in
            let a = max(0, i - half)
            let b = min(db.count, i + half + 1)
            return db[i] - (prefix[b] - prefix[a]) / Double(b - a)
        }
    }

    private static func fft(_ re: inout [Double], _ im: inout [Double]) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 {
                j ^= bit
                bit >>= 1
            }
            j ^= bit
            if i < j {
                re.swapAt(i, j)
                im.swapAt(i, j)
            }
        }
        var len = 2
        while len <= n {
            let angle = -2 * Double.pi / Double(len)
            let wr = cos(angle)
            let wi = sin(angle)
            let h = len / 2
            for start in stride(from: 0, to: n, by: len) {
                var cr = 1.0
                var ci = 0.0
                for k in start..<(start + h) {
                    let vr = re[k + h] * cr - im[k + h] * ci
                    let vi = re[k + h] * ci + im[k + h] * cr
                    re[k + h] = re[k] - vr
                    im[k + h] = im[k] - vi
                    re[k] += vr
                    im[k] += vi
                    (cr, ci) = (cr * wr - ci * wi, cr * wi + ci * wr)
                }
            }
            len *= 2
        }
    }
}
