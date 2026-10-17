import XCTest
@testable import WebuildfyMac

final class CodingMarkdownParserTests: XCTestCase {
    func testSummaryBecomesHeadingsAndNestedLists() {
        let source = """
        ## Summary

        The shop page had filters in a **right sidebar** on desktop. CSS `order: -1`.

        ### Changes

        1. **`src/app/shop/shop-page-client.tsx`**
           - Moved the filter `<aside>` **above** the products.
        2. **`src/app/shop/shop.module.scss`**
           - Replaced the `.shopLayout` grid.
        """

        XCTAssertEqual(
            CodingMarkdown.blocks(in: source),
            [
                .heading(level: 2, text: "Summary"),
                .paragraph("The shop page had filters in a **right sidebar** on desktop. CSS `order: -1`."),
                .heading(level: 3, text: "Changes"),
                .number(level: 0, index: 1, text: "**`src/app/shop/shop-page-client.tsx`**"),
                .bullet(level: 1, text: "Moved the filter `<aside>` **above** the products."),
                .number(level: 0, index: 2, text: "**`src/app/shop/shop.module.scss`**"),
                .bullet(level: 1, text: "Replaced the `.shopLayout` grid."),
            ]
        )
    }

    func testInlineStylesKeepCodeAndDropMarkers() {
        XCTAssertEqual(
            CodingMarkdown.pieces(in: "a **right sidebar** and `order: -1`"),
            [
                .init(text: "a ", style: .text(bold: false, italic: false)),
                .init(text: "right sidebar", style: .text(bold: true, italic: false)),
                .init(text: " and ", style: .text(bold: false, italic: false)),
                .init(text: "order: -1", style: .code(bold: false)),
            ]
        )
        XCTAssertEqual(
            CodingMarkdown.pieces(in: "**`src/app/shop/shop-page-client.tsx`**"),
            [.init(text: "src/app/shop/shop-page-client.tsx", style: .code(bold: true))]
        )
        XCTAssertEqual(
            CodingMarkdown.pieces(in: "filter `<aside>` **above**"),
            [
                .init(text: "filter ", style: .text(bold: false, italic: false)),
                .init(text: "<aside>", style: .code(bold: false)),
                .init(text: " ", style: .text(bold: false, italic: false)),
                .init(text: "above", style: .text(bold: true, italic: false)),
            ]
        )
    }

    func testCodeFenceQuoteRuleAndTableStayStructured() {
        let source = """
        > Note this

        ```scss
        .shopLayout { display: flex; }
        ```

        ---

        | File | Change |
        | --- | --- |
        | page.tsx | moved |
        """

        XCTAssertEqual(
            CodingMarkdown.blocks(in: source),
            [
                .quote("Note this"),
                .code(language: "scss", text: ".shopLayout { display: flex; }"),
                .rule,
                .table(headers: ["File", "Change"], rows: [["page.tsx", "moved"]]),
            ]
        )
    }

    func testPlainTaskStaysOneParagraph() {
        XCTAssertEqual(
            CodingMarkdown.blocks(in: "adjust the layout so the filter bar sits at the top."),
            [.paragraph("adjust the layout so the filter bar sits at the top.")]
        )
    }
}
