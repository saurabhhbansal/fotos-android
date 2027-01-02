package app.alextran.immich.core

import android.content.Context
import android.content.SharedPreferences
import androidx.annotation.OptIn
import androidx.core.content.edit
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.cronet.CronetDataSource
import app.alextran.immich.BuildConfig
import app.alextran.immich.NativeBuffer
import okhttp3.Cache
import okhttp3.ConnectionPool
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.Dispatcher
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import org.chromium.net.CronetEngine
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.io.IOException
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.attribute.BasicFileAttributes
import java.net.CookieHandler
import java.net.URI
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

const val USER_AGENT = "immich-android/${BuildConfig.VERSION_NAME}"
private const val PREFS_NAME = "immich.ssl"
private const val PREFS_COOKIES = "immich.cookies"
private const val COOKIE_EXPIRY_DAYS = 400L

/** The cookie the in-app server lets a request in by. */
private const val ACCESS_TOKEN_COOKIE = "immich_access_token"

/**
 * The HTTP stack of the app's native side, which only ever talks to the in-app server: an OkHttpClient shared with
 * Dart, a Cronet engine for pictures and video, and the cookies that sign both in.
 */
object HttpClientManager {
  private const val CACHE_SIZE_BYTES = 100L * 1024 * 1024  // 100MiB
  private const val MEDIA_CACHE_SIZE_BYTES = 1024L * 1024 * 1024  // 1GiB
  private const val KEEP_ALIVE_CONNECTIONS = 10
  private const val KEEP_ALIVE_DURATION_MINUTES = 5L
  private const val MAX_REQUESTS_PER_HOST = 64

  private var initialized = false

  private lateinit var client: OkHttpClient
  private lateinit var appContext: Context

  var cronetEngine: CronetEngine? = null
    private set
  private lateinit var cronetStorageDir: File
  val cronetExecutor: ExecutorService = Executors.newFixedThreadPool(4)

  private val cookieJar = PersistentCookieJar()

