package hev.htproxy

// JNI-класс hev-socks5-tunnel: имя пакета и класса задано флагами PKGNAME/CLSNAME в Application.mk
object TProxyService {
    init { System.loadLibrary("hev-socks5-tunnel") }

    @JvmStatic external fun TProxyStartService(configPath: String, fd: Int): Boolean
    @JvmStatic external fun TProxyStopService(): Boolean
    @JvmStatic external fun TProxyGetStats(): LongArray
    @JvmStatic external fun TProxyIsRunning(): Boolean
}
