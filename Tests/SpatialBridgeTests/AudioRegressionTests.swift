import CoreAudio
import CoreMedia
import Foundation
import XCTest
@testable import SpatialBridge

final class AudioRegressionTests: XCTestCase {
    func testPCMClockRejectsRatesThatWouldProduceInvalidOrDriftingTimestamps() {
        for sampleRate in [Double.nan, Double.infinity, -Double.infinity, -1, 0, 0.6,
                           44_100.5, Double(Int32.max) + 1] {
            do {
                _ = try PCMSampleBufferFactory(sampleRate: sampleRate)
                XCTFail("Invalid sample rate accepted: \(sampleRate)")
            } catch {}
        }
    }

    func testPCMBufferPreservesStereoSamplesFormatAndFrameTime() throws {
        let source: [Float] = [0.25, -0.5, 0.75, -0.125]
        let data = source.withUnsafeBytes { Data($0) }
        let factory = try PCMSampleBufferFactory(sampleRate: 48_000)
        let buffer = try factory.makeSampleBuffer(data: data, frameCount: 2, startingAtFrame: 96_000)
        XCTAssertEqual(CMSampleBufferGetNumSamples(buffer), 2)
        XCTAssertEqual(CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(buffer),
                                   CMTime(value: 2, timescale: 1)), 0)
        let description = try XCTUnwrap(CMSampleBufferGetFormatDescription(buffer))
        let asbd = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee
        XCTAssertEqual(asbd.mSampleRate, 48_000)
        XCTAssertEqual(asbd.mChannelsPerFrame, 2)
        XCTAssertEqual(asbd.mBitsPerChannel, 32)
        let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(buffer))
        var actual = Data(count: data.count)
        let copyStatus = actual.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count,
                                      destination: bytes.baseAddress!)
        }
        XCTAssertEqual(copyStatus, noErr)
        XCTAssertEqual(actual, data)
    }

    func testPCMFactoryRejectsIncompleteFramesAndNegativePresentationTime() throws {
        let factory = try PCMSampleBufferFactory(sampleRate: 44_100)
        let invalidChunks: [(Int, UInt32, Int64)] = [(0, 0, 0), (7, 1, 0), (8, 2, 0), (8, 1, -1)]
        for (bytes, frames, start) in invalidChunks {
            do {
                _ = try factory.makeSampleBuffer(data: Data(count: bytes), frameCount: frames,
                                                 startingAtFrame: start)
                XCTFail("Malformed audio chunk accepted")
            } catch {}
        }
    }
}
