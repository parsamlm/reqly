import Testing

@testable import ReqlyApp

@Suite struct HexLineLengthTests {
    /// A line has the most bytes that fit: 16, then 8, then 4, as in the narrowest details, where
    /// 8 bytes in the desktop's monospace font were 28 to 98 px too wide; past 4, the lines scroll
    /// sideways.
    @Test func takesTheLongestLineThatFits() {
        // About 9 px a character, with the row's margins and the scrollbar, as Reqly measures them.
        let width: (Int) -> Int32 = { Int32(HexLines.width(perLine: $0, size: 1024) * 9 + 32) }
        #expect(width(16) == 698 && width(8) == 401 && width(4) == 257)
        #expect(HexLines.perLine(fitting: 700, width: width) == 16)
        #expect(HexLines.perLine(fitting: 698, width: width) == 16)
        #expect(HexLines.perLine(fitting: 697, width: width) == 8)
        // The narrow details the VM round measured: 365 and 297 px.
        #expect(HexLines.perLine(fitting: 365, width: width) == 4)
        #expect(HexLines.perLine(fitting: 297, width: width) == 4)
        #expect(HexLines.perLine(fitting: 100, width: width) == 4)
    }

    /// A line of 4 bytes, as the narrowest details show it, its text lined up under the others'.
    @Test func laysOutFourBytesALine() {
        let bytes: [UInt8] = Array("HTTP/1.1".utf8)
        #expect(HexLines.width(perLine: 4, size: bytes.count) == 25)
        #expect(HexLines.line(at: 4, bytes[4..<8], perLine: 4, size: bytes.count) == "000004  2F 31 2E 31  /1.1")
        #expect(HexLines.line(at: 0, bytes.prefix(2), perLine: 4, size: bytes.count) == "000000  48 54        HT")
    }
}
