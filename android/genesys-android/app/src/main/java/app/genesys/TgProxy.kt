package app.genesys

import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

data class DcTestRes(val dc: Int, val ok: Boolean, val via: String, val ms: Long)

/**
 * Надёжный локальный MTProto-прокси (obfuscated2, секрет "dd"+hex) для Telegram Android.
 * Каскад маршрутов для каждого DC1–DC5 (и DC203):
 *   1) Прямой WebSocket wss://kws{N}[-1].web.telegram.org/apiws (с кэшем мёртвых узлов на 45 с)
 *   2) Пользовательский Cloudflare-домен wss://kws{N}.{cfDomain}/apiws (если задан)
 *   3) WebSocket через локальный ByeDPI SOCKS5 (если включена защита Genesys — спасает, когда провайдер режет web.telegram.org по SNI)
 *   4) Прямой MTProto TCP:443 (через ByeDPI SOCKS5 или напрямую)
 */
class TgProxy(
    private val host: String,
    private val port: Int,
    secretHex: String,
    private val dcIps: Map<Int, String>,
    private val cfDomain: String,
    private val log: (String) -> Unit
) {
    private val secret: ByteArray = secretHex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    @Volatile private var server: ServerSocket? = null
    private val pool = Executors.newCachedThreadPool()
    private val rnd = SecureRandom()
    val up = AtomicLong(0)
    val down = AtomicLong(0)

    // Кэш недоступных маршрутов (ключ -> время истечения cooldown), чтобы Telegram не ждал таймауты повторно
    private val deadUntil = ConcurrentHashMap<String, Long>()
    private val cooldownMs = 45_000L

    private val defaultDcIps = mapOf(
        1 to "149.154.175.50",
        2 to "149.154.167.220",
        3 to "149.154.175.100",
        4 to "149.154.167.220",
        5 to "91.108.56.130"
    )

    private fun ipForDc(dc: Int): String? = dcIps[dc] ?: defaultDcIps[dc]

    private val customDns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> {
            val m = Regex("^kws(\\d+)(?:-1)?\\.web\\.telegram\\.org$").find(hostname)
            if (m != null) {
                val dcNum = m.groupValues[1].toIntOrNull()
                val ip = dcNum?.let { ipForDc(it) }
                if (ip != null) return listOf(InetAddress.getByName(ip))
            }
            return Dns.SYSTEM.lookup(hostname)
        }
    }

    private val directHttp: OkHttpClient = OkHttpClient.Builder()
        .protocols(listOf(Protocol.HTTP_1_1))
        .connectTimeout(4, TimeUnit.SECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .pingInterval(25, TimeUnit.SECONDS)
        .dns(customDns)
        .build()

    @Volatile private var dpiHttpPort: Int = -1
    @Volatile private var dpiHttp: OkHttpClient? = null

    private fun getDpiHttp(): OkHttpClient? {
        if (Engine.state.value != St.ON) return null
        val p = Engine.activePort
        val cur = dpiHttp
        if (cur != null && dpiHttpPort == p) return cur
        val built = OkHttpClient.Builder()
            .protocols(listOf(Protocol.HTTP_1_1))
            .proxy(Proxy(Proxy.Type.SOCKS, InetSocketAddress("127.0.0.1", p)))
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(25, TimeUnit.SECONDS)
            .dns(customDns)
            .build()
        dpiHttpPort = p
        dpiHttp = built
        return built
    }

    fun start() {
        val ss = ServerSocket()
        ss.reuseAddress = true
        ss.bind(InetSocketAddress(InetAddress.getByName(host), port), 64)
        server = ss
        Thread {
            while (!ss.isClosed) {
                try {
                    val s = ss.accept()
                    pool.execute {
                        try { handle(s) }
                        catch (e: Exception) { log("tg: ${e.message}") }
                        finally { try { s.close() } catch (_: Exception) {} }
                    }
                } catch (_: Exception) { break }
            }
        }.apply { isDaemon = true }.start()
        log("tg: прокси слушает $host:$port")
    }

    fun stop() {
        try { server?.close() } catch (_: Exception) {}
        server = null
        pool.shutdownNow()
        try { directHttp.dispatcher.executorService.shutdown(); directHttp.connectionPool.evictAll() } catch (_: Exception) {}
        try { dpiHttp?.dispatcher?.executorService?.shutdown(); dpiHttp?.connectionPool?.evictAll() } catch (_: Exception) {}
        dpiHttp = null
    }

    private fun isDead(key: String): Boolean {
        val until = deadUntil[key] ?: return false
        if (System.currentTimeMillis() >= until) { deadUntil.remove(key); return false }
        return true
    }

    private fun markDead(key: String) {
        deadUntil[key] = System.currentTimeMillis() + cooldownMs
    }

    private fun sha256(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b)

    private fun ctr(key: ByteArray, iv: ByteArray): Cipher {
        val c = Cipher.getInstance("AES/CTR/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
        return c
    }

    private fun readFully(i: InputStream, b: ByteArray) {
        var o = 0
        while (o < b.size) {
            val n = i.read(b, o, b.size - o)
            if (n < 0) throw java.io.EOFException("клиент закрыл соединение")
            o += n
        }
    }

    private fun badFirst(up: ByteArray): Boolean {
        if (up[0] == 0xef.toByte()) return true
        val w = ByteBuffer.wrap(up).order(ByteOrder.LITTLE_ENDIAN).getInt(0)
        if (w == 0x44414548 || w == 0x54534f50 || w == 0x20544547 || w == 0x4954504f || w == 0x02010316 ||
            w == 0xdddddddd.toInt() || w == 0xeeeeeeee.toInt()) return true
        return up[4].toInt() == 0 && up[5].toInt() == 0 && up[6].toInt() == 0 && up[7].toInt() == 0
    }

    private data class WsCandidate(val label: String, val url: String, val client: OkHttpClient)

    private fun candidatesFor(dcAbs: Int, media: Boolean): List<WsCandidate> {
        val out = ArrayList<WsCandidate>()
        val h1 = if (media) "kws$dcAbs-1.web.telegram.org" else "kws$dcAbs.web.telegram.org"
        val h2 = if (media) "kws$dcAbs.web.telegram.org" else "kws$dcAbs-1.web.telegram.org"
        val cf = cfDomain.trim()

        // 1. Пользовательский CF-домен (если задан — обычно самый быстрый в РФ/Иране)
        if (cf.isNotEmpty()) {
            out.add(WsCandidate("cf:$h1", "wss://kws$dcAbs${if (media) "-1" else ""}.$cf/apiws", directHttp))
        }
        // 2. Прямой WebSocket Telegram
        out.add(WsCandidate("ws:$h1", "wss://$h1/apiws", directHttp))
        out.add(WsCandidate("ws:$h2", "wss://$h2/apiws", directHttp))
        // 3. WebSocket через локальный ByeDPI SOCKS5 (если защита активна)
        val dpi = getDpiHttp()
        if (dpi != null) {
            out.add(WsCandidate("dpi-ws:$h1", "wss://$h1/apiws", dpi))
            if (cf.isNotEmpty()) {
                out.add(WsCandidate("dpi-cf:$h1", "wss://kws$dcAbs.$cf/apiws", dpi))
            }
        }
        return out
    }

    private fun handle(sock: Socket) {
        sock.tcpNoDelay = true
        sock.soTimeout = 15000
        val inp = sock.getInputStream()
        val out = sock.getOutputStream()

        val init = ByteArray(64)
        readFully(inp, init)
        val rev = init.copyOfRange(8, 56).reversedArray()
        val cDec = ctr(sha256(init.copyOfRange(8, 40) + secret), init.copyOfRange(40, 56))
        val cEnc = ctr(sha256(rev.copyOfRange(0, 32) + secret), rev.copyOfRange(32, 48))
        val plain = cDec.update(init) ?: return
        val tag = plain.copyOfRange(56, 60)
        val okTag = tag.all { it == 0xdd.toByte() } || tag.all { it == 0xee.toByte() } || tag.all { it == 0xef.toByte() }
        if (!okTag) { log("tg: неверный секрет или протокол"); return }
        val dc = (((plain[61].toInt() and 0xff) shl 8) or (plain[60].toInt() and 0xff)).toShort().toInt()
        val rawAbs = Math.abs(dc)
        // DC 203 — служебный/тестовый узел Telegram, маршрутизируется как DC2
        val dcAbs = if (rawAbs == 203) 2 else rawAbs
        if (dcAbs !in 1..5) { log("tg: неподдерживаемый DC $dc"); return }
        val media = dc < 0

        var u: ByteArray
        do { u = ByteArray(64).also { rnd.nextBytes(it) } } while (badFirst(u))
        System.arraycopy(tag, 0, u, 56, 4)
        u[60] = plain[60]; u[61] = plain[61]
        val uRev = u.copyOfRange(8, 56).reversedArray()
        val sEnc = ctr(u.copyOfRange(8, 40), u.copyOfRange(40, 56))
        val sDec = ctr(uRev.copyOfRange(0, 32), uRev.copyOfRange(32, 48))
        val encInit = sEnc.update(u) ?: return
        val finalInit = u.copyOf()
        System.arraycopy(encInit, 56, finalInit, 56, 8)

        val closed = AtomicBoolean(false)
        var ws: WebSocket? = null
        fun closeAll() {
            if (closed.compareAndSet(false, true)) {
                try { ws?.close(1000, null) } catch (_: Exception) {}
                try { sock.close() } catch (_: Exception) {}
            }
        }

        val established = AtomicBoolean(false)
        val cands = candidatesFor(dcAbs, media)
        val ordered = cands.filter { !isDead(it.label) } + cands.filter { isDead(it.label) }

        for (cand in ordered) {
            if (closed.get()) return
            val opened = CountDownLatch(1)
            val failed = AtomicBoolean(false)
            val req = Request.Builder().url(cand.url)
                .header("Sec-WebSocket-Protocol", "binary")
                .header("Origin", "https://web.telegram.org")
                .header("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/128.0.0.0 Mobile Safari/537.36")
                .build()
            val w = cand.client.newWebSocket(req, object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) { opened.countDown() }
                override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                    try {
                        val raw = bytes.toByteArray()
                        if (raw.isEmpty()) return
                        val p = sDec.update(raw) ?: return
                        val e = cEnc.update(p) ?: return
                        synchronized(out) { out.write(e); out.flush() }
                        down.addAndGet(e.size.toLong())
                    } catch (_: Exception) { if (established.get()) closeAll() }
                }
                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { if (established.get()) closeAll() }
                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    failed.set(true)
                    opened.countDown()
                    if (established.get()) closeAll()
                }
            })
            val signaled = opened.await(4000, TimeUnit.MILLISECONDS)
            if (signaled && !failed.get() && !closed.get()) {
                ws = w
                established.set(true)
                deadUntil.remove(cand.label)
                break
            }
            try { w.cancel() } catch (_: Exception) {}
            markDead(cand.label)
        }

        val activeWs = ws
        if (activeWs != null) {
            activeWs.send(finalInit.toByteString())
            sock.soTimeout = 0
            val buf = ByteArray(16384)
            try {
                while (!closed.get()) {
                    val n = inp.read(buf)
                    if (n < 0) break
                    val dec = cDec.update(buf, 0, n) ?: continue
                    val enc = sEnc.update(dec) ?: continue
                    up.addAndGet(n.toLong())
                    if (!activeWs.send(enc.toByteString())) break
                }
            } catch (_: Exception) {
            } finally { closeAll() }
            return
        }

        // Последний резерв: прямой MTProto TCP:443 (через ByeDPI SOCKS5, если включён, либо напрямую)
        val ip = ipForDc(dcAbs)
        if (ip == null) { log("tg: DC$dcAbs недоступен"); return }
        var upSock: Socket? = null
        try {
            val s = if (Engine.state.value == St.ON) {
                Socket(Proxy(Proxy.Type.SOCKS, InetSocketAddress("127.0.0.1", Engine.activePort)))
            } else Socket()
            upSock = s
            s.tcpNoDelay = true
            s.connect(InetSocketAddress(ip, 443), 4000)
            val uOut = s.getOutputStream()
            val uIn = s.getInputStream()
            uOut.write(finalInit); uOut.flush()
            sock.soTimeout = 0
            val reader = Thread {
                val rb = ByteArray(16384)
                try {
                    while (!closed.get()) {
                        val n = uIn.read(rb)
                        if (n < 0) break
                        val p = sDec.update(rb, 0, n) ?: continue
                        val e = cEnc.update(p) ?: continue
                        synchronized(out) { out.write(e); out.flush() }
                        down.addAndGet(e.size.toLong())
                    }
                } catch (_: Exception) {
                } finally { try { sock.close() } catch (_: Exception) {} }
            }.apply { isDaemon = true; start() }
            val wb = ByteArray(16384)
            while (!closed.get()) {
                val n = inp.read(wb)
                if (n < 0) break
                val d = cDec.update(wb, 0, n) ?: continue
                val e = sEnc.update(d) ?: continue
                uOut.write(e); uOut.flush()
                up.addAndGet(n.toLong())
            }
            reader.interrupt()
        } catch (e: Exception) {
            log("tg: DC$dcAbs недоступен (${e.message})")
        } finally {
            try { upSock?.close() } catch (_: Exception) {}
            try { sock.close() } catch (_: Exception) {}
        }
    }

    fun testDc(dc: Int): DcTestRes {
        val t0 = System.currentTimeMillis()
        for (cand in candidatesFor(dc, false)) {
            val opened = CountDownLatch(1)
            val failed = AtomicBoolean(false)
            val req = Request.Builder().url(cand.url)
                .header("Sec-WebSocket-Protocol", "binary")
                .header("Origin", "https://web.telegram.org")
                .header("User-Agent", "Mozilla/5.0 (Linux; Android 14)")
                .build()
            val w = cand.client.newWebSocket(req, object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) { opened.countDown() }
                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { failed.set(true); opened.countDown() }
            })
            val ok = opened.await(3500, TimeUnit.MILLISECONDS) && !failed.get()
            try { w.close(1000, null) } catch (_: Exception) {}
            if (ok) return DcTestRes(dc, true, cand.label.substringBefore(":"), System.currentTimeMillis() - t0)
        }
        return DcTestRes(dc, false, "-", System.currentTimeMillis() - t0)
    }
}
