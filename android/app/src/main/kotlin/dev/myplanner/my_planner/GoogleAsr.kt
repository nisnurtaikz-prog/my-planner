package dev.myplanner.my_planner

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import java.io.IOException

/** Системное распознавание готовой записи (PCM16, 16 кГц, моно), без микрофона. Android 13+. */
object GoogleAsr {
    fun available(context: Context) = Build.VERSION.SDK_INT >= 33 && SpeechRecognizer.isRecognitionAvailable(context)

    /** [done] — все варианты фразы или null, если распознать не вышло. Вызывать с главного потока. */
    fun recognize(context: Context, pcm: ByteArray, done: (List<String>?) -> Unit) {
        if (!available(context)) return done(null)
        val (read, write) = ParcelFileDescriptor.createPipe()
        val sr = SpeechRecognizer.createSpeechRecognizer(context)
        val main = Handler(Looper.getMainLooper())
        var heard: List<String>? = null
        var finished = false
        fun finish() {
            if (finished) return
            finished = true
            main.removeCallbacksAndMessages(null)
            sr.destroy()
            try { read.close() } catch (_: IOException) {}
            done(heard)
        }
        fun take(b: Bundle?) {
            b?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.map { it.trim() }?.filter { it.isNotEmpty() }
                ?.takeIf { it.isNotEmpty() }?.let { heard = it }
        }
        sr.setRecognitionListener(object : RecognitionListener {
            override fun onPartialResults(b: Bundle?) = take(b)
            override fun onResults(b: Bundle?) { take(b); finish() }
            override fun onError(error: Int) { android.util.Log.i("GoogleAsr", "error $error"); finish() }
            override fun onReadyForSpeech(b: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(v: Float) {}
            override fun onBufferReceived(b: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onEvent(t: Int, b: Bundle?) {}
        })
        sr.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "kk-KZ")
            .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 10)
            .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, read)
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, 16000)
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1))
        main.postDelayed({ finish() }, 12000)
        Thread {
            // Распознаватель закрыл трубу раньше — не ошибка: ответ придёт (или не придёт) в слушатель.
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(write).use {
                    // По 0,1 с звука в 4 раза быстрее речи: запись от ~9 с залпом распознаватель отвергает (ошибки 2, 11, 12).
                    val audio = pcm + ByteArray(32000)
                    for (at in audio.indices step 3200) {
                        it.write(audio, at, minOf(3200, audio.size - at))
                        Thread.sleep(25)
                    }
                }
            } catch (_: IOException) {}
        }.start()
    }
}
