package dev.u0xfaced.lira

import android.content.Intent
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.view.View
import android.view.ViewTreeObserver
import android.view.WindowInsets
import android.view.WindowInsetsController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var readerChromeChannel: MethodChannel? = null
    private var updatesChannel: MethodChannel? = null
    private var incomingFilesChannel: MethodChannel? = null
    private var incomingFilesReady = false
    private var pendingIncomingFile: Map<String, String?>? = null
    private val incomingExecutor = Executors.newSingleThreadExecutor()
    private var flutterRefreshRate: FlutterRefreshRate? = null
    private var readerChromeVisible: Boolean? = null
    private var originalSystemUiVisibility = 0
    private var originalBarsBehavior = 0
    private var keyboardVisible = false
    private val visibleFrame = Rect()
    private val reapplyAfterKeyboard = Runnable { applyReaderSystemBars() }
    private val keyboardListener = ViewTreeObserver.OnGlobalLayoutListener {
        val visible = isKeyboardVisible()
        if (readerChromeVisible != null && visible != keyboardVisible) {
            keyboardVisible = visible
            applyReaderSystemBars()
            window.decorView.removeCallbacks(reapplyAfterKeyboard)
            if (!visible) {
                // Older Android releases reject fullscreen changes for one
                // second after the IME closes. The callback reads current state.
                window.decorView.postDelayed(reapplyAfterKeyboard, 1100)
            }
        }
    }

    override fun onFlutterSurfaceViewCreated(flutterSurfaceView: FlutterSurfaceView) {
        super.onFlutterSurfaceViewCreated(flutterSurfaceView)
        flutterRefreshRate?.dispose()
        flutterRefreshRate = FlutterRefreshRate(window, flutterSurfaceView)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AppUpdateInstaller.start(applicationContext)
        updatesChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.u0xfaced.lira/updates",
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getUpdateDirectory" -> AppUpdateInstaller.getUpdateDirectory(applicationContext, result)
                    "cleanupUpdates" -> AppUpdateInstaller.cleanupUpdates(applicationContext, result)
                    "installUpdate" -> AppUpdateInstaller.installUpdate(this@MainActivity, call, result)
                    else -> result.notImplemented()
                }
            }
        }
        readerChromeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.u0xfaced.lira/reader_chrome",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "setReaderChromeVisible" -> {
                        val visible = call.arguments as? Boolean
                        if (visible == null) {
                            result.error("invalid_visibility", "Expected a boolean", null)
                        } else {
                            setReaderChromeVisible(visible)
                            result.success(null)
                        }
                    }
                    "getReaderBarInsets" -> result.success(readerBarInsets())
                    "restoreSystemBars" -> {
                        restoreSystemBars()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        incomingFilesChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.u0xfaced.lira/incoming_files",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialFile" -> {
                        incomingFilesReady = true
                        val file = pendingIncomingFile
                        pendingIncomingFile = null
                        result.success(file)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        val uri = intent.data ?: return
        val mimeType = intent.type
        // Mark handled so activity recreation does not re-import the same file.
        intent.action = null
        incomingExecutor.execute {
            val payload = copyIncomingUri(uri, mimeType) ?: return@execute
            runOnUiThread {
                if (isDestroyed || isFinishing) return@runOnUiThread
                val channel = incomingFilesChannel
                if (incomingFilesReady && channel != null) {
                    channel.invokeMethod("onFileOpened", payload)
                } else {
                    pendingIncomingFile = payload
                }
            }
        }
    }

    private fun copyIncomingUri(uri: Uri, intentMimeType: String?): Map<String, String?>? {
        return try {
            val resolver = applicationContext.contentResolver
            val resolvedMime = resolver.getType(uri) ?: intentMimeType
            val rawName = queryDisplayName(uri) ?: uri.lastPathSegment ?: "book"
            val safeName = sanitizeFilename(rawName)
            val rootDir = File(applicationContext.cacheDir, "incoming").apply { mkdirs() }
            val dir = File(rootDir, UUID.randomUUID().toString()).apply { mkdirs() }
            val target = File(dir, safeName)
            if (!target.canonicalPath.startsWith(dir.canonicalPath + File.separator)) {
                return null
            }
            val input = resolver.openInputStream(uri) ?: return null
            input.use { stream ->
                FileOutputStream(target).use { output ->
                    stream.copyTo(output)
                }
            }
            mapOf(
                "path" to target.absolutePath,
                "name" to safeName,
                "mimeType" to resolvedMime,
            )
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            applicationContext.contentResolver
                .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (index >= 0) cursor.getString(index) else null
                    } else {
                        null
                    }
                }
        } catch (_: Exception) {
            null
        }
    }

    private fun sanitizeFilename(raw: String): String {
        val lastSegment = raw.substringAfterLast('/').substringAfterLast('\\')
        val cleaned = lastSegment
            .replace("\u0000", "")
            .replace("..", "_")
            .trim()
        return if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") "book" else cleaned
    }

    @Suppress("DEPRECATION")
    private fun readerBarInsets(): List<Double>? {
        val insets = window.decorView.rootWindowInsets ?: return null
        val density = resources.displayMetrics.density
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bars = insets.getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            )
            return listOf(bars.top.toDouble() / density, bars.bottom.toDouble() / density)
        }
        val cutout = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            insets.displayCutout
        } else {
            null
        }
        return listOf(
            maxOf(insets.stableInsetTop, cutout?.safeInsetTop ?: 0).toDouble() / density,
            maxOf(insets.stableInsetBottom, cutout?.safeInsetBottom ?: 0).toDouble() / density,
        )
    }

    @Suppress("DEPRECATION")
    private fun setReaderChromeVisible(visible: Boolean) {
        if (readerChromeVisible == null) {
            originalSystemUiVisibility = window.decorView.systemUiVisibility
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                originalBarsBehavior = window.insetsController?.systemBarsBehavior ?: 0
            }
            keyboardVisible = isKeyboardVisible()
            window.decorView.viewTreeObserver.addOnGlobalLayoutListener(keyboardListener)
        }
        readerChromeVisible = visible
        applyReaderSystemBars()
    }

    @Suppress("DEPRECATION")
    private fun applyReaderSystemBars() {
        val chromeVisible = readerChromeVisible ?: return
        val showBars = chromeVisible || isKeyboardVisible()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // Flutter's SystemUiMode immersive variants are ignored at target
            // SDK 36. Insets visibility still works with enforced edge-to-edge.
            window.insetsController?.let { controller ->
                controller.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                if (showBars) {
                    controller.show(WindowInsets.Type.systemBars())
                } else {
                    controller.hide(WindowInsets.Type.systemBars())
                }
            }
        } else {
            val immersiveFlags = View.SYSTEM_UI_FLAG_FULLSCREEN or
                View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            val current = window.decorView.systemUiVisibility
            window.decorView.systemUiVisibility = if (showBars) {
                current and immersiveFlags.inv()
            } else {
                current or immersiveFlags
            }
        }
    }

    private fun isKeyboardVisible(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return window.decorView.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true
        }
        window.decorView.getWindowVisibleDisplayFrame(visibleFrame)
        return window.decorView.height - visibleFrame.bottom > 100 * resources.displayMetrics.density
    }

    @Suppress("DEPRECATION")
    private fun restoreSystemBars() {
        if (readerChromeVisible == null) return
        readerChromeVisible = null
        window.decorView.removeCallbacks(reapplyAfterKeyboard)
        window.decorView.viewTreeObserver.removeOnGlobalLayoutListener(keyboardListener)
        window.decorView.systemUiVisibility = originalSystemUiVisibility
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.let { controller ->
                controller.systemBarsBehavior = originalBarsBehavior
                controller.show(WindowInsets.Type.systemBars())
            }
        }
    }

    override fun onPostResume() {
        super.onPostResume()
        flutterRefreshRate?.setResumed(true)
        applyReaderSystemBars()
    }

    override fun onPause() {
        flutterRefreshRate?.setResumed(false)
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        flutterRefreshRate?.setFocused(hasFocus)
        if (hasFocus) applyReaderSystemBars()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        flutterRefreshRate?.dispose()
        flutterRefreshRate = null
        restoreSystemBars()
        incomingFilesReady = false
        incomingFilesChannel?.setMethodCallHandler(null)
        incomingFilesChannel = null
        readerChromeChannel?.setMethodCallHandler(null)
        readerChromeChannel = null
        updatesChannel?.setMethodCallHandler(null)
        updatesChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        incomingExecutor.shutdown()
        super.onDestroy()
    }
}
