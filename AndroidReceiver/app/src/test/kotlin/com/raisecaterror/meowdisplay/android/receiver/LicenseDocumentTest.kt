package com.raisecaterror.meowdisplay.android.receiver

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LicenseDocumentTest {
    /** The Licenses page shows every line of the texts the app carries, in order. */
    @Test
    fun paragraphsLoseNoText() {
        for (document in LicenseDocument.entries) {
            val text = File("src/main/assets/${document.asset}").readText()
            fun lines(text: String) = text.lines().filter { it.isNotBlank() }
            val paragraphs = licenseParagraphs(text)
            assertEquals(document.asset, lines(text), paragraphs.flatMap(::lines))
            assertTrue(document.asset, paragraphs.size > 20)
        }
    }
}
