package app.genesys

import android.content.Context
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.text.SimpleDateFormat
import java.util.Collections
import java.util.Date
import java.util.Locale
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

data class ProbeRes(val url: String, val ok: Boolean, val ms: Long)

object AutoTune {
    val running = MutableStateFlow(false)
    val progress = MutableStateFlow("")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var job: Job? = null

    fun targets(): List<String> =
        Cfg.targets.lines().map { it.trim() }.filter { it.startsWith("http") }.ifEmpty { DEFAULT_TARGETS.lines() }

    private fun readExact(inp: InputStream, buf: ByteArray, len: Int): Boolean {
        var off = 0
        while (off < len) {
            val n = inp.read(buf, off, len - off)
            if (n <= 0) return false
            off += n
        }
        return true
    }

    // Честная проба напрямую через SOCKS5 ATYP=DOMAINNAME (0x03):
    // 1) домен резолвит сам ByeDPI (без утечки в отравленный системный DNS)
    // 2) TLS-хендшейк с SNI + HTTP HEAD + защита от редиректов-заглушек провайдера
    private fun probeSingleUrl(socksPort: Int, urlStr: String, timeoutMs: Int = 2600): ProbeRes {
        val t0 = System.currentTimeMillis()
        var rawSock: Socket? = null
        var sslSock: SSLSocket? = null
        return try {
            val uri = URI(urlStr)
            val host = uri.host ?: return ProbeRes(urlStr, false, 0)
            val https = uri.scheme.equals("https", ignoreCase = true)
            val dstPort = if (uri.port > 0) uri.port else if (https) 443 else 80
            val path = (uri.rawPath?.takeIf { it.isNotEmpty() } ?: "/") + (uri.rawQuery?.let { "?$it" } ?: "")

            val sock = Socket()
            rawSock = sock
            sock.tcpNoDelay = true
            sock.connect(InetSocketAddress("127.0.0.1", socksPort), 1200)
            sock.soTimeout = timeoutMs

            val inp = sock.getInputStream()
            val out = sock.getOutputStream()

            // SOCKS5 greeting (no-auth)
            out.write(byteArrayOf(0x05, 0x01, 0x00))
            out.flush()
            val greet = ByteArray(2)
            if (!readExact(inp, greet, 2) || greet[0] != 0x05.toByte() || greet[1] != 0x00.toByte()) {
                return ProbeRes(urlStr, false, System.currentTimeMillis() - t0)
            }

            // SOCKS5 CONNECT with DOMAINNAME (0x03)
            val hb = host.toByteArray(Charsets.US_ASCII)
            val req = ByteArray(7 + hb.size)
            req[0] = 0x05; req[1] = 0x01; req[2] = 0x00; req[3] = 0x03
            req[4] = hb.size.toByte()
            System.arraycopy(hb, 0, req, 5, hb.size)
            req[5 + hb.size] = ((dstPort shr 8) and 0xFF).toByte()
            req[6 + hb.size] = (dstPort and 0xFF).toByte()
            out.write(req)
            out.flush()

            val rep = ByteArray(4)
            if (!readExact(inp, rep, 4) || rep[0] != 0x05.toByte() || rep[1] != 0x00.toByte()) {
                return ProbeRes(urlStr, false, System.currentTimeMillis() - t0)
            }
            val skipLen = when (rep[3].toInt() and 0xFF) {
                1 -> 6
                4 -> 18
                3 -> {
                    val lb = inp.read()
                    if (lb < 0) return ProbeRes(urlStr, false, System.currentTimeMillis() - t0)
                    lb + 2
                }
                else -> return ProbeRes(urlStr, false, System.currentTimeMillis() - t0)
            }
            if (!readExact(inp, ByteArray(skipLen), skipLen)) {
                return ProbeRes(urlStr, false, System.currentTimeMillis() - t0)
            }

            val activeOut: java.io.OutputStream
            val activeIn: InputStream
            if (https) {
                val sf = SSLSocketFactory.getDefault() as SSLSocketFactory
                val ssl = sf.createSocket(sock, host, dstPort, true) as SSLSocket
                sslSock = ssl
                ssl.soTimeout = timeoutMs
                val params = ssl.sslParameters
                params.serverNames = listOf(SNIHostName(host))
                ssl.sslParameters = params
                ssl.startHandshake()
                activeOut = ssl.outputStream
                activeIn = ssl.inputStream
            } else {
                activeOut = out
                activeIn = inp
            }

            val httpReq = "HEAD $path HTTP/1.1\r\nHost: $host\r\nUser-Agent: Mozilla/5.0 (Linux; Android 14)\r\nConnection: close\r\n\r\n"
            activeOut.write(httpReq.toByteArray(Charsets.US_ASCII))
            activeOut.flush()

            val rbuf = ByteArray(2048)
            val n = activeIn.read(rbuf)
            if (n <= 0) return ProbeRes(urlStr, false, System.currentTimeMillis() - t0)
            val head = String(rbuf, 0, n, Charsets.ISO_8859_1)
            val firstLine = head.lineSequence().firstOrNull() ?: ""
            val code = Regex("^HTTP/\\d\\.\\d\\s+(\\d{3})").find(firstLine)?.groupValues?.get(1)?.toIntOrNull() ?: 0
            if (code !in 100..499) return ProbeRes(urlStr, false, System.currentTimeMillis() - t0)

            // Защита от редиректа на страницу-заглушку провайдера
            if (code in 300..399) {
                val locLine = head.lineSequence().firstOrNull { it.startsWith("Location:", ignoreCase = true) }
                val locVal = locLine?.substringAfter(":")?.trim()
                if (locVal != null && (locVal.startsWith("http://") || locVal.startsWith("https://"))) {
                    val lh = try { URI(locVal).host?.lowercase(Locale.US) ?: "" } catch (_: Exception) { "" }
                    val oParts = host.lowercase(Locale.US).split(".")
                    val oBase = if (oParts.size >= 2) oParts.takeLast(2).joinToString(".") else host.lowercase(Locale.US)
                    if (lh.isNotEmpty() && !lh.endsWith(oBase) && !lh.contains("google.") && !lh.contains("youtube.") && !lh.contains("discord") && !lh.contains("telegram")) {
                        return ProbeRes(urlStr, false, System.currentTimeMillis() - t0)
                    }
                }
            }
            ProbeRes(urlStr, true, System.currentTimeMillis() - t0)
        } catch (_: Exception) {
            ProbeRes(urlStr, false, System.currentTimeMillis() - t0)
        } finally {
            try { sslSock?.close() } catch (_: Exception) {}
            try { rawSock?.close() } catch (_: Exception) {}
        }
    }

