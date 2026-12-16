package app.genesys

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONObject
import java.security.SecureRandom

const val DEFAULT_TARGETS = "https://discord.com\nhttps://gateway.discord.com\nhttps://cdn.discordapp.com\nhttps://www.youtube.com\nhttps://i.ytimg.com\nhttps://web.telegram.org"
const val DEFAULT_DC = "1:149.154.175.50\n2:149.154.167.220\n3:149.154.175.100\n4:149.154.167.220\n5:91.108.56.130"

val SCENE_KEYS = listOf("space", "min")
val BG_KEYS = listOf("night", "deep", "black")
val CARD_STYLES = listOf("glass", "dark", "clear")
val BORDER_STYLES = listOf("normal", "accent", "none")
val BRIGHT_KEYS = listOf("dim", "normal", "bright")
val NEB_KEYS = listOf("off", "soft", "normal")
val STAR_KEYS = listOf("low", "mid", "high")
val FPS_OPTS = listOf(15, 20, 30, 60)
val HEAL_OPTS = listOf(5, 15, 30)
val OFF_OPTS = listOf(0, 60, 120, 240)

object Cfg {
    private lateinit var sp: SharedPreferences

    // движок и сеть
    var profile by mutableStateOf("auto-smart")
    var customArgs by mutableStateOf("")
    var ipv6 by mutableStateOf(true)
    var blockQuic by mutableStateOf(true)
    var hostlist by mutableStateOf(false)
    var customHosts by mutableStateOf("")

    // Telegram
    var tgAuto by mutableStateOf(false)
    var tgPort by mutableStateOf(1443)
    var tgSecret by mutableStateOf("")
    var tgDc by mutableStateOf(DEFAULT_DC)
    var tgCfDomain by mutableStateOf("")

    // приложения, проверки и статистика
    var appsMode by mutableStateOf(0)          // 0 все, 1 только выбранные, 2 все кроме выбранных
    var apps by mutableStateOf("")
    var targets by mutableStateOf(DEFAULT_TARGETS)
    var scanDate by mutableStateOf("")
    var scanLast by mutableStateOf("")
    var sessions by mutableStateOf(0)
    var totalSec by mutableStateOf(0L)

    // язык, запуск и автоматика (паритет с Windows 1.0)
    var lang by mutableStateOf("auto")
    var autoConnect by mutableStateOf(false)
    var bootStart by mutableStateOf(false)
    var notifyOn by mutableStateOf(true)
    var autoHeal by mutableStateOf(false)
    var healMin by mutableStateOf(15)
    var offTimer by mutableStateOf(0)

    // оформление и графика (9 цветов, стиль карточек, рамка, яркость космоса)
    var scene by mutableStateOf("space")
    var parallax by mutableStateOf(true)
    var accent by mutableStateOf("blue")
    var bg by mutableStateOf("night")
    var cardStyle by mutableStateOf("glass")
    var cardBorder by mutableStateOf("normal")
    var bgBright by mutableStateOf("normal")
    var neb by mutableStateOf("normal")
    var stars by mutableStateOf(true)
    var starCount by mutableStateOf("mid")
    var sats by mutableStateOf(true)
    var shoot by mutableStateOf(true)
    var orbit by mutableStateOf(true)
    var fps by mutableStateOf(20)
    var pageAnim by mutableStateOf(true)

