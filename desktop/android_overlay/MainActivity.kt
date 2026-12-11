package __PACKAGE__

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.pm.PackageInstaller
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.view.HapticFeedbackConstants
import android.view.InputDevice
import android.provider.MediaStore
import android.provider.Settings
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.io.File

open class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var initialLink: String? = null

    /**
     * One app engine for the whole process. By default Flutter destroys the
     * engine (and with it the AIM connection) whenever this screen closes, e.g.
     * on Back or when Android tidies up a backgrounded screen. Keeping it in a
     * cache lets the connection carry on while the keep-alive service runs.
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ENGINE_ID)?.let {
            engineReused = true
            return it
        }
        val engine = FlutterEngine(context.applicationContext)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        return engine
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    private var engineReused = false

    companion object {
        const val ENGINE_ID = "aim_main"
        const val INSTALL_ACTION = "com.hatdagger.aim.INSTALL_RESULT"

        fun mouseLockSetting(ctx: Context) =
            ctx.getSharedPreferences("desk_mouse", Context.MODE_PRIVATE).getBoolean("lock", true)

        fun setMouseLockSetting(ctx: Context, on: Boolean) =
            ctx.getSharedPreferences("desk_mouse", Context.MODE_PRIVATE).edit().putBoolean("lock", on).apply()

        /**
         * The screen that has the desktop right now. The home screen and the DeX
         * window (DeskWindowActivity) share one engine, and only one screen can
         * show it at a time: when one takes it, the other is left blank.
         */
        var engineOwner: java.lang.ref.WeakReference<MainActivity>? = null

        /** Which screen was used last, so an update restarts that one. */
        fun lastScreen(ctx: Context): Class<*> {
            val name = ctx.getSharedPreferences("desk_screen", Context.MODE_PRIVATE).getString("last", null)
            return try { if (name != null) Class.forName(name) else MainActivity::class.java } catch (_: Exception) { MainActivity::class.java }
        }
    }

    /** "Size of items": the desktop gets its own density (see DeskScale.kt). */
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(newBase)
        try {
            baseDensity = newBase.resources.configuration.densityDpi
            appliedScale = DeskScale.get(newBase)
            DeskScale.override(newBase, appliedScale)?.let { applyOverrideConfiguration(it) }
        } catch (_: Exception) {}
    }

    private var cursorFrame: XpCursorFrame? = null

    /** Mouse lock (see XpCursorFrame): on in DeX unless turned off. */
    fun updateMouseLock() {
        // Also on a monitor opened from PocketBar: Android keeps its own pointer on the
        // tablet there unless its desktop mode is on, so ClassicDesk draws its own.
        cursorFrame?.lockWanted = mouseLockSetting(this) && (DexHome.inDex(this) || DockLink.onMonitor(this))
    }

    private var baseDensity = 0
    private var appliedScale = 1f

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        initialLink = intent?.dataString
        DexHome.watch(this)
        DexHome.sync(this)
        DockLink.opened(this, intent)
        super.onCreate(savedInstanceState)
    }

    /**
     * Flutter puts its view in here; it goes inside a frame that swaps the
     * mouse pointers for classic ones (see XpCursor.kt).
     */
    override fun setContentView(view: android.view.View) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val frame = XpCursorFrame(this)
            cursorFrame = frame
            frame.addView(view, android.widget.FrameLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT, android.view.ViewGroup.LayoutParams.MATCH_PARENT))
            super.setContentView(frame)
        } else {
            super.setContentView(view)
        }
        hideFocusRings()
    }

    /**
     * With a keyboard attached, Android draws its own coloured focus outline
     * (green on some tablets) around whichever view has the keyboard: the whole
     * desktop, or a web page. The desktop shows focus itself, so turn those
     * outlines off, also for views added later (web pages, video).
     */
    private fun hideFocusRings() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val root = window.decorView
        fun clear(v: android.view.View) {
            if (v.defaultFocusHighlightEnabled) v.defaultFocusHighlightEnabled = false
            if (v is android.view.ViewGroup) for (i in 0 until v.childCount) clear(v.getChildAt(i))
        }
        clear(root)
        root.viewTreeObserver.addOnGlobalLayoutListener { clear(root) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        DockLink.opened(this, intent)
        if (intent.action == INSTALL_ACTION) {
            onInstallResult(intent)
            return
        }
        val link = intent.dataString ?: return
        channel?.invokeMethod("link", link)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        engineOwner = java.lang.ref.WeakReference(this)
        DeskBridge.register(this, flutterEngine)
        DeskMedia.register(this, flutterEngine)
        DeskNet.register(this, flutterEngine)
        DeskLibrary.register(this, flutterEngine)
        DeskPlayback.register(this, flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aim/platform")
        channel = ch
        val app = applicationContext
        ch.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "getInitialLink" -> {
                        result.success(initialLink)
                        initialLink = null
                    }
                    "startService" -> {
                        val text = call.argument<String>("text") ?: "Signed on"
                        val i = Intent(app, AimConnectionService::class.java).putExtra("text", text)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) app.startForegroundService(i) else app.startService(i)
                        result.success(null)
                    }
                    "stopService" -> {
                        app.stopService(Intent(app, AimConnectionService::class.java))
                        result.success(null)
                    }
                    "notifyUnread" -> {
                        AimNotifications.showUnread(app, call.argument<Int>("count") ?: 1)
                        result.success(null)
                    }
                    "clearUnread" -> {
                        AimNotifications.clearUnread(app)
                        result.success(null)
                    }
                    "requestNotificationPermission" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 41)
                        }
                        result.success(null)
                    }
                    "keyClick" -> {
                        keyClick(call.argument<Boolean>("pad") ?: false)
                        result.success(null)
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        val i = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success(null)
                    }
                    "canInstallUpdates" -> {
                        result.success(Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls())
                    }
                    "allowInstallUpdates" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                        }
                        result.success(null)
                    }
                    "installApk" -> {
                        installApk(call.argument<String>("path") ?: "")
                        result.success(null)
                    }
                    "requestIgnoreBatteryOptimizations" -> {
                        requestIgnoreBattery()
                        result.success(null)
                    }
                    "localAddresses" -> {
                        result.success(localAddresses())
                    }
                    "publicDownloads" -> {
                        // Android 11+ lets apps write their own files straight into Download.
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val d = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "AIM")
                            result.success(d.absolutePath)
                        } else {
                            result.success(null)
                        }
                    }
                    "saveToDownloads" -> {
                        val path = call.argument<String>("path") ?: ""
                        val name = call.argument<String>("name") ?: File(path).name
                        Thread {
                            val uri = try { copyToDownloads(File(path), name) } catch (e: Exception) { null }
                            runOnUiThread { result.success(uri?.toString()) }
                        }.start()
                    }
                    "scanFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        MediaScannerConnection.scanFile(app, arrayOf(path), null, null)
                        result.success(null)
                    }
                    "openFile" -> {
                        val where = call.argument<String>("where") ?: ""
                        if (where.startsWith("content://")) {
                            result.success(viewUri(Uri.parse(where), null))
                        } else {
                            val mime = MimeTypeMap.getSingleton()
                                .getMimeTypeFromExtension(File(where).extension.lowercase())
                            MediaScannerConnection.scanFile(app, arrayOf(where), null) { _, uri ->
                                runOnUiThread { result.success(uri != null && viewUri(uri, mime)) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("platform", e.message, null)
            }
        }
        // The engine was already running (screen re-opened by an invite link):
        // it asked for the start-up link long ago, so hand this one over now.
        if (engineReused && initialLink != null) {
            ch.invokeMethod("link", initialLink)
            initialLink = null
        }
    }

    /** A short tick you can feel: controller rumble for pad presses, else the phone. */
    private fun keyClick(pad: Boolean) {
        if (pad && rumbleControllers()) return
        val v = phoneVibrator()
        if (v != null && v.hasVibrator()) {
            val effect = when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q -> VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK)
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O -> VibrationEffect.createOneShot(18, 180)
                else -> null
            }
            if (effect != null) v.vibrate(effect) else @Suppress("DEPRECATION") v.vibrate(18)
            return
        }
        // no vibrator access: fall back to the view's built-in haptic tick
        window?.decorView?.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
    }

    private fun phoneVibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
        else @Suppress("DEPRECATION") (getSystemService(Context.VIBRATOR_SERVICE) as Vibrator)

    /** Rumbles every connected game controller that can. True if any did. */
    private fun rumbleControllers(): Boolean {
        var any = false
        for (id in InputDevice.getDeviceIds()) {
            val dev = InputDevice.getDevice(id) ?: continue
            val src = dev.sources
            if (src and InputDevice.SOURCE_GAMEPAD != InputDevice.SOURCE_GAMEPAD &&
                src and InputDevice.SOURCE_JOYSTICK != InputDevice.SOURCE_JOYSTICK) continue
            val vibs: List<Vibrator> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = dev.vibratorManager
                vm.vibratorIds.map { vm.getVibrator(it) }
            } else {
                @Suppress("DEPRECATION") listOf(dev.vibrator)
            }
            for (v in vibs) {
                if (!v.hasVibrator()) continue
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    v.vibrate(VibrationEffect.createOneShot(35, VibrationEffect.DEFAULT_AMPLITUDE))
                } else {
                    @Suppress("DEPRECATION") v.vibrate(35)
                }
                any = true
            }
        }
        return any
    }

    /**
     * Hands a downloaded update to Android's installer. Android then shows its
     * own "Update this app?" prompt; the app restarts as the new version.
     */
    private fun installApk(path: String) {
        val file = File(path)
        val installer = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(packageName)
        // Android 12+: once AIM has installed itself, later updates can go in
        // without asking again (Android decides; it may still ask).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            file.inputStream().use { input ->
                session.openWrite("aim.apk", 0, file.length()).use { out ->
                    input.copyTo(out)
                    session.fsync(out)
                }
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
            val back = Intent(this, javaClass).setAction(INSTALL_ACTION)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val pending = PendingIntent.getActivity(this, 7, back, flags)
            session.commit(pending.intentSender)
        }
    }

    private fun onInstallResult(intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            @Suppress("DEPRECATION")
            val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            if (confirm != null) startActivity(confirm)
            return
        }
        if (status != PackageInstaller.STATUS_SUCCESS) {
            val msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "status $status"
            channel?.invokeMethod("installFailed", msg)
        }
    }

    /**
     * This device's own addresses (Wi-Fi first), straight from Android. Dart's
     * own interface listing doesn't work on newer Android versions.
     */
    private fun localAddresses(): List<String> {
        val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val out = mutableListOf<String>()
        val nets = mutableListOf<Network>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) cm.activeNetwork?.let { nets.add(it) }
        @Suppress("DEPRECATION")
        for (n in cm.allNetworks) if (!nets.contains(n)) nets.add(n)
        // Wi-Fi and Ethernet before mobile data.
        val ordered = nets.sortedBy { n ->
            val caps = cm.getNetworkCapabilities(n)
            when {
                caps == null -> 3
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> 0
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> 1
                caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> 4
                else -> 2
            }
        }
        for (n in ordered) {
            val lp = cm.getLinkProperties(n) ?: continue
            for (la in lp.linkAddresses) {
                val a = la.address
                if (a.isLoopbackAddress || a.isLinkLocalAddress || a.isAnyLocalAddress) continue
                val text = (a.hostAddress ?: continue).substringBefore('%')
                if (!out.contains(text)) out.add(text)
            }
        }
        return out
    }

    /** Android 10: puts a received file in Download/AIM via the media store. */
    private fun copyToDownloads(src: File, name: String): Uri? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/AIM")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val resolver = applicationContext.contentResolver
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return null
        try {
            resolver.openOutputStream(uri)?.use { out -> src.inputStream().use { it.copyTo(out, 1 shl 20) } }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
    }

    /** Opens [uri] in another app. False if no app can open it. */
    private fun viewUri(uri: Uri, mime: String?): Boolean {
        val i = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, mime ?: contentResolver.getType(uri) ?: "*/*")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            startActivity(Intent.createChooser(i, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (e: Exception) {
            false
        }
    }

    @SuppressLint("BatteryLife")
    private fun requestIgnoreBattery() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (pm.isIgnoringBatteryOptimizations(packageName)) return
        val i = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
        startActivity(i)
    }

    /** Desktop shortcuts keep working while a web page has the keyboard. */
    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        // Some mice / tablets turn the right button into Back before the app
        // sees a click. Turn it back into a right-click on the desktop.
        if (event.keyCode == android.view.KeyEvent.KEYCODE_BACK && event.isFromSource(InputDevice.SOURCE_MOUSE)) {
            if (event.action == android.view.KeyEvent.ACTION_UP) DeskBridge.mouseBack()
            return true
        }
        // Ctrl+Alt lets go of a locked mouse (a click in the desktop takes it back).
        if (event.action == android.view.KeyEvent.ACTION_DOWN &&
            (event.keyCode == android.view.KeyEvent.KEYCODE_ALT_LEFT || event.keyCode == android.view.KeyEvent.KEYCODE_ALT_RIGHT ||
                event.keyCode == android.view.KeyEvent.KEYCODE_CTRL_LEFT || event.keyCode == android.view.KeyEvent.KEYCODE_CTRL_RIGHT) &&
            event.isCtrlPressed && event.isAltPressed) {
            cursorFrame?.unlock()
        }
        if (DeskBridge.interceptKey(this, event)) return true
        return super.dispatchKeyEvent(event)
    }

    // ------------------------------------------------------------ system bars

    private val barHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val hideBarsLater = Runnable { hideSystemBars() }

    /**
     * Keeps Android's status and navigation bars hidden. They come back when
     * a keyboard, dialog or another app pops up, or on an edge swipe; hide them
     * again shortly after, so they don't sit over the taskbar and title bars.
     */
    @Suppress("DEPRECATION")
    private fun hideSystemBars() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.let {
                it.systemBarsBehavior = android.view.WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                it.hide(android.view.WindowInsets.Type.systemBars())
            }
        } else {
            window.decorView.systemUiVisibility = (android.view.View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                or android.view.View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                or android.view.View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                or android.view.View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                or android.view.View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or android.view.View.SYSTEM_UI_FLAG_FULLSCREEN)
        }
    }

    private var watchingBars = false

    @Suppress("DEPRECATION")
    private fun watchSystemBars() {
        if (watchingBars) return
        watchingBars = true
        val decor = window.decorView
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            decor.setOnApplyWindowInsetsListener { v, insets ->
                val t = android.view.WindowInsets.Type.statusBars() or android.view.WindowInsets.Type.navigationBars()
                if (insets.isVisible(t) && hasWindowFocus()) {
                    barHandler.removeCallbacks(hideBarsLater)
                    barHandler.postDelayed(hideBarsLater, 1500)
                }
                v.onApplyWindowInsets(insets)
            }
        } else {
            decor.setOnSystemUiVisibilityChangeListener { vis ->
                if (vis and android.view.View.SYSTEM_UI_FLAG_FULLSCREEN == 0) {
                    barHandler.removeCallbacks(hideBarsLater)
                    barHandler.postDelayed(hideBarsLater, 1500)
                }
            }
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            watchSystemBars()
            hideSystemBars()
        }
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        DexHome.sync(this)
        updateMouseLock()
        // Moving to or from DeX (or another screen) changes the density, so
        // build the screen again at the size chosen for it.
        val real = baseContext.resources.configuration.densityDpi
        val scale = DeskScale.get(this)
        if (scale != appliedScale || (real != baseDensity && scale != 1f)) recreate()
    }

    override fun onResume() {
        super.onResume()
        DexHome.sync(this)
        getSharedPreferences("desk_screen", Context.MODE_PRIVATE).edit().putString("last", javaClass.name).apply()
        if (engineOwner?.get() !== this) {
            // The other screen (home screen or DeX window) took the desktop while
            // this one was in the background, so this one is blank: build it again
            // and take the desktop back.
            recreate()
            return
        }
        hideSystemBars()
        updateMouseLock()
        channel?.invokeMethod("resumed", null)
        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(AimNotifications.UNREAD_ID)
    }
}
