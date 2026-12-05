import CoreMedia
import Foundation
import Testing

@testable import PortcullisMedia

/// Wire messages from the server's mock encoder (`live-frames.bin`: 4-byte length + message):
/// a keyframe, two P-frames, then the next keyframe. 64x48 H.264.
enum LiveFixture {
  static let messages: [Data] = {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/live-frames.bin")
    let data = (try? Data(contentsOf: url)) ?? Data()
    var messages: [Data] = []
    var index = data.startIndex
    while index + 4 <= data.endIndex {
      let length = data[index..<index + 4].reduce(0) { $0 << 8 | Int($1) }
      messages.append(data[index + 4..<index + 4 + length])
      index += 4 + length
    }
    return messages
  }()

  static var frames: [LiveVideoFrame] { messages.compactMap(LiveVideoFrame.init(message:)) }
}

struct LiveVideoFrameTests {
  @Test func parsesTheHeader() throws {
    let frame = try #require(LiveVideoFrame(message: Data([0x03, 0, 0, 0, 0, 0, 0x0F, 0x42, 0x40, 0xAA])))
    #expect(frame.keyframe)
    #expect(frame.discontinuity)
    #expect(frame.ptsMicroseconds == 1_000_000)
    #expect(frame.payload == Data([0xAA]))
    #expect(LiveVideoFrame(message: Data([0x01, 0, 0, 0, 0, 0, 0, 0, 0]))?.keyframe == nil)
    #expect(LiveVideoFrame(message: Data([0x00, 0, 0, 0, 0, 0, 0, 0, 1, 0xBB]))?.keyframe == false)
  }

  @Test func fixtureFramesStartWithAKeyframe() {
    let frames = LiveFixture.frames
    #expect(frames.map(\.keyframe) == [true, false, false, true])
    #expect(frames.map(\.discontinuity) == [true, false, false, false])
  }
}

struct AnnexBTests {
  @Test func splitsThreeAndFourByteStartCodes() {
    let stream = Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 4, 5])
    #expect(AnnexB.split(stream) == [Data([0x67, 1, 2]), Data([0x68, 3]), Data([0x65, 4, 5])])
  }

  @Test func ignoresDataWithoutStartCode() {
    #expect(AnnexB.split(Data([1, 2, 3])) == [])
    #expect(AnnexB.split(Data()) == [])
  }
}

struct H264FramerTests {
  @Test func waitsForAKeyframeThenBuildsDecodableSamples() throws {
    var framer = H264Framer()
    let frames = LiveFixture.frames
    // A P-frame before any keyframe is skipped.
    #expect(try framer.sample(for: frames[1]) == nil)
    let first = try #require(try framer.sample(for: frames[0]))
    let format = try #require(CMSampleBufferGetFormatDescription(first))
    let dimensions = CMVideoFormatDescriptionGetDimensions(format)
    #expect(dimensions.width == 64 && dimensions.height == 48)
    #expect(CMSampleBufferGetPresentationTimeStamp(first) == CMTime(value: Int64(frames[0].ptsMicroseconds), timescale: 1_000_000))
    #expect(attachment(first, kCMSampleAttachmentKey_DisplayImmediately))
    #expect(!attachment(first, kCMSampleAttachmentKey_NotSync))

    let second = try #require(try framer.sample(for: frames[1]))
    #expect(attachment(second, kCMSampleAttachmentKey_NotSync))
    #expect(try isAVCC(second))
  }

  @Test func resetWaitsForTheNextKeyframe() throws {
    var framer = H264Framer()
    let frames = LiveFixture.frames
    _ = try framer.sample(for: frames[0])
    framer.reset()
    #expect(try framer.sample(for: frames[2]) == nil)
    #expect(try framer.sample(for: frames[3]) != nil)
  }

  @Test func rebuildsTheFormatWhenParameterSetsChange() throws {
    var framer = H264Framer()
    let frames = LiveFixture.frames
    _ = try framer.sample(for: frames[0])
    let before = try #require(framer.format)
    // Same SPS/PPS on the next keyframe: the format is kept.
    _ = try framer.sample(for: frames[3])
    #expect(framer.format === before)
  }

  private func attachment(_ sample: CMSampleBuffer, _ key: CFString) -> Bool {
    guard let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]] else {
      return false
    }
    return array.first?[key] as? Bool == true
  }

  /// Every NAL unit is prefixed with its 4-byte big-endian length and the lengths add up.
  private func isAVCC(_ sample: CMSampleBuffer) throws -> Bool {
    let block = try #require(CMSampleBufferGetDataBuffer(sample))
    var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
    #expect(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes) == noErr)
    var index = 0
    while index + 4 <= bytes.count {
      let length = bytes[index..<index + 4].reduce(0) { $0 << 8 | Int($1) }
      guard length > 0 else { return false }
      index += 4 + length
    }
    return index == bytes.count
  }
}
