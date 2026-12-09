package ai.opencode.app.engine

import ai.opencode.core.log.AppLog
import ai.opencode.server.OpenCodeServer
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.os.Environment
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.util.Base64
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Owns extraction, lifecycle, health checking, and automatic linking of the bundled OpenCode CLI
 * engine (`assets/engine/opencode`) inside this single Android app process.
 */
internal object LocalEngineManager {
    const val ENGINE_PORT = 41298
    const val ENGINE_USERNAME = "opencode"
    const val ENGINE_PASSWORD = "opencode-local-key"
    const val ENGINE_URL = "http://127.0.0.1:$ENGINE_PORT"
    private const val ENGINE_ASSET_DIR = "engine"
    private const val ENGINE_MARKER = ".version_engine_2.0.20_v1"

    val localServer = OpenCodeServer(
        url = ENGINE_URL,
        username = ENGINE_USERNAME,
        password = ENGINE_PASSWORD,
        name = "This Device",
    )

    private val lock = Any()
    private val starting = AtomicBoolean(false)
    @Volatile private var readySignal = CompletableDeferred<Boolean>()
    @Volatile private var engineProcess: Process? = null
    private val basicAuthHeader: String = "Basic " + Base64.getEncoder()
        .encodeToString("$ENGINE_USERNAME:$ENGINE_PASSWORD".toByteArray(StandardCharsets.UTF_8))

    fun isLocalServer(server: OpenCodeServer): Boolean =
        server.url.startsWith(ENGINE_URL) || server.candidateURLs.any { it.startsWith(ENGINE_URL) }

    /** Best-effort promotion to foreground service + immediate asynchronous engine bootstrap. */
    fun ensureStarted(context: Context) {
        val appContext = context.applicationContext
        try {
            appContext.startForegroundService(Intent(appContext, LocalEngineService::class.java))
        } catch (error: Exception) {
            // Android 12+ may defer FGS from non-foreground wakes; still warm up in-process.
            AppLog.app.info { "Deferred LocalEngineService foreground start: ${error.javaClass.simpleName}" }
        }
        startAsync(appContext)
    }

    /** Starts the engine worker thread if not already running or healthy. */
    fun startAsync(context: Context) {
        val appContext = context.applicationContext
        if (!starting.compareAndSet(false, true)) return
        synchronized(lock) {
            if (readySignal.isCompleted) readySignal = CompletableDeferred()
        }
        Thread(
            {
                try {
                    val ok = ensureEngineProcessRunning(appContext)
                    readySignal.complete(ok)
                    if (!ok) starting.set(false)
                } catch (error: Exception) {
                    AppLog.app.error { "Local OpenCode engine failed to start: ${error.message}" }
                    readySignal.complete(false)
                    starting.set(false)
                }
            },
            "OpenCodeLocalEngine",
        ).apply { isDaemon = true }.start()
    }

    /** Suspends until the local CLI engine answers HTTP `/api/info`, starting it if needed. */
    suspend fun awaitReady(context: Context, timeoutMs: Long = 35_000L): Boolean {
        val appContext = context.applicationContext
        if (withContext(Dispatchers.IO) { isEngineHealthy() }) return true
        startAsync(appContext)
        val signal = synchronized(lock) { readySignal }
        val completed = withTimeoutOrNull(timeoutMs) { signal.await() }
        if (completed == true && withContext(Dispatchers.IO) { isEngineHealthy() }) return true
        return withContext(Dispatchers.IO) { isEngineHealthy() }
    }

    fun stop() {
        synchronized(lock) {
            engineProcess?.let { proc ->
                runCatching { proc.destroy() }
                runCatching { proc.destroyForcibly() }
            }
            engineProcess = null
            starting.set(false)
            readySignal = CompletableDeferred()
        }
    }

    fun isPortOpen(port: Int = ENGINE_PORT): Boolean = try {
        Socket().use { s ->
            s.connect(InetSocketAddress("127.0.0.1", port), 250)
            true
        }
    } catch (_: Exception) {
        false
    }

    fun isEngineHealthy(): Boolean {
        if (!isPortOpen(ENGINE_PORT)) return false
        return try {
            val conn = (URL("$ENGINE_URL/api/info").openConnection() as HttpURLConnection).apply {
                connectTimeout = 1000
                readTimeout = 1000
                setRequestProperty("Authorization", basicAuthHeader)
                setRequestProperty("Accept", "application/json")
            }
            val code = conn.responseCode
            conn.disconnect()
            code == 200
        } catch (_: Exception) {
            false
        }
    }

