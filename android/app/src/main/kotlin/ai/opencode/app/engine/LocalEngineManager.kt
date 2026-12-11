package ai.opencode.app.engine

import ai.opencode.core.log.AppLog
import ai.opencode.server.OpenCodeServer
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.os.Build
import android.os.Environment
import android.system.Os
import android.system.OsConstants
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
 * Owns lifecycle, health checking, and automatic linking of the bundled OpenCode CLI
 * engine inside this single Android app process. The engine binary, its glibc loader
 * and libraries ship as native libraries (`jniLibs/arm64-v8a`) so they land in
 * `nativeLibraryDir`, where Android allows exec; only data files (certificates,
 * the library manifest) are copied to `filesDir`. Versioned SONAMEs the loader
 * searches for (`libc.so.6`, …) are symlinks in `filesDir/engine/lib` pointing at
 * the native library files.
 */
internal object LocalEngineManager {
    const val ENGINE_PORT = 41298
    const val ENGINE_USERNAME = "opencode"
    const val ENGINE_PASSWORD = "opencode-local-key"
    const val ENGINE_URL = "http://127.0.0.1:$ENGINE_PORT"
    private const val ENGINE_ASSET_DIR = "engine"
    private const val ENGINE_MANIFEST = "engine-libs.txt"
    private const val OUTPUT_TAIL_LINES = 40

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

    private val outputTail = ArrayDeque<String>()
    @Volatile private var lastFailure: Failure? = null

    private data class Failure(val route: String, val exitCode: Int?, val detail: String)

    private data class EngineManifest(val version: String, val libraries: List<Pair<String, String>>)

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
                    recordFailure("startup", null, error.message ?: error.javaClass.simpleName)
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

    /**
     * Lines for the connection error report when the bundled engine failed to start:
     * how it was launched, how it died, the device shape, and its last output.
     * Empty when the engine has not failed.
     */
    fun failureDiagnostics(): List<String> {
        val failure = lastFailure ?: return emptyList()
        val lines = mutableListOf(
            "Engine launch: ${failure.route}",
            "Engine exit code: ${failure.exitCode?.toString() ?: "none"}",
            "Engine detail: ${failure.detail}",
            "Device: ${Build.MODEL}",
            "Android: ${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT})",
            "Page size: ${runCatching { Os.sysconf(OsConstants._SC_PAGESIZE) }.getOrElse { -1 }}",
        )
        val tail = synchronized(outputTail) { outputTail.toList() }
        if (tail.isNotEmpty()) {
            lines += "Engine output (last ${tail.size} lines):"
            lines += tail
        }
        return lines
    }

    private fun ensureEngineProcessRunning(context: Context): Boolean {
        val filesDir = context.filesDir
        val manifest = readManifest(context)
        val nativeDir = File(context.applicationInfo.nativeLibraryDir)
        val engineDir = File(filesDir, "engine")

        prepareEngineData(context, manifest, nativeDir, engineDir)

        val appDns = File(filesDir, "dns.conf")
        runCatching {
            FileOutputStream(appDns).use { fos ->
                fos.write("nameserver 8.8.8.8\nnameserver 1.1.1.1\n".toByteArray(StandardCharsets.UTF_8))
            }
        }

        sanitizeLegacyDatabases(filesDir)

        val workDir = resolveDefaultWorkspace(filesDir)
        if (isEngineHealthy()) {
            AppLog.app.notice { "Bundled OpenCode CLI engine already listening on $ENGINE_URL" }
            lastFailure = null
            seedDefaultProjectIfEmpty(workDir)
            return true
        }

        // Native library route first; one re-extract-and-retry when the process
        // dies during startup; the filesDir copy is the last resort for devices
        // where the native route cannot exec at all.
        if (startEngine(context, manifest, nativeDir, engineDir, workDir, appDns, Route.Native)) return true
        if (lastFailure?.exitCode != null) {
            AppLog.app.notice { "Retrying bundled OpenCode CLI engine after re-extracting its data files" }
            prepareEngineData(context, manifest, nativeDir, engineDir, force = true)
            if (startEngine(context, manifest, nativeDir, engineDir, workDir, appDns, Route.Native)) return true
        }
        AppLog.app.notice { "Falling back to the filesDir engine copy" }
        return startEngine(context, manifest, nativeDir, engineDir, workDir, appDns, Route.FilesDir)
    }

