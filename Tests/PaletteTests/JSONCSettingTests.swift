import Foundation
import XCTest
import PaletteCore

final class JSONCSettingTests: XCTestCase {
    /// Strips JSONC comments without touching strings, so JSONSerialization can
    /// confirm the edited file is still valid JSONC.
    private func strippingComments(_ text: String) -> String {
        enum State { case normal, string, lineComment, blockComment }
        var state = State.normal
        var escaped = false
        var result = ""
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            switch state {
            case .normal:
                if char == "\"" {
                    state = .string
                    result.append(char)
                    index += 1
                } else if char == "/", index + 1 < chars.count, chars[index + 1] == "/" {
                    state = .lineComment
                    index += 2
                } else if char == "/", index + 1 < chars.count, chars[index + 1] == "*" {
                    state = .blockComment
                    index += 2
                } else {
                    result.append(char)
                    index += 1
                }
            case .string:
                result.append(char)
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    state = .normal
                }
                index += 1
            case .lineComment:
                if char == "\n" {
                    state = .normal
                    result.append(char)
                }
                index += 1
            case .blockComment:
                if char == "*", index + 1 < chars.count, chars[index + 1] == "/" {
                    state = .normal
                    index += 2
                } else {
                    index += 1
                }
            }
        }
        return result
    }

    private func parsed(_ text: String) throws -> [String: Any] {
        let data = Data(strippingComments(text).utf8)
        let value = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(value as? [String: Any], "not a JSON object: \(text)")
    }

    func testEmptyInputCreatesObjectWithKey() throws {
        let output = try XCTUnwrap(JSONCSetting.set("workbench.colorTheme", value: "Palette Dark", in: ""))
        XCTAssertEqual(output, "{\n  \"workbench.colorTheme\": \"Palette Dark\"\n}\n")
        let json = try parsed(output)
        XCTAssertEqual(json["workbench.colorTheme"] as? String, "Palette Dark")

        let whitespace = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: "  \n\t"))
        XCTAssertEqual(try parsed(whitespace)["theme"] as? String, "Palette")
    }

    func testInsertsKeyIntoEmptyObjectAndNonEmptyObjectPreservingCommentsAndTrailingNewline() throws {
        let empty = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: "{}"))
        XCTAssertEqual(empty, "{\n  \"theme\": \"Palette\"\n}")
        XCTAssertEqual(try parsed(empty)["theme"] as? String, "Palette")

        let emptyNewline = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: "{}\n"))
        XCTAssertEqual(emptyNewline, "{\n  \"theme\": \"Palette\"\n}\n")

        let input = "{\n  // user setting\n  \"editor.fontSize\": 13,\n  /* keep */\n  \"editor.tabSize\": 4\n}\n"
        let output = try XCTUnwrap(JSONCSetting.set("workbench.colorTheme", value: "Palette Dark", in: input))
        XCTAssertTrue(output.contains("  // user setting\n"))
        XCTAssertTrue(output.contains("  /* keep */\n"))
        XCTAssertTrue(output.contains("\"editor.fontSize\": 13"))
        XCTAssertTrue(output.contains("\"editor.tabSize\": 4"))
        XCTAssertTrue(output.hasSuffix("}\n"))
        let json = try parsed(output)
        XCTAssertEqual(json["editor.fontSize"] as? Int, 13)
        XCTAssertEqual(json["editor.tabSize"] as? Int, 4)
        XCTAssertEqual(json["workbench.colorTheme"] as? String, "Palette Dark")

        let noNewline = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: "{\"a\": 1}"))
        XCTAssertFalse(noNewline.hasSuffix("\n"))
        XCTAssertEqual(try parsed(noNewline)["a"] as? Int, 1)
        XCTAssertEqual(try parsed(noNewline)["theme"] as? String, "Palette")
    }

    func testReplacesExistingTopLevelKeyForEveryValueKindPreservingSurroundingComments() throws {
        let literals = [
            "\"old\"",
            "\"old \\\"quoted\\\" } , value\"",
            "{}",
            "{\"nested\": {\"x\": [1, 2]}}",
            "[1, 2, 3]",
            "42",
            "true",
            "false",
            "null",
        ]
        for literal in literals {
            let input = "{\n  // before\n  \"theme\": \(literal), // trailing\n  \"keep\": \"yes\"\n}\n"
            let output = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: input), literal)
            XCTAssertTrue(output.contains("  // before\n"), literal)
            XCTAssertTrue(output.contains(", // trailing\n"), literal)
            XCTAssertTrue(output.hasPrefix("{\n  // before\n  \"theme\": \"Palette\", // trailing\n"), literal)
            XCTAssertTrue(output.contains("\"keep\": \"yes\""), literal)
            XCTAssertTrue(output.hasSuffix("}\n"), literal)
            let json = try parsed(output)
            XCTAssertEqual(json["theme"] as? String, "Palette", literal)
            XCTAssertEqual(json["keep"] as? String, "yes", literal)
        }
    }

    func testIgnoresKeysNestedInsideObjectsAndArrays() throws {
        let input = """
        {
          "nested": {
            "theme": "inner",
            "items": [ { "theme": "array-inner" } ]
          },
          "list": [
            { "theme": "also-inner" }
          ]
        }

        """
        let output = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: input))
        let json = try parsed(output)
        XCTAssertEqual(json["theme"] as? String, "Palette")
        let nested = try XCTUnwrap(json["nested"] as? [String: Any])
        XCTAssertEqual(nested["theme"] as? String, "inner")
        let items = try XCTUnwrap(nested["items"] as? [[String: Any]])
        XCTAssertEqual(items.first?["theme"] as? String, "array-inner")
        let list = try XCTUnwrap(json["list"] as? [[String: Any]])
        XCTAssertEqual(list.first?["theme"] as? String, "also-inner")
        XCTAssertEqual(output.components(separatedBy: "\"theme\"").count - 1, 4)
    }

    func testHandlesCommentsAndStringsWithBracesCommasAndEscapedQuotes() throws {
        let input = #"""
        {
          // line comment with } , " and //
          "path": "C:\\tmp\\{a,b}\"quoted\"",
          /* block comment { } , "quoted" */
          "list": ["}", ",", "\"escaped\""],
          "theme": "old"
        }
        """# + "\n"
        let output = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: input))
        XCTAssertTrue(output.contains("// line comment with } , \" and //"))
        XCTAssertTrue(output.contains("/* block comment { } , \"quoted\" */"))
        let json = try parsed(output)
        XCTAssertEqual(json["theme"] as? String, "Palette")
        XCTAssertEqual(json["path"] as? String, "C:\\tmp\\{a,b}\"quoted\"")
        let list = try XCTUnwrap(json["list"] as? [String])
        XCTAssertEqual(list, ["}", ",", "\"escaped\""])
    }

    func testSetEscapesQuotesBackslashesAndControlCharacters() throws {
        let value = "line1\n\"quoted\"\\tab\t"
        let output = try XCTUnwrap(JSONCSetting.set("value", value: value, in: "{}"))
        XCTAssertTrue(output.contains("\\n"))
        XCTAssertTrue(output.contains("\\\""))
        XCTAssertTrue(output.contains("\\\\"))
        XCTAssertTrue(output.contains("\\t"))
        let json = try parsed(output)
        XCTAssertEqual(json["value"] as? String, value)
    }

    func testTrailingLineCommentAfterLastValueKeepsCommaAttachedToValue() throws {
        let input = "{\n  \"a\": 1 // trailing\n}\n"
        let output = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: input))
        XCTAssertEqual(output, "{\n  \"a\": 1, // trailing\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertTrue(output.contains("// trailing\n"))
        let json = try parsed(output)
        XCTAssertEqual(json["a"] as? Int, 1)
        XCTAssertEqual(json["theme"] as? String, "Palette")
    }

    func testTrailingBlockCommentAfterLastValueKeepsCommaAttachedToValue() throws {
        let input = "{\n  \"a\": 1 /* trailing */\n}\n"
        let output = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: input))
        XCTAssertEqual(output, "{\n  \"a\": 1, /* trailing */\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertTrue(output.contains("/* trailing */\n"))
        let json = try parsed(output)
        XCTAssertEqual(json["a"] as? Int, 1)
        XCTAssertEqual(json["theme"] as? String, "Palette")

        let sameLine = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: "{\"a\": 1 /* tail */}"))
        XCTAssertTrue(sameLine.contains("\"a\": 1, /* tail */"))
        XCTAssertEqual(try parsed(sameLine)["theme"] as? String, "Palette")
        XCTAssertEqual(try parsed(sameLine)["a"] as? Int, 1)
    }

    func testCommentOnlyInputIsTreatedAsEmptyObjectAndPreservesComments() throws {
        let lineOnly = "// user settings\n"
        let lineOutput = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: lineOnly))
        XCTAssertEqual(lineOutput, "// user settings\n{\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertEqual(try parsed(lineOutput)["theme"] as? String, "Palette")

        let noNewline = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: "// user settings"))
        XCTAssertEqual(noNewline, "// user settings\n{\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertEqual(try parsed(noNewline)["theme"] as? String, "Palette")

        let whitespaceAndComments = "  // first\n  /* second */\n\n"
        let mixedOutput = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: whitespaceAndComments))
        XCTAssertEqual(mixedOutput, whitespaceAndComments + "{\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertEqual(try parsed(mixedOutput)["theme"] as? String, "Palette")

        let blockOnly = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: "/* only a comment */"))
        XCTAssertEqual(blockOnly, "/* only a comment */\n{\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertEqual(try parsed(blockOnly)["theme"] as? String, "Palette")
    }

    func testTrailingCommaWithTrailingCommentDoesNotAddASecondComma() throws {
        let input = "{\n  \"a\": 1, // trailing\n}\n"
        let output = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: input))
        XCTAssertEqual(output, "{\n  \"a\": 1, // trailing\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertFalse(output.contains(",,"))
        let json = try parsed(output)
        XCTAssertEqual(json["a"] as? Int, 1)
        XCTAssertEqual(json["theme"] as? String, "Palette")

        let blockInput = "{\n  \"a\": 1, /* trailing */\n}\n"
        let blockOutput = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: blockInput))
        XCTAssertEqual(blockOutput, "{\n  \"a\": 1, /* trailing */\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertEqual(try parsed(blockOutput)["theme"] as? String, "Palette")
    }

    func testEmptyObjectWithCommentsInsertsKeyAndPreservesComments() throws {
        let input = "{\n  // keep me\n}\n"
        let output = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: input))
        XCTAssertEqual(output, "{\n  // keep me\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertTrue(output.contains("// keep me\n"))
        XCTAssertEqual(try parsed(output)["theme"] as? String, "Palette")

        let blockInput = "{\n  /* keep me */\n}\n"
        let blockOutput = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: blockInput))
        XCTAssertEqual(blockOutput, "{\n  /* keep me */\n  \"theme\": \"Palette\"\n}\n")
        XCTAssertTrue(blockOutput.contains("/* keep me */\n"))
        XCTAssertEqual(try parsed(blockOutput)["theme"] as? String, "Palette")

        let sameLine = try XCTUnwrap(JSONCSetting.set("theme", value: "Palette", in: "{ /* keep me */ }"))
        XCTAssertTrue(sameLine.contains("/* keep me */"))
        XCTAssertEqual(try parsed(sameLine)["theme"] as? String, "Palette")
    }

    func testRejectsInputsThatAreNotJSONCObjectsOrAreMalformed() {
        let invalid = [
            "[]",
            "\"text\"",
            "42",
            "{",
            "{\"a\": 1",
            "{\"a\": 1 \"b\": 2}",
            "{\"a\" 1}",
            "{1: 2}",
            "/* unterminated",
            "{\"",
            "{\"a\": 1, /* unterminated",
        ]
        for text in invalid {
            XCTAssertNil(JSONCSetting.set("theme", value: "Palette", in: text), "should reject \(text)")
        }
    }
}
