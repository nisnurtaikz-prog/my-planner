package dev.myplanner.my_planner

import android.app.ActivityManager
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.Uri
import android.os.PowerManager
import android.os.StatFs
import android.provider.Settings
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Поверх экрана блокировки приложение показывается ТОЛЬКО на время будильника
 * (полноэкранный интент уведомления с payload `…|a`). В остальное время — обычная блокировка с PIN.
 */
// FragmentActivity — нужна диалогу биометрии (local_auth, пароль на приложение).
class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // Пересоздание после смерти процесса / из «Недавних» приносит исходный SEND (#54) — он уже обработан,
        // а receive_sharing_intent читает activity.intent при каждом attach и открыл бы черновик снова.
        if (intent?.action == Intent.ACTION_SEND &&
            (savedInstanceState != null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0)) {
            intent = Intent(Intent.ACTION_MAIN).setClass(this, MainActivity::class.java)
        }
        allowOverLock(isAlarm(intent))
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        if (isAlarm(intent)) allowOverLock(true)
        super.onNewIntent(intent)
    }

    // Ушли с экрана (погас, свернули) — разрешение снимается, следующий показ снова через PIN.
    override fun onStop() {
        super.onStop()
        allowOverLock(false)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.myplanner/lock").setMethodCallHandler { call, result ->
            when (call.method) {
                "isLocked" -> result.success(locked())
                // Экран будильника закрыт: убрать разрешение и, если телефон заблокирован, вернуть экран блокировки.
                "release" -> {
                    allowOverLock(false)
                    if (locked()) moveTaskToBack(true)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // Плавающий таймер Помодоро поверх приложений (FloatTimer).
        FloatTimer.channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.myplanner/float").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "show" -> result.success(FloatTimer.show(this@MainActivity, call.arguments as Map<*, *>))
                    "update" -> { FloatTimer.update(call.arguments as Map<*, *>); result.success(FloatTimer.shown()) }
                    "hide" -> { FloatTimer.hide(); result.success(null) }
                    "allowed" -> result.success(FloatTimer.allowed(this@MainActivity))
                    "request" -> {
                        startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        // Геоуведомления: список зон из Dart (Geo.kt).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.myplanner/geo").setMethodCallHandler { call, result ->
            when (call.method) {
                "sync" -> result.success(Geo.sync(this, call.arguments as String))
                "lastError" -> result.success(Geo.lastError(this))
                else -> result.notImplemented()
            }
        }
        // Календари телефона (#60, DeviceCal). Запросы к провайдеру — не на главном потоке.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.myplanner/devcal").setMethodCallHandler { call, result ->
            fun bg(work: () -> Any?) = Thread {
                val r = try { Result.success(work()) } catch (e: Exception) { Result.failure(e) }
                runOnUiThread { r.fold({ result.success(it) }, { result.error("devcal", "$it", null) }) }
            }.start()
            when (call.method) {
                "calendars" -> bg { DeviceCal.calendars(this) }
                "instances" -> bg {
                    DeviceCal.instances(this, call.argument<Number>("from")!!.toLong(), call.argument<Number>("to")!!.toLong(),
                        call.argument<List<String>>("ids")!!)
                }
                "events" -> bg {
                    DeviceCal.events(this, call.argument<String>("calId")!!, call.argument<Number>("since")!!.toLong(),
                        call.argument<List<String>>("ids")!!)
                }
                "insert" -> bg { DeviceCal.insert(this, call.argument<String>("calId")!!, call.argument<Map<*, *>>("data")!!) }
                "update" -> bg { DeviceCal.update(this, call.argument<String>("id")!!, call.argument<Map<*, *>>("data")!!) }
                "delete" -> bg { DeviceCal.delete(this, call.argument<String>("id")!!) }
                "open" -> {
                    DeviceCal.open(this, call.argument<String>("eventId")!!.toLong(), call.argument<Number>("begin")!!.toLong(),
                        call.argument<Number>("end")!!.toLong())
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // Диагностика уведомлений: то, чего не умеет flutter_local_notifications.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.myplanner/system").setMethodCallHandler { call, result ->
            when (call.method) {
                "diag" -> result.success(mapOf(
                    "fullScreen" to (Build.VERSION.SDK_INT < 34 ||
                        (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).canUseFullScreenIntent()),
                    "battery" to (getSystemService(POWER_SERVICE) as PowerManager).isIgnoringBatteryOptimizations(packageName),
                    "background" to (Build.VERSION.SDK_INT < 28 ||
                        !(getSystemService(ACTIVITY_SERVICE) as ActivityManager).isBackgroundRestricted),
                ))
                // Экран моделей голоса: свободное место и лимитная (мобильная) сеть.
                "storage" -> result.success(mapOf(
                    "free" to StatFs(filesDir.path).availableBytes,
                    "metered" to (getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager).isActiveNetworkMetered,
                ))
                // Помодоро: «Не выключать экран во время работы таймера».
                "keepOn" -> {
                    if (call.arguments as Boolean) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                // Копия в «Загрузках»: без индексации её не видно в системном окне выбора файла.
                "scan" -> {
                    MediaScannerConnection.scanFile(this, arrayOf(call.arguments as String), null, null)
                    result.success(null)
                }
                // Голос ассистенту: та же запись, что слушает локальная модель, — ещё и системному распознавателю.
                "canRecognize" -> result.success(GoogleAsr.available(this))
                "recognize" -> GoogleAsr.recognize(this, call.arguments as ByteArray) { result.success(it) }
                // Вход через ChatGPT: Custom Tab поверх нашей задачи — процесс не засыпает, пока ждёт ответ браузера.
                "browse" -> {
                    val i = Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String))
                        .putExtras(Bundle().apply { putBinder("android.support.customtabs.extra.SESSION", null) })
                    result.success(try { startActivity(i); true } catch (e: ActivityNotFoundException) { false })
                }
                // …а после ответа вкладка закрывается.
                "toFront" -> {
                    startActivity(Intent(this, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP))
                    result.success(null)
                }
                "open" -> {
                    val pkg = Uri.parse("package:$packageName")
                    val i = when (call.arguments as String) {
                        "fullScreen" -> Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, pkg)
                        "battery" -> Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkg)
                        else -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkg)
                    }
                    try {
                        startActivity(i)
                    } catch (e: Exception) { // на прошивке нет такого экрана — карточка приложения
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkg))
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        FloatTimer.channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun locked() = (getSystemService(KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked

    private fun isAlarm(i: Intent?): Boolean =
        i?.action == "SELECT_NOTIFICATION" && i.getStringExtra("payload")?.endsWith("|a") == true

    private fun allowOverLock(on: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(on)
            setTurnScreenOn(on)
        } else {
            @Suppress("DEPRECATION")
            val f = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            if (on) window.addFlags(f) else window.clearFlags(f)
        }
    }
}
