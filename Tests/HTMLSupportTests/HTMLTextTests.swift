import Foundation
import HTMLSupport
import Testing

@Suite("HTMLText")
struct HTMLTextTests {
    @Test("plain text keeps entities, block breaks and strips tags")
    func plainTextBasics() {
        let html = """
        <html><head><style>p{color:red}</style></head><body>
        <p>第一行<br>第二行 &amp; &lt;tag&gt;</p>
        <p>&#39;引号&#39; &#x1F600; &nbsp; &unknown; &</p>
        <script>alert(1)</script>
        </body></html>
        """

        let text = HTMLText.plainText(from: html)

        #expect(text.contains("第一行\n第二行 & <tag>"))
        #expect(text.contains("'引号' 😀"))
        #expect(text.contains("&unknown; &"), "unknown entities and bare & stay literal")
        #expect(!text.contains("alert(1)"))
        #expect(!text.contains("<p>"))
    }

    @Test("a 2 MB body with many tags and entities completes in linear time")
    func largeBodyIsLinear() {
        let chunk = "<p>测试&nbsp;&#8203;<b>粗体</b></p>"
        let html = "<html><body>" + String(repeating: chunk, count: 70_000) + "</body></html>"
        #expect(html.utf8.count > 1_500_000)

        let start = CFAbsoluteTimeGetCurrent()
        let text = HTMLText.plainText(from: html)
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        #expect(text.contains("测试"))
        #expect(text.contains("粗体"))
        #expect(!text.contains("&nbsp;"))
        // The previous O(n²) tag/entity loops took >15 s on a real 2 MB forward body;
        // 3 s is a generous regression guard for slow CI machines.
        #expect(elapsed < 3.0, "plainText took \(elapsed)s")
    }
}