  fun initialize(context: Context) {
    if (initialized) return
    synchronized(this) {
      if (initialized) return

      appContext = context.applicationContext
      cookieJar.init(appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE))
      System.setProperty("http.agent", USER_AGENT)
      CookieHandler.setDefault(object : CookieHandler() {
        override fun get(uri: URI, requestHeaders: Map<String, List<String>>): Map<String, List<String>> {
          val httpUrl = uri.toString().toHttpUrlOrNull() ?: return emptyMap()
          val cookies = cookieJar.loadForRequest(httpUrl)
          if (cookies.isEmpty()) return emptyMap()
          return mapOf("Cookie" to listOf(cookies.joinToString("; ") { "${it.name}=${it.value}" }))
        }

        override fun put(uri: URI, responseHeaders: Map<String, List<String>>) {}
      })

      val cacheDir = File(File(context.cacheDir, "okhttp"), "api")
      client = build(cacheDir)

      cronetStorageDir = File(context.cacheDir, "cronet").apply { mkdirs() }
      cronetEngine = buildCronetEngine()

      initialized = true
    }
  }

  private var clientGlobalRef: Long = 0L

  fun getClientPointer(): Long {
    if (clientGlobalRef == 0L) {
      clientGlobalRef = NativeBuffer.createGlobalRef(client)
    }
    return clientGlobalRef
  }

  /** Signs this side's requests in at the in-app server. */
  fun setSession(serverUrl: String, token: String) {
    val url = serverUrl.toHttpUrlOrNull() ?: return
    val expiry = System.currentTimeMillis() + COOKIE_EXPIRY_DAYS * 24 * 60 * 60 * 1000
    val cookie = Cookie.Builder().name(ACCESS_TOKEN_COOKIE).value(token).domain(url.host).path("/")
      .expiresAt(expiry).httpOnly().build()
    cookieJar.saveFromResponse(url, listOf(cookie))
  }

  fun clearCookies() {
    cookieJar.clear()
  }

  /** What was kept of the answers belongs to the person who was signed in. */
  fun clearAnswers() {
    CoroutineScope(Dispatchers.IO).launch {
      runCatching { client.cache?.evictAll() }
    }
  }

  fun cookieHeader(url: String): String? {
    val httpUrl = url.toHttpUrlOrNull() ?: return null
    return cookieJar.loadForRequest(httpUrl).takeIf { it.isNotEmpty() }
      ?.joinToString("; ") { "${it.name}=${it.value}" }
  }

  suspend fun rebuildCronetEngine(): Result<Long> {
    return runCatching {
      cronetEngine?.shutdown()
      val deletionResult = deleteFolderAndGetSize(cronetStoragePath.toPath())
      cronetEngine = buildCronetEngine()
      deletionResult
    }
  }

  val cronetStoragePath: File get() = cronetStorageDir

  @OptIn(UnstableApi::class)
  fun createDataSourceFactory(): DataSource.Factory {
    return ResolvingDataSource.Factory(
      CronetDataSource.Factory(cronetEngine!!, cronetExecutor)
    ) { dataSpec ->
      val headers = dataSpec.httpRequestHeaders.toMutableMap()
      cookieHeader(dataSpec.uri.toString())?.let { headers["Cookie"] = it }
      headers["Cache-Control"] = "no-store"
      dataSpec.buildUpon().setHttpRequestHeaders(headers).build()
    }
  }

  fun buildCronetEngine(): CronetEngine {
    return CronetEngine.Builder(appContext)
      .enableHttp2(true)
      .enableQuic(true)
      .enableBrotli(true)
      .setStoragePath(cronetStorageDir.absolutePath)
      .setUserAgent(USER_AGENT)
      .enableHttpCache(CronetEngine.Builder.HTTP_CACHE_DISK, MEDIA_CACHE_SIZE_BYTES)
      .build()
  }

  private suspend fun deleteFolderAndGetSize(root: Path): Long = withContext(Dispatchers.IO) {
    var totalSize = 0L

    Files.walkFileTree(root, object : SimpleFileVisitor<Path>() {
      override fun visitFile(file: Path, attrs: BasicFileAttributes): FileVisitResult {
        totalSize += attrs.size()
        Files.delete(file)
        return FileVisitResult.CONTINUE
      }

      override fun postVisitDirectory(dir: Path, exc: IOException?): FileVisitResult {
        if (dir != root) {
          Files.delete(dir)
        }
        return FileVisitResult.CONTINUE
      }
    })

    totalSize
  }

  private fun build(cacheDir: File): OkHttpClient {
    val connectionPool = ConnectionPool(
      maxIdleConnections = KEEP_ALIVE_CONNECTIONS,
      keepAliveDuration = KEEP_ALIVE_DURATION_MINUTES,
      timeUnit = TimeUnit.MINUTES
    )

    return OkHttpClient.Builder()
      .cookieJar(cookieJar)
      .addInterceptor {
        it.proceed(it.request().newBuilder().header("User-Agent", USER_AGENT).build())
      }
      .connectionPool(connectionPool)
      .dispatcher(Dispatcher().apply { maxRequestsPerHost = MAX_REQUESTS_PER_HOST })
      .cache(Cache(cacheDir.apply { mkdirs() }, CACHE_SIZE_BYTES))
      // Don't cache failures or redirects, allowing future requests to hit the actual resource if available
      .addNetworkInterceptor {
        val response = it.proceed(it.request())
        if (response.isRedirect || response.code >= 400) {
          response.newBuilder().header("Cache-Control", "no-store").build()
        } else {
          response
        }
      }
      .build()
  }

  /** Keeps the cookies across starts, for the work the system runs without the app's screens. */
  private class PersistentCookieJar : CookieJar {
    private val store = mutableListOf<Cookie>()
    private var prefs: SharedPreferences? = null

    fun init(prefs: SharedPreferences) {
      this.prefs = prefs
      restore()
    }

    @Synchronized
    override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
      val changed = cookies.any { new ->
        store.none { it.name == new.name && it.domain == new.domain && it.path == new.path && it.value == new.value }
      }
      store.removeAll { existing ->
        cookies.any { it.name == existing.name && it.domain == existing.domain && it.path == existing.path }
      }
      store.addAll(cookies)
      if (changed) persist()
    }

    @Synchronized
    override fun loadForRequest(url: HttpUrl): List<Cookie> {
      val now = System.currentTimeMillis()
      if (store.removeAll { it.expiresAt < now }) persist()
      return store.filter { it.matches(url) }
    }

    @Synchronized
    fun clear() {
      store.clear()
      persist()
    }

    private fun persist() {
      val p = prefs ?: return
      p.edit { putString(PREFS_COOKIES, Json.encodeToString(store.map { SerializedCookie.from(it) })) }
    }

    private fun restore() {
      val p = prefs ?: return
      val jsonStr = p.getString(PREFS_COOKIES, null) ?: return
      try {
        store.addAll(Json.decodeFromString<List<SerializedCookie>>(jsonStr).map { it.toCookie() })
      } catch (_: Exception) {
        store.clear()
      }
    }
  }

  @Serializable
  private data class SerializedCookie(
    val name: String,
    val value: String,
    val domain: String,
    val path: String,
    val expiresAt: Long,
    val secure: Boolean,
    val httpOnly: Boolean,
    val hostOnly: Boolean,
  ) {
    fun toCookie(): Cookie = Cookie.Builder()
      .name(name).value(value).path(path).expiresAt(expiresAt)
      .apply {
        if (hostOnly) hostOnlyDomain(domain) else domain(domain)
        if (secure) secure()
        if (httpOnly) httpOnly()
      }
      .build()

    companion object {
      fun from(cookie: Cookie) = SerializedCookie(
        name = cookie.name, value = cookie.value, domain = cookie.domain,
        path = cookie.path, expiresAt = cookie.expiresAt, secure = cookie.secure,
        httpOnly = cookie.httpOnly, hostOnly = cookie.hostOnly,
      )
    }
  }
}
