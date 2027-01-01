//
//  CardHTMLBuilderScriptTests.swift
//  AmgiAppTests
//

import Testing
@testable import ReviewFeature

@MainActor
@Suite("Card script deferral")
struct CardHTMLBuilderScriptTests {
    @Test func preservesJsonDataScriptWithEmbeddedTypeAttributeByteForByte() {
        let html = #"""
<script class="anki-final-reviewed-data" type="application/json" data-as-src="_as_2e995e38362d8b83705a180b.js" data-as-sha="2e995e38362d8b83705a180b448f5b39e26af2761b37b36f12bd617481fdabf1" data-as-index-src="_as_a004c75194baea8a2c7d38d1.js" data-as-index-sha="a004c75194baea8a2c7d38d18a7b0142c7d0179f26ff8c7e50c01b766f677310" data-as-original-open="&lt;script class=&quot;anki-final-reviewed-data&quot; type=&quot;application/json&quot;&gt;">{}</script><span hidden="" style="display:none!important" aria-hidden="true" data-study-script-transport="v1"></span>
"""#
        #expect(CardWebView.deferCardScripts(in: html) == html)
    }

    @Test func preservesOtherNonExecutableDataScripts() {
        let html = #"""
<script type="application/ld+json">{"@type":"Thing","snippet":"<script>alert(1)</script>"}</script>
<script type="importmap">{"imports":{}}</script>
<script type="text/template"><script>notExecutable()</script></script>
<script type=application/json>{"ok":true}</script>
"""#
        #expect(CardWebView.deferCardScripts(in: html) == html)
    }

    @Test func replacesOnlyTopLevelTypeAttributeOnExecutableScripts() {
        let input = #"<script type="text/javascript" data-foo="type=&quot;bar&quot;">console.log(1)</script>"#
        let expected = #"<script type="application/x-amgi-card-script" data-amgi-card-script="1" data-foo="type=&quot;bar&quot;">console.log(1)</script>"#
        #expect(CardWebView.deferCardScripts(in: input) == expected)
    }

    @Test func defersClassicModuleAndMimeParameterScripts() {
        let input = #"""
<script>run()</script>
<script type="" src="_empty.js"></script>
<script type="application/javascript; charset=utf-8" defer>ok()</script>
<script type="module" src="_mod.js"></script>
"""#
        let expected = #"""
<script type="application/x-amgi-card-script" data-amgi-card-script="1">run()</script>
<script type="application/x-amgi-card-script" data-amgi-card-script="1" src="_empty.js"></script>
<script type="application/x-amgi-card-script" data-amgi-card-script="1" defer>ok()</script>
<script type="application/x-amgi-card-script" data-amgi-card-script="1" data-amgi-script-type="module" src="_mod.js"></script>
"""#
        #expect(CardWebView.deferCardScripts(in: input) == expected)
    }

    @Test func respectsQuotedAngleBracketsScriptBodiesAndComments() {
        let input = #"""
<!-- <script>ignoredInComment()</script> -->
<script data-expr="a > b" type="text/javascript">const s = "<script>literal</script>";</script>
"""#
        let expected = #"""
<!-- <script>ignoredInComment()</script> -->
<script type="application/x-amgi-card-script" data-amgi-card-script="1" data-expr="a > b">const s = "<script>literal</script>";</script>
"""#
        #expect(CardWebView.deferCardScripts(in: input) == expected)
    }
}
