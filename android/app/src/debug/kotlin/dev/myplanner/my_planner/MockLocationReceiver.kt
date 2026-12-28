package dev.myplanner.my_planner

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.location.Location
import android.os.SystemClock
import com.google.android.gms.location.LocationServices

/**
 * Только debug: проверка геоуведомлений без прогулки. Fused-провайдер Google не видит тестовые провайдеры
 * `cmd location`, поэтому координаты подаём в его mock-режим. Нужен доступ:
 * `adb shell appops set dev.myplanner.my_planner android:mock_location allow`, затем
 * `adb shell am broadcast -n dev.myplanner.my_planner/.MockLocationReceiver --es lat 43.2 --es lng 76.9`
 * (`--ez off true` — выключить mock-режим; `--es show <id задачи>` — показать геоуведомление без геолокации).
 */
class MockLocationReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        intent.getStringExtra("show")?.let { Geo.notify(ctx, it); return }
        val flp = LocationServices.getFusedLocationProviderClient(ctx)
        if (intent.getBooleanExtra("off", false)) {
            flp.setMockMode(false)
            return
        }
        val loc = Location("fused").apply {
            latitude = intent.getStringExtra("lat")!!.toDouble()
            longitude = intent.getStringExtra("lng")!!.toDouble()
            accuracy = 5f
            time = System.currentTimeMillis()
            elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos()
        }
        val done = goAsync()
        flp.setMockMode(true).continueWithTask { flp.setMockLocation(loc) }.addOnCompleteListener { t ->
            resultData = if (t.isSuccessful) "ok" else "${t.exception}"
            done.finish()
        }
    }
}