    fun init(ctx: Context) {
        sp = ctx.getSharedPreferences("genesys", Context.MODE_PRIVATE)
        profile = sp.getString("profile", "auto-smart") ?: "auto-smart"
        if (profile != Profiles.CUSTOM && Profiles.byKey(profile) == null) profile = "auto-smart"
        customArgs = sp.getString("customArgs", "") ?: ""
        ipv6 = sp.getBoolean("ipv6", true)
        blockQuic = sp.getBoolean("blockQuic", true)
        hostlist = sp.getBoolean("hostlist", false)
        customHosts = sp.getString("customHosts", "") ?: ""

        tgAuto = sp.getBoolean("tgAuto", false)
        tgPort = sp.getInt("tgPort", 1443)
        tgSecret = sp.getString("tgSecret", "") ?: ""
        if (!Regex("^[0-9a-fA-F]{32}$").matches(tgSecret)) tgSecret = newSecret()
        val savedDc = sp.getString("tgDc", DEFAULT_DC) ?: DEFAULT_DC
        // миграция со старого списка (где были только DC2/DC4) на полный DC1-DC5
        tgDc = if (savedDc.trim() == "2:149.154.167.220\n4:149.154.167.220") DEFAULT_DC else savedDc
        tgCfDomain = sp.getString("tgCfDomain", "") ?: ""

        appsMode = sp.getInt("appsMode", 0)
        apps = sp.getString("apps", "") ?: ""
        targets = sp.getString("targets", DEFAULT_TARGETS) ?: DEFAULT_TARGETS
        scanDate = sp.getString("scanDate", "") ?: ""
        scanLast = sp.getString("scanLast", "") ?: ""
        sessions = sp.getInt("sessions", 0)
        totalSec = sp.getLong("totalSec", 0L)

        lang = pick(sp.getString("lang", "auto") ?: "auto", LANG_OPTS.map { it.first }, "auto")
        autoConnect = sp.getBoolean("autoConnect", false)
        bootStart = sp.getBoolean("bootStart", false)
        notifyOn = sp.getBoolean("notifyOn", true)
        autoHeal = sp.getBoolean("autoHeal", false)
        healMin = pickInt(sp.getInt("healMin", 15), HEAL_OPTS, 15)
        offTimer = pickInt(sp.getInt("offTimer", 0), OFF_OPTS, 0)

        scene = pick(sp.getString("scene", "space") ?: "space", SCENE_KEYS, "space")
        parallax = sp.getBoolean("parallax", true)
        accent = pick(sp.getString("accent", "blue") ?: "blue", ACCENTS.map { it.first }, "blue")
        bg = pick(sp.getString("bg", "night") ?: "night", BG_KEYS, "night")
        cardStyle = pick(sp.getString("cardStyle", "glass") ?: "glass", CARD_STYLES, "glass")
        cardBorder = pick(sp.getString("cardBorder", "normal") ?: "normal", BORDER_STYLES, "normal")
        bgBright = pick(sp.getString("bgBright", "normal") ?: "normal", BRIGHT_KEYS, "normal")
        neb = pick(sp.getString("neb", "normal") ?: "normal", NEB_KEYS, "normal")
        stars = sp.getBoolean("stars", true)
        starCount = pick(sp.getString("starCount", "mid") ?: "mid", STAR_KEYS, "mid")
        sats = sp.getBoolean("sats", true)
        shoot = sp.getBoolean("shoot", true)
        orbit = sp.getBoolean("orbit", true)
        fps = pickInt(sp.getInt("fps", 20), FPS_OPTS, 20)
        pageAnim = sp.getBoolean("pageAnim", true)
        save()
    }

    fun save() {
        if (!::sp.isInitialized) return
        sp.edit()
            .putString("profile", profile).putString("customArgs", customArgs)
            .putBoolean("ipv6", ipv6).putBoolean("blockQuic", blockQuic)
            .putBoolean("hostlist", hostlist).putString("customHosts", customHosts)
            .putBoolean("tgAuto", tgAuto).putInt("tgPort", tgPort).putString("tgSecret", tgSecret)
            .putString("tgDc", tgDc).putString("tgCfDomain", tgCfDomain)
            .putInt("appsMode", appsMode).putString("apps", apps)
            .putString("targets", targets).putString("scanDate", scanDate)
            .putString("scanLast", scanLast).putInt("sessions", sessions).putLong("totalSec", totalSec)
            .putString("lang", lang)
            .putBoolean("autoConnect", autoConnect).putBoolean("bootStart", bootStart)
            .putBoolean("notifyOn", notifyOn).putBoolean("autoHeal", autoHeal)
            .putInt("healMin", healMin).putInt("offTimer", offTimer)
            .putString("scene", scene).putBoolean("parallax", parallax).putString("accent", accent).putString("bg", bg)
            .putString("cardStyle", cardStyle).putString("cardBorder", cardBorder).putString("bgBright", bgBright)
            .putString("neb", neb).putBoolean("stars", stars).putString("starCount", starCount)
            .putBoolean("sats", sats).putBoolean("shoot", shoot).putBoolean("orbit", orbit)
            .putInt("fps", fps).putBoolean("pageAnim", pageAnim)
            .apply()
    }

    private fun pick(v: String, allowed: List<String>, def: String): String = if (v in allowed) v else def
    private fun pickInt(v: Int, allowed: List<Int>, def: Int): Int = if (v in allowed) v else def

    fun newSecret(): String {
        val b = ByteArray(16)
        SecureRandom().nextBytes(b)
        return b.joinToString("") { "%02x".format(it) }
    }

    fun appSet(): Set<String> = apps.split(",").map { it.trim() }.filter { it.isNotEmpty() }.toSet()

