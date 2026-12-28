package dev.myplanner.my_planner

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import es.antonborri.home_widget.HomeWidgetBackgroundReceiver
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import org.json.JSONArray
import org.json.JSONObject

/** Вид виджетов (Настройки → Виджеты): тема system|light|dark и прозрачность фона, общие для всех. */
object WidgetStyle {
    class Colors(val bg: Int, val text: Int, val muted: Int)

    fun num(d: SharedPreferences, k: String, def: Int) = (d.all[k] as? Number)?.toInt() ?: def

    fun colors(ctx: Context, d: SharedPreferences): Colors {
        val dark = when (d.getString("theme", "system")) {
            "light" -> false
            "dark" -> true
            else -> (ctx.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        }
        return if (dark) Colors(0xFF232323.toInt(), 0xFFEDEDED.toInt(), 0xFF9A9A9A.toInt())
        else Colors(Color.WHITE, 0xFF1F1F1F.toInt(), 0xFF7A7A7A.toInt())
    }

    /** Фон — картинка-скругление под общим layout: цвет и прозрачность через ImageView (у фона View их не задать). */
    fun background(v: RemoteViews, c: Colors, d: SharedPreferences) {
        v.setInt(R.id.widget_bg, "setColorFilter", c.bg)
        v.setInt(R.id.widget_bg, "setImageAlpha", 255 * (100 - num(d, "alpha", 5).coerceIn(0, 80)) / 100)
    }

    /** Текст на языке приложения (он может отличаться от системного): перевод присылает HomeWidgets.push, нет его — русский. */
    fun tr(d: SharedPreferences, ru: String): String =
        try { JSONObject(d.getString("texts", "{}")!!).optString(ru, ru) } catch (e: Exception) { ru }

    fun json(d: SharedPreferences, k: String) = try { JSONArray(d.getString(k, "[]")) } catch (e: Exception) { JSONArray() }

    /**
     * Строки списка. Android 12+: готовые RemoteCollectionItems — на Android 15+ адаптер-сервис система конвертирует
     * сама и асинхронно, и обновление шапки/фона при этом терялось. Старые версии — через RemoteViewsService.
     */
    fun setList(ctx: Context, v: RemoteViews, widgetId: Int, items: JSONArray, c: Colors, row: (Context, org.json.JSONObject, Colors) -> RemoteViews,
                service: Class<*>) {
        if (Build.VERSION.SDK_INT >= 31) {
            val b = RemoteViews.RemoteCollectionItems.Builder().setViewTypeCount(1)
            for (i in 0 until items.length()) b.addItem(i.toLong(), row(ctx, items.getJSONObject(i), c))
            v.setRemoteAdapter(R.id.widget_list, b.build())
        } else {
            // Адаптер: уникальный data на виджет, иначе система отдаст всем один и тот же фабричный экземпляр.
            @Suppress("DEPRECATION")
            v.setRemoteAdapter(R.id.widget_list, Intent(ctx, service).apply { data = Uri.parse("myplanner://${service.simpleName}/$widgetId") })
        }
    }

    fun taskRow(ctx: Context, t: org.json.JSONObject, c: Colors): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_list_item)
        v.setTextViewText(R.id.item_title, t.optString("title"))
        v.setTextColor(R.id.item_title, c.text)
        v.setTextViewText(R.id.item_time, t.optString("time"))
        // Просроченные — время/дата красным, как в списке приложения.
        v.setTextColor(R.id.item_time, if (t.optBoolean("late")) Color.parseColor("#E5534B") else c.muted)
        v.setInt(R.id.item_check, "setColorFilter", c.muted)
        v.setContentDescription(R.id.item_check, tr(HomeWidgetPlugin.getData(ctx), "Выполнить"))
        v.setOnClickFillInIntent(R.id.item_check, Intent().setData(Uri.parse("myplanner://done?id=" + Uri.encode(t.optString("id")))))
        return v
    }

    fun habitRow(ctx: Context, h: org.json.JSONObject, c: Colors): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_habit_item)
        v.setTextViewText(R.id.item_title, h.optString("title"))
        v.setTextColor(R.id.item_title, c.text)
        // Пусто / выполнено / частично — как кружок в приложении, в цвете привычки.
        val state = h.optInt("state")
        v.setImageViewResource(R.id.item_check, when (state) {
            1 -> R.drawable.ic_widget_habit_full
            2 -> R.drawable.ic_widget_habit_half
            else -> R.drawable.ic_widget_circle
        })
        v.setInt(R.id.item_check, "setColorFilter", if (state == 0) c.muted else h.optLong("color").toInt())
        v.setContentDescription(R.id.item_check, tr(HomeWidgetPlugin.getData(ctx), "Отметить привычку"))
        v.setOnClickFillInIntent(R.id.item_check, Intent().setData(Uri.parse("myplanner://habit?id=" + Uri.encode(h.optString("id")))))
        return v
    }

    fun open(ctx: Context, uri: String? = null): PendingIntent =
        HomeWidgetLaunchIntent.getActivity(ctx, MainActivity::class.java, uri?.let { Uri.parse(it) })

    /** Шаблон для кликов по строкам списка в фоне: MUTABLE, чтобы fill-in подставил myplanner://…?id=… */
    fun backgroundTemplate(ctx: Context, code: Int): PendingIntent = PendingIntent.getBroadcast(
        ctx, code, Intent(ctx, HomeWidgetBackgroundReceiver::class.java).setAction("es.antonborri.home_widget.action.BACKGROUND"),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
    )
}

