package __PACKAGE__

import android.content.Context
import android.content.res.Configuration

/**
 * "Size of items" (Display Properties): draws the whole desktop bigger or
 * smaller by giving the desktop screen its own pixel density. Kept separately
 * for the tablet screen and for Samsung DeX.
 */
object DeskScale {
    private const val PREFS = "desk_scale"

    private fun key(ctx: Context) = if (DexHome.inDex(ctx)) "dex" else "tablet"

    fun get(ctx: Context): Float {
        val v = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getFloat(key(ctx), 1f)
        return if (v < 0.5f || v > 3f) 1f else v
    }

    fun set(ctx: Context, v: Float) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putFloat(key(ctx), v).commit()
    }

    /** Only the density changes; everything else follows the device. */
    fun override(base: Context, scale: Float): Configuration? {
        if (scale == 1f) return null
        val real = base.resources.configuration.densityDpi
        return Configuration().apply { densityDpi = (real * scale).toInt().coerceAtLeast(60) }
    }
}
