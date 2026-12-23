import Foundation
import Testing
@testable import ProCam

struct ColorLUTTests {
    private func floats(_ lut: ColorLUT) -> [Float] {
        lut.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    @Test func parsesIdentityCube() throws {
        let text = """
        # Created by a test
        TITLE "Identity"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0.0 0.0 0.0
        DOMAIN_MAX 1.0 1.0 1.0

        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        let lut = try ColorLUT.parseCube(text, id: "file:Identity", name: "Identity")
        #expect(lut.dimension == 2)
        let values = floats(lut)
        #expect(values.count == 2 * 2 * 2 * 4)
        // Red changes fastest: entry 1 is (1, 0, 0), entry 2 is (0, 1, 0).
        #expect(Array(values[4..<8]) == [1, 0, 0, 1])
        #expect(Array(values[8..<12]) == [0, 1, 0, 1])
        #expect(Array(values[28..<32]) == [1, 1, 1, 1])
    }

    @Test func acceptsWindowsLineEndingsAndTabs() throws {
        let rows = (0..<8).map { i in "\(i & 1)\t\((i >> 1) & 1)\t\((i >> 2) & 1)" }
        let text = (["LUT_3D_SIZE 2"] + rows).joined(separator: "\r\n")
        let lut = try ColorLUT.parseCube(text, id: "x", name: "x")
        #expect(lut.dimension == 2)
    }

    @Test func rejectsWrongEntryCount() {
        let text = "LUT_3D_SIZE 2\n0 0 0\n1 1 1\n"
        #expect(throws: ColorLUT.ParseError.wrongCount(expected: 8, found: 2)) {
            try ColorLUT.parseCube(text, id: "x", name: "x")
        }
    }

    @Test func rejectsMissingSizeAnd1D() {
        #expect(throws: ColorLUT.ParseError.missingSize) {
            try ColorLUT.parseCube("0 0 0\n", id: "x", name: "x")
        }
        #expect(throws: ColorLUT.ParseError.oneDimensional) {
            try ColorLUT.parseCube("LUT_1D_SIZE 4\n", id: "x", name: "x")
        }
        #expect(throws: ColorLUT.ParseError.badSize) {
            try ColorLUT.parseCube("LUT_3D_SIZE 1\n", id: "x", name: "x")
        }
    }

    @Test func rejectsMalformedRow() {
        #expect(throws: ColorLUT.ParseError.badLine(2)) {
            try ColorLUT.parseCube("LUT_3D_SIZE 2\n0.5 0.5\n", id: "x", name: "x")
        }
    }

    @Test func generatedIdentityMatchesGrid() {
        let lut = ColorLUT.generated(id: "g", name: "g", dimension: 3) { ($0, $1, $2) }
        let values = floats(lut)
        #expect(values.count == 27 * 4)
        // Index 5 = r 2, g 1, b 0.
        #expect(Array(values[20..<24]) == [1, 0.5, 0, 1])
    }

    @Test func builtInLooksLoad() throws {
        for look in LUTLibrary.builtInLooks {
            let lut = try #require(LUTLibrary.load(look.id))
            #expect(lut.dimension >= 2)
            #expect(lut.data.count == lut.dimension * lut.dimension * lut.dimension * 16)
            #expect(LUTLibrary.displayName(look.id) == look.name)
        }
        #expect(LUTLibrary.load("builtin:nope") == nil)
        #expect(LUTLibrary.displayName("file:My Look") == "My Look")
    }
}
