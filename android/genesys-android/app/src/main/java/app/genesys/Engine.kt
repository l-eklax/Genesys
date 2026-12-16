package app.genesys

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

enum class St { OFF, STARTING, ON, ERROR }

object Engine {
    const val BASE_DPI_PORT = 10800
    @Volatile var activePort: Int = BASE_DPI_PORT

    val state = MutableStateFlow(St.OFF)
    val message = MutableStateFlow("")
    val tgOn = MutableStateFlow(false)
    val uiVisible = MutableStateFlow(true)
    val logs = MutableStateFlow<List<String>>(emptyList())
    @Volatile var startedAt = 0L
    @Volatile var offAt = 0L

    fun log(s: String) {
        val t = SimpleDateFormat("HH:mm:ss", Locale.getDefault()).format(Date())
        logs.update { (it + "$t  $s").takeLast(300) }
    }

    fun currentArgs(): List<String> =
        if (Cfg.profile == Profiles.CUSTOM) Cfg.customArgs.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        else Profiles.byKey(Cfg.profile)?.args ?: Profiles.all[0].args

    fun portOpen(port: Int): Boolean = try {
        Socket().use { it.connect(InetSocketAddress("127.0.0.1", port), 250); true }
    } catch (_: Exception) { false }

    // Выбирает свободный локальный порт (защита от осиротевшего процесса libbyedpi.so после убийства приложения)
    fun pickFreePort(start: Int = BASE_DPI_PORT, count: Int = 20): Int {
        for (p in start until (start + count)) {
            val ok = try {
                ServerSocket().use { ss ->
                    ss.reuseAddress = true
                    ss.bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), p))
                    true
                }
            } catch (_: Exception) { false }
            if (ok) return p
        }
        return start
    }

    // Собирает файл доменов hosts.txt (встроенный list-general + пользовательские домены)
    fun prepareHostsFile(ctx: Context): File? {
        return try {
            val base = try {
                ctx.assets.open("hosts-general.txt").bufferedReader(Charsets.UTF_8).use { it.readText() }
            } catch (_: Exception) { "" }
            val extra = Cfg.customHosts.lines()
                .map { it.trim().removePrefix("^").lowercase(Locale.US) }
                .filter { it.isNotEmpty() && !it.startsWith("#") && it.contains('.') }
                .joinToString("\n")
            val out = File(ctx.filesDir, "hosts.txt")
            val combined = buildString {
                if (base.isNotBlank()) append(base.trim()).append('\n')
                if (extra.isNotBlank()) append(extra.trim()).append('\n')
            }
            if (combined.isBlank()) return null
            out.writeText(combined, Charsets.UTF_8)
            out
        } catch (e: Exception) {
            log("hosts: ${e.message}")
            null
        }
    }

    // Дополняет аргументы ByeDPI: добавляет --hosts в каждую --auto-группу и -U при блокировке QUIC
    fun buildDpiArgs(ctx: Context, rawArgs: List<String>, useHostlist: Boolean = Cfg.hostlist, blockQuic: Boolean = Cfg.blockQuic): List<String> {
        val out = ArrayList<String>(rawArgs.size + 8)
        val hasUdpFake = rawArgs.any { it == "--udp-fake" || it.startsWith("--udp-fake=") || it == "-a" || it.startsWith("-a") }
        val hasNoUdp = rawArgs.any { it == "-U" || it == "--no-udp" }
        if (blockQuic && !hasUdpFake && !hasNoUdp) {
            out.add("-U")
        }
        val hostsFile = if (useHostlist) prepareHostsFile(ctx) else null
        val alreadyHasHosts = rawArgs.any { it == "--hosts" || it.startsWith("--hosts=") || it == "-H" }
        if (hostsFile != null && !alreadyHasHosts) {
            out.add("--hosts")
            out.add(hostsFile.absolutePath)
            for (tok in rawArgs) {
                out.add(tok)
                if (tok.startsWith("--auto=") || tok == "-At" || tok == "-Ar" || tok == "-As" || tok == "-An") {
                    out.add("--hosts")
                    out.add(hostsFile.absolutePath)
                }
            }
        } else {
            out.addAll(rawArgs)
        }
        return out
    }
}

class DpiProcess(private val ctx: Context, val port: Int, private val silentLog: Boolean = false) {
    @Volatile var proc: Process? = null

    fun start(args: List<String>): Boolean {
        stop()
        val bin = File(ctx.applicationInfo.nativeLibraryDir, "libbyedpi.so")
        if (!bin.exists()) { if (!silentLog) Engine.log("dpi: libbyedpi.so не найден"); return false }
        try { bin.setExecutable(true) } catch (_: Exception) {}
        val cmd = mutableListOf(bin.absolutePath, "-i", "127.0.0.1", "-p", port.toString())
        cmd.addAll(args)
        return try {
            val p = ProcessBuilder(cmd).redirectErrorStream(true).start()
            proc = p
            Thread {
                try {
                    p.inputStream.bufferedReader().forEachLine { ln ->
                        if (!silentLog && ln.isNotBlank()) Engine.log("dpi: $ln")
                    }
                } catch (_: Exception) {}
            }.apply { isDaemon = true }.start()
            true
        } catch (e: Exception) {
            if (!silentLog) Engine.log("dpi: не запустился: ${e.message}")
            false
        }
    }

    fun alive(): Boolean = try { proc?.exitValue(); false } catch (_: IllegalThreadStateException) { true } catch (_: Exception) { false }

    fun stop() {
        val p = proc ?: return
        proc = null
        try { p.destroy() } catch (_: Exception) {}
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                if (!p.waitFor(120, java.util.concurrent.TimeUnit.MILLISECONDS)) p.destroyForcibly()
            }
        } catch (_: Exception) {}
    }
}

@Suppress("DEPRECATION")
fun makeNotif(ctx: Context, text: String, stopIntent: PendingIntent): Notification {
    val ch = "genesys"
    if (Build.VERSION.SDK_INT >= 26) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(ch, "Genesys", NotificationManager.IMPORTANCE_LOW))
    }
    val open = PendingIntent.getActivity(ctx, 0, Intent(ctx, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
    val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(ctx, ch) else Notification.Builder(ctx)
    return b.setSmallIcon(R.drawable.ic_stat).setContentTitle("Genesys").setContentText(text)
        .setContentIntent(open).setOngoing(true)
        .addAction(R.drawable.ic_stat, T("Выключить"), stopIntent).build()
}

@Suppress("DEPRECATION")
fun notifyEvent(ctx: Context, text: String) {
    if (!Cfg.notifyOn) return
    try {
        val ch = "genesys_events"
        val nm = ctx.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) nm.createNotificationChannel(NotificationChannel(ch, "Genesys Events", NotificationManager.IMPORTANCE_DEFAULT))
        val open = PendingIntent.getActivity(ctx, 0, Intent(ctx, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(ctx, ch) else Notification.Builder(ctx)
        nm.notify(3, b.setSmallIcon(R.drawable.ic_stat).setContentTitle("Genesys").setContentText(text).setContentIntent(open).setAutoCancel(true).build())
    } catch (_: Exception) {}
}
