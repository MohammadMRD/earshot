package io.github.mohammadmrd.earshot.ui

import org.junit.Assert.*
import org.junit.Test

class UpdatesTest {
    private val base = "https://github.com/MohammadMRD/earshot/releases/"
    private fun release(tag: String, draft: Boolean = false, file: String = "earshot.apk",
        url: String = "${base}download/$tag/$file", page: String = "${base}tag/$tag") = """
        {"tag_name":"$tag","draft":$draft,"prerelease":true,"html_url":"$page",
         "body":"<b>News</b>\nTwo\nThree\nFour","assets":[{"name":"$file","browser_download_url":"$url"}]}
    """
    private fun read(vararg items: String) = latest(items.joinToString(",", "[", "]").byteInputStream())

    @Test fun newestAndroidPrerelease() {
        val best = requireNotNull(read(release("v0.9.0"), release("v0.10.0"), release("v1.0.0", draft = true),
            release("v2.0.0", file = "earshot.dmg"), release("v3.0.0-beta"), release("4.0.0"), release("v0.8.1")))
        assertEquals("0.10.0", best.version.toString())
        assertEquals("${base}download/v0.10.0/earshot.apk", best.download)
        assertEquals("${base}tag/v0.10.0", best.page)
        assertEquals("<b>News</b>\nTwo\nThree", best.notes)
        assertTrue(best.version > version("v0.9.0")!!)
        assertEquals(best.version, version("v0.10.0"))
        assertTrue(best.version < version("v0.10.1")!!)
    }

    @Test fun untrustedAddresses() {
        assertNull(read(release("v1.0.0", url = "https://example.org/a.apk")))
        assertNull(read(release("v1.0.0", url = "${base}download/../../a.apk")))
        assertNull(read(release("v1.0.0", url = "${base}download/%2e%2e/a.apk")))
        assertNull(read(release("v1.0.0", page = "https://example.org"))!!.page)
        assertNull(read("""{"draft":false,"tag_name":"v1.0.0","assets":[]}"""))
    }

    @Test fun malformedOrHuge() {
        for (text in listOf("[", "{}", "[] junk", " ".repeat(600_000) + "[]")) {
            assertTrue(runCatching { latest(text.byteInputStream()) }.isFailure)
        }
    }

    @Test fun dailyLimit() {
        val start = 100_000_000L
        assertEquals(0L, remaining(start, 0))
        assertEquals(86_400_000L, remaining(start, start))
        assertEquals(1L, remaining(start + 86_399_999, start))
        assertEquals(0L, remaining(start + 86_400_000, start))
    }
}
