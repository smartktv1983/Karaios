package com.anhbaotv.Baokara_Remote // Nhớ đổi tên package này cho đúng với app của sếp nếu cần

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.media.MediaRecorder
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Base64
import android.view.WindowManager
import android.webkit.WebView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONTokener
import java.io.File

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.anhbaotv.remote/speech"
    private var speechRecognizer: SpeechRecognizer? = null
    private var cheerRecorder: MediaRecorder? = null
    private var cheerRecordFile: File? = null
    private var jsWebView: WebView? = null
    private lateinit var channel: MethodChannel

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        volumeControlStream = AudioManager.STREAM_MUSIC
    }

    override fun onResume() {
        super.onResume()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getAndroidId" -> {
                    val aid = android.provider.Settings.Secure.getString(
                        contentResolver,
                        android.provider.Settings.Secure.ANDROID_ID
                    )
                    result.success(aid ?: "UNKNOWN_REMOTE")
                }
                "getDeviceModel" -> {
                    result.success("${Build.BRAND} ${Build.MODEL}")
                }
                "getDeviceBuild" -> {
                    result.success("Android ${Build.VERSION.RELEASE} (${Build.DISPLAY})")
                }
                "startListening" -> {
                    startSpeechRecognition()
                    result.success(true)
                }
                "stopListening" -> {
                    speechRecognizer?.stopListening()
                    result.success(true)
                }
                "keepScreenOn" -> {
                    runOnUiThread {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        window.decorView.keepScreenOn = true
                    }
                    result.success(true)
                }
                "adjustDeviceVolume" -> {
                    try {
                        val delta = call.argument<Int>("delta") ?: 0
                        val showUi = call.argument<Boolean>("showUi") ?: true
                        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        val maxVol = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        val curVol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                        val step = (maxVol * 0.08).toInt().coerceAtLeast(1)
                        val targetVol = (curVol + delta * step).coerceIn(0, maxVol)
                        val flags = if (showUi) AudioManager.FLAG_SHOW_UI else 0

                        am.setStreamVolume(AudioManager.STREAM_MUSIC, targetVol, flags)
                        var afterVol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                        if (afterVol == curVol && delta != 0) {
                            val dir = if (delta > 0) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER
                            am.adjustStreamVolume(AudioManager.STREAM_MUSIC, dir, flags)
                            afterVol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                        }

                        val percent = ((afterVol * 100.0) / maxVol).toInt().coerceIn(0, 100)
                        result.success(percent)
                    } catch (e: Exception) {
                        result.error("VOL_ERR", e.message, null)
                    }
                }
                "getDeviceVolume" -> {
                    try {
                        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        val maxVol = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        val curVol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                        val percent = ((curVol * 100.0) / maxVol).toInt().coerceIn(0, 100)
                        result.success(percent)
                    } catch (e: Exception) {
                        result.error("VOL_ERR", e.message, null)
                    }
                }
                "initJsSolver" -> {
                    val initCode = call.argument<String>("initCode") ?: ""
                    initHeadlessJsWebView(initCode, result)
                }
                "evaluateJs" -> {
                    val script = call.argument<String>("script") ?: ""
                    evaluateInWebView(script, result)
                }
                "startCheerRecord" -> {
                    try {
                        stopAndReleaseCheerRecorder(deleteFile = true)
                        val outFile = File(cacheDir, "cheer_voice_${System.currentTimeMillis()}.m4a")
                        cheerRecordFile = outFile
                        val rec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            MediaRecorder(this)
                        } else {
                            @Suppress("DEPRECATION")
                            MediaRecorder()
                        }
                        rec.apply {
                            setAudioSource(MediaRecorder.AudioSource.MIC)
                            setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                            setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                            setAudioSamplingRate(44100)
                            setAudioEncodingBitRate(64000)
                            setOutputFile(outFile.absolutePath)
                            prepare()
                            start()
                        }
                        cheerRecorder = rec
                        result.success(true)
                    } catch (e: Exception) {
                        stopAndReleaseCheerRecorder(deleteFile = true)
                        result.error("REC_START_ERR", e.message, null)
                    }
                }
                "stopCheerRecord" -> {
                    try {
                        cheerRecorder?.apply {
                            try { stop() } catch (_: Exception) {}
                            try { release() } catch (_: Exception) {}
                        }
                        cheerRecorder = null
                        val file = cheerRecordFile
                        cheerRecordFile = null
                        if (file != null && file.exists() && file.length() > 256) {
                            val bytes = file.readBytes()
                            try { file.delete() } catch (_: Exception) {}
                            val b64 = Base64.encodeToString(bytes, Base64.NO_WRAP)
                            result.success(b64)
                        } else {
                            try { file?.delete() } catch (_: Exception) {}
                            result.success("")
                        }
                    } catch (e: Exception) {
                        stopAndReleaseCheerRecorder(deleteFile = true)
                        result.error("REC_STOP_ERR", e.message, null)
                    }
                }
                "cancelCheerRecord" -> {
                    stopAndReleaseCheerRecorder(deleteFile = true)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun stopAndReleaseCheerRecorder(deleteFile: Boolean) {
        try { cheerRecorder?.stop() } catch (_: Exception) {}
        try { cheerRecorder?.release() } catch (_: Exception) {}
        cheerRecorder = null
        if (deleteFile) {
            try { cheerRecordFile?.delete() } catch (_: Exception) {}
            cheerRecordFile = null
        }
    }

    private fun initHeadlessJsWebView(initCode: String, resultCallback: MethodChannel.Result) {
        Handler(Looper.getMainLooper()).post {
            try {
                if (jsWebView == null) {
                    val wv = WebView(applicationContext)
                    wv.settings.javaScriptEnabled = true
                    wv.settings.domStorageEnabled = false
                    jsWebView = wv
                }
                jsWebView?.evaluateJavascript(initCode) {
                    try { resultCallback.success(true) } catch (_: Exception) {}
                }
            } catch (e: Exception) {
                try { resultCallback.error("JS_INIT_ERR", e.message, null) } catch (_: Exception) {}
            }
        }
    }

    private fun evaluateInWebView(script: String, resultCallback: MethodChannel.Result) {
        Handler(Looper.getMainLooper()).post {
            try {
                val wv = jsWebView
                if (wv == null) {
                    resultCallback.error("JS_NOT_INIT", "WebView JS solver not initialized", null)
                    return@post
                }
                wv.evaluateJavascript(script) { raw ->
                    try {
                        if (raw == null || raw == "null") {
                            resultCallback.error("JS_NULL", "JS returned null", null)
                        } else {
                            val parsed = JSONTokener(raw).nextValue()?.toString() ?: raw
                            resultCallback.success(parsed)
                        }
                    } catch (e: Exception) {
                        try { resultCallback.error("JS_PARSE_ERR", e.message, null) } catch (_: Exception) {}
                    }
                }
            } catch (e: Exception) {
                try { resultCallback.error("JS_EVAL_ERR", e.message, null) } catch (_: Exception) {}
            }
        }
    }

    override fun onDestroy() {
        speechRecognizer?.destroy()
        jsWebView?.destroy()
        jsWebView = null
        super.onDestroy()
    }

    private fun startSpeechRecognition() {
        Handler(Looper.getMainLooper()).post {
            if (speechRecognizer == null) {
                speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this)
                speechRecognizer?.setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) {}
                    override fun onBeginningOfSpeech() {}
                    override fun onRmsChanged(rmsdB: Float) {}
                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() {}
                    override fun onError(error: Int) {
                        channel.invokeMethod("onSpeechError", "Lỗi mã: $error")
                    }
                    override fun onResults(results: Bundle?) {
                        val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        if (!matches.isNullOrEmpty()) {
                            channel.invokeMethod("onSpeechResult", matches[0])
                        }
                    }
                    override fun onPartialResults(partialResults: Bundle?) {
                        val matches = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        if (!matches.isNullOrEmpty()) {
                            channel.invokeMethod("onSpeechPartial", matches[0])
                        }
                    }
                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })
            }

            // ÉP CỨNG CHUẨN TIẾNG VIỆT TỪ LÕI ANDROID (KHÔNG LỆCH ĐI ĐÂU ĐƯỢC)
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, "vi-VN") 
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            }
            speechRecognizer?.startListening(intent)
        }
    }
}