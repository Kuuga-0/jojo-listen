package com.jojo.listen.core

import org.junit.Assert.assertEquals
import org.junit.Test

/** Word segmentation rules ported from the desktop segmenter, as tests. */
class EnglishWordSegmenterTest {

    private fun words(text: String): List<String> =
        EnglishWordSegmenter.segment(text).map { it.word }

    private fun punctuationFlags(text: String): List<Boolean> =
        EnglishWordSegmenter.segment(text).map { it.isPunctuation }

    @Test
    fun `contractions stay one word`() {
        assertEquals(listOf("Don't", "stop", "believing"), words("Don't stop believing"))
        assertEquals(listOf("I'm", "fine"), words("I'm fine"))
    }

    @Test
    fun `hyphen chains stay one word`() {
        assertEquals(listOf("state-of-the-art", "design"), words("state-of-the-art design"))
    }

    @Test
    fun `decimals stay one word`() {
        assertEquals(listOf("3.14", "is", "pi"), words("3.14 is pi"))
    }

    @Test
    fun `punctuation is its own muted token`() {
        val tokens = EnglishWordSegmenter.segment("Hello, world!")
        assertEquals(listOf("Hello", ",", "world", "!"), tokens.map { it.word })
        assertEquals(listOf(false, true, false, true), tokens.map { it.isPunctuation })
    }

    @Test
    fun `indices reassemble the original text`() {
        val text = "Don't judge me — it's 3.14, okay?"
        var lastEnd = 0
        EnglishWordSegmenter.segment(text).forEach { token ->
            assertEquals(text.substring(token.startIndex, token.endIndex), token.word)
            assertTrue(token.startIndex >= lastEnd)
            lastEnd = token.endIndex
        }
    }

    @Test
    fun `blank text yields no tokens`() {
        assertEquals(emptyList<String>(), words(""))
        assertEquals(emptyList<String>(), words("   "))
    }

    @Test
    fun `a lone hyphen is punctuation`() {
        val tokens = EnglishWordSegmenter.segment("well - known")
        assertEquals(listOf("well", "-", "known"), tokens.map { it.word })
    }

    private fun assertTrue(condition: Boolean) {
        org.junit.Assert.assertTrue(condition)
    }
}
