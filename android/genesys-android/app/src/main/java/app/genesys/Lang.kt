package app.genesys

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONObject
import java.util.Locale

val LANG_OPTS = listOf(
    "auto" to "Auto",
    "ru" to "RU",
    "en" to "EN",
    "tr" to "TR",
    "fa" to "FA",
    "zh" to "中文"
)

object Lang {
    private var map: Map<String, String> = emptyMap()
    private var appCtx: Context? = null
    var activeCode by mutableStateOf("ru")
        private set
    var rev by mutableStateOf(0)
        private set

    val isRtl: Boolean get() = activeCode == "fa"

    fun resolveCode(pref: String = Cfg.lang): String {
        val l = pref.lowercase(Locale.US)
        if (l in setOf("ru", "en", "tr", "fa", "zh")) return l
        val sys = Locale.getDefault().language.lowercase(Locale.US)
        return when {
            sys == "ru" || sys == "be" || sys == "uk" -> "ru"
            sys == "tr" -> "tr"
            sys == "fa" -> "fa"
            sys == "zh" -> "zh"
            else -> "en"
        }
    }

    fun init(ctx: Context) {
        appCtx = ctx.applicationContext
        reload()
    }

    fun reload() {
        val ctx = appCtx ?: return
        val code = resolveCode(Cfg.lang)
        val loaded = HashMap<String, String>()
        try {
            val raw = ctx.assets.open("lang/$code.json").bufferedReader(Charsets.UTF_8).use { it.readText() }
            val j = JSONObject(raw)
            val keys = j.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                loaded[k] = j.optString(k, k)
            }
        } catch (e: Exception) {
            Engine.log("lang: ${e.message}")
        }
        map = loaded
        activeCode = code
        rev++
    }

    fun tr(s: String): String {
        @Suppress("UNUSED_VARIABLE")
        val r = rev
        return map[s] ?: s
    }
}

fun T(s: String): String = Lang.tr(s)