    suspend fun probe(port: Int, urls: List<String>): List<ProbeRes> = withContext(Dispatchers.IO) {
        coroutineScope {
            urls.map { u -> async(Dispatchers.IO) { probeSingleUrl(port, u) } }.awaitAll()
        }
    }

    suspend fun probeCurrent(ctx: Context): List<ProbeRes> {
        if (Engine.state.value == St.ON && Engine.portOpen(Engine.activePort)) {
            return probe(Engine.activePort, targets())
        }
        val port = Engine.pickFreePort(10821, 15)
        val d = DpiProcess(ctx, port, silentLog = true)
        try {
            if (!d.start(Engine.buildDpiArgs(ctx, Engine.currentArgs()))) return emptyList()
            waitPort(port)
            if (!d.alive()) return emptyList()
            return probe(port, targets())
        } finally { d.stop() }
    }

    private suspend fun waitPort(port: Int) {
        for (i in 0 until 20) { if (Engine.portOpen(port)) return; delay(60) }
    }

    fun start(ctx: Context) {
        if (running.value) return
        val app = ctx.applicationContext
        job = scope.launch { try { run(app) } finally { running.value = false } }
    }

    fun stop() { job?.cancel() }

    // Быстрый параллельный автоподбор v2: 4 независимых экземпляра ByeDPI на портах 10821..10824
    private suspend fun run(ctx: Context) {
        running.value = true
        val urls = targets()
        val list = Profiles.scanOrder(Cfg.profile)
        val results = Collections.synchronizedList(ArrayList<Triple<Profile, Int, Long>>())
        Engine.log("автоподбор v2 запущен (${list.size} профилей × 4 потока, ${urls.size} адресов)")

        val ports = ConcurrentLinkedQueue<Int>()
        var nextPort = 10821
        repeat(4) {
            val p = Engine.pickFreePort(nextPort, 10)
            ports.add(p)
            nextPort = p + 1
        }
        val sem = Semaphore(4)
        val foundPerfect = AtomicBoolean(false)
        val checked = AtomicInteger(0)

        try {
            coroutineScope {
                list.map { prof ->
                    async(Dispatchers.IO) {
                        sem.withPermit {
                            if (foundPerfect.get()) return@withPermit
                            val port = ports.poll() ?: return@withPermit
                            val d = DpiProcess(ctx, port, silentLog = true)
                            try {
                                val args = Engine.buildDpiArgs(ctx, prof.args)
                                if (!d.start(args)) return@withPermit
                                waitPort(port)
                                if (!d.alive() || foundPerfect.get()) return@withPermit
                                val t0 = System.currentTimeMillis()
                                val r = probe(port, urls)
                                val ok = r.count { it.ok }
                                val ms = System.currentTimeMillis() - t0
                                results.add(Triple(prof, ok, ms))
                                val n = checked.incrementAndGet()
                                progress.value = "$n/${list.size}: ${prof.name} ($ok/${urls.size})"
                                if (ok == urls.size) {
                                    foundPerfect.set(true)
                                }
                            } finally {
                                d.stop()
                                ports.add(port)
                            }
                        }
                    }
                }.awaitAll()
            }
        } catch (e: CancellationException) {
            progress.value = T("Подбор остановлен")
            Engine.log("автоподбор остановлен")
            running.value = false
            throw e
        }

        val rank = results.sortedWith(compareByDescending<Triple<Profile, Int, Long>> { it.second }.thenBy { it.third })
        Cfg.scanDate = SimpleDateFormat("dd.MM.yyyy HH:mm", Locale.getDefault()).format(Date())
        Cfg.scanLast = rank.take(8).joinToString("\n") { "${it.first.name}|${it.second}|${urls.size}|${it.third}" }
        val best = rank.firstOrNull()
        if (best != null && best.second > 0) {
            Cfg.profile = best.first.key
            progress.value = "${best.first.name}: ${best.second}/${urls.size} (${best.third} ms)"
            Engine.log("автоподбор: выбран ${best.first.name} (${best.second}/${urls.size}, ${best.third} ms)")
            notifyEvent(ctx, "${best.first.name}: ${best.second}/${urls.size}")
            GenesysVpnService.instance?.restartDpi()
        } else {
            progress.value = T("Ни один профиль не помог. Проверьте сеть и режим VPN")
            Engine.log("автоподбор: рабочий профиль не найден")
            notifyEvent(ctx, T("Ни один профиль не помог. Проверьте сеть и режим VPN"))
        }
        Cfg.save()
        running.value = false
    }
}
