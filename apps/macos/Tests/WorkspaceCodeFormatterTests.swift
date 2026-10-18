import XCTest
@testable import WebuildfyMac

final class WorkspaceCodeFormatterTests: XCTestCase {
    func testJavaScriptIndentsBracesWithoutTouchingStringsOrComments() {
        let input = """
        function hi() {
        const name = "{ not a block";
        // }
        if (ok) {
        return name;
        }
        }
        """
        let expected = """
        function hi() {
          const name = "{ not a block";
          // }
          if (ok) {
            return name;
          }
        }

        """
        let formatted = WorkspaceCodeFormatter.format(input, fileName: "main.js")
        XCTAssertEqual(formatted.text, expected)
        XCTAssertEqual(WorkspaceCodeFormatter.format(formatted.text, fileName: "main.js").text, expected)
    }

    func testSwiftSwitchKeepsCaseBodiesIndented() {
        let input = """
        switch x {
        case 1:
        return 1
        default:
        return 0
        }

        """
        let expected = """
        switch x {
            case 1:
                return 1
            default:
                return 0
        }

        """
        let formatted = WorkspaceCodeFormatter.format(input, fileName: "Main.swift")
        XCTAssertEqual(formatted.text, expected)
        XCTAssertEqual(WorkspaceCodeFormatter.format(formatted.text, fileName: "Main.swift").text, expected)
    }

    func testCaseBlockUsesBraceDepthOnce() {
        let input = """
        switch x {
        case 1 -> {
        foo();
        }
        }

        """
        let expected = """
        switch x {
            case 1 -> {
                foo();
            }
        }

        """
        XCTAssertEqual(WorkspaceCodeFormatter.format(input, fileName: "Main.java").text, expected)
    }

    func testTemplateLiteralAndRustStringKeepTheirBraces() {
        let script = "const x = `\n  { keep\n`\n"
        XCTAssertEqual(WorkspaceCodeFormatter.format(script, fileName: "a.js").text, script)
        let rust = "fn main() {\nprintln!(\"{}\", 1);\n}\n"
        XCTAssertEqual(
            WorkspaceCodeFormatter.format(rust, fileName: "main.rs").text,
            "fn main() {\n    println!(\"{}\", 1);\n}\n"
        )
    }

    func testPythonAndMarkdownStayStructured() {
        XCTAssertEqual(WorkspaceCodeFormatter.format("def hi():\n    return 1  \n", fileName: "app.py").text, "def hi():\n    return 1\n")
        XCTAssertEqual(WorkspaceCodeFormatter.format("hello", fileName: "notes.md"), WorkspaceCodeFormatter.Result(text: "hello", caret: 0))
        XCTAssertEqual(WorkspaceCodeFormatter.format("hello", fileName: "notes.txt").text, "hello")
    }

    func testHtmlIndentsTagsAndLeavesScriptAlone() {
        let input = "<div>\n<script>\nfunction x() {\nreturn 1\n}\n</script>\n<p>Hi</p>\n</div>"
        let expected = "<div>\n  <script>\nfunction x() {\nreturn 1\n}\n  </script>\n  <p>Hi</p>\n</div>\n"
        XCTAssertEqual(WorkspaceCodeFormatter.format(input, fileName: "index.html").text, expected)
    }

    func testCaretStaysOnTheSameCode() {
        let input = "function hi() {\nreturn 1\n}\n"
        let caret = (input as NSString).range(of: "return").location
        let formatted = WorkspaceCodeFormatter.format(input, fileName: "main.js", caret: caret)
        let output = formatted.text as NSString
        XCTAssertEqual(output.substring(with: NSRange(location: formatted.caret, length: 6)), "return")
    }

    func testGoUsesATabWhenTheFileHasNoIndentYet() {
        XCTAssertEqual(
            WorkspaceCodeFormatter.format("func main() {\nfmt.Println(\"hi\")\n}\n", fileName: "main.go").text,
            "func main() {\n\tfmt.Println(\"hi\")\n}\n"
        )
    }

    func testExistingFourSpaceJavaScriptStaysFourSpaces() {
        let input = "function hi() {\n    return 1\n}\n"
        XCTAssertEqual(WorkspaceCodeFormatter.format(input, fileName: "main.js").text, input)
    }

    func testReturnBetweenBracesIndentsBothSides() {
        let source = "function hi() {}" as NSString
        let caret = source.range(of: "{").location + 1
        let insertion = WorkspaceCodeFormatter.newlineInsertion(in: source, selection: NSRange(location: caret, length: 0), fileName: "main.js")
        XCTAssertEqual(insertion.text, "\n  \n")
        XCTAssertEqual(insertion.caret, 3)
    }

    func testReturnAfterPythonColonIndents() {
        let source = "def hi():" as NSString
        let insertion = WorkspaceCodeFormatter.newlineInsertion(in: source, selection: NSRange(location: source.length, length: 0), fileName: "app.py")
        XCTAssertEqual(insertion.text, "\n    ")
        XCTAssertEqual(insertion.caret, insertion.text.utf16.count)
    }
}