    private enum class Route(val label: String) {
        Native("native libraries"),
        FilesDir("app files"),
    }

    private fun startEngine(
        context: Context,
        manifest: EngineManifest,
        nativeDir: File,
        engineDir: File,
        workDir: File,
        appDns: File,
        route: Route,
    ): Boolean {
        val filesDir = context.filesDir
        val certFile = File(engineDir, "ca-certificates.crt")
        val tmpDir = File(context.cacheDir, "tmp").apply { mkdirs() }
        val localShare = File(filesDir, ".local/share").apply { mkdirs() }
        val configDir = File(filesDir, ".config").apply { mkdirs() }
        val stateDir = File(filesDir, ".local/state").apply { mkdirs() }
        val cacheDir = File(context.cacheDir, "cache").apply { mkdirs() }

        val loader: File
        val sigsysTrap: File
        val libraryPath: String
        val opencodeBin: File
        val pathDirs: List<File>
        when (route) {
            Route.Native -> {
                loader = File(nativeDir, "libld-linux-aarch64.so")
                sigsysTrap = File(nativeDir, "libsigsys_trap.so")
                libraryPath = "${File(engineDir, "lib").absolutePath}:${nativeDir.absolutePath}"
                opencodeBin = File(nativeDir, "libopencode.so")
                pathDirs = listOf(File(engineDir, "bin"), nativeDir, engineDir)
            }
            Route.FilesDir -> {
                val binDir = prepareFilesDirPayload(manifest, nativeDir, engineDir)
                loader = File(binDir, "ld-linux-aarch64.so.1")
                sigsysTrap = File(binDir, "libsigsys_trap.so")
                libraryPath = binDir.absolutePath
                opencodeBin = File(binDir, "opencode")
                pathDirs = listOf(binDir, File(engineDir, "bin"), engineDir)
            }
        }

        val cmd = buildList {
            add(loader.absolutePath)
            if (sigsysTrap.exists()) {
                add("--preload")
                add(sigsysTrap.absolutePath)
            }
            add("--library-path")
            add(libraryPath)
            add(opencodeBin.absolutePath)
            add("serve")
            add("--hostname")
            add("127.0.0.1")
            add("--port")
            add(ENGINE_PORT.toString())
        }

        // Patched glibc reads `./dns.conf` relative to process CWD (`filesDir`), while sessions default to `workDir`.
        AppLog.app.notice { "Spawning bundled OpenCode CLI engine on $ENGINE_URL via ${route.label} (cwd=${filesDir.absolutePath}, workspace=${workDir.absolutePath})" }
        val pb = ProcessBuilder(cmd).directory(filesDir)
        val env = pb.environment()
        // Keep libsigsys_trap.so scoped to `opencode` via `--preload` on ld-linux; exporting LD_PRELOAD
        // would break Bionic child processes (`/bin/sh`, `/system/bin/sh`) trying to resolve glibc `libc.so.6`.
        env.remove("LD_PRELOAD")
        env["HOME"] = filesDir.absolutePath
        env["PATH"] = (pathDirs.map { it.absolutePath } + listOf("/system/bin", "/system/xbin")).joinToString(":")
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

        val proc = try {
            pb.start()
        } catch (error: Exception) {
            AppLog.app.error { "Couldn't start the bundled OpenCode CLI engine via ${route.label}: ${error.message}" }
            recordFailure(route.label, null, error.message ?: error.javaClass.simpleName)
            return false
        }
        engineProcess = proc
        drainStreamAsync(proc.inputStream, "opencode-out")
        drainStreamAsync(proc.errorStream, "opencode-err")

        for (i in 0 until 120) {
            if (isEngineHealthy()) {
                AppLog.app.notice { "Bundled OpenCode CLI engine ready on $ENGINE_URL" }
                lastFailure = null
                seedDefaultProjectIfEmpty(workDir)
                return true
            }
            try {
                val exit = proc.exitValue()
                AppLog.app.error { "Bundled OpenCode CLI engine exited prematurely with code=$exit via ${route.label}" }
                recordFailure(route.label, exit, "process exited during startup")
                return false
            } catch (_: IllegalThreadStateException) {
                // Still booting.
            }
            Thread.sleep(250)
        }
        AppLog.app.error { "Timed out waiting for bundled OpenCode CLI engine on $ENGINE_URL via ${route.label}" }
        recordFailure(route.label, null, "timed out waiting for the engine to listen")
        runCatching { proc.destroy() }
        return false
    }

