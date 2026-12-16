package app.genesys

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.ParcelFileDescriptor
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.core.content.ContextCompat
import hev.htproxy.TProxyService
import kotlinx.coroutines.runBlocking
import java.io.File

class GenesysVpnService : VpnService() {
    companion object {
        const val ACTION_STOP = "app.genesys.STOP"
        const val ACTION_REBUILD = "app.genesys.REBUILD"
        @Volatile var instance: GenesysVpnService? = null
    }

    private var tun: ParcelFileDescriptor? = null
    private var dpi: DpiProcess? = null
    @Volatile private var gen = 0
    @Volatile private var sess = 0
    @Volatile private var stopping = false
    private var tunnelStarted = false

    override fun onCreate() { super.onCreate(); instance = this }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> { stopAll(); return START_NOT_STICKY }
            ACTION_REBUILD -> {
                if (Engine.state.value == St.ON) {
                    Thread {
                        cleanup()
                        Engine.state.value = St.OFF
                        Thread.sleep(200)
                        startAll()
                    }.start()
                }
                return START_STICKY
            }
        }
        startAll()
        return START_STICKY
    }

    private fun stopPi(): PendingIntent =
        PendingIntent.getService(this, 1, Intent(this, GenesysVpnService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)

    private fun startAll() {
        val st0 = Engine.state.value
        if (st0 == St.ON || st0 == St.STARTING) {
            try { startForeground(1, makeNotif(this, if (st0 == St.ON) "${T("Защита включена")} · ${Profiles.nameOf(Cfg.profile)}" else T("Подключение…"), stopPi())) } catch (_: Exception) {}
            return
        }
        stopping = false
        sess++
        Engine.state.value = St.STARTING
        Engine.message.value = ""
        try { startForeground(1, makeNotif(this, T("Подключение…"), stopPi())) } catch (e: Exception) { Engine.log("foreground: ${e.message}") }
        Thread {
            try { startInner() } catch (t: Throwable) {
                Engine.log("ошибка запуска: ${t.message ?: t.javaClass.simpleName}")
                Engine.message.value = t.message ?: "start error"
                cleanup()
                Engine.state.value = St.ERROR
                stopForegroundSafe(); stopSelf()
            }
        }.start()
    }

    private fun startInner() {
        val port = Engine.pickFreePort(Engine.BASE_DPI_PORT)
        Engine.activePort = port
        val d = DpiProcess(this, port)
        dpi = d
        val args = Engine.buildDpiArgs(this, Engine.currentArgs())
        Engine.log("dpi: порт $port · ${args.joinToString(" ")}")
        if (!d.start(args)) throw IllegalStateException("не удалось запустить движок обхода")
        var ok = false
        for (i in 0 until 30) { if (Engine.portOpen(port)) { ok = true; break }; Thread.sleep(80) }
        if (!ok || !d.alive()) throw IllegalStateException("движок обхода не открыл порт $port (проверьте профиль)")

        val b = Builder().setSession("Genesys").setMtu(8500)
            .addAddress("198.18.0.1", 32)
            .addRoute("0.0.0.0", 0)
            .addDnsServer("198.18.0.2")
        if (Cfg.ipv6) {
            try {
                b.addAddress("fc00::1", 128)
                b.addRoute("::", 0)
            } catch (e: Exception) { Engine.log("ipv6: ${e.message}") }
        }
        val sel = Cfg.appSet()
        var mode = Cfg.appsMode
        if (mode != 0 && sel.isEmpty()) mode = 0
        try {
            if (mode == 1) {
                for (p in sel) if (p != packageName) try { b.addAllowedApplication(p) } catch (_: Exception) {}
            } else {
                b.addDisallowedApplication(packageName)
                if (mode == 2) for (p in sel) try { b.addDisallowedApplication(p) } catch (_: Exception) {}
            }
        } catch (e: Exception) { Engine.log("приложения: ${e.message}") }
        val fd = b.establish() ?: throw IllegalStateException("система не выдала VPN-интерфейс")
        tun = fd

        val conf = File(filesDir, "tproxy.yml")
        val yml = buildString {
            append("misc:\n")
            append("  task-stack-size: 81920\n")
            append("  log-level: warn\n")
            append("tunnel:\n")
            append("  mtu: 8500\n")
            append("  ipv4: 198.18.0.1\n")
            if (Cfg.ipv6) append("  ipv6: 'fc00::1'\n")
            append("socks5:\n")
            append("  port: ").append(port).append('\n')
            append("  address: 127.0.0.1\n")
            // При включённой блокировке QUIC не проксируем UDP — Chrome и YouTube мгновенно переходят на TCP HTTPS
            if (!Cfg.blockQuic) append("  udp: 'udp'\n")
            append("mapdns:\n")
            append("  address: 198.18.0.2\n")
            append("  port: 53\n")
            append("  network: 100.64.0.0\n")
            append("  netmask: 255.192.0.0\n")
            append("  cache-size: 10000\n")
        }
        conf.writeText(yml)

        val started = TProxyService.TProxyStartService(conf.absolutePath, fd.fd)
        tunnelStarted = true
        Thread.sleep(250)
        val running = try { TProxyService.TProxyIsRunning() } catch (_: Throwable) { true }
        Engine.log("туннель: start=$started running=$running ipv6=${Cfg.ipv6} quicBlock=${Cfg.blockQuic} hosts=${Cfg.hostlist}")
        if (!started && !running) throw IllegalStateException("туннель hev-socks5-tunnel не запустился")

        Engine.startedAt = System.currentTimeMillis()
        Engine.offAt = if (Cfg.offTimer > 0) Engine.startedAt + Cfg.offTimer * 60_000L else 0L
        Engine.state.value = St.ON
        Engine.log("защита включена: ${Profiles.nameOf(Cfg.profile)}")
        try {
            (getSystemService(android.app.NotificationManager::class.java))
                .notify(1, makeNotif(this, "${T("Защита включена")} · ${Profiles.nameOf(Cfg.profile)}", stopPi()))
        } catch (_: Exception) {}
        watch(d)
        maintain(sess)
    }

    private fun maintain(s: Int) {
        Thread {
            var last = System.currentTimeMillis()
            var bad = 0
            while (s == sess && !stopping && Engine.state.value == St.ON) {
                try { Thread.sleep(2000) } catch (_: InterruptedException) { return@Thread }
                if (s != sess || stopping) return@Thread
                val now = System.currentTimeMillis()
                val off = Engine.offAt
                if (off > 0 && now >= off) {
                    Engine.log("таймер отключения: время вышло")
                    notifyEvent(this, "Защита выключена по таймеру")
                    stopAll()
                    return@Thread
                }
                if (Cfg.autoHeal && now - last >= Cfg.healMin * 60_000L && !AutoTune.running.value) {
                    last = now
                    val res = try { runBlocking { AutoTune.probe(Engine.activePort, AutoTune.targets()) } } catch (_: Exception) { emptyList() }
                    val ok = res.count { it.ok }
                    Engine.log("авто-восстановление: открылось $ok из ${res.size}")
                    if (res.isNotEmpty() && ok * 2 < res.size) bad++ else bad = 0
                    if (bad >= 2) {
                        bad = 0
                        Engine.log("авто-восстановление: связь пропала, запускаю автоподбор")
                        notifyEvent(this, "Связь пропала — подбираю новый профиль")
                        AutoTune.start(applicationContext)
                    }
                }
            }
        }.apply { isDaemon = true }.start()
    }

    private fun watch(d: DpiProcess) {
        val g = ++gen
        Thread {
            try { d.proc?.waitFor() } catch (_: Exception) {}
            if (g == gen && !stopping && Engine.state.value == St.ON) {
                Engine.log("движок обхода остановился")
                Engine.message.value = "движок обхода остановился"
                notifyEvent(this@GenesysVpnService, "Защита аварийно выключена")
                stopAll(true)
            }
        }.apply { isDaemon = true }.start()
    }

    fun restartDpi() {
        if (Engine.state.value != St.ON) return
        Thread {
            val d = dpi ?: return@Thread
            gen++
            d.stop()
            Thread.sleep(150)
            val args = Engine.buildDpiArgs(this, Engine.currentArgs())
            if (d.start(args)) {
                watch(d)
                Engine.log("профиль применён: ${Profiles.nameOf(Cfg.profile)}")
                try {
                    (getSystemService(android.app.NotificationManager::class.java))
                        .notify(1, makeNotif(this, "${T("Защита включена")} · ${Profiles.nameOf(Cfg.profile)}", stopPi()))
                } catch (_: Exception) {}
            } else stopAll(true)
        }.start()
    }

    private fun cleanup() {
        stopping = true
        gen++
        sess++
        Engine.offAt = 0L
        if (tunnelStarted) { try { TProxyService.TProxyStopService() } catch (_: Throwable) {}; tunnelStarted = false }
        try { tun?.close() } catch (_: Exception) {}
        tun = null
        dpi?.stop(); dpi = null
    }

    private fun stopForegroundSafe() { try { stopForeground(true) } catch (_: Exception) {} }

    fun stopAll(error: Boolean = false) {
        val was = Engine.state.value == St.ON
        cleanup()
        if (was && Engine.startedAt > 0) {
            Cfg.totalSec += (System.currentTimeMillis() - Engine.startedAt) / 1000
            Cfg.sessions += 1; Cfg.save()
        }
        Engine.state.value = if (error) St.ERROR else St.OFF
        Engine.log(if (error) "защита аварийно выключена" else "защита выключена")
        stopForegroundSafe()
        stopSelf()
    }

    override fun onRevoke() { stopAll() }

    override fun onDestroy() {
        if (instance === this) instance = null
        if (Engine.state.value == St.ON || Engine.state.value == St.STARTING) { cleanup(); Engine.state.value = St.OFF }
        super.onDestroy()
    }
}

fun startProtection(ctx: Context) {
    ContextCompat.startForegroundService(ctx, Intent(ctx, GenesysVpnService::class.java))
    if (Cfg.tgAuto) TgRuntime.startService(ctx)
}

fun rebuildVpnIfActive(ctx: Context) {
    if (Engine.state.value == St.ON) {
        ContextCompat.startForegroundService(ctx, Intent(ctx, GenesysVpnService::class.java).setAction(GenesysVpnService.ACTION_REBUILD))
    }
}

class GenesysTile : TileService() {
    private fun refresh() {
        val t = qsTile ?: return
        t.state = if (Engine.state.value == St.ON) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        t.label = "Genesys"
        t.updateTile()
    }

    override fun onStartListening() { refresh() }

    @Suppress("DEPRECATION")
    override fun onClick() {
        val st = Engine.state.value
        if (st == St.ON || st == St.STARTING) GenesysVpnService.instance?.stopAll()
        else if (VpnService.prepare(this) == null) startProtection(this)
        else startActivityAndCollapse(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        refresh()
    }
}
