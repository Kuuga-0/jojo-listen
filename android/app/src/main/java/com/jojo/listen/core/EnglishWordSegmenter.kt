package com.jojo.listen.core

/**
 * English word segmentation — a faithful Kotlin port of the desktop's
 * `src/lib/subtitle/segmenter.ts` fallback path (no `Intl.Segmenter` on the
 * JVM): splits text into individual words, handling contractions
 * ("don't", "I'm"), hyphen chains ("state-of-the-art"), decimals ("3.14"),
 * and keeping punctuation as separate non-clickable tokens so the line
 * reassembles exactly.
 */
object EnglishWordSegmenter {

    private val CONTRACTION_SUFFIXES = listOf(
        "n't", "'m", "'re", "'s", "'ve", "'ll", "'d",
    )

    private val PUNCTUATION = setOf(
        ',', '.', '!', '?', ':', ';',
        '(', ')', '[', ']', '{', '}',
        '"', '\'', '`',
        '—', '–', // em-dash, en-dash
        '-', '/', '\\',
        '&', '*', '%', '$', '#', '@',
        '+', '=', '<', '>', '|', '~', '^',
    )

    /** True for words containing an apostrophe ending a known contraction. */
    fun isContraction(word: String): Boolean {
        if ("'" !in word) return false
        val lower = word.lowercase()
        return CONTRACTION_SUFFIXES.any { lower.endsWith(it) }
    }

    fun isPunctuationChar(ch: Char): Boolean = ch in PUNCTUATION

    private fun isDigits(s: String): Boolean =
        s.isNotEmpty() && s.all { it in '0'..'9' }

    private fun isLetter(ch: Char): Boolean = ch in 'a'..'z' || ch in 'A'..'Z'

    private fun isDigit(ch: Char): Boolean = ch in '0'..'9'

    private fun isWhitespace(ch: Char): Boolean =
        ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'

    /** Segment [text] into ordered [WordToken]s. */
    fun segment(text: String): List<WordToken> {
        if (text.isBlank()) return emptyList()
        val result = mutableListOf<WordToken>()
        var i = 0
        while (i < text.length) {
            val ch = text[i]
            if (isWhitespace(ch)) {
                i++
                continue
            }
            val start = i
            if (isLetter(ch) || isDigit(ch)) {
                val word = StringBuilder()
                wordLoop@ while (i < text.length) {
                    val c = text[i]
                    if (isWhitespace(c)) break
                    when {
                        // Apostrophe inside a word: contraction ("don't").
                        c == '\'' && i + 1 < text.length && isLetter(text[i + 1]) -> {
                            word.append(c); i++
                        }
                        // Hyphen: keep only while chaining ("well-known").
                        c == '-' && i + 1 < text.length && isLetter(text[i + 1]) -> {
                            word.append(c); i++
                        }
                        // Decimal point between digits ("3.14").
                        c == '.' && isDigits(word.toString()) &&
                            i + 1 < text.length && isDigit(text[i + 1]) -> {
                            word.append(c); i++
                        }
                        isPunctuationChar(c) -> break@wordLoop
                        else -> {
                            word.append(c); i++
                        }
                    }
                }
                if (word.isNotEmpty()) {
                    result.add(
                        WordToken(
                            word = word.toString(),
                            isPunctuation = false,
                            startIndex = start,
                            endIndex = start + word.length,
                        ),
                    )
                }
            } else {
                result.add(
                    WordToken(
                        word = ch.toString(),
                        isPunctuation = true,
                        startIndex = start,
                        endIndex = start + 1,
                    ),
                )
                i++
            }
        }
        return result
    }
}
