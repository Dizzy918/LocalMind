import XCTest
@testable import LocalMind

final class ToolSchemaTests: XCTestCase {

    private func inlined(_ json: String) throws -> NSDictionary {
        let schema = try JSONDecoder().decode(AnyCodable.self, from: Data(json.utf8))
        return try XCTUnwrap(ToolSchema.inlined(schema.jsonValue) as? NSDictionary)
    }

    private func dictionary(_ json: String) throws -> NSDictionary {
        let schema = try JSONDecoder().decode(AnyCodable.self, from: Data(json.utf8))
        return try XCTUnwrap(schema.jsonValue as? NSDictionary)
    }

    func testReferencesAreSpelledOut() throws {
        XCTAssertEqual(try inlined(#"""
        {"type":"object","required":["from"],
         "$defs":{"Point":{"type":"object","properties":{"lat":{"type":"number"}}},
                  "Place":{"type":"object","description":"A place","properties":{"at":{"$ref":"#/$defs/Point"}}}},
         "properties":{"from":{"$ref":"#/$defs/Place","description":"Where to start"},
                       "stops":{"type":"array","items":{"$ref":"#/$defs/Place"}},
                       "near":{"anyOf":[{"$ref":"#/$defs/Point"},{"type":"null"}]}}}
        """#), try dictionary(#"""
        {"type":"object","required":["from"],
         "properties":{
           "from":{"type":"object","description":"Where to start","properties":{"at":{"type":"object","properties":{"lat":{"type":"number"}}}}},
           "stops":{"type":"array","items":{"type":"object","description":"A place","properties":{"at":{"type":"object","properties":{"lat":{"type":"number"}}}}}},
           "near":{"anyOf":[{"type":"object","properties":{"lat":{"type":"number"}}},{"type":"null"}]}}}
        """#))
    }

    func testAReferenceToItselfEnds() throws {
        XCTAssertEqual(try inlined(#"""
        {"type":"object","definitions":{"Folder":{"type":"object","properties":{"inside":{"type":"array","items":{"$ref":"#/definitions/Folder"}}}}},
         "properties":{"folder":{"$ref":"#/definitions/Folder"}}}
        """#), try dictionary(#"""
        {"type":"object","properties":{"folder":{"type":"object","properties":{"inside":{"type":"array","items":{"type":"object"}}}}}}
        """#))
    }

    func testWhatCannotBeSpelledOutIsLeftAlone() throws {
        for json in [
            ##"{"type":"object","properties":{"a":{"type":"string"}},"$defs":{"Unused":{"type":"string"}}}"##,
            ##"{"type":"object","properties":{"a":{"$ref":"https://example.com/schema"}}}"##,
            ##"{"type":"object","properties":{"a":{"$ref":"#/$defs/Missing"}},"$defs":{"Other":{"type":"string"}}}"##
        ] {
            XCTAssertEqual(try inlined(json), try dictionary(json))
        }
        // Each level twice the last: a thousand arguments out of twelve lines.
        let levels = (1...12).map { ##""L\##($0)":{"type":"object","properties":{"a":{"$ref":"#/$defs/L\##($0 - 1)"},"b":{"$ref":"#/$defs/L\##($0 - 1)"}}}"## }
        let doubling = ##"{"type":"object","properties":{"x":{"$ref":"#/$defs/L12"}},"$defs":{"L0":{"type":"string"},"## + levels.joined(separator: ",") + "}}"
        XCTAssertEqual(try inlined(doubling), try dictionary(doubling))
    }
}