    fun resetSettings() {
        profile = "auto-smart"; customArgs = ""; ipv6 = true; blockQuic = true; hostlist = false; customHosts = ""
        tgAuto = false; tgPort = 1443; tgDc = DEFAULT_DC; tgCfDomain = ""
        appsMode = 0; apps = ""; targets = DEFAULT_TARGETS
        lang = "auto"; autoConnect = false; bootStart = false; notifyOn = true
        autoHeal = false; healMin = 15; offTimer = 0
        scene = "space"; parallax = true; accent = "blue"; bg = "night"; cardStyle = "glass"; cardBorder = "normal"; bgBright = "normal"
        neb = "normal"; stars = true; starCount = "mid"; sats = true; shoot = true; orbit = true; fps = 20; pageAnim = true
        save()
        Lang.reload()
    }

    // совместимый с Windows Genesys 1.0 JSON-формат экспорта/импорта
    fun exportJson(): String = JSONObject().apply {
        put("app", "genesys-android"); put("version", "1.0")
        put("last", profile); put("custom_args", customArgs)
        put("ipv6", ipv6); put("block_quic", blockQuic); put("hostlist", hostlist); put("custom_hosts", customHosts)
        put("tg_autostart", tgAuto); put("tg_port", tgPort); put("tg_secret", tgSecret)
        put("tg_dc", tgDc); put("tg_cf_domain", tgCfDomain)
        put("apps_mode", appsMode); put("apps", apps); put("targets", targets)
        put("lang", lang); put("auto_connect", autoConnect); put("boot_start", bootStart); put("notify", notifyOn)
        put("auto_heal", autoHeal); put("heal_min", healMin); put("off_timer", offTimer)
        put("scene", scene); put("parallax", parallax); put("accent", accent); put("bg", bg); put("card_style", cardStyle)
        put("win_border", cardBorder); put("bg_bright", bgBright); put("neb", neb)
        put("stars", stars); put("star_count", starCount); put("sats", sats); put("shoot", shoot)
        put("orbit", orbit); put("fps", fps); put("page_anim", pageAnim)
    }.toString(2)

    fun importJson(text: String): Boolean {
        val o = try { JSONObject(text) } catch (e: Exception) { return false }
        val p = o.optString("last", profile)
        if (p == Profiles.CUSTOM || Profiles.byKey(p) != null) profile = p
        customArgs = o.optString("custom_args", customArgs)
        ipv6 = o.optBoolean("ipv6", ipv6)
        blockQuic = o.optBoolean("block_quic", blockQuic)
        hostlist = o.optBoolean("hostlist", hostlist)
        customHosts = o.optString("custom_hosts", customHosts)
        tgAuto = o.optBoolean("tg_autostart", tgAuto)
        val port = o.optInt("tg_port", tgPort)
        if (port in 1024..65535) tgPort = port
        val sec = o.optString("tg_secret", tgSecret).lowercase()
        if (Regex("^[0-9a-f]{32}$").matches(sec)) tgSecret = sec
        tgDc = o.optString("tg_dc", tgDc)
        tgCfDomain = o.optString("tg_cf_domain", tgCfDomain)
        val am = o.optInt("apps_mode", appsMode)
        if (am in 0..2) appsMode = am
        apps = o.optString("apps", apps)
        targets = o.optString("targets", targets)
        lang = pick(o.optString("lang", lang), LANG_OPTS.map { it.first }, lang)
        autoConnect = o.optBoolean("auto_connect", autoConnect)
        bootStart = o.optBoolean("boot_start", bootStart)
        notifyOn = o.optBoolean("notify", notifyOn)
        autoHeal = o.optBoolean("auto_heal", autoHeal)
        healMin = pickInt(o.optInt("heal_min", healMin), HEAL_OPTS, healMin)
        offTimer = pickInt(o.optInt("off_timer", offTimer), OFF_OPTS, offTimer)
        scene = pick(o.optString("scene", scene), SCENE_KEYS, scene)
        parallax = o.optBoolean("parallax", parallax)
        accent = pick(o.optString("accent", accent), ACCENTS.map { it.first }, accent)
        bg = pick(o.optString("bg", bg), BG_KEYS, bg)
        cardStyle = pick(o.optString("card_style", cardStyle), CARD_STYLES, cardStyle)
        cardBorder = pick(o.optString("win_border", cardBorder), BORDER_STYLES, cardBorder)
        bgBright = pick(o.optString("bg_bright", bgBright), BRIGHT_KEYS, bgBright)
        neb = pick(o.optString("neb", neb), NEB_KEYS, neb)
        stars = o.optBoolean("stars", stars)
        starCount = pick(o.optString("star_count", starCount), STAR_KEYS, starCount)
        sats = o.optBoolean("sats", sats)
        shoot = o.optBoolean("shoot", shoot)
        orbit = o.optBoolean("orbit", orbit)
        fps = pickInt(o.optInt("fps", fps), FPS_OPTS, fps)
        pageAnim = o.optBoolean("page_anim", pageAnim)
        save()
        Lang.reload()
        return true
    }
}
