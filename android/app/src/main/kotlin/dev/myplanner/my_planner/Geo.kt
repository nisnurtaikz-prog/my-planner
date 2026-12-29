package dev.myplanner.my_planner

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import androidx.core.app.NotificationCompat
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingEvent
import com.google.android.gms.location.GeofencingRequest
import com.google.android.gms.location.LocationServices
import es.antonborri.home_widget.HomeWidgetBackgroundReceiver
import org.json.JSONArray
import org.json.JSONObject

/**
 * Геоуведомления (wiki geonotify) через системные геозоны Play Services: срабатывают и при убитом приложении.
 * Список зон (JSON из Dart, `activeGeofences`) хранится здесь же — для приёмника и перерегистрации после перезагрузки.
 */
object Geo {
    private const val PREFS = "geo"
    private const val MAX = 100 // предел системы на приложение
    const val DONE = "dev.myplanner.GEO_DONE"
    const val SNOOZE = "dev.myplanner.GEO_SNOOZE"
    const val SHOW = "dev.myplanner.GEO_SHOW"

    fun sync(ctx: Context, json: String): String? {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString("zones", json).apply()
        return register(ctx)
    }

    /** null — ок (или зон нет); "noPermission" — нет доступа к геолокации, зоны не поставлены. */
    fun register(ctx: Context): String? {
        val zones = zones(ctx)
        val client = LocationServices.getGeofencingClient(ctx)
        val pi = pending(ctx)
        val ok = ctx.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (zones.length() > 0 && !ok) {
            client.removeGeofences(pi)
            return "noPermission"
        }
        client.removeGeofences(pi).addOnCompleteListener {
            if (zones.length() == 0) return@addOnCompleteListener
            val list = (0 until minOf(zones.length(), MAX)).map { i ->
                val z = zones.getJSONObject(i)
                Geofence.Builder()
                    .setRequestId(z.getString("id"))
                    .setCircularRegion(z.getDouble("lat"), z.getDouble("lng"), z.getDouble("radius").toFloat())
                    .setExpirationDuration(Geofence.NEVER_EXPIRE)
                    .setTransitionTypes(if (z.getBoolean("enter")) Geofence.GEOFENCE_TRANSITION_ENTER else Geofence.GEOFENCE_TRANSITION_EXIT)
                    .build()
            }
            // Срабатывание — только на пересечении границы (wiki), а не сразу при постановке, если уже внутри.
            val req = GeofencingRequest.Builder().setInitialTrigger(0).addGeofences(list).build()
            try {
                client.addGeofences(req, pi).addOnFailureListener { e -> lastError(ctx, "$e") }
                    .addOnSuccessListener { lastError(ctx, "") }
            } catch (e: SecurityException) {
                lastError(ctx, "$e")
            }
        }
        return null
    }

    fun lastError(ctx: Context): String = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("error", "") ?: ""

    private fun lastError(ctx: Context, e: String) =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString("error", e).apply()

    private fun zones(ctx: Context) = JSONArray(ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("zones", "[]"))

