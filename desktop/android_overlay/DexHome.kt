package __PACKAGE__

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build

/**
 * Samsung DeX refuses to open any app that can be a home screen ("can't run in
 * Samsung DeX. It's designed for tablet Home screens"). So the home-screen part
 * of ClassicDesk is a separate switch (the HomeScreen alias in the manifest):
 * it is turned off while DeX is on, and back on when DeX ends. Run "dex" and
 * "home" turn it off and on by hand.
 */
object DexHome {
    private const val PREFS = "desk_dex"
    private const val OFF_FOR_DEX = "offForDex"
    const val ENTER = "android.app.action.ENTER_KNOX_DESKTOP_MODE"
    const val EXIT = "android.app.action.EXIT_KNOX_DESKTOP_MODE"

    private fun alias(ctx: Context) =
        ComponentName(ctx.packageName, MainActivity::class.java.name.removeSuffix("MainActivity") + "HomeScreen")

    /** True while the screen is in Samsung DeX (Samsung's own config field). */
    fun inDex(ctx: Context): Boolean = try {
        val c = ctx.resources.configuration
        val cls = c.javaClass
        val on = cls.getField("SEM_DESKTOP_MODE_ENABLED").getInt(null)
        cls.getField("semDesktopModeEnabled").getInt(c) == on
    } catch (_: Throwable) {
        false
    }

    fun homeOn(ctx: Context): Boolean =
        ctx.packageManager.getComponentEnabledSetting(alias(ctx)) != PackageManager.COMPONENT_ENABLED_STATE_DISABLED

    /** Turns the home-screen part on or off. [forDex]: remember to turn it back on after DeX. */
    fun setHome(ctx: Context, on: Boolean, forDex: Boolean = false) {
        try {
            if (homeOn(ctx) != on) {
                ctx.packageManager.setComponentEnabledSetting(
                    alias(ctx),
                    if (on) PackageManager.COMPONENT_ENABLED_STATE_DEFAULT else PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                    PackageManager.DONT_KILL_APP,
                )
            }
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putBoolean(OFF_FOR_DEX, !on && forDex).apply()
        } catch (_: Exception) {}
    }

    private fun enterDex(ctx: Context) {
        if (homeOn(ctx)) setHome(ctx, false, forDex = true)
    }

    private fun exitDex(ctx: Context) {
        if (ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(OFF_FOR_DEX, false)) setHome(ctx, true)
    }

    /** Call whenever the screen mode may have changed. */
    fun sync(ctx: Context) {
        if (inDex(ctx)) enterDex(ctx) else exitDex(ctx)
    }

    private var watching = false

    /** Follows DeX starting and stopping while the app is running. */
    fun watch(ctx: Context) {
        if (watching) return
        watching = true
        val app = ctx.applicationContext
        val f = IntentFilter().apply { addAction(ENTER); addAction(EXIT) }
        try {
            if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(Receiver(), f, Context.RECEIVER_EXPORTED)
            else app.registerReceiver(Receiver(), f)
        } catch (_: Exception) {
            watching = false
        }
    }

    class Receiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                ENTER -> enterDex(context)
                EXIT -> exitDex(context)
            }
        }
    }
}
