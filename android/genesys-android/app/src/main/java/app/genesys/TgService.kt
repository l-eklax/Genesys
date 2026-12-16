package app.genesys

import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import androidx.core.content.ContextCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext

object TgRuntime {
    @Volatile var proxy: TgProxy? = null

    fun parseDc(text: String): Map<Int, String> {
        val m = LinkedHashMap<Int, String>()
        for (l in text.split(Regex("[\\r\\n,;]+"))) {
            val r = Regex("^\\s*(\\d{1,3}):((?:\\d{1,3}\\.){3}\\d{1,3})\\s*$").find(l) ?: continue
            m[r.groupValues[1].toInt()] = r.groupValues[2]
        }
        return m
    }

    @Synchronized fun start(): Boolean {
        if (proxy != null) return true
        return try {
            val p = TgProxy("127.0.0.1", Cfg.tgPort, Cfg.tgSecret, parseDc(Cfg.tgDc), Cfg.tgCfDomain) { Engine.log(it) }
            p.start()
            proxy = p
            Engine.tgOn.value = true
            true
        } catch (e: Exception) {
            Engine.log("tg: не запустился: ${e.message}")
            Engine.tgOn.value = false
            false
        }
    }

    @Synchronized fun stop() {
        try { proxy?.stop() } catch (_: Exception) {}
        proxy = null
        Engine.tgOn.value = false
        Engine.log("tg: прокси остановлен")
    }

    fun restartAsync() {
        Thread {
            if (proxy != null) {
                stop()
                Thread.sleep(120)
                start()
            }
        }.apply { isDaemon = true }.start()
    }

    suspend fun testAllDcs(): List<DcTestRes> = withContext(Dispatchers.IO) {
        val existing = proxy
        val tmp = existing ?: TgProxy("127.0.0.1", Cfg.tgPort, Cfg.tgSecret, parseDc(Cfg.tgDc), Cfg.tgCfDomain) { }
        try {
            coroutineScope {
                (1..5).map { dc -> async(Dispatchers.IO) { tmp.testDc(dc) } }.awaitAll()
            }
        } finally {
            if (existing == null) tmp.stop()
        }
    }

    fun startService(ctx: Context) {
        ContextCompat.startForegroundService(ctx, Intent(ctx, TgService::class.java))
    }

    fun stopService(ctx: Context) {
        ctx.startService(Intent(ctx, TgService::class.java).setAction("STOP"))
    }

    fun link(): String = "tg://proxy?server=127.0.0.1&port=${Cfg.tgPort}&secret=dd${Cfg.tgSecret}"
    fun webLink(): String = "https://t.me/proxy?server=127.0.0.1&port=${Cfg.tgPort}&secret=dd${Cfg.tgSecret}"
}

class TgService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "STOP") {
            TgRuntime.stop()
            try { stopForeground(true) } catch (_: Exception) {}
            stopSelf()
            return START_NOT_STICKY
        }
        val stop = PendingIntent.getService(this, 2, Intent(this, TgService::class.java).setAction("STOP"), PendingIntent.FLAG_IMMUTABLE)
        try { startForeground(2, makeNotif(this, "${T("Telegram-прокси")} · 127.0.0.1:${Cfg.tgPort}", stop)) } catch (_: Exception) {}
        Thread {
            if (!TgRuntime.start()) {
                try { stopForeground(true) } catch (_: Exception) {}
                stopSelf()
            }
        }.apply { isDaemon = true }.start()
        return START_STICKY
    }

    override fun onDestroy() { TgRuntime.stop(); super.onDestroy() }
}