    // Геозонам нужен MUTABLE: система дописывает в интент событие.
    private fun pending(ctx: Context): PendingIntent = PendingIntent.getBroadcast(
        ctx, 0, Intent(ctx, GeoReceiver::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
    )

    fun zone(ctx: Context, id: String): JSONObject? {
        val zones = zones(ctx)
        return (0 until zones.length()).map { zones.getJSONObject(it) }.firstOrNull { it.getString("id") == id }
    }

    /** Убрать зону из сохранённого списка — иначе вернётся после перезагрузки (до следующей синхронизации из Dart). */
    fun drop(ctx: Context, id: String) {
        val zones = zones(ctx)
        val rest = JSONArray()
        for (i in 0 until zones.length()) if (zones.getJSONObject(i).getString("id") != id) rest.put(zones.getJSONObject(i))
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString("zones", rest.toString()).apply()
    }

    /** Задача ещё открыта? Читаем базу Dart напрямую; не смогли прочитать — считаем открытой (лучше лишнее уведомление). */
    private fun isOpen(ctx: Context, id: String): Boolean {
        val dir = ctx.getDatabasePath("planner.db").parentFile
        val name = if (java.io.File(dir, "demo.on").exists()) "demo_planner.db" else "planner.db" // как Env._prefix
        return try {
            SQLiteDatabase.openDatabase(java.io.File(dir, name).path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                db.rawQuery("SELECT 1 FROM tasks WHERE id = ? AND status = 'open' AND deleted_at IS NULL", arrayOf(id))
                    .use { it.moveToFirst() }
            }
        } catch (e: Exception) {
            true
        }
    }

    fun cancel(ctx: Context, id: String) =
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel("geo", id.hashCode())

    fun notify(ctx: Context, id: String) {
        val z = zone(ctx, id) ?: return // задачу уже выполнили или убрали место
        if (!isOpen(ctx, id)) { // закрыли в фоне (виджет, обычное уведомление) — зона ещё не снята из Dart
            drop(ctx, id)
            LocationServices.getGeofencingClient(ctx).removeGeofences(listOf(id))
            return
        }
        val nid = id.hashCode()
        // Тап — как у обычного напоминания: flutter_local_notifications отдаст payload в Dart и откроется задача.
        val open = Intent(ctx, MainActivity::class.java)
            .setAction("SELECT_NOTIFICATION")
            .putExtra("payload", "$id|geo|n")
            .putExtra("notificationId", nid)
        val pi = PendingIntent.getActivity(ctx, nid, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(ctx, "reminders_v1") // канал создаёт Dart (chReminders)
            .setSmallIcon(R.drawable.ic_stat_notify)
            .setContentTitle(z.getString("title"))
            .setContentText(z.optString("text", z.optString("label"))) // без text — зоны, сохранённые до обновления приложения
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(pi)
            .setAutoCancel(true)
            .addAction(0, z.optString("doneText", "Выполнить"), action(ctx, DONE, id))
            .addAction(0, z.optString("snoozeText", "Отложить"), action(ctx, SNOOZE, id))
            .build()
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify("geo", nid, n)
    }
}

private fun Geo.action(ctx: Context, act: String, id: String): PendingIntent = PendingIntent.getBroadcast(
    ctx, (act + id).hashCode(), Intent(ctx, GeoReceiver::class.java).setAction(act).putExtra("id", id),
    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
)

/** «Выполнить»: убрать уведомление и зону, а саму задачу закрыть тем же фоновым изолятом, что и галочка виджета. */
fun Geo.done(ctx: Context, id: String) {
    cancel(ctx, id)
    drop(ctx, id)
    LocationServices.getGeofencingClient(ctx).removeGeofences(listOf(id))
    ctx.sendBroadcast(
        Intent(ctx, HomeWidgetBackgroundReceiver::class.java)
            .setAction("es.antonborri.home_widget.action.BACKGROUND")
            .setData(Uri.parse("myplanner://done?id=" + Uri.encode(id)))
    )
}

/** «Отложить»: показать то же уведомление ещё раз через N минут (как у обычных напоминаний, `snooze` из Dart). */
fun Geo.snooze(ctx: Context, id: String, minutes: Int) {
    cancel(ctx, id)
    val pi = action(ctx, SHOW, id)
    val at = System.currentTimeMillis() + minutes * 60_000L
    val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
    if (android.os.Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms()) am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
    else am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
}

/** Срабатывание геозоны; после перезагрузки и обновления приложения зоны пропадают — ставим заново. */
class GeoReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                Geo.register(ctx)
                return
            }
            Geo.DONE, Geo.SNOOZE, Geo.SHOW -> {
                val id = intent.getStringExtra("id") ?: return
                when (intent.action) {
                    Geo.DONE -> Geo.done(ctx, id)
                    Geo.SNOOZE -> Geo.snooze(ctx, id, Geo.zone(ctx, id)?.optInt("snooze", 10) ?: 10)
                    else -> Geo.notify(ctx, id)
                }
                return
            }
        }
        val ev = GeofencingEvent.fromIntent(intent) ?: return
        if (ev.hasError()) return
        for (g in ev.triggeringGeofences ?: emptyList()) Geo.notify(ctx, g.requestId)
    }
}