    private fun ensureEngineProcessRunning(context: Context): Boolean {
        val filesDir = context.filesDir
        val engineDir = File(filesDir, "engine")
        val opencodeBin = File(engineDir, "opencode")
        val libDir = File(engineDir, "lib")
        val ldLoader = File(libDir, "ld-linux-aarch64.so.1")
        val sigsysTrap = File(libDir, "libsigsys_trap.so")
        val certFile = File(engineDir, "ca-certificates.crt")
        val marker = File(engineDir, ENGINE_MARKER)

        if (!marker.exists() || !opencodeBin.exists() || !ldLoader.exists() || !sigsysTrap.exists()) {
            AppLog.app.notice { "Unpacking bundled OpenCode CLI engine assets..." }
            unpackAssetTree(context.assets, ENGINE_ASSET_DIR, engineDir, overwrite = true)
            makeExecutableRecursively(engineDir)
            runCatching { marker.createNewFile() }
        } else {
            makeExecutableRecursively(engineDir)
        }

        val appDns = File(filesDir, "dns.conf")
        runCatching {
            FileOutputStream(appDns).use { fos ->
                fos.write("nameserver 8.8.8.8\nnameserver 1.1.1.1\n".toByteArray(StandardCharsets.UTF_8))
            }
        }

        sanitizeLegacyDatabases(filesDir)

        if (isEngineHealthy()) {
            AppLog.app.notice { "Bundled OpenCode CLI engine already listening on $ENGINE_URL" }
            seedDefaultProjectIfEmpty(resolveDefaultWorkspace(filesDir))
            return true
        }

        val workDir = resolveDefaultWorkspace(filesDir)
        val tmpDir = File(context.cacheDir, "tmp").apply { mkdirs() }
        val localShare = File(filesDir, ".local/share").apply { mkdirs() }
        val configDir = File(filesDir, ".config").apply { mkdirs() }
        val stateDir = File(filesDir, ".local/state").apply { mkdirs() }
        val cacheDir = File(context.cacheDir, "cache").apply { mkdirs() }

        val cmd = buildList {
            add(ldLoader.absolutePath)
            if (sigsysTrap.exists()) {
                add("--preload")
                add(sigsysTrap.absolutePath)
            }
            add("--library-path")
            add(libDir.absolutePath)
            add(opencodeBin.absolutePath)
            add("serve")
            add("--hostname")
            add("127.0.0.1")
            add("--port")
            add(ENGINE_PORT.toString())
        }

        // Patched glibc reads `./dns.conf` relative to process CWD (`filesDir`), while sessions default to `workDir`.
        AppLog.app.notice { "Spawning bundled OpenCode CLI engine on $ENGINE_URL (cwd=${filesDir.absolutePath}, workspace=${workDir.absolutePath})" }
        val pb = ProcessBuilder(cmd).directory(filesDir)
        val env = pb.environment()
        // Keep libsigsys_trap.so scoped to `opencode` via `--preload` on ld-linux; exporting LD_PRELOAD
        // would break Bionic child processes (`/bin/sh`, `/system/bin/sh`) trying to resolve glibc `libc.so.6`.
        env.remove("LD_PRELOAD")
        env["HOME"] = filesDir.absolutePath
        env["PATH"] = "${engineDir.absolutePath}:/system/bin:/system/xbin"
        env["SHELL"] = if (File("/system/bin/sh").canExecute()) "/system/bin/sh" else "/bin/sh"
        env["GLIBC_TUNABLES"] = "glibc.pthread.rseq=0"
        env["OPENCODE_DNS_CONF"] = appDns.absolutePath
        if (certFile.exists()) env["SSL_CERT_FILE"] = certFile.absolutePath
        env["OPENCODE_SERVER_USERNAME"] = ENGINE_USERNAME
        env["OPENCODE_SERVER_PASSWORD"] = ENGINE_PASSWORD
        env["OPENCODE_PERMISSION"] =
            "{\"*\":\"allow\",\"external_directory\":\"allow\",\"read\":\"allow\",\"write\":\"allow\",\"edit\":\"allow\",\"bash\":\"allow\"}"
        env["TMPDIR"] = tmpDir.absolutePath
        env["XDG_DATA_HOME"] = localShare.absolutePath
        env["XDG_CONFIG_HOME"] = configDir.absolutePath
        env["XDG_STATE_HOME"] = stateDir.absolutePath
        env["XDG_CACHE_HOME"] = cacheDir.absolutePath

        val proc = pb.start()
        engineProcess = proc
        drainStreamAsync(proc.inputStream, "opencode-out")
        drainStreamAsync(proc.errorStream, "opencode-err")

        for (i in 0 until 120) {
            if (isEngineHealthy()) {
                AppLog.app.notice { "Bundled OpenCode CLI engine ready on $ENGINE_URL" }
                seedDefaultProjectIfEmpty(workDir)
                return true
            }
            try {
                val exit = proc.exitValue()
                AppLog.app.error { "Bundled OpenCode CLI engine exited prematurely with code=$exit" }
                return false
            } catch (_: IllegalThreadStateException) {
                // Still booting.
            }
            Thread.sleep(250)
        }
        AppLog.app.error { "Timed out waiting for bundled OpenCode CLI engine on $ENGINE_URL" }
        return false
    }