/** Виджет «Список задач» (wiki android-widgets): папка из настроек, ＋ новая задача в неё, кружок — выполнить. Данные пишет HomeWidgets.push. */
class TaskListWidget : HomeWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        val c = WidgetStyle.colors(context, widgetData)
        val folder = widgetData.getString("listFolder", "today") ?: "today"
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.widget_list)
            WidgetStyle.background(v, c, widgetData)
            v.setTextViewText(R.id.widget_title, widgetData.getString("listTitle", "Сегодня"))
            v.setTextViewText(R.id.widget_empty, WidgetStyle.tr(widgetData, "На сегодня всё выполнено"))
            v.setContentDescription(R.id.widget_add, WidgetStyle.tr(widgetData, "Новая задача"))
            v.setTextColor(R.id.widget_title, c.text)
            v.setTextColor(R.id.widget_empty, c.muted)
            v.setInt(R.id.widget_add, "setColorFilter", c.text)
            v.setOnClickPendingIntent(R.id.widget_title, WidgetStyle.open(context))
            v.setOnClickPendingIntent(R.id.widget_add, WidgetStyle.open(context, "myplanner://add?folder=" + Uri.encode(folder)))
            WidgetStyle.setList(context, v, id, WidgetStyle.json(widgetData, "today"), c, WidgetStyle::taskRow, TaskListService::class.java)
            v.setEmptyView(R.id.widget_list, R.id.widget_empty)
            v.setPendingIntentTemplate(R.id.widget_list, WidgetStyle.backgroundTemplate(context, 1))
            appWidgetManager.updateAppWidget(id, v)
        }
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT < 31) appWidgetManager.notifyAppWidgetViewDataChanged(appWidgetIds, R.id.widget_list)
    }
}

class TaskListService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(applicationContext)

    private class Factory(val ctx: Context) : RemoteViewsFactory {
        var items = JSONArray()
        var c = WidgetStyle.Colors(0, 0, 0)
        override fun onCreate() {}
        override fun onDataSetChanged() {
            val d = HomeWidgetPlugin.getData(ctx)
            items = WidgetStyle.json(d, "today")
            c = WidgetStyle.colors(ctx, d)
        }
        override fun onDestroy() {}
        override fun getCount() = items.length()
        override fun getViewAt(position: Int): RemoteViews = WidgetStyle.taskRow(ctx, items.getJSONObject(position), c)
        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount() = 1
        override fun getItemId(position: Int) = position.toLong()
        override fun hasStableIds() = false
    }
}

