package dev.myplanner.my_planner

import android.content.ActivityNotFoundException
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import android.provider.CalendarContract.Instances
import java.util.TimeZone

/**
 * Календари телефона (#60): Google-аккаунт синхронизирует их сам, мы читаем и пишем через CalendarContract.
 * Доступ (READ/WRITE_CALENDAR) запрашивает Dart — без него запросы бросают SecurityException.
 */
object DeviceCal {
    fun calendars(ctx: Context): List<Map<String, Any?>> {
        val cols = arrayOf(
            Calendars._ID, Calendars.CALENDAR_DISPLAY_NAME, Calendars.ACCOUNT_NAME, Calendars.ACCOUNT_TYPE,
            Calendars.CALENDAR_COLOR, Calendars.CALENDAR_ACCESS_LEVEL, Calendars.IS_PRIMARY,
        )
        val out = mutableListOf<Map<String, Any?>>()
        ctx.contentResolver.query(Calendars.CONTENT_URI, cols, "${Calendars.SYNC_EVENTS} = 1", null, null)?.use { c ->
            while (c.moveToNext()) out += mapOf(
                "id" to c.getLong(0).toString(),
                "name" to (c.getString(1) ?: ""),
                "account" to (c.getString(2) ?: ""),
                "accountType" to (c.getString(3) ?: ""),
                "color" to c.getInt(4),
                "writable" to (c.getInt(5) >= Calendars.CAL_ACCESS_CONTRIBUTOR),
                "primary" to (c.getInt(6) == 1),
            )
        }
        return out
    }

    /** Вхождения событий (повторы уже развёрнуты системой) в [from, to) мс у календарей [ids]; отменённые — нет. */
    fun instances(ctx: Context, from: Long, to: Long, ids: List<String>): List<Map<String, Any?>> {
        if (ids.isEmpty()) return emptyList()
        val uri = Instances.CONTENT_URI.buildUpon().also {
            ContentUris.appendId(it, from)
            ContentUris.appendId(it, to)
        }.build()
        val cols = arrayOf(
            Instances.EVENT_ID, Instances.CALENDAR_ID, Instances.TITLE, Instances.EVENT_LOCATION, Instances.DESCRIPTION,
            Instances.BEGIN, Instances.END, Instances.ALL_DAY, Instances.RRULE,
        )
        val sel = "${Instances.CALENDAR_ID} IN (${ids.joinToString(",") { "?" }}) AND " +
            "(${Instances.STATUS} IS NULL OR ${Instances.STATUS} != ${Events.STATUS_CANCELED})"
        val out = mutableListOf<Map<String, Any?>>()
        ctx.contentResolver.query(uri, cols, sel, ids.toTypedArray(), "${Instances.BEGIN} ASC")?.use { c ->
            while (c.moveToNext()) out += mapOf(
                "eventId" to c.getLong(0).toString(),
                "calId" to c.getLong(1).toString(),
                "title" to (c.getString(2) ?: ""),
                "location" to (c.getString(3) ?: ""),
                "notes" to (c.getString(4) ?: ""),
                "begin" to c.getLong(5),
                "end" to c.getLong(6),
                "allDay" to (c.getInt(7) == 1),
                "recurring" to !c.getString(8).isNullOrEmpty(),
            )
        }
        return out
    }

    /**
     * События календаря для синхронизации: начавшиеся не раньше [since] плюс уже связанные [ids]; удалённые — нет.
     * Конец без DTEND (событие с DURATION) — по длительности «P…S», иначе равен началу.
     */
    fun events(ctx: Context, calId: String, since: Long, ids: List<String>): List<Map<String, Any?>> {
        val cols = arrayOf(Events._ID, Events.TITLE, Events.DESCRIPTION, Events.DTSTART, Events.DTEND, Events.DURATION,
            Events.ALL_DAY, Events.RRULE, Events.ORIGINAL_ID)
        val base = "${Events.CALENDAR_ID} = ? AND ${Events.DELETED} = 0 AND "
        val out = linkedMapOf<String, Map<String, Any?>>()
        fun read(sel: String, args: Array<String>) = ctx.contentResolver.query(Events.CONTENT_URI, cols, base + sel, arrayOf(calId) + args, null)?.use { c ->
            while (c.moveToNext()) {
                val start = c.getLong(3)
                val end = if (!c.isNull(4)) c.getLong(4)
                    else Regex("""P(\d+)S""").find(c.getString(5) ?: "")?.groupValues?.get(1)?.toLong()?.let { start + it * 1000 } ?: start
                val id = c.getLong(0).toString()
                out[id] = mapOf(
                    "id" to id,
                    "title" to (c.getString(1) ?: ""),
                    "notes" to (c.getString(2) ?: ""),
                    "start" to start,
                    "end" to end,
                    "allDay" to (c.getInt(6) == 1),
                    // Исключение из серии (перенесённое вхождение) — тоже часть повтора.
                    "recurring" to (!c.getString(7).isNullOrEmpty() || !c.isNull(8)),
                )
            }
        }
        read("${Events.DTSTART} >= ?", arrayOf(since.toString()))
        for (chunk in ids.chunked(500)) read("${Events._ID} IN (${chunk.joinToString(",") { "?" }})", chunk.toTypedArray()) // предел SQLite — 999 параметров
        return out.values.toList()
    }

    private fun values(m: Map<*, *>) = ContentValues().apply {
        val allDay = m["allDay"] as Boolean
        put(Events.TITLE, m["title"] as String)
        put(Events.DESCRIPTION, m["notes"] as String)
        put(Events.DTSTART, (m["start"] as Number).toLong())
        put(Events.DTEND, (m["end"] as Number).toLong())
        put(Events.ALL_DAY, if (allDay) 1 else 0)
        put(Events.EVENT_TIMEZONE, if (allDay) "UTC" else TimeZone.getDefault().id) // «весь день» — в UTC (требование провайдера)
    }

    fun insert(ctx: Context, calId: String, m: Map<*, *>): String {
        val v = values(m).apply { put(Events.CALENDAR_ID, calId.toLong()) }
        return ContentUris.parseId(ctx.contentResolver.insert(Events.CONTENT_URI, v)!!).toString()
    }

    fun update(ctx: Context, id: String, m: Map<*, *>) =
        ctx.contentResolver.update(ContentUris.withAppendedId(Events.CONTENT_URI, id.toLong()), values(m), null, null)

    fun delete(ctx: Context, id: String) =
        ctx.contentResolver.delete(ContentUris.withAppendedId(Events.CONTENT_URI, id.toLong()), null, null)

    /** Открыть событие в приложении календаря (wiki: «через приложение Google-Календаря»). */
    fun open(ctx: Context, eventId: Long, begin: Long, end: Long) {
        val i = Intent(Intent.ACTION_VIEW, ContentUris.withAppendedId(Events.CONTENT_URI, eventId))
            .putExtra("beginTime", begin)
            .putExtra("endTime", end)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            ctx.startActivity(Intent(i).setPackage("com.google.android.calendar"))
        } catch (e: ActivityNotFoundException) { // нет Google Календаря — системный выбор приложения
            ctx.startActivity(i)
        }
    }
}
