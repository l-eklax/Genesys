package app.genesys

data class Profile(val key: String, val name: String, val desc: String, val args: List<String>)

// Профили для движка ByeDPI (ciadpi v0.17+). Ключи (key) сохранены для обратной совместимости.
// Убраны неработающие на Android без root флаги (например --md5sig), добавлены связки с --auto=torst.
object Profiles {
    val all: List<Profile> = listOf(
        Profile("auto-smart", "SMART AUTO", "Умный каскад: TLS + разрез → disoob → фейк", listOf(
            "--tlsrec", "1+s", "--split", "1+s",
            "--auto=torst", "--disoob", "1+s", "--tlsrec", "1+s",
            "--auto=torst", "--fake", "-1", "--ttl", "8", "--disorder", "1+s"
        )),
        Profile("auto-mobile", "MOBILE AUTO", "Оптимизирован под мобильных операторов (OOB + disorder)", listOf(
            "--oob", "1+s", "--tlsrec", "1+s",
            "--auto=torst", "--disorder", "3+s", "--tlsrec", "1+s",
            "--auto=torst", "--disoob", "1+s"
        )),
        Profile("split-sni", "Основной", "TLS-запись + разрез на SNI + авто-OOB", listOf(
            "--tlsrec", "1+s", "--split", "1+s", "--auto=torst", "--oob", "1+s"
        )),
        Profile("split-2", "ALT", "OOB на SNI + TLS-запись", listOf("--oob", "1+s", "--tlsrec", "1+s")),
        Profile("disorder-sni", "ALT 2", "Перестановка пакетов на SNI + авто-OOB", listOf(
            "--disorder", "1+s", "--auto=torst", "--oob", "1+s"
        )),
        Profile("tlsrec-split", "ALT 3", "TLS-запись + разрез по SNI", listOf("--tlsrec", "1+s", "--split", "1+s")),
        Profile("tlsrec-disorder", "ALT 4", "TLS-запись (3+s) + перестановка", listOf("--tlsrec", "3+s", "--disorder", "1+s")),
        Profile("oob-sni", "ALT 5", "Внеполосные данные (OOB) + HTTP mod", listOf("--oob", "1+s", "--mod-http=h,d")),
        Profile("disoob-sni", "ALT 6", "Перестановка + OOB + TLS-запись", listOf("--disoob", "1+s", "--tlsrec", "1+s")),
        Profile("split-oob-combo", "ALT 7", "Разрез + OOB + TLS-запись", listOf("--split", "1+s", "--oob", "3+s", "--tlsrec", "1+s")),
        Profile("oob-split-2", "ALT 8", "Разрез (2) + OOB + HTTP mod", listOf("--split", "2", "--oob", "1+s", "--mod-http=h,d")),
        Profile("tlsrec-multi", "ALT 9", "TLS-запись + перестановка + OOB", listOf("--tlsrec", "1+s", "--disorder", "3+s", "--oob", "1+s")),
        Profile("fake-ttl", "SIMPLE FAKE", "Фейк-пакет (TTL 8) + TLS-запись", listOf("--fake", "-1", "--ttl", "8", "--tlsrec", "1+s")),
        Profile("fake-md5", "SIMPLE FAKE ALT", "Фейк-пакет (TTL 6) + перестановка", listOf("--fake", "-1", "--ttl", "6", "--disorder", "1+s")),
        Profile("split-fake", "FAKE TLS", "Фейк SNI (google.com) + разрез", listOf(
            "--fake", "-1", "--ttl", "8", "--fake-sni", "www.google.com", "--split", "1+s"
        )),
        Profile("disorder-fake", "FAKE TLS ALT", "Фейк SNI (orig+rand) + перестановка", listOf(
            "--fake", "-1", "--ttl", "8", "--fake-tls-mod=orig,rand", "--fake-sni", "www.google.com", "--disorder", "1+s"
        )),
        Profile("fake-sni-split", "FAKE TLS ALT 2", "Фейк SNI + TLS-запись + OOB", listOf(
            "--fake", "-1", "--ttl", "8", "--fake-sni", "www.google.com", "--tlsrec", "1+s", "--oob", "1+s"
        )),
        Profile("fake-udp", "FAKE + QUIC", "Фейк TLS + UDP fake (для режима без блокировки QUIC)", listOf(
            "--fake", "-1", "--ttl", "8", "--tlsrec", "1+s", "--udp-fake", "2"
        ))
    )
    const val CUSTOM = "custom"

    fun byKey(k: String): Profile? = all.firstOrNull { it.key == k }
    fun nameOf(k: String): String = if (k == CUSTOM) T("Свои аргументы") else (byKey(k)?.name ?: k)
    fun descOf(k: String): String = if (k == CUSTOM) T("Аргументы из настроек") else (byKey(k)?.desc ?: "")

    fun scanOrder(currentKey: String): List<Profile> {
        val prio = listOf(
            currentKey, "auto-smart", "auto-mobile", "disoob-sni", "split-sni",
            "split-2", "disorder-sni", "tlsrec-disorder", "split-oob-combo",
            "oob-sni", "tlsrec-split", "disorder-fake", "fake-sni-split"
        )
        val out = ArrayList<Profile>()
        val seen = HashSet<String>()
        for (k in prio) {
            val p = byKey(k)
            if (p != null && seen.add(p.key)) out.add(p)
        }
        for (p in all) if (seen.add(p.key)) out.add(p)
        return out
    }
}
