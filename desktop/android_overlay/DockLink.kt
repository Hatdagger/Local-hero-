package __PACKAGE__

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.view.Display

/**
 * ClassicDesk on a monitor, opened by PocketBar ("Extend" or "External only").
 * PocketBar stays the tablet's home screen, so ClassicDesk's own home-screen
 * part is switched off when PocketBar opens it (otherwise Android would ask
 * again which home screen to use). Log Off or Shut Down on the monitor tells
 * PocketBar, which turns the tablet's screen back on. PocketBar's "Mirror"
 * closes the monitor window through [Receiver].
 */
object DockLink {
    const val POCKETBAR = "com.pocketbar.launcher"
    private const val POCKETBAR_RECEIVER = "com.pocketbar.launcher.DockReceiver"
    private const val POCKETBAR_ACTION = "com.pocketbar.launcher.DOCK"

    private var monitorWindow: java.lang.ref.WeakReference<Activity>? = null

    @Suppress("DEPRECATION")
    fun displayOf(a: Activity): Int = try {
        a.windowManager.defaultDisplay.displayId
    } catch (_: Exception) {
        Display.DEFAULT_DISPLAY
    }

    /** True when this screen is on a monitor rather than the tablet. */
    fun onMonitor(a: Activity) = displayOf(a) != Display.DEFAULT_DISPLAY

    /** Call from onCreate / onNewIntent. */
    fun opened(a: Activity, intent: Intent?) {
        if (onMonitor(a)) monitorWindow = java.lang.ref.WeakReference(a)
        if (intent?.getBooleanExtra("pocketbar_dock", false) != true) return
        a.getSharedPreferences("desk_dock", Context.MODE_PRIVATE).edit().putBoolean("fromPocketBar", true).apply()
        if (DexHome.homeOn(a)) DexHome.setHome(a, false)
    }

    /** Opened from PocketBar at some point (so PocketBar wants to hear when the desktop leaves the monitor). */
    private fun fromPocketBar(ctx: Context) =
        ctx.getSharedPreferences("desk_dock", Context.MODE_PRIVATE).getBoolean("fromPocketBar", false)

    /** Leaving the monitor (Log Off, Shut Down): PocketBar turns the tablet back on. */
    fun leaving(a: Activity) {
        if (!onMonitor(a) || !fromPocketBar(a)) return
        try {
            a.sendBroadcast(
                Intent(POCKETBAR_ACTION).setClassName(POCKETBAR, POCKETBAR_RECEIVER)
                    .putExtra("mode", "mirror").putExtra("closeDesk", false),
            )
        } catch (_: Exception) {}
    }

    /** Log Off on a monitor: close this window and go back to the tablet. False if not on a monitor. */
    fun logOff(a: Activity): Boolean {
        if (!onMonitor(a)) return false
        leaving(a)
        a.finishAndRemoveTask()
        return true
    }

    /** PocketBar chose "Mirror": close the desktop's window on the monitor. */
    class Receiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val a = monitorWindow?.get() ?: return
            if (!a.isFinishing && onMonitor(a)) a.finishAndRemoveTask()
        }
    }
}
