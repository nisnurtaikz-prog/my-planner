package dev.myplanner.my_planner

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.max

/**
 * Плавающий таймер Помодоро/секундомера поверх всех приложений (wiki pomodoro, «Плавающий таймер»).
 * Время считает сам по отметкам из Dart (endsAt / since), поэтому идёт и когда Flutter не рисует.
 * Видимое окно поверх приложений держит процесс живым — отдельный сервис не нужен.
 */
@SuppressLint("StaticFieldLeak")
object FloatTimer {
    /** Канал в Dart для кнопок пауза/стоп; null — движок Flutter уничтожен. */
    var channel: MethodChannel? = null

    private var ctx: Context? = null
    private var root: LinearLayout? = null
    private lateinit var time: TextView
    private lateinit var dots: TextView
    private lateinit var buttons: LinearLayout
    private lateinit var play: TextView
    private lateinit var params: WindowManager.LayoutParams
    private var state: Map<*, *> = emptyMap<String, Any>()
    private val handler = Handler(Looper.getMainLooper())
    private val tick = object : Runnable {
        override fun run() {
            render()
            if (state["running"] == true) handler.postDelayed(this, 1000)
        }
    }

    fun allowed(c: Context) = Settings.canDrawOverlays(c)

    fun shown() = root != null

    /** Показать (если ещё нет) и обновить. Без разрешения — false. */
    fun show(c: Context, s: Map<*, *>): Boolean {
        if (!allowed(c)) return false
        ctx = c.applicationContext
        state = s // build берёт отсюда подписи кнопок
        if (root == null) build()
        update(s)
        return true
    }

    fun update(s: Map<*, *>) {
        state = s
        if (root == null) return
        handler.removeCallbacks(tick)
        tick.run()
    }

    fun hide() {
        handler.removeCallbacks(tick)
        root?.let { wm().removeView(it) }
        root = null
    }

    private fun wm() = ctx!!.getSystemService(Context.WINDOW_SERVICE) as WindowManager
    private fun dp(v: Int) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), ctx!!.resources.displayMetrics).toInt()

    private fun render() {
        val now = System.currentTimeMillis()
        val watch = state["watch"] == true
        val running = state["running"] == true
        val ms = when {
            watch -> num("acc") + (if (running) now - num("since") else 0)
            running -> max(0, num("endsAt") - now)
            else -> num("left")
        }
        val t = if (watch) ms / 1000 else (ms + 999) / 1000 // как fmtClock: отсчёт вверх, секундомер вниз
        val h = t / 3600
        time.text = if (h > 0) "%d:%02d:%02d".format(h, t % 3600 / 60, t % 60) else "%02d:%02d".format(t / 60, t % 60)
        val color = num("color").toInt()
        time.setTextColor(color)
        val every = num("every").toInt()
        val done = num("done").toInt()
        dots.visibility = if (watch || every <= 0) View.GONE else View.VISIBLE
        dots.text = (0 until every).joinToString(" ") { if (it < done % every) "●" else "○" }
        dots.setTextColor(color)
        play.text = if (running) "❚❚" else "▶"
    }

    private fun str(k: String) = state[k] as? String ?: ""
    private fun num(k: String) = (state[k] as? Number)?.toLong() ?: 0L

    @SuppressLint("ClickableViewAccessibility")
    private fun build() {
        val c = ctx!!
        time = TextView(c).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 34f)
            paint.isFakeBoldText = true
            gravity = Gravity.CENTER
        }
        dots = TextView(c).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER
            letterSpacing = 0.1f
        }
        fun btn(label: String, desc: String, action: () -> Unit) = TextView(c).apply {
            text = label
            contentDescription = desc
            setTextColor(0xFFFFFFFF.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44))
            setOnClickListener { action() }
        }
        play = btn("❚❚", str("pauseText")) { send("toggle") }
        buttons = LinearLayout(c).apply {
            orientation = LinearLayout.HORIZONTAL
            visibility = View.GONE
            addView(play)
            addView(btn("■", str("stopText")) { send("stop") })
            addView(btn("⤢", str("openText")) { openApp() })
            addView(btn("✕", str("closeText")) { hide() }) // таймер продолжает идти (wiki)
        }
        root = LinearLayout(c).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(16), dp(8), dp(16), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(20).toFloat()
                setColor(0xF5292123.toInt())
            }
            addView(time)
            addView(dots)
            addView(buttons)
        }
        params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = c.resources.displayMetrics.widthPixels - dp(150)
            y = dp(120)
        }
        // Перетаскивание; короткое касание — показать/скрыть кнопки; за краем остаётся язычок.
        var downX = 0f; var downY = 0f; var startX = 0; var startY = 0; var moved = false
        root!!.setOnTouchListener { v, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY; startX = params.x; startY = params.y; moved = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX; val dy = e.rawY - downY
                    if (abs(dx) > dp(6) || abs(dy) > dp(6)) moved = true
                    if (moved) {
                        params.x = startX + dx.toInt(); params.y = max(0, startY + dy.toInt())
                        wm().updateViewLayout(v, params)
                    }
                }
                MotionEvent.ACTION_UP -> if (moved) snap(v) else {
                    buttons.visibility = if (buttons.visibility == View.VISIBLE) View.GONE else View.VISIBLE
                    v.post { // ширина поменялась — целиком в экран (заодно вытягивает язычок)
                        params.x = params.x.coerceIn(0, max(0, ctx!!.resources.displayMetrics.widthPixels - v.width))
                        wm().updateViewLayout(v, params)
                    }
                }
            }
            true
        }
        wm().addView(root, params)
    }

    /** Ушло за край больше чем наполовину — прячем, оставляя язычок; иначе возвращаем в экран целиком. */
    private fun snap(v: View) {
        val sw = ctx!!.resources.displayMetrics.widthPixels
        val w = v.width
        val tab = dp(24)
        params.x = when {
            params.x < -w / 2 -> tab - w
            params.x + w > sw + w / 2 -> sw - tab
            else -> params.x.coerceIn(0, max(0, sw - w))
        }
        wm().updateViewLayout(v, params)
    }

    private fun send(action: String) {
        val ch = channel
        if (ch == null) openApp() // shortcut: без живого движка Flutter кнопки просто открывают приложение
        else ch.invokeMethod("action", action)
    }

    private fun openApp() {
        val c = ctx ?: return
        c.packageManager.getLaunchIntentForPackage(c.packageName)?.let {
            it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
            c.startActivity(it)
        }
    }
}
