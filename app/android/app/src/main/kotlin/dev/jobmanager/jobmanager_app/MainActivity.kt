package dev.jobmanager.jobmanager_app

import android.Manifest
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var picking: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jobmanager/alerts").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        AlertWorker.start(applicationContext)
                        if (Build.VERSION.SDK_INT >= 33 && !allowed()) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
                        result.success(null)
                    }
                    "stop" -> { AlertWorker.stop(applicationContext); result.success(null) }
                    "mail_read" -> try {
                        result.success(MailVault.read(applicationContext))
                    } catch (e: Exception) { // the key is gone, for example after a restore
                        MailVault.write(applicationContext, null)
                        result.success(null)
                    }
                    "mail_write" -> try {
                        MailVault.write(applicationContext, call.arguments as String?)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("vault", "Couldn't store it", null)
                    }
                    "check" -> { AlertWorker.checkNow(applicationContext); result.success(null) }
                    "allowed" -> result.success(allowed())
                    "build" -> result.success(Updater.build(applicationContext))
                    "update" -> thread {
                        val problem = try {
                            Updater.install(applicationContext, call.arguments as String)
                            null
                        } catch (e: Exception) { // reported in the app
                            e.message ?: "Couldn't update"
                        }
                        runOnUiThread { if (problem == null) result.success(null) else result.error("update", problem, null) }
                    }
                    "settings" -> {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
                        result.success(null)
                    }
                    "compose" -> try {
                        compose(call.argument<String>("to")!!, call.argument<String>("subject")!!, call.argument<String>("body")!!, call.argument<String>("file"))
                        result.success(null)
                    } catch (e: ActivityNotFoundException) {
                        result.error("compose", "No mail app was found on this phone", null)
                    }
                    "opened" -> {
                        val found = target(intent)
                        clear(intent)
                        withPictures(found) { result.success(it) }
                    }
                    "pick" -> {
                        picking?.success(null)
                        picking = result
                        try {
                            startActivityForResult(
                                Intent(Intent.ACTION_GET_CONTENT).setType("image/*").addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true),
                                PICK,
                            )
                        } catch (e: ActivityNotFoundException) {
                            picking = null
                            result.error("pick", "No gallery was found on this phone", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        target(intent)?.let { found ->
            clear(intent)
            withPictures(found) { channel?.invokeMethod("open", it) }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK) return super.onActivityResult(requestCode, resultCode, data)
        val answer = picking ?: return
        picking = null
        val many = data?.clipData
        val uris = if (many != null) List(many.itemCount) { many.getItemAt(it).uri } else listOfNotNull(data?.data)
        withPictures(mapOf("images" to uris)) { answer.success(it?.get("images")) }
    }

    /** Swaps the addresses of shared pictures for the pictures themselves, off the main thread. */
    private fun withPictures(found: Map<String, Any>?, then: (Map<String, Any>?) -> Unit) {
        val uris = (found?.get("images") as? List<*>)?.filterIsInstance<Uri>()
        if (uris == null) return then(found)
        thread {
            val pictures = Screenshots.read(contentResolver, uris)
            runOnUiThread { then(found + ("images" to pictures)) }
        }
    }

    /** Opens your mail app with everything filled in. You press Send there. */
    private fun compose(to: String, subject: String, body: String, file: String?) {
        val intent = Intent(Intent.ACTION_SEND)
            .setType(if (file == null) "text/plain" else "application/pdf")
            .putExtra(Intent.EXTRA_EMAIL, arrayOf(to))
            .putExtra(Intent.EXTRA_SUBJECT, subject)
            .putExtra(Intent.EXTRA_TEXT, body)
        intent.selector = Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:")) // mail apps only
        if (file != null) {
            val uri = FileProvider.getUriForFile(this, "$packageName.mail", File(file))
            intent.putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            intent.clipData = ClipData.newRawUri("", uri)
        }
        startActivity(intent)
    }

    private fun allowed() = getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    /** What a tapped notification or shared text points at, or null for a normal launch. */
    private fun target(intent: Intent?): Map<String, Any>? {
        if (intent != null && shares(intent) && intent.type?.startsWith("image/") == true) {
            val many = if (intent.action == Intent.ACTION_SEND) listOfNotNull(stream(intent)) else streams(intent)
            return if (many.isEmpty()) null else mapOf("screen" to "add", "text" to (intent.getStringExtra(Intent.EXTRA_TEXT) ?: "").take(30000), "images" to many)
        }
        if (intent?.action == Intent.ACTION_SEND) { // "Share" from another app; only fills in a form you still have to confirm
            val text = listOfNotNull(intent.getStringExtra(Intent.EXTRA_SUBJECT), intent.getStringExtra(Intent.EXTRA_TEXT)).distinct().joinToString("\n")
            return if (text.isBlank()) null else mapOf("screen" to "add", "text" to text.take(30000))
        }
        return intent?.getStringExtra("screen")?.let { mapOf("screen" to it, "job_id" to intent.getIntExtra("job_id", 0)) }
    }

    private fun shares(intent: Intent) = intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE

    private fun stream(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)

    private fun streams(intent: Intent): List<Uri> =
        (if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else @Suppress("DEPRECATION") intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)) ?: emptyList()

    private fun clear(intent: Intent?) {
        intent?.removeExtra("screen")
        if (intent != null && shares(intent)) intent.action = Intent.ACTION_MAIN
    }

    companion object {
        private const val PICK = 7
    }
}