    /** Copies the data assets to `filesDir/engine` and rebuilds the SONAME symlinks when the engine version changes. */
    private fun prepareEngineData(
        context: Context,
        manifest: EngineManifest,
        nativeDir: File,
        engineDir: File,
        force: Boolean = false,
    ) {
        val markerName = ".version_engine_${manifest.version}"
        val marker = File(engineDir, markerName)
        val certFile = File(engineDir, "ca-certificates.crt")
        val libDir = File(engineDir, "lib")
        val linksReady = manifest.libraries.all { (soname, _) -> File(libDir, soname).exists() }
        if (!force && marker.exists() && certFile.exists() && linksReady) return

        AppLog.app.notice { "Preparing bundled OpenCode CLI engine ${manifest.version} data files..." }
        unpackAssetTree(context.assets, ENGINE_ASSET_DIR, engineDir, overwrite = true)

        libDir.mkdirs()
        libDir.listFiles()?.forEach { runCatching { it.delete() } }
        for ((soname, libFile) in manifest.libraries) {
            val target = File(nativeDir, libFile)
            if (!target.exists()) continue
            runCatching { Os.symlink(target.absolutePath, File(libDir, soname).absolutePath) }
        }
        val binDir = File(engineDir, "bin").apply { mkdirs() }
        val rgLink = File(binDir, "rg")
        runCatching { rgLink.delete() }
        runCatching { Os.symlink(File(nativeDir, "librg.so").absolutePath, rgLink.absolutePath) }

        engineDir.listFiles()
            ?.filter { it.name.startsWith(".version_engine_") && it.name != markerName }
            ?.forEach { runCatching { it.delete() } }
        runCatching { marker.createNewFile() }
    }

    /** Last-resort copy of the executable payload into `filesDir`, under the names the loader searches for. */
    private fun prepareFilesDirPayload(manifest: EngineManifest, nativeDir: File, engineDir: File): File {
        val binDir = File(engineDir, "bin-files").apply { mkdirs() }
        fun copy(source: File, dest: File) {
            if (!source.exists()) return
            source.inputStream().use { input ->
                FileOutputStream(dest).use { output -> input.copyTo(output) }
            }
            dest.setExecutable(true, false)
            dest.setReadable(true, false)
        }
        copy(File(nativeDir, "libld-linux-aarch64.so"), File(binDir, "ld-linux-aarch64.so.1"))
        copy(File(nativeDir, "libopencode.so"), File(binDir, "opencode"))
        copy(File(nativeDir, "librg.so"), File(binDir, "rg"))
        for ((soname, libFile) in manifest.libraries) {
            copy(File(nativeDir, libFile), File(binDir, soname))
        }
        return binDir
    }

    private fun readManifest(context: Context): EngineManifest {
        val lines = runCatching {
            context.assets.open("$ENGINE_ASSET_DIR/$ENGINE_MANIFEST").bufferedReader().readLines()
        }.getOrElse { emptyList() }
        var version = "unknown"
        val libraries = mutableListOf<Pair<String, String>>()
        for (line in lines) {
            val parts = line.trim().split(Regex("\\s+"))
            if (parts.size < 2) continue
            if (parts[0] == "version") version = parts[1] else libraries += parts[0] to parts[1]
        }
        return EngineManifest(version, libraries)
    }

    private fun recordFailure(route: String, exitCode: Int?, detail: String) {
        lastFailure = Failure(route, exitCode, detail)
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
                        lines.forEach { line ->
                            synchronized(outputTail) {
                                outputTail.addLast(line)
                                while (outputTail.size > OUTPUT_TAIL_LINES) outputTail.removeFirst()
                            }
                            AppLog.app.info { "[$label] $line" }
                        }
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
}
