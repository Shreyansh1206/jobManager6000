package dev.jobmanager.jobmanager_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

/** Asks your server for new notifications and shows them. Works while the app is closed. */
class AlertWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result = synchronized(lock) {
        val file = File(applicationContext.filesDir, "connection.json") // written by the app when it pairs
        if (!file.exists()) {
            stop(applicationContext)
            return Result.success()
        }
        var waiting = false
        CollegeMail.check(applicationContext, file) // first, so a reply it finds is announced right away
        try {
            val saved = JSONObject(file.readText())
            val prefs = applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val url = URL(saved.getString("server").trimEnd('/') + "/api/v1/notices?after=" + prefs.getLong(SEEN, -1))
            val connection = url.openConnection() as HttpURLConnection
            connection.connectTimeout = 15000
            connection.readTimeout = 15000
            connection.instanceFollowRedirects = false // the token must not travel to another address
            connection.setRequestProperty("Authorization", "Bearer " + saved.getString("token"))
            try {
                if (connection.responseCode == 200) {
                    val answer = JSONObject(connection.inputStream.bufferedReader().use { it.readText() })
                    val items = answer.getJSONArray("items")
                    for (i in 0 until items.length()) show(items.getJSONObject(i))
                    waiting = answer.optInt("waiting") > 0
                    prefs.edit().putLong(SEEN, answer.getLong("last")).apply()
                }
            } finally {
                connection.disconnect()
            }
        } catch (e: IOException) {
            // Out of reach, for example with Tailscale off. The next check picks up whatever was missed.
        } catch (e: JSONException) {
            // Not an answer from Job Manager.
        }
        // After you leave with a question open, look again every little while instead of at the next regular check.
        return if (waiting && tags.contains(NOW) && runAttemptCount < 8) Result.retry() else Result.success()
    }

    private fun show(item: JSONObject) {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        val id = item.getInt("id")
        val open = Intent(applicationContext, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra("screen", item.optString("screen"))
            .putExtra("job_id", item.optInt("job_id", 0))
        val tap = PendingIntent.getActivity(applicationContext, id, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        manager.notify(
            id,
            NotificationCompat.Builder(applicationContext, CHANNEL)
                .setSmallIcon(R.drawable.ic_alert)
                .setColor(0xFF7FB3A0.toInt())
                .setContentTitle(item.optString("title"))
                .setContentText(item.optString("body"))
                .setStyle(NotificationCompat.BigTextStyle().bigText(item.optString("body")))
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setContentIntent(tap)
                .setAutoCancel(true)
                .build(),
        )
    }

    companion object {
        private const val PREFS = "alerts"
        private const val SEEN = "seen"
        private const val CHANNEL = "updates"
        private const val REGULAR = "alerts"
        private const val NOW = "check now"
        private val lock = Any()
        private val online = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

        fun start(context: Context) {
            context.getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "Replies and strong matches", NotificationManager.IMPORTANCE_DEFAULT),
            )
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                REGULAR,
                ExistingPeriodicWorkPolicy.KEEP,
                PeriodicWorkRequestBuilder<AlertWorker>(15, TimeUnit.MINUTES).setConstraints(online).build(), // Android's shortest interval
            )
        }

        fun checkNow(context: Context) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                NOW,
                ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<AlertWorker>().setConstraints(online).addTag(NOW).setBackoffCriteria(BackoffPolicy.LINEAR, 15, TimeUnit.SECONDS).build(),
            )
        }

        fun stop(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(REGULAR)
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
        }
    }
}
