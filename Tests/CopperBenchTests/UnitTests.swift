import BoardModel
import CopperHash
import CopperJSON
import Foundation
@testable import Report
import Testing

@Suite struct SHA256Tests {
    @Test func knownVectors() {
        #expect(SHA256.hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SHA256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
                == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        #expect(SHA256.hex(String(repeating: "a", count: 1_000_000))
                == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }
}

@Suite struct JSONTests {
    @Test func numbersRoundHalfAwayFromZeroAndDropTrailingZeros() {
        #expect(JSON.format(1.0, decimals: 3) == "1")
        #expect(JSON.format(0.1234, decimals: 3) == "0.123")
        #expect(JSON.format(0.0005, decimals: 3) == "0.001")
        #expect(JSON.format(-0.0005, decimals: 3) == "-0.001")
        #expect(JSON.format(0.0004, decimals: 3) == "0")
        #expect(JSON.format(1234.5, decimals: 0) == "1235")
        #expect(JSON.format(0.05, decimals: 2) == "0.05")
        #expect(JSON.format(18480.8244, decimals: 3) == "18480.824")
        #expect(JSON.format(.nan, decimals: 2) == "null")
    }

    @Test func objectsSortKeysAndEscapeStrings() {
        let value = JSON.object(["b": .int(1), "a": .array([.int(1), .string("x")]), "B": .string("q\"\\\n\u{1}é")])
        #expect(value.serialized() == """
            {
              "B": "q\\"\\\\\\n\\u0001é",
              "a": [1, "x"],
              "b": 1
            }

            """)
    }

    @Test func nestedArraysBreakLines() {
        // A small object of scalars stays on one line; anything holding an array or object breaks.
        #expect(JSON.array([.object(["k": .null])]).serialized() == "[\n  {\"k\": null}\n]\n")
        #expect(JSON.array([.object(["k": .array([.int(1)])])]).serialized() == "[\n  {\n    \"k\": [1]\n  }\n]\n")
        let wide = JSON.object(Dictionary(uniqueKeysWithValues: (0..<7).map { ("k\($0)", JSON.int(Int64($0))) }))
        #expect(wide.serialized().split(separator: "\n").count == 9, "seven fields break lines")
    }
}

@Suite struct NaturalOrderTests {
    @Test func digitsCompareByValue() {
        let names = ["R10", "R2", "U3.12", "U3.2", "C1", "R1", "R01", "+12V", "GND", "Net 116", "Net 9"]
        #expect(names.sorted(by: NaturalOrder.less) == ["+12V", "C1", "GND", "Net 9", "Net 116", "R01", "R1", "R2", "R10", "U3.2", "U3.12"])
    }

    @Test func orderIsStrict() {
        #expect(!NaturalOrder.less("R1", "R1"))
        #expect(NaturalOrder.less("R01", "R1") != NaturalOrder.less("R1", "R01"))
    }
}