/** Виджет «Голосовой ввод»: тап — приложение сразу открывает запись голоса. */
class VoiceWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        val v = RemoteViews(context.packageName, R.layout.widget_voice)
        v.setContentDescription(R.id.widget_voice, WidgetStyle.tr(HomeWidgetPlugin.getData(context), "Голосовой ввод"))
        v.setOnClickPendingIntent(R.id.widget_voice, WidgetStyle.open(context, "myplanner://voice"))
        appWidgetManager.updateAppWidget(appWidgetIds, v)
    }
}

/** «Статус дня» (wiki): день и дата, сколько задач и привычек осталось; всё сделано — похвала. Тап по привычкам — раздел «Привычки». */
class DayStatusWidget : HomeWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        val c = WidgetStyle.colors(context, widgetData)
        val tasks = WidgetStyle.num(widgetData, "statusTasks", 0)
        val habits = WidgetStyle.num(widgetData, "statusHabits", 0)
        val done = tasks == 0 && habits == 0
        val v = RemoteViews(context.packageName, R.layout.widget_status)
        WidgetStyle.background(v, c, widgetData)
        v.setTextViewText(R.id.status_date, (widgetData.getString("statusDate", "") ?: "").replaceFirstChar { it.uppercase() })
        v.setTextColor(R.id.status_date, c.muted)
        v.setTextViewText(R.id.status_tasks, if (done) WidgetStyle.tr(widgetData, "На сегодня все выполнено. Так держать!")
            else WidgetStyle.tr(widgetData, "Задачи: {0}").replace("{0}", "$tasks"))
        v.setTextColor(R.id.status_tasks, c.text)
        v.setTextViewText(R.id.status_habits, WidgetStyle.tr(widgetData, "Привычки: {0}").replace("{0}", "$habits"))
        v.setTextColor(R.id.status_habits, c.text)
        v.setViewVisibility(R.id.status_habits, if (done) android.view.View.GONE else android.view.View.VISIBLE)
        v.setOnClickPendingIntent(R.id.widget_root, WidgetStyle.open(context, "myplanner://today"))
        v.setOnClickPendingIntent(R.id.status_habits, WidgetStyle.open(context, "myplanner://habits"))
        appWidgetManager.updateAppWidget(appWidgetIds, v)
    }
}

/** «Все привычки» (wiki): активные привычки с отметкой за сегодня; кружок — следующая отметка в фоне, название — раздел. */
class HabitsWidget : HomeWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray, widgetData: SharedPreferences) {
        val c = WidgetStyle.colors(context, widgetData)
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.widget_habits)
            WidgetStyle.background(v, c, widgetData)
            v.setTextViewText(R.id.widget_title, WidgetStyle.tr(widgetData, "Привычки"))
            v.setTextViewText(R.id.widget_empty, WidgetStyle.tr(widgetData, "Нет привычек"))
            v.setTextColor(R.id.widget_title, c.text)
            v.setTextColor(R.id.widget_empty, c.muted)
            v.setOnClickPendingIntent(R.id.widget_title, WidgetStyle.open(context, "myplanner://habits"))
            WidgetStyle.setList(context, v, id, WidgetStyle.json(widgetData, "habits"), c, WidgetStyle::habitRow, HabitsService::class.java)
            v.setEmptyView(R.id.widget_list, R.id.widget_empty)
            v.setPendingIntentTemplate(R.id.widget_list, WidgetStyle.backgroundTemplate(context, 2))
            appWidgetManager.updateAppWidget(id, v)
        }
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT < 31) appWidgetManager.notifyAppWidgetViewDataChanged(appWidgetIds, R.id.widget_list)
    }
}

class HabitsService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(applicationContext)

    private class Factory(val ctx: Context) : RemoteViewsFactory {
        var items = JSONArray()
        var c = WidgetStyle.Colors(0, 0, 0)
        override fun onCreate() {}
        override fun onDataSetChanged() {
            val d = HomeWidgetPlugin.getData(ctx)
            items = WidgetStyle.json(d, "habits")
            c = WidgetStyle.colors(ctx, d)
        }
        override fun onDestroy() {}
        override fun getCount() = items.length()
        override fun getViewAt(position: Int): RemoteViews = WidgetStyle.habitRow(ctx, items.getJSONObject(position), c)
        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount() = 1
        override fun getItemId(position: Int) = position.toLong()
        override fun hasStableIds() = false
    }
}
