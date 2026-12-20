package dev.jobmanager.jobmanager_app

import java.io.BufferedInputStream
import java.io.Closeable
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/** The mailbox refused the password. Trying again by itself could lock the account. */
class PasswordRefused : IOException()

/** Just enough IMAP to find emails and read them without changing anything. The same as lib/core/mail_wire.dart. */
class Imap(private val socket: Socket) : Closeable {
    private val input = BufferedInputStream(socket.getInputStream(), 1 shl 16)
    private var tag = 0

    class Line(val text: String, val blocks: List<ByteArray>)

    init {
        socket.soTimeout = 45000
        if (!line().startsWith("* OK")) throw IOException("not ready")
    }

    private fun line(): String {
        val out = StringBuilder()
        while (true) {
            val c = input.read()
            if (c < 0) throw IOException("closed")
            if (c == 10) return out.removeSuffix("\r").toString()
            if (out.length > 1_000_000) throw IOException("unexpected answer")
            out.append(c.toChar())
        }
    }

    private fun block(size: Int): ByteArray {
        if (size > 4_000_000) throw IOException("unexpected answer")
        val out = ByteArray(size)
        var at = 0
        while (at < size) {
            val n = input.read(out, at, size - at)
            if (n < 0) throw IOException("closed")
            at += n
        }
        return out
    }

    private fun send(text: String) {
        socket.getOutputStream().write((text + "\r\n").toByteArray(Charsets.US_ASCII))
        socket.getOutputStream().flush()
    }

    private fun run(command: String, then: String? = null): List<Line> {
        val mine = "j${++tag}"
        var more = then
        send("$mine $command")
        val answer = mutableListOf<Line>()
        while (true) {
            var text = line()
            val blocks = mutableListOf<ByteArray>()
            while (true) {
                val m = BLOCK.find(text) ?: break
                blocks.add(block(m.groupValues[1].toInt()))
                text = text.substring(0, m.range.first) + line()
            }
            if (text.startsWith("+") && more != null) {
                send(more)
                more = null
            } else if (text.startsWith("$mine ")) {
                val result = text.substring(mine.length + 1)
                if (result.startsWith("OK", true)) return answer
                throw IOException(result)
            } else {
                answer.add(Line(text, blocks))
            }
        }
    }

    fun signIn(user: String, password: String, base64: (ByteArray) -> String) {
        try {
            run("AUTHENTICATE PLAIN", base64("\u0000$user\u0000$password".toByteArray()))
        } catch (e: IOException) {
            val said = e.message ?: ""
            if (said.startsWith("NO", true) && !BUSY.containsMatchIn(said)) throw PasswordRefused()
            throw e
        }
    }

    /** Opens the inbox read-only. */
    fun inbox(): Long = run("EXAMINE INBOX").firstNotNullOfOrNull { VALIDITY.find(it.text) }?.groupValues?.get(1)?.toLong() ?: 0

    fun search(query: String): Set<Long> =
        run("UID SEARCH $query").filter { it.text.startsWith("* SEARCH") }.flatMap { it.text.substring(8).trim().split(" ") }.mapNotNull { it.toLongOrNull() }.toSet()

    fun fetch(uid: Long): ByteArray? =
        run("UID FETCH $uid (BODY.PEEK[]<0.$MOST_BYTES>)").firstOrNull { it.text.contains("FETCH") && it.blocks.isNotEmpty() }?.blocks?.first()

    override fun close() = socket.close()

    companion object {
        private const val MOST_BYTES = 900000
        private val BLOCK = Regex("""\{(\d+)\}$""")
        private val VALIDITY = Regex("""UIDVALIDITY (\d+)""")
        private val BUSY = Regex("UNAVAILABLE|INUSE|LIMIT|SERVERBUG", RegexOption.IGNORE_CASE)

        /** Encrypted, and only to a server whose certificate is valid for this name. */
        fun secure(host: String, port: Int): Imap {
            val plain = Socket()
            try {
                plain.connect(InetSocketAddress(host, port), 20000)
                plain.soTimeout = 20000
                val socket = (SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(plain, host, port, true) as SSLSocket
                socket.sslParameters = socket.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS" }
                socket.startHandshake()
                return Imap(socket)
            } catch (e: IOException) {
                plain.close()
                throw e
            }
        }

        private val MONTHS = listOf("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
        private val SITES = setOf("ashbyhq.com", "lever.co", "greenhouse.io", "greenhouse-mail.io", "internshala.com", "unstop.com")
        private val PERSON = Regex("""[^\s"\\@]+@[^\s"\\@]+\.[^\s"\\@]+""")
        private val REF = Regex("""<[^\s"\\<>]+@[^\s"\\<>]+>""")
        private val NAME = Regex("""[a-z0-9 ]{6,}""")

        /** The searches to run. Anything else is dropped, so no list from the server can match your whole inbox. */
        fun lookFor(people: List<String>, refs: List<String>, names: List<String>, sites: List<String>, day: Int, month: Int, year: Int): List<String> {
            val since = "SINCE $day-${MONTHS[month - 1]}-$year"
            fun List<String>.fit(shape: Regex) = filter { v -> v.length < 250 && v.all { it.code in 32..126 } && shape.matches(v) }.take(100)
            return people.fit(PERSON).map { "$since FROM \"$it\"" } +
                refs.fit(REF).map { "$since OR HEADER References \"$it\" HEADER In-Reply-To \"$it\"" } +
                names.fit(NAME).map { "$since OR SUBJECT \"$it\" FROM \"$it\"" } +
                sites.filter { it in SITES }.map { "$since FROM \"$it\"" }
        }
    }
}