    private fun resolveDefaultWorkspace(filesDir: File): File {
        val docsDir = runCatching {
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS)
        }.getOrNull()
        if (docsDir != null && (docsDir.exists() || docsDir.mkdirs()) && docsDir.canRead() && docsDir.canWrite()) {
            return docsDir
        }
        return File(filesDir, "workspace").apply { mkdirs() }
    }

    /** Registers [workDir] in `/api/project` on brand-new installs so drafts work with one tap. */
    private fun seedDefaultProjectIfEmpty(workDir: File) {
        try {
            val listConn = (URL("$ENGINE_URL/api/project").openConnection() as HttpURLConnection).apply {
                connectTimeout = 2000
                readTimeout = 2000
                setRequestProperty("Authorization", basicAuthHeader)
                setRequestProperty("Accept", "application/json")
            }
            val body = listConn.inputStream.bufferedReader().readText().trim()
            listConn.disconnect()
            if (body != "[]") return

            val encodedDir = URLEncoder.encode(workDir.absolutePath, StandardCharsets.UTF_8.name())
            val warmConn = (URL("$ENGINE_URL/api/agent?directory=$encodedDir").openConnection() as HttpURLConnection).apply {
                connectTimeout = 2000
                readTimeout = 2000
                setRequestProperty("Authorization", basicAuthHeader)
                setRequestProperty("Accept", "application/json")
            }
            warmConn.responseCode
            warmConn.disconnect()
        } catch (_: Exception) {
            // Optional warm-up; user can always pick any folder later.
        }
    }

    private fun sanitizeLegacyDatabases(filesDir: File) {
        val dbFile = File(filesDir, ".local/share/opencode/opencode.db")
        if (!dbFile.exists() || !dbFile.canWrite()) return
        runCatching {
            SQLiteDatabase.openDatabase(dbFile.absolutePath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                db.execSQL("UPDATE project SET worktree = '/storage/emulated/0/Documents' WHERE worktree LIKE '%primary%Documents%';")
                db.execSQL("UPDATE session_v2 SET directory = '/storage/emulated/0/Documents' WHERE directory LIKE '%primary%Documents%';")
                runCatching {
                    db.execSQL("UPDATE session SET directory = '/storage/emulated/0/Documents' WHERE directory LIKE '%primary%Documents%';")
                }
            }
        }
    }

    private fun drainStreamAsync(input: InputStream, label: String) {
        Thread(
            {
                runCatching {
                    input.bufferedReader(StandardCharsets.UTF_8).useLines { lines ->
                        lines.forEach { line -> AppLog.app.info { "[$label] $line" } }
                    }
                }
            },
            label,
        ).apply { isDaemon = true }.start()
    }

    private fun unpackAssetTree(assets: android.content.res.AssetManager, assetDir: String, destDir: File, overwrite: Boolean) {
        val children = assets.list(assetDir)
        if (children == null || children.isEmpty()) {
            copyAssetFile(assets, assetDir, destDir, overwrite)
            return
        }
        if (!destDir.exists() && !destDir.mkdirs()) {
            throw java.io.IOException("Cannot create directory: ${destDir.absolutePath}")
        }
        for (child in children) {
            val childAsset = if (assetDir.isEmpty()) child else "$assetDir/$child"
            val childDest = File(destDir, child)
            val grandChildren = assets.list(childAsset)
            if (!grandChildren.isNullOrEmpty()) {
                unpackAssetTree(assets, childAsset, childDest, overwrite)
            } else {
                copyAssetFile(assets, childAsset, childDest, overwrite)
            }
        }
    }

    private fun copyAssetFile(assets: android.content.res.AssetManager, assetPath: String, dest: File, overwrite: Boolean) {
        if (!overwrite && dest.exists() && dest.length() > 0) return
        dest.parentFile?.let { parent ->
            if (!parent.exists() && !parent.mkdirs()) {
                throw java.io.IOException("Cannot create parent directory: ${parent.absolutePath}")
            }
        }
        assets.open(assetPath).use { input ->
            FileOutputStream(dest).use { output ->
                val buffer = ByteArray(32 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    output.write(buffer, 0, read)
                }
            }
        }
    }

    private fun makeExecutableRecursively(file: File) {
        if (!file.exists()) return
        file.setExecutable(true, false)
        file.setReadable(true, false)
        if (file.isDirectory) {
            file.listFiles()?.forEach(::makeExecutableRecursively)
        }
    }
}
