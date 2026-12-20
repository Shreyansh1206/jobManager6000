package dev.jobmanager.jobmanager_app

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.widget.Toast
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * Downloads a new version of this app from your own server and hands it to Android's installer.
 * Android itself refuses any file that isn't signed with the same key as the installed app.
 */
object Updater {
    fun build(context: Context): Long {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        return if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else @Suppress("DEPRECATION") info.versionCode.toLong()
    }

    /** Runs off the main thread. Throws IOException when the download is incomplete or doesn't match [sha256]. */
    fun install(context: Context, sha256: String) {
        val saved = JSONObject(File(context.filesDir, "connection.json").readText())
        val apk = File(context.cacheDir, "update.apk")
        val connection = URL(saved.getString("server").trimEnd('/') + "/api/v1/app/file").openConnection() as HttpURLConnection
        connection.connectTimeout = 15000
        connection.readTimeout = 30000
        connection.instanceFollowRedirects = false
        connection.setRequestProperty("Authorization", "Bearer " + saved.getString("token"))
        val hash = MessageDigest.getInstance("SHA-256")
        try {
            if (connection.responseCode != 200) throw IOException("The server answered ${connection.responseCode}")
            connection.inputStream.use { from ->
                apk.outputStream().use { to ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        val n = from.read(buffer)
                        if (n < 0) break
                        hash.update(buffer, 0, n)
                        to.write(buffer, 0, n)
                    }
                }
            }
        } finally {
            connection.disconnect()
        }
        if (hash.digest().joinToString("") { "%02x".format(it) } != sha256) {
            apk.delete()
            throw IOException("The download didn't match")
        }
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        // Once the app has updated itself once, Android may skip its own confirmation.
        if (Build.VERSION.SDK_INT >= 31) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("app", 0, apk.length()).use { to ->
                apk.inputStream().use { it.copyTo(to) }
                session.fsync(to)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            session.commit(PendingIntent.getBroadcast(context, id, Intent(context, InstallReceiver::class.java), flags).intentSender)
        }
        apk.delete()
    }
}

/** Hears back from Android's installer. Not reachable by other apps. */
class InstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirm = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                else @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_INTENT)
                confirm?.let { context.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            }
            PackageInstaller.STATUS_SUCCESS, PackageInstaller.STATUS_FAILURE_ABORTED -> Unit
            else -> Toast.makeText(context, "Update failed: " + intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE), Toast.LENGTH_LONG).show()
        }
    }
}
