package dev.jobmanager.jobmanager_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.net.Socket
import java.util.Base64

class ImapTest {
    private val encode = { b: ByteArray -> Base64.getEncoder().encodeToString(b) }

    @Test
    fun onlyNarrowSearchesAreRun() {
        val q = Imap.lookFor(listOf("a@b.com", "@iitk.ac.in", "x\" ALL \"", "é@b.com"), listOf("<1@x>", "ALL"), listOf("acme labs", "ab", "x\") ALL"), listOf("lever.co", "iitk.ac.in"), 6, 12, 2026)
        assertEquals(
            listOf(
                "SINCE 6-Dec-2026 FROM \"a@b.com\"", "SINCE 6-Dec-2026 OR HEADER References \"<1@x>\" HEADER In-Reply-To \"<1@x>\"",
                "SINCE 6-Dec-2026 OR SUBJECT \"acme labs\" FROM \"acme labs\"", "SINCE 6-Dec-2026 FROM \"lever.co\"",
            ),
            q,
        )
    }

    /** Against a real IMAP server on this computer: pymap with its demo mailbox. */
    @Test
    fun readsARealMailbox() {
        val port = System.getenv("TEST_IMAP_PORT")?.toIntOrNull()
        assumeTrue(port != null)
        Imap(Socket("127.0.0.1", port!!)).use { assertThrows(PasswordRefused::class.java) { it.signIn("demouser", "wrong", encode) } }
        Imap(Socket("127.0.0.1", port)).use { imap ->
            imap.signIn("demouser", "demopass", encode)
            assertTrue(imap.inbox() > 0)
            val all = imap.search("ALL")
            assertTrue(all.isNotEmpty())
            for (uid in all) assertTrue(String(imap.fetch(uid)!!).contains("From:", true))
            assertTrue(imap.search("SINCE 1-Jan-2000 OR SUBJECT \"nothing here\" FROM \"nothing here\"").isEmpty())
            assertEquals(null, imap.fetch(99999))
        }
    }

    /** The college server itself, without signing in. */
    @Test
    fun checksWhoItIsTalkingTo() {
        assumeTrue(System.getenv("TEST_LIVE") != null)
        val host = "qasid.iitk.ac.in"
        Imap.secure(host, 993).close()
        assertThrows(IOException::class.java) { Imap.secure(InetAddress.getByName(host).hostAddress!!, 993) } // the same server under a name its certificate doesn't cover
    }
}
