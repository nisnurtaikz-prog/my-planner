package dev.myplanner.my_planner

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/**
 * Смена часового пояса или времени: «плавающие» напоминания (09:00 по местному) надо перепоставить.
 * Поднимаем фоновый движок Flutter с `rescheduleMain` — он пересчитывает план и отвечает "done".
 */
class TimeChangeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action
        if (action != Intent.ACTION_TIMEZONE_CHANGED && action != Intent.ACTION_TIME_CHANGED) return
        val pending = goAsync()
        val app = context.applicationContext
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(app)
        loader.ensureInitializationComplete(app, null)
        val engine = FlutterEngine(app)
        var finished = false
        val handler = Handler(Looper.getMainLooper())
        fun finish() {
            if (finished) return
            finished = true
            engine.destroy()
            pending.finish()
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "dev.myplanner/background").setMethodCallHandler { call, result ->
            result.success(null)
            if (call.method == "done") handler.post { finish() }
        }
        // Страховка: система даёт фоновому ресиверу ограниченное время.
        handler.postDelayed({ finish() }, 25_000)
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "package:my_planner/services/notifications.dart", "rescheduleMain")
        )
    }
}
