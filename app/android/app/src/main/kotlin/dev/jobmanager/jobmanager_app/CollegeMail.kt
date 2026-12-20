package dev.jobmanager.jobmanager_app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.util.Calendar
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Your college password, encrypted with a key that never leaves Android's key store. */
object MailVault {
    private const val NAME = "college mail"
    private fun file(context: Context) = File(context.noBackupFilesDir, "college_mail")

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(NAME, null) as SecretKey?)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(
                KeyGenParameterSpec.Builder(NAME, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build(),
            )
        }.generateKey()
    }

    @Synchronized
    fun write(context: Context, text: String?) {
        if (text == null) {
            file(context).delete()
            KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(NAME)
            return
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        file(context).writeBytes(cipher.iv + cipher.doFinal(text.toByteArray()))
    }

    @Synchronized
    fun read(context: Context): String? {
        val file = file(context)
        if (!file.exists()) return null
        val saved = file.readBytes()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, saved, 0, 12)) }
        return String(cipher.doFinal(saved, 12, saved.size - 12))
    }
}

/** Looks in your college inbox for emails about your applications and passes only those to your server. Works while the app is closed. */
object CollegeMail {
    private const val HOST = "qasid.iitk.ac.in" // fixed here, so nothing else can decide where the password goes

    fun check(context: Context, connection: File) {
        try {
            val account = JSONObject(MailVault.read(context) ?: return)
            if (account.optBoolean("refused")) return
            val saved = JSONObject(connection.readText())
            val server = saved.getString("server").trimEnd('/') + "/api/v1/"
            val token = saved.getString("token")
            val watch = JSONObject(call(server + "mailbox", token))
            fun list(key: String) = watch.getJSONArray(key).let { a -> List(a.length()) { a.getString(it) } }
            val from = Calendar.getInstance().apply { add(Calendar.DAY_OF_MONTH, -watch.getInt("days").coerceIn(1, 30)) }
            val queries = Imap.lookFor(list("people"), list("refs"), list("names"), list("sites"),
                from.get(Calendar.DAY_OF_MONTH), from.get(Calendar.MONTH) + 1, from.get(Calendar.YEAR))
            Imap.secure(HOST, 993).use { imap ->
                try {
                    imap.signIn(account.getString("user"), account.getString("password"), ::base64)
                } catch (e: PasswordRefused) {
                    MailVault.write(context, account.put("refused", true).toString())
                    return
                }
                val box = imap.inbox()
                val found = queries.flatMap { imap.search(it) }.toSet()
                val fresh = JSONObject(call(server + "mailbox/new", token, JSONObject().put("box", box).put("uids", JSONArray(found)))).getJSONArray("uids")
                for (uid in List(fresh.length()) { fresh.getLong(it) }.filter { it in found }.sorted().take(40)) {
                    val raw = imap.fetch(uid) ?: continue
                    call(server + "mailbox/message", token, JSONObject().put("box", box).put("uid", uid).put("raw", base64(raw)))
                }
            }
        } catch (e: IOException) {
            // Out of reach. The next check picks up whatever was missed.
        } catch (e: JSONException) {
            // Not an answer from Job Manager.
        } catch (e: GeneralSecurityException) {
            // The password can't be read, so the app will ask for it again.
        }
    }

    private fun base64(bytes: ByteArray) = Base64.encodeToString(bytes, Base64.NO_WRAP)

    private fun call(url: String, token: String, body: JSONObject? = null): String {
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 15000
            connection.readTimeout = 60000
            connection.instanceFollowRedirects = false // the token must not travel to another address
            connection.setRequestProperty("Authorization", "Bearer $token")
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json")
                connection.outputStream.use { it.write(body.toString().toByteArray()) }
            }
            if (connection.responseCode != 200) throw IOException("refused")
            return connection.inputStream.bufferedReader().use { it.readText() }
        } finally {
            connection.disconnect()
        }
    }
}
